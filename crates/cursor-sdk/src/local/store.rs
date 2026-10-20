use crate::error::SdkError;
use serde_json::{json, Value};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

pub fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}
fn safe_id(id: &str) -> Result<(), SdkError> {
    if id.is_empty()
        || !id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    {
        Err(SdkError::Configuration("Invalid record id".into()))
    } else {
        Ok(())
    }
}
pub fn private_write(path: &Path, value: &Value) -> Result<(), SdkError> {
    std::fs::create_dir_all(
        path.parent()
            .ok_or_else(|| SdkError::Configuration("Missing record directory".into()))?,
    )?;
    let temp = path.with_extension(format!("{}.tmp", uuid::Uuid::new_v4()));
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let result = (|| {
        let mut f = options.open(&temp)?;
        // Serialize before touching the file instead of issuing a write for
        // every JSON token. Keep the same atomic replacement and durability.
        f.write_all(&serde_json::to_vec(value)?)?;
        f.sync_all()?;
        std::fs::rename(&temp, path)?;
        Ok::<_, SdkError>(())
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(temp);
    }
    result
}
pub struct Store {
    pub directory: PathBuf,
    gate: Mutex<()>,
}
impl Store {
    pub fn new(directory: PathBuf) -> Arc<Self> {
        Arc::new(Self {
            directory,
            gate: Mutex::new(()),
        })
    }
    fn path(&self, kind: &str, id: &str) -> Result<PathBuf, SdkError> {
        safe_id(id)?;
        Ok(self.directory.join(kind).join(format!("{id}.json")))
    }
    pub fn get(&self, kind: &str, id: &str) -> Result<Value, SdkError> {
        Ok(serde_json::from_slice(&std::fs::read(
            self.path(kind, id)?,
        )?)?)
    }
    pub fn put(&self, kind: &str, id: &str, value: &Value) -> Result<(), SdkError> {
        let _gate = self.gate.lock().expect("store");
        private_write(&self.path(kind, id)?, value)
    }
    pub fn list(&self, kind: &str) -> Result<Vec<Value>, SdkError> {
        let dir = self.directory.join(kind);
        if !dir.exists() {
            return Ok(Vec::new());
        }
        let mut items: Vec<Value> = Vec::new();
        for entry in std::fs::read_dir(dir)? {
            let p = entry?.path();
            if p.extension().is_some_and(|e| e == "json") {
                items.push(serde_json::from_slice(&std::fs::read(p)?)?);
            }
        }
        items.sort_by(|a, b| {
            b["createdAt"]
                .as_u64()
                .unwrap_or(0)
                .cmp(&a["createdAt"].as_u64().unwrap_or(0))
                .then_with(|| a["id"].as_str().cmp(&b["id"].as_str()))
        });
        Ok(items)
    }
    pub fn update(
        &self,
        kind: &str,
        id: &str,
        change: impl FnOnce(&mut Value),
    ) -> Result<(), SdkError> {
        let _gate = self.gate.lock().expect("store");
        let mut value = self.get(kind, id)?;
        change(&mut value);
        private_write(&self.path(kind, id)?, &value)
    }
    pub fn delete_agent(&self, id: &str) -> Result<(), SdkError> {
        let _gate = self.gate.lock().expect("store");
        for run in self
            .list("runs")?
            .into_iter()
            .filter(|r| r["agentId"] == id)
        {
            if let Some(id) = run["id"].as_str() {
                std::fs::remove_file(self.path("runs", id)?)?;
                let _ = std::fs::remove_file(self.events_path(id)?);
                for steering in self
                    .list("steering")?
                    .into_iter()
                    .filter(|v| v["runId"] == id)
                {
                    if let Some(injection) = steering["id"].as_str() {
                        let _ = std::fs::remove_file(self.path("steering", injection)?);
                    }
                }
            }
        }
        std::fs::remove_file(self.path("agents", id)?)?;
        let shells = self.directory.join("shells").join(id);
        if shells.exists() {
            std::fs::remove_dir_all(shells)?;
        }
        Ok(())
    }
    fn events_path(&self, id: &str) -> Result<PathBuf, SdkError> {
        safe_id(id)?;
        Ok(self.directory.join("events").join(format!("{id}.jsonl")))
    }
    pub fn events(&self, id: &str) -> Result<Vec<Value>, SdkError> {
        self.get("runs", id)?;
        let path = self.events_path(id)?;
        if !path.exists() {
            return Ok(Vec::new());
        }
        std::fs::read_to_string(path)?
            .lines()
            .map(|line| serde_json::from_str(line).map_err(SdkError::from))
            .collect()
    }
    pub fn append(&self, id: &str, event: &Value) -> Result<(), SdkError> {
        let _gate = self.gate.lock().expect("store");
        let path = self.events_path(id)?;
        std::fs::create_dir_all(path.parent().expect("events directory"))?;
        let mut options = std::fs::OpenOptions::new();
        options.append(true).create(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(path)?;
        let mut row = serde_json::to_vec(event)?;
        row.push(b'\n');
        file.write_all(&row)?;
        file.flush()?;
        // Text deltas, tool progress and heartbeats only affect the journal.
        // Rewriting and syncing an identical snapshot for every frame stalls
        // live delivery and all other runs sharing this store's lock.
        if event.pointer("/sdkMessage/usage").is_none()
            && event.get("result").is_none()
            && event.get("error").is_none()
        {
            return Ok(());
        }
        let mut snapshot = self.get("runs", id)?;
        if let Some(usage) = event.pointer("/sdkMessage/usage") {
            snapshot["usage"] = usage.clone();
        }
        if let Some(result) = event.get("result") {
            snapshot["status"] = json!(result["status"].as_str().unwrap_or("error").to_lowercase());
            snapshot["result"] = result
                .pointer("/result/result")
                .cloned()
                .unwrap_or(Value::Null);
        }
        if let Some(error) = event.get("error") {
            snapshot["status"] = json!("error");
            snapshot["error"] = error.clone();
        }
        if snapshot["status"] != "running" {
            snapshot["durationMs"] =
                json!(now_ms().saturating_sub(snapshot["createdAt"].as_u64().unwrap_or(0)));
        }
        private_write(&self.path("runs", id)?, &snapshot)?;
        if snapshot["status"] != "running" {
            if let Some(agent) = snapshot["agentId"].as_str() {
                if let Ok(mut info) = self.get("agents", agent) {
                    info["status"] = snapshot["status"].clone();
                    info["lastModified"] = json!(now_ms());
                    info["summary"] = json!(snapshot["result"].as_str().unwrap_or(""));
                    private_write(&self.path("agents", agent)?, &info)?;
                }
            }
        }
        Ok(())
    }
    pub fn conversation(&self, agent: &str) -> Result<Vec<Value>, SdkError> {
        let mut runs = self
            .list("runs")?
            .into_iter()
            .filter(|r| r["agentId"] == agent)
            .collect::<Vec<_>>();
        runs.reverse();
        let mut messages = Vec::new();
        for run in runs {
            let id = run["id"].as_str().unwrap();
            let mut assistant = None;
            for event in self.events(id)? {
                if let Some(message) = event.get("sdkMessage") {
                    match message["type"].as_str() {
                        Some("user") => messages.push(message.clone()),
                        Some("assistant") => assistant = Some(message.clone()),
                        _ => {}
                    }
                }
            }
            if let Some(assistant) = assistant {
                messages.push(assistant);
            }
        }
        Ok(messages)
    }
    pub fn turns_through(&self, run_id: &str) -> Result<Value, SdkError> {
        let target = self.get("runs", run_id)?;
        let mut runs = self
            .list("runs")?
            .into_iter()
            .filter(|r| r["agentId"] == target["agentId"])
            .collect::<Vec<_>>();
        runs.reverse();
        let mut turns = Vec::new();
        for run in runs {
            let id = run["id"].as_str().unwrap();
            let mut user = String::new();
            let mut steps = Vec::new();
            let mut assistant = String::new();
            let mut calls = std::collections::HashMap::<String, usize>::new();
            for event in self.events(id)? {
                if let Some(message) = event.get("sdkMessage") {
                    match message["type"].as_str() {
                        Some("user") => user = message_text(message),
                        Some("assistant") => assistant = message_text(message),
                        Some("tool_call")
                            if !message["call_id"]
                                .as_str()
                                .unwrap_or("")
                                .starts_with("exec-") =>
                        {
                            if !assistant.is_empty() {
                                steps.push(json!({"type":"assistantMessage","message":{"text":std::mem::take(&mut assistant)}}));
                            }
                            let call = message["call_id"].as_str().unwrap_or("").to_string();
                            let value = json!({"type":"toolCall","message":{"type":message["name"],"args":message["args"],"result":message["result"]}});
                            if let Some(index) = calls.get(&call) {
                                steps[*index] = value;
                            } else {
                                calls.insert(call, steps.len());
                                steps.push(value);
                            }
                        }
                        _ => {}
                    }
                }
            }
            if !assistant.is_empty() {
                steps.push(json!({"type":"assistantMessage","message":{"text":assistant}}));
            }
            turns.push(json!({"type":"agentConversationTurn","turn":{"userMessage":{"text":user},"steps":steps}}));
            if id == run_id {
                break;
            }
        }
        Ok(json!(turns))
    }
    pub fn search(&self, query: &str, limit: usize) -> Result<Value, SdkError> {
        let terms = query
            .to_lowercase()
            .split_whitespace()
            .map(str::to_string)
            .collect::<Vec<_>>();
        if terms.is_empty() {
            return Ok(json!({"hits":[]}));
        }
        let mut hits = Vec::new();
        for agent in self.list("agents")? {
            let id = agent["agentId"].as_str().unwrap_or("");
            let messages = self.conversation(id)?;
            let text = messages
                .iter()
                .map(message_text)
                .collect::<Vec<_>>()
                .join("\n");
            let lowered = text.to_lowercase();
            if terms.iter().all(|term| lowered.contains(term)) {
                let snippet = text.chars().take(500).collect::<String>();
                hits.push(json!({"conversationId":id,"title":agent["name"],"source":"CONVERSATION_SEARCH_SOURCE_LOCAL","updatedAtMs":agent["lastModified"],"snippet":snippet}));
            }
        }
        let truncated = hits.len() > limit;
        hits.truncate(limit);
        Ok(json!({"hits":hits,"truncated":truncated}))
    }
    pub fn page(items: Vec<Value>, options: &Value) -> Result<Value, SdkError> {
        let limit = options
            .get("limit")
            .and_then(Value::as_u64)
            .unwrap_or(50)
            .clamp(1, 1000) as usize;
        let offset = options
            .get("cursor")
            .and_then(Value::as_str)
            .map(|s| {
                s.parse::<usize>()
                    .map_err(|_| SdkError::Configuration("Invalid pagination cursor".into()))
            })
            .transpose()?
            .unwrap_or(0);
        let next = (offset.saturating_add(limit) < items.len())
            .then(|| offset.saturating_add(limit).to_string());
        Ok(
            json!({"items":items.into_iter().skip(offset).take(limit).collect::<Vec<_>>(),"nextCursor":next}),
        )
    }
}
pub fn message_text(message: &Value) -> String {
    match message.pointer("/message/content") {
        Some(Value::String(text)) => text.clone(),
        Some(Value::Array(blocks)) => blocks
            .iter()
            .filter_map(|block| block["text"].as_str())
            .collect::<Vec<_>>()
            .join("\n"),
        _ => message
            .pointer("/message/text")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn progress_is_journaled_without_replacing_the_snapshot() {
        let root = std::env::temp_dir().join(format!("cursor-progress-{}", uuid::Uuid::new_v4()));
        let store = Store::new(root.clone());
        store
            .put(
                "runs",
                "run-progress",
                &json!({"id":"run-progress", "status":"running", "createdAt":1}),
            )
            .unwrap();
        let path = store.path("runs", "run-progress").unwrap();
        let before = std::fs::metadata(&path).unwrap();
        for offset in 0..100 {
            store.append("run-progress", &json!({"offset":offset, "sdkMessage":{"type":"assistant", "message":{"text":"incremental text"}}})).unwrap();
        }
        let after = std::fs::metadata(&path).unwrap();
        assert_eq!(before.modified().unwrap(), after.modified().unwrap());
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            assert_eq!(before.ino(), after.ino());
            assert_eq!(after.mode() & 0o777, 0o600);
        }
        store
            .append(
                "run-progress",
                &json!({"sdkMessage":{"usage":{"inputTokens":123}}}),
            )
            .unwrap();
        assert_eq!(
            store.get("runs", "run-progress").unwrap()["usage"]["inputTokens"],
            123
        );
        store
            .append("run-progress", &json!({"error":{"message":"interrupted"}}))
            .unwrap();
        assert_eq!(
            store.get("runs", "run-progress").unwrap()["status"],
            "error"
        );
        drop(store);
        let reloaded = Store::new(root.clone());
        assert_eq!(reloaded.events("run-progress").unwrap().len(), 102);
        assert_eq!(
            reloaded.get("runs", "run-progress").unwrap()["error"]["message"],
            "interrupted"
        );
        std::fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn journal_and_conversation_search_survive_a_store_reload() {
        let root = std::env::temp_dir().join(format!("cursor-store-{}", uuid::Uuid::new_v4()));
        let store = Store::new(root.clone());
        store.put("agents","agent-test",&json!({"id":"agent-test","agentId":"agent-test","name":"Example","lastModified":10})).unwrap();
        store
            .put(
                "runs",
                "run-test",
                &json!({"id":"run-test","agentId":"agent-test","status":"running","createdAt":1}),
            )
            .unwrap();
        store.append("run-test",&json!({"sdkMessage":{"type":"user","message":{"content":[{"type":"text","text":"unique orchid"}]}}})).unwrap();
        store
            .append(
                "run-test",
                &json!({"result":{"status":"FINISHED","result":{"result":"done"}}}),
            )
            .unwrap();
        drop(store);
        let store = Store::new(root.clone());
        assert_eq!(store.get("runs", "run-test").unwrap()["status"], "finished");
        assert_eq!(
            store.search("orchid", 10).unwrap()["hits"]
                .as_array()
                .unwrap()
                .len(),
            1
        );
        assert!(store.search("not-present", 10).unwrap()["hits"]
            .as_array()
            .unwrap()
            .is_empty());
        assert_eq!(store.events("run-test").unwrap().len(), 2);
        assert!(store.get("agents", "../escape").is_err());
        std::fs::remove_dir_all(root).unwrap();
    }
}
