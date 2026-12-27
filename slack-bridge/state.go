package main

import (
	"fmt"
	"log"
	"regexp"
	"sort"
	"strings"
	"sync"
)

// the state of each link of the bridge. A change goes to the journal once,
// so a quiet journal means that nothing changed.
type State struct {
	sync.Mutex
	links map[string]string
}

func (s *State) Set(link, state string) {
	s.Lock()
	defer s.Unlock()
	if s.links == nil {
		s.links = map[string]string{}
	}
	if s.links[link] == state {
		return
	}
	s.links[link] = state
	log.Printf("%s: %s", link, state)
}

func (s *State) Is(link, prefix string) bool {
	s.Lock()
	defer s.Unlock()
	return strings.HasPrefix(s.links[link], prefix)
}

func (s *State) Health() string {
	s.Lock()
	defer s.Unlock()
	links := make([]string, 0, len(s.links))
	for link := range s.links {
		links = append(links, link)
	}
	sort.Strings(links)
	parts := make([]string, 0, len(links))
	for _, link := range links {
		// the first word is the state, the rest is detail for the change line
		state, _, _ := strings.Cut(s.links[link], " ")
		parts = append(parts, fmt.Sprintf("%s=%s", link, state))
	}
	return strings.Join(parts, " ")
}

// the socket address of Slack carries a ticket in its query
var urlQuery = regexp.MustCompile(`\?[^\s"]*`)

func redact(text string) string {
	return urlQuery.ReplaceAllString(text, "?[removed]")
}
