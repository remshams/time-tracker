use std::ffi::c_char;

use serde::Serialize;

use crate::Bridge;
use crate::ffi::{read_text, with_bridge};
use crate::task_list::TaskListJson;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct ReportRowJson {
    pub(super) task_id: String,
    pub(super) duration_microseconds: i64,
}

#[derive(Serialize)]
pub(super) struct ReportJson {
    pub(super) rows: Vec<ReportRowJson>,
    pub(super) now: String,
}

/// The task list and the report that one refresh read together.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TotalsRefreshJson {
    task_list: TaskListJson,
    report: ReportJson,
}

/// Refreshes totals together with the task list and returns both, the task
/// list as `tt_bridge_refresh_resources` returns it.
///
/// # Safety
/// `bridge` must be live and uniquely accessed. Strings must be valid C strings
/// or null. Free the returned owned string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_refresh_totals(
    bridge: *mut Bridge,
    start: *const c_char,
    end: *const c_char,
    now: *const c_char,
) -> *mut c_char {
    // SAFETY: The caller supplies exclusive access to a live bridge or null,
    // and valid C strings or null.
    unsafe {
        with_bridge(bridge, |bridge| {
            let start = read_text(start, "Invalid report start")?;
            let end = read_text(end, "Invalid report end")?;
            let now = read_text(now, "Invalid report timestamp")?;
            let report = bridge.application.refresh_totals(start, end, now)?;
            Ok(TotalsRefreshJson {
                task_list: TaskListJson::refreshed(&bridge.application)?,
                report,
            })
        })
    }
}
