package main

import (
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"
)

const listenAddr = "127.0.0.1:8642"

func main() {
	noBrowser := flag.Bool("no-browser", false, "do not open the dashboard in a browser on start")
	flag.Parse()

	col := NewCollector()
	st := &SpeedTest{SpeedResult: SpeedResult{Phase: "idle"}}
	hist := NewTestHistory()
	st.onDone = func(res SpeedResult) {
		col.mu.Lock()
		label := col.netInfo.TrafficLabel
		col.mu.Unlock()
		hist.Add(TestRec{
			T: time.Now(), Net: label,
			Down: res.DownMbps, Up: res.UpMbps,
			Ping: res.PingMs, Jitter: res.JitterMs,
			LDown: res.LoadDown, LUp: res.LoadUp,
			Server: res.Server,
		})
	}
	srv := &Server{col: col, st: st, hist: hist}

	go col.Run()

	// Save on shutdown.
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, os.Interrupt, syscall.SIGTERM)
	go func() {
		<-sig
		col.FlushSync()
		os.Exit(0)
	}()

	go func() {
		if err := srv.Serve(listenAddr); err != nil {
			fmt.Fprintln(os.Stderr, "NetPulse: web server:", err)
			os.Exit(1)
		}
	}()

	if !*noBrowser {
		openBrowser("http://" + listenAddr)
	}

	runTray(col) // blocks; on platforms without a tray it just sleeps forever
}
