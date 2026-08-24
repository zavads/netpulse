//go:build windows

package main

import (
	"fmt"
	"syscall"
	"unsafe"
)

var (
	iphlpapi      = syscall.NewLazyDLL("iphlpapi.dll")
	procGetIfTbl  = iphlpapi.NewProc("GetIfTable")
	procBestIface = iphlpapi.NewProc("GetBestInterface")
)

const maxIfNameLen = 256

// MIB_IFROW — the classic, layout-stable interface row (32-bit octet counters;
// per-tick uint32 deltas make wraparound harmless).
type mibIfRow struct {
	Name            [maxIfNameLen]uint16
	Index           uint32
	Type            uint32
	Mtu             uint32
	Speed           uint32
	PhysAddrLen     uint32
	PhysAddr        [8]byte
	AdminStatus     uint32
	OperStatus      uint32
	LastChange      uint32
	InOctets        uint32
	InUcastPkts     uint32
	InNUcastPkts    uint32
	InDiscards      uint32
	InErrors        uint32
	InUnknownProtos uint32
	OutOctets       uint32
	OutUcastPkts    uint32
	OutNUcastPkts   uint32
	OutDiscards     uint32
	OutErrors       uint32
	OutQLen         uint32
	DescrLen        uint32
	Descr           [256]byte
}

const (
	ifTypeEthernet = 6
	ifTypeWifi     = 71
	ifTypePPP      = 23
	ifOperUp       = 1 // MIB_IF_OPER_STATUS_OPERATIONAL in old table is 5; be permissive
)

// readCounters returns cumulative per-interface byte counters.
// Values are uint32 from GetIfTable widened to uint64; deltas are computed
// in uint32 space by the caller-side subtraction (we widen after masking).
func readCounters() (map[string]counter, error) {
	size := uint32(0)
	procGetIfTbl.Call(0, uintptr(unsafe.Pointer(&size)), 1)
	if size == 0 {
		return nil, fmt.Errorf("GetIfTable size query failed")
	}
	buf := make([]byte, size)
	ret, _, _ := procGetIfTbl.Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&size)), 1)
	if ret != 0 {
		return nil, fmt.Errorf("GetIfTable failed: %d", ret)
	}
	num := *(*uint32)(unsafe.Pointer(&buf[0]))
	rowSize := unsafe.Sizeof(mibIfRow{})
	out := map[string]counter{}
	base := uintptr(unsafe.Pointer(&buf[0])) + unsafe.Sizeof(num)
	// The table array is aligned after the DWORD count; rows start at offset 4.
	for i := uintptr(0); i < uintptr(num); i++ {
		row := (*mibIfRow)(unsafe.Pointer(base + i*rowSize))
		if row.Type != ifTypeEthernet && row.Type != ifTypeWifi && row.Type != ifTypePPP {
			continue
		}
		descr := string(row.Descr[:min(int(row.DescrLen), len(row.Descr))])
		if containsAny(descr, "Loopback", "isatap", "Teredo", "Bluetooth", "VirtualBox", "VMware", "Hyper-V", "WSL", "TAP-", "WireGuard") {
			continue
		}
		key := fmt.Sprintf("if%d", row.Index)
		c := out[key]
		c.rx += uint64(row.InOctets)
		c.tx += uint64(row.OutOctets)
		out[key] = c
	}
	return out, nil
}

func containsAny(s string, subs ...string) bool {
	for _, sub := range subs {
		if len(sub) > 0 && indexFold(s, sub) >= 0 {
			return true
		}
	}
	return false
}

func indexFold(s, sub string) int {
	n, m := len(s), len(sub)
	for i := 0; i+m <= n; i++ {
		ok := true
		for j := 0; j < m; j++ {
			a, b := s[i+j], sub[j]
			if 'A' <= a && a <= 'Z' {
				a += 32
			}
			if 'A' <= b && b <= 'Z' {
				b += 32
			}
			if a != b {
				ok = false
				break
			}
		}
		if ok {
			return i
		}
	}
	return -1
}

func min(a, b int) int {
	if a < b {
		return a
	}
	return b
}
