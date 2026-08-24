package main

// NetInfo describes the current connection.
type NetInfo struct {
	Kind         string `json:"kind"`  // wifi | lan | mobile | offline | unknown
	Name         string `json:"name"`  // SSID or adapter name
	Iface        string `json:"iface"` // interface name
	LocalIP      string `json:"localIP"`
	Gateway      string `json:"gateway"`
	TrafficLabel string `json:"trafficLabel"` // "Wi-Fi · SSID", "LAN · adapter", ...
}

func buildLabel(kind, name string) string {
	switch kind {
	case "wifi":
		if name == "" {
			return "Wi-Fi"
		}
		return "Wi-Fi · " + name
	case "lan":
		if name == "" {
			return "LAN"
		}
		return "LAN · " + name
	case "mobile":
		return "Cellular"
	case "offline":
		return "Unknown"
	default:
		if name != "" {
			return name
		}
		return "Network"
	}
}
