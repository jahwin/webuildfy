use std::path::PathBuf;
use webuildfy_codex_sdk::{CodexAgent, CodexConfig, Event};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let agent = CodexAgent::new(CodexConfig::default()).await?;
    let outcome = async {
        let status = agent.auth_status(true).await?;
        if !status.authenticated {
            let mut events = agent.account_events();
            let login = agent.login_with_chatgpt(false).await?;
            println!(
                "Open this URL to sign in: {}",
                login.auth_url.unwrap_or_default()
            );
            tokio::time::timeout(std::time::Duration::from_secs(600), async {
                loop {
                    let event = events
                        .recv()
                        .await
                        .map_err(|_| webuildfy_codex_sdk::Error::Disconnected)?;
                    if event["method"] == "account/login/completed"
                        && event["params"]["loginId"] == login.login_id
                    {
                        return if event["params"]["success"] == true {
                            Ok(())
                        } else {
                            Err(webuildfy_codex_sdk::Error::AuthenticationFailed(
                                event["params"]["error"]
                                    .as_str()
                                    .unwrap_or("Sign-in failed")
                                    .into(),
                            ))
                        };
                    }
                }
            })
            .await
            .map_err(|_| webuildfy_codex_sdk::Error::Timeout("sign-in".into()))??;
        }
        let workspace = std::env::args()
            .nth(1)
            .map(PathBuf::from)
            .unwrap_or(std::env::current_dir()?);
        let prompt = std::env::args()
            .nth(2)
            .unwrap_or("Describe this project without changing any files.".into());
        let session = agent.create_session(&workspace, &[]).await?;
        println!("Session: {}", session.id());
        let mut stream = session.run_stream(&prompt, &[]).await?;
        while let Some(event) = stream.recv().await {
            match event {
                Event::AssistantDelta { text, .. } => print!("{text}"),
                Event::ApprovalRequested(request) => {
                    // This sample is noninteractive and never grants permissions.
                    match request.method.as_str() {
                        "item/commandExecution/requestApproval"
                        | "item/fileChange/requestApproval" => {
                            agent
                                .respond(&request, serde_json::json!({"decision":"decline"}))
                                .await?
                        }
                        "item/permissions/requestApproval" => {
                            agent
                                .respond(
                                    &request,
                                    serde_json::json!({"permissions":{},"scope":"turn"}),
                                )
                                .await?
                        }
                        _ => agent.reject_request(&request).await?,
                    }
                }
                Event::Failed(error) => return Err(Box::<dyn std::error::Error>::from(error)),
                Event::Cancelled => {
                    return Err(Box::<dyn std::error::Error>::from(
                        webuildfy_codex_sdk::Error::Cancelled,
                    ))
                }
                _ => {}
            }
        }
        println!();
        Ok::<_, Box<dyn std::error::Error>>(())
    }
    .await;
    agent.shutdown().await;
    outcome
}
