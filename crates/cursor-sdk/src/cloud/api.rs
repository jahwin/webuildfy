use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use ureq::Agent;

use crate::error::SdkError;

const DEFAULT_BASE: &str = "https://api.cursor.com";

#[derive(Clone)]
pub struct CloudApiClient {
    api_key: String,
    base_url: String,
    http: Agent,
}

impl CloudApiClient {
    pub fn new(api_key: impl Into<String>, base_url: Option<&str>) -> Self {
        let base_url = base_url
            .unwrap_or(DEFAULT_BASE)
            .trim_end_matches('/')
            .to_string();
        Self {
            api_key: api_key.into(),
            base_url,
            http: ureq::AgentBuilder::new()
                .timeout(Duration::from_secs(120))
                .build(),
        }
    }

    pub fn me(&self) -> Result<V1MeResponse, SdkError> {
        self.get("/v1/me", None)
    }

    pub fn list_models(&self) -> Result<ListResult<ModelListItem>, SdkError> {
        self.get("/v1/models", None)
    }

    pub fn list_repositories(&self) -> Result<ListResult<V1GitHubRepository>, SdkError> {
        self.get("/v1/repositories", None)
    }

    pub fn create_agent(
        &self,
        req: &Value,
        idempotency_key: Option<&str>,
    ) -> Result<Value, SdkError> {
        self.post("/v1/agents", req, idempotency_key)
    }

    pub fn get_agent(&self, agent_id: &str) -> Result<Value, SdkError> {
        self.get(&format!("/v1/agents/{}", encode_component(agent_id)), None)
    }

    pub fn list_agents(&self, query: &Value) -> Result<Value, SdkError> {
        self.get_with_query("/v1/agents", query)
    }

    pub fn archive_agent(&self, agent_id: &str) -> Result<Value, SdkError> {
        self.post(
            &format!("/v1/agents/{}/archive", encode_component(agent_id)),
            &json!({}),
            None,
        )
    }

    pub fn unarchive_agent(&self, agent_id: &str) -> Result<Value, SdkError> {
        self.post(
            &format!("/v1/agents/{}/unarchive", encode_component(agent_id)),
            &json!({}),
            None,
        )
    }

    pub fn delete_agent(&self, agent_id: &str) -> Result<Value, SdkError> {
        self.delete(&format!("/v1/agents/{}", encode_component(agent_id)))
    }

    pub fn create_run(
        &self,
        agent_id: &str,
        req: &Value,
        idempotency_key: Option<&str>,
    ) -> Result<Value, SdkError> {
        self.post(
            &format!("/v1/agents/{}/runs", encode_component(agent_id)),
            req,
            idempotency_key,
        )
    }

    pub fn get_run(&self, agent_id: &str, run_id: &str) -> Result<Value, SdkError> {
        self.get(
            &format!(
                "/v1/agents/{}/runs/{}",
                encode_component(agent_id),
                encode_component(run_id)
            ),
            None,
        )
    }

    pub fn cancel_run(&self, agent_id: &str, run_id: &str) -> Result<Value, SdkError> {
        self.post(
            &format!(
                "/v1/agents/{}/runs/{}/cancel",
                encode_component(agent_id),
                encode_component(run_id)
            ),
            &json!({}),
            None,
        )
    }

    pub fn get_agent_usage(&self, agent_id: &str, run_id: Option<&str>) -> Result<Value, SdkError> {
        self.get_with_query(
            &format!("/v1/agents/{}/usage", encode_component(agent_id)),
            &json!({"runId":run_id}),
        )
    }

    pub fn list_runs(&self, agent_id: &str, query: &Value) -> Result<Value, SdkError> {
        self.get_with_query(
            &format!("/v1/agents/{}/runs", encode_component(agent_id)),
            query,
        )
    }
    pub fn list_artifacts(&self, agent_id: &str) -> Result<Value, SdkError> {
        self.get(
            &format!("/v1/agents/{}/artifacts", encode_component(agent_id)),
            None,
        )
    }
    pub fn artifact_download_url(&self, agent_id: &str, path: &str) -> Result<Value, SdkError> {
        self.get_with_query(
            &format!(
                "/v1/agents/{}/artifacts/download",
                encode_component(agent_id)
            ),
            &json!({"path":path}),
        )
    }
    pub fn download_artifact(
        &self,
        agent_id: &str,
        path: &str,
    ) -> Result<Box<dyn std::io::Read + Send>, SdkError> {
        let info = self.artifact_download_url(agent_id, path)?;
        let url = info["url"]
            .as_str()
            .ok_or_else(|| SdkError::Transport("Artifact response has no URL".into()))?;
        if !url.starts_with("https://")
            && !url.starts_with("http://localhost:")
            && !url.starts_with("http://127.0.0.1:")
        {
            return Err(SdkError::Transport("Invalid artifact download URL".into()));
        }
        // Signed artifact URLs authenticate themselves. Never forward the API key.
        Ok(self.http.get(url).call().map_err(http_error)?.into_reader())
    }
    pub fn stream_run(
        &self,
        agent_id: &str,
        run_id: &str,
        last_event_id: Option<&str>,
    ) -> Result<Box<dyn std::io::Read + Send>, SdkError> {
        let mut request = self
            .http
            .get(&format!(
                "{}/v1/agents/{}/runs/{}/stream",
                self.base_url,
                encode_component(agent_id),
                encode_component(run_id)
            ))
            .set("Accept", "text/event-stream")
            .set("x-cursor-streaming", "true");
        for (name, value) in self.headers(None) {
            request = request.set(name, &value);
        }
        if let Some(id) = last_event_id {
            request = request.set("Last-Event-ID", id);
        }
        Ok(request.call().map_err(http_error)?.into_reader())
    }
    pub fn wait_run(
        &self,
        agent_id: &str,
        run_id: &str,
        timeout: Duration,
    ) -> Result<Value, SdkError> {
        let started = std::time::Instant::now();
        loop {
            let run = self.get_run(agent_id, run_id)?;
            if !matches!(run["status"].as_str(), Some("CREATING" | "RUNNING")) {
                return Ok(run);
            }
            if started.elapsed() >= timeout {
                return Err(SdkError::Transport(
                    "Timed out waiting for cloud run".into(),
                ));
            }
            std::thread::sleep(Duration::from_millis(250));
        }
    }

    fn headers(&self, idempotency_key: Option<&str>) -> Vec<(&'static str, String)> {
        let mut headers = vec![
            ("Authorization", format!("Bearer {}", self.api_key)),
            ("Content-Type", "application/json".to_string()),
            ("x-cursor-client-type", "sdk".to_string()),
            ("x-cursor-client-version", "sdk-1.0.38".to_string()),
        ];
        if let Some(key) = idempotency_key {
            headers.push(("Idempotency-Key", key.to_string()));
        }
        headers
    }

    fn get<T: for<'de> Deserialize<'de>>(
        &self,
        path: &str,
        idempotency_key: Option<&str>,
    ) -> Result<T, SdkError> {
        let url = format!("{}{path}", self.base_url);
        let mut request = self.http.get(&url);
        for (name, value) in self.headers(idempotency_key) {
            request = request.set(name, &value);
        }
        let response = request.call().map_err(http_error)?;
        response
            .into_json()
            .map_err(|error| SdkError::Transport(error.to_string()))
    }

    fn get_with_query(&self, path: &str, query: &Value) -> Result<Value, SdkError> {
        let url = format!("{}{path}", self.base_url);
        let mut request = self.http.get(&url);
        if let Some(map) = query.as_object() {
            for (key, value) in map {
                let value = match value {
                    Value::String(value) => value.clone(),
                    Value::Bool(value) => value.to_string(),
                    Value::Number(value) => value.to_string(),
                    _ => continue,
                };
                request = request.query(key, &value);
            }
        }
        for (name, value) in self.headers(None) {
            request = request.set(name, &value);
        }
        let response = request.call().map_err(http_error)?;
        response
            .into_json()
            .map_err(|error| SdkError::Transport(error.to_string()))
    }

    fn post(
        &self,
        path: &str,
        body: &Value,
        idempotency_key: Option<&str>,
    ) -> Result<Value, SdkError> {
        let url = format!("{}{path}", self.base_url);
        let mut request = self.http.post(&url);
        for (name, value) in self.headers(idempotency_key) {
            request = request.set(name, &value);
        }
        let response = request.send_json(body).map_err(http_error)?;
        response
            .into_json()
            .map_err(|error| SdkError::Transport(error.to_string()))
    }

    fn delete(&self, path: &str) -> Result<Value, SdkError> {
        let url = format!("{}{path}", self.base_url);
        let mut request = self.http.delete(&url);
        for (name, value) in self.headers(None) {
            request = request.set(name, &value);
        }
        let response = request.call().map_err(http_error)?;
        response
            .into_json()
            .map_err(|error| SdkError::Transport(error.to_string()))
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct ListResult<T> {
    pub items: Vec<T>,
    #[serde(rename = "nextCursor", skip_serializing_if = "Option::is_none")]
    pub next_cursor: Option<String>,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct V1MeResponse {
    #[serde(rename = "apiKeyName")]
    pub api_key_name: String,
    #[serde(rename = "userId", skip_serializing_if = "Option::is_none")]
    pub user_id: Option<u64>,
    #[serde(rename = "userEmail", skip_serializing_if = "Option::is_none")]
    pub user_email: Option<String>,
    #[serde(rename = "createdAt")]
    pub created_at: String,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct V1GitHubRepository {
    pub url: String,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct ModelListItem {
    pub id: String,
    #[serde(rename = "displayName", skip_serializing_if = "Option::is_none")]
    pub display_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub aliases: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub parameters: Vec<crate::options::ModelParameterDefinition>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub variants: Vec<crate::options::ModelVariant>,
}

pub fn sdk_usage(raw: Value) -> Value {
    let mut mapped = json!({"usage":raw["totalUsage"],"runs":raw["runs"].as_array().unwrap_or(&Vec::new()).iter().map(|run|{let mut mapped=json!({"runId":run["id"],"usage":run["usage"]});if let Some(cost)=run.get("cost"){mapped["cost"]=cost.clone();}mapped}).collect::<Vec<_>>()});
    if let Some(cost) = raw.get("cost") {
        mapped["cost"] = cost.clone();
    }
    mapped
}

fn encode_component(value: &str) -> String {
    let mut encoded = String::new();
    for byte in value.bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~".contains(&byte) {
            encoded.push(char::from(byte));
        } else {
            use std::fmt::Write;
            let _ = write!(&mut encoded, "%{byte:02X}");
        }
    }
    encoded
}

fn http_error(error: ureq::Error) -> SdkError {
    match error {
        ureq::Error::Status(status, response) => {
            let message = response.into_json::<Value>().ok().and_then(|v| {
                v.pointer("/error/message")
                    .or_else(|| v.get("message"))
                    .and_then(Value::as_str)
                    .map(str::to_string)
            });
            SdkError::Transport(format!(
                "Cursor HTTP {status}: {}",
                message.unwrap_or_else(|| "request failed".into())
            ))
        }
        other => SdkError::Transport(other.to_string()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    #[test]
    fn encodes_query_values_and_downloads_artifacts_without_leaking_credentials() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let server_base = base.clone();
        let server = std::thread::spawn(move || {
            let mut requests = Vec::new();
            for i in 0..3 {
                let (mut socket, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                let mut headers = String::new();
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" {
                        break;
                    }
                    headers.push_str(&line);
                }
                requests.push(headers);
                let body = match i {
                    0 => "{\"items\":[]}".to_string(),
                    1 => json!({"url":format!("{server_base}/signed-file"),"expiresAt":"later"})
                        .to_string(),
                    _ => "artifact-data".into(),
                };
                write!(socket,"HTTP/1.1 200 OK\r\nContent-Length: {}\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{body}",body.len()).unwrap();
            }
            requests
        });
        let api = CloudApiClient::new("secret-test-key", Some(&base));
        api.list_agents(&json!({"cursor":"a&b +/?"})).unwrap();
        let mut download = api.download_artifact("bc/a", "file name.png").unwrap();
        let mut bytes = Vec::new();
        std::io::Read::read_to_end(&mut download, &mut bytes).unwrap();
        assert_eq!(bytes, b"artifact-data");
        let requests = server.join().unwrap();
        assert!(requests[0].contains("cursor=a%26b"));
        assert!(requests[1].contains("/v1/agents/bc%2Fa/artifacts/download?path=file+name.png"));
        assert!(requests[0]
            .to_lowercase()
            .contains("authorization: bearer secret-test-key"));
        assert!(!requests[2].to_lowercase().contains("authorization:"));
    }
}
