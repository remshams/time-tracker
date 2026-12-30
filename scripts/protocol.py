#!/usr/bin/env python3
"""Check that a change to the HTTP API raises the protocol version, and that the docs don't repeat the version.

The server and every client run the same version, and the health check refuses any other. That only works when each
change to the API raises `VERSION` in crates/tracker-protocol/src/lib.rs. Otherwise an app meets an older server that
passes the health check but lacks a route, and needs code for that case.

crates/tracker-protocol/wire.json pins the routes, what their handlers take and return, and the JSON types of a version. `check` fails when the sources
differ from it. `pin` writes it again, and refuses while `VERSION` is still the one on main.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
VERSION_SOURCE = "crates/tracker-protocol/src/lib.rs"
ROUTE_SOURCES = "crates/tracker-server/src"
# The bodies are in tracker-protocol, and the server's handlers declare the query parameters.
TYPE_SOURCES = ("crates/tracker-protocol/src", ROUTE_SOURCES)
PIN = "crates/tracker-protocol/wire.json"
# Its upgrade notes say what the current version needs, so it names that one.
UPGRADE_NOTES = "docs/deployment.md"
DOC_VERSION = re.compile(r"\bprotocol(?: version)?[ -]v?(\d+)\b", re.IGNORECASE)

COMMENT = re.compile(r'("(?:[^"\\]|\\.)*")|//[^\n]*')
ROUTE = re.compile(r"\.route(?=\()")
ROUTE_PATH = re.compile(r'\(\s*"([^"]+)"')
METHOD = re.compile(r"\b(get|post|put|patch|delete|head|options|trace)\((\w*)")
PARAMETER = re.compile(r"(?:\w+\(\(?[\w,]*\)?\)|\w+):(?!:)")
HANDLER = re.compile(r"\basync fn (\w+)\s*(?=\()")
# These add routes or change their paths in a way that routes() doesn't read.
OTHER_ROUTES = re.compile(r"\.(?:nest|nest_service|route_service|fallback|fallback_service)(?=\()")
ITEM = re.compile(r"(?P<attributes>(?:#\[[^\n]*(?:\n[^\n#]*?)*?\]\s*)+)(?:pub(?:\([^)]*\))? )?"
                  r"(?P<kind>struct|enum) (?P<name>\w+)(?:<[^>{(;]*>)?[^{(;]*(?P<open>[{(;])")
CLOSING = {"{": "}", "(": ")"}


class ProtocolError(Exception):
    pass


def production_code(text: str) -> str:
    """The source without comments and without the test module, which ends each file."""
    text = COMMENT.sub(lambda match: match[1] or "", text)
    return re.split(r"^#\[cfg\(test\)\]\s*\nmod \w+ \{", text, maxsplit=1, flags=re.MULTILINE)[0]


def version(text: str) -> int:
    match = re.search(r"^pub const VERSION: u32 = (\d+);$", text, re.MULTILINE)
    if not match:
        raise ProtocolError(f"Can't find VERSION in {VERSION_SOURCE}")
    return int(match[1])


def routes(text: str) -> list[tuple[str, str]]:
    """Each method and path with the name of its handler."""
    code = production_code(text)
    # A route in a form this can't read must not drop out of the comparison.
    if other := OTHER_ROUTES.search(code):
        raise ProtocolError(f"Can't read the routes that {other[0]} adds in {ROUTE_SOURCES}. Use .route instead.")
    found = []
    for route in ROUTE.finditer(code):
        arguments = body(code, route.end())
        path, methods = ROUTE_PATH.match(arguments), METHOD.findall(arguments)
        if not path or not methods:
            raise ProtocolError(f"Can't read the route {' '.join(arguments.split())} in {ROUTE_SOURCES}")
        found += [(f"{method.upper()} {path[1]}", handler) for method, handler in methods]
    return found


def body(code: str, start: int) -> str:
    """The text from the bracket at `start` to the one that closes it."""
    opening = code[start]
    if opening == ";":
        return ""
    depth = 0
    for place in range(start, len(code)):
        depth += (code[place] == opening) - (code[place] == CLOSING[opening])
        if not depth:
            return code[start:place + 1]
    raise ProtocolError("A type in the protocol sources never closes")


def types(text: str) -> dict[str, str]:
    """The serde types of a source, as one line each. Layout, comments, visibility and other derives don't count."""
    code = production_code(text)
    found = {}
    for item in ITEM.finditer(code):
        derives = " ".join(re.findall(r"derive\(([^)]*)\)", item["attributes"]))
        if not re.search(r"\b(?:Serialize|Deserialize)\b", derives):
            continue
        serde = "".join(re.findall(r"#\[serde\(.*?\)\]", item["attributes"], re.DOTALL))
        definition = f"{serde}{item['kind']}{body(code, item.start('open'))}"
        definition = re.sub(r"\bpub(?:\([^)]*\))? ", "", definition)
        found[item["name"]] = one_line(definition)
    return found


def one_line(code: str) -> str:
    code = re.sub(r"\s*([{}()\[\]<>,:=])\s*", r"\1", re.sub(r"\s+", " ", code.strip()))
    return re.sub(r",(?=[})])", "", code)


def handlers(text: str) -> dict[str, str]:
    """What each async function takes and returns, by its name."""
    code = production_code(text)
    found = {}
    for handler in HANDLER.finditer(code):
        parameters = body(code, handler.end())
        returned = code[handler.end() + len(parameters):].split("{", 1)[0]
        # The names of the parameters aren't on the wire.
        found[handler[1]] = PARAMETER.sub("", one_line(parameters + returned))
    return found


def wire(root: Path) -> dict:
    declared: dict[str, str] = {}
    for folder in TYPE_SOURCES:
        for path in sorted((root / folder).rglob("*.rs")):
            for name, definition in types(path.read_text(encoding="utf-8")).items():
                key = name if name not in declared else f"{path.relative_to(root)}: {name}"
                declared[key] = definition
    server = [path.read_text(encoding="utf-8") for path in sorted((root / ROUTE_SOURCES).rglob("*.rs"))]
    signatures = {name: signature for text in server for name, signature in handlers(text).items()}
    served = {route: handler for text in server for route, handler in routes(text)}
    if unknown := sorted(route for route, handler in served.items() if handler not in signatures):
        raise ProtocolError(f"Can't find the handler of {', '.join(unknown)} in {ROUTE_SOURCES}")
    return {
        "version": version((root / VERSION_SOURCE).read_text(encoding="utf-8")),
        "routes": {route: signatures[served[route]] for route in sorted(served)},
        "types": dict(sorted(declared.items())),
    }


def differences(old: dict, new: dict) -> list[str]:
    found = []
    for part in ("routes", "types"):
        before, after = old[part], new[part]
        for name in sorted({*before, *after}):
            if before.get(name) != after.get(name):
                verb = "added" if name not in before else "removed" if name not in after else "changed"
                found.append(f"{verb} {name}")
    return found


def pinned(root: Path) -> dict:
    try:
        return json.loads((root / PIN).read_text(encoding="utf-8"))
    except (FileNotFoundError, ValueError) as error:
        raise ProtocolError(f"Can't read {PIN}: {error}. Take main's copy, then run "
                            "`python3 scripts/protocol.py pin`.") from None


def pin_on_main(root: Path, main: str) -> dict | None:
    """What main pins, or None without a copy of main and before main has the file."""
    shown = subprocess.run(["git", "-C", str(root), "show", f"{main}:{PIN}"], capture_output=True, text=True,
                           check=False)
    return json.loads(shown.stdout) if shown.returncode == 0 else None


def kept_version(root: Path, main: str) -> str | None:
    """Why the sources need a higher version than main's, or None."""
    current, before = wire(root), pin_on_main(root, main)
    if before and current["version"] <= before["version"] and (changes := differences(before, current)):
        return (f"The HTTP API changed ({', '.join(changes)}), but the protocol version is still "
                f"{current['version']}. Raise VERSION in {VERSION_SOURCE} to {before['version'] + 1}, replace "
                f"the note in {UPGRADE_NOTES} with what the upgrade needs and run `python3 scripts/protocol.py pin`.")
    return None


def doc_versions(root: Path) -> list[str]:
    names = subprocess.run(["git", "-C", str(root), "ls-files", "-z", "*.md"], capture_output=True, text=True,
                           check=True).stdout.split("\0")
    current = str(version((root / VERSION_SOURCE).read_text(encoding="utf-8")))
    found = []
    notes = (root / UPGRADE_NOTES).read_text(encoding="utf-8")
    if current not in {match[1] for match in DOC_VERSION.finditer(notes)}:
        found.append(f"{UPGRADE_NOTES} doesn't name protocol {current}. Say there what an upgrade to it needs.")
    for name in names:
        if not (root / name).is_file():
            continue
        for number, line in enumerate((root / name).read_text(encoding="utf-8").split("\n"), 1):
            for match in DOC_VERSION.finditer(line):
                if name == UPGRADE_NOTES and match[1] == current:
                    continue
                if name != UPGRADE_NOTES:
                    advice = (f"goes stale with the next version. Write \"the same protocol version\" or link "
                              f"{UPGRADE_NOTES}, which names the version.")
                else:
                    advice = (f"isn't the current version. Replace the note with what an upgrade to protocol {current} "
                              "needs. Git keeps the old one.")
                found.append(f"{name}:{number}: \"{match[0]}\" {advice}")
    return found


def problems(root: Path, main: str) -> list[str]:
    found = doc_versions(root)
    if kept := kept_version(root, main):
        return [*found, kept]
    old, new = pinned(root), wire(root)
    if changes := differences(old, new):
        # A clone without main reaches this with the old version too.
        found.append(f"{PIN} doesn't match the sources ({', '.join(changes)}). Raise VERSION in {VERSION_SOURCE} "
                     "unless this branch already did, then run `python3 scripts/protocol.py pin`.")
    elif old["version"] != new["version"]:
        found.append(f"{PIN} pins version {old['version']}, but VERSION is {new['version']}. "
                     "Run `python3 scripts/protocol.py pin`.")
    return found


def pin(root: Path, main: str) -> None:
    if kept := kept_version(root, main):
        raise ProtocolError(kept)
    (root / PIN).write_text(json.dumps(wire(root), indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=("check", "pin"))
    parser.add_argument("--main", default="origin/main", help="The branch whose pinned version counts")
    arguments = parser.parse_args()
    try:
        if arguments.command == "pin":
            pin(ROOT, arguments.main)
            print(f"Pinned {PIN}")
            return 0
        found = problems(ROOT, arguments.main)
    except ProtocolError as error:
        print(f"protocol: {error}", file=sys.stderr)
        return 1
    print("\n".join(f"protocol: {problem}" for problem in found), file=sys.stderr, end="\n" if found else "")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
