//! The HTTP API, called in process, with one module for each feature.
//! The modules share one test binary because one for each feature takes longer to build and run.

mod daily_notes;
mod inactive_tasks;
mod projects;
mod reports;
mod resources;
mod support;
mod tasks;
mod tracking;
mod worklogs;
mod writes;
