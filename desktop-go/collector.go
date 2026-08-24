package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"
)

// Sample is one measurement interval: bytes over Dur seconds ending at T.
type Sample struct {
	T   time.Time `json:"t"`
	Rx  float64   `json:"rx"`
	Tx  float64   `json:"tx"`
	Dur float64   `json:"dur"`
}

// Bucket is bytes within one minute (or one hour, with Network set).
type Bucket struct {
	T       time.Time `json:"t"`
	Rx      float64   `json:"rx"`
	Tx      float64   `json:"tx"`
	Network string    `json:"network,omitempty"`
}

type Collector struct {
	mu sync.Mutex

	DownSpeed float64 // bytes/sec, normalized by real elapsed time
	UpSpeed   float64

	Seconds []Sample // last hour
	Minutes []Bucket // last 24 h
	Hours   []Bucket // long-term, per network label, age-trimmed to 400 days

	TrackingSince time.Time

	lastPerIf    map[string]counter
	lastTick     time.Time
	curMinStart  time.Time
	curMinRx     float64
	curMinTx     float64
	curHourStart time.Time
	curHourNets  map[string]*counterF

	ticksSinceSave int
	netInfo        NetInfo
}

type counter struct{ rx, tx uint64 }
type counterF struct{ rx, tx float64 }

const maxAge = 400 * 24 * time.Hour

func minuteStart(t time.Time) time.Time { return t.Truncate(time.Minute) }
func hourStart(t time.Time) time.Time   { return t.Truncate(time.Hour) }

func NewCollector() *Collector {
	c := &Collector{
		TrackingSince: time.Now(),
		curMinStart:   minuteStart(time.Now()),
		curHourStart:  hourStart(time.Now()),
		curHourNets:   map[string]*counterF{},
	}
	c.load()
	c.lastPerIf, _ = readCounters()
	c.lastTick = time.Now()
	c.netInfo = detectNetwork()
	return c
}

func (c *Collector) Run() {
	tick := time.NewTicker(time.Second)
	netTick := time.NewTicker(5 * time.Second)
	for {
		select {
		case <-tick.C:
			c.tick()
		case <-netTick.C:
			ni := detectNetwork()
			c.mu.Lock()
			c.netInfo = ni
			c.mu.Unlock()
		}
	}
}

func (c *Collector) tick() {
	now := time.Now()
	cur, err := readCounters()
	if err != nil {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()

	prev := c.lastPerIf
	elapsed := now.Sub(c.lastTick).Seconds()
	c.lastPerIf = cur
	c.lastTick = now
	if prev == nil || elapsed <= 0.05 {
		return
	}

	// Per-interface clamped deltas (uint arithmetic handles 32-bit wraps on Windows).
	var dRx, dTx float64
	for name, cv := range cur {
		pv, ok := prev[name]
		if !ok {
			continue // new interface: baseline only
		}
		if cv.rx >= pv.rx {
			dRx += float64(cv.rx - pv.rx)
		}
		if cv.tx >= pv.tx {
			dTx += float64(cv.tx - pv.tx)
		}
	}

	c.advanceBoundaries(now)

	if elapsed > 5 {
		// Sleep/suspend gap: drop the delta rather than fake a spike.
		c.DownSpeed, c.UpSpeed = 0, 0
		return
	}

	c.DownSpeed = dRx / elapsed
	c.UpSpeed = dTx / elapsed

	c.Seconds = append(c.Seconds, Sample{T: now, Rx: dRx, Tx: dTx, Dur: elapsed})
	cut := now.Add(-time.Hour)
	for len(c.Seconds) > 0 && c.Seconds[0].T.Before(cut) {
		c.Seconds = c.Seconds[1:]
	}

	c.curMinRx += dRx
	c.curMinTx += dTx

	if dRx > 0 || dTx > 0 {
		label := c.netInfo.TrafficLabel
		if label == "" {
			label = "Unknown"
		}
		e := c.curHourNets[label]
		if e == nil {
			e = &counterF{}
			c.curHourNets[label] = e
		}
		e.rx += dRx
		e.tx += dTx
	}

	c.ticksSinceSave++
	if c.ticksSinceSave >= 60 {
		c.ticksSinceSave = 0
		go c.saveRecent(c.snapshotRecent())
	}
}

func (c *Collector) advanceBoundaries(now time.Time) {
	m := minuteStart(now)
	if !m.Equal(c.curMinStart) {
		if c.curMinRx > 0 || c.curMinTx > 0 {
			c.Minutes = append(c.Minutes, Bucket{T: c.curMinStart, Rx: c.curMinRx, Tx: c.curMinTx})
		}
		dayCut := now.Add(-24 * time.Hour)
		for len(c.Minutes) > 0 && c.Minutes[0].T.Before(dayCut) {
			c.Minutes = c.Minutes[1:]
		}
		c.curMinStart = m
		c.curMinRx, c.curMinTx = 0, 0
	}
	h := hourStart(now)
	if !h.Equal(c.curHourStart) {
		changed := false
		for net, v := range c.curHourNets {
			if v.rx > 0 || v.tx > 0 {
				c.Hours = append(c.Hours, Bucket{T: c.curHourStart, Rx: v.rx, Tx: v.tx, Network: net})
				changed = true
			}
		}
		c.curHourNets = map[string]*counterF{}
		c.curHourStart = h
		if changed {
			sort.Slice(c.Hours, func(i, j int) bool { return c.Hours[i].T.Before(c.Hours[j].T) })
			ageCut := now.Add(-maxAge)
			for len(c.Hours) > 0 && c.Hours[0].T.Before(ageCut) {
				c.Hours = c.Hours[1:]
			}
			go c.saveHours(c.snapshotHours())
		}
	}
}

// AllHours returns hour buckets including the current partial hour.
func (c *Collector) AllHours() []Bucket {
	c.mu.Lock()
	defer c.mu.Unlock()
	out := append([]Bucket{}, c.Hours...)
	for net, v := range c.curHourNets {
		if v.rx > 0 || v.tx > 0 {
			out = append(out, Bucket{T: c.curHourStart, Rx: v.rx, Tx: v.tx, Network: net})
		}
	}
	return out
}

func (c *Collector) Usage(window time.Duration) (rx, tx float64) {
	c.mu.Lock()
	defer c.mu.Unlock()
	cut := time.Now().Add(-window)
	if window <= time.Hour {
		for _, s := range c.Seconds {
			if !s.T.Before(cut) {
				rx += s.Rx
				tx += s.Tx
			}
		}
		return
	}
	rx, tx = c.curMinRx, c.curMinTx
	for _, b := range c.Minutes {
		if !b.T.Before(cut) {
			rx += b.Rx
			tx += b.Tx
		}
	}
	return
}

func (c *Collector) UsageToday() (rx, tx float64) {
	c.mu.Lock()
	defer c.mu.Unlock()
	now := time.Now()
	start := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location())
	rx, tx = c.curMinRx, c.curMinTx
	for _, b := range c.Minutes {
		if !b.T.Before(start) {
			rx += b.Rx
			tx += b.Tx
		}
	}
	return
}

// ---- persistence: hours.json (rarely) + recent.json (each minute) ----

type hoursFile struct {
	TrackingSince time.Time `json:"trackingSince"`
	Hours         []Bucket  `json:"hours"`
}

type recentFile struct {
	Minutes   []Bucket `json:"minutes"`
	CurMinute *Bucket  `json:"curMinute,omitempty"`
	CurHour   []Bucket `json:"curHour"`
}

func dataDir() string {
	base, err := os.UserConfigDir()
	if err != nil {
		base = "."
	}
	dir := filepath.Join(base, "NetPulse")
	os.MkdirAll(dir, 0o755)
	return dir
}

func (c *Collector) snapshotHours() hoursFile {
	return hoursFile{TrackingSince: c.TrackingSince, Hours: append([]Bucket{}, c.Hours...)}
}

func (c *Collector) snapshotRecent() recentFile {
	f := recentFile{Minutes: append([]Bucket{}, c.Minutes...)}
	if c.curMinRx > 0 || c.curMinTx > 0 {
		f.CurMinute = &Bucket{T: c.curMinStart, Rx: c.curMinRx, Tx: c.curMinTx}
	}
	for net, v := range c.curHourNets {
		if v.rx > 0 || v.tx > 0 {
			f.CurHour = append(f.CurHour, Bucket{T: c.curHourStart, Rx: v.rx, Tx: v.tx, Network: net})
		}
	}
	return f
}

var saveMu sync.Mutex

func writeJSON(name string, v any) {
	saveMu.Lock()
	defer saveMu.Unlock()
	data, err := json.Marshal(v)
	if err != nil {
		return
	}
	tmp := filepath.Join(dataDir(), name+".tmp")
	if os.WriteFile(tmp, data, 0o644) == nil {
		os.Rename(tmp, filepath.Join(dataDir(), name))
	}
}

func (c *Collector) saveHours(f hoursFile)   { writeJSON("hours.json", f) }
func (c *Collector) saveRecent(f recentFile) { writeJSON("recent.json", f) }

// FlushSync is called on shutdown.
func (c *Collector) FlushSync() {
	c.mu.Lock()
	h := c.snapshotHours()
	r := c.snapshotRecent()
	c.mu.Unlock()
	c.saveHours(h)
	c.saveRecent(r)
}

func (c *Collector) load() {
	if data, err := os.ReadFile(filepath.Join(dataDir(), "hours.json")); err == nil {
		var f hoursFile
		if json.Unmarshal(data, &f) == nil {
			c.TrackingSince = f.TrackingSince
			c.Hours = f.Hours
			sort.Slice(c.Hours, func(i, j int) bool { return c.Hours[i].T.Before(c.Hours[j].T) })
		}
	}
	if data, err := os.ReadFile(filepath.Join(dataDir(), "recent.json")); err == nil {
		var f recentFile
		if json.Unmarshal(data, &f) == nil {
			dayCut := time.Now().Add(-24 * time.Hour)
			for _, b := range f.Minutes {
				if !b.T.Before(dayCut) {
					c.Minutes = append(c.Minutes, b)
				}
			}
			if f.CurMinute != nil {
				if f.CurMinute.T.Equal(c.curMinStart) {
					c.curMinRx, c.curMinTx = f.CurMinute.Rx, f.CurMinute.Tx
				} else if !f.CurMinute.T.Before(dayCut) {
					c.Minutes = append(c.Minutes, *f.CurMinute)
				}
			}
			for _, e := range f.CurHour {
				if e.T.Equal(c.curHourStart) {
					v := c.curHourNets[e.Network]
					if v == nil {
						v = &counterF{}
						c.curHourNets[e.Network] = v
					}
					v.rx += e.Rx
					v.tx += e.Tx
				} else {
					c.Hours = append(c.Hours, e)
				}
			}
			sort.Slice(c.Hours, func(i, j int) bool { return c.Hours[i].T.Before(c.Hours[j].T) })
		}
	}
	if c.TrackingSince.IsZero() {
		c.TrackingSince = time.Now()
	}
}
