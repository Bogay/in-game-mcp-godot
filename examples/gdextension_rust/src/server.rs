//! Thin helpers around the `MCPServer` autoload (a GDScript node, so calls go through
//! `Object::call`) and the result shapes tools return.

use godot::prelude::*;

/// Calls a method on the `MCPServer` autoload.
pub fn call(server: &mut Gd<Node>, method: &str, args: &[Variant]) -> Variant {
    server.call(method, args)
}

/// `MCPServer.get_task_id(args)`: the task ID when this call runs as a task, else "".
pub fn task_id(server: &mut Gd<Node>, args: &VarDictionary) -> GString {
    call(server, "get_task_id", &[args.to_variant()]).try_to().unwrap_or_default()
}

/// Tells subscribed clients that a resource changed.
pub fn notify_resource_updated(server: &mut Gd<Node>, uri: &str) {
    call(server, "notify_resource_updated", &[uri.to_variant()]);
}

/// `{ "content": [{ "type": "text", "text": text }] }`
pub fn text_result(text: &str) -> VarDictionary {
    vdict! { "content" => &varray![&vdict! { "type" => "text", "text" => text }] }
}

/// A tool error the model can read and react to.
pub fn error_result(text: &str) -> VarDictionary {
    let mut result = text_result(text);
    result.set("isError", true);
    result
}

/// A number argument; JSON numbers arrive as floats, so ints and floats are both accepted.
pub fn number_arg(args: &VarDictionary, key: &str) -> Option<f64> {
    args.get(key).and_then(|v| v.try_to_relaxed::<f64>().ok())
}
