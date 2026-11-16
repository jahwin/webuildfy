//! Exercise the exact stdio requests used by the GPUI Actions panel, without a UI.
#![cfg(unix)]
use serde_json::{json, Value};
use std::{
    io::{BufRead, BufReader, Write},
    path::PathBuf,
    process::{Child, ChildStdin, Command, Stdio},
    sync::mpsc::{self, Receiver},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

struct Host {
    child: Child,
    input: Option<ChildStdin>,
    messages: Receiver<Value>,
    root: PathBuf,
    context: Value,
    sequence: usize,
}
impl Host {
    fn new() -> Self {
        let root = std::env::temp_dir().join(format!(
            "webuildfy-actions-contract-{}-{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(root.join("member")).unwrap();
        let database = webuildfy_db::bootstrap(root.join("test.sqlite")).unwrap();
        let conn = webuildfy_db::connect(&database).unwrap();
        conn.execute(
            "INSERT INTO projects(id,name,path) VALUES (1,'Actions test',?1)",
            [root.to_str().unwrap()],
        )
        .unwrap();
        drop(conn);
        let mut child = Command::new(env!("CARGO_BIN_EXE_webuildfy-actions"))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let input = child.stdin.take().unwrap();
        let output = child.stdout.take().unwrap();
        let (sender, messages) = mpsc::channel();
        std::thread::spawn(move || {
            for line in BufReader::new(output).lines().map_while(Result::ok) {
                if let Ok(value) = serde_json::from_str(&line) {
                    if sender.send(value).is_err() {
                        break;
                    }
                }
            }
        });
        let mut host = Self {
            child,
            input: Some(input),
            messages,
            context: json!({"path":root,"isWorkspace":false,"workspaceFolders":[root]}),
            root,
            sequence: 0,
        };
        assert_eq!(
            host.messages.recv_timeout(Duration::from_secs(5)).unwrap()["kind"],
            "ready"
        );
        host.request("configure", json!({"databasePath":database}));
        host
    }
    fn request(&mut self, cmd: &str, mut fields: Value) -> Value {
        self.sequence += 1;
        let id = self.sequence.to_string();
        fields["cmd"] = json!(cmd);
        fields["id"] = json!(id);
        let fields_object = fields.as_object_mut().unwrap();
        fields_object.entry("projectId").or_insert(json!(1));
        fields_object
            .entry("project")
            .or_insert(self.context.clone());
        let input = self.input.as_mut().unwrap();
        writeln!(input, "{fields}").unwrap();
        input.flush().unwrap();
        loop {
            let message = self
                .messages
                .recv_timeout(Duration::from_secs(10))
                .expect("actions host reply");
            if message["kind"] == "reply" && message["id"] == id {
                assert_eq!(message["ok"], true, "{message}");
                return message["data"].clone();
            }
        }
    }
    fn create(&mut self, name: &str, command: &str, long: bool) -> i64 {
        self.request(
            "create",
            json!({"payload":{"projectId":1,"name":name,"command":command,"isLongRunning":long}}),
        )["action"]["id"]
            .as_i64()
            .unwrap()
    }
    fn completed_logs(&mut self, id: i64, contains: &str) -> String {
        let deadline = Instant::now() + Duration::from_secs(8);
        loop {
            let data = self.request("getLogs", json!({"actionId":id}));
            let logs = data["output"].as_str().unwrap();
            if data["isRunning"] == false && logs.contains(contains) {
                return logs.into();
            }
            assert!(
                Instant::now() < deadline,
                "Expected {contains:?} in completed logs: {data}"
            );
            std::thread::sleep(Duration::from_millis(30));
        }
    }
    fn running_logs(&mut self, id: i64, contains: &str) {
        let deadline = Instant::now() + Duration::from_secs(8);
        loop {
            let data = self.request("getLogs", json!({"actionId":id}));
            if data["isRunning"] == true && data["output"].as_str().unwrap().contains(contains) {
                return;
            }
            assert!(
                Instant::now() < deadline,
                "Expected live output {contains:?}: {data}"
            );
            std::thread::sleep(Duration::from_millis(30));
        }
    }
}
impl Drop for Host {
    fn drop(&mut self) {
        if let Some(input) = &mut self.input {
            for project in [1, 2] {
                let _ = writeln!(
                    input,
                    "{}",
                    json!({"id":"cleanup","cmd":"stopAll","projectId":project})
                );
            }
            let _ = input.flush();
        }
        self.input.take();
        let deadline = Instant::now() + Duration::from_secs(3);
        while Instant::now() < deadline && self.child.try_wait().ok().flatten().is_none() {
            std::thread::sleep(Duration::from_millis(20));
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = std::fs::remove_dir_all(&self.root);
    }
}

#[test]
fn desktop_crud_run_stop_logs_hooks_and_workspace_folder_contract() {
    let mut host = Host::new();
    let id = host.create(
        "Print Unicode",
        "printf 'FIRST ✓\\n'; sleep 0.3; printf 'LAST 🚀\\n'",
        false,
    );
    assert_eq!(
        host.request("list", json!({}))["actions"][0]["name"],
        "Print Unicode"
    );
    host.request("run", json!({"actionId":id}));
    let logs = host.completed_logs(id, "LAST 🚀");
    assert!(logs.contains("FIRST ✓"));
    host.request("update",json!({"payload":{"id":id,"name":"Updated action","command":"printf 'FAILED ✓\\n' >&2; exit 7","previewUrl":"","runOnStartup":false,"runOnClose":false,"isLongRunning":false}}));
    host.request("run", json!({"actionId":id}));
    let logs = host.completed_logs(id, "FAILED ✓");
    assert!(logs.contains("code 7"), "{logs}");

    let long = host.create(
        "Dev process",
        "printf 'SERVER START\\n'; while :; do sleep 1; done",
        true,
    );
    host.request("run", json!({"actionId":long}));
    assert_eq!(
        host.request("getLogs", json!({"actionId":long}))["isRunning"],
        true
    );
    host.request("stop", json!({"actionId":long}));
    assert_eq!(
        host.request("getLogs", json!({"actionId":long}))["isRunning"],
        false
    );

    let startup = host.request("create",json!({"payload":{"projectId":1,"name":"On open","command":"printf 'OPEN HOOK\\n'","runOnStartup":true,"isLongRunning":false}}))["action"]["id"].as_i64().unwrap();
    let close = host.request("create",json!({"payload":{"projectId":1,"name":"On close","command":"printf 'CLOSE HOOK\\n'","runOnClose":true,"isLongRunning":false}}))["action"]["id"].as_i64().unwrap();
    host.request("runStartup", json!({}));
    host.completed_logs(startup, "OPEN HOOK");
    assert_eq!(host.request("runClose", json!({}))["failedCount"], 0);
    host.completed_logs(close, "CLOSE HOOK");

    host.context = json!({"path":host.root,"isWorkspace":true,"workspaceFolders":[host.root,host.root.join("member")]});
    let member = host.request("create",json!({"payload":{"projectId":1,"name":"Member command","command":"pwd","workingDirectory":host.root.join("member"),"isLongRunning":false}}))["action"]["id"].as_i64().unwrap();
    host.request("run", json!({"actionId":member}));
    host.completed_logs(member, "/member");
    for id in [id, long, startup, close, member] {
        host.request("delete", json!({"actionId":id}));
    }
    assert_eq!(
        host.request("list", json!({}))["actions"]
            .as_array()
            .unwrap()
            .len(),
        0
    );
}

#[test]
fn reopening_the_same_project_runs_open_hooks_each_time_without_stopping_other_projects() {
    let mut host = Host::new();
    let other = host.root.join("other");
    std::fs::create_dir_all(&other).unwrap();
    let conn = webuildfy_db::connect(host.root.join("test.sqlite")).unwrap();
    conn.execute(
        "INSERT INTO projects(id,name,path) VALUES (2,'Other project',?1)",
        [other.to_str().unwrap()],
    )
    .unwrap();
    drop(conn);
    let context = json!({"path":other,"isWorkspace":false,"workspaceFolders":[other]});
    let background = host.request("create",json!({"projectId":2,"project":context,"payload":{"projectId":2,"name":"Other dev server","command":"while :; do sleep 1; done","isLongRunning":true}}))["action"]["id"].as_i64().unwrap();
    host.request(
        "run",
        json!({"projectId":2,"project":context,"actionId":background}),
    );
    let open = host.request("create",json!({"payload":{"projectId":1,"name":"Each open","command":"printf 'OPEN\\n' | tee -a open-count","runOnStartup":true,"isLongRunning":false}}))["action"]["id"].as_i64().unwrap();
    host.request("create",json!({"payload":{"projectId":1,"name":"Each close","command":"printf 'CLOSE\\n' >> close-count","runOnClose":true,"isLongRunning":false}}));
    for count in 1..=3 {
        assert_eq!(host.request("runStartup", json!({}))["failedCount"], 0);
        host.completed_logs(open, "OPEN");
        assert_eq!(host.request("runClose", json!({}))["failedCount"], 0);
        host.request("stopAll", json!({}));
        assert_eq!(
            host.request("getLogs", json!({"projectId":2,"actionId":background}))["isRunning"],
            true
        );
        assert_eq!(
            std::fs::read_to_string(host.root.join("open-count"))
                .unwrap()
                .lines()
                .count(),
            count
        );
        assert_eq!(
            std::fs::read_to_string(host.root.join("close-count"))
                .unwrap()
                .lines()
                .count(),
            count
        );
    }
}

#[test]
fn all_close_hooks_finish_before_remaining_actions_stop_even_when_a_hook_fails_or_is_already_running(
) {
    let mut host = Host::new();
    let background = host.request("create",json!({"payload":{"projectId":1,"name":"Background service","command":"echo $$ > background.pid; printf 'BACKGROUND_READY\\n'; while :; do sleep 1; done","runOnStartup":true,"isLongRunning":true}}))["action"]["id"].as_i64().unwrap();
    let failed = host.request("create",json!({"payload":{"projectId":1,"name":"Failing close hook","command":"printf 'EXPECTED_FAILURE\\n'; exit 7","runOnClose":true,"isLongRunning":false}}))["action"]["id"].as_i64().unwrap();
    let both = host.request("create",json!({"payload":{"projectId":1,"name":"Open and close hook","command":"if [ -e closing ]; then printf 'CLOSE_RUN\\n'; else printf 'OPEN_RUN\\n'; while :; do sleep 1; done; fi","runOnStartup":true,"runOnClose":true,"isLongRunning":true}}))["action"]["id"].as_i64().unwrap();
    let last = host.request("create",json!({"payload":{"projectId":1,"name":"Last close hook","command":"kill -0 \"$(cat background.pid)\" && printf 'LATE_CLOSE\\n' | tee -a close-order","runOnClose":true,"isLongRunning":false}}))["action"]["id"].as_i64().unwrap();
    assert_eq!(host.request("runStartup", json!({}))["failedCount"], 0);
    host.running_logs(background, "BACKGROUND_READY");
    host.running_logs(both, "OPEN_RUN");
    std::fs::write(host.root.join("closing"), b"close").unwrap();
    let result = host.request("runClose", json!({}));
    assert_eq!(result["failedCount"], 1);
    let rows = result["results"].as_array().unwrap();
    assert_eq!(rows.len(), 3);
    assert_eq!(rows[0]["actionId"], failed);
    assert_eq!(rows[0]["success"], false);
    assert_eq!(rows[1]["actionId"], both);
    assert_eq!(rows[1]["success"], true);
    assert_eq!(rows[2]["actionId"], last);
    assert_eq!(rows[2]["success"], true);
    host.completed_logs(both, "CLOSE_RUN");
    host.completed_logs(last, "LATE_CLOSE");
    assert_eq!(
        host.request("getLogs", json!({"actionId":background}))["isRunning"],
        true
    );
    assert_eq!(host.request("stopAll", json!({}))["stoppedCount"], 1);
    assert_eq!(
        host.request("getLogs", json!({"actionId":background}))["isRunning"],
        false
    );
}

#[test]
fn bad_working_folder_is_reported_without_skipping_later_open_or_close_hooks() {
    let mut host = Host::new();
    let member = host.root.join("member");
    host.context =
        json!({"path":host.root,"isWorkspace":true,"workspaceFolders":[host.root,member]});
    host.request("create",json!({"payload":{"projectId":1,"name":"Missing folder","command":"printf never","workingDirectory":member,"runOnStartup":true,"runOnClose":true,"isLongRunning":false}}));
    let good = host.request("create",json!({"payload":{"projectId":1,"name":"Later hook","command":"printf 'GOOD\\n' | tee -a attempts","workingDirectory":host.root,"runOnStartup":true,"runOnClose":true,"isLongRunning":false}}))["action"]["id"].as_i64().unwrap();
    std::fs::remove_dir(&member).unwrap();
    let result = host.request("runStartup", json!({}));
    assert_eq!(result["failedCount"], 1);
    assert_eq!(result["results"][0]["success"], false);
    assert_eq!(result["results"][1]["success"], true);
    host.completed_logs(good, "GOOD");
    let result = host.request("runClose", json!({}));
    assert_eq!(result["failedCount"], 1);
    assert_eq!(result["results"][1]["success"], true);
    assert_eq!(
        std::fs::read_to_string(host.root.join("attempts"))
            .unwrap()
            .lines()
            .count(),
        2
    );
}

#[test]
fn closing_stdin_stops_dev_servers_instead_of_orphaning_them() {
    use std::process::Command as StdCommand;

    let mut host = Host::new();
    let server = host.create(
        "Dev server",
        "echo $$ > server.pid; printf 'SERVER START\\n'; while :; do sleep 1; done",
        true,
    );
    host.request("run", json!({"actionId": server}));
    host.running_logs(server, "SERVER START");
    let pid_path = host.root.join("server.pid");
    let deadline = Instant::now() + Duration::from_secs(5);
    while !pid_path.is_file() && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(20));
    }
    let pid: i32 = std::fs::read_to_string(&pid_path)
        .unwrap()
        .trim()
        .parse()
        .unwrap();

    // Closing stdin is exactly what the OS does to the pipe when the UI quits or
    // is killed. The host must stop the server process group before it exits.
    host.input.take();
    let deadline = Instant::now() + Duration::from_secs(10);
    while host.child.try_wait().ok().flatten().is_none() && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(20));
    }
    assert!(
        host.child.try_wait().ok().flatten().is_some(),
        "actions host must exit after its input closes"
    );
    let status = StdCommand::new("/bin/kill")
        .arg("-0")
        .arg(pid.to_string())
        .status()
        .unwrap();
    assert!(
        !status.success(),
        "dev server {pid} was left running after the UI closed"
    );
}
