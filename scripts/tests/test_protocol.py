import importlib.util
import json
import subprocess
import tempfile
import unittest
from pathlib import Path


SPEC = importlib.util.spec_from_file_location("protocol", Path(__file__).parents[1] / "protocol.py")
PROTOCOL = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROTOCOL)

MESSAGES = """\
pub const VERSION: u32 = 7;

/// A task, such as `{"id": 1}`.
#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TaskDto {
    pub id: String, // unique
    #[serde(default)]
    pub note: Option<String>,
}

#[derive(Serialize, Deserialize)]
#[serde(
    tag = "action",
    rename_all = "snake_case"
)]
pub enum Change {
    Rename { name: String },
    Archive,
}

#[derive(Debug)]
pub struct NotOnTheWire {
    pub field: String,
}

#[cfg(test)]
mod tests {
    #[derive(Deserialize)]
    struct OnlyInTests {
        field: String,
    }
}
"""
ROUTE_SOURCE = "crates/tracker-server/src/bootstrap.rs"
HANDLER_SOURCE = "crates/tracker-server/src/tasks.rs"
ROUTES = """\
fn router() -> Router {
    Router::new()
        .route("/v1/tasks", get(tasks).post(create_task))
        .route(
            "/v1/tasks/{id}",
            patch(change_task).delete(delete_task),
        )
        .layer(DefaultBodyLimit::max(LIMIT))
}
"""
HANDLERS = """\
pub(super) async fn tasks(State(shared): State<Shared>) -> ApiResult<TaskDto> {
    todo!()
}
pub(super) async fn create_task(
    State(shared): State<Shared>,
    input: Result<Json<TaskDto>, JsonRejection>,
) -> ApiResult<TaskDto> {
    todo!()
}
async fn change_task() -> ApiResult<Change> {}
async fn delete_task() -> StatusCode {}
"""


class ProtocolTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.write(PROTOCOL.VERSION_SOURCE, MESSAGES)
        self.write(ROUTE_SOURCE, ROUTES)
        self.write(HANDLER_SOURCE, HANDLERS)
        self.write("README.md", "Both run the same protocol version.\n")
        self.write(PROTOCOL.UPGRADE_NOTES, "Protocol 7 adds tasks.\n")
        PROTOCOL.pin(self.root, "main")
        self.git("init", "--quiet", "--initial-branch=main")
        self.git("add", "--all")
        self.git("commit", "--quiet", "--message", "main")

    def git(self, *arguments):
        subprocess.run(["git", "-C", self.root, "-c", "user.name=t", "-c", "user.email=t@example.com", *arguments],
                       check=True, capture_output=True)

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def replace(self, name, old, new):
        text = (self.root / name).read_text(encoding="utf-8")
        self.assertEqual(text.count(old), 1)
        self.write(name, text.replace(old, new))

    def problems(self, main="main"):
        return "\n".join(PROTOCOL.problems(self.root, main))

    def test_reads_every_route_and_wire_type(self):
        self.assertEqual(json.loads((self.root / PROTOCOL.PIN).read_text(encoding="utf-8")), {
            "version": 7,
            "routes": {
                "DELETE /v1/tasks/{id}": "()->StatusCode",
                "GET /v1/tasks": "(State<Shared>)->ApiResult<TaskDto>",
                "PATCH /v1/tasks/{id}": "()->ApiResult<Change>",
                "POST /v1/tasks": "(State<Shared>,Result<Json<TaskDto>,JsonRejection>)->ApiResult<TaskDto>",
            },
            "types": {
                "Change": '#[serde(tag="action",rename_all="snake_case")]enum{Rename{name:String},Archive}',
                "TaskDto": "#[serde(deny_unknown_fields)]struct{id:String,#[serde(default)]note:Option<String>}",
            },
        })

    def test_an_unchanged_api_passes(self):
        self.assertEqual(self.problems(), "")

    def test_a_new_route_with_the_old_version_fails_and_cannot_be_pinned(self):
        self.replace(ROUTE_SOURCE, "        .layer(", '        .route("/v1/notes", get(tasks))\n        .layer(')
        problem = self.problems()
        self.assertIn("The HTTP API changed (added GET /v1/notes)", problem)
        self.assertIn("Raise VERSION in crates/tracker-protocol/src/lib.rs to 8", problem)
        with self.assertRaisesRegex(PROTOCOL.ProtocolError, "Raise VERSION"):
            PROTOCOL.pin(self.root, "main")

    def test_a_route_that_returns_another_type_fails(self):
        self.replace(HANDLER_SOURCE, "ApiResult<Change>", "ApiResult<TaskDto>")
        self.assertIn("The HTTP API changed (changed PATCH /v1/tasks/{id})", self.problems())

    def test_a_route_without_a_named_handler_fails(self):
        self.replace(HANDLER_SOURCE, "async fn delete_task", "async fn remove_task")
        with self.assertRaisesRegex(PROTOCOL.ProtocolError, "Can't find the handler of DELETE /v1/tasks/{id}"):
            self.problems()

    def test_a_pin_edited_by_hand_still_fails_against_main(self):
        self.replace(PROTOCOL.VERSION_SOURCE, "    Archive,\n", "")
        self.write(PROTOCOL.PIN, json.dumps(PROTOCOL.wire(self.root)))
        self.assertIn("changed Change", self.problems())

    def test_a_raised_version_passes_once_pinned_and_covers_later_changes_of_the_branch(self):
        self.replace(PROTOCOL.VERSION_SOURCE, "VERSION: u32 = 7", "VERSION: u32 = 8")
        self.write(PROTOCOL.UPGRADE_NOTES, "Protocol 8 changes tasks.\n")
        self.assertIn("pins version 7, but VERSION is 8", self.problems())
        for old in ("    Archive,\n", "    #[serde(default)]\n"):
            self.replace(PROTOCOL.VERSION_SOURCE, old, "")
            self.assertIn("doesn't match the sources", self.problems())
            PROTOCOL.pin(self.root, "main")
            self.assertEqual(self.problems(), "")

    def test_without_main_a_change_still_fails_until_pinned(self):
        self.replace(PROTOCOL.VERSION_SOURCE, "    Archive,\n", "")
        self.assertIn("changed Change). Raise VERSION", self.problems("no-such-branch"))

    def test_layout_comments_and_types_off_the_wire_do_not_count(self):
        self.replace(PROTOCOL.VERSION_SOURCE, "Rename { name: String },", "Rename {\n        /// New.\n        name: String,\n    },")
        self.replace(PROTOCOL.VERSION_SOURCE, "    pub field: String,\n", "")
        self.replace(PROTOCOL.VERSION_SOURCE, "        field: String,\n", "")
        self.assertEqual(self.problems(), "")

    def test_a_route_in_an_unknown_form_fails(self):
        self.replace(ROUTE_SOURCE, '"/v1/tasks", get(tasks)', "TASKS, get(tasks)")
        with self.assertRaisesRegex(PROTOCOL.ProtocolError, "Can't read the route"):
            self.problems()
        self.write(ROUTE_SOURCE, ROUTES.replace(".layer(", '.nest("/v1/notes", notes())\n        .layer('))
        with self.assertRaisesRegex(PROTOCOL.ProtocolError, r"Can't read the routes that \.nest adds"):
            self.problems()

    def test_a_route_or_type_anywhere_in_the_sources_counts(self):
        self.write("crates/tracker-server/src/notes.rs", """\
#[cfg(test)]
mod notes_tests;

#[derive(Deserialize)]
struct NoteQuery<T>
where
    T: Clone,
{
    day: T,
}

async fn notes(Query(query): Query<NoteQuery<u8>>) -> StatusCode {}

fn router() -> Router {
    Router::new().route("/v1/notes", get(notes).head(notes))
}
""")
        problem = self.problems()
        for change in ("added GET /v1/notes", "added HEAD /v1/notes", "added NoteQuery"):
            self.assertIn(change, problem)

    def test_a_missing_pin_names_the_command(self):
        (self.root / PROTOCOL.PIN).unlink()
        with self.assertRaisesRegex(PROTOCOL.ProtocolError, "protocol.py pin"):
            self.problems()

    def test_only_the_upgrade_notes_name_a_version(self):
        for text in ("Servers require protocol 7.", "Servers require `/v1` protocol version 7.", "A protocol-7 client."):
            with self.subTest(text):
                self.write("README.md", text + "\n")
                self.assertIn("README.md:1: ", self.problems())

    def test_the_upgrade_notes_do_not_collect_versions(self):
        self.write(PROTOCOL.UPGRADE_NOTES, "Protocol 7 adds tasks.\nProtocol 6 removes the revision.\n")
        problems = self.problems()
        self.assertIn(f'{PROTOCOL.UPGRADE_NOTES}:2: "Protocol 6" isn\'t the current version. Replace', problems)
        self.assertNotIn(f"{PROTOCOL.UPGRADE_NOTES}:1:", problems)

    def test_the_upgrade_notes_name_the_current_version(self):
        self.write(PROTOCOL.UPGRADE_NOTES, "Update everything together.\n")
        self.assertIn(f"{PROTOCOL.UPGRADE_NOTES} doesn't name protocol 7.", self.problems())


if __name__ == "__main__":
    unittest.main()
