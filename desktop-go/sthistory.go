package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// TestRec is one completed speed test kept in speedtests.json.
type TestRec struct {
	T      time.Time `json:"t"`
	Net    string    `json:"net"`
	Down   *float64  `json:"down"`
	Up     *float64  `json:"up"`
	Ping   *float64  `json:"ping"`
	Jitter *float64  `json:"jitter"`
	LDown  *float64  `json:"ldown"`
	LUp    *float64  `json:"lup"`
	Server string    `json:"server"`
}

type TestHistory struct {
	mu   sync.Mutex
	recs []TestRec
}

func NewTestHistory() *TestHistory {
	h := &TestHistory{}
	if data, err := os.ReadFile(filepath.Join(dataDir(), "speedtests.json")); err == nil {
		json.Unmarshal(data, &h.recs)
	}
	return h
}

func (h *TestHistory) Add(r TestRec) {
	h.mu.Lock()
	h.recs = append(h.recs, r)
	if len(h.recs) > 1000 {
		h.recs = h.recs[len(h.recs)-1000:]
	}
	snapshot := append([]TestRec{}, h.recs...)
	h.mu.Unlock()
	go writeJSON("speedtests.json", snapshot)
}

func (h *TestHistory) Snapshot() []TestRec {
	h.mu.Lock()
	defer h.mu.Unlock()
	return append([]TestRec{}, h.recs...)
}
