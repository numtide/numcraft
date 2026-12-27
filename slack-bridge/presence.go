package main

import (
	"strings"
	"time"
)

// a variable so that the tests can travel in time
var now = time.Now

func today() string {
	return now().Format(time.DateOnly)
}

// a player stays on the list after they leave, so that the message shows who
// played today
type Player struct {
	Name string
	Left bool
}

type Presence struct {
	Players []Player
	// the message of the day: the channel gets at most one new message a day
	TS  string
	Day string
}

func (p *Presence) present() bool {
	return len(p.online()) > 0
}

func (p *Presence) online() map[string]bool {
	online := map[string]bool{}
	for _, player := range p.Players {
		if !player.Left {
			online[player.Name] = true
		}
	}
	return online
}

func (p *Presence) join(name string) (changed bool) {
	// a session that runs over midnight keeps the message it started with
	if !p.present() && p.Day != today() {
		p.Players = nil
		p.TS = ""
	}
	for i, player := range p.Players {
		if player.Name == name {
			if !player.Left {
				return false
			}
			p.Players[i].Left = false
			return true
		}
	}
	p.Players = append(p.Players, Player{Name: name})
	return true
}

func (p *Presence) leave(name string) (changed bool) {
	for i, player := range p.Players {
		if player.Name == name && !player.Left {
			p.Players[i].Left = true
			return true
		}
	}
	return false
}

func (p *Presence) leaveAll() (changed bool) {
	for i, player := range p.Players {
		if !player.Left {
			p.Players[i].Left = true
			changed = true
		}
	}
	return changed
}

// a name goes into Slack mrkdwn, and inside a strikethrough once the player
// left: a "~" would cut the strikethrough short
var nameEscaper = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", "~", "˜")

// unlike a name, a chat line is not inside a strikethrough, so its "~" can stay
var bodyEscaper = strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;")

// in first-join order, so that an edit does not reshuffle the names
func playersText(players []Player) string {
	if len(players) == 0 {
		return "*everybody left*"
	}
	names := make([]string, len(players))
	for i, player := range players {
		name := nameEscaper.Replace(player.Name)
		if player.Left {
			name = "~" + name + "~"
		}
		names[i] = name
	}
	return "Players: " + strings.Join(names, ", ")
}
