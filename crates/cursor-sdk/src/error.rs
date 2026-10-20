use std::fmt;

#[derive(Debug)]
pub enum SdkError {
    Configuration(String),
    /// Connect failure, including the original SDK error details for diagnostics.
    Bridge {
        status: u16,
        code: String,
        message: String,
        details: serde_json::Value,
    },
    Transport(String),
    Json(serde_json::Error),
    Agent(String),
    Io(std::io::Error),
}

impl fmt::Display for SdkError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            SdkError::Bridge { code, message, .. } => {
                write!(f, "Cursor bridge ({code}): {message}")
            }
            SdkError::Configuration(message) => write!(f, "{message}"),
            SdkError::Transport(message) => write!(f, "{message}"),
            SdkError::Json(error) => write!(f, "{error}"),
            SdkError::Agent(message) => write!(f, "{message}"),
            SdkError::Io(error) => write!(f, "{error}"),
        }
    }
}

impl std::error::Error for SdkError {}

impl From<serde_json::Error> for SdkError {
    fn from(value: serde_json::Error) -> Self {
        SdkError::Json(value)
    }
}

impl From<std::io::Error> for SdkError {
    fn from(value: std::io::Error) -> Self {
        SdkError::Io(value)
    }
}

/// Startup failure (auth, config, network before a run executes).
#[derive(Debug, Clone)]
pub struct CursorAgentError {
    pub message: String,
    pub is_retryable: bool,
    pub code: Option<String>,
}

impl fmt::Display for CursorAgentError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.message)
    }
}

impl std::error::Error for CursorAgentError {}
