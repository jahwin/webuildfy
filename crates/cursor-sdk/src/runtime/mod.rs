mod bridge;
mod session;

pub use bridge::BRIDGE_VERSION;
pub use session::{Client, RuntimeBackend};

pub type SetupProgress = std::sync::Arc<dyn Fn(&str, u64, Option<u64>) + Send + Sync>;

/// Version of our Rust implementation, separate from its upstream wire schema.
pub const RUST_SDK_VERSION: &str = env!("CARGO_PKG_VERSION");
pub const RUST_SCHEMA_VERSION: &str = "1.0.38";
