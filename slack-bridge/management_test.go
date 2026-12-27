package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// fakeManagement answers like the management server of the game. Before
// each answer it sends one with another id, which the client must not take.
type fakeManagement struct {
	sync.Mutex
	url     string
	players []string
	refuse  bool
	conn    *websocket.Conn
}

func newFakeManagement(t *testing.T, secret string, players ...string) *fakeManagement {
	f := &fakeManagement{players: players}
	upgrader := websocket.Upgrader{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.Lock()
		refuse := f.refuse
		f.Unlock()
		switch {
		case refuse:
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		case r.Header.Get("Authorization") != "Bearer "+secret:
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		conn, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer conn.Close()
		f.Lock()
		f.conn = conn
		f.Unlock()
		for {
			var request rpcMessage
			if err := conn.ReadJSON(&request); err != nil {
				return
			}
			f.answer(conn, request)
		}
	}))
	t.Cleanup(srv.Close)
	f.url = "ws" + strings.TrimPrefix(srv.URL, "http")
	return f
}

func rpcPlayers(names ...string) json.RawMessage {
	players := []map[string]string{}
	for _, name := range names {
		players = append(players, map[string]string{"id": "853c80ef-3c37-49fd-aa49-938b674adae6", "name": name})
	}
	raw, _ := json.Marshal(players)
	return raw
}

func (f *fakeManagement) answer(conn *websocket.Conn, request rpcMessage) {
	f.Lock()
	defer f.Unlock()
	other := *request.ID + 1000
	conn.WriteJSON(rpcMessage{Version: "2.0", ID: &other, Result: rpcPlayers("ghost")})
	answer := rpcMessage{Version: "2.0", ID: request.ID}
	switch request.Method {
	case methodPlayers:
		answer.Result = rpcPlayers(f.players...)
	case methodMaxPlayers:
		answer.Result = json.RawMessage("50")
	default:
		answer.Error = &rpcError{Code: -32601, Message: "Method not found"}
	}
	conn.WriteJSON(answer)
}

func (f *fakeManagement) set(refuse bool, players ...string) {
	f.Lock()
	defer f.Unlock()
	f.refuse, f.players = refuse, players
}

func (f *fakeManagement) push(method string, params json.RawMessage) {
	f.Lock()
	defer f.Unlock()
	f.conn.WriteJSON(rpcMessage{Version: "2.0", Method: method, Params: params})
}

// drop cuts the connection with no notification, as a crash does.
func (f *fakeManagement) drop() {
	f.Lock()
	defer f.Unlock()
	f.conn.UnderlyingConn().Close()
}

// quick makes the client connect again at once, and sets after what time a
// lost connection is a server that is gone.
func quick(t *testing.T, down time.Duration) {
	backoff, maxPause, oldDown := managementBackoff, managementMaxPause, managementDown
	managementBackoff, managementMaxPause, managementDown = 10*time.Millisecond, 20*time.Millisecond, down
	t.Cleanup(func() {
		managementBackoff, managementMaxPause, managementDown = backoff, maxPause, oldDown
	})
}

// manage runs the bridge on the management server until stop.
func manage(t *testing.T, bridge *Bridge, f *fakeManagement) (stop func()) {
	bridge.management = &Management{url: f.url, secret: "secret"}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		bridge.manage(ctx, bridge.management)
		close(done)
	}()
	stop = sync.OnceFunc(func() {
		cancel()
		<-done
	})
	t.Cleanup(stop)
	return stop
}

func waitPlayers(t *testing.T, bridge *Bridge, want string) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		bridge.Lock()
		got := playersText(bridge.presence.Players)
		bridge.Unlock()
		if got == want {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("got %q, want %q", got, want)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

func TestManage(t *testing.T) {
	clock(t, time.Date(2026, 11, 7, 9, 0, 0, 0, time.UTC))
	logged := journal(t)
	quick(t, time.Minute)
	api, calls := fakeSlack(t)
	f := newFakeManagement(t, "secret", "zoe")
	bridge := &Bridge{slack: api, channelID: "C1"}
	stop := manage(t, bridge, f)

	// the list at the connection
	waitPlayers(t, bridge, "Players: zoe")
	if !bridge.state.Is("management", "connected to "+f.url) {
		t.Error("the link is not connected")
	}
	f.push(notifyJoined, rpcPlayers("adam"))
	waitPlayers(t, bridge, "Players: zoe, adam")
	f.push(notifyLeft, rpcPlayers("zoe"))
	waitPlayers(t, bridge, "Players: ~zoe~, adam")

	// the log says the same as the notifications, and has no say
	bridge.HandleLog(LogEvent{Kind: EventLeave, Player: "adam"})
	bridge.HandleLog(LogEvent{Kind: EventServerStop})
	waitPlayers(t, bridge, "Players: ~zoe~, adam")

	// the status asks on the same connection, and takes the answer with its id
	f.set(false, "adam")
	players, limit, err := bridge.players()
	if err != nil || fmt.Sprint(players) != "[adam]" || limit != 50 {
		t.Errorf("got %v of %d, %v", players, limit, err)
	}
	var result json.RawMessage
	if err := bridge.management.Call("minecraft:absent", &result); err == nil || !strings.Contains(err.Error(), "Method not found") {
		t.Errorf("got %v", err)
	}

	// a lost connection keeps the list, and the next one brings the list of then
	f.set(false, "adam", "eve")
	f.drop()
	waitPlayers(t, bridge, "Players: ~zoe~, adam, eve")

	f.push(notifyStopping, nil)
	waitPlayers(t, bridge, "Players: ~zoe~, ~adam~, ~eve~")

	stop()
	want := []string{
		"Players: zoe",
		"Players: zoe, adam",
		"Players: ~zoe~, adam",
		"Players: ~zoe~, adam, eve",
		"Players: ~zoe~, ~adam~, ~eve~",
	}
	if len(*calls) != len(want) {
		t.Fatalf("got %d calls, want %d: %v", len(*calls), len(want), *calls)
	}
	for i, w := range want {
		if got := (*calls)[i].Get("text"); got != w {
			t.Errorf("call %d: got %q, want %q", i, got, w)
		}
	}
	if strings.Contains(logged.String(), "ghost") || !strings.Contains(logged.String(), "an answer with the unknown id") {
		t.Errorf("got the journal %q", logged.String())
	}
}

func TestManageDown(t *testing.T) {
	clock(t, time.Date(2026, 11, 7, 9, 0, 0, 0, time.UTC))
	journal(t)
	quick(t, 50*time.Millisecond)
	api, _ := fakeSlack(t)
	f := newFakeManagement(t, "secret", "zoe")
	bridge := &Bridge{slack: api, channelID: "C1"}
	manage(t, bridge, f)

	waitPlayers(t, bridge, "Players: zoe")
	// a server that stays away has nobody online
	f.set(true)
	f.drop()
	waitPlayers(t, bridge, "Players: ~zoe~")
	if !bridge.state.Is("management", "disconnected") {
		t.Error("the link is not disconnected")
	}
	f.set(false, "zoe")
	waitPlayers(t, bridge, "Players: zoe")
}

func TestManagementSecret(t *testing.T) {
	f := newFakeManagement(t, "secret")
	m := &Management{url: f.url, secret: "wrong"}
	err := m.session(context.Background(), func() { t.Error("a wrong secret got through") })
	if err != errBadSecret {
		t.Errorf("got %v", err)
	}
	if _, _, err := m.Players(); err != errNotConnected {
		t.Errorf("got %v", err)
	}
}
