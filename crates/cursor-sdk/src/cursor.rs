use crate::cloud::{CloudApiClient, ListResult, ModelListItem, V1GitHubRepository, V1MeResponse};
use crate::error::SdkError;

pub struct Cursor;

impl Cursor {
    pub fn me(api_key: &str) -> Result<V1MeResponse, SdkError> {
        CloudApiClient::new(api_key, None).me()
    }

    pub fn list_models(api_key: &str) -> Result<ListResult<ModelListItem>, SdkError> {
        CloudApiClient::new(api_key, None).list_models()
    }

    pub fn list_repositories(api_key: &str) -> Result<ListResult<V1GitHubRepository>, SdkError> {
        CloudApiClient::new(api_key, None).list_repositories()
    }
}
