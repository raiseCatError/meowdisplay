# 2.3 manual QA checklist (owner, by hand)

Build: the final candidate's QA build, on the Mac and the iPhone (iPad where noted). Before: both apps
signed in to Built-In Tailscale, paired, iPhone unlocked. Record pass/fail and a note per item. A failure
stops the merge of the PR named.

## A. Automatic Tailscale discovery (#403, #405, #407, #409, #417)

1. Quit both apps. Open the iPhone app with no saved Mac address. Within about 30 s the Mac shows as
   Ready over Built-In Tailscale, and Connect works without typing an address.
2. Rename the Mac (System Settings › General › About), then repeat 1. It connects without asking to pair
   again.
3. On the Mac, sign Built-In Tailscale out and back in without relaunching. The iPhone reconnects.
4. Trust: a device on the same tailnet that was never paired cannot connect without the Mac approving
   pairing. Being on the tailnet, or having a matching name, is never enough.
5. Optional: with Cloudflare WARP connected on the Mac, Built-In Tailscale still starts (R-029).

## B. Liquid Glass (#400)

6. Fresh settings: iPhone app › Settings › Appearance shows **Classic**. The interface is the previous
   one.
7. Switch to Liquid Glass during a live session. The session controls are legible over moving video on
   iPhone and iPad.
8. With Reduce Transparency or Increase Contrast on, the controls stay solid.
9. Switch back to Classic: the previous interface returns. The choice survives a relaunch.

## C. Network-details privacy (#418)

10. Mac › Settings › Remote Access: the account email is masked and Tailscale addresses read "Hidden".
    Device names, availability and status are still visible.
11. Click Show Network Details: the addresses appear, each with a Copy button. Copy puts that address on
    the clipboard. Hide Network Details hides them again.
12. Reveal, then close Settings and reopen it: hidden again. Reveal, then quit and relaunch: hidden again.
13. The same on the iPhone (Settings › Remote Access) and in the Mac Receiver app's Remote Access page.
    Addresses you type into an address field stay visible; only discovered ones are hidden.

## D. Restart MeowDisplay (#419, Mac)

14. The MeowDisplay menu shows Restart MeowDisplay just above Quit. The Settings sidebar shows Restart
    above Quit.
15. With no session: Restart quits, and the app opens again once by itself.
16. With a live session: Restart asks first ("Restart MeowDisplay?", naming the device). Cancel keeps the
    session. Restart ends the session cleanly (the iPhone shows a normal disconnect), and the app opens
    again once.
17. After restarting: settings, pairing, the Tailscale sign-in and the macOS permissions are all kept. No
    re-pairing and no Screen Recording prompt. The iPhone can connect again.
18. On the QA build, the app that reopens is MeowDisplay Dev, not the App Store app. Clicking Restart
    twice quickly gives one relaunch, not two, and no loop.

## E. Each Mac app keeps its own Built-In Tailscale node (#422, Mac)

This section needs QA build 9000120's Mac app (MeowDisplay Dev). Install it only with the owner's
approval. The iPhone can stay on 9000119, because #422 does not change iOS.

Before installing:
- Note the machines listed in the Tailscale admin console.
- Delete nothing. In particular, keep `~/Library/Application Support/MeowDisplay/Tailnet/node`, keep the
  old machine in the admin console, and keep `/Volumes/XcodeBuilds/QA/rollback-before-9000119`. Each of
  those is the owner's decision.

19. Open 9000120's MeowDisplay Dev. Remote Access shows Built-In Tailscale on but signed out, because its
    node now lives in its own folder. Sign in. A new machine appears in the admin console with the same
    `<name>-<tag>` host name.
20. In Finder, `~/Library/Application Support/MeowDisplay/Tailnet/` holds
    `com.raisecaterror.meowdisplay.mac.debug` beside the old `node` folder, and `node` is unchanged.
21. The iPhone (9000119) finds the Mac over Built-In Tailscale and connects without re-pairing, as in
    item 1. The old machine shows offline with the same name; the iPhone must pick the online one.
22. Optional, only if a second app with Built-In Tailscale runs on this Mac: each app signs in on its
    own. Signing one out leaves the other signed in, and its name in the admin console stays the same.
