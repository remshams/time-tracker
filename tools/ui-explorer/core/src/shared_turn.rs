//! The side of `replay` in a turn that several sessions share. The supervisor has the other side.

use std::cell::RefCell;
use std::time::Duration;

use crate::session::Session;
use crate::{Result, processes, supervisor};

const POLL: Duration = Duration::from_millis(50);

/// The turn on the screen that the files of one `replay` share. The supervisor of the last session keeps the screen for
/// a while, so the next one can go on there.
#[derive(Default)]
pub struct SharedTurn {
    /// The last session and the process ID of its supervisor.
    last: RefCell<Option<(Session, u32)>>,
}

impl SharedTurn {
    /// Passes the screen on to this session, or starts a new turn if the old one is over. Returns the supervisor.
    pub fn join(&self, session: &Session) -> Result<u32> {
        let open = self.take().filter(|(last, supervisor)| {
            last.pass_on(*supervisor, &session.name)
                .is_ok_and(|next| next == session.name)
        });
        let supervisor = match open {
            Some((_, supervisor)) => supervisor,
            None => supervisor::spawn(session)?,
        };
        self.last.replace(Some((session.clone(), supervisor)));
        Ok(supervisor)
    }

    /// Lets go of the screen, and returns once it is free.
    pub fn close(&self) {
        if let Some((last, supervisor)) = self.take() {
            // Without this file, the supervisor only waits a little longer.
            let _ = last.pass_on(supervisor, "");
            while processes::exists(supervisor) {
                std::thread::sleep(POLL);
            }
        }
    }

    /// Whether this session is the last one that came into the turn.
    pub fn ends_with(&self, session: &Session) -> bool {
        let last = self.last.borrow();
        last.as_ref()
            .is_some_and(|(last, _)| last.name == session.name)
    }

    /// Whether the last session waited in vain for another copy of the app to quit. The next ones then look only once.
    /// Otherwise a forgotten copy could hold up each file for an hour.
    pub fn gave_up_on_a_copy(&self) -> bool {
        let last = self.last.borrow();
        last.as_ref()
            .and_then(|(last, _)| last.state().ok())
            .is_some_and(|state| state.other_copy)
    }

    fn take(&self) -> Option<(Session, u32)> {
        let last = self.last.take();
        last.filter(|&(_, supervisor)| processes::exists(supervisor))
    }
}
