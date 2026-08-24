//go:build !windows

package main

import (
	"os/exec"
	"time"
)

func runTray(c *Collector) {
	for {
		time.Sleep(time.Hour)
	}
}

func openBrowser(url string) {
	exec.Command("xdg-open", url).Start()
}
