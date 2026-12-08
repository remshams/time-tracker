"""Check pull request scope selection against committed Git histories."""

from __future__ import annotations

import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path, PurePosixPath
from unittest import mock


SCRIPT = Path(__file__).resolve().parents[1] / "swift-mutation-scope.py"
SPEC = importlib.util.spec_from_file_location("swift_mutation_scope", SCRIPT)
scope = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(scope)

TRACKING = scope.SOURCES + scope.TRACKING
CATALOG = scope.SOURCES + scope.CATALOG
TIME_FORMATTING = scope.SOURCES + scope.TIME_FORMATTING
CHANGE_GUARD = scope.SOURCES + scope.CHANGE_GUARD
PRESENTATION_GATE = scope.SOURCES + scope.PRESENTATION_GATE
DISPLAY_CLOCK = scope.SOURCES + scope.DISPLAY_CLOCK
TRACKING_TEST = scope.TESTS + "Features/Tracking/TrackingStoreTests.swift"


class SwiftMutationScopeTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="tracker-mutation-scope-")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.git("init", "--initial-branch=main")
        self.git("config", "user.name", "Scope fixture")
        self.git("config", "user.email", "scope@example.test")
        for test in scope.TEST_PRODUCTION:
            for name in scope.test_production(test):
                self.write(scope.PACKAGE + scope.SOURCES + name, "func example() -> Bool { true }\n")
        self.write(scope.PACKAGE + TRACKING_TEST, "func testTracking() {}\n")
        self.write("README.md", "Fixture documentation\n")
        self.base = self.commit("Initial package")

    def git(self, *arguments):
        result = subprocess.run(["git", "-C", str(self.root), *arguments], capture_output=True, check=True)
        return result.stdout.decode().strip()

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def commit(self, message):
        self.git("add", "--all")
        self.git("commit", "-m", message)
        return self.git("rev-parse", "HEAD")

    def select(self, head="HEAD", base=None):
        return scope.select_scope(self.root, base or self.base, head)

    def test_production_changes_from_every_pull_request_commit_select_complete_files(self):
        self.write(scope.PACKAGE + TRACKING, "func tracking() -> Bool { false }\n")
        self.commit("Change tracking")
        self.write(scope.PACKAGE + CATALOG, "func catalog() -> Bool { false }\n")
        head = self.commit("Change catalog")

        result = self.select(head)

        self.assertEqual(result["status"], "focused")
        self.assertEqual(result["files"], sorted([TRACKING, CATALOG]))
        self.assertEqual(result["base"], self.base)
        self.assertEqual(result["head"], head)

    def test_comparison_starts_at_merge_base_even_after_base_branch_advances(self):
        self.git("checkout", "-b", "feature")
        self.write(scope.PACKAGE + TRACKING, "func tracking() -> Bool { false }\n")
        head = self.commit("Change tracking")
        self.git("checkout", "main")
        self.write(scope.PACKAGE + CATALOG, "func baseBranchOnly() {}\n")
        advanced_base = self.commit("Advance main")
        self.git("checkout", "feature")

        result = self.select(head, advanced_base)

        self.assertEqual(result["files"], [TRACKING])
        self.assertEqual(result["merge_base"], self.base)

    def test_test_only_change_mutates_the_exercised_production_file(self):
        self.write(scope.PACKAGE + TRACKING_TEST, "func testTrackingElapsedAfterStopping() {}\n")
        self.commit("Change tracking assertions")

        result = self.select()

        self.assertEqual(result["status"], "focused")
        self.assertEqual(result["files"], [TRACKING, CHANGE_GUARD, DISPLAY_CLOCK, PRESENTATION_GATE, TIME_FORMATTING])

    def test_suites_mapped_to_tracking_select_the_time_helpers_once(self):
        for test, sources in scope.TEST_PRODUCTION.items():
            if scope.TRACKING not in sources:
                continue
            with self.subTest(test=test):
                self.assertNotIn(scope.TIME_FORMATTING, sources)
                selected = scope.test_production(test)
                self.assertEqual(selected.count(scope.TIME_FORMATTING), 1)
                self.assertEqual(selected[:len(sources)], sources)

    def test_suites_without_tracking_keep_their_direct_time_helper_mapping(self):
        for test in ("Contracts/ModelsTests.swift", "Shared/TimeFormattingTests.swift"):
            with self.subTest(test=test):
                self.assertNotIn(scope.TRACKING, scope.TEST_PRODUCTION[test])
                self.assertIn(scope.TIME_FORMATTING, scope.TEST_PRODUCTION[test])
                self.assertEqual(scope.test_production(test), scope.TEST_PRODUCTION[test])

    def test_changed_suite_mapped_to_tracking_selects_the_time_helpers(self):
        test = scope.TESTS + "Features/WorklogHistory/HistoryTests.swift"
        self.write(scope.PACKAGE + test, "func testHistoryShowsElapsedTime() {}\n")
        self.commit("Change history assertions")

        result = self.select()

        self.assertEqual(result["status"], "focused")
        self.assertIn(TRACKING, result["files"])
        self.assertIn(TIME_FORMATTING, result["files"])

    def test_direct_tracking_change_does_not_select_the_time_helpers(self):
        self.write(scope.PACKAGE + TRACKING, "func tracking() -> Bool { false }\n")
        self.commit("Change tracking")

        self.assertEqual(self.select()["files"], [TRACKING])

    def test_updated_suite_mappings_include_cross_feature_commands_and_cleanup(self):
        cases = {
            "App/BackgroundRefreshInteractionTests.swift": scope.CREATION,
            "Features/TaskCreation/TaskCreationTests.swift": scope.RENAME,
            "Features/TrackingAutomation/TrackingAutomationTests.swift": scope.CREATION,
            "Support/FixtureCleanupTests.swift": scope.TRACKING,
        }
        for suite, production in cases.items():
            with self.subTest(suite=suite):
                self.git("reset", "--hard", self.base)
                self.git("clean", "-fd")
                self.write(scope.PACKAGE + scope.TESTS + suite, "func testIndependentCommand() {}\n")
                self.commit("Change cross feature assertions")
                result = self.select()
                self.assertEqual(result["status"], "focused", result["review_reasons"])
                self.assertIn(scope.SOURCES + production, result["files"])

    def test_integration_suite_selects_feature_and_coordinator(self):
        test = scope.TESTS + "Features/WorklogMove/WorklogMoveTests.swift"
        self.write(scope.PACKAGE + test, "func testWorklogMoveUpdatesPresentation() {}\n")
        self.commit("Add worklog move assertion")

        result = self.select()

        self.assertEqual(result["status"], "focused")
        self.assertIn(scope.SOURCES + "Features/WorklogMove/WorklogMoveStore.swift", result["files"])
        self.assertIn(scope.SOURCES + scope.FEATURES, result["files"])
        self.assertIn(scope.SOURCES + scope.SPLIT_DURATION, result["files"])
        self.assertNotIn(scope.SOURCES + scope.INDICATOR, result["files"])

    def test_shared_production_source_still_selects_its_entire_file(self):
        name = scope.SOURCES + scope.MODELS
        self.write(scope.PACKAGE + name, "struct UpdatedModel {}\n")
        self.commit("Change shared model")

        self.assertEqual(self.select()["files"], [name])

    def test_connection_suite_selects_the_state_resets_it_asserts(self):
        test = scope.TESTS + "Features/Connection/ConnectionTests.swift"
        self.write(scope.PACKAGE + test, "func testSourceSwitchResetsHistory() {}\n")
        self.commit("Change connection state assertions")

        result = self.select()

        self.assertEqual(result["status"], "focused")
        for source in ["Features/TaskCatalog/TaskCatalogStore.swift", "Features/WorklogHistory/WorklogHistoryStore.swift",
                       "Features/Tracking/TrackingStore.swift"]:
            self.assertIn(scope.SOURCES + source, result["files"])
        self.assertNotIn(scope.SOURCES + scope.INDICATOR, result["files"])

    def test_refresh_presentation_suite_selects_the_stores_its_redraw_counts_read(self):
        test = scope.TESTS + "App/RefreshPresentationTests.swift"
        self.write(scope.PACKAGE + test, "func testPollKeepsListsUnchanged() {}\n")
        self.commit("Change refresh presentation assertions")

        result = self.select()

        self.assertEqual(result["status"], "focused")
        for source in [scope.CATALOG, scope.HISTORY, scope.TOTALS]:
            self.assertIn(scope.SOURCES + source, result["files"])

    def test_store_refresh_suite_selects_the_sync_and_the_stores_its_timer_checks_read(self):
        test = scope.TESTS + "App/StoreRefreshTests.swift"
        self.write(scope.PACKAGE + test, "func testWakeRefreshes() {}\n")
        self.commit("Change refresh assertions")

        result = self.select()

        self.assertEqual(result["status"], "focused")
        for source in [scope.SYNC, scope.TRACKING, scope.TOTALS, scope.TRACKING_AVAILABILITY]:
            self.assertIn(scope.SOURCES + source, result["files"])

    def test_rename_suite_selects_the_creation_and_automation_interactions_it_asserts(self):
        test = scope.TESTS + "Features/TaskRename/TaskRenameTests.swift"
        self.write(scope.PACKAGE + test, "func testPauseBeforeRenameAndCreationExclusivity() {}\n")
        self.commit("Change rename interactions")

        result = self.select()

        self.assertEqual(result["status"], "focused")
        self.assertIn(scope.SOURCES + "Features/TaskCreation/TaskCreationStore.swift", result["files"])
        self.assertIn(scope.SOURCES + "Features/TrackingAutomation/TrackingAutomationStore.swift", result["files"])

    def test_split_suite_selects_the_clock_and_dialog_helpers_its_store_uses(self):
        sources = scope.test_production("Features/WorklogSplit/WorklogSplitTests.swift")

        for source in (scope.SPLIT, scope.DISPLAY_CLOCK, scope.CHANGE_GUARD, scope.PRESENTATION_GATE,
                       scope.WRITE_FAILURE):
            self.assertIn(source, sources)

    def test_move_and_split_suites_both_exercise_the_destination_search(self):
        for suite in ("Features/WorklogMove/WorklogMoveTests.swift", "Features/WorklogSplit/WorklogSplitTests.swift"):
            with self.subTest(suite=suite):
                self.assertIn(scope.DESTINATION_SEARCH, scope.test_production(suite))
                self.git("reset", "--hard", self.base)
                self.git("clean", "-fd")
                self.write(scope.PACKAGE + scope.TESTS + suite, "func testDestinationSearch() {}\n")
                self.commit("Change destination search assertions")

                result = self.select()

                self.assertEqual(result["status"], "focused", result["review_reasons"])
                self.assertIn(scope.SOURCES + scope.DESTINATION_SEARCH, result["files"])

    def test_destination_search_change_selects_only_that_file(self):
        name = scope.SOURCES + scope.DESTINATION_SEARCH
        self.write(scope.PACKAGE + name, "final class WorklogDestinationSearch {}\n")
        self.commit("Change the destination search")

        self.assertEqual(self.select()["files"], [name])

    def test_docs_only_change_records_explicit_empty_scope(self):
        self.write("README.md", "Updated documentation\n")
        self.write(scope.PACKAGE + "README.md", "Package documentation\n")
        self.write(scope.PACKAGE + scope.SOURCES + "README.md", "Production layout documentation\n")
        self.write(scope.PACKAGE + scope.TESTS + "README.md", "Test layout documentation\n")
        self.commit("Update documentation")

        result = self.select()

        self.assertEqual(result["status"], "empty")
        self.assertEqual(result["files"], [])
        self.assertTrue(result["reasons"])

    def test_tooling_only_change_records_empty_production_scope(self):
        self.write("scripts/swift-mutations.py", "# Updated mutation tooling\n")
        self.write("scripts/tests/test_swift_muter_ternary.py", "# Updated tool regression\n")
        self.write(".github/workflows/ci.yml", "name: Updated CI\n")
        self.commit("Update CI tooling")

        result = self.select()

        self.assertEqual(result["status"], "empty")
        self.assertEqual(result["files"], [])

    def test_unmapped_test_requires_review_instead_of_a_full_package_run(self):
        self.write(scope.PACKAGE + scope.TESTS + "Features/New/NewTests.swift", "func testNewFeature() {}\n")
        self.commit("Add unmapped suite")

        result = self.select()

        self.assertEqual(result["status"], "review-required")
        self.assertEqual(result["files"], [])
        self.assertIn("Unmapped test", result["review_reasons"][0])

    def test_shared_test_support_and_package_dependencies_require_review(self):
        for name in [scope.TESTS + "Support/TestSupport.swift", "Package.swift", "Package.resolved"]:
            with self.subTest(path=name):
                self.git("reset", "--hard", self.base)
                self.write(scope.PACKAGE + name, "Updated shared input\n")
                self.commit("Change shared input")
                self.assertEqual(self.select()["status"], "review-required")

    def reviewed_support_baseline(self):
        support = scope.PACKAGE + scope.SHARED_TEST_SUPPORT
        contract = scope.PACKAGE + scope.SOURCES + scope.DEPENDENCIES
        self.write(support, "final class FakeClient {}\n")
        self.write(contract, "protocol TrackerClient {}\n")
        self.base = self.commit("Add the fake client and contract")
        blobs = []
        for text in ("final class FakeClient {}\n", "final class FakeClient { func track() {} }\n"):
            self.write(support, text)
            blobs.append(self.git("hash-object", support))
        adaptations = (
            ("Reviewed blob adaptation", None, tuple(blobs),
             (("protocol TrackerClient {}\n", "protocol TrackerClient { func track() }\n"),),
             ("Features/Tracking/TrackingStoreTests.swift",), ("Features/Tracking/TrackingStoreTests.swift",)),
        )
        replacement = mock.patch.object(scope, "REVIEWED_SUPPORT_ADAPTATIONS", adaptations)
        replacement.start()
        self.addCleanup(replacement.stop)
        return support, contract

    def test_reviewed_support_adaptation_selects_its_affected_suites(self):
        support, contract = self.reviewed_support_baseline()
        self.write(support, "final class FakeClient { func track() {} }\n")
        self.write(contract, "protocol TrackerClient { func track() }\n")
        self.write(scope.PACKAGE + TRACKING_TEST, "func testTracking() { track() }\n")
        self.commit("Adapt the fake client")

        result = self.select()

        self.assertEqual(result["status"], "focused", result["review_reasons"])
        self.assertEqual(
            result["files"],
            [scope.SOURCES + scope.DEPENDENCIES, TRACKING, CHANGE_GUARD, DISPLAY_CLOCK, PRESENTATION_GATE, TIME_FORMATTING])
        self.assertTrue(any("Reviewed blob adaptation" in reason for reason in result["reasons"]))

    def test_reviewed_support_adaptation_rejects_other_edits(self):
        support, contract = self.reviewed_support_baseline()
        variants = {
            "fixture": (support, "final class FakeClient { func other() {} }\n"),
            "contract": (contract, "protocol TrackerClient { func other() }\n"),
            "missing suite": (scope.PACKAGE + TRACKING_TEST, "func testTracking() {}\n"),
        }
        for label, (path, text) in variants.items():
            with self.subTest(change=label):
                self.git("reset", "--hard", self.base)
                self.write(support, "final class FakeClient { func track() {} }\n")
                self.write(contract, "protocol TrackerClient { func track() }\n")
                self.write(scope.PACKAGE + TRACKING_TEST, "func testTracking() { track() }\n")
                self.write(path, text)
                self.commit("Change an unreviewed helper or contract")
                self.assertEqual(self.select()["status"], "review-required")

    def test_reviewed_support_adaptation_without_contract_edits_requires_an_unchanged_contract(self):
        support, contract = self.reviewed_support_baseline()
        _, support_edits, blobs, _, suites, affected = scope.REVIEWED_SUPPORT_ADAPTATIONS[0]
        reviewed = (("Reviewed fixture-only adaptation", support_edits, blobs, None, suites, affected),)
        replacement = mock.patch.object(scope, "REVIEWED_SUPPORT_ADAPTATIONS", reviewed)
        replacement.start()
        self.addCleanup(replacement.stop)
        self.write(support, "final class FakeClient { func track() {} }\n")
        self.write(scope.PACKAGE + TRACKING_TEST, "func testTracking() { track() }\n")
        self.commit("Adapt only the fake client")

        result = self.select()

        self.assertEqual(result["status"], "focused", result["review_reasons"])
        self.assertEqual(result["files"], [TRACKING, CHANGE_GUARD, DISPLAY_CLOCK, PRESENTATION_GATE, TIME_FORMATTING])
        self.assertTrue(any("Reviewed fixture-only adaptation" in reason for reason in result["reasons"]))

        self.write(contract, "protocol TrackerClient { func track() }\n")
        self.commit("Also change the contract")
        self.assertEqual(self.select()["status"], "review-required")

    def reviewed_package_edit(self):
        edits = (
            ("Reviewed platform raise",
             (("platforms: [.macOS(.v14)],", "platforms: [.macOS(.v15)],"),), (scope.CATALOG,)),
        )
        replacement = mock.patch.object(scope, "REVIEWED_PACKAGE_EDITS", edits)
        replacement.start()
        self.addCleanup(replacement.stop)
        manifest = scope.PACKAGE + "Package.swift"
        self.write(manifest, "let package = Package(\n    platforms: [.macOS(.v14)],\n)\n")
        self.base = self.commit("Add package manifest")
        return manifest

    def test_reviewed_package_edit_selects_its_production_files(self):
        manifest = self.reviewed_package_edit()
        self.write(manifest, "let package = Package(\n    platforms: [.macOS(.v15)],\n)\n")
        self.commit("Raise the package platform")

        result = self.select()

        self.assertEqual(result["status"], "focused", result["review_reasons"])
        self.assertEqual(result["files"], [scope.SOURCES + scope.CATALOG])
        self.assertTrue(any("Reviewed platform raise" in reason for reason in result["reasons"]))

    def test_other_package_manifest_edits_still_require_review(self):
        manifest = self.reviewed_package_edit()
        for label, content in {
            "other platform": "let package = Package(\n    platforms: [.macOS(.v26)],\n)\n",
            "extra change": "let package = Package(\n    platforms: [.macOS(.v15)],\n    products: [],\n)\n",
        }.items():
            with self.subTest(change=label):
                self.git("reset", "--hard", self.base)
                self.write(manifest, content)
                self.commit("Change the package manifest")
                self.assertEqual(self.select()["status"], "review-required")

    def reviewed_replacements(self):
        retired_source = scope.SOURCES + "App/RetiredPresentation.swift"
        retired_suite = scope.TESTS + "App/RetiredPresentationTests.swift"
        replacements = {
            retired_source: scope.SOURCES + scope.CATALOG,
            retired_suite: scope.TESTS + "App/RefreshPresentationTests.swift",
        }
        replacement = mock.patch.object(scope, "REVIEWED_REPLACEMENTS", replacements)
        replacement.start()
        self.addCleanup(replacement.stop)
        return retired_source, retired_suite

    def test_reviewed_replacement_accepts_a_deleted_file_with_its_added_successor(self):
        retired_source, retired_suite = self.reviewed_replacements()
        successor_source = scope.REVIEWED_REPLACEMENTS[retired_source]
        self.write(scope.PACKAGE + retired_source, "final class Retired {}\n")
        self.write(scope.PACKAGE + retired_suite, "func testRetired() {}\n")
        self.git("rm", "--cached", "-q", scope.PACKAGE + successor_source)
        (self.root / scope.PACKAGE / successor_source).unlink()
        self.base = self.commit("Add the retired files")
        self.git("rm", "-q", scope.PACKAGE + retired_source, scope.PACKAGE + retired_suite)
        self.write(scope.PACKAGE + successor_source, "final class Successor { var value = 0 }\n")
        self.write(scope.PACKAGE + scope.TESTS + "App/RefreshPresentationTests.swift", "func testSuccessor() {}\n")
        self.commit("Replace the retired files")

        result = self.select()

        self.assertEqual(result["status"], "focused", result["review_reasons"])
        self.assertIn(scope.SOURCES + scope.CATALOG, result["files"])
        self.assertTrue(any("Reviewed replacement" in reason for reason in result["reasons"]))

    def test_reviewed_replacement_reported_as_a_rename_selects_the_successor_scope(self):
        _, retired_suite = self.reviewed_replacements()
        successor_suite = scope.REVIEWED_REPLACEMENTS[retired_suite]
        body = "".join(f"func testPresentation{index}() {{ XCTAssertTrue(true) }}\n" for index in range(20))
        self.write(scope.PACKAGE + retired_suite, body)
        self.base = self.commit("Add the retired suite")
        self.git("mv", scope.PACKAGE + retired_suite, scope.PACKAGE + successor_suite)
        self.write(scope.PACKAGE + successor_suite, body + "func testSuccessor() {}\n")
        self.commit("Rename the retired suite to its successor")

        result = self.select()

        self.assertTrue(result["changes"][0]["status"].startswith("R"), result["changes"])
        self.assertEqual(result["status"], "focused", result["review_reasons"])
        self.assertEqual(
            result["files"], sorted(scope.SOURCES + source for source in scope.test_production(
                successor_suite.removeprefix(scope.TESTS))))
        self.assertTrue(any("Reviewed replacement" in reason for reason in result["reasons"]))

    def test_unreviewed_test_rename_still_requires_review(self):
        retired_suite = scope.TESTS + "App/RetiredTests.swift"
        successor_suite = scope.TESTS + "App/RefreshPresentationTests.swift"
        body = "".join(f"func testPresentation{index}() {{ XCTAssertTrue(true) }}\n" for index in range(20))
        self.write(scope.PACKAGE + retired_suite, body)
        self.base = self.commit("Add an unmapped suite")
        self.git("mv", scope.PACKAGE + retired_suite, scope.PACKAGE + successor_suite)
        self.commit("Rename an unmapped suite")

        self.assertEqual(self.select()["status"], "review-required")

    def test_reviewed_replacement_requires_its_successor_in_the_same_diff(self):
        retired_source, _ = self.reviewed_replacements()
        self.write(scope.PACKAGE + retired_source, "final class Retired {}\n")
        self.base = self.commit("Add the retired source")
        self.git("rm", "-q", scope.PACKAGE + retired_source)
        self.commit("Delete the retired source without a successor")

        self.assertEqual(self.select()["status"], "review-required")

    def test_observation_support_selects_the_production_it_asserts(self):
        self.write(scope.PACKAGE + scope.TESTS + "Support/ObservationProbe.swift", "func assertPublished() {}\n")
        self.commit("Change observation support")

        result = self.select()

        self.assertEqual(result["status"], "focused", result["review_reasons"])
        self.assertEqual(
            result["files"], sorted(scope.SOURCES + source for source in scope.SUPPORT_PRODUCTION[
                "Support/ObservationProbe.swift"]))

    def test_unknown_shared_swift_build_input_requires_review(self):
        self.write(".swiftpm/configuration", "Updated build configuration\n")
        self.commit("Change shared build input")

        self.assertEqual(self.select()["status"], "review-required")

    def test_renamed_source_updates_a_changed_tests_production_mapping(self):
        renamed = scope.SOURCES + "Features/Tracking/ElapsedTrackingStore.swift"
        self.git("mv", scope.PACKAGE + TRACKING, scope.PACKAGE + renamed)
        self.write(scope.PACKAGE + TRACKING_TEST, "func testElapsedAfterRename() {}\n")
        self.commit("Rename tracking source and change test")

        result = self.select()

        self.assertEqual(result["status"], "focused")
        self.assertEqual(result["files"], [renamed, CHANGE_GUARD, DISPLAY_CLOCK, PRESENTATION_GATE, TIME_FORMATTING])
        self.assertEqual(result["changes"][0]["status"], "R100")

    def test_deleted_source_requires_review_and_keeps_other_changed_files(self):
        self.git("rm", scope.PACKAGE + TRACKING)
        self.write(scope.PACKAGE + CATALOG, "func updatedCatalog() {}\n")
        self.commit("Remove tracking source")

        result = self.select()

        self.assertEqual(result["status"], "review-required")
        self.assertEqual(result["files"], [CATALOG])

    def reviewed_deletions(self):
        retired_source = scope.SOURCES + "Features/Retired/RetiredState.swift"
        retired_suite = scope.TESTS + "Features/Retired/RetiredTests.swift"
        deletion = mock.patch.object(scope, "REVIEWED_DELETIONS", frozenset({retired_source, retired_suite}))
        deletion.start()
        self.addCleanup(deletion.stop)
        self.write(scope.PACKAGE + retired_source, "struct RetiredState {}\n")
        self.write(scope.PACKAGE + retired_suite, "func testRetired() {}\n")
        self.base = self.commit("Add the retired files")
        return retired_source, retired_suite

    def test_reviewed_deletion_without_successor_needs_no_review(self):
        retired_source, retired_suite = self.reviewed_deletions()
        self.git("rm", "-q", scope.PACKAGE + retired_source, scope.PACKAGE + retired_suite)
        self.write(scope.PACKAGE + CATALOG, "func updatedCatalog() {}\n")
        self.commit("Remove the retired files")

        result = self.select()

        self.assertEqual(result["status"], "focused", result["review_reasons"])
        self.assertEqual(result["files"], [CATALOG])
        self.assertIn(f"Reviewed deletion without a successor: {scope.PACKAGE + retired_source}", result["reasons"])
        self.assertIn(f"Reviewed deletion without a successor: {scope.PACKAGE + retired_suite}", result["reasons"])

    def test_reviewed_deletion_does_not_cover_edits_or_other_deletions(self):
        retired_source, _ = self.reviewed_deletions()
        self.write(scope.PACKAGE + retired_source, "struct RetiredState { var value = 0 }\n")
        self.git("rm", "-q", scope.PACKAGE + TRACKING)
        self.commit("Edit a reviewed file and delete an unreviewed one")

        result = self.select()

        self.assertEqual(result["status"], "review-required")
        self.assertIn(retired_source, result["files"])
        self.assertTrue(any(TRACKING in reason for reason in result["review_reasons"]))

    def test_reviewed_deletions_name_files_main_no_longer_needs(self):
        for name in scope.REVIEWED_DELETIONS:
            self.assertTrue(name.startswith((scope.SOURCES, scope.TESTS)), name)
            self.assertFalse((scope.ROOT / scope.PACKAGE / name).exists(), name)
            self.assertNotIn(name.removeprefix(scope.TESTS), scope.TEST_PRODUCTION)

    def test_source_moved_out_of_the_package_requires_review(self):
        self.git("mv", scope.PACKAGE + TRACKING, "native-tracking.swift")
        self.commit("Move production source out of portable package")

        result = self.select()

        self.assertEqual(result["status"], "review-required")
        self.assertEqual(result["files"], [])

    def test_source_moved_into_the_package_selects_the_new_path(self):
        self.write("native-tracking.swift", "struct NativeTracking {}\n")
        self.base = self.commit("Add native tracking source")
        imported = scope.SOURCES + "Features/Tracking/ImportedTracking.swift"
        self.git("mv", "native-tracking.swift", scope.PACKAGE + imported)
        self.commit("Move native source into portable package")

        result = self.select()

        self.assertEqual(result["status"], "focused")
        self.assertEqual(result["files"], [imported])

    def test_deleted_mapped_test_still_selects_the_exercised_source(self):
        self.git("rm", scope.PACKAGE + TRACKING_TEST)
        self.commit("Remove tracking assertion")

        self.assertEqual(self.select()["files"], [TRACKING, CHANGE_GUARD, DISPLAY_CLOCK, PRESENTATION_GATE, TIME_FORMATTING])

    def test_stale_test_mapping_requires_review(self):
        self.git("rm", scope.PACKAGE + TRACKING)
        self.base = self.commit("Remove production source before feature branch")
        self.write(scope.PACKAGE + TRACKING_TEST, "func testElapsed() {}\n")
        self.commit("Change test with stale mapping")

        result = self.select()

        self.assertEqual(result["status"], "review-required")
        self.assertIn("stale production source", result["review_reasons"][0])

    def test_source_symlink_cannot_select_outside_the_package(self):
        outside = self.root / "outside.swift"
        outside.write_text("func outsidePackage() {}\n", encoding="utf-8")
        source = self.root / scope.PACKAGE / TRACKING
        source.unlink()
        source.symlink_to(outside)
        self.commit("Replace production source with symlink")

        result = self.select()

        self.assertEqual(result["status"], "review-required")
        self.assertEqual(result["files"], [])

    def test_uncommitted_symlink_is_rejected_even_when_head_tree_is_regular(self):
        self.write(scope.PACKAGE + TRACKING, "func changedTracking() {}\n")
        self.commit("Change production source")
        source = self.root / scope.PACKAGE / TRACKING
        source.unlink()
        source.symlink_to(self.root / "README.md")

        self.assertEqual(self.select()["status"], "review-required")

    def test_symlink_ancestor_above_the_repository_does_not_reject_regular_sources(self):
        self.write(scope.PACKAGE + TRACKING, "func changedTracking() {}\n")
        head = self.commit("Change production source")
        ancestor = self.root / "ancestor"
        ancestor.symlink_to(Path(self.root.anchor), target_is_directory=True)
        repository_alias = ancestor / self.root.relative_to(self.root.anchor)

        result = scope.select_scope(repository_alias, self.base, head)

        self.assertEqual(result["status"], "focused")
        self.assertEqual(result["files"], [TRACKING])
        self.assertEqual(repository_alias.resolve(), self.root.resolve())

    def test_symlink_directory_inside_the_repository_cannot_escape_the_package(self):
        self.write(scope.PACKAGE + TRACKING, "func changedTracking() {}\n")
        self.commit("Change production source")
        source_directory = (self.root / scope.PACKAGE / TRACKING).parent
        outside = self.root / "outside-tracking"
        source_directory.rename(outside)
        source_directory.symlink_to(outside, target_is_directory=True)

        result = self.select()

        self.assertEqual(result["status"], "review-required")
        self.assertEqual(result["files"], [])

    def test_unsafe_new_source_name_never_reaches_muter_arguments(self):
        self.write(scope.PACKAGE + scope.SOURCES + "Features/Tracking/unsafe\nname.swift", "func unsafe() {}\n")
        self.commit("Add source with unsafe filename")

        result = self.select()

        self.assertEqual(result["status"], "review-required")
        self.assertEqual(result["files"], [])

    def test_git_filenames_cannot_execute_shell_commands(self):
        self.write("docs/$(touch unexpected).md", "Documentation\n")
        self.commit("Add shell characters in documentation filename")

        self.assertEqual(self.select()["status"], "empty")
        self.assertFalse((self.root / "unexpected").exists())

    def test_requested_head_must_match_the_checkout(self):
        self.write(scope.PACKAGE + TRACKING, "func changedTracking() {}\n")
        self.commit("Change production")

        with self.assertRaisesRegex(scope.ScopeError, "Check out the requested head"):
            self.select(self.base)

    def test_revision_cannot_be_interpreted_as_a_git_option(self):
        with self.assertRaises(scope.ScopeError):
            self.select(base="--help")

    def test_cli_writes_review_artifact_and_returns_exit_two(self):
        self.write(scope.PACKAGE + "Package.swift", "Updated dependencies\n")
        script = self.root / "scripts/swift-mutation-scope.py"
        script.parent.mkdir()
        shutil.copy2(SCRIPT, script)
        self.commit("Change dependency inputs")
        artifact = self.root / ".build/scope.json"

        result = subprocess.run([sys.executable, str(script), "--base", self.base, "--head", "HEAD",
                                 "--output", str(artifact)], capture_output=True, text=True)

        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(json.loads(artifact.read_text())["status"], "review-required")


class SwiftMutationScopeMapTests(unittest.TestCase):
    def test_every_current_suite_has_a_mapping_to_existing_production_files(self):
        package = SCRIPT.parents[1] / scope.PACKAGE
        test_root = package / scope.TESTS
        tests = {path.relative_to(test_root).as_posix() for path in test_root.rglob("*Tests.swift")}
        self.assertEqual(set(scope.TEST_PRODUCTION), tests)
        for support in scope.SUPPORT_PRODUCTION:
            with self.subTest(support=support):
                self.assertEqual(PurePosixPath(support).parts[0], "Support")
                self.assertTrue((test_root / support).is_file(), support)
        for test, sources in (scope.TEST_PRODUCTION | scope.SUPPORT_PRODUCTION).items():
            with self.subTest(test=test):
                self.assertTrue(sources)
                self.assertEqual(len(sources), len(set(sources)))
                for source in sources:
                    self.assertTrue((package / scope.SOURCES / source).is_file(), source)


if __name__ == "__main__":
    unittest.main()
