import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from contextlib import redirect_stderr


SPEC = importlib.util.spec_from_file_location("omarchy_list_models", Path(__file__).parents[1] / "omarchy-list-models.py")
LISTS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(LISTS)

# The list properties of four stores before they became list models.
OLD_STORES = {
    "Features/WorklogHistory/WorklogHistoryStore.h": "    Q_PROPERTY(QVariantList days READ days NOTIFY daysChanged)\n",
    "Features/DailyTotals/DailyTotalsStore.h": "    Q_PROPERTY(QVariantList shares READ shares NOTIFY totalsChanged)\n",
    "Features/WorklogMove/WorklogDestinationSearch.h":
        "    Q_PROPERTY(QVariantList candidates READ candidates NOTIFY candidatesChanged)\n",
    "Features/BulkTaskArchiving/BulkTaskArchivingStore.h":
        "    Q_PROPERTY(QVariantList tasks READ tasks NOTIFY stateChanged)\n",
}


def messages(text):
    return LISTS.violations(Path("Store.h"), text)


class ViolationTests(unittest.TestCase):
    def test_a_variant_list_property_fails_and_names_the_model_to_copy(self):
        found = messages("Q_PROPERTY(QVariantList rows READ rows NOTIFY rowsChanged)")
        self.assertEqual(len(found), 1)
        self.assertIn("Store.h:1: rows is a QVariantList property", found[0])
        self.assertIn("TaskListModel", found[0])

    def test_a_list_of_variant_maps_fails(self):
        self.assertEqual(len(messages("Q_PROPERTY(QList<QVariantMap> rows READ rows CONSTANT)")), 1)
        self.assertEqual(len(messages("Q_PROPERTY( QList< QVariantMap > rows READ rows CONSTANT)")), 1)

    def test_models_maps_and_other_types_pass(self):
        text = "\n".join([
            "Q_PROPERTY(TaskListModel *model READ model CONSTANT)",
            "Q_PROPERTY(QVariantMap names READ names NOTIFY tasksChanged)",
            "Q_PROPERTY(QStringList entryKeys READ entryKeys NOTIFY entryKeysChanged)",
            "QVariantList rows() const;",
        ])
        self.assertEqual(messages(text), [])

    def test_a_declaration_across_lines_fails_on_its_first_line(self):
        found = messages("class Store {\n    Q_PROPERTY(\n        QVariantList rows READ rows NOTIFY rowsChanged)\n};")
        self.assertEqual(len(found), 1)
        self.assertIn("Store.h:2: rows is a QVariantList property", found[0])

    def test_comments_are_ignored(self):
        self.assertEqual(messages("// Q_PROPERTY(QVariantList rows READ rows)"), [])
        self.assertEqual(messages("/* Q_PROPERTY(QVariantList rows READ rows) */"), [])
        self.assertEqual(messages("/*\n * Q_PROPERTY(QVariantList rows READ rows)\n */"), [])

    def test_string_literals_are_ignored(self):
        self.assertEqual(messages('const char *hint = "Q_PROPERTY(QVariantList rows READ rows)";'), [])

    def test_a_quote_character_starts_no_string(self):
        found = messages("QChar quote = '\"'; Q_PROPERTY(QVariantList rows READ rows)")
        self.assertEqual(len(found), 1)

    def test_a_line_after_a_block_comment_keeps_its_number(self):
        found = messages("/* one\ntwo */ Q_PROPERTY(QVariantList rows READ rows)")
        self.assertEqual(len(found), 1)
        self.assertIn("Store.h:2:", found[0])

    def test_a_comment_marker_inside_a_string_hides_nothing(self):
        found = messages('const char *url = "http://example.com"; Q_PROPERTY(QVariantList rows READ rows)')
        self.assertEqual(len(found), 1)


class CheckTests(unittest.TestCase):
    def write(self, source, files):
        for name, text in files.items():
            path = source / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)

    def test_the_four_old_stores_fail(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory)
            self.write(source, OLD_STORES)
            found = LISTS.check(source)
        self.assertEqual(len(found), 4)
        for name in OLD_STORES:
            self.assertTrue(any(name in message for message in found), name)

    def test_only_features_and_app_headers_are_checked(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory)
            line = "Q_PROPERTY(QVariantList rows READ rows)\n"
            self.write(source, {
                "App/AppStore.h": line,
                "Shared/Helper.h": line,
                "Bridge/Gateway.h": line,
                "Features/Store.cpp": line,
            })
            found = LISTS.check(source)
        self.assertEqual(len(found), 1)
        self.assertIn("App/AppStore.h:1", found[0])

    def test_main_fails_with_findings_and_passes_without(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory)
            self.write(source, {"Features/Store.h": "Q_PROPERTY(TaskListModel *model READ model CONSTANT)\n"})
            self.assertEqual(LISTS.main([str(source)]), 0)
            self.write(source, {"Features/Other.h": "Q_PROPERTY(QVariantList rows READ rows)\n"})
            errors = io.StringIO()
            with redirect_stderr(errors):
                self.assertEqual(LISTS.main([str(source)]), 1)
        self.assertIn("rows is a QVariantList property", errors.getvalue())

    def test_the_app_exposes_no_list_properties(self):
        self.assertEqual(LISTS.check(LISTS.SOURCE), [])


if __name__ == "__main__":
    unittest.main()
