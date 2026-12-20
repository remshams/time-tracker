import contextlib
import hashlib
import importlib.util
import io
import os
import shutil
import re
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest import mock


SPEC = importlib.util.spec_from_file_location("install_swift_linux",
                                              Path(__file__).parents[1] / "install-swift-linux.py")
INSTALLER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(INSTALLER)




class InstallSwiftLinuxTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="tracker-swift-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.directory = self.root / "opt"
        self.library = self.root / "libreal.so"
        self.library.write_text("library")
        # A toolchain whose programs print the name they were called with, their arguments and the library path.
        binaries = self.root / "source" / INSTALLER.NAME / "usr/bin"
        binaries.mkdir(parents=True)
        for name in INSTALLER.WRAPPED:
            (binaries / name).write_text('#!/bin/bash\n[ "$1" = --version ] && echo "Swift version 6.4.1 (test)"\n'
                                         'echo "$1 $(readlink -f "$LD_LIBRARY_PATH")"\n')
            (binaries / name).chmod(0o755)
        (binaries / "swift").symlink_to("swift-driver")
        self.archive = self.root / "swift.tar.gz"
        with tarfile.open(self.archive, "w:gz") as archive:
            archive.add(binaries.parents[1], INSTALLER.NAME)
        for name, value in (("URL", self.archive.as_uri()), ("LIBRARIES", {"libold.so": str(self.library)}),
                            ("SHA256", hashlib.sha256(self.archive.read_bytes()).hexdigest())):
            patch = mock.patch.object(INSTALLER, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        platform = mock.patch.multiple(INSTALLER.platform, system=lambda: "Linux", machine=lambda: "x86_64")
        platform.start()
        self.addCleanup(platform.stop)

        # The wrappers need readlink. The PATH holds nothing else, so no swift of the machine gets in the way.
        tools = self.root / "tools"
        tools.mkdir()
        (tools / "readlink").symlink_to(shutil.which("readlink"))
        self.system = os.pathsep + str(tools)

    def install(self):
        with contextlib.redirect_stdout(io.StringIO()):
            INSTALLER.install(self.directory)

    def test_installed_programs_find_the_linked_libraries_without_the_callers_variables(self):
        self.install()
        libraries = self.directory / "swift-compat"
        self.assertEqual((libraries / "libold.so").resolve(), self.library.resolve())
        swift = self.directory / INSTALLER.NAME / "usr/bin/swift"
        output = subprocess.check_output([str(swift), "build"], env={"PATH": os.environ["PATH"]}, text=True)
        self.assertEqual(output.split(), ["build", str(libraries.resolve())])
        self.assertTrue(INSTALLER.matches({"PATH": str(swift.parent) + self.system}))
        self.assertEqual(sorted(path.name for path in self.directory.iterdir()), [INSTALLER.NAME, "swift-compat"])

    def test_the_version_matches_the_one_ci_installs(self):
        repository = Path(__file__).parents[2]
        for name in (".github/workflows/ci.yml", ".github/actions/setup-muter/action.yml"):
            versions = re.findall(r"swift-version: '([^']+)'", (repository / name).read_text(encoding="utf-8"))
            self.assertEqual(set(versions), {INSTALLER.VERSION}, name)

    def test_a_wrong_checksum_installs_nothing(self):
        with mock.patch.object(INSTALLER, "SHA256", "0" * 64), \
                self.assertRaisesRegex(INSTALLER.InstallError, "checksum"):
            self.install()
        self.assertEqual([path.name for path in self.directory.iterdir()], ["swift-compat"])

    def test_an_existing_toolchain_is_kept(self):
        (self.directory / INSTALLER.NAME).mkdir(parents=True)
        with self.assertRaisesRegex(INSTALLER.InstallError, "exists already"):
            self.install()

    def test_a_missing_library_is_named(self):
        with mock.patch.object(INSTALLER, "LIBRARIES", {"libold.so": "/missing/libnew.so"}), \
                self.assertRaisesRegex(INSTALLER.InstallError, "/missing/libnew.so is missing"):
            self.install()

    def test_other_platforms_are_refused(self):
        with mock.patch.object(INSTALLER.platform, "machine", lambda: "aarch64"), \
                self.assertRaisesRegex(INSTALLER.InstallError, "x86_64 only"):
            self.install()

    def test_the_environment_prefers_swift_on_the_path_and_falls_back_to_the_installed_one(self):
        variables = {"PATH": str(self.root / "empty") + self.system, "LD_LIBRARY_PATH": "/other"}
        self.assertIsNone(INSTALLER.environment(variables, self.directory))
        self.install()
        binaries = self.directory / INSTALLER.NAME / "usr/bin"
        found = INSTALLER.environment(variables, self.directory)
        self.assertEqual(found["PATH"], f"{binaries}:{variables['PATH']}")
        self.assertEqual(found["LD_LIBRARY_PATH"], f"{self.directory / 'swift-compat'}:/other")
        with_swift = {"PATH": str(binaries) + self.system}
        self.assertEqual(INSTALLER.environment(with_swift, self.root / "nowhere"), with_swift)
        other = self.root / "other"
        other.mkdir()
        (other / "swift").write_text('#!/bin/sh\necho "Swift version 6.2.3 (other)"\n')
        (other / "swift").chmod(0o755)
        # The pinned toolchain comes first when the PATH has another version, and nothing runs with the other one.
        self.assertEqual(INSTALLER.environment({"PATH": str(other) + self.system}, self.directory)["PATH"],
                         f"{binaries}:{other}{self.system}")
        self.assertIsNone(INSTALLER.environment({"PATH": str(other) + self.system}, self.root / "nowhere"))
        self.assertFalse(INSTALLER.matches({"PATH": str(self.root / "empty")}))


if __name__ == "__main__":
    unittest.main()
