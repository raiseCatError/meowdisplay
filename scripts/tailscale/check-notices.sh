#!/bin/bash
# Checks each slice's NOTICES.txt against the license texts of what the slice actually links,
# byte for byte. Run where the framework was built (it needs the build's Go toolchain, module cache
# and libtailscale checkout): release-framework.sh and CI's tailnet-apps job. verify-framework.sh,
# which runs where there are no sources, then holds every later copy to the text checked here
# through the digest in BUILD-INFO.txt.
#
#   scripts/tailscale/check-notices.sh OUT_DIR    (as build-libtailscale.sh left it, with OUT_DIR/.work)
#
# Written apart from build-libtailscale.sh's notices(), so a mistake in one is not repeated in the
# other: it proves the module cache matches libtailscale's go.sum (go mod verify, offline), lists
# each architecture's linked packages, and expects, for every module, each license file
# (LICENSE*, LICENCE*, COPYING*, NOTICE*, PATENTS*) at its root and in every directory between a
# linked package and the root; for Go, its LICENSE and PATENTS; for libtailscale, the license
# files of the pinned checkout.
set -euo pipefail
[[ $# -eq 1 ]] || { sed -n '8p' "$0" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
out=$(cd "$1" && pwd)
work="$out/.work"
# shellcheck source=pins.sh
source "$here/pins.sh"
fail() { echo "error: check-notices: $*" >&2; exit 1; }
[[ -x "$work/go$GO_VERSION/go/bin/go" ]] || fail "no Go toolchain in $work (run where the framework was built)"
src="$work/libtailscale" patched="$work/patched"
[[ "$(git -C "$src" rev-parse HEAD)" == "$LIBTAILSCALE_COMMIT" ]] || fail "$src is not at $LIBTAILSCALE_COMMIT"
[[ -z "$(git -C "$src" status --porcelain --ignored)" ]] || fail "$src has local changes"

tags=$(IFS=,; echo "${OMIT[*]/#/ts_omit_}")
export PATH="$work/go$GO_VERSION/go/bin:$PATH" GOTOOLCHAIN=local GOENV=off GOPROXY=off GOPATH="$work/gopath" \
  GOMODCACHE="$work/gopath/pkg/mod" GOCACHE="$work/gocache" GOFLAGS="-mod=readonly -trimpath -tags=$tags"
[[ "$(go env GOVERSION)" == "go$GO_VERSION" ]] || fail "the toolchain is not go$GO_VERSION"
(cd "$src" && go mod verify >/dev/null) || fail "the module cache does not match libtailscale's go.sum"
# The build's overlay adds files to libtailscale's package main, so the packages listed are the ones
# the build linked. Written here from the source, not taken from the build's work directory.
overlay=$(mktemp "$work/check-notices-overlay.XXXXXX")
trap 'rm -f "$overlay"' EXIT
printf '{"Replace":{"%s":"%s"}}\n' "$patched/meow_quiet_logs.go" "$here/overlay/meow_quiet_logs.go" > "$overlay"

python3 -I - "$out" "$src" "$patched" "$GOMODCACHE" "$(go env GOROOT)" "$LIBTAILSCALE_COMMIT" "$GO_VERSION" "$overlay" <<'PY'
import json, os, re, subprocess, sys

out, src, patched, modcache, goroot, commit, go_version, overlay = sys.argv[1:]
LICENSE = re.compile(r"(licen[cs]e|copying|notice|patents)", re.I)
ROOT_LICENSE = re.compile(r"(licen[cs]e|copying)", re.I)

def fail(message):
    sys.exit(f"error: check-notices: {message}")

def license_names(directory):
    return sorted(n for n in os.listdir(directory)
                  if LICENSE.match(n) and not n.endswith(".go") and os.path.isfile(os.path.join(directory, n))
                  and not os.path.islink(os.path.join(directory, n)))

def section(title, root, names):
    text = b"\n==== " + title.encode() + b"\n"
    for name in names:
        body = open(os.path.join(root, name), "rb").read()
        if not body.strip():
            fail(f"{title}: {name} is empty")
        text += b"\n---- " + name.encode() + b"\n\n" + body + (b"" if body.endswith(b"\n") else b"\n")
    return text

def linked(goos, arch):
    env = dict(os.environ, GOOS=goos, GOARCH=arch, CGO_ENABLED="1")
    listing = subprocess.run(["go", "list", "-overlay", overlay, "-deps", "-json", "."], cwd=patched, env=env,
                             check=True, capture_output=True, text=True).stdout
    decoder, pos, packages = json.JSONDecoder(), 0, []
    while pos < len(listing):
        while pos < len(listing) and listing[pos].isspace():
            pos += 1
        if pos == len(listing):
            break
        package, pos = decoder.raw_decode(listing, pos)
        packages.append(package)
    return packages

def expected(goos, archs):
    modules = {}
    for arch in archs:
        for package in linked(goos, arch):
            module = package.get("Module")
            if not module or module.get("Main"):
                continue
            if module.get("Replace"):
                fail(f"{module['Path']} is replaced; its notices would not describe what is linked")
            directory = os.path.realpath(module["Dir"])
            if not directory.startswith(os.path.realpath(modcache) + os.sep):
                fail(f"{module['Path']} comes from {directory}, outside the verified module cache")
            entry = modules.setdefault((module["Path"], module["Version"]), (directory, set()))
            entry[1].add(os.path.realpath(package["Dir"]))
    text = f"MeowTailnet third-party notices (libtailscale {commit}, Go {go_version})\n".encode()
    text += section(f"Go (runtime and standard library) {go_version}", goroot, ["LICENSE", "PATENTS"])
    text += section(f"github.com/tailscale/libtailscale {commit}", src, license_names(src))
    for (path, version) in sorted(modules):
        root, package_dirs = modules[(path, version)]
        names = set(license_names(root))
        if not any(ROOT_LICENSE.match(n) for n in names):
            fail(f"{path} {version} has no license file at its root")
        for directory in package_dirs:
            while directory.startswith(root + os.sep):
                rel = os.path.relpath(directory, root)
                names.update(f"{rel}/{n}" for n in license_names(directory))
                directory = os.path.dirname(directory)
        text += section(f"{path} {version}", root, sorted(names))
    return text

slices = [
    ("macos-arm64_x86_64", "darwin", ["arm64", "amd64"], "Versions/A/Resources/NOTICES.txt"),
    ("ios-arm64", "ios", ["arm64"], "NOTICES.txt"),
    ("ios-arm64-simulator", "ios", ["arm64"], "NOTICES.txt"),
]
for slice_id, goos, archs, relative in slices:
    path = os.path.join(out, "MeowTailnet.xcframework", slice_id, "MeowTailnet.framework", relative)
    if not os.path.isfile(path):
        fail(f"{slice_id}: no NOTICES.txt")
    actual, want = open(path, "rb").read(), expected(goos, archs)
    if actual != want:
        def files(text):
            pairs, title = [], ""
            for line in text.split(b"\n"):
                if line.startswith(b"==== "):
                    title = line[5:].decode(errors="replace")
                elif line.startswith(b"---- "):
                    pairs.append(f"{title}: {line[5:].decode(errors='replace')}")
            return pairs
        a, w = files(actual), files(want)
        missing = [f for f in w if f not in a][:3]
        extra = [f for f in a if f not in w][:3]
        at = next((i for i in range(min(len(actual), len(want))) if actual[i] != want[i]), min(len(actual), len(want)))
        context = actual[:at].rsplit(b"\n---- ", 1)[-1].split(b"\n", 1)[0].decode(errors="replace")
        fail(f"{slice_id}: NOTICES.txt is not the license text of what it links "
             f"(missing {missing or 'nothing'}, unexpected {extra or 'nothing'}, first difference in '{context}')")
    files = want.count(b"\n---- ")
    print(f"ok {slice_id}: NOTICES.txt is the license text of every linked module ({files} files)")
PY
