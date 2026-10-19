mod session;

pub use session::Client;

pub type SetupProgress = std::sync::Arc<dyn Fn(&str, u64, Option<u64>) + Send + Sync>;
