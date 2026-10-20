use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::error::SdkError;

#[derive(Clone, Default)]
pub struct CheckpointState {
    pub conversation_id: String,
    pub conversation_state: Vec<u8>,
    pub blob_store: HashMap<Vec<u8>, Vec<u8>>,
}

#[derive(Serialize, Deserialize)]
struct StoredCheckpoint {
    version: u32,
    conversation_id: String,
    conversation_state: Vec<u8>,
    blobs: Vec<(Vec<u8>, Vec<u8>)>,
}

pub struct CheckpointStore {
    pub(crate) directory: Option<PathBuf>,
    by_agent: Mutex<HashMap<String, CheckpointState>>,
}

fn default_state_dir() -> Option<PathBuf> {
    std::env::var_os("HOME").map(|home| {
        let home = PathBuf::from(home);
        if cfg!(target_os = "macos") {
            home.join("Library/Application Support/com.webuildfy.macos/cursor-sdk")
        } else {
            home.join(".local/state/webuildfy/cursor-sdk")
        }
    })
}

impl CheckpointStore {
    pub fn for_workspace(workspace: &Path) -> Arc<Self> {
        let base = std::env::var_os("CURSOR_SDK_STATE_DIR")
            .map(PathBuf::from)
            .or_else(default_state_dir);
        let canonical = workspace
            .canonicalize()
            .unwrap_or_else(|_| workspace.to_path_buf());
        let key = hex::encode(Sha256::digest(canonical.as_os_str().as_encoded_bytes()));
        Self::at_directory(base.map(|base| base.join(key)))
    }

    fn at_directory(directory: Option<PathBuf>) -> Arc<Self> {
        Arc::new(Self {
            directory,
            by_agent: Mutex::new(HashMap::new()),
        })
    }

    fn path(&self, agent_id: &str) -> Result<Option<PathBuf>, SdkError> {
        if agent_id.is_empty()
            || !agent_id
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_')
        {
            return Err(SdkError::Configuration("Invalid agent id.".into()));
        }
        Ok(self
            .directory
            .as_ref()
            .map(|dir| dir.join(format!("{agent_id}.json"))))
    }

    pub fn get(&self, agent_id: &str) -> Result<Option<CheckpointState>, SdkError> {
        if let Some(state) = self
            .by_agent
            .lock()
            .expect("checkpoints")
            .get(agent_id)
            .cloned()
        {
            return Ok(Some(state));
        }
        let Some(path) = self.path(agent_id)? else {
            return Ok(None);
        };
        let bytes = match std::fs::read(path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(error.into()),
        };
        let stored: StoredCheckpoint = serde_json::from_slice(&bytes)?;
        if stored.version != 1 {
            return Err(SdkError::Configuration(
                "Unsupported conversation checkpoint version.".into(),
            ));
        }
        let state = CheckpointState {
            conversation_id: stored.conversation_id,
            conversation_state: stored.conversation_state,
            blob_store: stored.blobs.into_iter().collect(),
        };
        self.by_agent
            .lock()
            .expect("checkpoints")
            .insert(agent_id.to_string(), state.clone());
        Ok(Some(state))
    }

    pub fn save(&self, agent_id: &str, state: CheckpointState) -> Result<(), SdkError> {
        if let Some(path) = self.path(agent_id)? {
            let directory = path.parent().expect("checkpoint directory");
            std::fs::create_dir_all(directory)?;
            let temporary = directory.join(format!(".{}.tmp", uuid::Uuid::new_v4()));
            let stored = StoredCheckpoint {
                version: 1,
                conversation_id: state.conversation_id.clone(),
                conversation_state: state.conversation_state.clone(),
                blobs: state
                    .blob_store
                    .iter()
                    .map(|(k, v)| (k.clone(), v.clone()))
                    .collect(),
            };
            let mut options = std::fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            let write_result = (|| -> Result<(), SdkError> {
                let file = options.open(&temporary)?;
                // Blobs serialize as JSON byte arrays: without buffering every
                // number is its own write syscall and a checkpoint takes ~1s.
                let mut writer = std::io::BufWriter::with_capacity(256 * 1024, file);
                serde_json::to_writer(&mut writer, &stored)?;
                use std::io::Write;
                writer.flush()?;
                writer
                    .into_inner()
                    .map_err(|error| std::io::Error::other(error.to_string()))?
                    .sync_all()?;
                std::fs::rename(&temporary, &path)?;
                Ok(())
            })();
            if write_result.is_err() {
                let _ = std::fs::remove_file(&temporary);
            }
            write_result?;
        }
        self.by_agent
            .lock()
            .expect("checkpoints")
            .insert(agent_id.to_string(), state);
        Ok(())
    }

    pub fn reload(&self, agent_id: &str) -> Result<(), SdkError> {
        self.by_agent.lock().expect("checkpoints").remove(agent_id);
        self.get(agent_id)?;
        Ok(())
    }

    pub fn clear(&self, agent_id: &str) {
        self.by_agent.lock().expect("checkpoints").remove(agent_id);
        if let Ok(Some(path)) = self.path(agent_id) {
            let _ = std::fs::remove_file(path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn restores_state_and_blobs_after_relaunch_without_credentials() {
        let root = std::env::temp_dir().join(format!("cursor-checkpoint-{}", uuid::Uuid::new_v4()));
        let store = CheckpointStore::at_directory(Some(root.clone()));
        let state = CheckpointState {
            conversation_id: "conversation".into(),
            conversation_state: vec![1, 2],
            blob_store: [(vec![3], vec![4, 5])].into_iter().collect(),
        };
        store.save("agent-test", state).unwrap();
        drop(store);
        let store = CheckpointStore::at_directory(Some(root.clone()));
        let restored = store.get("agent-test").unwrap().unwrap();
        assert_eq!(restored.conversation_state, vec![1, 2]);
        assert_eq!(restored.blob_store[&vec![3]], vec![4, 5]);
        assert!(store.get("../bad").is_err());
        store.clear("agent-test");
        assert!(store.get("agent-test").unwrap().is_none());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn default_state_dir_nests_under_webuildfy_support() {
        let path = default_state_dir().expect("HOME");
        let text = path.to_string_lossy();
        assert!(
            text.contains("com.webuildfy.macos/cursor-sdk")
                || text.contains("webuildfy/cursor-sdk"),
            "{text}"
        );
        assert!(!text.contains("cursor-sdk-rust"));
    }
}
