use serde_json::{json, Value};

pub fn handle_mcp_request(json_str: &str) -> Option<String> {
    let request: Value = serde_json::from_str(json_str).ok()?;
    let id = request.get("id").cloned().unwrap_or(Value::Null);
    let method = request.get("method").and_then(|m| m.as_str()).unwrap_or("");
    let response = match method {
        "initialize" => json!({
            "jsonrpc": "2.0",
            "id": id,
            "result": {
                "protocolVersion": "2024-11-05",
                "capabilities": { "tools": {} },
                "serverInfo": { "name": "hoptodesk-android", "version": env!("CARGO_PKG_VERSION") }
            }
        }),
        "tools/list" => json!({ "jsonrpc": "2.0", "id": id, "result": { "tools": tools_list() } }),
        "ping" => json!({ "jsonrpc": "2.0", "id": id, "result": {} }),
        "tools/call" => {
            let params = request.get("params").cloned().unwrap_or(Value::Null);
            let name = params.get("name").and_then(|n| n.as_str()).unwrap_or("");
            let args = params.get("arguments").cloned().unwrap_or_else(|| json!({}));
            match call_tool(name, &args) {
                Ok(content) => json!({ "jsonrpc": "2.0", "id": id, "result": { "content": content } }),
                Err(e) => json!({
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": { "content": [{ "type": "text", "text": e }], "isError": true }
                }),
            }
        }
        _ => json!({ "jsonrpc": "2.0", "id": id, "error": { "code": -32601, "message": "Method not found" } }),
    };
    serde_json::to_string(&response).ok()
}

#[allow(unused_variables)]
fn call_tool(name: &str, args: &Value) -> Result<Value, String> {
    match name {
        "get_device_info" => {
            let info = json!({
                "device_id": hbb_common::config::Config::get_id(),
                "version": env!("CARGO_PKG_VERSION"),
                "platform": "android",
            });
            Ok(json!([{ "type": "text", "text": serde_json::to_string_pretty(&info).unwrap_or_default() }]))
        }
        "get_device_health" => match scrap::android::call_main_service_get_by_name("device_health") {
            Ok(s) => Ok(json!([{ "type": "text", "text": s }])),
            Err(e) => Err(format!("device_health failed: {:?}", e)),
        },
        "android_list_apps" => match scrap::android::call_main_service_get_by_name("list_apps") {
            Ok(s) => Ok(json!([{ "type": "text", "text": s }])),
            Err(e) => Err(format!("list_apps failed: {:?}", e)),
        },
        "android_launch_app" => {
            let pkg = args.get("package").and_then(|p| p.as_str()).unwrap_or("");
            if pkg.is_empty() {
                return Err("package is required".to_string());
            }
            match scrap::android::call_main_service_set_by_name("launch_app", Some(pkg), None) {
                Ok(_) => Ok(json!([{ "type": "text", "text": format!("launched {}", pkg) }])),
                Err(e) => Err(format!("launch_app failed: {:?}", e)),
            }
        }
        "android_wake_screen" => {
            match scrap::android::call_main_service_set_by_name("wake_screen", Some(""), None) {
                Ok(_) => Ok(json!([{ "type": "text", "text": "screen woken" }])),
                Err(e) => Err(format!("wake_screen failed: {:?}", e)),
            }
        }
        "android_reboot" => {
            match scrap::android::call_main_service_set_by_name("reboot_device", Some(""), None) {
                Ok(_) => Ok(json!([{ "type": "text", "text": "reboot requested (requires device owner)" }])),
                Err(e) => Err(format!("reboot failed: {:?}", e)),
            }
        }
        #[cfg(not(feature = "playstore"))]
        "android_global_action" => {
            let action = args.get("action").and_then(|a| a.as_str()).unwrap_or("home");
            match scrap::android::call_main_service_set_by_name("global_action", Some(action), None) {
                Ok(_) => Ok(json!([{ "type": "text", "text": format!("global_action {} dispatched", action) }])),
                Err(e) => Err(format!("global_action failed: {:?}", e)),
            }
        }
        #[cfg(not(feature = "playstore"))]
        "android_tap" => {
            let x = args.get("x").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
            let y = args.get("y").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
            let down = scrap::android::call_main_service_pointer_input("mouse", 9, x, y);
            let up = scrap::android::call_main_service_pointer_input("mouse", 10, x, y);
            match (down, up) {
                (Ok(_), Ok(_)) => Ok(json!([{ "type": "text", "text": format!("tapped {},{}", x, y) }])),
                _ => Err("android_tap failed".to_string()),
            }
        }
        _ => Err(format!("Unknown tool: {}", name)),
    }
}

fn tools_list() -> Value {
    let mut tools = vec![
        json!({ "name": "get_device_info", "description": "Get device id, app version, and platform", "inputSchema": { "type": "object", "properties": {} } }),
        json!({ "name": "get_device_health", "description": "Battery, storage, model, Android version", "inputSchema": { "type": "object", "properties": {} } }),
        json!({ "name": "android_list_apps", "description": "List installed launchable apps with package, label, and version", "inputSchema": { "type": "object", "properties": {} } }),
        json!({ "name": "android_launch_app", "description": "Launch or bring an app to the foreground by package name", "inputSchema": { "type": "object", "properties": { "package": { "type": "string" } } } }),
        json!({ "name": "android_wake_screen", "description": "Wake the device screen", "inputSchema": { "type": "object", "properties": {} } }),
        json!({ "name": "android_reboot", "description": "Reboot the device. Requires the app to be provisioned as device owner via ADB; no-ops otherwise", "inputSchema": { "type": "object", "properties": {} } }),
    ];
    #[cfg(not(feature = "playstore"))]
    {
        tools.push(json!({ "name": "android_global_action", "description": "Navigation action: home/back/recents/notifications/quick_settings/lock_screen", "inputSchema": { "type": "object", "properties": { "action": { "type": "string" } } } }));
        tools.push(json!({ "name": "android_tap", "description": "Tap a screen coordinate", "inputSchema": { "type": "object", "properties": { "x": { "type": "integer" }, "y": { "type": "integer" } } } }));
    }
    Value::Array(tools)
}
