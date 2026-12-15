// Test-only hooks for meow_fd_ownership_test.go. Built only with the meow_fdtest tag
// (scripts/tailscale/test-libtailscale-patches.sh); never part of an app build.

//go:build meow_fdtest

package main

import "C"

import (
	"context"
	"net"
	"os"
	"sync"

	"tailscale.com/tsnet"
)

func meowTestNewConn(s *server, c net.Conn) (int, error) {
	fd, err := newConn(s, c)
	return int(fd), err
}

// meowTestGoSide returns the Go-owned socket of the connection whose tailnet side is c.
func meowTestGoSide(c net.Conn) *os.File {
	conns.mu.Lock()
	defer conns.mu.Unlock()
	for _, tc := range conns.m {
		if tc.c == c {
			return tc.r
		}
	}
	return nil
}

// meowTestListener registers fd as a listener's C side, as TsnetListen does.
func meowTestListener(fd int) func() {
	listeners.mu.Lock()
	if listeners.m == nil {
		listeners.m = map[C.int]*listener{}
	}
	listeners.m[C.int(fd)] = &listener{s: &server{}, m: map[C.int]string{}}
	listeners.mu.Unlock()
	return func() {
		listeners.mu.Lock()
		delete(listeners.m, C.int(fd))
		listeners.mu.Unlock()
	}
}

func meowTestAccept(listenerFd int) (rc int, conn int, remote string) {
	var out C.int
	rc = int(TsnetAccept(C.int(listenerFd), &out))
	if rc != 0 {
		return rc, -1, ""
	}
	listeners.mu.Lock()
	ln := listeners.m[C.int(listenerFd)]
	listeners.mu.Unlock()
	if ln == nil { // torn down meanwhile
		return 0, int(out), ""
	}
	ln.mu.Lock()
	remote = ln.m[out]
	ln.mu.Unlock()
	return 0, int(out), remote
}

func meowTestNewListener(goSide int, ln net.Listener) *listener {
	return &listener{s: &server{}, ln: ln, fd: goSide, m: map[C.int]string{}, users: 2}
}

// meowTestSetListener puts l under number in the listener map (nil removes the entry).
func meowTestSetListener(number int, l *listener) {
	listeners.mu.Lock()
	defer listeners.mu.Unlock()
	if listeners.m == nil {
		listeners.m = map[C.int]*listener{}
	}
	if l == nil {
		delete(listeners.m, C.int(number))
	} else {
		listeners.m[C.int(number)] = l
	}
}

func meowTestListenerAt(number int) *listener {
	listeners.mu.Lock()
	defer listeners.mu.Unlock()
	return listeners.m[C.int(number)]
}

func meowTestCleanup(l *listener, number int) { l.cleanup(C.int(number)) }

// meowTestSendConn sends connFd with remote as the accept loop does (patch 0003).
func meowTestSendConn(l *listener, connFd int, remote string) error {
	return l.sendConn(connFd, remote)
}

// meowTestInFlight returns how many sent connections the listener still holds.
func meowTestInFlight(l *listener) int {
	l.flightMu.Lock()
	defer l.flightMu.Unlock()
	return len(l.inFlight)
}

// meowTestUsers returns how many of the listener's two users have not cleaned up.
func meowTestUsers(l *listener) int {
	l.fdMu.Lock()
	defer l.fdMu.Unlock()
	return l.users
}

// meowTestShut reports whether the listener's socket was shut down.
func meowTestShut(l *listener) bool {
	l.fdMu.Lock()
	defer l.fdMu.Unlock()
	return l.shut
}

func meowTestShutdown(l *listener) { l.shutdown() }

// meowTestBeginReceive and meowTestEndReceive bracket a receive as TsnetAccept does.
func meowTestBeginReceive(l *listener)           { l.beginReceive() }
func meowTestEndReceive(l *listener, seq uint64) { l.endReceive(seq) }

// meowTestHold records fd as the listener's copy of the connection sent as seq.
func meowTestHold(l *listener, seq uint64, fd int) {
	l.flightMu.Lock()
	defer l.flightMu.Unlock()
	if l.inFlight == nil {
		l.inFlight = map[uint64]int{}
	}
	l.inFlight[seq] = fd
}

// meowTestCloseServer registers l's server and closes it with TsnetClose.
func meowTestCloseServer(l *listener) int {
	servers.mu.Lock()
	if servers.m == nil {
		servers.m = map[C.int]*server{}
	}
	sd := C.int(1 << 20)
	servers.m[sd] = l.s
	servers.mu.Unlock()
	return int(TsnetClose(sd))
}

// meowTestHoldReceive takes the listener's receive lock, as an accept under way holds it;
// meowTestReleaseReceive lets the next accept read.
func meowTestHoldReceive(l *listener)    { l.recvMu.Lock() }
func meowTestReleaseReceive(l *listener) { l.recvMu.Unlock() }

// meowTestReceiving returns how many TsnetAccept calls on the listener are under way.
func meowTestReceiving(l *listener) int {
	l.flightMu.Lock()
	defer l.flightMu.Unlock()
	return l.receiving
}

// meowTestSetAcceptRecv makes TsnetAccept read with recv; the returned func restores it.
func meowTestSetAcceptRecv(recv acceptRecvmsg) func() {
	old := acceptRecv
	acceptRecv = recv
	return func() { acceptRecv = old }
}

// meowTestSibling returns a new listener of l's server on goSide, not yet published.
func meowTestSibling(l *listener, goSide int) *listener {
	return &listener{s: l.s, fd: goSide, m: map[C.int]string{}, users: 2}
}

// meowTestPublish publishes l under number, as TsnetListen does; false if its server was closed.
func meowTestPublish(l *listener, number int) bool { return l.publish(C.int(number)) }

// meowTestBeginStart asks to start l's server, as TsnetListen does before it listens.
func meowTestBeginStart(l *listener) bool { return l.s.beginStart() }

// meowTestNewServer makes a server with TsnetNewServer, its state in dir; never started here.
func meowTestNewServer(dir string) int {
	sd := TsnetNewServer()
	TsnetSetDir(sd, C.CString(dir))
	return int(sd)
}

func meowTestListen(sd int, network, addr string) int {
	var out C.int
	return int(TsnetListen(C.int(sd), C.CString(network), C.CString(addr), &out))
}

func meowTestClose(sd int) int { return int(TsnetClose(C.int(sd))) }

// meowTestUpContext returns the context TsnetUp would wait with.
func meowTestUpContext(sd int) context.Context { return getServer(C.int(sd)).ctx }

// meowTestGatedServer returns a registered server (never started) and its number.
func meowTestGatedServer() (*server, int) {
	s := &server{s: &tsnet.Server{}}
	s.idle = sync.NewCond(&s.mu)
	servers.mu.Lock()
	defer servers.mu.Unlock()
	if servers.m == nil {
		servers.m = map[C.int]*server{}
	}
	sd := C.int(1<<20 + 1)
	servers.m[sd] = s
	return s, int(sd)
}

func meowTestEnterStart(s *server) bool { return s.beginStart() }
func meowTestLeaveStart(s *server)      { s.endStart() }
