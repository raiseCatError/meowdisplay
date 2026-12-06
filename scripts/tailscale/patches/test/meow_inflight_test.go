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
	"encoding/binary"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

// sockID identifies an open socket independently of its descriptor number (tests only: the
// patch matches records by sequence number).
type sockID struct{ dev, ino uint64 }

func socketID(fd int) (sockID, error) {
	var st syscall.Stat_t
	if err := syscall.Fstat(fd, &st); err != nil {
		return sockID{}, err
	}
	return sockID{dev: uint64(st.Dev), ino: uint64(st.Ino)}, nil
}

// stillOpen reports whether fd is still the socket id names.
func stillOpen(fd int, id sockID) bool {
	got, err := socketID(fd)
	return err == nil && got == id
}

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
		for meowTestUsers(l) > 0 { // close the Go end as its users would
			meowTestCleanup(l, pair[0])
		}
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
	// The number is free now: take it, and check it never gets a record.
	var reused []int
	defer func() {
		for _, fd := range reused {
			syscall.Close(fd)
		}
	}()
	took := false
	for i := 0; i < 32 && !took; i++ {
		p, err := socketpair()
		if err != nil {
			t.Fatal(err)
		}
		reused = append(reused, p[0], p[1])
		took = p[0] == goSide || p[1] == goSide
	}
	if !took {
		t.Fatalf("could not obtain the freed number %d", goSide)
	}
	again, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(again[1])
	meowTestSendConn(tl.l, again[0], "100.64.0.11")
	for _, fd := range reused {
		syscall.SetNonblock(fd, true)
		if n, _ := syscall.Read(fd, b[:]); n > 0 {
			t.Fatalf("a record reached socket %d, which reused the listener's number %d", fd, goSide)
		}
	}
}

// Deterministic: a send blocked because C stopped accepting is woken by a shutdown (TsnetClose's),
// and teardown then closes every connection C never received. Before, the send held the lock the
// shutdown needed (review R-009 S5 finding 1).
func TestASendBlockedOnAFullQueueIsWokenByShutdown(t *testing.T) {
	tl := newTestListener(t)
	type sent struct {
		fd int
		id sockID
	}
	var mu sync.Mutex
	var all []sent
	done := make(chan error, 1)
	go func() {
		for {
			conn, err := socketpair()
			if err != nil {
				done <- err
				return
			}
			id, _ := socketID(conn[0])
			mu.Lock()
			all = append(all, sent{conn[0], id})
			mu.Unlock()
			err = meowTestSendConn(tl.l, conn[0], "100.64.0.9")
			syscall.Close(conn[1])
			if err != nil {
				done <- err
				return
			}
		}
	}()
	// Wait until the sender stops making progress: the queue is full and it is blocked.
	deadline := time.Now().Add(10 * time.Second)
	for last, stable := -1, 0; stable < 5; {
		if time.Now().After(deadline) {
			t.Fatal("the sender never filled the queue")
		}
		time.Sleep(20 * time.Millisecond)
		if n := meowTestInFlight(tl.l); n == last {
			stable++
		} else {
			last, stable = n, 0
		}
	}
	meowTestShutdown(tl.l)
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("the blocked send reported success after shutdown")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("a send blocked on a full queue was not woken by shutdown")
	}
	meowTestCleanup(tl.l, tl.number)
	meowTestCleanup(tl.l, tl.number)
	if n := meowTestInFlight(tl.l); n != 0 {
		t.Fatalf("in flight after teardown: %d, want 0", n)
	}
	mu.Lock()
	defer mu.Unlock()
	for _, c := range all {
		if stillOpen(c.fd, c.id) {
			t.Fatalf("connection %d stayed open after teardown (leak)", c.fd)
		}
	}
}

// Deterministic: a record read in part leaves the stream unframed, so the listener is shut down
// rather than left to misread every later record (finding 2).
func TestAPartialRecordShutsTheListenerDown(t *testing.T) {
	tl := newTestListener(t)
	if _, err := syscall.Write(tl.l.fd, make([]byte, 10)); err != nil {
		t.Fatal(err)
	}
	syscall.Shutdown(tl.l.fd, syscall.SHUT_WR) // the rest never comes
	if rc, _, _ := meowTestAccept(tl.number); rc == 0 {
		t.Fatal("a partial record was accepted")
	}
	if !meowTestShut(tl.l) {
		t.Fatal("the listener stayed up after a partial record")
	}
}

// Deterministic: an accept that finds nothing on a non-blocking end read nothing, so the listener
// stays usable.
func TestAnEmptyNonBlockingAcceptLeavesTheListenerUp(t *testing.T) {
	tl := newTestListener(t)
	syscall.SetNonblock(tl.cSide, true)
	if rc, _, _ := meowTestAccept(tl.number); rc == 0 {
		t.Fatal("an accept with nothing queued succeeded")
	}
	if meowTestShut(tl.l) {
		t.Fatal("an empty non-blocking accept shut the listener down")
	}
	conn, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(conn[1])
	if err := meowTestSendConn(tl.l, conn[0], "100.64.0.9"); err != nil {
		t.Fatal(err)
	}
	rc, fd, remote := meowTestAccept(tl.number)
	if rc != 0 || remote != "100.64.0.9" {
		t.Fatalf("accept after an empty one: rc=%d remote=%q", rc, remote)
	}
	syscall.Close(fd)
}

// Deterministic: a record whose descriptor was discarded (Darwin drops the rights when C's table
// is full) closes our copy, found by its sequence number, and shuts the listener down (finding 2).
func TestARecordWithoutItsDescriptorReleasesOurCopy(t *testing.T) {
	tl := newTestListener(t)
	conn, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(conn[1])
	id, _ := socketID(conn[0])
	meowTestHold(tl.l, 7, conn[0])
	var rec [listenAddrLen]byte
	copy(rec[:], "100.64.0.9")
	binary.BigEndian.PutUint64(rec[listenIPLen:], 7)
	if _, err := syscall.Write(tl.l.fd, rec[:]); err != nil { // the record, no rights
		t.Fatal(err)
	}
	if rc, _, _ := meowTestAccept(tl.number); rc == 0 {
		t.Fatal("a record without a descriptor was accepted")
	}
	if stillOpen(conn[0], id) || meowTestInFlight(tl.l) != 0 {
		t.Fatal("our copy of a connection C never got stayed open (leak)")
	}
	if !meowTestShut(tl.l) {
		t.Fatal("the listener stayed up after losing a descriptor")
	}
}

// Deterministic: teardown while a TsnetAccept is under way keeps the connections in flight until
// that receive ends, so it can still get one safely (finding 3).
func TestTeardownKeepsInFlightCopiesUntilAReceiveUnderWayEnds(t *testing.T) {
	tl := newTestListener(t)
	conn, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(conn[1])
	id, _ := socketID(conn[0])
	if err := meowTestSendConn(tl.l, conn[0], "100.64.0.9"); err != nil {
		t.Fatal(err)
	}
	meowTestBeginReceive(tl.l)
	meowTestCleanup(tl.l, tl.number)
	meowTestCleanup(tl.l, tl.number)
	if !stillOpen(conn[0], id) || meowTestInFlight(tl.l) != 1 {
		t.Fatal("teardown dropped the sender's copy while a receive was under way")
	}
	meowTestEndReceive(tl.l, 0) // that receive got nothing
	if stillOpen(conn[0], id) || meowTestInFlight(tl.l) != 0 {
		t.Fatal("the last receive left a connection C never received open (leak)")
	}
}

// Deterministic: TsnetClose wakes its server's listeners (finding 1).
func TestClosingTheServerShutsItsListenersDown(t *testing.T) {
	tl := newTestListener(t)
	if rc := meowTestCloseServer(tl.l); rc != 0 {
		t.Fatalf("TsnetClose: %d", rc)
	}
	if !meowTestShut(tl.l) {
		t.Fatal("TsnetClose left its listener's socket up")
	}
}
