package main

import (
	"context"
	"crypto/rand"
	"io"
	"math"
	"net/http"
	"sort"
	"strings"
	"sync"
	"time"
)

// SpeedTest mirrors the macOS app: ping (best of 8), jitter, chunked download,
// chunked upload, loaded latency during both, Cloudflare colo + public IP.
type SpeedResult struct {
	Phase    string     `json:"phase"` // idle | ping | download | upload | failed
	PingMs   *float64   `json:"pingMs"`
	JitterMs *float64   `json:"jitterMs"`
	DownMbps *float64   `json:"downMbps"`
	UpMbps   *float64   `json:"upMbps"`
	LoadDown *float64   `json:"loadedDownMs"`
	LoadUp   *float64   `json:"loadedUpMs"`
	Server   string     `json:"server"`
	ClientIP string     `json:"clientIP"`
	DataUsed float64    `json:"dataUsedBytes"`
	LastRun  *time.Time `json:"lastRun"`
}

type SpeedTest struct {
	mu sync.Mutex
	SpeedResult
	cancelRun context.CancelFunc
	// onDone is called with the final snapshot after a successful run.
	onDone func(SpeedResult)
}

const (
	pingURL  = "https://speed.cloudflare.com/__down?bytes=0"
	downURL  = "https://speed.cloudflare.com/__down?bytes=50000000" // >50 MB → 403
	upURL    = "https://speed.cloudflare.com/__up"
	traceURL = "https://speed.cloudflare.com/cdn-cgi/trace"
)

var stClient = &http.Client{Timeout: 20 * time.Second}

func (s *SpeedTest) Snapshot() SpeedResult {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.SpeedResult
}

func (s *SpeedTest) set(f func(*SpeedTest)) {
	s.mu.Lock()
	f(s)
	s.mu.Unlock()
}

func (s *SpeedTest) Running() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.Phase == "ping" || s.Phase == "download" || s.Phase == "upload"
}

func (s *SpeedTest) Cancel() {
	s.mu.Lock()
	c := s.cancelRun
	s.mu.Unlock()
	if c != nil {
		c()
	}
}

func (s *SpeedTest) Start() {
	if s.Running() {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	s.set(func(t *SpeedTest) {
		t.Phase = "ping"
		t.PingMs, t.JitterMs, t.DownMbps, t.UpMbps = nil, nil, nil, nil
		t.LoadDown, t.LoadUp = nil, nil
		t.Server, t.ClientIP = "", ""
		t.DataUsed = 0
		t.cancelRun = cancel
	})
	go s.run(ctx)
}

func (s *SpeedTest) run(ctx context.Context) {
	defer func() {
		s.set(func(t *SpeedTest) {
			if t.Phase != "failed" {
				t.Phase = "idle"
			}
			now := time.Now()
			t.LastRun = &now
			t.cancelRun = nil
		})
		res := s.Snapshot()
		// Record only full, uncancelled runs.
		if ctx.Err() == nil && res.Phase == "idle" &&
			(res.DownMbps != nil || res.UpMbps != nil) && s.onDone != nil {
			s.onDone(res)
		}
	}()

	s.fetchTrace(ctx)

	// Ping: warm-up + 8 measured round-trips.
	fetch(ctx, pingURL)
	var pings []float64
	for i := 0; i < 8; i++ {
		if ctx.Err() != nil {
			return
		}
		t0 := time.Now()
		if fetch(ctx, pingURL) == nil {
			pings = append(pings, float64(time.Since(t0).Microseconds())/1000)
		}
	}
	if len(pings) > 0 {
		best := pings[0]
		for _, p := range pings {
			best = math.Min(best, p)
		}
		jitter := 0.0
		for i := 1; i < len(pings); i++ {
			jitter += math.Abs(pings[i] - pings[i-1])
		}
		if len(pings) > 1 {
			jitter /= float64(len(pings) - 1)
		}
		s.set(func(t *SpeedTest) { t.PingMs = &best; t.JitterMs = &jitter })
	}

	if ctx.Err() != nil {
		return
	}
	s.set(func(t *SpeedTest) { t.Phase = "download" })
	loadCtx, stopLoad := context.WithCancel(ctx)
	loadCh := loadedPinger(loadCtx)
	down, downBytes := s.measureDownload(ctx)
	stopLoad()
	loadedDown := median(<-loadCh)
	s.set(func(t *SpeedTest) {
		t.DownMbps = down
		t.LoadDown = loadedDown
		t.DataUsed += downBytes
	})

	if ctx.Err() != nil {
		return
	}
	s.set(func(t *SpeedTest) { t.Phase = "upload" })
	loadCtx2, stopLoad2 := context.WithCancel(ctx)
	loadCh2 := loadedPinger(loadCtx2)
	up, upBytes := s.measureUpload(ctx)
	stopLoad2()
	loadedUp := median(<-loadCh2)
	s.set(func(t *SpeedTest) {
		t.UpMbps = up
		t.LoadUp = loadedUp
		t.DataUsed += upBytes
	})

	s.set(func(t *SpeedTest) {
		if t.DownMbps == nil && t.UpMbps == nil {
			t.Phase = "failed"
		}
	})
}

func fetch(ctx context.Context, url string) error {
	req, _ := http.NewRequestWithContext(ctx, "GET", url, nil)
	resp, err := stClient.Do(req)
	if err != nil {
		return err
	}
	io.Copy(io.Discard, resp.Body)
	resp.Body.Close()
	return nil
}

func (s *SpeedTest) fetchTrace(ctx context.Context) {
	req, _ := http.NewRequestWithContext(ctx, "GET", traceURL, nil)
	resp, err := stClient.Do(req)
	if err != nil {
		return
	}
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 8192))
	resp.Body.Close()
	var colo, ip string
	for _, line := range strings.Split(string(body), "\n") {
		if v, ok := strings.CutPrefix(line, "colo="); ok {
			colo = v
		}
		if v, ok := strings.CutPrefix(line, "ip="); ok {
			ip = v
		}
	}
	s.set(func(t *SpeedTest) {
		if colo != "" {
			t.Server = colo + " · Cloudflare"
		}
		t.ClientIP = ip
	})
}

func loadedPinger(ctx context.Context) <-chan []float64 {
	ch := make(chan []float64, 1)
	go func() {
		var arr []float64
		for ctx.Err() == nil {
			t0 := time.Now()
			if fetch(ctx, pingURL) == nil && ctx.Err() == nil {
				arr = append(arr, float64(time.Since(t0).Microseconds())/1000)
			}
			select {
			case <-ctx.Done():
			case <-time.After(400 * time.Millisecond):
			}
		}
		ch <- arr
	}()
	return ch
}

func median(v []float64) *float64 {
	if len(v) == 0 {
		return nil
	}
	sort.Float64s(v)
	m := v[len(v)/2]
	if len(v)%2 == 0 {
		m = (v[len(v)/2-1] + v[len(v)/2]) / 2
	}
	return &m
}

// measureDownload streams 50 MB chunks for up to 8 s of transfer time,
// clocked from the first received byte.
func (s *SpeedTest) measureDownload(ctx context.Context) (*float64, float64) {
	var bytes int64
	var started time.Time
	deadline := time.Now().Add(30 * time.Second) // hard safety
	capDur := 8 * time.Second
	buf := make([]byte, 128*1024)

	for time.Now().Before(deadline) && ctx.Err() == nil {
		if !started.IsZero() && time.Since(started) >= capDur {
			break
		}
		req, _ := http.NewRequestWithContext(ctx, "GET", downURL, nil)
		resp, err := stClient.Do(req)
		if err != nil {
			break
		}
		reqStart := time.Now()
		reqBytes := int64(0)
		for {
			n, rerr := resp.Body.Read(buf)
			if n > 0 {
				if started.IsZero() {
					started = time.Now()
				}
				bytes += int64(n)
				reqBytes += int64(n)
				s.pushLive(true, bytes, started)
			}
			if !started.IsZero() && time.Since(started) >= capDur {
				break
			}
			if rerr != nil {
				break
			}
		}
		resp.Body.Close()
		if reqBytes < 10_000 && time.Since(reqStart) < 500*time.Millisecond {
			break // server refusing — don't hammer it
		}
	}
	if started.IsZero() {
		return nil, 0
	}
	elapsed := time.Since(started).Seconds()
	if elapsed < 1 || bytes < 30_000 {
		return nil, float64(bytes)
	}
	mbps := float64(bytes) * 8 / elapsed / 1e6
	return &mbps, float64(bytes)
}

type countingReader struct {
	data   []byte
	pos    int
	onRead func(n int)
}

func (r *countingReader) Read(p []byte) (int, error) {
	if r.pos >= len(r.data) {
		return 0, io.EOF
	}
	n := copy(p, r.data[r.pos:])
	r.pos += n
	if r.onRead != nil {
		r.onRead(n)
	}
	return n, nil
}

// measureUpload POSTs a reusable 16 MB random buffer for up to 6 s.
func (s *SpeedTest) measureUpload(ctx context.Context) (*float64, float64) {
	chunk := make([]byte, 16*1024*1024)
	rand.Read(chunk)
	var bytes int64
	var started time.Time
	capDur := 6 * time.Second
	deadline := time.Now().Add(25 * time.Second)

	for time.Now().Before(deadline) && ctx.Err() == nil {
		if !started.IsZero() && time.Since(started) >= capDur {
			break
		}
		reqCtx, cancel := context.WithCancel(ctx)
		body := &countingReader{data: chunk, onRead: func(n int) {
			if started.IsZero() {
				started = time.Now()
			}
			bytes += int64(n)
			s.pushLive(false, bytes, started)
			if time.Since(started) >= capDur {
				cancel()
			}
		}}
		req, _ := http.NewRequestWithContext(reqCtx, "POST", upURL, body)
		req.ContentLength = int64(len(chunk))
		reqStart := time.Now()
		before := bytes
		resp, err := stClient.Do(req)
		if err == nil {
			io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
		}
		cancel()
		if bytes-before < 10_000 && time.Since(reqStart) < 500*time.Millisecond {
			break
		}
	}
	if started.IsZero() {
		return nil, 0
	}
	elapsed := time.Since(started).Seconds()
	if elapsed < 1 || bytes < 30_000 {
		return nil, float64(bytes)
	}
	mbps := float64(bytes) * 8 / elapsed / 1e6
	return &mbps, float64(bytes)
}

var lastLive time.Time

func (s *SpeedTest) pushLive(down bool, bytes int64, started time.Time) {
	if time.Since(lastLive) < 250*time.Millisecond {
		return
	}
	lastLive = time.Now()
	elapsed := math.Max(time.Since(started).Seconds(), 0.05)
	mbps := float64(bytes) * 8 / elapsed / 1e6
	s.set(func(t *SpeedTest) {
		if down {
			t.DownMbps = &mbps
		} else {
			t.UpMbps = &mbps
		}
	})
}
