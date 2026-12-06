// Regression tests for ../0003-accept-in-flight.patch (review R-009), against real sockets.
//
// The accept loop passes each connection to C over the listener socketpair (SCM_RIGHTS). If it
// closes its own descriptor right after sendmsg, the connection's only reference is the message
// in transit, and Darwin's in-flight descriptor collector (unp_gc, scheduled whenever a Unix
// socket closes while descriptors are in flight anywhere on the system) can flush the socket
// while recvmsg installs it: C then reads EOF from a live connection. Upstream's
// TestGetRemoteAddr fails this way ("conn N: short read: 0").

//go:build meow_fdtest

package main

import (
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
)

type testListener struct {
	l      *listener
	cSide  int
	number int
}

func newTestListener(t *testing.T) testListener {
	t.Helper()
	pair, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	l := meowTestNewListener(pair[1], nil)
	meowTestSetListener(pair[0], l)
	t.Cleanup(func() {
		meowTestSetListener(pair[0], nil)
		syscall.Close(pair[0])
	})
	return testListener{l: l, cSide: pair[0], number: pair[0]}
}

// Deterministic: the accept loop keeps its descriptor until C has received the connection, then
// lets it go, so the connection is never referenced by the message in transit alone.
func TestASentConnectionIsHeldUntilCHasIt(t *testing.T) {
	tl := newTestListener(t)
	conn, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(conn[1])
	want, _ := socketID(conn[0])
	if err := meowTestSendConn(tl.l, conn[0], "100.64.0.9"); err != nil {
		t.Fatal(err)
	}
	if got, err := socketID(conn[0]); err != nil || got != want {
		t.Fatal("the accept loop let go of a connection C has not received")
	}
	if n := meowTestInFlight(tl.l); n != 1 {
		t.Fatalf("in flight: %d, want 1", n)
	}
	rc, fd, remote := meowTestAccept(tl.number)
	if rc != 0 {
		t.Fatalf("accept: %d", rc)
	}
	defer syscall.Close(fd)
	if got, _ := socketID(fd); got != want || remote != "100.64.0.9" {
		t.Fatalf("accepted %v %q, want %v %q", got, remote, want, "100.64.0.9")
	}
	if n := meowTestInFlight(tl.l); n != 0 {
		t.Fatalf("in flight after accept: %d, want 0 (leak)", n)
	}
	if got, err := socketID(conn[0]); err == nil && got == want {
		t.Fatal("the accept loop's descriptor stayed open after C received the connection (leak)")
	}
}

// Kernel-level: accepted connections stay readable while other Unix sockets close. On the
// unpatched send path (close right after sendmsg) about 0.5 % of these accepts read EOF on
// Apple silicon (measured 2026-12-06), so 20,000 rounds fail with near certainty.
func TestAcceptedConnectionsSurviveConcurrentUnixSocketCloses(t *testing.T) {
	tl := newTestListener(t)
	var stop atomic.Bool
	var wg sync.WaitGroup
	for range 2 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for !stop.Load() {
				if p, err := socketpair(); err == nil {
					syscall.Close(p[0])
					syscall.Close(p[1])
				}
			}
		}()
	}
	defer func() { stop.Store(true); wg.Wait() }()

	const rounds = 20000
	eof := 0
	for i := range rounds {
		conn, err := socketpair()
		if err != nil {
			t.Fatal(err)
		}
		if err := meowTestSendConn(tl.l, conn[0], "100.64.0.9"); err != nil {
			t.Fatal(err)
		}
		rc, fd, _ := meowTestAccept(tl.number)
		if rc != 0 {
			t.Fatalf("round %d: accept: %d", i, rc)
		}
		var b [1]byte
		n, _, err := syscall.Recvfrom(fd, b[:], syscall.MSG_DONTWAIT)
		if n == 0 && err == nil {
			eof++ // EOF although the peer is open and never shut down
		} else if err != syscall.EAGAIN {
			t.Fatalf("round %d: recv: n=%d err=%v", i, n, err)
		}
		syscall.Close(fd)
		syscall.Close(conn[1])
	}
	if eof > 0 {
		t.Fatalf("%d of %d accepted connections read EOF while their peer was open", eof, rounds)
	}
	if n := meowTestInFlight(tl.l); n != 0 {
		t.Fatalf("in flight after all accepts: %d, want 0 (leak)", n)
	}
}

// Deterministic: the listener's Go-side socket is closed only by the last of its two users, and
// nothing is sent on it after teardown starts, so a reused number never receives a record.
func TestTheListenerSocketIsNeverUsedAfterItsNumberCanBeReused(t *testing.T) {
	tl := newTestListener(t)
	goSide := tl.l.fd
	pending, err := socketpair() // sent, never accepted
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(pending[1])
	pendingID, _ := socketID(pending[0])
	if err := meowTestSendConn(tl.l, pending[0], "100.64.0.9"); err != nil {
		t.Fatal(err)
	}

	meowTestCleanup(tl.l, tl.number) // the first user is done (e.g. the accept loop ended)
	if !isOpen(goSide) {
		t.Fatal("the first cleanup closed the socket the other user may still read")
	}
	var b [listenAddrLen]byte
	syscall.SetNonblock(tl.cSide, true)
	for {
		n, err := syscall.Read(tl.cSide, b[:])
		if n > 0 {
			continue // the pending record
		}
		if n == 0 && err == nil {
			break // EOF: the first cleanup shut the socket down, waking a blocked reader
		}
		t.Fatalf("C side: n=%d err=%v, want EOF after shutdown", n, err)
	}
	late, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(late[1])
	lateID, _ := socketID(late[0])
	if err := meowTestSendConn(tl.l, late[0], "100.64.0.10"); err == nil {
		t.Fatal("a connection was sent after teardown started")
	}
	if got, err := socketID(late[0]); err == nil && got == lateID {
		t.Fatal("a connection that was not sent stayed open (leak)")
	}

	meowTestCleanup(tl.l, tl.number) // the last user is done
	if isOpen(goSide) {
		t.Fatal("the last cleanup left the socket open (leak)")
	}
	if got, err := socketID(pending[0]); err == nil && got == pendingID {
		t.Fatal("a connection C never received stayed open after teardown (leak)")
	}
	// The number is free now; a new socket that takes it must never get a record.
	reused, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(reused[0])
	defer syscall.Close(reused[1])
	again, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(again[1])
	meowTestSendConn(tl.l, again[0], "100.64.0.11")
	syscall.SetNonblock(reused[0], true)
	syscall.SetNonblock(reused[1], true)
	for _, fd := range reused {
		if n, _ := syscall.Read(fd, b[:]); n > 0 {
			t.Fatalf("a record reached socket %d, which reused the listener's number %d", fd, goSide)
		}
	}
}
