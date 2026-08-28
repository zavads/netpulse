package main

import (
	"encoding/json"
	"net/http"
	"time"
)

type Server struct {
	col  *Collector
	st   *SpeedTest
	hist *TestHistory
}

type statsResponse struct {
	Down    float64               `json:"down"`
	Up      float64               `json:"up"`
	Net     NetInfo               `json:"net"`
	Tiles   map[string][2]float64 `json:"tiles"`
	Seconds []Sample              `json:"seconds"`
	Minutes []Bucket              `json:"minutes"`
	Since   time.Time             `json:"since"`
	Speed   SpeedResult           `json:"speed"`
}

func (s *Server) handleStats(w http.ResponseWriter, r *http.Request) {
	c := s.col
	c.mu.Lock()
	resp := statsResponse{
		Down:    c.DownSpeed,
		Up:      c.UpSpeed,
		Net:     c.netInfo,
		Since:   c.TrackingSince,
		Seconds: append([]Sample{}, c.Seconds...),
		Minutes: append([]Bucket{}, c.Minutes...),
	}
	cmS, cmRx, cmTx := c.curMinStart, c.curMinRx, c.curMinTx
	c.mu.Unlock()
	if cmRx > 0 || cmTx > 0 {
		resp.Minutes = append(resp.Minutes, Bucket{T: cmS, Rx: cmRx, Tx: cmTx, Network: "partial"})
	}

	r5x, t5x := c.Usage(5 * time.Minute)
	r1h, t1h := c.Usage(time.Hour)
	r24, t24 := c.Usage(24 * time.Hour)
	rtd, ttd := c.UsageToday()
	resp.Tiles = map[string][2]float64{
		"m5":    {r5x, t5x},
		"h1":    {r1h, t1h},
		"h24":   {r24, t24},
		"today": {rtd, ttd},
	}
	resp.Speed = s.st.Snapshot()
	writeJSONResp(w, resp)
}

func (s *Server) handleHours(w http.ResponseWriter, r *http.Request) {
	writeJSONResp(w, s.col.AllHours())
}

func (s *Server) handleSpeed(w http.ResponseWriter, r *http.Request) {
	switch r.URL.Query().Get("action") {
	case "start":
		s.st.Start()
	case "cancel":
		s.st.Cancel()
	}
	writeJSONResp(w, s.st.Snapshot())
}

func writeJSONResp(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	json.NewEncoder(w).Encode(v)
}

func (s *Server) Serve(addr string) error {
	mux := http.NewServeMux()
	mux.HandleFunc("/api/stats", s.handleStats)
	mux.HandleFunc("/api/hours", s.handleHours)
	mux.HandleFunc("/api/speedtest", s.handleSpeed)
	mux.HandleFunc("/api/speedtests", func(w http.ResponseWriter, r *http.Request) {
		recs := s.hist.Snapshot()
		if recs == nil {
			recs = []TestRec{}
		}
		writeJSONResp(w, recs)
	})
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Write([]byte(dashboardHTML))
	})
	return http.ListenAndServe(addr, mux)
}
