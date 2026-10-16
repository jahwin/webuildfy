use std::path::PathBuf;

const APP_SUPPORT_DIR: &str = "com.webuildfy.macos";
const DATABASE_FILE: &str = "webuildfy.db";

/// `~/Library/Application Support/com.webuildfy.macos/webuildfy.db`
pub fn default_database_path() -> PathBuf {
    dirs::data_dir()
        .unwrap_or_else(|| PathBuf::from("."))
        .join(APP_SUPPORT_DIR)
        .join(DATABASE_FILE)
}
