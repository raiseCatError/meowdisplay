// Dial behaviour that holds with or without 0005's bound, so these run against both trees:
// closing the node during a dial, and a peer that comes back while a dial waits.

//go:build meow_fdtest

package main

import (
	"syscall"
	"testing"
	"time"
)

// A dial waiting on a gone peer should end when its node is closed: the app closes the node when
// Built-In Tailscale is turned off or the account signs out, and a dial that outlives that holds a
// dial slot and its caller's thread.
func TestClosingTheNodeEndsAPendingDial(t *testing.T) {
	url := meowDialEnv(t)
	sd := meowUpDialer(t, url)
	gone, target := meowEchoPeer(t, url, t.TempDir(), "gone", true)
	if rc, fd := meowTestDial(sd, "tcp", target); rc != 0 {
		t.Fatalf("warm-up dial: %d %s", rc, meowTestErr(sd))
	} else {
		syscall.Close(fd)
	}
	gone.Close()
	time.Sleep(2 * time.Second)

	done := make(chan int, 1)
	go func() { rc, _ := meowTestDial(sd, "tcp", target); done <- rc }()
	time.Sleep(time.Second)
	// Only a dial still waiting shows that closing ends it.
	select {
	case rc := <-done:
		t.Fatalf("the dial ended (rc %d) before the node was closed, so it was not pending: %s", rc, meowTestErr(sd))
	default:
	}
	closed := time.Now()
	meowTestClose(sd)
	select {
	case rc := <-done:
		after := time.Since(closed)
		t.Logf("the pending dial ended %v after TsnetClose (rc %d)", after.Round(time.Millisecond), rc)
		if rc == 0 {
			t.Errorf("the pending dial succeeded although its peer is gone and its node was closed")
		}
		if after > 2*time.Second {
			t.Errorf("the pending dial outlived its node's close by %v", after.Round(time.Millisecond))
		}
	case <-time.After(30 * time.Second):
		t.Errorf("the pending dial is still waiting 30 s after its node was closed")
	}
}

// A peer that is away when the dial starts but returns two seconds later, with the same node key
// and address, is reached by the SYN gVisor resends at 3 s: the bound must leave room for that.
func TestAPeerThatComesBackWhileADialWaitsIsReached(t *testing.T) {
	url := meowDialEnv(t)
	sd := meowUpDialer(t, url)
	defer meowTestClose(sd)
	dir := t.TempDir()
	first, target := meowEchoPeer(t, url, dir, "sleeper", false)
	if rc, fd := meowTestDial(sd, "tcp", target); rc != 0 {
		t.Fatalf("warm-up dial: %d %s", rc, meowTestErr(sd))
	} else {
		syscall.Close(fd)
	}
	first.Close()
	time.Sleep(2 * time.Second)

	start := time.Now()
	type result struct{ rc, fd int }
	got := make(chan result, 1)
	go func() { rc, fd := meowTestDial(sd, "tcp", target); got <- result{rc, fd} }()
	time.Sleep(2 * time.Second)
	back, again := meowEchoPeer(t, url, dir, "sleeper", false)
	defer back.Close()
	if again != target {
		t.Fatalf("the peer came back at %s, not %s", again, target)
	}
	select {
	case r := <-got:
		elapsed := time.Since(start)
		if r.rc != 0 {
			t.Fatalf("the dial failed after %v although the peer came back after 2 s: %s", elapsed.Round(time.Millisecond), meowTestErr(sd))
		}
		meowEcho(t, r.fd)
		t.Logf("the peer came back after 2 s; the dial connected after %v", elapsed.Round(time.Millisecond))
	case <-time.After(40 * time.Second):
		t.Fatalf("the dial still waits 40 s after it started")
	}
}
