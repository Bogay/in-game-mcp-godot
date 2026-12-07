# C# and GDExtension Tools

The registries call tools by method name only, so C#, Rust and C++ classes work like GDScript ones.

## C# Decoupled Modules
Because of the server's duck-typing architecture, C# scripts do not need to inherit from `MCPTool`. You must exclusively use `Godot.Collections.Dictionary` and `Godot.Collections.Array` to maintain interop Variant safety:

```csharp
using Godot;
using Godot.Collections;

namespace MCPServer.Examples;

public partial class MyCSGameTool : Node
{
    public string GetToolName() => "get_game_version";
    public string GetDescription() => "Gets current build string.";
    public Dictionary GetInputSchema() => new Dictionary { { "type", "object" } };
    // Optional: GetTitle(), GetAnnotations(), GetOutputSchema()
    public Dictionary GetAnnotations() => new Dictionary { { "readOnlyHint", true } };

    public Dictionary Execute(Dictionary args)
    {
        return new Dictionary
        {
            { "isError", false },
            { "content", new Array { new Dictionary { { "type", "text" }, { "text", "Build version: 1.0.4-beta" } } } }
        };
    }
}
```
`./tests/csharp/compile_check.sh` compiles every `.cs` file under `addons/mcp_server` against GodotSharp from NuGet (no .NET editor build needed; `./run_conformance_tests.sh` runs it when `dotnet` is installed).

**Registration:**
```csharp
var myTool = new MyCSGameTool();
AddChild(myTool);
GetNode("/root/MCPServer").Call("register_tool", myTool);
```

## GDExtension Modules (Rust, C++)
Tools, resources and command groups are found by method name, so a GDExtension class works the same way as a C# one. Export these methods (`#[func]` in godot-rust, `ClassDB::bind_method` in godot-cpp):

| Kind | Required | Optional |
| --- | --- | --- |
| Tool | `get_tool_name() -> String`, `execute(args: Dictionary) -> Dictionary` (or a `Signal`, see below) | `get_description`, `get_title`, `get_input_schema`, `get_output_schema`, `get_annotations` (Dictionary), `get_task_support` (`"forbidden"`, `"optional"`, `"required"`), `get_icons` (Array) |
| Resource | `get_uri() -> String`, `read() -> String \| Dictionary \| PackedByteArray` (or a `Signal`) | `get_name`, `get_mime_type`, `get_description` |
| Command group | `get_tools() -> Array` of tools | a `prefix` property (or `get_prefix()`) |
| Function tool | `register_function(name, desc, schema, Callable(obj, "method"), {}, options)` | |

PascalCase names (`GetToolName`, `Execute`) work too. Rules:

- **Variants only.** Arguments and results are `Dictionary`, `Array`, `String`, numbers and `bool` (JSON numbers arrive as floats). A hook that returns the wrong type falls back to its default with one error in the log; a non-Dictionary `execute` result becomes a tool error.
- **Long-running tools return a `Signal`.** The server awaits it; emit it once with the result Dictionary. Use one object per call, so concurrent calls get their own signal, and emit it with `call_deferred`: the server resumes right away and calls back into your tool. Poll `MCPServer.is_task_active(task_id)` (with `get_task_id(args)`) and stop when it turns false. Without a task, answer at once (see [Tasks](tools.md#tasks-long-running-calls)).
- **Asking the user:** return `MCPServer.input_required(requests, state)` and read `get_input_response(args, key)` / `get_request_state(args)` on the next call. These are plain calls that work in both protocol eras. (`request_input()` is a GDScript coroutine and cannot be awaited from Rust or C++.)
- **Threads:** call the server and touch nodes on the main thread only; send results from worker threads back with `call_deferred`.
- **Never put a `.gdextension` file into a project unless you ship the library with it.** Godot loads every `.gdextension` it finds and logs errors on every start when the library is missing.

[`examples/gdextension_rust/`](../../../examples/gdextension_rust/) is a godot-rust 0.5.6 crate with one of each: a read-only tool with an `outputSchema`, a countdown that runs as a task, a tool that asks for input, a `rust://stats` resource, a command group and two function tools. `RustMcpRegistrar` registers them in `ready()` and removes them in `exit_tree()`:

```rust
#[godot_api]
impl RustStatsTool {
    #[func] fn get_tool_name(&self) -> GString { "rust_stats".into() }
    #[func] fn get_annotations(&self) -> VarDictionary { vdict! { "readOnlyHint" => true } }
    #[func] fn execute(&self, _args: VarDictionary) -> VarDictionary {
        vdict! { "structuredContent" => &self.stats.bind().to_dict() }
    }
}
// In the registrar's ready():
let mut server = self.base().get_node_as::<Node>("/root/MCPServer");
server.call("register_tool", &[RustStatsTool::new_gd().to_variant()]);
```

To use it, build the crate (`cargo build --release` in `examples/gdextension_rust/`), copy the library into your project and add a `.gdextension` file:

```ini
[configuration]
entry_symbol = "gdext_rust_init"
compatibility_minimum = 4.5
reloadable = false

[libraries]
linux.x86_64 = "res://bin/librust_mcp_example.so"
windows.x86_64 = "res://bin/rust_mcp_example.dll"
macos = "res://bin/librust_mcp_example.dylib"
```

Then add a `RustMcpRegistrar` node to a scene. [`tests/gdextension/build_and_test.sh`](../../../tests/gdextension/build_and_test.sh) does this in a throwaway project under `.tmp/` and runs [`tests/gdextension_test.mjs`](../../../tests/gdextension_test.mjs) against it (skipped without `cargo`).
