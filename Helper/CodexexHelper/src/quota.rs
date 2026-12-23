use anyhow::Result;
use codex_backend_client::Client as BackendClient;
use codex_login::{
    AuthCredentialsStoreMode, AuthKeyringBackendKind, AuthManager, RefreshTokenError,
    load_auth_dot_json,
};
use codex_protocol::account::PlanType;
use codex_protocol::protocol::{RateLimitReachedType, RateLimitSnapshot, RateLimitWindow};
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::time::Duration;
use tokio::time::{Instant, timeout_at};

use crate::connection::{ConnectionFailure, block_on};
use crate::protocol::HelperResponse;
use crate::state;

/// The XPC service waits 15 seconds for the helper, so that a quota request has to end earlier.
/// A renewal of the sign-in has no such limit: ending it could lose the new token.
const QUOTA_TIME_LIMIT: Duration = Duration::from_secs(12);
const REFRESH_FAILED_MESSAGE: &str =
    "Could not refresh ChatGPT sign-in. Check your connection and try again.";

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct ServiceSnapshotPayload {
    auth_mode: Option<String>,
    snapshot: Option<SnapshotPayload>,
    error_message: Option<String>,
    error_code: Option<ErrorCode>,
}

/// Why there is no reading. The Mac app decides by this code and only shows the message.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
enum ErrorCode {
    Offline,
    TimedOut,
    Refused,
    RateLimited,
    ServerUnavailable,
    InvalidReply,
    NoQuota,
    SignedOut,
    SignInExpired,
    SignInUnreadable,
    Other,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct SnapshotPayload {
    captured_at: f64,
    executable_path: String,
    account: AccountPayload,
    limits: Vec<LimitPayload>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct AccountPayload {
    auth_type: String,
    email: Option<String>,
    plan_type: Option<String>,
    workspace_hash: Option<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct LimitPayload {
    id: String,
    raw_limit_name: Option<String>,
    bucket: String,
    primary: Option<WindowPayload>,
    secondary: Option<WindowPayload>,
    credits: Option<CreditsPayload>,
    usage_block: Option<UsageBlock>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
enum UsageBlock {
    RateLimit,
    WorkspaceCredits,
    WorkspaceLimit,
    SpendLimit,
}

impl UsageBlock {
    /// Only for a reply without a reading. Otherwise the app has its own sentence, with the same words.
    fn message(self) -> &'static str {
        match self {
            Self::RateLimit => "You have reached your usage limit.",
            Self::WorkspaceCredits => "Your workspace has no credits left.",
            Self::WorkspaceLimit => "You have reached the usage limit set in your workspace.",
            Self::SpendLimit => "The spending limit for this account has been reached.",
        }
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct WindowPayload {
    used_percent: f64,
    window_duration_minutes: Option<i64>,
    resets_at: Option<f64>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct CreditsPayload {
    has_credits: bool,
    unlimited: bool,
    balance: Option<String>,
}

pub fn fetch_snapshot() -> Result<HelperResponse> {
    let payload = block_on(fetch_snapshot_payload())?;
    Ok(HelperResponse::Snapshot {
        payload_json: serde_json::to_string(&payload)?,
    })
}

async fn fetch_snapshot_payload() -> Result<ServiceSnapshotPayload> {
    let deadline = Instant::now() + QUOTA_TIME_LIMIT;
    let http_client_factory = state::http_client_factory();
    let codex_home = state::codex_home()?;
    let auth_manager = AuthManager::shared(
        codex_home.clone(),
        false,
        AuthCredentialsStoreMode::File,
        None,
        Some(state::chatgpt_base_url()),
        AuthKeyringBackendKind::default(),
        state::auth_route_config(),
    )
    .await;
    let Some(mut auth) = auth_manager.auth().await else {
        // The library treats a saved sign-in that it cannot read like a missing one.
        let saved_auth = load_auth_dot_json(
            &codex_home,
            AuthCredentialsStoreMode::File,
            AuthKeyringBackendKind::default(),
        );
        return Ok(if saved_auth.is_err() {
            unreadable_sign_in_payload()
        } else {
            signed_out_payload()
        });
    };

    if !auth.is_chatgpt_auth() {
        return Ok(signed_out_error_payload(
            ErrorCode::SignedOut,
            "Codex is not signed in with ChatGPT.",
        ));
    }

    let client = BackendClient::from_auth(state::chatgpt_base_url(), &auth, http_client_factory);
    let mut rate_limit_result = rate_limits(&client, deadline).await;
    if rate_limit_result
        .as_ref()
        .is_err_and(|error| backend_http_status(error) == Some(401))
    {
        let mut recovery = auth_manager.unauthorized_recovery();
        let recovery_result = async {
            while recovery.has_next() {
                let step = recovery.next().await?;
                if step.auth_state_changed() == Some(true) {
                    break;
                }
            }
            Ok::<(), RefreshTokenError>(())
        }
        .await;

        match recovery_result {
            Ok(()) => {
                let Some(refreshed_auth) = auth_manager.auth_cached() else {
                    return Ok(signed_out_payload());
                };
                if !refreshed_auth.is_chatgpt_auth() {
                    return Ok(signed_out_payload());
                }
                auth = refreshed_auth;
                let retry_client = BackendClient::from_auth(
                    state::chatgpt_base_url(),
                    &auth,
                    state::http_client_factory(),
                );
                // Exactly one backend retry with the recovered credential.
                rate_limit_result = rate_limits(&retry_client, deadline).await;
            }
            Err(RefreshTokenError::Permanent(_)) => {
                return Ok(expired_sign_in_payload());
            }
            Err(RefreshTokenError::Transient(error)) => {
                let (code, message) = refresh_failure(&error);
                return Ok(signed_in_error_payload(code, message));
            }
            Err(RefreshTokenError::Policy(_)) => {
                return Ok(signed_in_error_payload(
                    ErrorCode::Other,
                    REFRESH_FAILED_MESSAGE,
                ));
            }
        }
    }

    let raw_limit = match rate_limit_result {
        Ok(limit) => limit,
        Err(error) => {
            let (code, message) = backend_failure(&error);
            return Ok(signed_in_error_payload(code, message));
        }
    };

    let has_usable_credits = raw_limit.credits.as_ref().is_some_and(|credits| {
        credits.unlimited
            || credits
                .balance
                .as_deref()
                .is_some_and(|balance| balance.trim().parse::<f64>().is_ok_and(f64::is_finite))
    });
    let usage_block = usage_block(&raw_limit);
    // The reply names the current plan, the saved sign-in the plan of its last renewal.
    let plan_type = raw_limit
        .plan_type
        .filter(|plan| *plan != PlanType::Unknown)
        .or_else(|| auth.account_plan_type());
    let primary = raw_limit.primary.and_then(window_payload);
    let secondary = raw_limit.secondary.and_then(window_payload);
    if primary.is_none() && secondary.is_none() && !has_usable_credits {
        return Ok(signed_in_error_payload(
            ErrorCode::NoQuota,
            usage_block.map_or(
                "Signed in, but no quota windows were returned for this account.",
                UsageBlock::message,
            ),
        ));
    }

    let limit = LimitPayload {
        bucket: "codex".to_string(),
        id: raw_limit.limit_id.unwrap_or_else(|| "codex".to_string()),
        raw_limit_name: raw_limit.limit_name,
        primary,
        secondary,
        credits: raw_limit.credits.map(|credits| CreditsPayload {
            has_credits: credits.has_credits,
            unlimited: credits.unlimited,
            balance: credits.balance,
        }),
        usage_block,
    };

    let limits = vec![limit];

    let snapshot = SnapshotPayload {
        captured_at: std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_secs_f64(),
        executable_path: state::executable_path(),
        account: AccountPayload {
            auth_type: "chatGPT".to_string(),
            email: auth.get_account_email(),
            plan_type: plan_type.map(|plan| format!("{plan:?}")),
            workspace_hash: auth.get_account_id().as_deref().and_then(workspace_hash),
        },
        limits,
    };

    Ok(ServiceSnapshotPayload {
        auth_mode: Some("chatGPT".to_string()),
        snapshot: Some(snapshot),
        error_message: None,
        error_code: None,
    })
}

async fn rate_limits(client: &BackendClient, deadline: Instant) -> Result<RateLimitSnapshot> {
    timeout_at(deadline, client.get_rate_limits())
        .await
        .unwrap_or_else(|elapsed| Err(elapsed.into()))
}

/// A percentage below zero is no reading, and a reset time of zero or less is no time.
fn window_payload(window: RateLimitWindow) -> Option<WindowPayload> {
    if window.used_percent < 0.0 {
        return None;
    }
    Some(WindowPayload {
        used_percent: window.used_percent,
        window_duration_minutes: window.window_minutes,
        resets_at: window
            .resets_at
            .filter(|value| *value > 0)
            .map(|value| value as f64),
    })
}

fn usage_block(limit: &RateLimitSnapshot) -> Option<UsageBlock> {
    match limit.rate_limit_reached_type {
        Some(RateLimitReachedType::RateLimitReached) => Some(UsageBlock::RateLimit),
        Some(
            RateLimitReachedType::WorkspaceOwnerCreditsDepleted
            | RateLimitReachedType::WorkspaceMemberCreditsDepleted,
        ) => Some(UsageBlock::WorkspaceCredits),
        Some(
            RateLimitReachedType::WorkspaceOwnerUsageLimitReached
            | RateLimitReachedType::WorkspaceMemberUsageLimitReached,
        ) => Some(UsageBlock::WorkspaceLimit),
        None => (limit.spend_control_reached == Some(true)).then_some(UsageBlock::SpendLimit),
    }
}

/// The only form in which the account identifier leaves the helper. Matches the iPhone app.
fn workspace_hash(account_id: &str) -> Option<String> {
    if account_id.is_empty() {
        return None;
    }
    let digest = Sha256::digest(format!("codexex.workspace.v1|{account_id}"));
    Some(
        digest
            .iter()
            .take(16)
            .map(|byte| format!("{byte:02x}"))
            .collect(),
    )
}

fn signed_out_payload() -> ServiceSnapshotPayload {
    signed_out_error_payload(ErrorCode::SignedOut, "Not signed in. Use the button below.")
}

fn unreadable_sign_in_payload() -> ServiceSnapshotPayload {
    signed_out_error_payload(
        ErrorCode::SignInUnreadable,
        "Your saved sign-in could not be read. Refresh to try again, or sign in again.",
    )
}

fn expired_sign_in_payload() -> ServiceSnapshotPayload {
    signed_out_error_payload(
        ErrorCode::SignInExpired,
        "Your ChatGPT sign-in expired or was revoked. Sign in again.",
    )
}

fn signed_out_error_payload(code: ErrorCode, message: &str) -> ServiceSnapshotPayload {
    ServiceSnapshotPayload {
        auth_mode: None,
        snapshot: None,
        error_message: Some(message.to_string()),
        error_code: Some(code),
    }
}

fn signed_in_error_payload(code: ErrorCode, message: &str) -> ServiceSnapshotPayload {
    ServiceSnapshotPayload {
        auth_mode: Some("chatGPT".to_string()),
        snapshot: None,
        error_message: Some(message.to_string()),
        error_code: Some(code),
    }
}

fn connection_failure(failure: ConnectionFailure) -> (ErrorCode, &'static str) {
    let code = match failure {
        ConnectionFailure::Offline | ConnectionFailure::Unreachable => ErrorCode::Offline,
        ConnectionFailure::TimedOut => ErrorCode::TimedOut,
    };
    (code, failure.message())
}

fn refresh_failure(error: &std::io::Error) -> (ErrorCode, &'static str) {
    if let Some(failure) = ConnectionFailure::of(error) {
        return connection_failure(failure);
    }
    match refresh_http_status(error) {
        Some(429) => (
            ErrorCode::RateLimited,
            "ChatGPT sign-in refresh is rate-limited. Try again shortly.",
        ),
        Some(500..=599) => (
            ErrorCode::ServerUnavailable,
            "OpenAI sign-in service is temporarily unavailable. Try again shortly.",
        ),
        _ => (ErrorCode::Other, REFRESH_FAILED_MESSAGE),
    }
}

fn backend_failure(error: &anyhow::Error) -> (ErrorCode, &'static str) {
    if let Some(failure) = ConnectionFailure::of(&**error) {
        return connection_failure(failure);
    }
    match backend_http_status(error) {
        Some(403) => (
            ErrorCode::Refused,
            "Quota access is unavailable for this account. Your ChatGPT sign-in is still active.",
        ),
        Some(429) => (
            ErrorCode::RateLimited,
            "Quota refresh is rate-limited. Try again shortly.",
        ),
        Some(500..=599) => (
            ErrorCode::ServerUnavailable,
            "OpenAI quota service is temporarily unavailable. Try again shortly.",
        ),
        Some(401) => (
            ErrorCode::Other,
            "Quota access is temporarily unavailable. Your ChatGPT sign-in is still active.",
        ),
        None if is_decode_error(error) => (
            ErrorCode::InvalidReply,
            "OpenAI sent an unexpected reply. Try again.",
        ),
        _ => (
            ErrorCode::Other,
            "Quota is temporarily unavailable. Refresh again shortly.",
        ),
    }
}

/// The library reports a reply that it cannot decode, and a status, only as text.
fn is_decode_error(error: &anyhow::Error) -> bool {
    error.to_string().starts_with("Decode error for ")
}

fn refresh_http_status(error: &std::io::Error) -> Option<u16> {
    let message = error.to_string();
    let status = message.strip_prefix("Failed to refresh token: ")?;
    status.split_whitespace().next()?.parse().ok()
}

fn backend_http_status(error: &anyhow::Error) -> Option<u16> {
    error.chain().find_map(|cause| {
        let message = cause.to_string();
        let status_prefix = message
            .split_once("; content-type=")
            .map_or(message.as_str(), |(prefix, _)| prefix);
        let (_, status) = status_prefix.rsplit_once(" failed: ")?;
        status.split_whitespace().next()?.parse().ok()
    })
}
