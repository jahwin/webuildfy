//! Opt-in local measurements; no credentials or inference calls.
use std::time::Instant;

use serde_json::json;

#[test]
#[ignore = "local performance measurement; run with --ignored --nocapture"]
fn benchmark_context_and_event_recording() {
    let root = std::env::temp_dir().join(format!("cursor-benchmark-{}", uuid::Uuid::new_v4()));
    let workspace = root.join("workspace");
    std::fs::create_dir_all(&workspace).unwrap();
    for package in 0..20 {
        let dir = workspace.join(format!("crates/package-{package}"));
        std::fs::create_dir_all(dir.join("src")).unwrap();
        std::fs::write(dir.join("Cargo.toml"), "[package]\nname = 'fixture'\n").unwrap();
        for file in 0..50 {
            std::fs::write(dir.join(format!("src/file-{file}.rs")), "fn fixture() {}\n").unwrap();
        }
    }
    std::fs::write(workspace.join("AGENTS.md"), "Use the existing modules.").unwrap();
    let status = std::process::Command::new("git")
        .args(["init", "-q"])
        .current_dir(&workspace)
        .status()
        .unwrap();
    assert!(status.success());
    let roots = vec![workspace.clone()];
    let source = super::context::ContextSource {
        roots: &roots,
        primary: &workspace,
        terminals: None,
        project: None,
    };
    // Warm filesystem caches before measuring repeated uncached construction.
    std::hint::black_box(super::context::request_context_json(source));
    let started = Instant::now();
    for _ in 0..10 {
        std::hint::black_box(super::context::request_context_json(source));
    }
    let context_ms = started.elapsed().as_secs_f64() * 100.0;
    let encoded = super::context::encode_request_context(source).unwrap();
    let started = Instant::now();
    for _ in 0..100 {
        std::hint::black_box(super::context::encode_request_context(source).unwrap());
    }
    let cached_us = started.elapsed().as_secs_f64() * 10_000.0;

    let store = super::store::Store::new(root.join("catalog"));
    store
        .put(
            "runs",
            "run-benchmark",
            &json!({"id":"run-benchmark", "status":"running", "createdAt":1}),
        )
        .unwrap();
    let event = json!({"sdkMessage":{"type":"assistant", "message":{"text":"streaming response"}}});
    let started = Instant::now();
    for _ in 0..1000 {
        store.append("run-benchmark", &event).unwrap();
    }
    let events_ms = started.elapsed().as_secs_f64() * 1000.0;
    assert_eq!(store.events("run-benchmark").unwrap().len(), 1000);
    eprintln!("context_mean_ms={context_ms:.3} cached_context_mean_us={cached_us:.3} context_bytes={} events_1000_ms={events_ms:.3}", encoded.len());
    std::fs::remove_dir_all(root).unwrap();
}
