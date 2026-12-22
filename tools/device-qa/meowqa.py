#!/usr/bin/env python3
"""Device QA for MeowDisplay on the owner's Mac and a paired iPhone (docs/testing/device-qa.md).

    meowqa.py preflight                         devices, builds, storage, Tailscale paths
    meowqa.py identity --qa DIR                 installed apps against a QA build folder
    meowqa.py build --src WT --out DIR --number N [--apps sender,receiver,iphone]
    meowqa.py install --qa DIR [--mac] [--iphone] --rollback DIR
    meowqa.py run --suite NAME --xctestrun FILE --out DIR [--cases a,b] [--rerun]
    meowqa.py summary DIR
    meowqa.py restore                           relaunch the Mac app with no QA settings

Standard library only. Every QA setting is per launch (environment variables and `-key value`
launch arguments), so nothing the run changes is saved: `restore` (run automatically at the end
and on Ctrl-C) relaunches the Mac app plainly. A case is PASS, FAIL, BLOCKED (a precondition such
as a locked phone or an absent Tailscale app) or SKIPPED (not selected); a missing session when the
devices are present is FAIL, never SKIPPED.
"""
import argparse
import datetime as dt
import hashlib
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
CASES_FILE = os.path.join(HERE, "cases.json")
PERF_LAB = os.path.join(REPO, "tools", "perf-lab", "perf_lab.py")

MAC_APPS = {
    "sender": ("MeowDisplay Dev.app", "com.raisecaterror.meowdisplay.mac.debug"),
    "receiver": ("MeowDisplay Receiver Dev.app", "com.raisecaterror.meowdisplay.mac.receiver.debug"),
}
IPHONE_APP = ("OpenSidecariOS.app", "com.raisecaterror.meowdisplay.ios")
TEAM = "CZ8BW9J896"
APPS_DIR = os.path.expanduser("~/Applications")
MAC_LOG = os.path.expanduser("~/Library/Logs/MeowDisplay Dev/opendisplay.log")
XCODE = os.environ.get("MEOW_QA_XCODE", "/Volumes/XcodeBuilds/Xcode/Xcode-27.1.app/Contents/Developer")
START_KEY = "performanceLabStartRequest"
START_NOTIFICATION = "com.raisecaterror.meowdisplay.performance-lab.start"
UI_TEST = "OpenSidecariOSUITests/LiveRemoteQATests/testASessionOnTheRequiredRouteHoldsAndEnds"
SECONDS_PER_TRIAL = 45  # 10 s warm-up + six 5 s windows, plus slack


def sh(cmd, check=True, timeout=600, env=None, capture=True):
    r = subprocess.run(cmd, capture_output=capture, text=True, timeout=timeout, env=env)
    if check and r.returncode != 0:
        raise RuntimeError("%s failed (%d): %s" % (cmd[0], r.returncode, (r.stderr or r.stdout or "").strip()[-400:]))
    return r


def xcrun(*args, **kw):
    env = dict(os.environ, DEVELOPER_DIR=XCODE) if os.path.isdir(XCODE) else None
    return sh(["xcrun", *args], env=env, **kw)


def now_iso():
    return dt.datetime.now().isoformat(timespec="seconds")


# ------------------------------------------------------------------ identity

def plist_of(app):
    for p in (os.path.join(app, "Contents", "Info.plist"), os.path.join(app, "Info.plist")):
        if os.path.exists(p):
            with open(p, "rb") as f:
                return plistlib.load(f)
    raise FileNotFoundError(app)


def main_executable(app):
    info = plist_of(app)
    for p in (os.path.join(app, "Contents", "MacOS", info["CFBundleExecutable"]), os.path.join(app, info["CFBundleExecutable"])):
        if os.path.exists(p):
            return p
    raise FileNotFoundError(info["CFBundleExecutable"])


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def app_identity(app):
    info = plist_of(app)
    team = re.search(r"TeamIdentifier=(\S+)", sh(["codesign", "-dv", app], check=False).stderr or "")
    return {"bundleID": info.get("CFBundleIdentifier"), "version": info.get("CFBundleShortVersionString"),
            "build": info.get("CFBundleVersion"), "team": team.group(1) if team else None,
            "executableSHA256": sha256(main_executable(app))}


def iphone():
    """(udid, state) of the paired iPhone devicectl sees, or (None, reason)."""
    out = xcrun("devicectl", "list", "devices", check=False, timeout=60).stdout
    for line in out.splitlines():
        if "iPhone" in line and "physical" in line:
            udid = re.search(r"([0-9A-F]{8}-[0-9A-F]{16})", line)
            state = "available" if "available" in line and "unavailable" not in line else "unavailable"
            return (udid.group(1) if udid else None), state
    return None, "no iPhone paired with this Mac"


def iphone_app_build(udid):
    out = xcrun("devicectl", "device", "info", "apps", "--device", udid, "--bundle-id", IPHONE_APP[1], check=False, timeout=90).stdout
    m = re.search(re.escape(IPHONE_APP[1]) + r"\s+(\S+)\s+(\S+)", out)
    return {"version": m.group(1), "build": m.group(2)} if m else None


def iphone_unlocked(udid):
    out = xcrun("devicectl", "device", "info", "lockState", "--device", udid, check=False, timeout=60).stdout
    m = re.search(r"passcodeRequired:\s*(true|false)", out)
    return None if not m else m.group(1) == "false"


def tailscale_app_connected():
    """A Tailscale app's tunnel is up on this Mac (a utun interface with a 100.64/10 address)."""
    out = sh(["ifconfig"], check=False).stdout
    return bool(re.search(r"inet 100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d+\.\d+", out))


def cmd_preflight(args):
    checks = []

    def check(name, ok, detail=""):
        checks.append({"check": name, "ok": ok, "detail": detail})

    t7 = sh(["t7run", "--check"], check=False)
    check("T7 scratch guard", t7.returncode == 0, (t7.stdout or t7.stderr).strip().splitlines()[-1] if (t7.stdout or t7.stderr) else "")
    st = os.statvfs("/")
    free = st.f_bavail * st.f_frsize / 2**30
    check("internal disk >= 8 GiB free", free >= 8, "%.1f GiB" % free)
    check("Xcode 27.1", os.path.isdir(XCODE), XCODE)
    for role, (name, bundle) in MAC_APPS.items():
        path = os.path.join(APPS_DIR, name)
        if os.path.exists(path):
            ident = app_identity(path)
            check("Mac %s installed" % role, ident["team"] == TEAM, "%s (%s) team %s" % (ident["version"], ident["build"], ident["team"]))
        else:
            check("Mac %s installed" % role, False, "missing")
    udid, state = iphone()
    check("iPhone reachable", state == "available", state)
    if udid and state == "available":
        build = iphone_app_build(udid)
        check("iPhone app installed", build is not None, json.dumps(build))
        unlocked = iphone_unlocked(udid)
        check("iPhone unlocked", unlocked is True, "unknown" if unlocked is None else ("unlocked" if unlocked else "locked"))
    check("Tailscale app tunnel on this Mac (only for external cases)", tailscale_app_connected(), "optional")
    for c in checks:
        print("%-4s %-55s %s" % ("ok" if c["ok"] else "--", c["check"], c["detail"]))
    required = [c for c in checks if not c["ok"] and "optional" not in c["detail"]]
    return 0 if not required else 1


def cmd_identity(args):
    sha_file = os.path.join(args.qa, "SOURCE-SHA")
    source = open(sha_file).read().strip() if os.path.exists(sha_file) else None
    rows, ok = [], True
    for role, (name, _) in MAC_APPS.items():
        qa, inst = os.path.join(args.qa, name), os.path.join(APPS_DIR, name)
        if not os.path.exists(qa):
            continue
        a, b = app_identity(qa), app_identity(inst) if os.path.exists(inst) else None
        same = b is not None and a["executableSHA256"] == b["executableSHA256"]
        ok &= same
        rows.append((role, a["build"], b and b["build"], same))
    udid, state = iphone()
    qa_phone = os.path.join(args.qa, IPHONE_APP[0])
    if os.path.exists(qa_phone) and udid and state == "available":
        a, b = app_identity(qa_phone), iphone_app_build(udid)
        same = b is not None and b["build"] == a["build"]
        ok &= same
        rows.append(("iphone", a["build"], b and b["build"], same))
    print("source %s" % (source or "unknown (no SOURCE-SHA)"))
    for r in rows:
        print("%-9s qa=%s installed=%s %s" % (r[0], r[1], r[2], "match" if r[3] else "DIFFERENT"))
    print("(the iPhone is compared by build number; the apps record no commit of their own)")
    return 0 if ok else 1


# ------------------------------------------------------------------ build / install

def cmd_build(args):
    """Builds only what is asked into OUT, then copies the apps to OUT/qa with SOURCE-SHA."""
    apps = args.apps.split(",")
    src = os.path.abspath(args.src)
    sha = sh(["git", "-C", src, "rev-parse", "HEAD"]).stdout.strip()
    if sh(["git", "-C", src, "status", "--porcelain", "--untracked-files=no"]).stdout.strip():
        raise RuntimeError("the source tree has uncommitted changes: commit first, so the build has an exact SHA")
    env = dict(os.environ, DEVELOPER_DIR=XCODE)
    if not os.path.exists(os.path.join(src, "MeowDisplay.xcodeproj")):
        raise RuntimeError("generate the project first (./generate-local.sh in this worktree)")
    common = ["-project", "MeowDisplay.xcodeproj", "-configuration", "Debug",
              "-clonedSourcePackagesDirPath", os.path.join(args.out, "packages"),
              "DEVELOPMENT_TEAM=" + TEAM, "CODE_SIGN_STYLE=Automatic", "CODE_SIGN_IDENTITY=Apple Development",
              "MARKETING_VERSION=" + args.version, "CURRENT_PROJECT_VERSION=" + str(args.number), "MEOW_REQUIRE_TAILNET=YES"]
    qa = os.path.join(args.out, "qa")
    os.makedirs(qa, exist_ok=True)
    for app in apps:
        if app in ("sender", "receiver"):
            scheme = "OpenSidecarMac" if app == "sender" else "OpenSidecarMacReceiver"
            dd = os.path.join(args.out, app)
            cmd = ["xcodebuild", "build", "-scheme", scheme, "-destination", "generic/platform=macOS", "-derivedDataPath", dd,
                   *common, "ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO"]
            products = os.path.join(dd, "Build", "Products", "Debug")
        elif app == "iphone":
            # build-for-testing: the app and the UI test runner, plus the .xctestrun `run` needs.
            dd = os.path.join(args.out, "iphone")
            cmd = ["xcodebuild", "build-for-testing", "-scheme", "OpenSidecariOS", "-destination", "generic/platform=iOS",
                   "-derivedDataPath", dd, *common]
            products = os.path.join(dd, "Build", "Products", "Debug-iphoneos")
        else:
            raise RuntimeError("unknown app %s" % app)
        # Our own products and intermediates: Xcode's shared build location would put the app
        # where other builds overwrite it.
        cmd += ["SYMROOT=" + os.path.join(dd, "Build", "Products"), "OBJROOT=" + os.path.join(dd, "Build", "Intermediates.noindex")]
        log = os.path.join(args.out, app + ".log")
        print("building %s (%s) ..." % (app, sha[:8]), flush=True)
        with open(log, "w") as f:
            r = subprocess.run(cmd, cwd=src, env=env, stdout=f, stderr=subprocess.STDOUT)
        if r.returncode != 0:
            errors = sorted(set(l.strip() for l in open(log) if "error:" in l))[:20]
            raise RuntimeError("%s build failed, see %s\n%s" % (app, log, "\n".join(errors)))
        name = MAC_APPS[app][0] if app in MAC_APPS else IPHONE_APP[0]
        dest = os.path.join(qa, name)
        shutil.rmtree(dest, ignore_errors=True)
        sh(["ditto", os.path.join(products, name), dest])
        sh(["codesign", "--verify", "--deep", "--strict", dest])
        print("ok %s -> %s" % (app, dest))
    with open(os.path.join(qa, "SOURCE-SHA"), "w") as f:
        f.write(sha + "\n")
    return 0


def designated_requirement(app):
    return sh(["codesign", "-d", "-r-", app], check=False).stdout.strip().splitlines()[-1:]


def cmd_install(args):
    """In place, keeping data, keychain and permissions: refused unless signing matches what's there."""
    os.makedirs(args.rollback, exist_ok=True)
    if args.mac:
        quit_mac_app()
        for role, (name, bundle) in MAC_APPS.items():
            new, cur = os.path.join(args.qa, name), os.path.join(APPS_DIR, name)
            if not os.path.exists(new):
                continue
            if os.path.exists(cur):
                if designated_requirement(new) != designated_requirement(cur):
                    raise RuntimeError("%s: designated requirement differs from the installed app; not installing" % name)
                backup = os.path.join(args.rollback, name)
                if not os.path.exists(backup):
                    sh(["ditto", cur, backup])
            staged = os.path.join(APPS_DIR, "." + name + ".new")
            shutil.rmtree(staged, ignore_errors=True)
            sh(["ditto", new, staged])
            sh(["codesign", "--verify", "--deep", "--strict", staged])
            old = os.path.join(APPS_DIR, "." + name + ".old")
            shutil.rmtree(old, ignore_errors=True)
            if os.path.exists(cur):
                os.rename(cur, old)
            os.rename(staged, cur)
            shutil.rmtree(old, ignore_errors=True)
            print("installed %s %s" % (name, plist_of(cur)["CFBundleVersion"]))
        launch_mac_app({}, [])
    if args.iphone:
        udid, state = iphone()
        if state != "available":
            raise RuntimeError("iPhone not reachable: %s" % state)
        data = os.path.join(args.rollback, "phone-data-before-%s" % dt.datetime.now().strftime("%Y%m%d-%H%M%S"))
        xcrun("devicectl", "device", "copy", "from", "--device", udid, "--domain-type", "appDataContainer",
              "--domain-identifier", IPHONE_APP[1], "--source", "Library", "--destination", os.path.join(data, "Library"),
              check=False, timeout=300)
        # The copy can stop early and still leave some files, so look for the settings before replacing the app.
        prefs = os.path.join(data, "Library", "Preferences", IPHONE_APP[1] + ".plist")
        if not os.path.exists(prefs) and iphone_app_build(udid):
            raise RuntimeError("the phone app's settings were not copied (unlock the phone and try again); not installing")
        print("phone app data copied to %s (it includes the built-in Tailscale node's key: keep it private)" % data)
        xcrun("devicectl", "device", "install", "app", "--device", udid, os.path.join(args.qa, IPHONE_APP[0]), timeout=600)
        print("iPhone now has %s" % json.dumps(iphone_app_build(udid)))
    return 0


# ------------------------------------------------------------------ the Mac app

def mac_app_running():
    return sh(["pgrep", "-f", "MeowDisplay Dev.app/Contents/MacOS/MeowDisplay Dev"], check=False).returncode == 0


def quit_mac_app():
    if not mac_app_running():
        return
    sh(["osascript", "-e", 'tell application id "%s" to quit' % MAC_APPS["sender"][1]], check=False, timeout=30)
    for _ in range(30):
        if not mac_app_running():
            return
        time.sleep(1)
    raise RuntimeError("the Mac app did not quit")


def launch_mac_app(env, launch_args):
    quit_mac_app()
    cmd = ["open", "-n", os.path.join(APPS_DIR, MAC_APPS["sender"][0])]
    for k, v in env.items():
        cmd += ["--env", "%s=%s" % (k, v)]
    if launch_args:
        cmd += ["--args", *launch_args]
    sh(cmd)


def cmd_restore(_args=None):
    launch_mac_app({}, [])
    print("Mac app relaunched with its own settings")
    return 0


# ------------------------------------------------------------------ run

REDACT = [
    (re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b"), "<ip4>"),
    (re.compile(r"\b[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{0,4}){2,7}(?:%\w+)?\b"), "<ip6>"),
    (re.compile(r"[\w.+-]+@[\w-]+\.[\w.]+"), "<email>"),
    (re.compile(r"peer=[^ ]+"), "peer=<peer>"),
    (re.compile(r'"[^"]*" local='), '"<name>" local='),
]
LOG_KEEP = re.compile(r"routePolicy:|connectDebug: dialStarted|explicit QUIC|senderPipeline:|qaShaper:|qaReceiptGap:"
                      r"|connection path|sessionDebug: (tlsReady|invalidated)|performance lab")


def redact(line):
    # The leading "[hh:mm:ss.mmm]" stamp looks like an IPv6 address to the pattern: keep it.
    stamp, rest = (line[:line.index("]") + 1], line[line.index("]") + 1:]) if line.startswith("[") and "]" in line else ("", line)
    for rx, sub in REDACT:
        rest = rx.sub(sub, rest)
    return stamp + rest


def read_journal(path, since=0):
    if not os.path.exists(path):
        return []
    with open(path) as f:
        return [json.loads(l) for l in f if l.strip()][since:]


def wait_for(predicate, timeout, step=1.0):
    end = time.time() + timeout
    while time.time() < end:
        v = predicate()
        if v:
            return v
        time.sleep(step)
    return None


PIPE_RX = re.compile(r"^\[(\d\d):(\d\d):(\d\d)\.\d+\] senderPipeline: .*?vtOK=(\d+) .*?mbps=([\d.]+)"
                     r"(?: rcpt\(n=(\d+) p50=(\S+) p95=(\S+) max=(\S+)\) win\(on=(\d) out=(\d+) old=(\S+) base=(\S+) holds=(\d+)\))?")


NETDROP_RX = re.compile(r" netDrop=(\d+) ")


def pipeline_series(lines):
    out = []
    for l in lines:
        m = PIPE_RX.match(l)
        if not m:
            continue
        num = lambda s: None if s in (None, "-") else float(s)
        out.append({"t": int(m.group(1)) * 3600 + int(m.group(2)) * 60 + int(m.group(3)), "frames": int(m.group(4)),  # frames encoded that second
                    "mbps": float(m.group(5)), "rcptN": num(m.group(6)), "rcptP50": num(m.group(7)),
                    "rcptP95": num(m.group(8)), "rcptMax": num(m.group(9)), "windowOn": num(m.group(10)),
                    "outstanding": num(m.group(11)), "oldestMs": num(m.group(12)), "baseMs": num(m.group(13)),
                    "holds": num(m.group(14)), "netDrop": int(m2.group(1)) if (m2 := NETDROP_RX.search(l)) else None})
    return out


def pct(values, p):
    values = sorted(v for v in values if v is not None)
    if not values:
        return None
    return values[min(len(values) - 1, max(0, int(round(p * len(values) + 0.5)) - 1))]


def latency_summary(series):
    """Per-second receipt round trips while streaming (seconds with at least one receipt)."""
    live = [s for s in series if s["frames"] > 0]
    with_receipts = [s for s in live if s["rcptN"]]
    return {
        "seconds": len(live),
        "fps_median": pct([s["frames"] for s in live], 0.5),
        "mbps_median": pct([s["mbps"] for s in live], 0.5),
        "receipt_p50_ms_median": pct([s["rcptP50"] for s in with_receipts], 0.5),
        "receipt_p95_ms_p95": pct([s["rcptP95"] for s in with_receipts], 0.95),
        "receipt_max_ms": max([s["rcptMax"] for s in with_receipts if s["rcptMax"] is not None], default=None),
        "oldest_unreceipted_ms_max": max([s["oldestMs"] for s in live if s["oldestMs"] is not None], default=None),
        "seconds_receipt_p95_over_1s": sum(1 for s in with_receipts if (s["rcptP95"] or 0) > 1000),
        "window_off_seconds": sum(1 for s in live if s["windowOn"] == 0),
        "seconds_without_receipts": len(live) - len(with_receipts),
    }


def run_case(name, case, args, udid, out_dir):
    d = os.path.join(out_dir, name)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d)
    result = {"case": name, "started": now_iso(), "definition": case, "status": "FAIL", "reasons": []}

    def finish(status, reason=None):
        result["status"] = status
        if reason:
            result["reasons"].append(reason)
        result["ended"] = now_iso()
        with open(os.path.join(d, "result.json"), "w") as f:
            json.dump(result, f, indent=2, sort_keys=True)
        print("  %s %s%s" % (status, name, (": " + "; ".join(result["reasons"])) if result["reasons"] else ""), flush=True)
        return result

    for need in case.get("requires", []):
        if need == "externalTailscale" and not tailscale_app_connected():
            return finish("BLOCKED", "the Tailscale app's tunnel is not up on this Mac")
    if udid is None or (iphone()[1] != "available" and not wait_for(lambda: iphone()[1] == "available", 120, 5)):
        return finish("BLOCKED", "iPhone not reachable")
    if iphone_unlocked(udid) is False:
        return finish("BLOCKED", "iPhone is locked")

    uses_mac = case.get("mac", True)
    env = {"MEOW_QA_DIR": d, "MEOW_ROUTE_POLICY": case.get("route", "automatic")}
    if case.get("transport"):
        env["MEOW_TRANSPORT_POLICY"] = case["transport"]
    if case.get("shape"):
        env["MEOW_QA_SHAPE"] = case["shape"]
    launch_args = ["-streamingPriority", case.get("priority", "auto")]
    log_start = os.path.getsize(MAC_LOG) if os.path.exists(MAC_LOG) else 0
    journal = os.path.join(d, "journal.jsonl")
    if uses_mac:
        launch_mac_app(env, launch_args)
        launched = wait_for(lambda: [e for e in read_journal(journal) if e["event"] == "launch"], 30)
        if not launched:
            return finish("FAIL", "the Mac app did not start in QA mode (is it a Debug build with QAAutopilot?)")
        result["mac"] = launched[0]
        if case.get("shape") and not launched[0].get("shapeValid"):
            return finish("FAIL", "MEOW_QA_SHAPE was not understood by the app")

    trials = case.get("trials", 3)
    expect_session = uses_mac and case.get("expect", "session") == "session"
    hold = case.get("hold", trials * SECONDS_PER_TRIAL + 45 if case.get("scenario") else 60)
    test_env = dict(os.environ, DEVELOPER_DIR=XCODE,
                    TEST_RUNNER_MEOW_LIVE_SESSION_TESTS="1",
                    TEST_RUNNER_MEOW_QA_ROUTE=case.get("route", "automatic"),
                    TEST_RUNNER_MEOW_QA_HOLD_SECONDS=str(hold),
                    TEST_RUNNER_MEOW_QA_REQUIRE_SESSION="1" if expect_session else "0")
    if case.get("expectRoute"):
        test_env["TEST_RUNNER_MEOW_QA_EXPECT_ROUTE"] = case["expectRoute"]
    if case.get("receiptGap"):
        test_env["TEST_RUNNER_MEOW_QA_RECEIPT_GAP"] = case["receiptGap"]
    for k, v in case.get("testEnv", {}).items():
        test_env["TEST_RUNNER_" + k] = str(v)
    tests = case.get("uitest", [UI_TEST])
    tests = [tests] if isinstance(tests, str) else tests
    xcresult = os.path.join(d, "ui.xcresult")
    cmd = ["xcodebuild", "test-without-building", "-xctestrun", args.xctestrun, "-destination", "id=" + udid,
           *["-only-testing:" + t for t in tests], "-resultBundlePath", xcresult]
    ui_log = open(os.path.join(d, "ui-test.log"), "w")
    ui = subprocess.Popen(cmd, env=test_env, stdout=ui_log, stderr=subprocess.STDOUT)

    def live_session():
        return [e for e in read_journal(journal) if e["event"] == "session" and e.get("state") == "live" and e.get("route") not in (None, "none")]

    session = wait_for(live_session, 150, 2) if uses_mac else None
    if session:
        result["session"] = session[-1]
        if case.get("expectMacRoute") and session[-1].get("route") != case["expectMacRoute"]:
            result["reasons"].append("Mac session route %s, expected %s" % (session[-1].get("route"), case["expectMacRoute"]))
        if case.get("expectProtocol") and session[-1].get("protocol") != case["expectProtocol"]:
            result["reasons"].append("protocol %s, expected %s" % (session[-1].get("protocol"), case["expectProtocol"]))
    if session and case.get("scenario"):
        variant = re.sub(r"[^A-Za-z0-9._-]", "-", name)[:40]
        request = "scenario=%s;trials=%d;variant=%s" % (case["scenario"], trials, variant)
        sh(["defaults", "write", MAC_APPS["sender"][1], START_KEY, "-string", request])
        sh(["notifyutil", "-p", START_NOTIFICATION])
        done = wait_for(lambda: [e for e in read_journal(journal) if e["event"] == "perf" and e.get("phase") in ("finished", "failed", "cancelled")],
                        trials * SECONDS_PER_TRIAL + 120, 2)
        result["perf"] = done[-1] if done else {"phase": "timeout"}
    else:
        done = None
    try:
        ui.wait(timeout=case.get("timeout", hold + 240))
    except subprocess.TimeoutExpired:
        ui.kill()
        result["reasons"].append("the UI test did not finish in time")
    ui_log.close()

    # Evidence: the Mac log for this case (filtered, redacted), the UI test's own marks.
    lines = []
    if os.path.exists(MAC_LOG):
        with open(MAC_LOG, errors="replace") as f:
            f.seek(log_start if os.path.getsize(MAC_LOG) >= log_start else 0)
            lines = [redact(l.rstrip("\n")) for l in f if LOG_KEEP.search(l)]
    with open(os.path.join(d, "mac-log.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    marks = [l.split("QA-EVENT ", 1)[1].strip() for l in open(os.path.join(d, "ui-test.log"), errors="replace") if "QA-EVENT " in l]
    result["uiMarks"] = sorted(set(marks), key=marks.index)
    ui_text = open(os.path.join(d, "ui-test.log"), errors="replace").read()
    result["uiCases"] = {
        "passed": len(re.findall(r"Test Case '.*' passed", ui_text)),
        "failed": len(re.findall(r"Test Case '.*' failed", ui_text)),
        "skipped": len(re.findall(r"Test Case '.*' skipped", ui_text)),
    }
    result["uiFailures"] = sorted(set(re.findall(r"error: -\[\S+ (\w+)\] : (.{0,160})", ui_text)))[:10]
    ui_passed = ui.returncode == 0 and result["uiCases"]["passed"] > 0
    result["uiTest"] = "passed" if ui_passed else "failed (%s)" % ui.returncode
    if result["uiCases"]["skipped"]:
        # A required test that skips (no Mac, missing precondition) proves nothing.
        result["reasons"].append("%d UI test(s) skipped" % result["uiCases"]["skipped"])
    result["latency"] = latency_summary(pipeline_series(lines))
    result["refusals"] = sum(1 for l in lines if "REFUSED" in l)
    result["routeLines"] = [l.split("routePolicy: ", 1)[1] for l in lines if "routePolicy: requested=" in l and "actual=" in l][-3:]

    bundle = None
    if result.get("perf", {}).get("bundle"):
        bundle = os.path.join(d, "perf", result["perf"]["bundle"])
        rep = sh([sys.executable, "-I", PERF_LAB, "report", bundle, "--allow-partial", "--out", os.path.join(d, "perf-report.md")], check=False)
        result["perfReport"] = "perf-report.md" if rep.returncode == 0 else "report refused: " + (rep.stderr or rep.stdout).strip()[-200:]

    # Verdict.
    if "Not authorized for performing UI testing" in ui_text or "is locked" in ui_text or "Device is busy" in ui_text:
        return finish("BLOCKED", "the iPhone refused UI automation (locked or busy): unlock it and rerun")
    if not uses_mac:
        if not ui_passed:
            result["reasons"].append("UI test %s" % result["uiTest"])
        return finish("PASS" if not result["reasons"] else "FAIL")
    if not expect_session:
        if session:
            result["reasons"].append("a session started although this case must be refused")
        if not any(case.get("expectLog", "") in l for l in lines):
            result["reasons"].append("no log line %r" % case.get("expectLog"))
        return finish("PASS" if not result["reasons"] else "FAIL")
    if not session:
        result["reasons"].append("no session reached the Mac")
    if not ui_passed:
        result["reasons"].append("UI test %s" % result["uiTest"])
    if case.get("scenario") and result.get("perf", {}).get("phase") != "finished":
        result["reasons"].append("Performance Lab run %s" % result.get("perf", {}).get("phase"))
    if case.get("scenario") and session:
        # "finished" also follows a session that ended early: every trial must have been measured.
        phases = [e for e in read_journal(journal) if e["event"] == "perf"]
        measured = len({e["phase"] for e in phases if e["phase"].startswith("measuring-")})
        result["trialsMeasured"] = measured
        if measured < trials:
            result["reasons"].append("Performance Lab measured %d of %d trials" % (measured, trials))
        ended = [e for e in read_journal(journal) if e["event"] == "session" and e.get("state") == "ended"]
        if ended and done and ended[0]["t"] < done[-1]["t"]:
            result["reasons"].append("the session ended before the Performance Lab finished")
    hidden = fixture_hidden_trials(bundle)
    if hidden:
        # The capture measured whatever covered the test pattern: neither a pass nor a product failure.
        return finish("BLOCKED", "the test pattern was hidden (covered, off screen or on another Space) in trial(s) %s: "
                      "its numbers are not valid; keep it visible and rerun" % ", ".join(map(str, hidden)))
    limits = case.get("limits", {})
    lat = result["latency"]
    for key, limit in limits.items():
        value = lat.get(key)
        if value is None or value > limit:
            result["reasons"].append("%s = %s (limit %s)" % (key, value, limit))
    return finish("PASS" if not result["reasons"] else "FAIL")


def fixture_hidden_trials(bundle):
    """Trials of a Performance Lab bundle that the app flagged fixtureHidden."""
    if not bundle or not os.path.isdir(bundle):
        return []
    hidden = []
    for name in sorted(os.listdir(bundle)):
        if re.fullmatch(r"trial-\d+\.json", name):
            try:
                with open(os.path.join(bundle, name)) as f:
                    trial = json.load(f)
            except (OSError, ValueError):
                continue
            if "fixtureHidden" in trial.get("issues", []):
                hidden.append(trial.get("trialIndex"))
    return hidden


def cmd_run(args):
    with open(CASES_FILE) as f:
        catalog = json.load(f)
    names = args.cases.split(",") if args.cases else catalog["suites"][args.suite]
    os.makedirs(args.out, exist_ok=True)
    # devicectl reports the phone unavailable for a while after an install or a Wi-Fi hiccup.
    found = wait_for(lambda: (lambda u, st: u if st == "available" else None)(*iphone()), 120, 5)
    udid = found or None
    restored = {"done": False}

    def restore(*_):
        if not restored["done"]:
            restored["done"] = True
            try:
                cmd_restore()
            except Exception as e:  # restoring must not hide the run's own error
                print("restore failed: %s" % e)
        if _:
            sys.exit(130)

    signal.signal(signal.SIGINT, restore)
    signal.signal(signal.SIGTERM, restore)
    results = []
    try:
        for name in names:
            prior = os.path.join(args.out, name, "result.json")
            if not args.rerun and os.path.exists(prior):
                r = json.load(open(prior))
                if r["status"] in ("PASS", "FAIL"):
                    print("  (kept) %s %s" % (r["status"], name))
                    results.append(r)
                    continue
            print("case %s ..." % name, flush=True)
            results.append(run_case(name, catalog["cases"][name], args, udid, args.out))
    finally:
        restore()
    write_summary(args.out, results)
    return 0 if all(r["status"] == "PASS" for r in results) else 1


def write_summary(out, results):
    rows = ["| Case | Status | Route (Mac log) | fps | Mbit/s | receipt p50 | receipt p95 (p95 s) | receipt max | oldest unreceipted | Reasons |",
            "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
    for r in results:
        lat = r.get("latency", {})
        f = lambda k: "-" if lat.get(k) is None else ("%.0f" % lat[k])
        route = (r.get("routeLines") or ["-"])[-1]
        rows.append("| %s | %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
            r["case"], r["status"], route, f("fps_median"), "-" if lat.get("mbps_median") is None else "%.1f" % lat["mbps_median"],
            f("receipt_p50_ms_median"), f("receipt_p95_ms_p95"), f("receipt_max_ms"), f("oldest_unreceipted_ms_max"),
            "; ".join(r.get("reasons", [])) or ""))
    text = "# Device QA results\n\n" + "\n".join(rows) + "\n"
    with open(os.path.join(out, "summary.md"), "w") as f:
        f.write(text)
    with open(os.path.join(out, "results.json"), "w") as f:
        json.dump(results, f, indent=2, sort_keys=True)
    print(text)


def cmd_summary(args):
    results = []
    for name in sorted(os.listdir(args.dir)):
        p = os.path.join(args.dir, name, "result.json")
        if os.path.exists(p):
            results.append(json.load(open(p)))
    write_summary(args.dir, results)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("preflight")
    p = sub.add_parser("identity"); p.add_argument("--qa", required=True)
    p = sub.add_parser("build"); p.add_argument("--src", required=True); p.add_argument("--out", required=True)
    p.add_argument("--number", required=True, type=int); p.add_argument("--version", default="2.3.0")
    p.add_argument("--apps", default="sender,iphone")
    p = sub.add_parser("install"); p.add_argument("--qa", required=True); p.add_argument("--rollback", required=True)
    p.add_argument("--mac", action="store_true"); p.add_argument("--iphone", action="store_true")
    p = sub.add_parser("run"); p.add_argument("--suite", default="smoke"); p.add_argument("--cases")
    p.add_argument("--xctestrun", required=True); p.add_argument("--out", required=True); p.add_argument("--rerun", action="store_true")
    p = sub.add_parser("summary"); p.add_argument("dir")
    sub.add_parser("restore")
    args = ap.parse_args(argv)
    try:
        return {"preflight": cmd_preflight, "identity": cmd_identity, "build": cmd_build, "install": cmd_install,
                "run": cmd_run, "summary": cmd_summary, "restore": cmd_restore}[args.cmd](args)
    except (RuntimeError, FileNotFoundError, subprocess.TimeoutExpired) as e:
        print("error: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
