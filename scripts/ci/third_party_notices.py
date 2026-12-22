#!/usr/bin/env python3
"""The license notices the apps carry.

  third_party_notices.py generate PACKAGES   write the notices from the resolved packages
  third_party_notices.py check PACKAGES      fail unless the committed notices are exactly that
  third_party_notices.py app APP...          fail unless each built app (or Android bundle, .aab)
                                             carries them and LICENSE

PACKAGES is xcodebuild's -clonedSourcePackagesDirPath. To raise a Swift package: change
project.yml and ci_scripts/Package.resolved, resolve the packages, run `generate`, and read the
diff: a new license, a new vendored source or a new copyright holder may need an entry below.

Every resolved package needs an entry in PACKAGES, at the revision Package.resolved pins, so a new
dependency fails here until its license was read. Texts come from the package itself. The few that
a package needs but does not carry are in third_party_licenses/, with their source below.
Android's notices are written and checked by AndroidReceiver/app/build.gradle.kts, from the libraries
Gradle resolves; only `app` reads them here. MeowTailnet.framework has its own NOTICES.txt (scripts/tailscale/check-notices.sh).
"""
from __future__ import annotations

import json
import plistlib
import re
import subprocess
import sys
import zipfile
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
EXTRA = Path(__file__).resolve().parent / "third_party_licenses"
RESOLVED = ROOT / "ci_scripts/Package.resolved"
NAME = "ThirdPartyNotices.txt"
NOTICES = {"mac": ROOT / "MacReceiver" / NAME, "ios": ROOT / "iOS" / NAME}
ANDROID_NOTICES = ROOT / "AndroidReceiver/app/src/main/assets" / NAME
APPS = {"mac": "MeowDisplay for Mac and MeowDisplay Receiver", "ios": "MeowDisplay for iPhone and iPad"}
BORINGSSL = "0226f30467f540a3f62ef48d453f93927da199b6"


@dataclass(frozen=True)
class Text:
    """One license text: a file of the package, the comment that opens one, or a file of EXTRA."""
    title: str
    path: str
    comment: bool = False
    extra: bool = False


@dataclass(frozen=True)
class Package:
    title: str
    texts: tuple[Text, ...]
    apps: frozenset = frozenset({"mac", "ios"})
    # A file of the package and what it must contain: the vendored version EXTRA's texts are for.
    vendored: tuple[str, str] | None = None


# Keyed by the package's identity in Package.resolved.
PACKAGES = {
    "sparkle": Package("Sparkle", (Text("LICENSE", "LICENSE"),), apps=frozenset({"mac"})),
    "swift-asn1": Package("SwiftASN1", (Text("NOTICE.txt", "NOTICE.txt"), Text("LICENSE.txt", "LICENSE.txt"))),
    "swift-certificates": Package("SwiftCertificates", (
        Text("NOTICE.txt", "NOTICE.txt"), Text("LICENSE.txt", "LICENSE.txt"),
        # TimeCalculations.swift is derived from musl; NOTICE.txt links to this text only.
        # https://git.musl-libc.org/cgit/musl/plain/COPYRIGHT
        Text("musl COPYRIGHT", "musl-COPYRIGHT.txt", extra=True))),
    "swift-crypto": Package("SwiftCrypto", (
        Text("NOTICE.txt", "NOTICE.txt"), Text("LICENSE.txt", "LICENSE.txt"),
        # Vendored, without their license files:
        # https://boringssl.googlesource.com/boringssl/+/BORINGSSL/LICENSE and .../third_party/fiat/LICENSE
        Text("BoringSSL LICENSE", "BoringSSL-LICENSE.txt", extra=True),
        Text("fiat-crypto LICENSE (in BoringSSL)", "fiat-crypto-LICENSE.txt", extra=True),
        Text("brg_endian.h (in XKCP)", "Sources/CXKCP/FIPS202-opt64/brg_endian.h", comment=True)),
        vendored=("Sources/CCryptoBoringSSL/hash.txt", BORINGSSL)),
}
# Third-party files kept in this repository, under a license whose text one of the packages carries.
OWN_TREE = {"mac": [
    "Mac/CGVirtualDisplayPrivate.h is by Khaos Tian (https://github.com/KhaosT/CGVirtualDisplay), under the",
    "Apache License, version 2.0: its text is under SwiftASN1 below. Changed: the comments, and one property moved.",
], "ios": []}
# What an app may embed besides Swift's own runtime libraries.
FRAMEWORKS = {"mac": {"Sparkle.framework", "MeowTailnet.framework"}, "ios": {"MeowTailnet.framework"}}


class Problem(Exception):
    pass


def pins(resolved: Path = RESOLVED) -> dict[str, tuple[str, str]]:
    """identity -> (version, revision), as the project resolves them."""
    return {p["identity"]: (p["state"]["version"], p["state"]["revision"])
            for p in json.loads(resolved.read_text())["pins"]}


def project_versions(project: str) -> set[str]:
    """The exact versions project.yml asks for."""
    packages = re.search(r"^packages:\n(.*?)^\S", project, re.M | re.S)
    found = re.findall(r'^\s+(\w+): "?([^"\n]+)"?$', packages[1], re.M) if packages else []
    loose = [f"{k}: {v}" for k, v in found if k not in ("url", "exactVersion")]
    if loose or not found:
        raise Problem(f"project.yml must pin exact package versions, not {loose or 'nothing'}")
    urls = [v.rsplit("/", 1)[-1].removesuffix(".git").lower() for k, v in found if k == "url"]
    return {f"{u} {v}" for u, v in zip(urls, [v for k, v in found if k == "exactVersion"], strict=True)}


def check_pins(resolved: dict[str, tuple[str, str]], project: str) -> None:
    if set(resolved) != set(PACKAGES):
        raise Problem(f"Package.resolved and PACKAGES differ: {sorted(set(resolved) ^ set(PACKAGES))}. "
                      "Read the new package's license, then add or remove its entry")
    wanted, have = project_versions(project), {f"{i} {v}" for i, (v, _) in resolved.items()}
    if wanted != have:
        raise Problem(f"project.yml and Package.resolved pin different versions: {sorted(wanted ^ have)}")


def opening_comment(source: str) -> str:
    match = re.match(r"\s*/\*(.*?)\*/", source, re.S)
    if not match or "copyright" not in match[1].lower():
        raise Problem("no copyright comment at the start of the file")
    return match[1].strip("\n")


def read(checkout: Path, text: Text) -> str:
    path = (EXTRA if text.extra else checkout) / text.path
    try:
        body = path.read_text(encoding="utf-8")
    except OSError as error:
        raise Problem(f"cannot read {text.title}: {error}") from error
    if text.comment:
        body = opening_comment(body)
    if not body.strip():
        raise Problem(f"{path} is empty")
    return "\n".join(line.rstrip() for line in body.strip("\n").splitlines())


def revision(checkout: Path) -> str:
    try:
        return subprocess.run(["git", "-C", str(checkout), "rev-parse", "HEAD"], check=True, capture_output=True,
                              text=True).stdout.strip()
    except subprocess.CalledProcessError as error:
        raise Problem(f"{checkout} is not a checkout: {error.stderr.strip()}") from error


def heading(identity: str, version: str, commit: str) -> str:
    return f"==== {PACKAGES[identity].title} {version} ({commit})"


def render(app: str, packages: Path, resolved: dict[str, tuple[str, str]]) -> str:
    checkouts = {p.name.lower(): p for p in (packages / "checkouts").iterdir() if p.is_dir()}
    if set(checkouts) != set(resolved):
        raise Problem(f"the resolved packages are not Package.resolved's: {sorted(set(checkouts) ^ set(resolved))}")
    lines = [
        f"Third-party software in {APPS[app]}", "",
        "MeowDisplay itself is licensed under the GNU General Public License, version 3 (LICENSE, in this app).",
        "Source code: https://github.com/raiseCatError/meowdisplay",
        "It began as a fork of OpenDisplay (https://github.com/peetzweg/opendisplay) by Philip Poloczek.",
        "Original work Copyright (c) 2026 Philip Poloczek.",
        "The device identity store and TLS setup are adapted from work by gcobc12677 for OpenDisplay",
        "(https://github.com/peetzweg/opendisplay/pull/151), GPL-3.0.",
        "Moving a session between cable and Wi-Fi is adapted from work by kdbhalala for OpenDisplay",
        "(https://github.com/peetzweg/opendisplay/pull/246), and the rules for restarting a listener from",
        "OpenAirDisplay by nmt3325 (https://github.com/nmt3325/openairdisplay), both GPL-3.0.", "",
        "The software below is included under its own terms. Built-In Tailscale carries its notices in",
        "MeowTailnet.framework (NOTICES.txt).",
    ]
    if OWN_TREE[app]:
        lines += ["", *OWN_TREE[app]]
    for identity in sorted(resolved):
        package, (version, commit), checkout = PACKAGES[identity], resolved[identity], checkouts[identity]
        if app not in package.apps:
            continue
        if revision(checkout) != commit:
            raise Problem(f"{package.title} is checked out at another revision than Package.resolved's {commit}")
        if package.vendored:
            path, marker = package.vendored
            if marker not in (checkout / path).read_text(encoding="utf-8"):
                raise Problem(f"{package.title}: {path} no longer names {marker}. Update the vendored license texts")
        lines += ["", "", heading(identity, version, commit)]
        for text in package.texts:
            lines += ["", f"---- {text.title}", "", read(checkout, text)]
    return "\n".join(lines) + "\n"


def headings(text: str) -> list[str]:
    return [line for line in text.splitlines() if line.startswith("==== ")]


def check_android(bundle: Path) -> str:
    try:
        with zipfile.ZipFile(bundle) as archive:
            for committed in (ROOT / "LICENSE", ANDROID_NOTICES):
                entry = f"base/assets/{committed.name}"
                if entry not in archive.namelist():
                    raise Problem(f"{bundle.name} carries no {committed.name}")
                if archive.read(entry) != committed.read_bytes():
                    raise Problem(f"{bundle.name}'s {committed.name} is not {committed.relative_to(ROOT)}")
    except (OSError, zipfile.BadZipFile) as error:
        raise Problem(f"{bundle} is not an Android bundle: {error}") from error
    return f"ok {bundle.name}: LICENSE and {NAME}"


def check_app(bundle: Path) -> str:
    """Every app carries LICENSE and its notices as committed, and embeds nothing they don't cover."""
    if bundle.suffix == ".aab":
        return check_android(bundle)
    mac = (bundle / "Contents").is_dir()
    app, resources = ("mac", bundle / "Contents/Resources") if mac else ("ios", bundle)
    frameworks = bundle / "Contents/Frameworks" if mac else bundle / "Frameworks"
    info = bundle / "Contents/Info.plist" if mac else bundle / "Info.plist"
    try:
        with info.open("rb") as handle:
            name = plistlib.load(handle)["CFBundleIdentifier"]
    except (OSError, KeyError, plistlib.InvalidFileException) as error:
        raise Problem(f"{bundle} is not an app: {error}") from error
    for shipped, committed in ((resources / "LICENSE", ROOT / "LICENSE"), (resources / NAME, NOTICES[app])):
        if not shipped.is_file():
            raise Problem(f"{name} carries no {shipped.name}")
        if shipped.read_bytes() != committed.read_bytes():
            raise Problem(f"{name}'s {shipped.name} is not {committed.relative_to(ROOT)}")
    embedded = {p.name for p in frameworks.iterdir()} if frameworks.is_dir() else set()
    unknown = {n for n in embedded if not re.fullmatch(r"libswift\w+\.dylib", n)} - FRAMEWORKS[app]
    if unknown:
        raise Problem(f"{name} embeds {sorted(unknown)}, which no notice covers")
    if "MeowTailnet.framework" in embedded:
        inner = "Resources/NOTICES.txt" if mac else "NOTICES.txt"
        notices = frameworks / "MeowTailnet.framework" / inner
        if not notices.is_file() or not notices.read_bytes().strip():
            raise Problem(f"{name}'s MeowTailnet.framework carries no NOTICES.txt")
    return f"ok {name}: LICENSE and {NAME}" + (f", {', '.join(sorted(embedded & FRAMEWORKS[app]))}" if embedded else "")


def main(argv: list[str]) -> int:
    try:
        if len(argv) == 3 and argv[1] in ("generate", "check"):
            resolved = pins()
            check_pins(resolved, (ROOT / "project.yml").read_text())
            for app, path in NOTICES.items():
                text = render(app, Path(argv[2]), resolved)
                if argv[1] == "generate":
                    path.write_text(text, encoding="utf-8")
                elif not path.is_file() or path.read_text(encoding="utf-8") != text:
                    raise Problem(f"{path.relative_to(ROOT)} is not what the packages say: run "
                                  "scripts/ci/third_party_notices.py generate and read the diff")
                print(f"ok {path.relative_to(ROOT)}: {len(headings(text))} packages")
        elif len(argv) >= 3 and argv[1] == "app":
            for bundle in argv[2:]:
                print(check_app(Path(bundle)))
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except Problem as problem:
        print(f"::error::third-party notices: {problem}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
