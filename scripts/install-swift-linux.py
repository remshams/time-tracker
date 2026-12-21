#!/usr/bin/env python3
"""Install the pinned Swift toolchain on a Linux distribution that Swift has no build for, such as Arch.

Swift publishes builds for a few distributions only. This installs the Ubuntu build in the home folder and fixes what
differs: it links library names that Arch doesn't have to the libraries it has, and wraps the programs that SwiftPM
starts without LD_LIBRARY_PATH. Nothing changes on the shell's PATH. `check.py` finds the toolchain through
`environment()`.
"""

from __future__ import annotations

import hashlib
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path


# The version CI pins in ci.yml and .github/actions/setup-muter.
VERSION = "6.4.4"
NAME = f"swift-{VERSION}-RELEASE-ubuntu24.04"
URL = f"https://download.swift.org/swift-{VERSION}-release/ubuntu2404/swift-{VERSION}-RELEASE/{NAME}.tar.gz"
# Taken from a download whose signature matched the Swift 6.x release signing key from swift.org/keys.
SHA256 = "d43c5cd756284117b617ffc7a2bfa262073c2777eb13c26ef5f2fc68b6e28ef6"
DIRECTORY = Path.home() / ".local/opt"
# Library names the Ubuntu build asks for, and the Arch library that stands in for each.
LIBRARIES = {"libncurses.so.6": "/usr/lib/libncursesw.so.6", "libxml2.so.2": "/usr/lib/libxml2.so.16"}
# SwiftPM drops LD_LIBRARY_PATH when it starts these, so each gets a wrapper that sets it again.
WRAPPED = ("lld", "swift-build-tool", "swift-driver", "swift-frontend", "swift-package")
# exec -a keeps the name the program was called with, because swift, swiftc and others are links to swift-driver.
WRAPPER = """#!/bin/bash
program=$(readlink -f "$0")
export LD_LIBRARY_PATH="${program%/*}/../../../swift-compat${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec -a "$0" "$program.real" "$@"
"""


class InstallError(Exception):
    pass


def matches(variables: dict[str, str]) -> bool:
    """Whether the swift on the PATH has the pinned major and minor version. Xcode ships its own patch release."""
    swift = shutil.which("swift", path=variables.get("PATH"))
    if not swift:
        return False
    try:
        output = subprocess.run([swift, "--version"], env=variables, capture_output=True, text=True,
                                timeout=60, check=False).stdout
    except (OSError, subprocess.TimeoutExpired):
        return False
    major_minor = ".".join(VERSION.split(".")[:2])
    return f"Swift version {major_minor}." in output or f"Swift version {major_minor} " in output


def environment(variables: dict[str, str], directory: Path = DIRECTORY) -> dict[str, str] | None:
    """The variables to run the pinned Swift with: the one on the PATH, or else the one this script installed. None
    means that neither is there."""
    if matches(variables):
        return variables
    libraries = [str(directory / "swift-compat"), variables.get("LD_LIBRARY_PATH", "")]
    installed = {**variables, "PATH": f"{directory / NAME / 'usr/bin'}{os.pathsep}{variables.get('PATH', '')}",
                 "LD_LIBRARY_PATH": os.pathsep.join(filter(None, libraries))}
    return installed if matches(installed) else None


def download(destination: Path) -> None:
    digest = hashlib.sha256()
    with urllib.request.urlopen(URL, timeout=60) as response, destination.open("wb") as target:
        while block := response.read(1 << 20):
            digest.update(block)
            target.write(block)
    if digest.hexdigest() != SHA256:
        raise InstallError(f"The checksum of {URL} doesn't match the pinned one")


def link_libraries(directory: Path, libraries: dict[str, str]) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    for name, library in libraries.items():
        if not Path(library).exists():
            raise InstallError(f"{library} is missing. Install the package that provides it.")
        link = directory / name
        link.unlink(missing_ok=True)
        link.symlink_to(library)


def wrap_programs(binaries: Path) -> None:
    for name in WRAPPED:
        program = binaries / name
        program.rename(binaries / f"{name}.real")
        program.write_text(WRAPPER, encoding="utf-8")
        program.chmod(0o755)


def install(directory: Path) -> None:
    if (platform.system(), platform.machine()) != ("Linux", "x86_64"):
        raise InstallError("This installs Swift for Linux on x86_64 only")
    target = directory / NAME
    if target.exists():
        raise InstallError(f"{target} exists already. Delete it to install again.")
    link_libraries(directory / "swift-compat", LIBRARIES)
    # Beside the target, so the finished toolchain moves into place in one step. /tmp may be too small for it.
    with tempfile.TemporaryDirectory(dir=directory, prefix="swift-install-") as temporary:
        archive = Path(temporary) / "swift.tar.gz"
        print(f"Downloading Swift {VERSION}, about 1.1 GB", flush=True)
        download(archive)
        print("Unpacking it, about 3.5 GB", flush=True)
        subprocess.run(["tar", "-xzf", str(archive), "-C", temporary], check=True)
        wrap_programs(Path(temporary) / NAME / "usr/bin")
        (Path(temporary) / NAME).rename(target)
    subprocess.run([str(target / "usr/bin/swift"), "--version"], check=True)
    print(f"Installed Swift in {target}")


def main() -> int:
    try:
        install(DIRECTORY)
    except (InstallError, OSError, subprocess.CalledProcessError) as error:
        print(f"Swift installation failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
