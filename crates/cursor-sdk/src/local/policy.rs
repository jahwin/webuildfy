use std::env;

use serde_json::Value;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InteractionPolicy {
    AutoApprove,
    AutoDeny,
    Ask,
}

pub fn interaction_policy_from_env() -> InteractionPolicy {
    parse_interaction_policy(
        &env::var("CURSOR_SDK_INTERACTION_POLICY").unwrap_or_else(|_| "approve".into()),
    )
}

pub fn web_fetch_allowed_from_env() -> bool {
    parse_web_fetch(&env::var("CURSOR_SDK_WEB_FETCH").unwrap_or_else(|_| "allow".into()))
}

pub fn interaction_policy_from_options(options: &Value) -> InteractionPolicy {
    if let Some(raw) = options
        .pointer("/local/interactionPolicy")
        .or_else(|| options.get("interactionPolicy"))
        .and_then(Value::as_str)
    {
        return parse_interaction_policy(raw);
    }
    interaction_policy_from_env()
}

pub fn web_fetch_allowed_from_options(options: &Value) -> bool {
    if let Some(raw) = options
        .pointer("/local/webFetch")
        .or_else(|| options.get("webFetch"))
        .and_then(Value::as_str)
    {
        return parse_web_fetch(raw);
    }
    web_fetch_allowed_from_env()
}

fn parse_interaction_policy(raw: &str) -> InteractionPolicy {
    match raw.trim().to_lowercase().as_str() {
        "deny" | "reject" => InteractionPolicy::AutoDeny,
        "ask" | "interactive" => InteractionPolicy::Ask,
        _ => InteractionPolicy::AutoApprove,
    }
}

fn parse_web_fetch(raw: &str) -> bool {
    !matches!(
        raw.trim().to_lowercase().as_str(),
        "deny" | "block" | "reject"
    )
}
