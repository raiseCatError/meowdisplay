#!/usr/bin/env python3
"""Export compliance keys of the iOS app, and the fastlane paths that upload it.

App Store Connect reads two Info.plist keys:

- ITSAppUsesNonExemptEncryption: YES says the app's non-exempt encryption is already covered by
  approved documentation, and App Store Connect refuses the upload (error 90592) unless
  ITSEncryptionExportComplianceCode carries that documentation's code. NO declares the app exempt.
- ITSEncryptionExportComplianceCode: the code Apple issues once it approves the documentation.

MeowDisplay bundles encryption that is not Apple's (Built-In Tailscale), so it is never exempt.
The only valid states of the app's Info.plist are therefore:

- neither key: App Store Connect asks the export compliance questions for each build, and the
  owner answers them there (this is the state until Apple approves the documentation);
- YES together with a non-empty code: Apple approved the documentation.

NO, YES without a code, a code without YES and any code other than APPROVED_CODE (None until Apple
issues one, so today both keys must be absent) are refused. Bundles inside the app carry neither
key, and an IPA may not hold two entries with the same path.

The fastlane upload paths are checked by scripts/release/check-fastlane-uploads.rb.

Usage:
  export_compliance.py ipa <path.ipa>      the IPA's app and every bundle inside it
  export_compliance.py app <path.app>      an unpacked app bundle
Prints every problem and exits 1 if there is one.
"""

from __future__ import annotations

import os
import plistlib
import re
import sys
import zipfile

USES = "ITSAppUsesNonExemptEncryption"
CODE = "ITSEncryptionExportComplianceCode"

# The code Apple shows next to MeowDisplay's approved encryption documentation in App Store Connect,
# set in the same reviewed change that adds it to project.yml (MacTests/PrivacyManifestTests reads it
# from here). None until Apple approves the documentation: every code is refused.
APPROVED_CODE = None


def info_problems(info: dict, where: str = "Info.plist") -> list[str]:
    """Problems with the app's own Info.plist keys."""
    problems = []
    uses = info.get(USES)
    has_uses, has_code = USES in info, CODE in info
    if has_uses and uses is False:
        problems.append(f"{where}: {USES} is NO, which declares the app exempt; it bundles non-exempt encryption")
    elif has_uses and uses is not True:
        problems.append(f"{where}: {USES} must be a boolean, got {uses!r}")
    code = info.get(CODE)
    if has_code and not (isinstance(code, str) and code.strip() and code == code.strip()
                         and not re.search(r"\$[({]", code)):
        problems.append(f"{where}: {CODE} must be the code Apple issued, got {code!r}")
    elif has_code and code != APPROVED_CODE:
        problems.append(f"{where}: {CODE} {code!r} is not the approved code (APPROVED_CODE = {APPROVED_CODE!r} "
                        f"in scripts/ci/export_compliance.py)")
    if uses is True and not has_code:
        problems.append(f"{where}: {USES} is YES without {CODE}; App Store Connect refuses it (90592). "
                        f"Leave both keys out until Apple issues the code")
    if has_code and uses is not True:
        problems.append(f"{where}: {CODE} without {USES} = YES")
    return problems


def nested_problems(info: dict, where: str) -> list[str]:
    """Problems with a bundle inside the app (extension, framework, resource bundle)."""
    found = [k for k in (USES, CODE) if k in info]
    return [f"{where}: a bundle inside the app sets {', '.join(found)}; only the app's own Info.plist may"] if found else []


def _bundle_problems(plists: dict[str, bytes], app_root: str) -> list[str]:
    """plists: path -> bytes of every Info.plist under the app; app_root: the app's own directory."""
    main = f"{app_root}/Info.plist"
    if main not in plists:
        return [f"{main}: missing"]
    problems = []
    for path in sorted(plists):
        try:
            info = plistlib.loads(plists[path])
        except Exception as error:  # noqa: BLE001 - any unreadable plist is a problem to report
            problems.append(f"{path}: unreadable ({error})")
            continue
        if not isinstance(info, dict):
            problems.append(f"{path}: not a dictionary")
        elif path == main:
            problems += info_problems(info, path)
        else:
            problems += nested_problems(info, path)
    return problems


def ipa_problems(ipa: str) -> list[str]:
    with zipfile.ZipFile(ipa) as archive:
        names = archive.namelist()
        # Two entries for one path (case ignored, as on a default macOS volume) could unpack differently
        # from what is checked here.
        folded = [n.casefold() for n in names]
        duplicates = sorted({n for n, f in zip(names, folded) if folded.count(f) > 1})
        if duplicates:
            return [f"{ipa}: entries appear more than once (case ignored): {', '.join(duplicates)}"]
        # The app folder, case ignored: an entry spelled differently (payload/A.app/...) unpacks into
        # the same folder on a default macOS volume, so it must not escape the checks below.
        spellings = {m.group(1) for n in names if (m := re.match(r"(payload/[^/]+\.app)/", n, re.IGNORECASE))}
        apps = sorted({a.casefold() for a in spellings})
        if len(apps) != 1:
            return [f"{ipa}: expected one app under Payload/, found {len(apps)}"]
        if len(spellings) != 1 or not next(iter(spellings)).startswith("Payload/"):
            return [f"{ipa}: the app folder is spelled more than one way: {', '.join(sorted(spellings))}"]
        apps = sorted(spellings)
        plists = {n: archive.read(n) for n in names
                  if n.startswith(apps[0] + "/") and os.path.basename(n).casefold() == "info.plist"}
    return _bundle_problems(plists, apps[0])


def app_problems(app: str) -> list[str]:
    app = app.rstrip("/")
    plists = {}
    for directory, _, files in os.walk(app):
        for name in files:
            if name.casefold() == "info.plist":
                path = os.path.join(directory, name)
                with open(path, "rb") as handle:
                    plists[path] = handle.read()
    return _bundle_problems(plists, app)


def main(argv: list[str]) -> int:
    if len(argv) != 3 or argv[1] not in ("ipa", "app"):
        print(__doc__.split("Usage:")[1].strip(), file=sys.stderr)
        return 2
    mode, path = argv[1], argv[2]
    problems = ipa_problems(path) if mode == "ipa" else app_problems(path)
    for problem in problems:
        print(f"error: {problem}", file=sys.stderr)
    if not problems:
        print(f"{path}: export compliance keys valid")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
