mod bridge;
mod session;

pub use bridge::BRIDGE_VERSION;
pub use session::{Client, RuntimeBackend};

pub type SetupProgress = std::sync::Arc<dyn Fn(&str, u64, Option<u64>) + Send + Sync>;
