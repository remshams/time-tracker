#!/usr/bin/env python3
"""Build the pinned Muter tool with Swift 6.4 or newer, unless it is already built.

The pin is a commit, because release 17 reports mutants as missed that are identical to the original code. To update it,
change REVISION and SHA256 and run scripts/swift-mutations.py on the whole package.
"""

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request


ROOT = Path(__file__).resolve().parents[1]
REVISION = "9f6c47f2180bd4c50f67a5e014c55d8dc3d24e03"
SHA256 = "ea906000bd18caaeaf97e5ee39e1178fd659a71054ac55b1438fcc535f3d4269"
URL = f"https://codeload.github.com/muter-mutation-testing/muter/tar.gz/{REVISION}"
OUTPUT = ROOT / ".build/swift-tools"


def unpack(archive: Path, destination: Path) -> None:
    if hashlib.sha256(archive.read_bytes()).hexdigest() != SHA256:
        raise ValueError("Muter source archive checksum does not match the pinned revision")
    with tarfile.open(archive) as source:
        source.extractall(destination, filter="data")


def installed() -> bool:
    """Whether the pinned Muter is built and still runs, which a newer Swift can break."""
    try:
        return ((OUTPUT / "muter-revision.txt").read_text(encoding="utf-8").strip() == REVISION
                and subprocess.run([OUTPUT / "muter", "--version"], capture_output=True).returncode == 0)
    except OSError:
        return False


def install(swift: str, jobs: int) -> Path:
    OUTPUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="muter-install-") as temporary:
        directory = Path(temporary)
        archive = directory / "source.tar.gz"
        print(f"Downloading Muter {REVISION}", flush=True)
        with urllib.request.urlopen(URL, timeout=60) as response:
            with archive.open("wb") as target:
                shutil.copyfileobj(response, target)
        unpack(archive, directory)
        source = directory / f"muter-{REVISION}"
        build = OUTPUT / "muter-build"
        arguments = [swift, "build", "--package-path", str(source),
                     "--scratch-path", str(build), "--force-resolved-versions",
                     "--product", "muter", "-j", str(jobs)]
        subprocess.run(arguments, check=True)
        binary_directory = subprocess.check_output(
            [swift, "build", "--package-path", str(source), "--scratch-path", str(build),
             "--show-bin-path"], text=True,
        ).strip()
        binary = OUTPUT / "muter"
        staged = OUTPUT / "muter.new"
        shutil.copy2(Path(binary_directory) / "muter", staged)
        os.replace(staged, binary)
        (OUTPUT / "muter-revision.txt").write_text(REVISION + "\n", encoding="utf-8")
        print(f"Installed {binary}")
        return binary


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--swift", default="swift")
    parser.add_argument("--jobs", type=int, default=4)
    arguments = parser.parse_args()
    if arguments.jobs < 1:
        parser.error("--jobs must be positive")
    try:
        if installed():
            print(f"Muter {REVISION} is already installed")
        else:
            install(arguments.swift, arguments.jobs)
    except (OSError, ValueError, tarfile.TarError, subprocess.CalledProcessError) as error:
        print(f"Muter installation failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
