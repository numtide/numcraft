package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

// the Minecraft Server Management Protocol: JSON-RPC 2.0 over a WebSocket,
// https://minecraft.wiki/w/Minecraft_Server_Management_Protocol
const (
	methodPlayers    = "minecraft:players"
	methodMaxPlayers = "minecraft:serversettings/max_players"
	notifyJoined     = "minecraft:notification/players/joined"
	notifyLeft       = "minecraft:notification/players/left"
	notifyStopping   = "minecraft:notification/server/stopping"
)

// variables so that the tests do not wait
var (
	managementTimeout = 10 * time.Second
	// the list again at this interval: it repairs a missed notification, and
	// its answer shows that the connection is alive
	managementResync = 30 * time.Second
	// longer than two intervals with no message: the connection is dead
	managementSilence = 75 * time.Second
	// a restart of the server is shorter than this, a server that is gone is not
	managementDown     = time.Minute
	managementBackoff  = time.Second
	managementMaxPause = 30 * time.Second
)

var (
	errBadSecret    = errors.New("the server refuses the secret")
	errNotConnected = errors.New("management: not connected")
)

type rpcError struct {
	Code    int             `json:"code"`
	Message string          `json:"message"`
	Data    json.RawMessage `json:"data"`
}

func (e *rpcError) Error() string {
	return fmt.Sprintf("management: error %d: %s %s", e.Code, e.Message, e.Data)
}

// rpcMessage is a request, an answer or a notification.
type rpcMessage struct {
	Version string          `json:"jsonrpc"`
	ID      *int64          `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *rpcError       `json:"error,omitempty"`
}

type rpcPlayer struct {
	Name string `json:"name"`
}

func playerNames(raw json.RawMessage) ([]string, error) {
	var players []rpcPlayer
	if err := json.Unmarshal(raw, &players); err != nil {
		return nil, fmt.Errorf("management: players: %w", err)
	}
	names := []string{}
	for _, player := range players {
		if player.Name == "" {
			return nil, fmt.Errorf("management: a player with no name in %s", raw)
		}
		names = append(names, player.Name)
	}
	return names, nil
}

// Management keeps one connection to the management server.
type Management struct {
	url    string
	secret string
	// notify gets each notification, in the order of the connection
	notify func(method string, params json.RawMessage)

	sync.Mutex
	conn    *websocket.Conn
	id      int64
	pending map[int64]func(result json.RawMessage, err error)
}

// request sends a call. The answer with the same id goes to done, in the
// order of the connection with the notifications, so done must not wait for
// another answer.
func (m *Management) request(method string, done func(result json.RawMessage, err error)) (int64, error) {
	m.Lock()
	defer m.Unlock()
	if m.conn == nil {
		return 0, errNotConnected
	}
	m.id++
	id := m.id
	m.conn.SetWriteDeadline(time.Now().Add(managementTimeout))
	if err := m.conn.WriteJSON(rpcMessage{Version: "2.0", ID: &id, Method: method}); err != nil {
		return 0, err
	}
	m.pending[id] = done
	return id, nil
}

func (m *Management) take(id int64) func(result json.RawMessage, err error) {
	m.Lock()
	defer m.Unlock()
	done := m.pending[id]
	delete(m.pending, id)
	return done
}

// Call sends a call and waits for its answer. Not for use in notify or done.
func (m *Management) Call(method string, result any) error {
	answer := make(chan error, 1)
	id, err := m.request(method, func(raw json.RawMessage, err error) {
		if err == nil {
			err = json.Unmarshal(raw, result)
		}
		answer <- err
	})
	if err != nil {
		return err
	}
	select {
	case err := <-answer:
		return err
	case <-time.After(managementTimeout):
		m.take(id)
		return fmt.Errorf("management: no answer to %s", method)
	}
}

// Players gives who is online, and how many the server lets in.
func (m *Management) Players() ([]string, int, error) {
	var raw json.RawMessage
	if err := m.Call(methodPlayers, &raw); err != nil {
		return nil, 0, err
	}
	names, err := playerNames(raw)
	if err != nil {
		return nil, 0, err
	}
	var limit int
	if err := m.Call(methodMaxPlayers, &limit); err != nil {
		return nil, 0, err
	}
	return names, limit, nil
}

// session connects, runs connected, and then handles the messages until the
// connection ends.
func (m *Management) session(ctx context.Context, connected func()) error {
	dialer := websocket.Dialer{HandshakeTimeout: managementTimeout}
	header := http.Header{"Authorization": {"Bearer " + m.secret}}
	conn, response, err := dialer.DialContext(ctx, m.url, header)
	if err != nil {
		if response != nil && response.StatusCode == http.StatusUnauthorized {
			return errBadSecret
		}
		return err
	}
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	m.Lock()
	m.conn, m.pending = conn, map[int64]func(json.RawMessage, error){}
	m.Unlock()
	defer func() {
		stop()
		conn.Close()
		m.Lock()
		pending := m.pending
		m.conn, m.pending = nil, nil
		m.Unlock()
		for _, done := range pending {
			done(nil, errNotConnected)
		}
	}()

	connected()
	for {
		conn.SetReadDeadline(time.Now().Add(managementSilence))
		var message rpcMessage
		if err := conn.ReadJSON(&message); err != nil {
			return err
		}
		switch {
		case message.Method != "":
			m.notify(message.Method, message.Params)
		case message.ID != nil:
			done := m.take(*message.ID)
			switch {
			case done == nil:
				log.Printf("management: an answer with the unknown id %d", *message.ID)
			case message.Error != nil:
				done(nil, message.Error)
			default:
				done(message.Result, nil)
			}
		}
	}
}

func (b *Bridge) managementEvent(method string, params json.RawMessage) {
	var err error
	switch method {
	case notifyJoined, notifyLeft:
		var names []string
		if names, err = playerNames(params); err != nil {
			break
		}
		for _, name := range names {
			if method == notifyJoined {
				err = errors.Join(err, b.PlayerJoined(name))
			} else {
				err = errors.Join(err, b.PlayerLeft(name))
			}
		}
	case notifyStopping:
		err = b.ServerStopped()
	}
	if err != nil {
		log.Println("management:", err)
	}
}

// manage makes the list agree with the management server: the full list at
// each connection and at each interval, a notification for each join and
// leave between. A lost connection changes nothing at first, because a
// short one says nothing about the players. The names get their
// strikethrough when the server says that it stops, or when it stays away.
func (b *Bridge) manage(ctx context.Context, m *Management) {
	m.notify = b.managementEvent
	pause := managementBackoff
	var lost time.Time
	for {
		up := false
		resync := func() {
			_, err := m.request(methodPlayers, func(result json.RawMessage, err error) {
				var names []string
				if err == nil {
					names, err = playerNames(result)
				}
				if err != nil {
					if err != errNotConnected {
						log.Println("management:", err)
					}
					return
				}
				up = true
				b.state.Set("management", "connected to "+m.url)
				if err := b.SyncPlayers(names); err != nil {
					log.Println("management:", err)
				}
			})
			if err != nil && err != errNotConnected {
				log.Println("management:", err)
			}
		}
		connected, end := context.WithCancel(ctx)
		go func() {
			ticker := time.NewTicker(managementResync)
			defer ticker.Stop()
			for {
				select {
				case <-connected.Done():
					return
				case <-ticker.C:
					resync()
				}
			}
		}()
		err := m.session(ctx, resync)
		end()
		if ctx.Err() != nil {
			return
		}
		b.state.Set("management", "disconnected "+err.Error())
		if up {
			pause = managementBackoff
			lost = time.Now()
		}
		if !lost.IsZero() && time.Since(lost) >= managementDown {
			lost = time.Time{}
			if err := b.ServerStopped(); err != nil {
				log.Println("management:", err)
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(pause):
		}
		pause = min(2*pause, managementMaxPause)
	}
}
