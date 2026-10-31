use serde_json::Value;

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, Clone, thiserror::Error)]
pub enum Error {
    #[error("Sign in to Codex with ChatGPT in Coding Agent settings.")]
    AuthenticationRequired,
    #[error("Codex authentication failed: {0}")]
    AuthenticationFailed(String),
    #[error("Codex authentication expired. Sign in again with ChatGPT.")]
    AuthenticationExpired,
    #[error("Codex sign-in was cancelled.")]
    LoginCancelled,
    #[error("This integration requires Codex-managed ChatGPT authentication (found {0}).")]
    UnsupportedAuthMode(String),
    #[error("Could not initialize Codex: {0}")]
    Initialization(String),
    #[error("Codex session was not found: {0}")]
    SessionNotFound(String),
    #[error("Codex execution failed: {0}")]
    Execution(String),
    #[error("Codex tool failed: {0}")]
    Tool(String),
    #[error("Codex transport disconnected.")]
    Disconnected,
    #[error("Codex protocol error: {0}")]
    Protocol(String),
    #[error("Codex usage limit reached. Check your plan's limits in Coding Agent settings.")]
    UsageLimit,
    #[error("The Codex process exited unexpectedly.")]
    ProcessExited,
    #[error("Codex request timed out: {0}")]
    Timeout(String),
    #[error("A turn is already running in this Codex session.")]
    SessionBusy,
    #[error("Codex task was cancelled.")]
    Cancelled,
}

impl Error {
    pub(crate) fn rpc(value: &Value) -> Self {
        let message = value["message"]
            .as_str()
            .unwrap_or("Unspecified server error");
        Self::execution(message, value.pointer("/data/codexErrorInfo"))
    }

    pub(crate) fn execution(message: &str, info: Option<&Value>) -> Self {
        let lower = message.to_ascii_lowercase();
        let kind = info.and_then(Value::as_str).unwrap_or("");
        if kind == "usageLimitExceeded"
            || lower.contains("usage limit")
            || lower.contains("rate limit")
        {
            Self::UsageLimit
        } else if kind == "unauthorized"
            || lower.contains("token expired")
            || lower.contains("unauthorized")
        {
            Self::AuthenticationExpired
        } else if lower.contains("thread not found")
            || lower.contains("no rollout found")
            || lower.starts_with("thread not loaded:")
        {
            Self::SessionNotFound(message.into())
        } else {
            Self::Execution(message.into())
        }
    }
}
