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

NO, YES without a code, a code without YES and an empty or unexpanded code are refused. App
extensions and embedded bundles carry neither key.

The fastlane check keeps every store upload from answering the questions itself: pilot answers
"no non-exempt encryption" (its default) whenever it waits for processing or distributes a build
whose Info.plist has no key, and deliver answers whatever submission_information says.

Usage:
  export_compliance.py ipa <path.ipa>      the IPA's app and every bundle inside it
  export_compliance.py app <path.app>      an unpacked app bundle
  export_compliance.py fastfile <Fastfile> the store upload lanes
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
        apps = sorted({m.group(1) for n in names if (m := re.match(r"(Payload/[^/]+\.app)/", n))})
        if len(apps) != 1:
            return [f"{ipa}: expected one app under Payload/, found {len(apps)}"]
        plists = {n: archive.read(n) for n in names
                  if n.startswith(apps[0] + "/") and os.path.basename(n) == "Info.plist"}
    return _bundle_problems(plists, apps[0])


def app_problems(app: str) -> list[str]:
    app = app.rstrip("/")
    plists = {}
    for directory, _, files in os.walk(app):
        if "Info.plist" in files:
            path = os.path.join(directory, "Info.plist")
            with open(path, "rb") as handle:
                plists[path] = handle.read()
    return _bundle_problems(plists, app)


# MARK: - fastlane

# The only options a store upload may pass. Anything else (changelog, distribution, groups,
# uses_non_exempt_encryption, submission_information, ...) could make it wait, distribute, submit or
# answer the export compliance questions.
UPLOAD_OPTIONS = {
    "upload_to_testflight": {"api_key", "app_identifier", "ipa", "skip_submission", "skip_waiting_for_build_processing"},
    "upload_to_app_store": {"api_key", "app_identifier", "ipa", "skip_metadata", "skip_screenshots",
                            "submit_for_review", "run_precheck_before_submit"},
}
REQUIRED = {
    "upload_to_testflight": {"skip_waiting_for_build_processing": "true"},
    "upload_to_app_store": {"submit_for_review": "false"},
}
# fastlane's other names for the same actions, whose options this check would not read.
ALIASES = re.compile(r"(?<![\w.])(pilot|testflight|deliver|appstore)\s*[(\n]")
LANE = re.compile(r"^\s*(?:private_)?lane\s+:(\w+)\s+do\b")
CHECK = "check_export_compliance("


def _code_lines(text: str) -> list[str]:
    """The Fastfile without whole-line comments (a `#` inside a string or interpolation stays)."""
    return ["" if line.lstrip().startswith("#") else line for line in text.split("\n")]


def _calls(lines: list[str], action: str) -> list[tuple[int, str]]:
    """(line index, argument text) of every call of `action(...)`."""
    text = "\n".join(lines)
    found = []
    for match in re.finditer(rf"(?<![\w.]){action}\s*\(", text):
        depth, i = 1, match.end()
        while i < len(text) and depth:
            depth += {"(": 1, ")": -1}.get(text[i], 0)
            i += 1
        found.append((text.count("\n", 0, match.start()), text[match.end():i - 1]))
    return found


def _lanes(lines: list[str]) -> list[tuple[str, int, int]]:
    """(name, first line, end line) of every lane, ending where the next lane or platform starts."""
    starts = [(i, m.group(1)) for i, line in enumerate(lines) if (m := LANE.match(line))]
    edges = [i for i, line in enumerate(lines) if LANE.match(line) or re.match(r"^\s*platform\s+:", line)]
    lanes = []
    for i, name in starts:
        end = next((e for e in edges if e > i), len(lines))
        lanes.append((name, i, end))
    return lanes


def fastfile_problems(text: str) -> list[str]:
    lines = _code_lines(text)
    problems = []
    for match in ALIASES.finditer("\n".join(lines)):
        problems.append(f"Fastfile: {match.group(1)} is not allowed; upload with upload_to_testflight or "
                        f"upload_to_app_store, whose options this check reads")
    lanes = _lanes(lines)
    by_name = {name: "\n".join(lines[s:e]) for name, s, e in lanes}
    builds_checked = CHECK in by_name.get("build_app_store_ipa", "")
    if not builds_checked:
        problems.append("Fastfile lane build_app_store_ipa: must check the IPA's export compliance keys")
    if not re.search(r"^def check_export_compliance\b", "\n".join(lines), re.M):
        problems.append("Fastfile: check_export_compliance is not defined")
    for action, allowed in UPLOAD_OPTIONS.items():
        for line, args in _calls(lines, action):
            lane = next((name for name, s, e in lanes if s <= line < e), None)
            options = dict(re.findall(r"(?:^|,)\s*(\w+):\s*([^,]+?)\s*(?=,|$)", args.strip(), re.S))
            for key in sorted(set(options) - allowed):
                problems.append(f"Fastfile lane {lane}: {action} must not pass {key}")
            for key, value in REQUIRED[action].items():
                if options.get(key) != value:
                    problems.append(f"Fastfile lane {lane}: {action} must pass {key}: {value}")
            start = next((s for name, s, e in lanes if name == lane), line)
            before = "\n".join(lines[start:line])  # the lane up to the upload
            if not (CHECK in before or ("build_app_store_ipa" in before and builds_checked)):
                problems.append(f"Fastfile lane {lane}: {action} must check the IPA's export compliance keys first")
    return problems


def main(argv: list[str]) -> int:
    if len(argv) != 3 or argv[1] not in ("ipa", "app", "fastfile"):
        print(__doc__.split("Usage:")[1].strip(), file=sys.stderr)
        return 2
    mode, path = argv[1], argv[2]
    if mode == "ipa":
        problems = ipa_problems(path)
    elif mode == "app":
        problems = app_problems(path)
    else:
        with open(path, encoding="utf-8") as handle:
            problems = fastfile_problems(handle.read())
    for problem in problems:
        print(f"error: {problem}", file=sys.stderr)
    if not problems and mode != "fastfile":
        print(f"{path}: export compliance keys valid")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
