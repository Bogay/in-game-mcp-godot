//! The example tools, the resource and the command group.

use godot::classes::{Engine, INode, Json, Node};
use godot::prelude::*;

use crate::server::{self, error_result, number_arg, text_result};

pub const STATS_URI: &str = "rust://stats";

/// Counters shared by the tools and shown by the `rust://stats` resource.
#[derive(GodotClass)]
#[class(init, base=RefCounted)]
pub struct RustStats {
    pub countdowns_finished: i64,
    pub sums_computed: i64,
    base: Base<RefCounted>,
}

impl RustStats {
    pub fn to_dict(&self) -> VarDictionary {
        vdict! {
            "countdowns_finished" => self.countdowns_finished,
            "sums_computed" => self.sums_computed,
            "physics_frames" => Engine::singleton().get_physics_frames() as i64,
        }
    }
}

// ----------------------------------------------------------------------------------------
// rust_stats: read-only and synchronous, with an output schema.

#[derive(GodotClass)]
#[class(init, base=RefCounted)]
pub struct RustStatsTool {
    pub stats: Option<Gd<RustStats>>,
    base: Base<RefCounted>,
}

#[godot_api]
impl RustStatsTool {
    #[func]
    fn get_tool_name(&self) -> GString {
        "rust_stats".into()
    }

    #[func]
    fn get_title(&self) -> GString {
        "Rust Stats".into()
    }

    #[func]
    fn get_description(&self) -> GString {
        "Counters kept by the Rust example: finished countdowns, computed sums and the physics frame.".into()
    }

    #[func]
    fn get_input_schema(&self) -> VarDictionary {
        vdict! { "type" => "object", "properties" => &VarDictionary::new() }
    }

    #[func]
    fn get_output_schema(&self) -> VarDictionary {
        let integer = vdict! { "type" => "integer" };
        vdict! {
            "type" => "object",
            "properties" => &vdict! {
                "countdowns_finished" => &integer,
                "sums_computed" => &integer,
                "physics_frames" => &integer,
            },
            "required" => &varray!["countdowns_finished", "sums_computed", "physics_frames"],
        }
    }

    #[func]
    fn get_annotations(&self) -> VarDictionary {
        vdict! { "readOnlyHint" => true, "idempotentHint" => true, "openWorldHint" => false }
    }

    #[func]
    fn execute(&self, _args: VarDictionary) -> VarDictionary {
        let Some(stats) = &self.stats else {
            return error_result("Stats are not set up.");
        };
        // structuredContent only: the server mirrors it as JSON text for older clients.
        vdict! { "structuredContent" => &stats.bind().to_dict() }
    }
}

// ----------------------------------------------------------------------------------------
// rust_countdown: a long-running tool. As a task it returns a Signal and finishes N physics
// frames later; without a task it answers at once (AGENTS.md §4.G).

/// One running countdown. Each call gets its own object, so its own `finished` signal:
/// concurrent calls never resolve each other.
#[derive(GodotClass)]
#[class(init, base=RefCounted)]
pub struct RustCountdownRun {
    task_id: GString,
    remaining: i64,
    total: i64,
    base: Base<RefCounted>,
}

#[godot_api]
impl RustCountdownRun {
    /// Emitted once with the tool result (a Dictionary).
    #[signal]
    fn finished(result: VarDictionary);
}

#[derive(GodotClass)]
#[class(init, base=Node)]
pub struct RustCountdownTool {
    pub server: Option<Gd<Node>>,
    pub stats: Option<Gd<RustStats>>,
    runs: Vec<Gd<RustCountdownRun>>,
    /// Finished runs, kept alive until their deferred `finished` emission has run.
    finishing: Vec<Gd<RustCountdownRun>>,
    base: Base<Node>,
}

const MAX_TICKS: i64 = 600;

#[godot_api]
impl RustCountdownTool {
    #[func]
    fn get_tool_name(&self) -> GString {
        "rust_countdown".into()
    }

    #[func]
    fn get_title(&self) -> GString {
        "Rust Countdown".into()
    }

    #[func]
    fn get_description(&self) -> GString {
        "Counts physics frames in Rust. Run it as a task to wait for the count (cancel stops it); \
         without a task it answers at once."
            .into()
    }

    #[func]
    fn get_input_schema(&self) -> VarDictionary {
        vdict! {
            "type" => "object",
            "properties" => &vdict! {
                "ticks" => &vdict! {
                    "type" => "integer", "minimum" => 1, "maximum" => MAX_TICKS,
                    "description" => "Physics frames to count (default 30).",
                },
            },
        }
    }

    #[func]
    fn get_annotations(&self) -> VarDictionary {
        vdict! { "readOnlyHint" => true, "openWorldHint" => false }
    }

    #[func]
    fn get_task_support(&self) -> GString {
        "optional".into()
    }

    /// Returns a Dictionary (no task) or a Signal (task) the server awaits.
    #[func]
    fn execute(&mut self, args: VarDictionary) -> Variant {
        let Some(mut srv) = self.server.clone() else {
            return error_result("MCPServer not found.").to_variant();
        };
        let ticks = (number_arg(&args, "ticks").unwrap_or(30.0) as i64).clamp(1, MAX_TICKS);
        let task_id = server::task_id(&mut srv, &args);
        if task_id.is_empty() {
            self.count_finished();
            return text_result(&format!("Counted {ticks} ticks at once (run it as a task to wait for them).")).to_variant();
        }
        let run = Gd::from_init_fn(|base| RustCountdownRun { task_id, remaining: ticks, total: ticks, base });
        let finished = Signal::from_object_signal(&run, "finished");
        self.runs.push(run);
        finished.to_variant()
    }

    fn count_finished(&mut self) {
        if let Some(stats) = &mut self.stats {
            stats.bind_mut().countdowns_finished += 1;
        }
        if let Some(srv) = &mut self.server {
            server::notify_resource_updated(srv, crate::tools::STATS_URI);
        }
    }

    /// Emits `finished` on the next idle step, not now: the server resumes on the signal and
    /// calls back into this tool (get_output_schema...) while `physics_process` holds `&mut self`.
    fn finish(&mut self, mut run: Gd<RustCountdownRun>, result: VarDictionary) {
        run.call_deferred("emit_signal", &["finished".to_variant(), result.to_variant()]);
        self.finishing.push(run);
    }
}

#[godot_api]
impl INode for RustCountdownTool {
    fn physics_process(&mut self, _delta: f64) {
        self.finishing.clear();
        let Some(mut srv) = self.server.clone() else { return };
        for mut run in std::mem::take(&mut self.runs) {
            let task_id = run.bind().task_id.clone();
            let active: bool = server::call(&mut srv, "is_task_active", &[task_id.to_variant()]).try_to().unwrap_or(false);
            if !active {
                // Cancelled or expired: stop the game-side work. The server ignores the result.
                self.finish(run, error_result("Countdown cancelled."));
                continue;
            }
            let (remaining, total) = {
                let mut r = run.bind_mut();
                r.remaining -= 1;
                (r.remaining, r.total)
            };
            if remaining > 0 {
                if (total - remaining) % 10 == 0 {
                    let message = format!("{}/{} ticks", total - remaining, total);
                    server::call(&mut srv, "set_task_status_message", &[task_id.to_variant(), message.to_variant()]);
                }
                self.runs.push(run);
                continue;
            }
            self.count_finished();
            self.finish(run, text_result(&format!("Counted {total} ticks.")));
        }
    }
}

// ----------------------------------------------------------------------------------------
// rust_ask_color: asks the user through an input request (2026-07-28 MRTR; the server
// turns it into an elicitation request for older clients).

#[derive(GodotClass)]
#[class(init, base=RefCounted)]
pub struct RustAskTool {
    pub server: Option<Gd<Node>>,
    base: Base<RefCounted>,
}

const COLORS: [&str; 3] = ["red", "green", "blue"];

#[godot_api]
impl RustAskTool {
    #[func]
    fn get_tool_name(&self) -> GString {
        "rust_ask_color".into()
    }

    #[func]
    fn get_title(&self) -> GString {
        "Ask for a Color (Rust)".into()
    }

    #[func]
    fn get_description(&self) -> GString {
        "Asks the user to pick a color through a form and reports the answer. Needs elicitation.".into()
    }

    #[func]
    fn get_input_schema(&self) -> VarDictionary {
        vdict! { "type" => "object", "properties" => &VarDictionary::new() }
    }

    #[func]
    fn get_annotations(&self) -> VarDictionary {
        vdict! { "readOnlyHint" => true, "openWorldHint" => false }
    }

    #[func]
    fn execute(&self, args: VarDictionary) -> VarDictionary {
        let Some(mut srv) = self.server.clone() else {
            return error_result("MCPServer not found.");
        };
        let answer = server::call(&mut srv, "get_input_response", &[args.to_variant(), "color".to_variant()]);
        if answer.is_nil() {
            let supported: bool =
                server::call(&mut srv, "client_supports", &[args.to_variant(), "elicitation".to_variant()]).try_to().unwrap_or(false);
            if !supported {
                return error_result("This tool asks the user through a form, and this client cannot show forms (elicitation).");
            }
            let schema = vdict! {
                "type" => "object",
                "properties" => &vdict! {
                    "color" => &vdict! { "type" => "string", "enum" => &varray!["red", "green", "blue"] },
                },
                "required" => &varray!["color"],
            };
            let requests = vdict! {
                "color" => &vdict! {
                    "method" => "elicitation/create",
                    "params" => &vdict! { "message" => "Pick a color for the Rust crab.", "requestedSchema" => &schema },
                },
            };
            // The state comes back signed on the next round; the client cannot change it.
            let state = vdict! { "asked_at_frame" => Engine::singleton().get_physics_frames() as i64 };
            return server::call(&mut srv, "input_required", &[requests.to_variant(), state.to_variant()])
                .try_to()
                .unwrap_or_default();
        }
        let state: VarDictionary = server::call(&mut srv, "get_request_state", &[args.to_variant()]).try_to().unwrap_or_default();
        if !state.contains_key("asked_at_frame") {
            return error_result("Answer without the state of the question.");
        }
        let answer: VarDictionary = answer.try_to().unwrap_or_default();
        let action: GString = answer.get("action").and_then(|v| v.try_to().ok()).unwrap_or_default();
        if action != "accept" {
            return text_result(&format!("No color picked ({action})."));
        }
        let content: VarDictionary = answer.get("content").and_then(|v| v.try_to().ok()).unwrap_or_default();
        let color: GString = content.get("color").and_then(|v| v.try_to().ok()).unwrap_or_default();
        if !COLORS.contains(&color.to_string().as_str()) {
            return error_result(&format!("'{color}' is not one of {COLORS:?}."));
        }
        text_result(&format!("The crab is {color} now."))
    }
}

// ----------------------------------------------------------------------------------------
// A command group: registered as rust_group_<tool name>.

#[derive(GodotClass)]
#[class(init, base=RefCounted)]
pub struct RustEchoTool {
    base: Base<RefCounted>,
}

#[godot_api]
impl RustEchoTool {
    #[func]
    fn get_tool_name(&self) -> GString {
        "echo".into()
    }

    #[func]
    fn get_description(&self) -> GString {
        "Echoes the text back (a tool of a Rust command group).".into()
    }

    #[func]
    fn get_input_schema(&self) -> VarDictionary {
        vdict! {
            "type" => "object",
            "properties" => &vdict! { "text" => &vdict! { "type" => "string" } },
            "required" => &varray!["text"],
        }
    }

    #[func]
    fn get_annotations(&self) -> VarDictionary {
        vdict! { "readOnlyHint" => true, "idempotentHint" => true, "openWorldHint" => false }
    }

    #[func]
    fn execute(&self, args: VarDictionary) -> VarDictionary {
        let text: GString = args.get("text").and_then(|v| v.try_to().ok()).unwrap_or_default();
        text_result(&text.to_string())
    }
}

#[derive(GodotClass)]
#[class(base=RefCounted)]
pub struct RustToolGroup {
    /// Read by the server through `"prefix" in group`.
    #[var]
    prefix: GString,
    tools: VarArray,
    base: Base<RefCounted>,
}

#[godot_api]
impl IRefCounted for RustToolGroup {
    fn init(base: Base<RefCounted>) -> Self {
        Self { prefix: "rust_group_".into(), tools: varray![&RustEchoTool::new_gd()], base }
    }
}

#[godot_api]
impl RustToolGroup {
    #[func]
    fn get_tools(&self) -> VarArray {
        self.tools.clone()
    }
}

// ----------------------------------------------------------------------------------------
// rust://stats: a resource. The tools call notify_resource_updated when the counters change.

#[derive(GodotClass)]
#[class(init, base=RefCounted)]
pub struct RustStatsResource {
    pub stats: Option<Gd<RustStats>>,
    base: Base<RefCounted>,
}

#[godot_api]
impl RustStatsResource {
    #[func]
    fn get_uri(&self) -> GString {
        STATS_URI.into()
    }

    #[func]
    fn get_name(&self) -> GString {
        "Rust example counters".into()
    }

    #[func]
    fn get_mime_type(&self) -> GString {
        "application/json".into()
    }

    #[func]
    fn get_description(&self) -> GString {
        "The counters of rust_stats as JSON. Subscribe to hear when they change.".into()
    }

    /// A String becomes the resource text.
    #[func]
    fn read(&self) -> GString {
        match &self.stats {
            Some(stats) => Json::stringify(&stats.bind().to_dict().to_variant()),
            None => "{}".into(),
        }
    }
}
