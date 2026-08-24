//go:build windows

package main

import (
	"fmt"
	"os"
	"syscall"
	"time"
	"unsafe"
)

var (
	user32   = syscall.NewLazyDLL("user32.dll")
	shell32  = syscall.NewLazyDLL("shell32.dll")
	kernel32 = syscall.NewLazyDLL("kernel32.dll")

	pRegisterClassExW = user32.NewProc("RegisterClassExW")
	pCreateWindowExW  = user32.NewProc("CreateWindowExW")
	pDefWindowProcW   = user32.NewProc("DefWindowProcW")
	pGetMessageW      = user32.NewProc("GetMessageW")
	pTranslateMessage = user32.NewProc("TranslateMessage")
	pDispatchMessageW = user32.NewProc("DispatchMessageW")
	pCreatePopupMenu  = user32.NewProc("CreatePopupMenu")
	pAppendMenuW      = user32.NewProc("AppendMenuW")
	pTrackPopupMenu   = user32.NewProc("TrackPopupMenu")
	pGetCursorPos     = user32.NewProc("GetCursorPos")
	pSetForegroundWnd = user32.NewProc("SetForegroundWindow")
	pPostQuitMessage  = user32.NewProc("PostQuitMessage")
	pLoadIconW        = user32.NewProc("LoadIconW")
	pDestroyMenu      = user32.NewProc("DestroyMenu")
	pShellNotifyIconW = shell32.NewProc("Shell_NotifyIconW")
	pGetModuleHandleW = kernel32.NewProc("GetModuleHandleW")
	pShellExecuteW    = shell32.NewProc("ShellExecuteW")
)

const (
	wmApp       = 0x8000
	wmTrayMsg   = wmApp + 1
	wmCommand   = 0x0111
	wmDestroy   = 0x0002
	wmLButtonUp = 0x0202
	wmRButtonUp = 0x0205
	nifMessage  = 0x1
	nifIcon     = 0x2
	nifTip      = 0x4
	nimAdd      = 0x0
	nimModify   = 0x1
	nimDelete   = 0x2
	idiApp      = 32512
	mfString    = 0x0
	tpmRightBtn = 0x2
	tpmRetCmd   = 0x100
	cmdOpen     = 1
	cmdQuit     = 2
)

type notifyIconData struct {
	CbSize           uint32
	HWnd             uintptr
	UID              uint32
	UFlags           uint32
	UCallbackMessage uint32
	HIcon            uintptr
	SzTip            [128]uint16
	// trailing fields of the modern struct, zeroed
	DwState      uint32
	DwStateMask  uint32
	SzInfo       [256]uint16
	UVersion     uint32
	SzInfoTitle  [64]uint16
	DwInfoFlags  uint32
	GuidItem     [16]byte
	HBalloonIcon uintptr
}

type wndClassEx struct {
	CbSize        uint32
	Style         uint32
	LpfnWndProc   uintptr
	CbClsExtra    int32
	CbWndExtra    int32
	HInstance     uintptr
	HIcon         uintptr
	HCursor       uintptr
	HbrBackground uintptr
	LpszMenuName  *uint16
	LpszClassName *uint16
	HIconSm       uintptr
}

type point struct{ X, Y int32 }

type msgStruct struct {
	HWnd    uintptr
	Message uint32
	WParam  uintptr
	LParam  uintptr
	Time    uint32
	Pt      point
}

var trayHwnd uintptr
var nid notifyIconData

func openBrowser(url string) {
	u, _ := syscall.UTF16PtrFromString(url)
	verb, _ := syscall.UTF16PtrFromString("open")
	pShellExecuteW.Call(0, uintptr(unsafe.Pointer(verb)), uintptr(unsafe.Pointer(u)), 0, 0, 1)
}

func setTip(text string) {
	if trayHwnd == 0 {
		return
	}
	u, err := syscall.UTF16FromString(text)
	if err != nil {
		return
	}
	for i := range nid.SzTip {
		nid.SzTip[i] = 0
	}
	copy(nid.SzTip[:], u)
	nid.UFlags = nifTip
	pShellNotifyIconW.Call(nimModify, uintptr(unsafe.Pointer(&nid)))
}

func wndProc(hwnd uintptr, msg uint32, wparam, lparam uintptr) uintptr {
	switch msg {
	case wmTrayMsg:
		switch lparam & 0xffff {
		case wmLButtonUp:
			openBrowser("http://" + listenAddr)
		case wmRButtonUp:
			showMenu(hwnd)
		}
		return 0
	case wmDestroy:
		nid.UFlags = 0
		pShellNotifyIconW.Call(nimDelete, uintptr(unsafe.Pointer(&nid)))
		pPostQuitMessage.Call(0)
		return 0
	}
	ret, _, _ := pDefWindowProcW.Call(hwnd, uintptr(msg), wparam, lparam)
	return ret
}

func showMenu(hwnd uintptr) {
	menu, _, _ := pCreatePopupMenu.Call()
	open, _ := syscall.UTF16PtrFromString("Open NetPulse")
	quit, _ := syscall.UTF16PtrFromString("Quit NetPulse")
	pAppendMenuW.Call(menu, mfString, cmdOpen, uintptr(unsafe.Pointer(open)))
	pAppendMenuW.Call(menu, mfString, cmdQuit, uintptr(unsafe.Pointer(quit)))
	var pt point
	pGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
	pSetForegroundWnd.Call(hwnd)
	cmd, _, _ := pTrackPopupMenu.Call(menu, tpmRightBtn|tpmRetCmd, uintptr(pt.X), uintptr(pt.Y), 0, hwnd, 0)
	pDestroyMenu.Call(menu)
	switch cmd {
	case cmdOpen:
		openBrowser("http://" + listenAddr)
	case cmdQuit:
		globalCollector.FlushSync()
		os.Exit(0)
	}
}

var globalCollector *Collector

func runTray(c *Collector) {
	globalCollector = c
	hInst, _, _ := pGetModuleHandleW.Call(0)
	className, _ := syscall.UTF16PtrFromString("NetPulseTray")

	wc := wndClassEx{
		CbSize:        uint32(unsafe.Sizeof(wndClassEx{})),
		LpfnWndProc:   syscall.NewCallback(wndProc),
		HInstance:     hInst,
		LpszClassName: className,
	}
	pRegisterClassExW.Call(uintptr(unsafe.Pointer(&wc)))

	title, _ := syscall.UTF16PtrFromString("NetPulse")
	hwnd, _, _ := pCreateWindowExW.Call(0, uintptr(unsafe.Pointer(className)), uintptr(unsafe.Pointer(title)),
		0, 0, 0, 0, 0, 0, 0, hInst, 0)
	trayHwnd = hwnd

	icon, _, _ := pLoadIconW.Call(0, idiApp)
	nid = notifyIconData{
		CbSize:           uint32(unsafe.Sizeof(notifyIconData{})),
		HWnd:             hwnd,
		UID:              1,
		UFlags:           nifMessage | nifIcon | nifTip,
		UCallbackMessage: wmTrayMsg,
		HIcon:            icon,
	}
	tip, _ := syscall.UTF16FromString("NetPulse")
	copy(nid.SzTip[:], tip)
	pShellNotifyIconW.Call(nimAdd, uintptr(unsafe.Pointer(&nid)))

	// Tooltip updater: live speeds on hover.
	go func() {
		for {
			time.Sleep(time.Second)
			c.mu.Lock()
			d, u := c.DownSpeed, c.UpSpeed
			c.mu.Unlock()
			setTip(fmt.Sprintf("NetPulse   ↓ %s   ↑ %s", fmtSpeed(d), fmtSpeed(u)))
		}
	}()

	var m msgStruct
	for {
		ret, _, _ := pGetMessageW.Call(uintptr(unsafe.Pointer(&m)), 0, 0, 0)
		if int32(ret) <= 0 {
			return
		}
		pTranslateMessage.Call(uintptr(unsafe.Pointer(&m)))
		pDispatchMessageW.Call(uintptr(unsafe.Pointer(&m)))
	}
}

func fmtSpeed(b float64) string {
	switch {
	case b < 1024:
		return fmt.Sprintf("%.0f B/s", b)
	case b < 1024*1024:
		return fmt.Sprintf("%.0f KB/s", b/1024)
	case b < 1024*1024*1024:
		return fmt.Sprintf("%.1f MB/s", b/1048576)
	default:
		return fmt.Sprintf("%.1f GB/s", b/1073741824)
	}
}
