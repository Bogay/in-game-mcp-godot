//! Registers the Rust tools with the `MCPServer` autoload when it enters the tree and
//! removes them when it leaves (AGENTS.md §4.I). Add this node to a scene to use them.

use godot::classes::Node;
use godot::prelude::*;

use crate::server::{self, error_result, number_arg, text_result};
use crate::tools::{RustAskTool, RustCountdownTool, RustStats, RustStatsResource, RustStatsTool, RustToolGroup, STATS_URI};

/// Tools registered through `register_function` (a Callable on this node).
const FUNCTION_TOOLS: [&str; 2] = ["rust_add", "rust_set_ask_enabled"];

#[derive(GodotClass)]
#[class(init, base=Node)]
pub struct RustMcpRegistrar {
    server: Option<Gd<Node>>,
    stats: Option<Gd<RustStats>>,
    stats_tool: Option<Gd<RustStatsTool>>,
    countdown: Option<Gd<RustCountdownTool>>,
    ask: Option<Gd<RustAskTool>>,
    ask_registered: bool,
    group: Option<Gd<RustToolGroup>>,
    resource: Option<Gd<RustStatsResource>>,
    base: Base<Node>,
}

#[godot_api]
impl INode for RustMcpRegistrar {
    fn ready(&mut self) {
        let Some(mut srv) = self.base().try_get_node_as::<Node>("/root/MCPServer") else {
            godot_error!("[Rust MCP] No /root/MCPServer autoload; the Rust tools are not registered.");
            return;
        };
        let stats = RustStats::new_gd();

        let mut stats_tool = RustStatsTool::new_gd();
        stats_tool.bind_mut().stats = Some(stats.clone());

        // A Node, so it gets physics_process to count frames.
        let mut countdown = RustCountdownTool::new_alloc();
        countdown.bind_mut().server = Some(srv.clone());
        countdown.bind_mut().stats = Some(stats.clone());
        countdown.set_name("RustCountdownTool");
        self.base_mut().add_child(&countdown);

        let mut ask = RustAskTool::new_gd();
        ask.bind_mut().server = Some(srv.clone());

        let mut resource = RustStatsResource::new_gd();
        resource.bind_mut().stats = Some(stats.clone());

        let group = RustToolGroup::new_gd();

        server::call(&mut srv, "register_tool", &[stats_tool.to_variant()]);
        server::call(&mut srv, "register_tool", &[countdown.to_variant()]);
        server::call(&mut srv, "register_tool", &[ask.to_variant()]);
        server::call(&mut srv, "register_command_group", &[group.to_variant()]);
        server::call(&mut srv, "register_resource", &[resource.to_variant()]);
        self.register_functions(&mut srv);

        self.server = Some(srv);
        self.stats = Some(stats);
        self.stats_tool = Some(stats_tool);
        self.countdown = Some(countdown);
        self.ask = Some(ask);
        self.ask_registered = true;
        self.group = Some(group);
        self.resource = Some(resource);
    }

    fn exit_tree(&mut self) {
        let Some(mut srv) = self.server.take() else { return };
        if !srv.is_instance_valid() {
            return;
        }
        if let Some(tool) = &self.stats_tool {
            server::call(&mut srv, "unregister_tool", &[tool.to_variant()]);
        }
        if let Some(tool) = &self.countdown {
            server::call(&mut srv, "unregister_tool", &[tool.to_variant()]);
        }
        if let (Some(tool), true) = (&self.ask, self.ask_registered) {
            server::call(&mut srv, "unregister_tool", &[tool.to_variant()]);
        }
        if let Some(group) = &self.group {
            server::call(&mut srv, "unregister_command_group", &[group.to_variant()]);
        }
        if let Some(resource) = &self.resource {
            server::call(&mut srv, "unregister_resource", &[resource.to_variant()]);
        }
        for name in FUNCTION_TOOLS {
            server::call(&mut srv, "unregister_tool_name", &[name.to_variant()]);
        }
    }
}

#[godot_api]
impl RustMcpRegistrar {
    fn register_functions(&self, srv: &mut Gd<Node>) {
        let number = vdict! { "type" => "number" };
        let add_schema = vdict! {
            "type" => "object",
            "properties" => &vdict! { "a" => &number, "b" => &number },
            "required" => &varray!["a", "b"],
        };
        let add_options = vdict! {
            "title" => "Add (Rust)",
            "annotations" => &vdict! { "readOnlyHint" => true, "idempotentHint" => true, "openWorldHint" => false },
        };
        server::call(srv, "register_function", &[
            "rust_add".to_variant(),
            "Adds two numbers in Rust (a method registered as a Callable).".to_variant(),
            add_schema.to_variant(),
            Callable::from_object_method(&self.to_gd(), "add").to_variant(),
            VarDictionary::new().to_variant(),
            add_options.to_variant(),
        ]);

        let toggle_schema = vdict! {
            "type" => "object",
            "properties" => &vdict! { "enabled" => &vdict! { "type" => "boolean" } },
            "required" => &varray!["enabled"],
        };
        let toggle_options = vdict! {
            "title" => "Show or Hide rust_ask_color",
            "annotations" => &vdict! { "readOnlyHint" => false, "destructiveHint" => false, "idempotentHint" => true, "openWorldHint" => false },
        };
        server::call(srv, "register_function", &[
            "rust_set_ask_enabled".to_variant(),
            "Registers or unregisters the rust_ask_color tool (clients get tools/list_changed).".to_variant(),
            toggle_schema.to_variant(),
            Callable::from_object_method(&self.to_gd(), "set_ask_enabled_tool").to_variant(),
            VarDictionary::new().to_variant(),
            toggle_options.to_variant(),
        ]);
    }

    /// rust_add
    #[func]
    fn add(&mut self, args: VarDictionary) -> VarDictionary {
        let (Some(a), Some(b)) = (number_arg(&args, "a"), number_arg(&args, "b")) else {
            return error_result("Pass numbers a and b.");
        };
        if let Some(stats) = &mut self.stats {
            stats.bind_mut().sums_computed += 1;
        }
        if let Some(srv) = &mut self.server {
            server::notify_resource_updated(srv, STATS_URI);
        }
        text_result(&format!("{}", a + b))
    }

    /// rust_set_ask_enabled: changes the tool list on the next idle step (Execution Rule).
    #[func]
    fn set_ask_enabled_tool(&mut self, args: VarDictionary) -> VarDictionary {
        let enabled: bool = args.get("enabled").and_then(|v| v.try_to().ok()).unwrap_or(true);
        self.base_mut().call_deferred("set_ask_enabled", &[enabled.to_variant()]);
        text_result(if enabled { "rust_ask_color will be listed." } else { "rust_ask_color will be removed." })
    }

    #[func]
    fn set_ask_enabled(&mut self, enabled: bool) {
        if enabled == self.ask_registered {
            return;
        }
        let (Some(mut srv), Some(ask)) = (self.server.clone(), self.ask.clone()) else { return };
        let method = if enabled { "register_tool" } else { "unregister_tool" };
        server::call(&mut srv, method, &[ask.to_variant()]);
        self.ask_registered = enabled;
    }
}
