//go:build windows

package main

import (
	"net"
	"os/exec"
	"strings"
	"syscall"
	"unsafe"
)

func detectNetwork() NetInfo {
	ni := NetInfo{Kind: "offline", Name: "No connection", TrafficLabel: "Unknown"}

	idx, ok := bestInterfaceIndex()
	if !ok {
		return ni
	}
	typ, descr := ifaceInfo(idx)
	ni.Iface = descr
	ni.LocalIP = localIPByIndex(idx)
	ni.Gateway = defaultGateway()

	switch typ {
	case ifTypeWifi:
		ni.Kind = "wifi"
		ni.Name = wifiSSID()
		if ni.Name == "" {
			ni.Name = "Wi-Fi"
		}
	case ifTypePPP:
		ni.Kind = "mobile"
		ni.Name = "Cellular"
	default:
		ni.Kind = "lan"
		ni.Name = descr
	}
	ni.TrafficLabel = buildLabel(ni.Kind, ni.Name)
	return ni
}

func bestInterfaceIndex() (uint32, bool) {
	// 8.8.8.8 in network byte order as a DWORD (little-endian arg).
	dest := uintptr(0x08080808)
	var idx uint32
	ret, _, _ := procBestIface.Call(dest, uintptr(unsafe.Pointer(&idx)))
	return idx, ret == 0
}

func ifaceInfo(index uint32) (typ uint32, descr string) {
	size := uint32(0)
	procGetIfTbl.Call(0, uintptr(unsafe.Pointer(&size)), 1)
	if size == 0 {
		return 0, ""
	}
	buf := make([]byte, size)
	ret, _, _ := procGetIfTbl.Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&size)), 1)
	if ret != 0 {
		return 0, ""
	}
	num := *(*uint32)(unsafe.Pointer(&buf[0]))
	rowSize := unsafe.Sizeof(mibIfRow{})
	base := uintptr(unsafe.Pointer(&buf[0])) + 4
	for i := uintptr(0); i < uintptr(num); i++ {
		row := (*mibIfRow)(unsafe.Pointer(base + i*rowSize))
		if row.Index == index {
			return row.Type, strings.TrimRight(string(row.Descr[:min(int(row.DescrLen), len(row.Descr))]), "\x00 ")
		}
	}
	return 0, ""
}

func localIPByIndex(index uint32) string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return ""
	}
	for _, ifc := range ifaces {
		if uint32(ifc.Index) != index {
			continue
		}
		addrs, _ := ifc.Addrs()
		for _, a := range addrs {
			if ipn, ok := a.(*net.IPNet); ok && ipn.IP.To4() != nil {
				return ipn.IP.String()
			}
		}
	}
	return ""
}

var cachedSSID struct {
	val   string
	count int
}

// wifiSSID shells out to netsh, but only every ~6th call (netinfo polls every 5 s).
func wifiSSID() string {
	if cachedSSID.count > 0 {
		cachedSSID.count--
		return cachedSSID.val
	}
	cachedSSID.count = 5
	out, err := runHidden("netsh", "wlan", "show", "interfaces")
	if err != nil {
		return cachedSSID.val
	}
	for _, line := range strings.Split(out, "\n") {
		l := strings.TrimSpace(line)
		if strings.HasPrefix(l, "SSID") && !strings.HasPrefix(l, "SSID B") && strings.Contains(l, ":") {
			cachedSSID.val = strings.TrimSpace(l[strings.Index(l, ":")+1:])
			return cachedSSID.val
		}
	}
	return cachedSSID.val
}

var cachedGW struct {
	val   string
	count int
}

func defaultGateway() string {
	if cachedGW.count > 0 {
		cachedGW.count--
		return cachedGW.val
	}
	cachedGW.count = 11
	out, err := runHidden("route", "print", "0.0.0.0")
	if err != nil {
		return cachedGW.val
	}
	for _, line := range strings.Split(out, "\n") {
		f := strings.Fields(line)
		if len(f) >= 3 && f[0] == "0.0.0.0" && f[1] == "0.0.0.0" {
			cachedGW.val = f[2]
			return cachedGW.val
		}
	}
	return cachedGW.val
}

func runHidden(name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	out, err := cmd.Output()
	return string(out), err
}
