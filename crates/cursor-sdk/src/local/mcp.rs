//! HTTP MCP support for the app-owned loopback preview bridge. No subprocesses,
//! auth discovery, remote servers, or arbitrary endpoint redirects are enabled.
use crate::error::SdkError;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::Read;
use std::time::Duration;

#[derive(Clone, Default)]
pub struct McpTools {
    pub definitions: Vec<Value>,
    servers: HashMap<String, String>,
}

pub fn validate(config: &Value) -> Result<(), SdkError> {
    if config.is_null() || config == &json!({}) || config == &json!([]) {
        return Ok(());
    }
    let servers = config
        .as_object()
        .ok_or_else(|| fail("MCP servers must be an object"))?;
    for (_, server) in servers {
        let url = server
            .pointer("/http/url")
            .and_then(Value::as_str)
            .unwrap_or("");
        let rest = url
            .strip_prefix("http://127.0.0.1:")
            .ok_or_else(|| fail("Only app-owned loopback HTTP MCP servers are supported"))?;
        let (port, path) = rest
            .split_once('/')
            .ok_or_else(|| fail("MCP endpoint must include its capability path"))?;
        if port.parse::<u16>().ok().filter(|p| *p > 0).is_none()
            || path.is_empty()
            || path.contains(['?', '#', '@'])
        {
            return Err(fail("Invalid app-owned MCP endpoint"));
        }
    }
    Ok(())
}

impl McpTools {
    pub fn load(config: &Value) -> Result<Self, SdkError> {
        validate(config)?;
        let mut tools = Self::default();
        for (provider, server) in config.as_object().into_iter().flatten() {
            let url = server["http"]["url"].as_str().unwrap().to_string();
            rpc(
                &url,
                "initialize",
                json!({"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"webuildfy-rust","version":"1"}}),
            )?;
            let list = rpc(&url, "tools/list", json!({}))?;
            let definitions = list["tools"]
                .as_array()
                .ok_or_else(|| fail("MCP returned no tool catalog"))?;
            for tool in definitions {
                let name = tool["name"]
                    .as_str()
                    .ok_or_else(|| fail("MCP tool has no name"))?;
                tools.definitions.push(json!({"name":format!("mcp__{provider}__{name}"),"providerIdentifier":provider,"toolName":name,
                    "description":tool["description"],"annotationsJson":tool.get("annotations").cloned().unwrap_or_else(||json!({})).to_string(),"inputSchema":to_proto_value(&tool["inputSchema"]),"inputSchemaJson":tool["inputSchema"].to_string()}));
            }
            tools.servers.insert(provider.clone(), url);
        }
        Ok(tools)
    }

    pub fn call(&self, args: &Value) -> Value {
        let provider = args["providerIdentifier"].as_str().unwrap_or("");
        let name = args["toolName"].as_str().unwrap_or("");
        let result = (|| {
            let url = self
                .servers
                .get(provider)
                .ok_or_else(|| fail("Unknown MCP provider"))?;
            if !self
                .definitions
                .iter()
                .any(|t| t["providerIdentifier"] == provider && t["toolName"] == name)
            {
                return Err(fail("Unknown MCP tool"));
            }
            let arguments: serde_json::Map<String, Value> = args["args"]
                .as_object()
                .into_iter()
                .flatten()
                .map(|(key, value)| (key.clone(), from_proto_value(value)))
                .collect();
            rpc(
                url,
                "tools/call",
                json!({"name":name,"arguments":arguments}),
            )
        })();
        match result {
            Ok(result) => {
                let content: Vec<Value> = result["content"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|item| match item["type"].as_str() {
                        Some("text") => Some(json!({"text":{"text":item["text"]}})),
                        Some("image") => {
                            Some(json!({"image":{"data":item["data"],"mimeType":item["mimeType"]}}))
                        }
                        _ => None,
                    })
                    .collect();
                json!({"success":{"content":content,"isError":result["isError"] == true}})
            }
            Err(error) => json!({"error":{"error":error.to_string()}}),
        }
    }

    pub fn state(&self) -> Value {
        let servers: Vec<Value> = self.servers.keys().map(|provider| json!({"serverName":provider,"serverIdentifier":provider,
            "status":"ready","transport":2,"tools":self.definitions.iter().filter(|t|t["providerIdentifier"]==provider.as_str()).cloned().collect::<Vec<_>>()})).collect();
        json!({"success":{"servers":servers}})
    }
}

fn from_proto_value(value: &Value) -> Value {
    for field in ["stringValue", "numberValue", "boolValue"] {
        if let Some(value) = value.get(field) {
            return value.clone();
        }
    }
    if let Some(fields) = value
        .pointer("/structValue/fields")
        .and_then(Value::as_object)
    {
        return Value::Object(
            fields
                .iter()
                .map(|(k, v)| (k.clone(), from_proto_value(v)))
                .collect(),
        );
    }
    if let Some(values) = value.pointer("/listValue/values").and_then(Value::as_array) {
        return Value::Array(values.iter().map(from_proto_value).collect());
    }
    Value::Null
}

fn to_proto_value(value: &Value) -> Value {
    match value {
        Value::Null => json!({"nullValue":0}),
        Value::Bool(v) => json!({"boolValue":v}),
        Value::Number(v) => json!({"numberValue":v}),
        Value::String(v) => json!({"stringValue":v}),
        Value::Array(v) => {
            json!({"listValue":{"values":v.iter().map(to_proto_value).collect::<Vec<_>>()}})
        }
        Value::Object(v) => {
            json!({"structValue":{"fields":v.iter().map(|(k,v)|(k.clone(),to_proto_value(v))).collect::<serde_json::Map<String,Value>>()}})
        }
    }
}

fn rpc(url: &str, method: &str, params: Value) -> Result<Value, SdkError> {
    let response = ureq::AgentBuilder::new().redirects(0).timeout(Duration::from_secs(170)).build()
        .post(url).set("Accept", "application/json, text/event-stream")
        .send_json(json!({"jsonrpc":"2.0","id":1,"method":method,"params":params}))
        .map_err(|e| fail(&format!("Preview tool transport failed: {e}. Report this limitation; do not retry indefinitely.")))?;
    let mut bytes = Vec::new();
    response
        .into_reader()
        .take(16 * 1024 * 1024 + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() > 16 * 1024 * 1024 {
        return Err(fail("MCP response exceeds 16 MiB"));
    }
    let value: Value = serde_json::from_slice(&bytes)?;
    if value.get("error").is_some() {
        return Err(fail("The preview server rejected the MCP request"));
    }
    value
        .get("result")
        .cloned()
        .ok_or_else(|| fail("MCP response has no result"))
}

fn fail(text: &str) -> SdkError {
    SdkError::Configuration(text.into())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn restricts_mcp_to_app_loopback_capabilities() {
        assert!(
            validate(&json!({"preview":{"http":{"url":"http://127.0.0.1:9000/capability"}}}))
                .is_ok()
        );
        for url in [
            "https://example.com/mcp",
            "http://127.0.0.1.evil:9000/key",
            "http://127.0.0.1:9000/",
            "http://127.0.0.1:bad/token",
        ] {
            assert!(validate(&json!({"preview":{"http":{"url":url}}})).is_err());
        }
    }
    #[test]
    fn converts_cursor_protobuf_arguments_to_mcp_json_without_losing_types() {
        let encoded = super::super::wire::encode("McpArgs", &json!({"toolName":"preview_viewport","args":{
            "runId":{"stringValue":"task-1"},"width":{"numberValue":375.0},"restore":{"boolValue":false},
            "nested":{"structValue":{"fields":{"items":{"listValue":{"values":[{"stringValue":"text"},{"nullValue":0}]}}}}}
        }})).unwrap();
        let decoded = super::super::wire::decode("McpArgs", &encoded).unwrap();
        assert_eq!(from_proto_value(&decoded["args"]["runId"]), "task-1");
        assert_eq!(from_proto_value(&decoded["args"]["width"]), 375.0);
        assert_eq!(from_proto_value(&decoded["args"]["restore"]), false);
        assert_eq!(
            from_proto_value(&decoded["args"]["nested"]),
            json!({"items":["text",null]})
        );
    }
    #[test]
    fn transports_discovery_calls_images_and_errors_over_http() {
        use std::io::{BufRead, BufReader, Write};
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let endpoint = format!("http://{}/capability", listener.local_addr().unwrap());
        let server = std::thread::spawn(move || {
            for expected in ["initialize", "tools/list", "tools/call", "tools/call"] {
                let (mut stream, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut length = 0;
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" {
                        break;
                    }
                    if let Some(value) = line.to_lowercase().strip_prefix("content-length:") {
                        length = value.trim().parse().unwrap();
                    }
                }
                let mut bytes = vec![0; length];
                reader.read_exact(&mut bytes).unwrap();
                let request: Value = serde_json::from_slice(&bytes).unwrap();
                assert_eq!(request["method"], expected);
                let result = match expected {
                    "initialize" => json!({"protocolVersion":"2024-11-05"}),
                    "tools/list" => {
                        json!({"tools":[{"name":"preview_screenshot","description":"Capture","inputSchema":{"type":"object","properties":{"runId":{"type":"string"}}}}]})
                    }
                    _ if request["params"]["arguments"]["runId"] == "r" => {
                        json!({"isError":false,"content":[{"type":"text","text":"captured"},{"type":"image","data":"aW1hZ2U=","mimeType":"image/jpeg"}]})
                    }
                    _ => {
                        json!({"isError":true,"content":[{"type":"text","text":"Task has ended"}]})
                    }
                };
                let body = json!({"jsonrpc":"2.0","id":1,"result":result}).to_string();
                write!(stream,"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",body.len(),body).unwrap();
            }
        });
        let tools = McpTools::load(&json!({"preview":{"http":{"url":endpoint}}})).unwrap();
        let wire =
            super::super::wire::encode("McpTools", &json!({"mcpTools":tools.definitions})).unwrap();
        assert!(!wire.is_empty());
        assert_eq!(
            from_proto_value(&tools.definitions[0]["inputSchema"])["properties"]["runId"]["type"],
            "string"
        );
        let result=tools.call(&json!({"providerIdentifier":"preview","toolName":"preview_screenshot","args":{"runId":{"stringValue":"r"}}}));
        assert_eq!(result["success"]["content"][1]["image"]["data"], "aW1hZ2U=");
        assert_eq!(result["success"]["isError"], false);
        super::super::wire::encode("McpResult", &result).unwrap();
        let failed = tools.call(
            &json!({"providerIdentifier":"preview","toolName":"preview_screenshot","args":{}}),
        );
        assert_eq!(failed["success"]["isError"], true);
        server.join().unwrap();
    }
}
