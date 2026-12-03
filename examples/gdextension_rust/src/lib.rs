//! MCP tools and a resource written in Rust for the In-Game MCP Server addon.
//!
//! The server finds tools and resources by method name (the same duck-typed contract
//! as GDScript and C#), so a GDExtension class only needs `#[func]` methods:
//!
//! - tools: `get_tool_name`, `execute(args) -> Dictionary` (or a `Signal` emitted later
//!   with one Dictionary), optional `get_description`, `get_title`, `get_input_schema`,
//!   `get_output_schema`, `get_annotations`, `get_task_support`, `get_icons`
//! - resources: `get_uri`, `read() -> String | Dictionary | PackedByteArray`, optional
//!   `get_name`, `get_mime_type`, `get_description`
//! - command groups: `get_tools() -> Array` and a `prefix` property
//!
//! Only Variant types cross the boundary (Dictionary, Array, String, numbers, bool).
//! [`registrar::RustMcpRegistrar`] registers everything with the `MCPServer` autoload.

use godot::prelude::*;

mod registrar;
mod server;
mod tools;

struct RustMcpExample;

#[gdextension]
unsafe impl ExtensionLibrary for RustMcpExample {}
