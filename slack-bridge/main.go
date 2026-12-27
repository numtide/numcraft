// A bridge between the Minecraft server and Slack, in the shape of
// one message a day that lists the players, and the chat as replies in its
// thread.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/slack-go/slack"
	"github.com/slack-go/slack/slackevents"
	"github.com/slack-go/slack/socketmode"
)

type Config struct {
	BotToken     string
	AppToken     string
	ChannelID    string
	RconAddr     string
	RconPassword string
	LogPath      string
	// empty: the players come from RCON
	ManagementURL    string
	ManagementSecret string
	// Slack user ID to Minecraft name
	Users map[string]string
}

func secret(name string) (string, error) {
	path := os.Getenv(name + "_FILE")
	if path == "" {
		return "", fmt.Errorf("set %s_FILE", name)
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(b)), nil
}

func loadConfig() (*Config, error) {
	config := &Config{
		ChannelID: os.Getenv("SLACK_CHANNEL_ID"),
		RconAddr:  os.Getenv("RCON_HOST") + ":" + os.Getenv("RCON_PORT"),
		LogPath:   os.Getenv("MINECRAFT_LOG_PATH"),
	}
	if config.ChannelID == "" || config.LogPath == "" || os.Getenv("RCON_HOST") == "" || os.Getenv("RCON_PORT") == "" {
		return nil, errors.New("set SLACK_CHANNEL_ID, RCON_HOST, RCON_PORT and MINECRAFT_LOG_PATH")
	}
	var err error
	if config.BotToken, err = secret("SLACK_BOT_TOKEN"); err != nil {
		return nil, err
	}
	if config.AppToken, err = secret("SLACK_APP_TOKEN"); err != nil {
		return nil, err
	}
	if config.RconPassword, err = secret("RCON_PASSWORD"); err != nil {
		return nil, err
	}
	if host := os.Getenv("MANAGEMENT_HOST"); host != "" {
		if os.Getenv("MANAGEMENT_PORT") == "" {
			return nil, errors.New("set MANAGEMENT_PORT with MANAGEMENT_HOST")
		}
		// no TLS: the module puts the management server on loopback only
		config.ManagementURL = "ws://" + net.JoinHostPort(host, os.Getenv("MANAGEMENT_PORT"))
		if config.ManagementSecret, err = secret("MANAGEMENT_SECRET"); err != nil {
			return nil, err
		}
	}
	b, err := os.ReadFile(os.Getenv("USER_MAPPING_FILE"))
	if err != nil {
		return nil, fmt.Errorf("USER_MAPPING_FILE: %w", err)
	}
	if err := json.Unmarshal(b, &config.Users); err != nil {
		return nil, fmt.Errorf("USER_MAPPING_FILE: %w", err)
	}
	return config, nil
}

type Bridge struct {
	sync.Mutex
	slack     *slack.Client
	channelID string
	presence  Presence
	users     map[string]string
	// relay shows a line from Slack in the game
	relay func(name, text string) error
	// command runs a server command over RCON, for the status
	command func(cmd string) (string, error)
	// management is the source of the players when it is set. Without it
	// the source is RCON and the server log.
	management *Management
	logPath string
	state   State
	// when each Slack user ran their last command
	lastCommand map[string]time.Time
}

// retry waits when Slack rate-limits, so that no line gets lost.
func retry(call func() error) error {
	for {
		err := call()
		var limited *slack.RateLimitedError
		if errors.As(err, &limited) {
			time.Sleep(limited.RetryAfter)
			continue
		}
		return err
	}
}

// notify posts or updates the message of the day. Call with the lock held.
func (b *Bridge) notify() error {
	if b.presence.TS == "" && !b.presence.present() {
		return nil
	}
	text := slack.MsgOptionText(playersText(b.presence.Players), false)
	if b.presence.TS == "" {
		return retry(func() error {
			_, ts, err := b.slack.PostMessage(b.channelID, text)
			if err != nil {
				return err
			}
			b.presence.TS = ts
			b.presence.Day = today()
			return nil
		})
	}
	return retry(func() error {
		_, _, _, err := b.slack.UpdateMessage(b.channelID, b.presence.TS, text)
		return err
	})
}

func (b *Bridge) PlayerJoined(name string) error {
	b.Lock()
	defer b.Unlock()
	if !b.presence.join(name) {
		return nil
	}
	return b.notify()
}

func (b *Bridge) PlayerLeft(name string) error {
	b.Lock()
	defer b.Unlock()
	if !b.presence.leave(name) {
		return nil
	}
	return b.notify()
}

func (b *Bridge) ServerStopped() error {
	b.Lock()
	defer b.Unlock()
	if !b.presence.leaveAll() {
		return nil
	}
	return b.notify()
}

// SyncPlayers reconciles the list with what the server says.
func (b *Bridge) SyncPlayers(online []string) error {
	b.Lock()
	defer b.Unlock()
	changed := false
	listed := map[string]bool{}
	for _, name := range online {
		listed[name] = true
	}
	for name := range b.presence.online() {
		if !listed[name] {
			changed = b.presence.leave(name) || changed
		}
	}
	sort.Strings(online)
	for _, name := range online {
		changed = b.presence.join(name) || changed
	}
	if !changed {
		return nil
	}
	return b.notify()
}

// Chat posts a line of the game in the thread, as the player with their skin.
func (b *Bridge) Chat(name, text string) error {
	// a chat line proves the player is online, and a missed join must not
	// drop the chat of the day
	if err := b.PlayerJoined(name); err != nil {
		return err
	}
	b.Lock()
	thread := b.presence.TS
	b.Unlock()
	if thread == "" {
		return errors.New("no presence message, line dropped")
	}
	return retry(func() error {
		_, _, err := b.slack.PostMessage(b.channelID,
			slack.MsgOptionText(bodyEscaper.Replace(text), false),
			slack.MsgOptionTS(thread),
			slack.MsgOptionUsername(name),
			slack.MsgOptionIconURL("https://mc-heads.net/avatar/"+name+"/64"),
			// a player must not get to pick what the thread previews
			slack.MsgOptionDisableLinkUnfurl(),
			slack.MsgOptionDisableMediaUnfurl(),
		)
		return err
	})
}

// HandleSlack relays the replies in the thread of the message of the day,
// from the Slack users of the mapping.
func (b *Bridge) HandleSlack(ev *slackevents.MessageEvent) error {
	if ev.BotID != "" || ev.SubType != "" || ev.Channel != b.channelID || ev.Text == "" {
		return nil
	}
	if name, rest, ok := splitCommand(ev.Text); ok {
		return b.HandleCommand(ev, name, rest)
	}
	b.Lock()
	thread := b.presence.TS
	b.Unlock()
	if thread == "" || ev.ThreadTimeStamp != thread {
		return nil
	}
	name, ok := b.users[ev.User]
	if !ok {
		log.Println("HandleSlack: no Minecraft name for", ev.User)
		return nil
	}
	return b.relay(name, ev.Text)
}

func (b *Bridge) HandleLog(event LogEvent) {
	// one source for the players: the management server tells the same
	if b.management != nil && event.Kind != EventChat {
		return
	}
	var err error
	switch event.Kind {
	case EventChat:
		err = b.Chat(event.Player, event.Text)
	case EventJoin:
		err = b.PlayerJoined(event.Player)
	case EventLeave:
		err = b.PlayerLeft(event.Player)
	case EventServerStop:
		err = b.ServerStopped()
	}
	if err != nil {
		log.Println("HandleLog:", err)
	}
}

// reconcile makes the list agree with the server. A server that does not
// answer has nobody online. An answer that is not a list changes nothing.
func (b *Bridge) reconcile(command func(cmd string) (string, error), addr string) {
	players, _, err := listPlayers(command)
	if errors.Is(err, errNotList) {
		log.Println("poll:", err)
		return
	}
	if err != nil {
		b.state.Set("rcon", "unreachable "+err.Error())
	} else {
		b.state.Set("rcon", "connected to "+addr)
	}
	if err := b.SyncPlayers(players); err != nil {
		log.Println("poll:", err)
	}
}

func (b *Bridge) poll(rcon *Rcon, interval time.Duration) {
	for {
		b.reconcile(rcon.Command, rcon.addr)
		time.Sleep(interval)
	}
}

const (
	pollInterval   = 8 * time.Second
	tailInterval   = time.Second
	healthInterval = 15 * time.Minute
)

// socketState names the state of the Slack socket after an event, or gives
// nothing for an event that does not change it.
func socketState(evt socketmode.Event) string {
	switch evt.Type {
	case socketmode.EventTypeConnecting:
		return "connecting"
	case socketmode.EventTypeConnected, socketmode.EventTypeHello:
		return "connected"
	case socketmode.EventTypeDisconnect:
		return "disconnected on request of Slack"
	case socketmode.EventTypeInvalidAuth:
		return "refused: Slack does not accept the tokens"
	case socketmode.EventTypeConnectionError:
		if e, ok := evt.Data.(*slack.ConnectionErrorEvent); ok && e.ErrorObj != nil {
			return "failed " + redact(e.ErrorObj.Error())
		}
		return "failed"
	case socketmode.EventTypeIncomingError:
		if e, ok := evt.Data.(*slack.IncomingEventError); ok && e.ErrorObj != nil {
			return "dropped " + redact(e.ErrorObj.Error())
		}
		return "dropped"
	}
	return ""
}

func main() {
	config, err := loadConfig()
	if err != nil {
		log.Fatal(err)
	}

	rcon := &Rcon{addr: config.RconAddr, password: config.RconPassword}
	api := slack.New(config.BotToken, slack.OptionAppLevelToken(config.AppToken))
	bridge := &Bridge{
		slack:     api,
		channelID: config.ChannelID,
		users:     config.Users,
		relay:     rcon.Tell,
		command:   rcon.Command,
		logPath:   config.LogPath,
	}

	// the path of the binary is in the Nix store, so it names the build
	build, _ := os.Executable()
	log.Printf("start: build %s, channel %s, rcon %s, log %s, %d users", build, config.ChannelID, config.RconAddr, config.LogPath, len(config.Users))

	if config.ManagementURL != "" {
		bridge.management = &Management{url: config.ManagementURL, secret: config.ManagementSecret}
		go bridge.manage(context.Background(), bridge.management)
	} else {
		go bridge.poll(rcon, pollInterval)
	}
	go tailLog(config.LogPath, tailInterval, bridge.HandleLog, func(state string) { bridge.state.Set("log", state) })
	go bridge.state.report(healthInterval, func() int {
		bridge.Lock()
		defer bridge.Unlock()
		return len(bridge.presence.online())
	})

	client := socketmode.New(api)
	go func() {
		for evt := range client.Events {
			// every request wants an ack, or Slack sends it again
			if evt.Request != nil {
				client.Ack(*evt.Request)
			}
			// each retry in an outage starts with "connecting": keep the
			// failure in the journal one time, not one pair for each retry
			retrying := bridge.state.Is("slack", "failed")
			if state := socketState(evt); state != "" && !(retrying && state == "connecting") {
				bridge.state.Set("slack", state)
			}
			switch evt.Type {
			case socketmode.EventTypeEventsAPI:
				event, ok := evt.Data.(slackevents.EventsAPIEvent)
				if !ok {
					continue
				}
				if message, ok := event.InnerEvent.Data.(*slackevents.MessageEvent); ok {
					if err := bridge.HandleSlack(message); err != nil {
						log.Println("HandleSlack:", err)
					}
				}
			}
		}
	}()
	log.Fatal(client.Run())
}
