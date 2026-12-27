use std::ffi::{CStr, CString, c_char};

use jiff::Timestamp;
use jiff::tz::TimeZone;
use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

use crate::Bridge;
use crate::failure::BridgeError;

pub(super) fn timestamp(value: Timestamp) -> String {
    tracker_protocol::timestamp::format_microseconds(value)
}

/// A value that the bridge reads from request text.
pub(super) trait BridgeText: Sized {
    fn read(text: &str) -> Option<Self>;
}

impl BridgeText for String {
    fn read(text: &str) -> Option<Self> {
        Some(text.to_owned())
    }
}

impl BridgeText for Timestamp {
    fn read(text: &str) -> Option<Self> {
        tracker_protocol::timestamp::parse(text).ok()
    }
}

impl BridgeText for TimeZone {
    fn read(text: &str) -> Option<Self> {
        tracker_domain::calendar::time_zone(text)
    }
}

macro_rules! bridge_text_from_str {
    ($($kind:ty),* $(,)?) => {
        $(impl BridgeText for $kind {
            fn read(text: &str) -> Option<Self> {
                text.parse().ok()
            }
        })*
    };
}

bridge_text_from_str!(
    tracker_domain::TaskId,
    tracker_domain::ProjectId,
    tracker_domain::WorklogId,
    tracker_domain::NoteDate,
);

fn encode(result: Result<Value, BridgeError>) -> *mut c_char {
    let value = match result {
        Ok(data) => json!({ "data": data }),
        Err(error) => {
            let mut envelope =
                json!({ "error": error.message, "kind": error.kind, "uncertain": error.uncertain });
            if let Some(detail) = error.detail {
                envelope["detail"] = detail.into();
            }
            envelope
        }
    };
    let bytes = serde_json::to_string(&value)
        .unwrap_or_else(|_| "{\"error\":\"JSON encoding failed\"}".to_owned());
    CString::new(bytes)
        .expect("JSON has no raw NUL bytes")
        .into_raw()
}

/// Releases a string returned by this bridge.
///
/// # Safety
/// `value` must be null or a live string pointer returned by this bridge, used once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tt_bridge_string_free(value: *mut c_char) {
    if !value.is_null() {
        // SAFETY: Ownership returns from the caller under this function's contract.
        drop(unsafe { CString::from_raw(value) });
    }
}

/// Runs `body` against an open bridge and encodes its result as a JSON envelope.
/// A null handle returns the "Database is not open" error without running `body`.
///
/// # Safety
/// `bridge` must be null or point to a live, uniquely accessed bridge.
pub(super) unsafe fn with_bridge<T: Serialize>(
    bridge: *mut Bridge,
    body: impl FnOnce(&mut Bridge) -> Result<T, BridgeError>,
) -> *mut c_char {
    // SAFETY: The caller supplies exclusive access to a live bridge or null.
    let Some(bridge) = (unsafe { bridge.as_mut() }) else {
        return encode(Err("Database is not open".to_owned().into()));
    };
    encode(
        body(bridge).and_then(|value| {
            serde_json::to_value(value).map_err(|error| error.to_string().into())
        }),
    )
}

/// Reads a JSON request, runs `body` without a bridge and encodes its result
/// as a JSON envelope. A null or malformed request fails with "Invalid request".
///
/// # Safety
/// A non-null `request` must point to a live, NUL-terminated C string.
pub(super) unsafe fn with_request<R: DeserializeOwned, T: Serialize>(
    request: *const c_char,
    body: impl FnOnce(R) -> Result<T, BridgeError>,
) -> *mut c_char {
    // SAFETY: The caller supplies a valid C string or null.
    let text = unsafe { read_text::<String>(request, "Invalid request") };
    encode(
        text.and_then(|text| {
            serde_json::from_str(&text).map_err(|error| format!("Invalid request: {error}").into())
        })
        .and_then(body)
        .and_then(|value| serde_json::to_value(value).map_err(|error| error.to_string().into())),
    )
}

/// Parses one value of a JSON request, failing with `message`.
pub(super) fn parse<T: BridgeText>(text: &str, message: &str) -> Result<T, BridgeError> {
    T::read(text).ok_or_else(|| message.to_owned().into())
}

/// Parses a required C string argument. Null, non-UTF-8 and unparsable input
/// all fail with `message`.
///
/// # Safety
/// A non-null `value` must point to a live, NUL-terminated C string.
pub(super) unsafe fn read_text<T: BridgeText>(
    value: *const c_char,
    message: &str,
) -> Result<T, BridgeError> {
    // SAFETY: The caller supplies a valid C string or null.
    unsafe { read_optional_text(value, message) }?.ok_or_else(|| message.to_owned().into())
}

/// Parses an optional C string argument. Null means absent; non-UTF-8 and
/// unparsable input fail with `message`.
///
/// # Safety
/// A non-null `value` must point to a live, NUL-terminated C string.
pub(super) unsafe fn read_optional_text<T: BridgeText>(
    value: *const c_char,
    message: &str,
) -> Result<Option<T>, BridgeError> {
    if value.is_null() {
        return Ok(None);
    }
    // SAFETY: The caller supplies a valid C string under this function's contract.
    unsafe { CStr::from_ptr(value) }
        .to_str()
        .ok()
        .and_then(T::read)
        .map(Some)
        .ok_or_else(|| message.to_owned().into())
}
