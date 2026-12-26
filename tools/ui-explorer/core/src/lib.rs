//! Drives a real app step by step, for exploratory testing. The README beside this crate describes the whole tool.
//!
//! This crate knows neither an app nor a platform. `explorer.toml` names the scripts of the app, and a driver, which
//! is a program of its own, reads the screen and sends the input.

mod app;
mod commands;
mod elements;
mod keys;
mod limits;
mod machine;
mod processes;
mod replay;
mod session;
mod settings;
mod supervisor;
mod turn;

pub use commands::main;
pub use limits::Limits;

/// Why a command didn't do what it was asked to.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Failure {
    /// The command failed and the session goes on.
    Failed(String),
    /// The tool or its driver couldn't do it, which says nothing about the app. The session goes on.
    Blocked(String),
    /// The command itself is wrong, such as an unknown option.
    Usage(String),
    /// No session runs, so no command can.
    Over(String),
}

impl Failure {
    pub(crate) fn code(&self) -> u8 {
        match self {
            Self::Failed(_) | Self::Blocked(_) => 1,
            Self::Usage(_) => 2,
            Self::Over(_) => 3,
        }
    }

    pub(crate) fn text(&self) -> &str {
        match self {
            Self::Failed(text) | Self::Blocked(text) | Self::Usage(text) | Self::Over(text) => text,
        }
    }
}

impl From<std::io::Error> for Failure {
    fn from(error: std::io::Error) -> Self {
        Self::Failed(error.to_string())
    }
}

impl From<serde_json::Error> for Failure {
    fn from(error: serde_json::Error) -> Self {
        Self::Failed(error.to_string())
    }
}

pub(crate) type Result<T> = std::result::Result<T, Failure>;
