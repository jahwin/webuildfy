//! Shared WeBuildfy project export manifest (compatible with Electron and macOS).

pub const FORMAT_VERSION: i64 = 1;
pub const MANIFEST_FILENAME: &str = "manifest.json";

#[derive(Debug, Clone, serde::Deserialize, serde::Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ProjectExportManifest {
    pub format_version: i64,
    pub exported_at: Option<String>,
    pub app: Option<String>,
    pub spaces: Option<Vec<ExportedSpace>>,
    pub projects: Vec<ExportedProject>,
}

#[derive(Debug, Clone, serde::Deserialize, serde::Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ExportedSpace {
    pub export_key: String,
    pub name: String,
    pub image_file: Option<String>,
}

#[derive(Debug, Clone, serde::Deserialize, serde::Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ExportedProject {
    pub export_key: String,
    pub name: String,
    pub folders: Vec<ExportedFolder>,
}

#[derive(Debug, Clone, serde::Deserialize, serde::Serialize, PartialEq, Eq)]
pub struct ExportedFolder {
    pub name: String,
    pub path: String,
}

#[derive(Debug, thiserror::Error)]
pub enum ProjectExportError {
    #[error("{0}")]
    Invalid(String),
}

pub fn parse_manifest_json(raw: &str) -> Result<ProjectExportManifest, ProjectExportError> {
    let manifest: ProjectExportManifest = serde_json::from_str(raw)
        .map_err(|error| ProjectExportError::Invalid(error.to_string()))?;
    validate_manifest(&manifest)?;
    Ok(manifest)
}

pub fn validate_manifest(manifest: &ProjectExportManifest) -> Result<(), ProjectExportError> {
    if manifest.format_version != FORMAT_VERSION {
        return Err(ProjectExportError::Invalid(format!(
            "unsupported export version {}",
            manifest.format_version
        )));
    }
    if manifest.projects.is_empty() {
        return Err(ProjectExportError::Invalid(
            "export contains no projects".into(),
        ));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_minimal_manifest() {
        let raw = r#"{
            "formatVersion": 1,
            "exportedAt": "2026-01-01T00:00:00Z",
            "app": "webuildfy-electron",
            "projects": [{
                "exportKey": "project-1",
                "name": "Demo",
                "folders": [{ "name": "Demo", "path": "/tmp/demo" }]
            }]
        }"#;
        let manifest = parse_manifest_json(raw).expect("parse");
        assert_eq!(manifest.projects.len(), 1);
    }
}
