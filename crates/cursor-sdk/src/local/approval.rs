use crate::error::SdkError;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;

#[derive(Default)]
pub struct Approvals {
    pending: Mutex<HashMap<String, (Value, Option<Value>)>>,
    changed: Condvar,
}
impl Approvals {
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }
    pub fn request(
        &self,
        run: &str,
        kind: &str,
        payload: Value,
        cancel: &AtomicBool,
        emit: &mut dyn FnMut(Value) -> Result<(), SdkError>,
    ) -> Result<Value, SdkError> {
        let id = uuid::Uuid::new_v4().to_string();
        let request = json!({"id":id,"runId":run,"kind":kind,"payload":payload});
        self.pending
            .lock()
            .expect("approvals")
            .insert(id.clone(), (request.clone(), None));
        let result = (|| {
            emit(json!({"interaction":request}))?;
            let mut pending = self.pending.lock().expect("approvals");
            loop {
                if cancel.load(Ordering::Relaxed) {
                    return Err(SdkError::Agent("Approval request cancelled".into()));
                }
                if let Some((_, response)) = pending.get_mut(&id) {
                    if let Some(response) = response.take() {
                        return Ok(response);
                    }
                }
                pending = self
                    .changed
                    .wait_timeout(pending, Duration::from_millis(100))
                    .expect("approval wait")
                    .0;
            }
        })();
        self.pending.lock().expect("approvals").remove(&id);
        result
    }
    pub fn list(&self, run: Option<&str>) -> Value {
        json!(self
            .pending
            .lock()
            .expect("approvals")
            .values()
            .filter(|(v, _)| run.is_none_or(|r| v["runId"] == r))
            .map(|(v, _)| v.clone())
            .collect::<Vec<_>>())
    }
    pub fn respond(&self, id: &str, response: Value) -> Result<(), SdkError> {
        let mut pending = self.pending.lock().expect("approvals");
        let entry = pending
            .get_mut(id)
            .ok_or_else(|| SdkError::Agent("Approval request is no longer pending".into()))?;
        if entry.1.is_some() {
            return Err(SdkError::Agent("Approval request already answered".into()));
        }
        if entry.0["kind"] == "interaction" {
            response_for(&entry.0["payload"], &response)?;
        } else if !response["approved"].is_boolean() {
            return Err(SdkError::Configuration(
                "Tool approval requires approved=true or false".into(),
            ));
        }
        entry.1 = Some(response);
        self.changed.notify_all();
        Ok(())
    }
}

pub fn response_for(query: &Value, decision: &Value) -> Result<Value, SdkError> {
    let mut response = json!({"id":query["id"].as_u64().unwrap_or(0)});
    let (key, _) = query
        .as_object()
        .ok_or_else(|| SdkError::Configuration("Invalid interaction query".into()))?
        .iter()
        .find(|(key, _)| key.as_str() != "id")
        .ok_or_else(|| SdkError::Configuration("Interaction has no query".into()))?;
    let field = match key.as_str() {
        "webSearchRequestQuery" => "webSearchRequestResponse",
        "askQuestionInteractionQuery" => "askQuestionInteractionResponse",
        "switchModeRequestQuery" => "switchModeRequestResponse",
        "createPlanRequestQuery" => "createPlanRequestResponse",
        "setupVmEnvironmentArgs" => "setupVmEnvironmentResult",
        "webFetchRequestQuery" => "webFetchRequestResponse",
        "prManagementRequestQuery" => "prManagementResult",
        "mcpAuthRequestQuery" => "mcpAuthRequestResponse",
        "generateImageRequestQuery" => "generateImageRequestResponse",
        "replaceEnvArgs" => "replaceEnvResult",
        "connectScmRequestQuery" => "connectScmRequestResponse",
        _ => {
            return Err(SdkError::Configuration(format!(
                "Unsupported interaction {key}"
            )))
        }
    };
    if let Some(raw) = decision.get("response") {
        response[field] = raw.clone();
    } else {
        let approved = decision["approved"].as_bool().unwrap_or(false);
        let reason = decision["reason"]
            .as_str()
            .unwrap_or("Declined by the user");
        response[field] = match key.as_str() {
            "askQuestionInteractionQuery" => {
                if approved {
                    json!({"result":{"success":{"answers":decision.get("answers").cloned().unwrap_or_else(||json!([]))}}})
                } else {
                    json!({"result":{"rejected":{"reason":reason}}})
                }
            }
            "createPlanRequestQuery" => {
                if approved {
                    json!({"result":{"success":{}}})
                } else {
                    json!({"result":{"error":{"error":reason}}})
                }
            }
            "prManagementRequestQuery" => {
                json!({"rejected":{"reason":"Local host cannot execute PR operations; supply an explicit integration result"}})
            }
            "replaceEnvArgs" => {
                json!({"failure":{"errorMessage":"Replacing cloud environments is unavailable in a local runtime"}})
            }
            "setupVmEnvironmentArgs" => {
                return Err(SdkError::Configuration(
                    "VM setup requires a host integration and an explicit response".into(),
                ))
            }
            "generateImageRequestQuery" if approved => {
                json!({"approved":{"description":decision["description"].as_str().unwrap_or("")}})
            }
            _ => {
                if approved {
                    json!({"approved":{}})
                } else {
                    json!({"rejected":{"reason":reason}})
                }
            }
        };
    }
    super::wire::encode("InteractionResponse", &response)?;
    Ok(response)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn requests_wait_for_an_explicit_answer_and_can_be_cancelled() {
        let broker = Approvals::new();
        let child = Arc::clone(&broker);
        let cancel = Arc::new(AtomicBool::new(false));
        let stop = Arc::clone(&cancel);
        let (tx, rx) = std::sync::mpsc::channel();
        let worker = std::thread::spawn(move || {
            child.request(
                "run-test",
                "tool",
                json!({"command":"test"}),
                &stop,
                &mut |v| {
                    tx.send(v).unwrap();
                    Ok(())
                },
            )
        });
        let event = rx.recv().unwrap();
        let id = event["interaction"]["id"].as_str().unwrap();
        assert!(!worker.is_finished());
        broker.respond(id, json!({"approved":false})).unwrap();
        assert_eq!(worker.join().unwrap().unwrap()["approved"], false);
        assert!(broker.respond(id, json!({})).is_err());
    }
    #[test]
    fn cancellation_removes_a_pending_request_without_an_implicit_answer() {
        let broker = Approvals::new();
        let worker_broker = Arc::clone(&broker);
        let cancel = Arc::new(AtomicBool::new(false));
        let worker_cancel = Arc::clone(&cancel);
        let (tx, rx) = std::sync::mpsc::channel();
        let worker = std::thread::spawn(move || {
            worker_broker.request(
                "cancel-run",
                "tool",
                json!({}),
                &worker_cancel,
                &mut |event| {
                    tx.send(event).unwrap();
                    Ok(())
                },
            )
        });
        let request = rx.recv().unwrap();
        cancel.store(true, Ordering::Relaxed);
        assert!(worker.join().unwrap().is_err());
        assert!(broker.list(None).as_array().unwrap().is_empty());
        assert!(broker
            .respond(
                request["interaction"]["id"].as_str().unwrap(),
                json!({"approved":true})
            )
            .is_err());
    }
    #[test]
    fn every_known_interaction_has_a_valid_decline_or_explicit_host_error() {
        for field in [
            "webSearchRequestQuery",
            "askQuestionInteractionQuery",
            "switchModeRequestQuery",
            "createPlanRequestQuery",
            "webFetchRequestQuery",
            "prManagementRequestQuery",
            "mcpAuthRequestQuery",
            "generateImageRequestQuery",
            "replaceEnvArgs",
            "connectScmRequestQuery",
        ] {
            let mut query = json!({"id":1});
            query[field] = json!({});
            response_for(&query, &json!({"approved":false})).unwrap();
        }
    }
}
