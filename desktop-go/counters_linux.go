//go:build linux

package main

import (
	"os"
	"strconv"
	"strings"
)

// readCounters parses /proc/net/dev for physical-ish interfaces.
func readCounters() (map[string]counter, error) {
	data, err := os.ReadFile("/proc/net/dev")
	if err != nil {
		return nil, err
	}
	out := map[string]counter{}
	lines := strings.Split(string(data), "\n")
	for _, line := range lines {
		i := strings.IndexByte(line, ':')
		if i < 0 {
			continue
		}
		name := strings.TrimSpace(line[:i])
		if !relevantIface(name) {
			continue
		}
		fields := strings.Fields(line[i+1:])
		if len(fields) < 10 {
			continue
		}
		rx, _ := strconv.ParseUint(fields[0], 10, 64)
		tx, _ := strconv.ParseUint(fields[8], 10, 64)
		out[name] = counter{rx: rx, tx: tx}
	}
	return out, nil
}

func relevantIface(name string) bool {
	bad := []string{"lo", "docker", "veth", "br-", "virbr", "tun", "tap", "wg", "tailscale", "zt", "vmnet", "dummy", "ifb"}
	for _, b := range bad {
		if name == b || strings.HasPrefix(name, b) {
			return false
		}
	}
	return true
}
