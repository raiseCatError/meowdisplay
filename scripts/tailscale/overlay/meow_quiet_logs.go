// Added to libtailscale's package main at build time (go build -overlay, from
// scripts/tailscale/build-libtailscale.sh); the pinned checkout itself is never changed.
//
// tsnet prints its user-facing messages with log.Printf unless Server.UserLogf is set, which the C
// API cannot do. One of them is the interactive login URL, repeated every 5 s until the login is
// finished, and that URL can enroll the node. MeowDisplay never lets it reach stderr or a log:
// the app reads the URL from the node's status and shows it only to the person signing in.
package main

import (
	"io"
	"log"
)

func init() {
	log.SetOutput(io.Discard)
}
