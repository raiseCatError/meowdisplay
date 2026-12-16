// Kernel-level regression tests for ../0001-fd-ownership.patch (review R-007 A2 and A7) and
// ../0002-listener-cleanup.patch (review R-008), run
// against real socketpairs. They complement the tests the patch carries from upstream PRs
// tailscale/libtailscale#69 and #76, which inject the reads. On the unpatched pin, the reuse
// test and the truncated-record test fail (2026-12-06).

//go:build meow_fdtest

package main

import (
	"errors"
	"net"
	"os"
	"syscall"
	"testing"
	"time"
)

func isOpen(fd int) bool {
	var st syscall.Stat_t
	return syscall.Fstat(fd, &st) == nil
}

func openFDs(t *testing.T) int {
	t.Helper()
	entries, err := os.ReadDir("/dev/fd")
	if err != nil {
		t.Fatal(err)
	}
	return len(entries) - 1 // ReadDir's own descriptor
}

// isClosed reports whether f has been closed. Stat goes through the file's reference count, so
// it is safe while another goroutine closes f; reading f.Fd() there is a data race.
func isClosed(f *os.File) bool {
	_, err := f.Stat()
	return errors.Is(err, os.ErrClosed)
}

func eventually(t *testing.T, what string, ok func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !ok() {
		if time.Now().After(deadline) {
			t.Fatal(what)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// A2: the accept path hands the C side over and closes its own number at once, so the next
// connection can get the same number. The first connection's cleanup must still run when it
// ends: its Go side and its tailnet connection must be closed.
func TestReusedDescriptorNumberStillCleansUpTheEarlierConnection(t *testing.T) {
	s := &server{}
	appA, tailnetA := net.Pipe()
	fdA, err := meowTestNewConn(s, tailnetA)
	if err != nil {
		t.Fatal(err)
	}
	goSideA := meowTestGoSide(tailnetA)
	if goSideA == nil {
		t.Fatal("connection A not registered")
	}
	syscall.Close(fdA) // C closes its end; the number is free for the next connection

	appB, tailnetB := net.Pipe()
	defer appB.Close()
	fdB, err := meowTestNewConn(s, tailnetB)
	if err != nil {
		t.Fatal(err)
	}
	fdBOpen := true
	defer func() {
		if fdBOpen {
			syscall.Close(fdB)
		}
	}()
	if fdB != fdA {
		t.Skipf("the kernel did not reuse %d (got %d); the leak needs a reused number", fdA, fdB)
	}

	appA.Close() // the peer ends connection A
	eventually(t, "connection A's Go side stayed open after it ended (leak)", func() bool {
		return meowTestGoSide(tailnetA) == nil && isClosed(goSideA)
	})
	if _, err := tailnetA.Write([]byte{1}); err == nil {
		t.Fatal("connection A's tailnet side is still open")
	}
	// B is untouched.
	go appB.Write([]byte("b"))
	buf := make([]byte, 1)
	syscall.SetNonblock(fdB, false)
	if n, err := syscall.Read(fdB, buf); n != 1 || err != nil || buf[0] != 'b' {
		t.Fatalf("connection B broken: n=%d err=%v", n, err)
	}

	// End B the way A ended and wait for its cleanup too. Left running, B's Go side closes during
	// the next test, whose count of open descriptors then comes up one short.
	goSideB := meowTestGoSide(tailnetB)
	if goSideB == nil {
		t.Fatal("connection B not registered")
	}
	syscall.Close(fdB)
	fdBOpen = false
	appB.Close()
	eventually(t, "connection B's Go side stayed open after it ended (leak)", func() bool {
		return meowTestGoSide(tailnetB) == nil && isClosed(goSideB)
	})
}

func sendRecord(t *testing.T, sp int, rec []byte, fd int, split int) {
	t.Helper()
	if err := syscall.Sendmsg(sp, rec[:split], syscall.UnixRights(fd), nil, 0); err != nil {
		t.Fatal(err)
	}
	if split < len(rec) {
		time.Sleep(50 * time.Millisecond) // let the accept read the head alone
		if _, err := syscall.Write(sp, rec[split:]); err != nil {
			t.Fatal(err)
		}
	}
}

func record(ip string) []byte {
	rec := make([]byte, listenAddrLen)
	copy(rec, ip)
	return rec
}

// A7: a record that arrives in two reads (descriptor with the head) must still be accepted,
// and its descriptor must be the one handed out, not leaked.
func TestSplitRecordIsAcceptedWithItsDescriptor(t *testing.T) {
	pair, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(pair[1])
	defer meowTestListener(pair[0])()
	defer syscall.Close(pair[0])
	payload, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(payload[1])

	done := make(chan struct{})
	var rc, conn int
	var remote string
	go func() { rc, conn, remote = meowTestAccept(pair[0]); close(done) }()
	time.Sleep(50 * time.Millisecond) // the accept is waiting
	sendRecord(t, pair[1], record("100.64.0.7"), payload[0], 10)
	syscall.Close(payload[0])
	<-done
	if rc != 0 {
		t.Fatalf("split record refused (rc %d); its descriptor is then leaked", rc)
	}
	connOpen := true
	defer func() {
		if connOpen {
			syscall.Close(conn)
		}
	}()
	if remote != "100.64.0.7" {
		t.Fatalf("remote %q", remote)
	}
	if _, err := syscall.Write(payload[1], []byte("x")); err != nil {
		t.Fatal(err)
	}
	buf := make([]byte, 1)
	if n, _ := syscall.Read(conn, buf); n != 1 || buf[0] != 'x' {
		t.Fatal("accepted descriptor is not the sent connection")
	}
	// No other copy of the sent descriptor may be open: once the accepted one is closed, the
	// other end sees EOF. (A count of the process's descriptors also moved when an earlier test's
	// background cleanup closed something, and failed this test without a leak.)
	syscall.Close(conn)
	connOpen = false
	syscall.SetNonblock(payload[1], true)
	if n, err := syscall.Read(payload[1], buf); !(n == 0 && err == nil) {
		t.Fatalf("a copy of the sent descriptor leaked: read n=%d err=%v (want EOF)", n, err)
	}
}

// A7, error path: the listener closes after the head (with its descriptor) arrived. The accept
// fails, and the descriptor it already received must be closed, not leaked.
func TestTruncatedRecordClosesTheReceivedDescriptor(t *testing.T) {
	pair, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer meowTestListener(pair[0])()
	defer syscall.Close(pair[0])
	payload, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(payload[1])

	done := make(chan int)
	go func() { rc, _, _ := meowTestAccept(pair[0]); done <- rc }()
	time.Sleep(50 * time.Millisecond)
	if err := syscall.Sendmsg(pair[1], record("100.64.0.9")[:10], syscall.UnixRights(payload[0]), nil, 0); err != nil {
		t.Fatal(err)
	}
	syscall.Close(payload[0])
	before := openFDs(t)
	syscall.Close(pair[1]) // EOF mid-record
	if rc := <-done; rc == 0 {
		t.Fatal("a truncated record was accepted")
	}
	// The received copy of payload[0] must be gone: then payload[1] sees EOF.
	syscall.SetNonblock(payload[1], true)
	buf := make([]byte, 1)
	n, err := syscall.Read(payload[1], buf)
	if !(n == 0 && err == nil) {
		t.Fatalf("the received descriptor leaked: read n=%d err=%v (want EOF)", n, err)
	}
	if got := openFDs(t); got != before-1 { // pair[1] closed
		t.Fatalf("open descriptors %d, want %d", got, before-1)
	}
}

// R-008: C closes a listener's descriptor and a new listener gets the same number before the
// old one's teardown runs. The old listener's Go-side socket must still be closed, and the new
// listener's entry left alone.
func TestAListenerWhoseNumberWasReusedStillClosesItsSocket(t *testing.T) {
	oldPair, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	newPair, err := socketpair()
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Close(newPair[0])
	defer syscall.Close(newPair[1])
	defer syscall.Close(oldPair[0])
	oldLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	const number = 1 << 20 // stands for the C-side number both listeners got
	old := meowTestNewListener(oldPair[1], oldLn)
	reused := meowTestNewListener(newPair[1], nil)
	meowTestSetListener(number, reused) // the new listener already holds the number
	defer meowTestSetListener(number, nil)

	meowTestCleanup(old, number)
	meowTestCleanup(old, number) // both of the old listener's goroutines end
	if isOpen(oldPair[1]) {
		t.Fatal("the old listener's Go-side socket stayed open (leak)")
	}
	if meowTestListenerAt(number) != reused {
		t.Fatal("the old listener's teardown removed the new listener")
	}
	if !isOpen(newPair[1]) {
		t.Fatal("the new listener's socket was closed")
	}
	if _, err := oldLn.Accept(); err == nil {
		t.Fatal("the old listener's tailnet listener is still open")
	}
}
