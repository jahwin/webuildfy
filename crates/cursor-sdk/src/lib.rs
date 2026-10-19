//! Pure Rust Cursor SDK: local agent runtime (api2 RunSSE) and cloud REST helpers.

pub mod agent;
pub mod cloud;
pub mod connect;
pub mod cursor;
pub mod error;
pub mod local;
pub mod options;
pub mod run;
pub mod runtime;

pub use agent::{Agent, AgentHandle};
pub use cloud::{CloudAgentHandle, CloudApiClient, CloudEventStream, CloudRunHandle};
pub use connect::{frame_message, read_frame, StreamFrame};
pub use cursor::Cursor;
pub use error::{CursorAgentError, SdkError};
pub use options::{ImageDimension, SdkImage, SdkMedia, UserMessage};
pub use run::{RunHandle, RunStream};
pub use runtime::{Client, SetupProgress};
