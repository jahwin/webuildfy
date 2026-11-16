use std::path::PathBuf;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::{Error, Result};

pub(crate) const CUSTOM_PROVIDER_ID: &str = "webuildfy_custom";
pub(crate) const CUSTOM_PROVIDER_KEY_ENV: &str = "WEBUILDFY_CODEX_PROVIDER_API_KEY";

#[derive(Clone, PartialEq, Eq)]
pub struct CodexCustomProvider {
    pub base_url: String,
    pub api_key: String,
}

impl std::fmt::Debug for CodexCustomProvider {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CodexCustomProvider")
            .field("base_url", &self.base_url)
            .finish_non_exhaustive()
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum SandboxMode {
    #[serde(rename = "read-only")]
    ReadOnly,
    #[default]
    #[serde(rename = "workspace-write")]
    WorkspaceWrite,
    #[serde(rename = "danger-full-access")]
    FullAccess,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CodexConfig {
    pub executable: PathBuf,
    pub home: PathBuf,
    pub model: Option<String>,
    pub custom_provider: Option<CodexCustomProvider>,
    pub effort: Option<String>,
    pub sandbox: SandboxMode,
    pub request_timeout: Duration,
    pub turn_timeout: Duration,
}

impl Default for CodexConfig {
    fn default() -> Self {
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_default();
        Self {
            executable: locate_executable(),
            // Separate from the user's CLI/app credentials: logout only affects Webuildfy.
            home: home.join("Library/Application Support/com.webuildfy.macos/codex"),
            model: None,
            custom_provider: None,
            effort: None,
            sandbox: SandboxMode::WorkspaceWrite,
            request_timeout: Duration::from_secs(60),
            turn_timeout: Duration::from_secs(1800),
        }
    }
}

impl CodexConfig {
    pub(crate) fn validate(&self) -> Result<()> {
        if !self.home.is_absolute() {
            return Err(Error::Initialization(
                "Codex home must be an absolute path".into(),
            ));
        }
        if self.request_timeout.is_zero() || self.turn_timeout.is_zero() {
            return Err(Error::Initialization(
                "Codex timeouts must be greater than zero".into(),
            ));
        }
        if let Some(provider) = &self.custom_provider {
            let valid_url = url::Url::parse(&provider.base_url).is_ok_and(|url| {
                matches!(url.scheme(), "http" | "https")
                    && url.has_host()
                    && url.username().is_empty()
                    && url.password().is_none()
                    && url.query().is_none()
                    && url.fragment().is_none()
                    && !provider.base_url.chars().any(char::is_whitespace)
            });
            if !valid_url {
                return Err(Error::Initialization(
                    "Enter a valid HTTP or HTTPS base URL for the custom Codex provider.".into(),
                ));
            }
            if provider.api_key.is_empty() || !provider.api_key.bytes().all(|b| b.is_ascii_graphic()) {
                return Err(Error::Initialization("Enter an API key for this Codex provider URL.".into()));
            }
            if self.model.as_deref().is_none_or(|model| model.trim().is_empty()) {
                return Err(Error::Initialization("Enter the model ID for the custom Codex provider.".into()));
            }
        }
        if let Some(effort) = &self.effort {
            if !["low", "medium", "high", "xhigh"].contains(&effort.as_str()) {
                return Err(Error::Initialization(
                    "Invalid Codex reasoning effort".into(),
                ));
            }
        }
        Ok(())
    }

    pub(crate) fn approval_policy(&self) -> &'static str {
        match self.sandbox {
            SandboxMode::FullAccess => "never",
            SandboxMode::ReadOnly | SandboxMode::WorkspaceWrite => "on-request",
        }
    }

    pub(crate) fn thread_params(&self, workspace: &str, roots: &[String]) -> Value {
        let mut params = json!({
            "cwd": workspace,
            "approvalPolicy": self.approval_policy(),
            "sandbox": match self.sandbox { SandboxMode::ReadOnly => "read-only", SandboxMode::WorkspaceWrite => "workspace-write", SandboxMode::FullAccess => "danger-full-access" },
            "config": {
                "sandbox_workspace_write.writable_roots": roots,
                "sandbox_workspace_write.network_access": false,
                "sandbox_workspace_write.exclude_tmpdir_env_var": true,
                "sandbox_workspace_write.exclude_slash_tmp": true
            }
        });
        if let Some(model) = &self.model {
            params["model"] = json!(model);
        }
        if self.custom_provider.is_some() {
            params["modelProvider"] = json!(CUSTOM_PROVIDER_ID);
        }
        params
    }

    pub(crate) fn sandbox_policy(&self, roots: &[String]) -> Value {
        match self.sandbox {
            SandboxMode::FullAccess => json!({"type":"dangerFullAccess"}),
            SandboxMode::ReadOnly => json!({"type":"readOnly", "networkAccess":false}),
            SandboxMode::WorkspaceWrite => json!({"type":"workspaceWrite", "writableRoots":roots,
                "networkAccess":false, "excludeTmpdirEnvVar":true, "excludeSlashTmp":true}),
        }
    }
}

fn locate_executable() -> PathBuf {
    if let Some(path) = std::env::var_os("WEBUILDFY_CODEX_BIN") {
        return path.into();
    }
    if let Some(path) = std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|p| p.join("codex")))
    {
        if path.is_file() {
            return path;
        }
    }
    PathBuf::from("codex")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn full_access_disables_approval_and_sandbox_at_thread_and_turn_scope() {
        let config = CodexConfig {
            sandbox: SandboxMode::FullAccess,
            ..CodexConfig::default()
        };
        let thread = config.thread_params("/workspace", &[]);
        assert_eq!(thread["sandbox"], "danger-full-access");
        assert_eq!(thread["approvalPolicy"], "never");
        assert_eq!(config.sandbox_policy(&[]), json!({"type":"dangerFullAccess"}));
    }
}
