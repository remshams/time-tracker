//! `RemoteApplication` against a real `tt-server` or a stub, with one module for each feature.
//! The modules share one test binary because one for each feature takes longer to build and run.

mod connection;
mod daily_notes;
mod inactive_tasks;
mod projects;
mod reports;
mod support;
mod task_list;
mod tasks;
mod tracking;
mod worklogs;
mod writes;
