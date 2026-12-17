// Test-only C wrappers for meow_dial_test.go (Go test files cannot use cgo), compiled only with
// the meow_fdtest tag.

//go:build meow_fdtest

package main

//#include <stdlib.h>
import "C"

import (
	"time"
	"unsafe"
)

// meowTestUpServer makes a server with the C API, as the apps do, and brings it up against
// controlURL (an ephemeral node, its state in dir).
func meowTestUpServer(dir, controlURL, hostname string) (sd int, rc int) {
	s := TsnetNewServer()
	for _, kv := range []struct {
		value string
		set   func(C.int, *C.char) C.int
	}{{dir, TsnetSetDir}, {controlURL, TsnetSetControlURL}, {hostname, TsnetSetHostname}} {
		v := C.CString(kv.value)
		kv.set(s, v)
		C.free(unsafe.Pointer(v))
	}
	TsnetSetEphemeral(s, 1)
	return int(s), int(TsnetUp(s))
}

// meowTestDial dials through TsnetDial, as LibTailscaleNode.dial does.
func meowTestDial(sd int, network, addr string) (rc int, fd int) {
	n, a := C.CString(network), C.CString(addr)
	defer C.free(unsafe.Pointer(n))
	defer C.free(unsafe.Pointer(a))
	var out C.int = -1
	rc = int(TsnetDial(C.int(sd), n, a, &out))
	return rc, int(out)
}

// meowTestErr is the server's last error message (TsnetErrmsg).
func meowTestErr(sd int) string {
	buf := (*C.char)(C.malloc(512))
	defer C.free(unsafe.Pointer(buf))
	if TsnetErrmsg(C.int(sd), buf, 512) != 0 {
		return ""
	}
	return C.GoString(buf)
}

// meowTestSetDialTimeout shortens the dial bound for a test and returns the restore.
func meowTestSetDialTimeout(d time.Duration) func() {
	old := dialTimeout
	dialTimeout = d
	return func() { dialTimeout = old }
}

// meowTestDialTimeout is the bound a TsnetDial uses now.
func meowTestDialTimeout() time.Duration { return dialTimeout }
