//go:build linux

package main

import (
	"encoding/hex"
	"net"
	"os"
	"os/exec"
	"strings"
)

func detectNetwork() NetInfo {
	ni := NetInfo{Kind: "offline", Name: "No connection"}

	iface, gw := defaultRoute()
	if iface == "" {
		ni.TrafficLabel = "Unknown"
		return ni
	}
	ni.Iface = iface
	ni.Gateway = gw
	ni.LocalIP = localIP(iface)

	if isWireless(iface) {
		ni.Kind = "wifi"
		ni.Name = ssid(iface)
		if ni.Name == "" {
			ni.Name = "Wi-Fi"
		}
	} else if strings.HasPrefix(iface, "ww") || strings.HasPrefix(iface, "ppp") {
		ni.Kind = "mobile"
		ni.Name = "Cellular"
	} else {
		ni.Kind = "lan"
		ni.Name = iface
	}
	ni.TrafficLabel = buildLabel(ni.Kind, map[bool]string{true: ni.Name, false: ni.Name}[true])
	if ni.Kind == "wifi" && ni.Name == "Wi-Fi" {
		ni.TrafficLabel = "Wi-Fi"
	}
	return ni
}

// defaultRoute parses /proc/net/route for the default gateway.
func defaultRoute() (iface, gw string) {
	data, err := os.ReadFile("/proc/net/route")
	if err != nil {
		return "", ""
	}
	for _, line := range strings.Split(string(data), "\n")[1:] {
		f := strings.Fields(line)
		if len(f) < 3 || f[1] != "00000000" {
			continue
		}
		iface = f[0]
		if b, err := hex.DecodeString(f[2]); err == nil && len(b) == 4 {
			gw = net.IPv4(b[3], b[2], b[1], b[0]).String()
		}
		return iface, gw
	}
	return "", ""
}

func localIP(iface string) string {
	ifc, err := net.InterfaceByName(iface)
	if err != nil {
		return ""
	}
	addrs, _ := ifc.Addrs()
	for _, a := range addrs {
		if ipn, ok := a.(*net.IPNet); ok && ipn.IP.To4() != nil {
			return ipn.IP.String()
		}
	}
	for _, a := range addrs {
		if ipn, ok := a.(*net.IPNet); ok && !ipn.IP.IsLinkLocalUnicast() {
			return ipn.IP.String()
		}
	}
	return ""
}

func isWireless(iface string) bool {
	_, err := os.Stat("/sys/class/net/" + iface + "/wireless")
	return err == nil
}

func ssid(iface string) string {
	if out, err := exec.Command("iwgetid", "-r", iface).Output(); err == nil {
		return strings.TrimSpace(string(out))
	}
	if out, err := exec.Command("nmcli", "-t", "-f", "active,ssid", "dev", "wifi").Output(); err == nil {
		for _, line := range strings.Split(string(out), "\n") {
			if strings.HasPrefix(line, "yes:") {
				return strings.TrimPrefix(line, "yes:")
			}
		}
	}
	return ""
}
