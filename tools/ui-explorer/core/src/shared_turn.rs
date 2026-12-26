//! The side of `replay` in a turn that several sessions share. The supervisor has the other side.

use std::cell::{Cell, RefCell};
use std::time::Duration;

use crate::session::Session;
use crate::{Result, processes, supervisor};

const POLL: Duration = Duration::from_millis(50);

/// The turn on the screen that the files of one `replay` share. The supervisor of the last session keeps the screen for
/// a while, so the next one can go on there.
#[derive(Default)]
pub struct SharedTurn {
    last: RefCell<Option<Session>>,
    joined: Cell<bool>,
}

impl SharedTurn {
    /// The last session and the supervisor that may still have the screen.
    fn take(&self) -> Option<(Session, u32)> {
        let last = self.last.take()?;
        let pid = last.state().ok()?.supervisor;
        processes::exists(pid).then_some((last, pid))
    }

    /// Passes the screen on to this session, or starts a new turn if the old one is over. Returns the supervisor.
    pub fn join(&self, session: &Session) -> Result<u32> {
        let old = self.take();
        self.last.replace(Some(session.clone()));
        if let Some((last, pid)) = old
            && last.pass_on(&session.name)? == session.name
        {
            self.joined.set(true);
            return Ok(pid);
        }
        self.joined.set(false);
        supervisor::spawn(session)
    }

    /// Lets go of the screen, and returns once it is free.
    pub fn close(&self) -> Result<()> {
        if let Some((last, pid)) = self.take() {
            last.pass_on("")?;
            while processes::exists(pid) {
                std::thread::sleep(POLL);
            }
        }
        Ok(())
    }

    /// Whether the last session came into a turn that had begun before it.
    pub fn joined(&self) -> bool {
        self.joined.get()
    }

    pub fn ends_with(&self, session: &Session) -> bool {
        let last = self.last.borrow();
        last.as_ref().is_some_and(|last| last.name == session.name)
    }
}
