//! The options that say which element or point a command means.

use clap::Args;

use super::pair;
use crate::app::App;
use crate::elements::{Aim, Wanted};
use crate::{Failure, Result};

#[derive(Debug, Args)]
pub struct Query {
    #[command(flatten)]
    pub wanted: Wanted,
    /// Which match, from 0. `find` takes the first one without this, the mouse commands need it if several match
    #[arg(long)]
    pub nth: Option<usize>,
    /// Seconds to wait for the element. One that can't take the click yet gets 2 seconds at most
    #[arg(long, default_value_t = 10.0)]
    pub timeout: f64,
}

#[derive(Debug, Args)]
pub struct Target {
    #[command(flatten)]
    pub query: Query,
    /// A point on the screen instead of an element, without looking what is there
    #[arg(long, value_name = "X,Y", allow_hyphen_values = true)]
    at: Option<String>,
}

impl Target {
    /// The point that the pointer goes to: the given one, or the center of the element.
    pub fn point(&self, app: &App, aim: Aim) -> Result<(f64, f64)> {
        if let Some(text) = &self.at {
            return pair(text, ',')
                .ok_or_else(|| Failure::Usage(format!("--at needs x,y, not {text:?}.")));
        }
        let query = &self.query;
        app.wait_for_target(&query.wanted, query.nth, query.timeout, aim)
    }
}

/// Where a drag ends.
#[derive(Debug, Args)]
#[group(required = true, multiple = true)]
pub struct Destination {
    /// Like --role, for the element to drop on
    #[arg(long)]
    to_role: Option<String>,
    #[arg(long)]
    to_id: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    to_name: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    to_contains: Option<String>,
    #[arg(long)]
    to_nth: Option<usize>,
    /// A point on the screen to drop at instead of an element
    #[arg(long, value_name = "X,Y", allow_hyphen_values = true)]
    to_at: Option<String>,
}

impl Destination {
    pub fn target(self, timeout: f64) -> Target {
        Target {
            query: Query {
                wanted: Wanted {
                    role: self.to_role,
                    id: self.to_id,
                    name: self.to_name.into_iter().collect(),
                    contains: self.to_contains,
                    ..Wanted::default()
                },
                nth: self.to_nth,
                timeout,
            },
            at: self.to_at,
        }
    }
}
