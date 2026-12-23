// The library ignores the overrides that isolate these tests in such a build.
#[cfg(not(any(debug_assertions, feature = "internal-env-overrides")))]
compile_error!("Run these tests with debug assertions, or they use the real sign-in and service.");

use base64::Engine;
use chrono::Utc;
use codex_login::token_data::parse_chatgpt_jwt_claims;
use codex_login::{
    AuthCredentialsStoreMode, AuthDotJson, AuthKeyringBackendKind, TokenData, save_auth,
};
use codex_protocol::auth::AuthMode;
use codexex_helper::{
    auth, protocol,
    protocol::{
        HelperRequest, HelperRequestEnvelope, HelperResponse, HelperResponseEnvelope,
        PROTOCOL_VERSION,
    },
    quota,
};
use pretty_assertions::assert_eq;
use serde_json::Value;
use serial_test::serial;
use std::fs;
use std::io::{Cursor, Write};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;
use tempfile::TempDir;
use wiremock::matchers::{body_partial_json, header, method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

#[test]
fn golden_wire_examples_stay_stable() {
    let request = HelperRequestEnvelope::new(
        HelperRequest::FetchSnapshot,
        Some("request-fetch".to_string()),
    );
    assert_eq!(
        serde_json::to_string(&request).unwrap(),
        r#"{"protocolVersion":1,"requestId":"request-fetch","method":"fetchSnapshot"}"#
    );

    let response = HelperResponseEnvelope::from_response(
        Some("request-pending".to_string()),
        HelperResponse::DeviceAuthPending {
            message: "still waiting".to_string(),
        },
    );
    assert_eq!(
        serde_json::to_string(&response).unwrap(),
        r#"{"protocolVersion":1,"requestId":"request-pending","type":"deviceAuthPending","message":"still waiting"}"#
    );

    let cancel_request = HelperRequestEnvelope::new(
        HelperRequest::CancelDeviceAuth {
            flow_id: "flow-123".to_string(),
        },
        Some("request-cancel".to_string()),
    );
    assert_eq!(
        serde_json::to_string(&cancel_request).unwrap(),
        r#"{"protocolVersion":1,"requestId":"request-cancel","method":"cancelDeviceAuth","flow_id":"flow-123"}"#
    );

    let cancel_response = HelperResponseEnvelope::from_response(
        Some("request-cancel".to_string()),
        HelperResponse::DeviceAuthCancelled,
    );
    assert_eq!(
        serde_json::to_string(&cancel_response).unwrap(),
        r#"{"protocolVersion":1,"requestId":"request-cancel","type":"deviceAuthCancelled"}"#
    );
}

#[test]
fn request_round_trips() {
    let request = HelperRequestEnvelope::new(
        HelperRequest::PollDeviceAuth {
            flow_id: "flow-123".to_string(),
        },
        Some("request-123".to_string()),
    );

    let json = serde_json::to_string(&request).unwrap();
    let decoded: HelperRequestEnvelope = serde_json::from_str(&json).unwrap();

    assert_eq!(decoded, request);

    let value: Value = serde_json::from_str(&json).unwrap();
    assert_eq!(value["protocolVersion"], PROTOCOL_VERSION);
    assert_eq!(value["requestId"], "request-123");
    assert_eq!(value["method"], "pollDeviceAuth");
    assert_eq!(value["flow_id"], "flow-123");
}

#[test]
fn response_round_trips() {
    let response = HelperResponseEnvelope::from_response(
        Some("request-123".to_string()),
        HelperResponse::DeviceAuthStarted {
            flow_id: "flow-123".to_string(),
            verification_uri: "https://example.com/verify".to_string(),
            user_code: "ABCD-EFGH".to_string(),
        },
    );

    let json = serde_json::to_string(&response).unwrap();
    let decoded: HelperResponseEnvelope = serde_json::from_str(&json).unwrap();

    assert_eq!(decoded, response);

    let value: Value = serde_json::from_str(&json).unwrap();
    assert_eq!(value["protocolVersion"], PROTOCOL_VERSION);
    assert_eq!(value["requestId"], "request-123");
    assert_eq!(value["type"], "deviceAuthStarted");
    assert_eq!(value["flowId"], "flow-123");
    assert_eq!(value["verificationUri"], "https://example.com/verify");
    assert_eq!(value["userCode"], "ABCD-EFGH");
    assert!(value.get("flow_id").is_none());
    assert!(value.get("verification_uri").is_none());
    assert!(value.get("user_code").is_none());
}

#[test]
#[serial]
fn fetch_snapshot_without_auth_returns_signed_out_payload() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    EnvGuard::set(
        "CODEXEX_HELPER_STATE_DIR",
        temp_dir.path().display().to_string(),
    );
    let response = protocol::handle_request(HelperRequest::FetchSnapshot);

    match response {
        HelperResponse::Snapshot { payload_json } => {
            let value: Value = serde_json::from_str(&payload_json).unwrap();
            assert_eq!(value["authMode"], Value::Null);
            assert_eq!(value["snapshot"], Value::Null);
            assert_eq!(value["errorCode"], "signedOut");
        }
        other => panic!("expected snapshot payload, got {other:?}"),
    }
}

#[test]
#[serial]
fn quota_fetch_snapshot_returns_snapshot_variant() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    EnvGuard::set(
        "CODEXEX_HELPER_STATE_DIR",
        temp_dir.path().display().to_string(),
    );
    let response = quota::fetch_snapshot().unwrap();

    assert!(matches!(response, HelperResponse::Snapshot { .. }));
}

#[test]
#[serial]
fn fetch_snapshot_names_a_saved_sign_in_that_cannot_be_read() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    EnvGuard::set(
        "CODEXEX_HELPER_STATE_DIR",
        temp_dir.path().display().to_string(),
    );
    fs::write(temp_dir.path().join("auth.json"), "not-json").unwrap();

    match quota::fetch_snapshot().unwrap() {
        HelperResponse::Snapshot { payload_json } => {
            let value: Value = serde_json::from_str(&payload_json).unwrap();
            assert_eq!(value["authMode"], Value::Null);
            assert_eq!(
                value["errorMessage"],
                "Your saved sign-in could not be read. Refresh to try again, or sign in again."
            );
            assert_eq!(value["errorCode"], "signInUnreadable");
        }
        other => panic!("expected snapshot payload, got {other:?}"),
    }
}

#[test]
#[serial]
fn fetch_snapshot_keeps_chatgpt_auth_when_rate_limit_fetch_fails() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;

        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_CHATGPT_BASE_URL", server.uri());

        Mock::given(method("GET"))
            .and(path("/api/codex/usage"))
            .and(header("authorization", "Bearer access-token-123"))
            .and(header("chatgpt-account-id", "account-123"))
            .respond_with(
                ResponseTemplate::new(500)
                    .set_body_string("boom; body says failed: 401 Unauthorized"),
            )
            .mount(&server)
            .await;

        server
    });

    persist_chatgpt_auth(temp_dir.path());

    let snapshot = quota::fetch_snapshot().unwrap();
    match snapshot {
        HelperResponse::Snapshot { payload_json } => {
            let value: Value = serde_json::from_str(&payload_json).unwrap();
            assert_eq!(value["authMode"], "chatGPT");
            assert_eq!(value["snapshot"], Value::Null);
            assert_eq!(
                value["errorMessage"],
                "OpenAI quota service is temporarily unavailable. Try again shortly."
            );
            assert_eq!(value["errorCode"], "serverUnavailable");
            assert!(!value["errorMessage"].as_str().unwrap().contains("boom"));
        }
        other => panic!("expected snapshot payload, got {other:?}"),
    }

    drop(server);
}

#[test]
#[serial]
fn fetch_snapshot_recovers_unauthorized_access_token_and_retries_quota_once() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_CHATGPT_BASE_URL", server.uri());
        EnvGuard::set(
            "CODEX_REFRESH_TOKEN_URL_OVERRIDE",
            format!("{}/oauth/token", server.uri()),
        );

        Mock::given(method("GET"))
            .and(path("/api/codex/usage"))
            .and(header("authorization", "Bearer access-token-123"))
            .respond_with(ResponseTemplate::new(401).set_body_string("expired access token"))
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/oauth/token"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "access_token": "access-token-refreshed",
                "refresh_token": "refresh-token-refreshed"
            })))
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("GET"))
            .and(path("/api/codex/usage"))
            .and(header("authorization", "Bearer access-token-refreshed"))
            .respond_with(ResponseTemplate::new(200).set_body_json(sample_usage_payload()))
            .expect(1)
            .mount(&server)
            .await;
        server
    });
    persist_chatgpt_auth(temp_dir.path());

    let response = quota::fetch_snapshot().unwrap();
    let value = match response {
        HelperResponse::Snapshot { payload_json } => {
            serde_json::from_str::<Value>(&payload_json).unwrap()
        }
        other => panic!("expected snapshot payload, got {other:?}"),
    };

    assert_eq!(value["authMode"], "chatGPT");
    assert!(value["snapshot"].is_object());
    let stored_auth = fs::read_to_string(temp_dir.path().join("auth.json")).unwrap();
    assert!(stored_auth.contains("access-token-refreshed"));
    assert!(stored_auth.contains("refresh-token-refreshed"));
    assert!(!stored_auth.contains("refresh-token-123"));
    runtime.block_on(server.verify());
}

#[test]
#[serial]
fn fetch_snapshot_maps_permanent_refresh_rejection_to_expired_sign_in() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_CHATGPT_BASE_URL", server.uri());
        EnvGuard::set(
            "CODEX_REFRESH_TOKEN_URL_OVERRIDE",
            format!("{}/oauth/token", server.uri()),
        );
        Mock::given(method("GET"))
            .and(path("/api/codex/usage"))
            .respond_with(ResponseTemplate::new(401).set_body_string("expired access token"))
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/oauth/token"))
            .respond_with(ResponseTemplate::new(401).set_body_json(serde_json::json!({
                "error": { "code": "refresh_token_expired" }
            })))
            .expect(1)
            .mount(&server)
            .await;
        server
    });
    persist_chatgpt_auth(temp_dir.path());

    let response = quota::fetch_snapshot().unwrap();
    let value = match response {
        HelperResponse::Snapshot { payload_json } => {
            serde_json::from_str::<Value>(&payload_json).unwrap()
        }
        other => panic!("expected snapshot payload, got {other:?}"),
    };

    assert_eq!(value["authMode"], Value::Null);
    assert_eq!(value["snapshot"], Value::Null);
    assert_eq!(
        value["errorMessage"],
        "Your ChatGPT sign-in expired or was revoked. Sign in again."
    );
    assert_eq!(value["errorCode"], "signInExpired");
    assert!(temp_dir.path().join("auth.json").exists());
    runtime.block_on(server.verify());
}

#[test]
#[serial]
fn fetch_snapshot_keeps_auth_on_forbidden_quota_response() {
    let value = snapshot_payload_for_usage(ResponseTemplate::new(403).set_body_string("denied"));

    assert_eq!(value["authMode"], "chatGPT");
    assert_eq!(value["snapshot"], Value::Null);
    assert_eq!(
        value["errorMessage"],
        "Quota access is unavailable for this account. Your ChatGPT sign-in is still active."
    );
    assert_eq!(value["errorCode"], "refused");
}

#[test]
#[serial]
fn fetch_snapshot_tells_a_rate_limit_from_a_reply_that_cannot_be_decoded() {
    let limited = snapshot_payload_for_usage(ResponseTemplate::new(429));
    assert_eq!(limited["errorCode"], "rateLimited");

    let unreadable =
        snapshot_payload_for_usage(ResponseTemplate::new(200).set_body_string("<html>sign in"));
    assert_eq!(unreadable["authMode"], "chatGPT");
    assert_eq!(unreadable["errorCode"], "invalidReply");
    assert_eq!(
        unreadable["errorMessage"],
        "OpenAI sent an unexpected reply. Try again."
    );
}

#[test]
#[serial]
fn a_refused_connection_is_no_service_failure_and_names_no_address() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    // The port is free again as soon as the listener is gone.
    let closed_url = {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        format!("http://{}", listener.local_addr().unwrap())
    };
    EnvGuard::set(
        "CODEXEX_HELPER_STATE_DIR",
        temp_dir.path().display().to_string(),
    );
    EnvGuard::set("CODEXEX_HELPER_CHATGPT_BASE_URL", closed_url.clone());
    EnvGuard::set("CODEXEX_HELPER_ISSUER", closed_url);
    persist_chatgpt_auth(temp_dir.path());

    match quota::fetch_snapshot().unwrap() {
        HelperResponse::Snapshot { payload_json } => {
            let value: Value = serde_json::from_str(&payload_json).unwrap();
            assert_eq!(value["authMode"], "chatGPT");
            assert_eq!(value["errorCode"], "offline");
            assert_eq!(value["errorMessage"], "Could not reach OpenAI. Try again.");
        }
        other => panic!("expected snapshot payload, got {other:?}"),
    }
    assert_eq!(
        protocol::handle_request(HelperRequest::BeginDeviceAuth),
        HelperResponse::Error {
            message: "Could not reach OpenAI. Try again.".to_string()
        }
    );
}

#[test]
#[serial]
fn fetch_snapshot_drops_a_negative_percentage_and_a_reset_time_of_zero() {
    let mut usage = sample_usage_payload();
    usage["rate_limit"]["primary_window"]["used_percent"] = serde_json::json!(-1);
    usage["rate_limit"]["secondary_window"]["reset_at"] = serde_json::json!(0);
    let value = snapshot_payload_for_usage(ResponseTemplate::new(200).set_body_json(&usage));

    let limit = &value["snapshot"]["limits"][0];
    assert_eq!(limit["primary"], Value::Null);
    assert_eq!(limit["secondary"]["usedPercent"], 34.0);
    assert_eq!(limit["secondary"]["resetsAt"], Value::Null);

    usage["rate_limit"]["secondary_window"]["used_percent"] = serde_json::json!(-1);
    let value = snapshot_payload_for_usage(ResponseTemplate::new(200).set_body_json(&usage));
    assert_eq!(value["snapshot"], Value::Null);
    assert_eq!(value["errorCode"], "noQuota");
}

#[test]
#[serial]
fn fetch_snapshot_names_a_usage_block_beside_windows_with_allowance() {
    let mut usage = sample_usage_payload();
    usage["spend_control"] = serde_json::json!({ "reached": true });
    let value = snapshot_payload_for_usage(ResponseTemplate::new(200).set_body_json(&usage));
    let limit = &value["snapshot"]["limits"][0];
    assert_eq!(limit["primary"]["usedPercent"], 12.0);
    assert_eq!(limit["usageBlock"], "spendLimit");

    for (reported, expected) in [
        ("rate_limit_reached", "rateLimit"),
        ("workspace_member_credits_depleted", "workspaceCredits"),
        ("workspace_owner_usage_limit_reached", "workspaceLimit"),
    ] {
        usage["rate_limit_reached_type"] = serde_json::json!({ "type": reported });
        let value = snapshot_payload_for_usage(ResponseTemplate::new(200).set_body_json(&usage));
        assert_eq!(value["snapshot"]["limits"][0]["usageBlock"], expected);
    }
}

#[test]
#[serial]
fn fetch_snapshot_keeps_the_stored_plan_when_the_reply_names_an_unknown_one() {
    let mut usage = sample_usage_payload();
    usage["plan_type"] = serde_json::json!("future_plan");
    let value = snapshot_payload_for_usage(ResponseTemplate::new(200).set_body_json(usage));

    assert_eq!(value["snapshot"]["account"]["planType"], "Pro");
}

#[test]
#[serial]
fn fetch_snapshot_does_not_treat_credits_without_a_balance_as_a_reading() {
    let usage = serde_json::json!({
        "plan_type": "pro",
        "rate_limit": null,
        "credits": { "has_credits": true, "unlimited": false, "balance": null }
    });
    let value = snapshot_payload_for_usage(ResponseTemplate::new(200).set_body_json(usage));

    assert_eq!(value["authMode"], "chatGPT");
    assert_eq!(value["snapshot"], Value::Null);
    assert_eq!(
        value["errorMessage"],
        "Signed in, but no quota windows were returned for this account."
    );
    assert_eq!(value["errorCode"], "noQuota");
}

#[test]
#[serial]
fn fetch_snapshot_names_the_block_when_the_reply_holds_nothing_else() {
    let usage = serde_json::json!({
        "plan_type": "business",
        "rate_limit": null,
        "credits": null,
        "rate_limit_reached_type": { "type": "workspace_member_credits_depleted" }
    });
    let value = snapshot_payload_for_usage(ResponseTemplate::new(200).set_body_json(usage));

    assert_eq!(value["snapshot"], Value::Null);
    assert_eq!(value["errorMessage"], "Your workspace has no credits left.");
    assert_eq!(value["errorCode"], "noQuota");
}

#[test]
#[serial]
fn fetch_snapshot_tolerates_unknown_plan_type_when_no_quota_is_returned() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;

        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_CHATGPT_BASE_URL", server.uri());

        Mock::given(method("GET"))
            .and(path("/api/codex/usage"))
            .and(header("authorization", "Bearer access-token-123"))
            .and(header("chatgpt-account-id", "account-123"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "plan_type": "future_plan",
                "rate_limit": null,
                "credits": null
            })))
            .mount(&server)
            .await;

        server
    });

    persist_chatgpt_auth(temp_dir.path());

    let snapshot = quota::fetch_snapshot().unwrap();
    match snapshot {
        HelperResponse::Snapshot { payload_json } => {
            let value: Value = serde_json::from_str(&payload_json).unwrap();
            assert_eq!(value["authMode"], "chatGPT");
            assert_eq!(value["snapshot"], Value::Null);
            assert_eq!(
                value["errorMessage"],
                "Signed in, but no quota windows were returned for this account."
            );
        }
        other => panic!("expected snapshot payload, got {other:?}"),
    }

    drop(server);
}

#[test]
fn save_api_key_requests_are_rejected() {
    let response = protocol::handle_wire_line(
        r#"{"protocolVersion":1,"requestId":"request-1","method":"saveApiKey","api_key":"sk-test-key"}"#,
    );

    let value = serde_json::to_value(response).unwrap();
    assert_eq!(value["protocolVersion"], PROTOCOL_VERSION);
    assert_eq!(value["requestId"], "request-1");
    assert_eq!(value["type"], "error");
    assert!(
        value["message"]
            .as_str()
            .unwrap()
            .starts_with("invalid request:")
    );
}

#[test]
fn missing_protocol_version_is_rejected() {
    let response = protocol::handle_wire_line(r#"{"requestId":"request-1","method":"signOut"}"#);

    let value = serde_json::to_value(response).unwrap();
    assert_eq!(value["protocolVersion"], PROTOCOL_VERSION);
    assert_eq!(value["type"], "error");
    assert!(
        value["message"]
            .as_str()
            .unwrap()
            .contains("protocolVersion")
    );
}

#[test]
fn unsupported_protocol_version_returns_error_with_request_id() {
    let response = protocol::handle_wire_line(
        r#"{"protocolVersion":99,"requestId":"request-99","method":"signOut"}"#,
    );

    let value = serde_json::to_value(response).unwrap();
    assert_eq!(value["protocolVersion"], PROTOCOL_VERSION);
    assert_eq!(value["requestId"], "request-99");
    assert_eq!(value["type"], "error");
    assert_eq!(
        value["message"],
        format!("unsupported protocol version 99 (expected {PROTOCOL_VERSION})")
    );
}

#[test]
#[serial]
fn poll_device_auth_does_not_succeed_for_random_flow_id() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    EnvGuard::set(
        "CODEXEX_HELPER_STATE_DIR",
        temp_dir.path().display().to_string(),
    );
    let error = auth::poll_device_auth("flow-123").unwrap_err();

    assert_eq!(error.to_string(), "Sign-in code expired. Start again.");
}

#[test]
fn poll_device_auth_does_not_succeed_for_empty_flow_id() {
    let error = auth::poll_device_auth("").unwrap_err();

    assert_eq!(error.to_string(), "Sign-in code expired. Start again.");
}

#[test]
#[serial]
fn sign_out_returns_signed_out() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    EnvGuard::set(
        "CODEXEX_HELPER_STATE_DIR",
        temp_dir.path().display().to_string(),
    );
    let response = auth::sign_out().unwrap();

    assert_eq!(response, HelperResponse::SignedOut);
}

#[test]
#[serial]
fn sign_out_asks_openai_to_cancel_the_token_and_ignores_its_failure() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/oauth/revoke"))
            .and(body_partial_json(serde_json::json!({
                "token": "refresh-token-123",
                "token_type_hint": "refresh_token"
            })))
            .respond_with(ResponseTemplate::new(503))
            .expect(1)
            .mount(&server)
            .await;
        server
    });
    EnvGuard::set(
        "CODEXEX_HELPER_STATE_DIR",
        temp_dir.path().display().to_string(),
    );
    EnvGuard::set(
        "CODEX_REVOKE_TOKEN_URL_OVERRIDE",
        format!("{}/oauth/revoke", server.uri()),
    );
    persist_chatgpt_auth(temp_dir.path());

    assert_eq!(auth::sign_out().unwrap(), HelperResponse::SignedOut);

    assert!(!temp_dir.path().join("auth.json").exists());
    runtime.block_on(server.verify());
}

#[test]
#[serial]
fn sign_out_does_not_wait_long_for_an_answer_from_openai() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    // Accepts connections and never answers.
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    EnvGuard::set(
        "CODEXEX_HELPER_STATE_DIR",
        temp_dir.path().display().to_string(),
    );
    EnvGuard::set(
        "CODEX_REVOKE_TOKEN_URL_OVERRIDE",
        format!("http://{}/oauth/revoke", listener.local_addr().unwrap()),
    );
    persist_chatgpt_auth(temp_dir.path());

    let started = std::time::Instant::now();
    assert_eq!(auth::sign_out().unwrap(), HelperResponse::SignedOut);

    assert!(started.elapsed() < std::time::Duration::from_secs(8));
    assert!(!temp_dir.path().join("auth.json").exists());
}

#[test]
#[serial]
fn a_storage_failure_names_its_cause_and_no_path() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let file = temp_dir.path().join("not-a-folder");
    fs::write(&file, "").unwrap();
    EnvGuard::set(
        "CODEXEX_HELPER_STATE_DIR",
        file.join("Helper").display().to_string(),
    );

    let HelperResponse::Error { message } = protocol::handle_request(HelperRequest::SignOut) else {
        panic!("expected an error");
    };

    assert!(message.starts_with("failed to create helper state dir: "));
    assert!(!message.contains("not-a-folder"));
}

#[test]
#[serial]
fn stream_continues_after_invalid_line() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    EnvGuard::set(
        "CODEXEX_HELPER_STATE_DIR",
        temp_dir.path().display().to_string(),
    );
    let input = Cursor::new(
        br#"not-json
{"protocolVersion":1,"requestId":"request-2","method":"signOut"}
"#
        .as_slice(),
    );
    let mut output = Vec::new();

    codexex_helper::protocol::process_stream(input, &mut output).unwrap();

    let output = String::from_utf8(output).unwrap();
    let lines: Vec<&str> = output.lines().collect();

    assert_eq!(lines.len(), 2);
    let first: Value = serde_json::from_str(lines[0]).unwrap();
    assert_eq!(first["protocolVersion"], PROTOCOL_VERSION);
    assert_eq!(first["type"], "error");
    assert!(
        first["message"]
            .as_str()
            .unwrap()
            .starts_with("invalid request:")
    );

    let second: Value = serde_json::from_str(lines[1]).unwrap();
    assert_eq!(second["protocolVersion"], PROTOCOL_VERSION);
    assert_eq!(second["requestId"], "request-2");
    assert_eq!(second["type"], "signedOut");
}

#[test]
#[serial]
fn device_auth_flow_can_poll_pending_without_losing_flow_state() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;

        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_ISSUER", server.uri());
        EnvGuard::set("CODEXEX_HELPER_CHATGPT_BASE_URL", server.uri());

        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/usercode"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "device_auth_id": "device-auth-123",
                "user_code": "CODE-12345",
                "interval": "0"
            })))
            .mount(&server)
            .await;

        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/token"))
            .respond_with(ResponseTemplate::new(404))
            .mount(&server)
            .await;

        server
    });

    let flow_id = match auth::begin_device_auth().unwrap() {
        HelperResponse::DeviceAuthStarted { flow_id, .. } => flow_id,
        other => panic!("expected device auth start, got {other:?}"),
    };

    let first = auth::poll_device_auth(&flow_id).unwrap();
    let second = auth::poll_device_auth(&flow_id).unwrap();

    assert_eq!(
        first,
        HelperResponse::DeviceAuthPending {
            message: "Still waiting for approval. Finish in Safari, then check again.".to_string(),
        }
    );
    assert_eq!(second, first);
    drop(server);
}

#[test]
#[serial]
fn cancel_device_auth_removes_persisted_flow_without_deleting_valid_auth() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_ISSUER", server.uri());

        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/usercode"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "device_auth_id": "device-auth-123",
                "user_code": "CODE-12345",
                "interval": "3"
            })))
            .mount(&server)
            .await;
        server
    });
    persist_chatgpt_auth(temp_dir.path());
    let auth_path = temp_dir.path().join("auth.json");
    let auth_before = fs::read(&auth_path).unwrap();

    let flow_id = match auth::begin_device_auth().unwrap() {
        HelperResponse::DeviceAuthStarted { flow_id, .. } => flow_id,
        other => panic!("expected device auth start, got {other:?}"),
    };
    assert!(temp_dir.path().join("pending-device-auth.json").exists());

    let response = protocol::handle_request(HelperRequest::CancelDeviceAuth {
        flow_id: flow_id.clone(),
    });

    assert_eq!(response, HelperResponse::DeviceAuthCancelled);
    assert!(!temp_dir.path().join("pending-device-auth.json").exists());
    assert_eq!(fs::read(&auth_path).unwrap(), auth_before);
    assert!(auth::poll_device_auth(&flow_id).is_err());
    drop(server);
}

#[test]
#[serial]
fn cancel_device_auth_removes_only_a_sign_in_that_the_same_flow_stored() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_ISSUER", server.uri());

        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/usercode"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "device_auth_id": "device-auth-123",
                "user_code": "CODE-12345",
                "interval": "3"
            })))
            .mount(&server)
            .await;
        server
    });
    let auth_path = temp_dir.path().join("auth.json");

    // The saved sign-in has "refresh-token-123". A helper that ends between storing the sign-in
    // and removing the flow leaves the same token in both files.
    for (flow_refresh_token, keeps_sign_in) in
        [("refresh-token-other", true), ("refresh-token-123", false)]
    {
        persist_chatgpt_auth(temp_dir.path());
        let flow_id = match auth::begin_device_auth().unwrap() {
            HelperResponse::DeviceAuthStarted { flow_id, .. } => flow_id,
            other => panic!("expected device auth start, got {other:?}"),
        };
        store_exchanged_tokens(temp_dir.path(), &flow_id, flow_refresh_token);

        let response = auth::cancel_device_auth(&flow_id).unwrap();

        assert_eq!(response, HelperResponse::DeviceAuthCancelled);
        assert!(!temp_dir.path().join("pending-device-auth.json").exists());
        assert_eq!(auth_path.exists(), keeps_sign_in);
    }
    drop(server);
}

#[test]
#[serial]
fn retryable_device_auth_failure_preserves_flow_until_success() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let attempts = Arc::new(AtomicUsize::new(0));
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_ISSUER", server.uri());

        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/usercode"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "device_auth_id": "device-auth-retry",
                "user_code": "RETRY-123",
                "interval": "0"
            })))
            .expect(1)
            .mount(&server)
            .await;

        let responder_attempts = Arc::clone(&attempts);
        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/token"))
            .respond_with(move |_request: &wiremock::Request| {
                if responder_attempts.fetch_add(1, Ordering::SeqCst) == 0 {
                    ResponseTemplate::new(500)
                } else {
                    ResponseTemplate::new(200).set_body_json(serde_json::json!({
                        "authorization_code": "poll-code-retry",
                        "code_challenge": "code-challenge-retry",
                        "code_verifier": "code-verifier-retry"
                    }))
                }
            })
            .expect(2)
            .mount(&server)
            .await;

        Mock::given(method("POST"))
            .and(path("/oauth/token"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "id_token": fake_jwt(serde_json::json!({
                    "email": "retry@example.com",
                    "https://api.openai.com/auth": {
                        "chatgpt_account_id": "account-retry",
                        "chatgpt_plan_type": "pro"
                    }
                })),
                "access_token": "access-token-retry",
                "refresh_token": "refresh-token-retry"
            })))
            .expect(1)
            .mount(&server)
            .await;
        server
    });

    let flow_id = match auth::begin_device_auth().unwrap() {
        HelperResponse::DeviceAuthStarted { flow_id, .. } => flow_id,
        other => panic!("expected device auth start, got {other:?}"),
    };
    let first_error = auth::poll_device_auth(&flow_id).unwrap_err();
    assert!(first_error.to_string().contains("temporarily failed"));
    std::thread::sleep(Duration::from_secs(1));
    assert!(matches!(
        auth::poll_device_auth(&flow_id).unwrap(),
        HelperResponse::DeviceAuthPending { .. }
    ));
    assert_eq!(
        auth::poll_device_auth(&flow_id).unwrap(),
        HelperResponse::SignedIn
    );
    // A caller that missed the answer gets it again, without another request or stored token.
    assert_eq!(
        auth::poll_device_auth(&flow_id).unwrap(),
        HelperResponse::SignedIn
    );
    assert_eq!(attempts.load(Ordering::SeqCst), 2);
    let state_path = temp_dir.path().join("pending-device-auth.json");
    let state = fs::read_to_string(&state_path).unwrap();
    assert!(!state.contains("token-retry"));
    runtime.block_on(server.verify());

    // A cancel after that answer was missed removes the sign-in of this flow.
    assert!(temp_dir.path().join("auth.json").exists());
    assert_eq!(
        auth::cancel_device_auth(&flow_id).unwrap(),
        HelperResponse::DeviceAuthCancelled
    );
    assert!(!temp_dir.path().join("auth.json").exists());
    assert!(!state_path.exists());
    assert_eq!(
        auth::poll_device_auth(&flow_id).unwrap_err().to_string(),
        "Sign-in code expired. Start again."
    );
}

#[test]
#[serial]
fn terminal_device_auth_failure_removes_flow() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_ISSUER", server.uri());
        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/usercode"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "device_auth_id": "device-auth-expired",
                "user_code": "EXPIRED-1",
                "interval": "0"
            })))
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/token"))
            .respond_with(
                ResponseTemplate::new(400)
                    .set_body_json(serde_json::json!({ "error": "expired_token" })),
            )
            .expect(1)
            .mount(&server)
            .await;
        server
    });

    let flow_id = match auth::begin_device_auth().unwrap() {
        HelperResponse::DeviceAuthStarted { flow_id, .. } => flow_id,
        other => panic!("expected device auth start, got {other:?}"),
    };
    let first_error = auth::poll_device_auth(&flow_id).unwrap_err();
    assert!(first_error.to_string().contains("Start again"));
    assert_eq!(
        auth::poll_device_auth(&flow_id).unwrap_err().to_string(),
        "Sign-in code expired. Start again."
    );
    assert!(!temp_dir.path().join("pending-device-auth.json").exists());
    runtime.block_on(server.verify());
}

#[test]
#[serial]
fn slow_down_response_defers_an_immediate_second_transport_poll() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_ISSUER", server.uri());

        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/usercode"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "device_auth_id": "device-auth-slow",
                "user_code": "SLOW-123",
                "interval": "0"
            })))
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/token"))
            .respond_with(
                ResponseTemplate::new(400)
                    .set_body_json(serde_json::json!({ "error": "slow_down" })),
            )
            .expect(1)
            .mount(&server)
            .await;
        server
    });

    let flow_id = match auth::begin_device_auth().unwrap() {
        HelperResponse::DeviceAuthStarted { flow_id, .. } => flow_id,
        other => panic!("expected device auth start, got {other:?}"),
    };
    let first = auth::poll_device_auth(&flow_id).unwrap();
    let second = auth::poll_device_auth(&flow_id).unwrap();

    assert!(matches!(first, HelperResponse::DeviceAuthPending { .. }));
    assert_eq!(second, first);
    // The issuer's interval of one second, and the five seconds that slow_down adds.
    let flow = stored_flow(temp_dir.path(), &flow_id);
    assert_eq!(flow["poll_interval_secs"], 6);
    runtime.block_on(server.verify());
}

#[test]
#[serial]
fn retry_after_response_defers_an_immediate_second_transport_poll() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_ISSUER", server.uri());

        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/usercode"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "device_auth_id": "device-auth-rate-limit",
                "user_code": "RATE-123",
                "interval": "0"
            })))
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/token"))
            .respond_with(ResponseTemplate::new(429).insert_header("Retry-After", "30"))
            .expect(1)
            .mount(&server)
            .await;
        server
    });

    let flow_id = match auth::begin_device_auth().unwrap() {
        HelperResponse::DeviceAuthStarted { flow_id, .. } => flow_id,
        other => panic!("expected device auth start, got {other:?}"),
    };
    let first = auth::poll_device_auth(&flow_id).unwrap();
    let second = auth::poll_device_auth(&flow_id).unwrap();

    assert!(matches!(first, HelperResponse::DeviceAuthPending { .. }));
    assert_eq!(second, first);
    let flow = stored_flow(temp_dir.path(), &flow_id);
    let started_at = flow["created_at_unix_secs"].as_u64().unwrap();
    assert!(flow["next_poll_at_unix_secs"].as_u64().unwrap() >= started_at + 30);
    runtime.block_on(server.verify());
}

#[test]
fn pending_device_auth_survives_a_helper_process_restart() {
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/usercode"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "device_auth_id": "device-auth-restart",
                "user_code": "RESTART-1",
                "interval": "0"
            })))
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/token"))
            .respond_with(ResponseTemplate::new(404))
            .expect(1)
            .mount(&server)
            .await;
        server
    });

    let started = run_helper_wire_request(
        temp_dir.path(),
        &server.uri(),
        r#"{"protocolVersion":1,"requestId":"begin","method":"beginDeviceAuth"}"#,
    );
    assert_eq!(started["type"], "deviceAuthStarted");
    let flow_id = started["flowId"].as_str().unwrap();
    let poll_request = serde_json::json!({
        "protocolVersion": 1,
        "requestId": "poll",
        "method": "pollDeviceAuth",
        "flow_id": flow_id
    })
    .to_string();
    let polled = run_helper_wire_request(temp_dir.path(), &server.uri(), &poll_request);

    assert_eq!(polled["type"], "deviceAuthPending");
    runtime.block_on(server.verify());
}

#[test]
#[serial]
fn device_auth_flow_persists_login_and_fetches_live_snapshot() {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;

        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_ISSUER", server.uri());
        EnvGuard::set("CODEXEX_HELPER_CHATGPT_BASE_URL", server.uri());

        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/usercode"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "device_auth_id": "device-auth-123",
                "user_code": "CODE-12345",
                "interval": "0"
            })))
            .mount(&server)
            .await;

        Mock::given(method("POST"))
            .and(path("/api/accounts/deviceauth/token"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "authorization_code": "poll-code-321",
                "code_challenge": "code-challenge-321",
                "code_verifier": "code-verifier-321"
            })))
            .mount(&server)
            .await;

        Mock::given(method("POST"))
            .and(path("/oauth/token"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "id_token": fake_jwt(serde_json::json!({
                    "email": "user@example.com",
                    "https://api.openai.com/auth": {
                        "chatgpt_account_id": "account-123",
                        "chatgpt_plan_type": "pro"
                    }
                })),
                "access_token": "access-token-123",
                "refresh_token": "refresh-token-123"
            })))
            .mount(&server)
            .await;

        Mock::given(method("GET"))
            .and(path("/api/codex/usage"))
            .and(header("authorization", "Bearer access-token-123"))
            .and(header("chatgpt-account-id", "account-123"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "plan_type": "prolite",
                "rate_limit": {
                    "allowed": true,
                    "limit_reached": false,
                    "primary_window": {
                        "used_percent": 42,
                        "limit_window_seconds": 18000,
                        "reset_after_seconds": 120,
                        "reset_at": 1735689720
                    },
                    "secondary_window": {
                        "used_percent": 5,
                        "limit_window_seconds": 604800,
                        "reset_after_seconds": 3600,
                        "reset_at": 1736294400
                    }
                },
                "credits": { "has_credits": true, "unlimited": false, "balance": "9.99" }
            })))
            .mount(&server)
            .await;

        server
    });

    let started = auth::begin_device_auth().unwrap();
    let flow_id = match started {
        HelperResponse::DeviceAuthStarted {
            flow_id,
            verification_uri,
            user_code,
        } => {
            assert_eq!(verification_uri, format!("{}/codex/device", server.uri()));
            assert_eq!(user_code, "CODE-12345");
            flow_id
        }
        other => panic!("expected device auth start, got {other:?}"),
    };

    // The approval and the token exchange take one check each.
    let approval = auth::poll_device_auth(&flow_id).unwrap();
    assert!(matches!(approval, HelperResponse::DeviceAuthPending { .. }));
    let completion = auth::poll_device_auth(&flow_id).unwrap();
    assert_eq!(completion, HelperResponse::SignedIn);

    let snapshot = quota::fetch_snapshot().unwrap();
    match snapshot {
        HelperResponse::Snapshot { payload_json } => {
            let value: Value = serde_json::from_str(&payload_json).unwrap();
            assert_eq!(value["authMode"], "chatGPT");
            assert_eq!(value["errorCode"], Value::Null);
            // The sign-in token says "pro", but the reply names the current plan.
            assert_eq!(
                value["snapshot"]["account"],
                serde_json::json!({
                    "authType": "chatGPT",
                    "email": "user@example.com",
                    "planType": "ProLite",
                    "workspaceHash": "a99d308770df8a7b38e4d96b6e568bc4"
                })
            );
            assert!(value["snapshot"]["capturedAt"].as_f64().unwrap() > 0.0);
            assert_eq!(
                value["snapshot"]["limits"],
                serde_json::json!([{
                    "id": "codex",
                    "rawLimitName": null,
                    "bucket": "codex",
                    "primary": {
                        "usedPercent": 42.0,
                        "windowDurationMinutes": 300,
                        "resetsAt": 1735689720.0
                    },
                    "secondary": {
                        "usedPercent": 5.0,
                        "windowDurationMinutes": 10080,
                        "resetsAt": 1736294400.0
                    },
                    "credits": { "hasCredits": true, "unlimited": false, "balance": "9.99" },
                    "usageBlock": null
                }])
            );
        }
        other => panic!("expected service snapshot payload, got {other:?}"),
    }
}

fn snapshot_payload_for_usage(response: ResponseTemplate) -> Value {
    let _guard = EnvGuard::new();
    let temp_dir = TempDir::new().unwrap();
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .unwrap();
    let server = runtime.block_on(async {
        let server = MockServer::start().await;
        EnvGuard::set(
            "CODEXEX_HELPER_STATE_DIR",
            temp_dir.path().display().to_string(),
        );
        EnvGuard::set("CODEXEX_HELPER_CHATGPT_BASE_URL", server.uri());
        Mock::given(method("GET"))
            .and(path("/api/codex/usage"))
            .and(header("authorization", "Bearer access-token-123"))
            .and(header("chatgpt-account-id", "account-123"))
            .respond_with(response)
            .expect(1)
            .mount(&server)
            .await;
        server
    });
    persist_chatgpt_auth(temp_dir.path());

    let response = quota::fetch_snapshot().unwrap();
    let payload = match response {
        HelperResponse::Snapshot { payload_json } => serde_json::from_str(&payload_json).unwrap(),
        other => panic!("expected snapshot payload, got {other:?}"),
    };
    runtime.block_on(server.verify());
    payload
}

fn stored_flow(state_dir: &std::path::Path, flow_id: &str) -> Value {
    let state = fs::read(state_dir.join("pending-device-auth.json")).unwrap();
    serde_json::from_slice::<Value>(&state).unwrap()["flows"][flow_id].take()
}

/// Moves a stored flow to the stage in which the helper saves the sign-in.
fn store_exchanged_tokens(state_dir: &std::path::Path, flow_id: &str, refresh_token: &str) {
    let state_path = state_dir.join("pending-device-auth.json");
    let mut state: Value = serde_json::from_slice(&fs::read(&state_path).unwrap()).unwrap();
    let flow = &mut state["flows"][flow_id];
    flow["approved_code"] = serde_json::json!({
        "authorization_code": "poll-code-123",
        "code_challenge": "code-challenge-123",
        "code_verifier": "code-verifier-123"
    });
    flow["exchanged_tokens"] = serde_json::json!({
        "id_token": "id-token-123",
        "access_token": "access-token-123",
        "refresh_token": refresh_token
    });
    fs::write(&state_path, serde_json::to_vec(&state).unwrap()).unwrap();
}

fn sample_usage_payload() -> Value {
    serde_json::json!({
        "plan_type": "pro",
        "rate_limit": {
            "allowed": true,
            "limit_reached": false,
            "primary_window": {
                "used_percent": 12,
                "limit_window_seconds": 18000,
                "reset_after_seconds": 1200,
                "reset_at": 1735693200
            },
            "secondary_window": {
                "used_percent": 34,
                "limit_window_seconds": 604800,
                "reset_after_seconds": 3600,
                "reset_at": 1736294400
            }
        },
        "credits": null
    })
}

fn run_helper_wire_request(state_dir: &std::path::Path, issuer: &str, request: &str) -> Value {
    let mut child = Command::new(env!("CARGO_BIN_EXE_codexex-helper"))
        .env("CODEXEX_HELPER_STATE_DIR", state_dir)
        .env("CODEXEX_HELPER_ISSUER", issuer)
        .env("CODEXEX_HELPER_CHATGPT_BASE_URL", issuer)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let mut stdin = child.stdin.take().unwrap();
    writeln!(stdin, "{request}").unwrap();
    drop(stdin);
    let output = child.wait_with_output().unwrap();
    assert!(
        output.status.success(),
        "helper failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    serde_json::from_slice(&output.stdout).unwrap()
}

fn fake_jwt(payload: Value) -> String {
    let header = serde_json::json!({ "alg": "none", "typ": "JWT" });
    let encode = |value: &Value| -> String {
        base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(serde_json::to_vec(value).unwrap())
    };
    format!("{}.{}.sig", encode(&header), encode(&payload))
}

fn persist_chatgpt_auth(codex_home: &std::path::Path) {
    let id_token = fake_jwt(serde_json::json!({
        "email": "user@example.com",
        "https://api.openai.com/auth": {
            "chatgpt_account_id": "account-123",
            "chatgpt_plan_type": "pro"
        }
    }));

    let auth = AuthDotJson {
        auth_mode: Some(AuthMode::Chatgpt),
        openai_api_key: None,
        tokens: Some(TokenData {
            id_token: parse_chatgpt_jwt_claims(&id_token).unwrap(),
            access_token: "access-token-123".to_string(),
            refresh_token: "refresh-token-123".to_string(),
            oauth_provenance: None,
            login_owner_id: None,
            account_id: Some("account-123".to_string()),
        }),
        last_refresh: Some(Utc::now()),
        agent_identity: None,
        personal_access_token: None,
        bedrock_api_key: None,
        bedrock_access_keys: None,
    };

    save_auth(
        codex_home,
        &auth,
        AuthCredentialsStoreMode::File,
        AuthKeyringBackendKind::default(),
    )
    .unwrap();
}

struct EnvGuard;

impl EnvGuard {
    fn new() -> Self {
        Self
    }

    fn set(key: &str, value: String) {
        unsafe { std::env::set_var(key, value) }
    }
}

impl Drop for EnvGuard {
    fn drop(&mut self) {
        unsafe {
            std::env::remove_var("CODEXEX_HELPER_STATE_DIR");
            std::env::remove_var("CODEXEX_HELPER_ISSUER");
            std::env::remove_var("CODEXEX_HELPER_CHATGPT_BASE_URL");
            std::env::remove_var("CODEX_REFRESH_TOKEN_URL_OVERRIDE");
            std::env::remove_var("CODEX_REVOKE_TOKEN_URL_OVERRIDE");
        }
    }
}
