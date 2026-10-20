use crate::error::SdkError;
use serde_json::Value;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug)]
pub struct Workspace {
    pub primary: PathBuf,
    pub roots: Vec<PathBuf>,
}
impl Workspace {
    pub fn from_options(default: &Path, options: &Value) -> Result<Self, SdkError> {
        let mut paths = Vec::new();
        match options.pointer("/local/cwd") {
            Some(Value::String(path)) => paths.push(PathBuf::from(path)),
            Some(Value::Array(items)) => {
                for item in items {
                    paths.push(PathBuf::from(item.as_str().ok_or_else(|| {
                        SdkError::Configuration("local.cwd must contain paths".into())
                    })?));
                }
            }
            Some(value) if !value.is_null() => {
                return Err(SdkError::Configuration(
                    "local.cwd must be a path or path array".into(),
                ))
            }
            _ => {}
        }
        if paths.is_empty() {
            paths.push(default.to_path_buf());
        }
        if let Some(dirs) = options.pointer("/local/dirs") {
            for item in dirs
                .as_array()
                .ok_or_else(|| SdkError::Configuration("local.dirs must be an array".into()))?
            {
                paths.push(PathBuf::from(item.as_str().ok_or_else(|| {
                    SdkError::Configuration("local.dirs must contain paths".into())
                })?));
            }
        }
        let mut roots = Vec::new();
        for path in paths {
            if !path.is_dir() {
                return Err(SdkError::Configuration(format!(
                    "Workspace does not exist: {}",
                    path.display()
                )));
            }
            let path = path.canonicalize()?;
            if !roots.contains(&path) {
                roots.push(path);
            }
        }
        Ok(Self {
            primary: roots[0].clone(),
            roots,
        })
    }
    /// Roots describe the project; outside-command policy is enforced by the
    /// executor rather than by rejecting every external path here.
    pub fn resolve(&self, path: &str) -> Result<PathBuf, SdkError> {
        Ok(super::outside::materialize_path(&self.primary, path))
    }
    pub fn root_for(&self, path: &Path) -> Result<&Path, SdkError> {
        Ok(self
            .roots
            .iter()
            .find(|root| path.starts_with(root))
            .map(PathBuf::as_path)
            .unwrap_or(Path::new("/")))
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn multiple_roots_are_canonicalized_and_outside_paths_are_resolved() {
        let temp = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        let a = temp.join("a");
        let b = temp.join("b");
        std::fs::create_dir_all(&a).unwrap();
        std::fs::create_dir_all(&b).unwrap();
        let workspace =
            Workspace::from_options(&a, &json!({"local":{"cwd":a,"dirs":[b,a]}})).unwrap();
        assert_eq!(workspace.roots.len(), 2);
        assert!(workspace
            .resolve(&b.join("new.txt").to_string_lossy())
            .is_ok());
        assert!(workspace.resolve("../../escape.txt").unwrap().is_absolute());
        assert_eq!(
            workspace.root_for(Path::new("/outside/file")).unwrap(),
            Path::new("/")
        );
        std::fs::remove_dir_all(temp).unwrap();
    }
}
