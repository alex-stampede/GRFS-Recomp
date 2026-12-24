package main

import (
	"encoding/json"
	"net/http"
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	directoryPath    = "/grfs-servers"
	maxPublicRooms   = 24
	maxRoomNameBytes = 48
	publicIDSize     = 32
)

type publicRoom struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Players  int    `json:"players"`
	Capacity int    `json:"capacity"`
}

func publicName(raw []byte) (string, bool) {
	if len(raw) > maxRoomNameBytes || !utf8.Valid(raw) {
		return "", false
	}
	name := strings.TrimSpace(string(raw))
	for _, char := range name {
		if unicode.IsControl(char) || unicode.Is(unicode.Cf, char) {
			return "", false
		}
	}
	return name, name != ""
}

func (r *relay) serveDirectory(w http.ResponseWriter, request *http.Request) {
	if request.Method != http.MethodGet {
		w.Header().Set("Allow", http.MethodGet)
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	mode := modePvP
	switch request.URL.Query().Get("mode") {
	case "", "pvp":
	case "campaign":
		mode = modeCampaign
	case "guerrilla":
		mode = modeGuerrilla
	default:
		http.Error(w, "unknown room mode", http.StatusBadRequest)
		return
	}
	list := make([]publicRoom, 0, maxPublicRooms)
	r.mu.Lock()
	for _, room := range r.rooms {
		if room.publicID != "" && room.mode == mode {
			list = append(list, publicRoom{room.publicID, room.name, len(room.members), room.mode.capacity()})
		}
	}
	r.mu.Unlock()
	sort.Slice(list, func(i, j int) bool {
		left, right := list[i], list[j]
		if left.Name == right.Name {
			return left.ID < right.ID
		}
		return left.Name < right.Name
	})
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_ = json.NewEncoder(w).Encode(list)
}
