import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

from scripts.swift_muter_tools import run_tool


SPEC = importlib.util.spec_from_file_location(
    "install_swift_muter", Path(__file__).parents[1] / "install-swift-muter.py"
)
INSTALLER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(INSTALLER)
SWIFT = shutil.which(os.environ.get("SWIFT_EXECUTABLE", "swift"))
MUTER = shutil.which(os.environ.get("SWIFT_MUTER_EXECUTABLE", str(INSTALLER.OUTPUT / "muter")))


class MuterInstallerTests(unittest.TestCase):
    @unittest.skipUnless(SWIFT and MUTER,
                         "Requires Swift and the installed Muter tool")
    def test_ternary_comparison_mutants_compile_and_are_killed(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory) / "Probe"
            sources = package / "Sources/Probe"
            tests = package / "Tests/ProbeTests"
            sources.mkdir(parents=True)
            tests.mkdir(parents=True)
            (package / "Package.swift").write_text(
                '// swift-tools-version: 5.9\nimport PackageDescription\n'
                'let package = Package(name: "Probe", targets: [.target(name: "Probe"), '
                '.testTarget(name: "ProbeTests", dependencies: ["Probe"])])\n', encoding="utf-8")
            (sources / "Probe.swift").write_text(
                'func choose(_ condition: Bool, _ active: String?, _ expected: String) -> Bool {\n'
                '    condition ? active == expected : (active != expected)\n}\n', encoding="utf-8")
            (tests / "ProbeTests.swift").write_text(
                'import XCTest\n@testable import Probe\nfinal class ProbeTests: XCTestCase {\n'
                '    func testBothComparisonBranches() {\n'
                '        XCTAssertTrue(choose(true, "task", "task"))\n'
                '        XCTAssertFalse(choose(true, "other", "task"))\n'
                '        XCTAssertFalse(choose(false, "task", "task"))\n'
                '        XCTAssertTrue(choose(false, "other", "task"))\n    }\n}\n', encoding="utf-8")
            configuration = package / "muter.conf.yml"
            configuration.write_text(json.dumps({"executable": SWIFT,
                                                 "arguments": ["test", "-j", "2"],
                                                 "exclude": ["/Tests/", "/Package.swift"],
                                                 "mutationTestWorkers": 2}), encoding="utf-8")
            report = Path(directory) / "report.json"
            result = run_tool([MUTER, "--configuration", str(configuration),
                             "--skip-update-check", "--skip-coverage", "--format", "json",
                             "--output", str(report)], cwd=package, timeout=300)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertTrue(report.exists(), result.stdout + result.stderr)
            contents = json.loads(report.read_text(encoding="utf-8"))
            self.assertGreater(contents["totalAppliedMutationOperators"], 0)
            self.assertEqual(contents["numberOfKilledMutants"], contents["totalAppliedMutationOperators"])
            self.assertTrue(any(entry["mutationPoint"]["mutationOperatorId"] == "SwapTernary"
                                for file in contents["fileReports"] for entry in file["appliedOperators"]))
            self.assertTrue(all(entry["testSuiteOutcome"] == "failed"
                                for file in contents["fileReports"] for entry in file["appliedOperators"]),
                            "Each probe mutant must fail an assertion, rather than crash or fail to compile")
            instrumented = Path(str(package) + "_mutated") / "Sources/Probe/Probe.swift"
            # Reading the environment at every check makes tests with tight loops several times slower.
            self.assertRegex(instrumented.read_text(encoding="utf-8"), r"if \w+\.activeMutant == \d+")

    def test_download_checksum_rejects_changed_source_before_extraction(self):
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "source.tar.gz"
            archive.write_bytes(b"Changed source")
            with self.assertRaisesRegex(ValueError, "checksum"):
                INSTALLER.unpack(archive, Path(directory))

    def test_muter_is_built_only_when_the_pinned_one_is_missing_or_broken(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            muter, marker = output / "muter", output / "muter-revision.txt"

            def installs(revision: str | None, status: int | None) -> bool:
                for path, contents in ((marker, revision), (muter, status)):
                    path.unlink(missing_ok=True)
                    if contents is not None:
                        path.write_text(f"#!/bin/sh\nexit {status}\n" if path == muter else f"{revision}\n",
                                        encoding="utf-8")
                        path.chmod(0o755)
                with mock.patch.object(INSTALLER, "OUTPUT", output), mock.patch.object(INSTALLER, "install") as install, \
                        mock.patch.object(sys, "argv", ["install-swift-muter.py"]), \
                        contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(INSTALLER.main(), 0)
                return install.called

            self.assertFalse(installs(INSTALLER.REVISION, 0))
            for case in ((None, None), (INSTALLER.REVISION, None), ("another-revision", 0), (INSTALLER.REVISION, 127)):
                with self.subTest(case=case):
                    self.assertTrue(installs(*case))


if __name__ == "__main__":
    unittest.main()
