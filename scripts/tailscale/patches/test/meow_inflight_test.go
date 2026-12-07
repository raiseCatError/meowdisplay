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
	"os"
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
	shut := make(chan struct{})
	go func() { meowTestShutdown(tl.l); close(shut) }()
	select {
	case <-shut:
	case <-time.After(5 * time.Second):
		// Unblock the send (C stops receiving) so that teardown can finish, then report.
		syscall.Shutdown(tl.cSide, syscall.SHUT_RDWR)
		select {
		case <-shut:
		case <-time.After(5 * time.Second):
		}
		t.Fatal("shutdown waited for a blocked send: the send holds a lock that shutdown needs")
	}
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

// Two accepts at once read one after the other, each a whole record (round 2, finding 1). The
// first read takes 10 bytes of the first record and waits; a second accept starts. With recvMu it
// waits for the lock and never reads meanwhile. Without it, it reads the first record's tail and
// the second's head. Correct code always passes; the 500 ms only bounds how long a regression has
// to show itself (in practice the second accept reads within microseconds).
func TestConcurrentAcceptsEachReadAWholeRecord(t *testing.T) {
	tl := newTestListener(t)
	var conns [2][2]int
	for i, remote := range []string{"100.64.0.1", "100.64.0.2"} {
		c, err := socketpair()
		if err != nil {
			t.Fatal(err)
		}
		defer syscall.Close(c[1])
		conns[i] = c
		if err := meowTestSendConn(tl.l, c[0], remote); err != nil {
			t.Fatal(err)
		}
	}
	var calls, active, overlap atomic.Int32
	firstInside, releaseFirst := make(chan struct{}), make(chan struct{})
	secondRead := make(chan struct{}, 1)
	defer meowTestSetAcceptRecv(func(fd int, p, oob []byte, flags int) (int, int, int, syscall.Sockaddr, error) {
		call := calls.Add(1)
		if active.Add(1) > 1 {
			overlap.Add(1)
		}
		defer active.Add(-1)
		if call == 1 {
			n, oobn, rf, from, err := syscall.Recvmsg(fd, p[:10], oob, flags)
			close(firstInside)
			<-releaseFirst
			return n, oobn, rf, from, err
		}
		if call == 2 {
			secondRead <- struct{}{}
		}
		return syscall.Recvmsg(fd, p, oob, flags)
	})()

	type result struct {
		rc, fd int
		remote string
	}
	first, second := make(chan result, 1), make(chan result, 1)
	go func() { rc, fd, remote := meowTestAccept(tl.number); first <- result{rc, fd, remote} }()
	<-firstInside
	go func() { rc, fd, remote := meowTestAccept(tl.number); second <- result{rc, fd, remote} }()
	select {
	case <-secondRead:
		t.Error("a second accept read while the first was part-way through its record")
	case <-time.After(500 * time.Millisecond):
	}
	close(releaseFirst)
	for i, ch := range []chan result{first, second} {
		r := <-ch
		want := []string{"100.64.0.1", "100.64.0.2"}[i]
		if r.rc != 0 || r.remote != want {
			t.Fatalf("accept %d: rc=%d remote=%q, want %q", i+1, r.rc, r.remote, want)
		}
		// The descriptor must be that record's connection: a byte from its far end arrives.
		if _, err := syscall.Write(conns[i][1], []byte{byte('a' + i)}); err != nil {
			t.Fatal(err)
		}
		var b [1]byte
		n, err := syscall.Read(r.fd, b[:])
		syscall.Close(r.fd)
		if n != 1 || err != nil || b[0] != byte('a'+i) {
			t.Fatalf("accept %d got the wrong connection: n=%d err=%v byte=%q", i+1, n, err, b[0])
		}
	}
	if overlap.Load() != 0 {
		t.Fatal("two reads of the listener stream overlapped")
	}
}

// Deterministic: after a record whose descriptor was discarded (EMSGSIZE), no later accept reads
// the stream, even with a whole record queued: its framing can no longer be trusted (round 2,
// finding 1).
func TestNoAcceptReadsAfterADamagedRecord(t *testing.T) {
	tl := newTestListener(t)
	conn, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(conn[1])
	if err := meowTestSendConn(tl.l, conn[0], "100.64.0.9"); err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int32
	defer meowTestSetAcceptRecv(func(fd int, p, oob []byte, flags int) (int, int, int, syscall.Sockaddr, error) {
		if calls.Add(1) == 1 {
			return 0, 0, 0, nil, syscall.EMSGSIZE
		}
		return syscall.Recvmsg(fd, p, oob, flags)
	})()
	if rc, _, _ := meowTestAccept(tl.number); rc == 0 {
		t.Fatal("an accept that got EMSGSIZE succeeded")
	}
	if rc, fd, _ := meowTestAccept(tl.number); rc == 0 {
		syscall.Close(fd)
		t.Fatal("an accept read the stream after a damaged record")
	}
	if n := calls.Load(); n != 1 {
		t.Fatalf("the stream was read %d times, want 1", n)
	}
	if !meowTestShut(tl.l) {
		t.Fatal("the listener stayed up after a damaged record")
	}
}

// Deterministic: a real TsnetAccept that has begun, here waiting for the receive lock, keeps the
// connections in flight through a teardown and then gets a live one (round 2, test evidence).
func TestTeardownDuringARealAcceptKeepsItsConnectionLive(t *testing.T) {
	tl := newTestListener(t)
	conn, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(conn[1])
	id, _ := socketID(conn[0])
	meowTestHoldReceive(tl.l)
	type result struct{ rc, fd int }
	done := make(chan result, 1)
	go func() { rc, fd, _ := meowTestAccept(tl.number); done <- result{rc, fd} }()
	for deadline := time.Now().Add(5 * time.Second); meowTestReceiving(tl.l) != 1; {
		if time.Now().After(deadline) {
			meowTestReleaseReceive(tl.l)
			t.Fatal("TsnetAccept did not register its receive before reading")
		}
		time.Sleep(time.Millisecond)
	}
	if err := meowTestSendConn(tl.l, conn[0], "100.64.0.9"); err != nil {
		t.Fatal(err)
	}
	meowTestCleanup(tl.l, tl.number)
	meowTestCleanup(tl.l, tl.number)
	if !stillOpen(conn[0], id) || meowTestInFlight(tl.l) != 1 {
		meowTestReleaseReceive(tl.l)
		t.Fatal("teardown dropped the sender's copy while an accept was under way")
	}
	meowTestReleaseReceive(tl.l)
	r := <-done
	if r.rc != 0 {
		t.Fatalf("the accept under way failed: %d", r.rc)
	}
	defer syscall.Close(r.fd)
	if _, err := syscall.Write(conn[1], []byte("x")); err != nil {
		t.Fatal(err)
	}
	var b [1]byte
	if n, err := syscall.Read(r.fd, b[:]); n != 1 || err != nil {
		t.Fatalf("the accepted connection is not live: n=%d err=%v", n, err)
	}
	if stillOpen(conn[0], id) || meowTestInFlight(tl.l) != 0 {
		t.Fatal("the sender's copy outlived the accept that received it")
	}
}

// Deterministic: once its server is closed, a listener is not published, so TsnetClose cannot
// miss one that TsnetListen was still setting up (round 2, finding 2).
func TestAListenerIsNotPublishedAfterItsServerClosed(t *testing.T) {
	tl := newTestListener(t)
	pair, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(pair[0])
	defer syscall.Close(pair[1])
	late := meowTestSibling(tl.l, pair[1])
	if rc := meowTestCloseServer(tl.l); rc != 0 {
		t.Fatalf("TsnetClose: %d", rc)
	}
	if meowTestPublish(late, pair[0]) {
		meowTestSetListener(pair[0], nil)
		t.Fatal("a listener was published after its server closed")
	}
	if meowTestListenerAt(pair[0]) != nil {
		t.Fatal("the late listener is in the map")
	}
}

// Deterministic: once TsnetClose has begun, a listen or dial starts nothing, so no server runs
// behind a handle C can no longer close (round 3, finding 2).
func TestAClosedServerStartsNothing(t *testing.T) {
	tl := newTestListener(t)
	if rc := meowTestCloseServer(tl.l); rc != 0 {
		t.Fatalf("TsnetClose: %d", rc)
	}
	if meowTestBeginStart(tl.l) {
		t.Fatal("a start began after its server was closed")
	}
}

// Accepts that fail at once on several listeners of one server each record their error. Under
// the race detector (the script's race step), unguarded lastErr writes fail this test (round 3,
// finding 3).
func TestConcurrentFailedAcceptsOnOneServer(t *testing.T) {
	tl := newTestListener(t)
	syscall.SetNonblock(tl.cSide, true)
	pair, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(pair[1])
	sibling := meowTestSibling(tl.l, pair[1])
	if !meowTestPublish(sibling, pair[0]) {
		t.Fatal("publish refused")
	}
	defer meowTestSetListener(pair[0], nil)
	defer syscall.Close(pair[0])
	syscall.SetNonblock(pair[0], true)
	var wg sync.WaitGroup
	for _, number := range []int{tl.number, pair[0], tl.number, pair[0]} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 50 {
				if rc, fd, _ := meowTestAccept(number); rc == 0 {
					syscall.Close(fd)
					t.Error("an accept with nothing queued succeeded")
					return
				}
			}
		}()
	}
	wg.Wait()
}

// Deterministic: a first listen that tsnet rejects before starting leaves nothing to start at
// close (round 4, finding 2), and closing cancels the context a TsnetUp waits with (round 4,
// finding 3). Offline: the server is never started, so nothing contacts a control server.
func TestClosingAfterARejectedListenStartsNothing(t *testing.T) {
	dir := t.TempDir()
	sd := meowTestNewServer(dir)
	if rc := meowTestListen(sd, "bogus", ":9003"); rc == 0 {
		t.Fatal("a listen on an unknown network succeeded")
	}
	ctx := meowTestUpContext(sd)
	if rc := meowTestClose(sd); rc != 0 {
		t.Fatalf("TsnetClose: %d", rc)
	}
	if ctx.Err() == nil {
		t.Fatal("TsnetClose left TsnetUp's context live")
	}
	if entries, _ := os.ReadDir(dir); len(entries) != 0 {
		t.Fatalf("closing started the server: its state directory has %d entries", len(entries))
	}
}

// TsnetClose waits while a call is inside the start gate, then closes. Correct code never fails
// this; the 200 ms only bounds how long a close that does not wait has to show itself.
func TestCloseWaitsForAStartUnderWay(t *testing.T) {
	s, sd := meowTestGatedServer()
	if !meowTestEnterStart(s) {
		t.Fatal("the start gate refused before any close")
	}
	closed := make(chan int, 1)
	go func() { closed <- meowTestClose(sd) }()
	select {
	case <-closed:
		meowTestLeaveStart(s)
		t.Fatal("TsnetClose returned while a start was under way")
	case <-time.After(200 * time.Millisecond):
	}
	meowTestLeaveStart(s)
	select {
	case rc := <-closed:
		if rc != 0 {
			t.Fatalf("TsnetClose: %d", rc)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("TsnetClose did not finish after the start left the gate")
	}
	if meowTestEnterStart(s) {
		t.Fatal("a start entered the gate after close")
	}
}
