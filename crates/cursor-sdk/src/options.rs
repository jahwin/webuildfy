use serde::{Deserialize, Serialize};
use serde_json::Value;

pub type JsonValue = Value;

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ModelSelection {
    pub id: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub params: Vec<ModelParameterValue>,
    #[serde(default, rename = "maxMode", skip_serializing_if = "Option::is_none")]
    pub max_mode: Option<bool>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ModelParameterValue {
    pub id: String,
    pub value: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct LocalAgentOptions {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cwd: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dirs: Option<Vec<String>>,
    #[serde(
        default,
        rename = "sandboxOptions",
        skip_serializing_if = "Option::is_none"
    )]
    pub sandbox_options: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub force: Option<bool>,
    #[serde(
        default,
        rename = "interactionPolicy",
        skip_serializing_if = "Option::is_none"
    )]
    pub interaction_policy: Option<String>,
    #[serde(default, rename = "webFetch", skip_serializing_if = "Option::is_none")]
    pub web_fetch: Option<String>,
    /// Comma-separated commands blocked outside the project, regardless of approval policy.
    #[serde(
        default,
        rename = "outsideCommands",
        skip_serializing_if = "Option::is_none"
    )]
    pub outside_commands: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct CloudAgentOptions {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repos: Option<Vec<CloudRepository>>,
    #[serde(
        default,
        rename = "autoCreatePR",
        skip_serializing_if = "Option::is_none"
    )]
    pub auto_create_pr: Option<bool>,
    #[serde(
        default,
        rename = "workOnCurrentBranch",
        skip_serializing_if = "Option::is_none"
    )]
    pub work_on_current_branch: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub metadata: Option<std::collections::HashMap<String, String>>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CloudRepository {
    pub url: String,
    #[serde(
        default,
        rename = "startingRef",
        skip_serializing_if = "Option::is_none"
    )]
    pub starting_ref: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct AgentOptions {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tools: Option<Vec<String>>,
    #[serde(
        default,
        rename = "disallowedTools",
        skip_serializing_if = "Option::is_none"
    )]
    pub disallowed_tools: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<ModelSelection>,
    #[serde(default, rename = "apiKey", skip_serializing_if = "Option::is_none")]
    pub api_key: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub local: Option<LocalAgentOptions>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cloud: Option<CloudAgentOptions>,
    #[serde(
        default,
        rename = "mcpServers",
        skip_serializing_if = "Option::is_none"
    )]
    pub mcp_servers: Option<Value>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct SendOptions {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<ModelSelection>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mode: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub local: Option<LocalAgentOptions>,
    #[serde(
        default,
        rename = "enableSteps",
        skip_serializing_if = "Option::is_none"
    )]
    pub enable_steps: Option<bool>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct UserMessage {
    pub text: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub images: Vec<SdkImage>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub videos: Vec<SdkMedia>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub documents: Vec<SdkMedia>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub audio: Vec<SdkMedia>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(untagged)]
pub enum SdkImage {
    Url {
        url: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        dimension: Option<ImageDimension>,
    },
    Inline {
        data: String,
        #[serde(rename = "mimeType")]
        mime_type: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        dimension: Option<ImageDimension>,
    },
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ImageDimension {
    pub width: u32,
    pub height: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelParameterDefinition {
    pub id: String,
    pub display_name: Option<String>,
    pub values: Vec<ModelParameterChoice>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelParameterChoice {
    pub value: String,
    pub display_name: Option<String>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelVariant {
    pub params: Vec<ModelParameterValue>,
    pub display_name: String,
    pub description: Option<String>,
    pub is_default: Option<bool>,
    pub is_max_mode: Option<bool>,
}

/// Explicit non-image input. Supply exactly one of data (base64) or URL.
/// Audio uses a host transcript or the configured speech transcriber.
#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct SdkMedia {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub data: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    pub mime_type: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub filename: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fps: Option<f32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub transcript: Option<String>,
}
