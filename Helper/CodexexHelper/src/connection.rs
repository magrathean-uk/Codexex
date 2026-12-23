use std::error::Error as StdError;
use std::io;
use std::iter::successors;

use anyhow::{Context, Result};
use codex_client::{HttpError, RouteFailureClass};
use tokio::runtime::Builder;
use tokio::time::error::Elapsed;

/// Why a request got no answer from OpenAI.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ConnectionFailure {
    Offline,
    /// Something answered, but it refused the connection or could not secure it.
    Unreachable,
    TimedOut,
}

impl ConnectionFailure {
    pub(crate) fn of(error: &(dyn StdError + 'static)) -> Option<Self> {
        if causes(error).any(|cause| cause.is::<Elapsed>()) {
            return Some(Self::TimedOut);
        }
        let request = causes(error).find_map(|cause| cause.downcast_ref::<HttpError>())?;
        if request.is_timeout() {
            return Some(Self::TimedOut);
        }
        if !request.is_connect() {
            return None;
        }
        let was_refused = causes(request).any(|cause| {
            cause
                .downcast_ref::<io::Error>()
                .is_some_and(|error| error.kind() == io::ErrorKind::ConnectionRefused)
        });
        Some(
            if was_refused || request.failure_class() == Some(RouteFailureClass::TlsError) {
                Self::Unreachable
            } else {
                Self::Offline
            },
        )
    }

    pub(crate) fn message(self) -> &'static str {
        match self {
            Self::Offline => "No internet connection. Try again when you are online.",
            Self::Unreachable => "Could not reach OpenAI. Try again.",
            Self::TimedOut => "OpenAI took too long to respond. Try again.",
        }
    }
}

/// The sentence for a request that brought no usable answer. The library's own text names the
/// address, and a decoding error can quote the answer, so neither is passed on.
pub(crate) fn request_error(error: reqwest::Error) -> anyhow::Error {
    let is_unreadable = error.is_decode() || error.is_body();
    let error = HttpError::from(error);
    anyhow::Error::msg(match ConnectionFailure::of(&error) {
        Some(failure) => failure.message(),
        None if is_unreadable => "OpenAI sent an unexpected reply. Try again.",
        None => ConnectionFailure::Unreachable.message(),
    })
}

pub(crate) fn block_on<T>(future: impl Future<Output = Result<T>>) -> Result<T> {
    let runtime = Builder::new_current_thread()
        .enable_all()
        .build()
        .context("failed to create helper runtime")?;
    let result = runtime.block_on(future);
    // Dropping the runtime would wait for a name lookup without an answer, past every time limit.
    runtime.shutdown_background();
    result
}

fn causes<'a>(
    error: &'a (dyn StdError + 'static),
) -> impl Iterator<Item = &'a (dyn StdError + 'static)> {
    successors(Some(error), |error| next_cause(*error))
}

fn next_cause<'a>(error: &'a (dyn StdError + 'static)) -> Option<&'a (dyn StdError + 'static)> {
    // An I/O error hides the error inside it from `source`.
    match error
        .downcast_ref::<io::Error>()
        .and_then(io::Error::get_ref)
    {
        Some(inner) => Some(inner),
        None => error.source(),
    }
}
