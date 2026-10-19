//! Cloud lifecycle handles. Creation is deferred until the first prompt, matching
//! the SDK: CreateAgent on the REST API always creates its first run as well.
use super::CloudApiClient;
use crate::{error::SdkError, options::UserMessage};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read};
use std::sync::Mutex;
use std::time::Duration;

pub struct CloudAgentHandle {
    pub agent_id: String,
    client: CloudApiClient,
    options: Value,
    created: Mutex<bool>,
}
impl CloudAgentHandle {
    pub fn create(api_key: &str, options: Value, base_url: Option<&str>) -> Self {
        Self {
            agent_id: format!("bc-{}", uuid::Uuid::new_v4()),
            client: CloudApiClient::new(api_key, base_url),
            options,
            created: Mutex::new(false),
        }
    }
    pub fn resume(api_key: &str, agent_id: &str, base_url: Option<&str>) -> Result<Self, SdkError> {
        let client = CloudApiClient::new(api_key, base_url);
        client.get_agent(agent_id)?;
        Ok(Self {
            agent_id: agent_id.into(),
            client,
            options: json!({}),
            created: Mutex::new(true),
        })
    }
    pub fn send(
        &self,
        message: &UserMessage,
        options: &Value,
        idempotency_key: Option<&str>,
    ) -> Result<CloudRunHandle, SdkError> {
        let message = crate::local::cloud_message(message)?;
        let mut created = self.created.lock().expect("cloud lifecycle");
        let response = if !*created {
            let mut body = self
                .options
                .get("cloud")
                .cloned()
                .unwrap_or_else(|| json!({}));
            body["agentId"] = json!(self.agent_id);
            body["prompt"] = serde_json::to_value(&message)?;
            for key in ["model", "name", "mcpServers", "customSubagents", "mode"] {
                if let Some(value) = options.get(key).or_else(|| self.options.get(key)) {
                    body[key] = value.clone();
                }
            }
            if let Some(env) = options.pointer("/cloud/envVars") {
                body["runEnvVars"] = env.clone();
            }
            let response = self.client.create_agent(&body, idempotency_key)?;
            *created = true;
            response
        } else {
            let mut body = json!({"prompt":message});
            for key in ["model", "mcpServers", "mode"] {
                if let Some(value) = options.get(key) {
                    body[key] = value.clone();
                }
            }
            if let Some(env) = options.pointer("/cloud/envVars") {
                body["envVars"] = env.clone();
            }
            self.client
                .create_run(&self.agent_id, &body, idempotency_key)?
        };
        let id = response["run"]["id"]
            .as_str()
            .ok_or_else(|| SdkError::Transport("Cloud response has no run id".into()))?;
        Ok(CloudRunHandle {
            agent_id: self.agent_id.clone(),
            id: id.into(),
            client: self.client.clone(),
        })
    }
    pub fn reload(&self) -> Result<(), SdkError> {
        self.info()?;
        Ok(())
    }
    pub fn info(&self) -> Result<Value, SdkError> {
        self.client.get_agent(&self.agent_id)
    }
    pub fn list_runs(&self, options: &Value) -> Result<Value, SdkError> {
        self.client.list_runs(&self.agent_id, options)
    }
    pub fn run(&self, id: &str) -> CloudRunHandle {
        CloudRunHandle {
            agent_id: self.agent_id.clone(),
            id: id.into(),
            client: self.client.clone(),
        }
    }
    pub fn archive(&self) -> Result<Value, SdkError> {
        self.client.archive_agent(&self.agent_id)
    }
    pub fn unarchive(&self) -> Result<Value, SdkError> {
        self.client.unarchive_agent(&self.agent_id)
    }
    pub fn delete(&self) -> Result<Value, SdkError> {
        self.client.delete_agent(&self.agent_id)
    }
    pub fn list_artifacts(&self) -> Result<Value, SdkError> {
        self.client.list_artifacts(&self.agent_id)
    }
    pub fn download_artifact(&self, path: &str) -> Result<Box<dyn Read + Send>, SdkError> {
        self.client.download_artifact(&self.agent_id, path)
    }
    pub fn usage(&self, run: Option<&str>) -> Result<Value, SdkError> {
        self.client
            .get_agent_usage(&self.agent_id, run)
            .map(super::sdk_usage)
    }
    /// Cloud execution is durable; releasing this local handle does not cancel it.
    pub fn close(self) {}
}
#[derive(Clone)]
pub struct CloudRunHandle {
    pub agent_id: String,
    pub id: String,
    client: CloudApiClient,
}
impl CloudRunHandle {
    pub fn supports(&self, operation: &str) -> bool {
        matches!(operation, "stream" | "wait" | "cancel")
    }
    pub fn unsupported_reason(&self, operation: &str) -> Option<&'static str> {
        if self.supports(operation) {
            None
        } else {
            Some("Cloud conversation snapshots are not available; inspect the durable run stream")
        }
    }
    pub fn snapshot(&self) -> Result<Value, SdkError> {
        self.client.get_run(&self.agent_id, &self.id)
    }
    pub fn wait(&self, timeout: Duration) -> Result<Value, SdkError> {
        self.client.wait_run(&self.agent_id, &self.id, timeout)
    }
    pub fn cancel(&self) -> Result<Value, SdkError> {
        self.client.cancel_run(&self.agent_id, &self.id)
    }
    pub fn stream(&self, after_event: Option<&str>) -> Result<CloudEventStream, SdkError> {
        Ok(CloudEventStream {
            reader: BufReader::new(self.client.stream_run(
                &self.agent_id,
                &self.id,
                after_event,
            )?),
            last_event_id: after_event.map(str::to_string),
            run: self.clone(),
            finished: false,
            delivered: false,
        })
    }
}
pub struct CloudEventStream {
    reader: BufReader<Box<dyn Read + Send>>,
    pub last_event_id: Option<String>,
    run: CloudRunHandle,
    finished: bool,
    delivered: bool,
}
impl CloudEventStream {
    pub fn next_event(&mut self) -> Result<Option<Value>, SdkError> {
        if self.finished {
            return Ok(None);
        }
        for attempt in 0..=3 {
            match self.read_event() {
                Ok(Some(event)) => {
                    self.delivered = true;
                    if let Some(id) = event["id"].as_str() {
                        self.last_event_id = Some(id.into());
                    }
                    self.finished =
                        matches!(event["event"].as_str(), Some("done" | "end" | "result"))
                            || event["data"].get("result").is_some();
                    return Ok(Some(event));
                }
                Ok(None) => {
                    let snapshot = self.run.snapshot()?;
                    let status = snapshot
                        .pointer("/run/status")
                        .or_else(|| snapshot.get("status"))
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_ascii_uppercase();
                    if matches!(
                        status.as_str(),
                        "FINISHED" | "COMPLETED" | "CANCELLED" | "FAILED" | "ERROR" | "STOPPED"
                    ) {
                        self.finished = true;
                        return Ok(None);
                    }
                }
                Err(error) if !matches!(error, SdkError::Io(_)) => return Err(error),
                Err(_) => (),
            }
            if attempt == 3 {
                return Err(SdkError::Transport(
                    "Cloud stream disconnected after reconnect attempts".into(),
                ));
            }
            if self.delivered && self.last_event_id.is_none() {
                return Err(SdkError::Transport(
                    "Cloud stream disconnected without a replay cursor; refusing duplicate events"
                        .into(),
                ));
            }
            std::thread::sleep(Duration::from_millis(100 * (1 << attempt)));
            self.reader = BufReader::new(self.run.client.stream_run(
                &self.run.agent_id,
                &self.run.id,
                self.last_event_id.as_deref(),
            )?);
        }
        unreachable!()
    }
    fn read_event(&mut self) -> Result<Option<Value>, SdkError> {
        let mut data = String::new();
        let mut kind = String::new();
        let mut id = None;
        loop {
            let mut line = String::new();
            if self.reader.read_line(&mut line)? == 0 {
                return Ok(None);
            }
            let line = line.trim_end_matches(['\r', '\n']);
            if line.is_empty() {
                if data.is_empty() {
                    continue;
                }
                break;
            }
            if let Some(value) = line.strip_prefix("data:") {
                if !data.is_empty() {
                    data.push('\n');
                }
                data.push_str(value.strip_prefix(' ').unwrap_or(value));
            } else if let Some(value) = line.strip_prefix("id:") {
                if !value.contains('\0') {
                    id = Some(value.trim().to_string());
                }
            } else if let Some(value) = line.strip_prefix("event:") {
                kind = value.trim().to_string();
            }
            if data.len() > 64 * 1024 * 1024 {
                return Err(SdkError::Transport("Cloud event exceeds size limit".into()));
            }
        }
        // The replay cursor advances only after an entire event is decoded.
        let value = serde_json::from_str::<Value>(&data).unwrap_or_else(|_| json!({"text":data}));
        Ok(Some(json!({"id":id,"event":kind,"data":value})))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::net::TcpListener;
    #[test]
    fn reconnect_uses_the_last_complete_event_and_discards_partial_events() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let server = std::thread::spawn(move || {
            let mut requests = Vec::new();
            for phase in 0..3 {
                let (mut socket, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                let mut header = String::new();
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" {
                        break;
                    }
                    header.push_str(&line);
                }
                requests.push(header);
                let body=match phase{0=>"id: 1\nevent: message\ndata: {\"text\":\"first\"}\n\nid: 2\ndata: {\"text\":\"partial",1=>"{\"status\":\"RUNNING\"}",_=>"id: 2\nevent: result\ndata: {\"text\":\"complete\"}\n\n"};
                write!(
                    socket,
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                )
                .unwrap();
            }
            requests
        });
        let run = CloudRunHandle {
            agent_id: "agent".into(),
            id: "run".into(),
            client: CloudApiClient::new("test", Some(&base)),
        };
        let mut stream = run.stream(None).unwrap();
        assert_eq!(
            stream.next_event().unwrap().unwrap()["data"]["text"],
            "first"
        );
        assert_eq!(stream.last_event_id.as_deref(), Some("1"));
        assert_eq!(
            stream.next_event().unwrap().unwrap()["data"]["text"],
            "complete"
        );
        assert_eq!(stream.last_event_id.as_deref(), Some("2"));
        assert!(stream.next_event().unwrap().is_none());
        let requests = server.join().unwrap();
        assert!(requests[2].to_lowercase().contains("last-event-id: 1"));
    }
    #[test]
    fn cloud_handles_use_the_sdk_lifecycle_and_stream_contract() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let server = std::thread::spawn(move || {
            let mut requests = Vec::new();
            let mut agent = String::new();
            for phase in 0..9 {
                let (mut socket, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                let mut header = String::new();
                let mut length = 0;
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" {
                        break;
                    }
                    if let Some(value) = line.to_lowercase().strip_prefix("content-length:") {
                        length = value.trim().parse().unwrap();
                    }
                    header.push_str(&line);
                }
                let mut body = vec![0; length];
                reader.read_exact(&mut body).unwrap();
                let request = if body.is_empty() {
                    json!({})
                } else {
                    serde_json::from_slice(&body).unwrap()
                };
                requests.push((header, request.clone()));
                let response=match phase{
        0=>{agent=request["agentId"].as_str().unwrap().into();json!({"agent":{"id":agent,"latestRunId":"run-one"},"run":{"id":"run-one","agentId":agent}}).to_string()},
        1=>json!({"run":{"id":"run-two","agentId":agent}}).to_string(),
        2=>"id: 8\nevent: result\ndata: {\"type\":\"assistant\",\"text\":\"hello\"}\n\n".into(),
        4=>json!({"totalUsage":{"inputTokens":10,"outputTokens":5,"totalTokens":15},"cost":{"chargedCents":1},"runs":[]}).to_string(),
        5=>json!({"items":[{"path":"test.png","sizeBytes":10,"updatedAt":"now"}]}).to_string(),
        _=>json!({"id":agent}).to_string(),
    };
                write!(socket,"HTTP/1.1 200 OK\r\nContent-Length: {}\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{response}",response.len()).unwrap();
            }
            requests
        });
        let agent = CloudAgentHandle::create(
            "test-key",
            json!({"model":{"id":"composer-2.5"},"cloud":{"repos":[]}}),
            Some(&base),
        );
        let message = UserMessage {
            text: "first".into(),
            images: Vec::new(),
            ..Default::default()
        };
        let first = agent
            .send(&message, &json!({}), Some("create-key"))
            .unwrap();
        assert_eq!(first.id, "run-one");
        let second = agent
            .send(
                &message,
                &json!({"model":{"id":"composer-2.5","params":[{"id":"fast","value":"true"}]}}),
                Some("send-key"),
            )
            .unwrap();
        let mut stream = second.stream(Some("7")).unwrap();
        assert_eq!(
            stream.next_event().unwrap().unwrap()["data"]["text"],
            "hello"
        );
        assert_eq!(stream.last_event_id.as_deref(), Some("8"));
        assert!(stream.next_event().unwrap().is_none());
        first.cancel().unwrap();
        assert_eq!(agent.usage(None).unwrap()["cost"]["chargedCents"], 1);
        assert_eq!(
            agent.list_artifacts().unwrap()["items"]
                .as_array()
                .unwrap()
                .len(),
            1
        );
        agent.archive().unwrap();
        agent.unarchive().unwrap();
        agent.delete().unwrap();
        let requests = server.join().unwrap();
        assert!(requests[0].0.starts_with("POST /v1/agents "));
        assert_eq!(requests[0].1["prompt"]["text"], "first");
        assert!(requests[0]
            .0
            .to_lowercase()
            .contains("idempotency-key: create-key"));
        assert!(requests[1].0.contains("/runs "));
        assert!(requests[2].0.to_lowercase().contains("last-event-id: 7"));
        assert!(requests[3].0.contains("/runs/run-one/cancel"));
    }
}
