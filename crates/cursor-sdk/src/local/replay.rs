//! Validate transport sequence numbers before exposing replayed messages.
use crate::error::SdkError;
use sha2::{Digest, Sha256};
#[derive(Default)]
pub struct Replay {
    hashes: Vec<[u8; 32]>,
}
impl Replay {
    pub fn accept(&mut self, sequence: u64, data: &[u8]) -> Result<bool, SdkError> {
        let hash: [u8; 32] = Sha256::digest(data).into();
        if sequence > self.hashes.len() as u64 {
            return Err(SdkError::Transport(format!(
                "Cursor replay sequence gap: expected {}, received {sequence}",
                self.hashes.len()
            )));
        }
        if let Some(expected) = self.hashes.get(sequence as usize) {
            if expected != &hash {
                return Err(SdkError::Transport("Cursor replay changed an acknowledged message; refusing repeated tool execution".into()));
            }
            return Ok(false);
        }
        self.hashes.push(hash);
        Ok(true)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn replays_once_and_rejects_gaps_or_conflicts() {
        let mut r = Replay::default();
        assert!(r.accept(0, b"tool").unwrap());
        assert!(r.accept(1, b"text").unwrap());
        assert!(!r.accept(0, b"tool").unwrap());
        assert!(!r.accept(1, b"text").unwrap());
        assert!(r.accept(2, b"new").unwrap());
        assert!(r.accept(4, b"gap").is_err());
        assert!(r.accept(0, b"different").is_err());
    }
}
