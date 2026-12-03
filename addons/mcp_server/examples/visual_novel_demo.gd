extends Control

# Visual novel ("The Dark Lamp at Gull Point") where the AI is a co-writer.
# The story is a graph of nodes. A human reads and picks choices; the AI can
# read the story, play it, and write new nodes at runtime. Story nodes are read
# through the resource template vn://node/{id} (ids complete via
# completion/complete); writing a node sends notifications/resources/updated
# to clients subscribed to that node.
# The seed story leaves some choices pointing at unwritten nodes on purpose.

# Optional MoldGodot visuals; plain visuals are used when Mold is not installed.
const MoldSkins = preload("res://addons/mcp_server/examples/mold_skins/mold_skins.gd")
const MOLD_SKIN_PATH = "res://addons/mcp_server/examples/mold_skins/visual_novel_mold_skin.gd"

# --- Story Events ---
# Emitted while the story rules resolve, so a presentation layer (such as the
# Mold skin) can animate each step. They fire before the UI redraws from state
# in _refresh_ui(); the plain UI does not use them.
# how is "choice", "jump" or "reset". choice_index is -1 unless how is "choice".
signal scene_changed(from_id: String, to_id: String, how: String, choice_index: int)
signal ending_reached(node_id: String)
signal flag_set(flag: String)
signal node_written(node_id: String, is_new: bool)
signal choice_added(node_id: String, choice_index: int)
signal character_added(char_id: String)

const START_NODE = "start"
const MAX_NODES = 60 # Caps the resource list so it cannot flood the client context.
const MAX_CHOICES = 4
const MAX_TEXT_LENGTH = 400
const MAX_PAGE_SIZE = 20
const NODE_URI_PREFIX = "vn://node/"
const NODE_URI_TEMPLATE = "vn://node/{id}"
const CHARACTERS_URI = "vn://characters"
const INSTRUCTIONS = "You co-write a visual novel. Call vn_get_current to see where the reader is, vn_list_nodes to find missing_targets, and read vn://writing-guide before vn_write_node. Read any node as vn://node/<id>. Let your user pick the path with vn_ask_reader, or follow the in-game reader with vn_wait_for_reader."
const GUIDE_URI = "vn://writing-guide"
const TOOL_NAMES = ["vn_get_current", "vn_choose", "vn_list_nodes", "vn_write_node", "vn_add_choice", "vn_add_character", "vn_jump",
    "vn_ask_reader", "vn_wait_for_reader"]
const MAX_WAIT_SECONDS = 120

const WRITING_GUIDE = """# Writing guide for The Dark Lamp at Gull Point

Setting: a small fishing village on a stormy night. The lighthouse lamp went dark
because someone took the lens. Tone: quiet, cozy mystery. No gore.

Rules:
- Node ids use lowercase letters, digits and underscores (max 40 chars).
- Text is at most 400 characters. Keep each node to one beat of the scene.
- A node has 0-4 choices. A node with 0 choices is an ending.
- A choice may point at a node that does not exist yet. Players see it as
  "not written yet" until you write that node.
- You cannot overwrite seed nodes. You can add choices to them with vn_add_choice.
- Choices can set a flag (set_flag) or need a flag (require_flag).
- Speakers must be a character id from vn://characters. Add new ones with vn_add_character.

Workflow: call vn_list_nodes to see missing_targets, read the nodes around them,
then write the missing node with vn_write_node.
"""

# --- Story State ---
var characters: Dictionary = {
    "narrator": { "name": "", "color": "#c8c2b4" },
    "mira": { "name": "Mira", "color": "#f2c14e" },
    "tobin": { "name": "Tobin", "color": "#6fb7d6" },
}
var nodes: Dictionary = {}
var current_id: String = START_NODE
var flags: Dictionary = {}
var history: Array = []
var id_regex := RegEx.new()

# --- UI Controls ---
const PORTRAIT_SIZE = Vector2(160, 200)
const CHOICE_MIN_HEIGHT = 42.0
const CHOICE_PADDING = Vector2(14, 10) # Inside each choice view: x left/right, y top/bottom.
const AI_COLOR = Color(0.72, 0.64, 0.95)
const DIM_TEXT = Color(0.6, 0.62, 0.68)

var portrait: ColorRect
var portrait_letter: Label
var dialogue_box: PanelContainer
var speaker_label: Label
var author_tag: Label
var text_label: RichTextLabel
var choice_box: VBoxContainer # Choice slots; see _make_choice_slot().
var end_row: HBoxContainer
var end_label: Label
var restart_button: Button
var scene_value: Label
var nodes_value: Label
var flag_chips: HFlowContainer # Chips; see _sync_chips().
var missing_chips: HFlowContainer
var log_text: RichTextLabel
var shown_id: String = ""
var mold_skin = null # Duck-typed; see mold_skins/visual_novel_mold_skin.gd

func _ready() -> void:
    id_regex.compile("^[a-z0-9_]{1,40}$")
    _load_seed_story()
    mold_skin = MoldSkins.create_skin(MOLD_SKIN_PATH)
    _setup_ui()
    if mold_skin:
        mold_skin.setup(self)
    MCPServer.tool_called.connect(_on_mcp_tool_called)
    _register_mcp_capabilities()
    _log_message("System: Story ready with %d nodes. Ask the AI to write the missing scenes." % nodes.size())
    _refresh_ui()

func _exit_tree() -> void:
    for tool_name in TOOL_NAMES:
        MCPServer.unregister_tool_name(tool_name)
    MCPServer.unregister_resource_uri(CHARACTERS_URI)
    MCPServer.unregister_resource_uri(GUIDE_URI)
    MCPServer.unregister_resource_template(NODE_URI_TEMPLATE)
    if MCPServer.instructions == INSTRUCTIONS:
        MCPServer.instructions = ""

func _load_seed_story() -> void:
    _add_seed("start", "narrator", "The lamp at Gull Point has gone dark for the first time in forty years. Mira climbs the spiral stairs with the storm at her back.", [
        { "text": "Check the lamp", "next": "lamp" },
        { "text": "Go down to the dock and find Tobin", "next": "dock" }])
    _add_seed("lamp", "mira", "The wick is fine. The oil is fine. But the great lens... someone took the lens.", [
        { "text": "Search the lamp room", "next": "lamp_search" },
        { "text": "Signal the boats with a hand lantern", "next": "signal" }])
    _add_seed("lamp_search", "narrator", "Wet boot prints lead to the window. A grey gull feather is caught on the latch.", [
        { "text": "Follow the prints outside", "next": "ledge", "set_flag": "found_feather" },
        { "text": "Pocket the feather and find Tobin", "next": "dock", "set_flag": "found_feather" }])
    _add_seed("signal", "mira", "A hand lantern will not reach the reef, but it is something. I will stay here all night if I must.", [
        { "text": "Keep the light burning", "next": "end_vigil" }])
    _add_seed("ledge", "narrator", "The ledge is slick with rain. The prints end at a rope tied to the rail, swaying above the rocks.", [
        { "text": "Climb down the rope", "next": "end_ledge" },
        { "text": "Go back and find Tobin", "next": "dock" }])
    _add_seed("dock", "tobin", "Mira! There is a boat coming in blind. Why is the lamp out?", [
        { "text": "Tell him the lens is gone", "next": "dock_lens" },
        { "text": "Ask Tobin to row out and guide the boat", "next": "end_rowboat" }])
    _add_seed("dock_lens", "tobin", "The lens? Only one man ever asked me about that lens. Old Harlan, last week. Said it caught the light just right.", [
        { "text": "Ask where Harlan lives", "next": "harlan_hint" },
        { "text": "Show Tobin the gull feather", "next": "feather", "require_flag": "found_feather" }])
    _add_seed("harlan_hint", "tobin", "Up by the cliff. Keeps a whole loft of gulls, of all things.", [
        { "text": "Climb to Harlan's cottage", "next": "harlan_cottage" }])
    _add_seed("feather", "mira", "A gull feather, from the lamp room window. Harlan keeps gulls.", [
        { "text": "Climb to Harlan's cottage", "next": "harlan_cottage" },
        { "text": "Wait for the boat with Tobin", "next": "boat_arrives" }])
    _add_seed("end_vigil", "narrator", "Mira swings the small lantern until dawn. The boat finds the harbor by luck, not light. The lens is never found.", [])
    _add_seed("end_ledge", "narrator", "At the bottom of the rope, wedged between two rocks, the lens glints back at her. Whoever took it dropped it in the dark.", [])
    _add_seed("end_rowboat", "narrator", "Tobin rows into the storm with a lantern on his bow and brings the boat home. The lamp stays dark one more night.", [])

func _add_seed(node_id: String, speaker: String, text: String, choices: Array) -> void:
    nodes[node_id] = { "speaker": speaker, "text": text, "choices": choices, "author": "seed" }

# --- Story Logic ---
func _choice_status(choice: Dictionary) -> String:
    # Returns "" when the choice can be taken, otherwise the reason it cannot.
    if not nodes.has(choice["next"]):
        return "not written yet"
    var needed: String = choice.get("require_flag", "")
    if needed != "" and not flags.get(needed, false):
        return "needs flag '%s'" % needed
    return ""

func _choose(choice_index: int) -> String:
    var choices: Array = nodes[current_id]["choices"]
    if choices.is_empty():
        return "This is an ending. Use vn_jump to start again."
    if choice_index < 0 or choice_index >= choices.size():
        return "choice_index %d is out of range (%d choices)." % [choice_index, choices.size()]
    var choice: Dictionary = choices[choice_index]
    var reason = _choice_status(choice)
    if reason != "":
        return "That choice is not available: %s." % reason
    var from_id = current_id
    history.append(current_id)
    current_id = choice["next"]
    scene_changed.emit(from_id, current_id, "choice", choice_index)
    if choice.has("set_flag") and not flags.get(choice["set_flag"], false):
        flags[choice["set_flag"]] = true
        flag_set.emit(choice["set_flag"])
    if nodes[current_id]["choices"].is_empty():
        ending_reached.emit(current_id)
    _log_message("Story: -> %s" % current_id)
    return ""

func _jump(node_id: String, reset: bool) -> String:
    if not nodes.has(node_id):
        return "Node '%s' does not exist." % node_id
    if reset:
        flags.clear()
        history.clear()
    else:
        history.append(current_id)
    var from_id = current_id
    current_id = node_id
    scene_changed.emit(from_id, current_id, "reset" if reset else "jump", -1)
    if nodes[current_id]["choices"].is_empty():
        ending_reached.emit(current_id)
    _log_message("Story: jumped to %s%s" % [node_id, " (reset)" if reset else ""])
    return ""

func _validate_choice(choice: Variant) -> String:
    if not (choice is Dictionary):
        return "Each choice must be an object with 'text' and 'next'."
    var text = str(choice.get("text", "")).strip_edges()
    if text == "" or text.length() > 120:
        return "Choice text must be 1-120 characters."
    var next = str(choice.get("next", ""))
    if id_regex.search(next) == null:
        return "Choice 'next' must be a node id matching ^[a-z0-9_]{1,40}$ (got '%s')." % next
    for key in ["set_flag", "require_flag"]:
        if choice.has(key) and id_regex.search(str(choice[key])) == null:
            return "'%s' must match ^[a-z0-9_]{1,40}$." % key
    return ""

func _clean_choice(choice: Dictionary) -> Dictionary:
    var cleaned = { "text": str(choice["text"]).strip_edges(), "next": str(choice["next"]) }
    for key in ["set_flag", "require_flag"]:
        if choice.has(key):
            cleaned[key] = str(choice[key])
    return cleaned

func _missing_targets() -> Array:
    var missing = []
    for node_id in nodes:
        for choice in nodes[node_id]["choices"]:
            if not nodes.has(choice["next"]) and not missing.has(choice["next"]):
                missing.append(choice["next"])
    return missing

func _register_node_template() -> void:
    MCPServer.register_resource_template(
        NODE_URI_TEMPLATE,
        "Story node",
        "application/json",
        "One scene of the story: speaker, text and choices. Ids come from vn_list_nodes.",
        func(params: Dictionary) -> String:
            return JSON.stringify(_node_view(str(params["id"])), "  "),
        { "id": func(prefix: String) -> Array:
            return nodes.keys().filter(func(k): return k.begins_with(prefix)) }
    )

func _node_view(node_id: String) -> Dictionary:
    var node: Dictionary = nodes.get(node_id, {})
    if node.is_empty():
        return { "id": node_id, "error": "deleted" }
    var choices = []
    for i in node["choices"].size():
        var choice: Dictionary = node["choices"][i].duplicate()
        choice["choice_index"] = i
        var reason = _choice_status(choice)
        choice["available"] = reason == ""
        if reason != "":
            choice["unavailable_reason"] = reason
        choices.append(choice)
    return {
        "id": node_id,
        "speaker": node["speaker"],
        "speaker_name": characters.get(node["speaker"], {}).get("name", ""),
        "text": node["text"],
        "choices": choices,
        "is_ending": choices.is_empty(),
        "author": node["author"],
    }

# --- MCP Registration ---
func _register_mcp_capabilities() -> void:
    MCPServer.register_function(
        "vn_get_current",
        "Returns the scene the reader is on now: speaker, text, choices (with availability), story flags and the last few scenes visited.",
        { "type": "object", "properties": {}, "required": [] },
        _on_get_current,
        {},
        {
            "title": "Get Current Scene",
            "annotations": { "readOnlyHint": true, "openWorldHint": false }
        }
    )
    MCPServer.register_function(
        "vn_choose",
        "Picks a choice in the current scene and moves the story forward, like a reader clicking it.",
        {
            "type": "object",
            "properties": {
                "choice_index": { "type": "integer", "minimum": 0, "description": "0-based index from vn_get_current choices" }
            },
            "required": ["choice_index"]
        },
        _on_choose,
        {},
        {
            "title": "Choose",
            "annotations": { "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false }
        }
    )
    MCPServer.register_function(
        "vn_list_nodes",
        "Lists story nodes one page at a time (id, speaker, short preview, author). Also returns missing_targets: node ids that choices point at but nobody has written yet.",
        {
            "type": "object",
            "properties": {
                "offset": { "type": "integer", "minimum": 0, "default": 0 },
                "limit": { "type": "integer", "minimum": 1, "maximum": MAX_PAGE_SIZE, "default": 10 },
                "author": { "type": "string", "enum": ["any", "seed", "ai"], "default": "any", "description": "Only list nodes by this author" }
            },
            "required": []
        },
        _on_list_nodes,
        {},
        {
            "title": "List Story Nodes",
            "annotations": { "readOnlyHint": true, "openWorldHint": false }
        }
    )
    MCPServer.register_function(
        "vn_write_node",
        "Writes a new story node, or rewrites one the AI wrote before. Seed nodes cannot be overwritten. Read vn://writing-guide first. Read the node back as vn://node/<id>.",
        {
            "type": "object",
            "properties": {
                "id": { "type": "string", "pattern": "^[a-z0-9_]{1,40}$", "description": "Node id, often one of missing_targets" },
                "speaker": { "type": "string", "description": "Character id from vn://characters (use 'narrator' for narration)" },
                "text": { "type": "string", "maxLength": MAX_TEXT_LENGTH },
                "choices": {
                    "type": "array",
                    "maxItems": MAX_CHOICES,
                    "description": "0-4 choices. Empty means this node is an ending.",
                    "items": {
                        "type": "object",
                        "properties": {
                            "text": { "type": "string" },
                            "next": { "type": "string", "description": "Target node id. It may not exist yet." },
                            "set_flag": { "type": "string" },
                            "require_flag": { "type": "string" }
                        },
                        "required": ["text", "next"]
                    }
                }
            },
            "required": ["id", "speaker", "text", "choices"]
        },
        _on_write_node,
        {},
        {
            "title": "Write Story Node",
            "annotations": { "readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false }
        }
    )
    MCPServer.register_function(
        "vn_add_choice",
        "Adds one choice to an existing node, including seed nodes. Use it to link a new branch into the story.",
        {
            "type": "object",
            "properties": {
                "node_id": { "type": "string" },
                "text": { "type": "string" },
                "next": { "type": "string" },
                "set_flag": { "type": "string" },
                "require_flag": { "type": "string" }
            },
            "required": ["node_id", "text", "next"]
        },
        _on_add_choice,
        {},
        {
            "title": "Add Choice",
            "annotations": { "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false }
        }
    )
    MCPServer.register_function(
        "vn_add_character",
        "Adds a new speaking character that nodes can use as speaker.",
        {
            "type": "object",
            "properties": {
                "id": { "type": "string", "pattern": "^[a-z0-9_]{1,40}$" },
                "name": { "type": "string", "description": "Display name shown in the dialogue box" },
                "color": { "type": "string", "description": "Hex color for the name and portrait, e.g. #a0d070" }
            },
            "required": ["id", "name", "color"]
        },
        _on_add_character,
        {},
        {
            "title": "Add Character",
            "annotations": { "readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false }
        }
    )
    MCPServer.register_function(
        "vn_jump",
        "Moves the reader straight to any node, for play-testing a branch. Set reset to clear flags and history (a fresh playthrough).",
        {
            "type": "object",
            "properties": {
                "node_id": { "type": "string" },
                "reset": { "type": "boolean", "default": false }
            },
            "required": ["node_id"]
        },
        _on_jump,
        {},
        {
            "title": "Jump to Node",
            "annotations": { "readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false }
        }
    )
    MCPServer.register_function(
        "vn_ask_reader",
        "Asks the person using the AI client which available choice to take in the current scene (shown as a form), then takes it like vn_choose. Needs a client that can show questions (elicitation).",
        {
            "type": "object",
            "properties": {
                "question": { "type": "string", "maxLength": 200, "description": "Optional question shown above the choices." }
            },
            "required": []
        },
        _on_ask_reader,
        {},
        {
            "title": "Ask the Reader",
            "annotations": { "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false }
        }
    )
    MCPServer.register_function(
        "vn_wait_for_reader",
        "Waits until the reader picks a choice in the game window, then returns the new scene. As a task it waits as long as needed; otherwise up to timeout_seconds.",
        {
            "type": "object",
            "properties": {
                "timeout_seconds": { "type": "integer", "minimum": 1, "maximum": MAX_WAIT_SECONDS, "default": 30 }
            },
            "required": []
        },
        _on_wait_for_reader,
        {},
        {
            "title": "Wait for the Reader",
            "annotations": { "readOnlyHint": true, "openWorldHint": false },
            "taskSupport": "optional"
        }
    )

    MCPServer.register_dynamic_resource(
        GUIDE_URI,
        "Writing Guide",
        "text/markdown",
        "Tone, rules and limits for writing new story nodes.",
        func() -> String:
            return WRITING_GUIDE
    )
    MCPServer.register_dynamic_resource(
        CHARACTERS_URI,
        "Characters",
        "application/json",
        "Character ids, display names and colors that nodes can use as speaker.",
        func() -> String:
            return JSON.stringify(characters, "  ")
    )
    _register_node_template()
    MCPServer.instructions = INSTRUCTIONS

# --- Tool Callback Handlers ---
func _on_get_current(_args: Dictionary) -> Dictionary:
    return _ok(_current_view())

func _current_view() -> Dictionary:
    var view = _node_view(current_id)
    view["flags"] = flags.keys()
    view["recent_history"] = history.slice(max(0, history.size() - 5))
    return view

func _on_choose(args: Dictionary) -> Dictionary:
    var error = _choose(int(args.get("choice_index", -1)))
    if error != "":
        return _error(error)
    call_deferred("_refresh_ui")
    return _on_get_current({})

## Round 1 asks the client's user (MCPServer.input_required); round 2 takes the answer.
## The signed state remembers the scene asked about: if the story moved meanwhile,
## the reader is asked again about the new scene.
func _on_ask_reader(args: Dictionary) -> Dictionary:
    var available = []
    var choices: Array = nodes[current_id]["choices"]
    for i in choices.size():
        if _choice_status(choices[i]) == "":
            available.append({ "index": i, "text": choices[i]["text"] })
    if available.is_empty():
        return _error("No choice can be taken here (an ending, or the targets are not written yet).")
    
    var answer = MCPServer.get_input_response(args, "reader_choice")
    if answer is Dictionary and MCPServer.get_request_state(args).get("node") == current_id:
        if answer.get("action") != "accept":
            _log_message("Reader: declined to choose.")
            return _ok({ "chosen": false, "reader_action": str(answer.get("action", "")) })
        var content = answer.get("content")
        var picked = str(content.get("choice", "")) if content is Dictionary else ""
        for option in available:
            if option["text"] == picked:
                var error = _choose(option["index"])
                if error != "":
                    return _error(error)
                _log_message("Reader: picked \"%s\"." % picked)
                call_deferred("_refresh_ui")
                var view = _current_view()
                view["chosen"] = true
                return _ok(view)
    
    if not MCPServer.client_supports(args, "elicitation"):
        return _error("This client cannot show questions to its user (no elicitation). Use vn_choose, or vn_wait_for_reader for the in-game reader.")
    var question = str(args.get("question", "")).strip_edges().left(200)
    if question == "":
        var speaker = characters.get(nodes[current_id]["speaker"], {}).get("name", "Narrator")
        question = "%s: \"%s\" What happens next?" % [speaker, str(nodes[current_id]["text"]).left(160)]
    return MCPServer.input_required({
        "reader_choice": {
            "method": "elicitation/create",
            "params": {
                "message": question,
                "requestedSchema": {
                    "type": "object",
                    "properties": {
                        "choice": { "type": "string", "title": "Choice", "enum": available.map(func(o): return o["text"]) }
                    },
                    "required": ["choice"]
                }
            }
        }
    }, { "node": current_id })

## Waits for the next choice taken in the story (the reader clicking, or vn_choose).
func _on_wait_for_reader(args: Dictionary) -> Dictionary:
    var task_id = MCPServer.get_task_id(args)
    var deadline = Time.get_ticks_msec() + clampi(int(args.get("timeout_seconds", 30)), 1, MAX_WAIT_SECONDS) * 1000
    # Lambdas capture locals by value, so shared state lives in a Dictionary.
    var moved = { "from": "", "to": "" }
    var on_changed = func(from_id: String, to_id: String, how: String, _choice_index: int) -> void:
        if how == "choice" and moved["to"] == "":
            moved["from"] = from_id
            moved["to"] = to_id
    scene_changed.connect(on_changed)
    var outcome = ""
    while moved["to"] == "":
        if not MCPServer.is_request_active(args):
            outcome = "stopped"
            break
        if task_id == "" and Time.get_ticks_msec() >= deadline:
            outcome = "timeout"
            break
        if task_id != "":
            MCPServer.set_task_status_message(task_id, "Waiting for the reader at '%s'." % current_id)
        await get_tree().process_frame
    scene_changed.disconnect(on_changed)
    if outcome != "":
        return _ok({ "moved": false, "reason": outcome, "current": current_id })
    var view = _current_view()
    view["moved"] = true
    view["from"] = moved["from"]
    return _ok(view)

func _on_list_nodes(args: Dictionary) -> Dictionary:
    var offset = max(0, int(args.get("offset", 0)))
    var limit = clamp(int(args.get("limit", 10)), 1, MAX_PAGE_SIZE)
    var author = str(args.get("author", "any"))
    var ids = []
    for node_id in nodes:
        if author == "any" or nodes[node_id]["author"] == author:
            ids.append(node_id)
    var items = []
    for node_id in ids.slice(offset, offset + limit):
        var node: Dictionary = nodes[node_id]
        var preview: String = node["text"]
        if preview.length() > 80:
            preview = preview.substr(0, 77) + "..."
        items.append({
            "id": node_id,
            "speaker": node["speaker"],
            "preview": preview,
            "choices": node["choices"].size(),
            "author": node["author"],
        })
    var page = { "total": ids.size(), "offset": offset, "items": items, "missing_targets": _missing_targets() }
    if offset + limit < ids.size():
        page["next_offset"] = offset + limit
    return _ok(page)

func _on_write_node(args: Dictionary) -> Dictionary:
    var node_id = str(args.get("id", ""))
    if id_regex.search(node_id) == null:
        return _error("id must match ^[a-z0-9_]{1,40}$.")
    var existing: Dictionary = nodes.get(node_id, {})
    if not existing.is_empty() and existing["author"] == "seed":
        return _error("'%s' is a seed node and cannot be overwritten. Use vn_add_choice to branch from it." % node_id)
    if existing.is_empty() and nodes.size() >= MAX_NODES:
        return _error("The story already has the maximum of %d nodes." % MAX_NODES)
    var speaker = str(args.get("speaker", ""))
    if not characters.has(speaker):
        return _error("Unknown speaker '%s'. Known: %s. Add one with vn_add_character." % [speaker, ", ".join(characters.keys())])
    var text = str(args.get("text", "")).strip_edges()
    if text == "" or text.length() > MAX_TEXT_LENGTH:
        return _error("text must be 1-%d characters (got %d)." % [MAX_TEXT_LENGTH, text.length()])
    var raw_choices = args.get("choices", [])
    if not (raw_choices is Array) or raw_choices.size() > MAX_CHOICES:
        return _error("choices must be an array of at most %d items." % MAX_CHOICES)
    var choices = []
    for choice in raw_choices:
        var error = _validate_choice(choice)
        if error != "":
            return _error(error)
        choices.append(_clean_choice(choice))

    nodes[node_id] = { "speaker": speaker, "text": text, "choices": choices, "author": "ai" }
    node_written.emit(node_id, existing.is_empty())
    # Clients subscribed to this node get notifications/resources/updated.
    MCPServer.notify_resource_updated(NODE_URI_PREFIX + node_id)
    _log_message("Story: AI %s node '%s'." % ["wrote" if existing.is_empty() else "rewrote", node_id])
    call_deferred("_refresh_ui")

    var result = { "written": node_id, "resource": NODE_URI_PREFIX + node_id, "missing_targets": _missing_targets() }
    var dangling = []
    for choice in choices:
        if not nodes.has(choice["next"]):
            dangling.append(choice["next"])
    if not dangling.is_empty():
        result["note"] = "These targets are not written yet: %s" % ", ".join(dangling)
    return _ok(result)

func _on_add_choice(args: Dictionary) -> Dictionary:
    var node_id = str(args.get("node_id", ""))
    if not nodes.has(node_id):
        return _error("Node '%s' does not exist." % node_id)
    var choices: Array = nodes[node_id]["choices"]
    if choices.size() >= MAX_CHOICES:
        return _error("Node '%s' already has %d choices." % [node_id, MAX_CHOICES])
    var error = _validate_choice(args)
    if error != "":
        return _error(error)
    choices.append(_clean_choice(args))
    choice_added.emit(node_id, choices.size() - 1)
    MCPServer.notify_resource_updated(NODE_URI_PREFIX + node_id)
    _log_message("Story: AI added choice '%s' to '%s'." % [args["text"], node_id])
    call_deferred("_refresh_ui")
    return _ok(_node_view(node_id))

func _on_add_character(args: Dictionary) -> Dictionary:
    var char_id = str(args.get("id", ""))
    if id_regex.search(char_id) == null:
        return _error("id must match ^[a-z0-9_]{1,40}$.")
    if characters.has(char_id):
        return _error("Character '%s' already exists." % char_id)
    var color = str(args.get("color", ""))
    if not Color.html_is_valid(color):
        return _error("color must be a hex color like #a0d070.")
    characters[char_id] = { "name": str(args.get("name", char_id)), "color": color }
    character_added.emit(char_id)
    MCPServer.notify_resource_updated(CHARACTERS_URI)
    _log_message("Story: AI added character '%s'." % char_id)
    return _ok(characters[char_id])

func _on_jump(args: Dictionary) -> Dictionary:
    var error = _jump(str(args.get("node_id", "")), bool(args.get("reset", false)))
    if error != "":
        return _error(error)
    call_deferred("_refresh_ui")
    return _on_get_current({})

func _ok(data: Dictionary) -> Dictionary:
    return { "isError": false, "content": [{ "type": "text", "text": JSON.stringify(data, "  ") }] }

func _error(message: String) -> Dictionary:
    return { "isError": true, "content": [{ "type": "text", "text": message }] }

# --- Human UI ---
func _setup_ui() -> void:
    set_anchors_preset(Control.PRESET_FULL_RECT)

    var bg = ColorRect.new()
    bg.color = Color(0.07, 0.1, 0.16)
    bg.set_anchors_preset(Control.PRESET_FULL_RECT)
    add_child(bg)

    var root = HBoxContainer.new()
    root.set_anchors_preset(Control.PRESET_FULL_RECT)
    root.add_theme_constant_override("separation", 0)
    add_child(root)

    var stage_margin = MarginContainer.new()
    stage_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    for side in ["left", "right", "top", "bottom"]:
        stage_margin.add_theme_constant_override("margin_" + side, 24)
    root.add_child(stage_margin)

    var stage = VBoxContainer.new()
    stage.add_theme_constant_override("separation", 12)
    stage_margin.add_child(stage)

    var story_title = Label.new()
    story_title.text = "The Dark Lamp at Gull Point"
    story_title.add_theme_font_size_override("font_size", 26)
    story_title.add_theme_color_override("font_color", Color(0.95, 0.76, 0.31))
    stage.add_child(story_title)

    # Portrait: a colored card with the speaker's initial. It stands on the
    # dialogue box and shrinks when a long scene needs the room.
    var portrait_row = Control.new()
    portrait_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
    portrait_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
    stage.add_child(portrait_row)
    portrait = ColorRect.new()
    portrait.size = PORTRAIT_SIZE
    portrait_row.add_child(portrait)
    portrait_row.resized.connect(func():
        var fit = clampf(portrait_row.size.y / PORTRAIT_SIZE.y, 0.3, 1.0)
        portrait.scale = Vector2.ONE * fit
        portrait.position = Vector2((portrait_row.size.x - PORTRAIT_SIZE.x * fit) * 0.5, portrait_row.size.y - PORTRAIT_SIZE.y * fit))
    portrait_letter = Label.new()
    portrait_letter.set_anchors_preset(Control.PRESET_FULL_RECT)
    portrait_letter.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    portrait_letter.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    portrait_letter.add_theme_font_size_override("font_size", 72)
    portrait_letter.add_theme_color_override("font_color", Color(0.07, 0.1, 0.16))
    portrait.add_child(portrait_letter)

    # Dialogue box: header (speaker, author tag), text, then choices or the end row.
    dialogue_box = PanelContainer.new()
    var box_style = StyleBoxFlat.new()
    box_style.bg_color = Color(0.03, 0.05, 0.09, 0.92)
    box_style.border_color = Color(0.3, 0.38, 0.5)
    box_style.set_border_width_all(1)
    box_style.set_corner_radius_all(10)
    box_style.set_content_margin_all(16)
    dialogue_box.add_theme_stylebox_override("panel", box_style)
    stage.add_child(dialogue_box)

    var box_content = VBoxContainer.new()
    box_content.add_theme_constant_override("separation", 8)
    dialogue_box.add_child(box_content)

    var header = HBoxContainer.new()
    box_content.add_child(header)
    speaker_label = Label.new()
    speaker_label.add_theme_font_size_override("font_size", 20)
    speaker_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    header.add_child(speaker_label)
    author_tag = Label.new()
    author_tag.text = "written by AI"
    author_tag.add_theme_font_size_override("font_size", 13)
    author_tag.add_theme_color_override("font_color", AI_COLOR)
    author_tag.size_flags_horizontal = Control.SIZE_SHRINK_END | Control.SIZE_EXPAND
    author_tag.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    header.add_child(author_tag)

    text_label = RichTextLabel.new()
    text_label.fit_content = true
    text_label.custom_minimum_size = Vector2(0, 70)
    text_label.add_theme_font_size_override("normal_font_size", 18)
    box_content.add_child(text_label)

    choice_box = VBoxContainer.new()
    choice_box.add_theme_constant_override("separation", 6)
    box_content.add_child(choice_box)

    # Shown instead of the choices at an ending. Built once; _refresh_ui() shows it.
    end_row = HBoxContainer.new()
    end_row.add_theme_constant_override("separation", 16)
    box_content.add_child(end_row)
    end_label = Label.new()
    end_label.text = "~ The End ~"
    end_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    end_label.add_theme_font_size_override("font_size", 20)
    end_label.add_theme_color_override("font_color", Color(0.95, 0.76, 0.31))
    end_row.add_child(end_label)
    restart_button = Button.new()
    restart_button.text = "Read again from the start"
    restart_button.pressed.connect(func(): _human_action(_jump(START_NODE, true)))
    end_row.add_child(restart_button)

    # Sidebar: MCP view of the story
    var sidebar_bg = PanelContainer.new()
    sidebar_bg.custom_minimum_size = Vector2(340, 0)
    var side_style = StyleBoxFlat.new()
    side_style.bg_color = Color(0.04, 0.05, 0.08)
    side_style.set_content_margin_all(14)
    sidebar_bg.add_theme_stylebox_override("panel", side_style)
    root.add_child(sidebar_bg)

    var sidebar = VBoxContainer.new()
    sidebar.add_theme_constant_override("separation", 8)
    sidebar_bg.add_child(sidebar)

    var title = Label.new()
    title.text = "MCP: AI Co-Writer"
    title.add_theme_font_size_override("font_size", 18)
    title.add_theme_color_override("font_color", Color(0.95, 0.76, 0.31))
    sidebar.add_child(title)

    # Story stats: one name and one value node per row.
    var stats = GridContainer.new()
    stats.columns = 2
    stats.add_theme_constant_override("h_separation", 10)
    stats.add_theme_constant_override("v_separation", 6)
    sidebar.add_child(stats)
    scene_value = _add_stat(stats, "Scene", Label.new())
    nodes_value = _add_stat(stats, "Nodes", Label.new())
    flag_chips = _add_stat(stats, "Flags", HFlowContainer.new())
    missing_chips = _add_stat(stats, "Not written", HFlowContainer.new())
    for flow in [flag_chips, missing_chips]:
        flow.add_theme_constant_override("h_separation", 6)
        flow.add_theme_constant_override("v_separation", 4)
        var none = Label.new()
        none.name = "None"
        none.text = "none"
        none.add_theme_color_override("font_color", DIM_TEXT)
        flow.add_child(none)

    log_text = RichTextLabel.new()
    log_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
    log_text.scroll_following = true
    log_text.add_theme_font_size_override("normal_font_size", 12)
    sidebar.add_child(log_text)
    if mold_skin:
        sidebar.add_child(MoldSkins.make_credit_label())

func _add_stat(grid: GridContainer, stat_name: String, value: Control) -> Control:
    var name_label = Label.new()
    name_label.text = stat_name
    name_label.add_theme_color_override("font_color", DIM_TEXT)
    grid.add_child(name_label)
    value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    if value is Label:
        value.add_theme_color_override("font_color", Color(0.56, 0.82, 0.62))
    grid.add_child(value)
    return value

func _refresh_ui() -> void:
    if text_label == null:
        return
    var node: Dictionary = nodes[current_id]
    var speaker: Dictionary = characters.get(node["speaker"], { "name": node["speaker"], "color": "#ffffff" })
    var color = Color.html(speaker["color"])

    portrait.visible = speaker["name"] != ""
    portrait_letter.text = speaker["name"].substr(0, 1)
    portrait.color = color
    # Narration has no speaker: hide the name line instead of showing a placeholder.
    speaker_label.visible = speaker["name"] != ""
    speaker_label.text = speaker["name"]
    speaker_label.add_theme_color_override("font_color", color)
    author_tag.visible = node["author"] == "ai"
    text_label.text = node["text"]
    if mold_skin:
        # After the plain styling, so the skin can restyle the portrait and name.
        mold_skin.update_scene(current_id, node, speaker)

    # Typewriter effect only when the scene changes, not on every refresh.
    if shown_id != current_id:
        shown_id = current_id
        var duration = 0.02 * node["text"].length()
        text_label.visible_ratio = 0.0
        if mold_skin:
            mold_skin.reveal_text(text_label, duration)
        else:
            create_tween().tween_property(text_label, "visible_ratio", 1.0, duration)

    var choices: Array = node["choices"]
    end_row.visible = choices.is_empty()
    _sync_choice_slots(choices)

    var ai_count = 0
    for node_id in nodes:
        if nodes[node_id]["author"] == "ai":
            ai_count += 1
    scene_value.text = current_id
    nodes_value.text = "%d of %d (%d by AI)" % [nodes.size(), MAX_NODES, ai_count]
    _sync_chips(flag_chips, flags.keys(), "flag")
    _sync_chips(missing_chips, _missing_targets(), "missing")

# Keeps one slot per choice on screen, matched by scene, index, text and target,
# so a choice's view lives as long as the choice is shown. Views that stay only
# update their status (a target gets written, a flag gets set); views for a
# scene the reader left are released.
func _sync_choice_slots(choices: Array) -> void:
    var keys = []
    for i in choices.size():
        keys.append("%s|%d|%s|%s" % [current_id, i, choices[i]["text"], choices[i]["next"]])
    var kept = {}
    for slot in choice_box.get_children():
        if slot.get_meta("key") in keys:
            kept[slot.get_meta("key")] = slot
            continue
        # Leave the tree now, so the order below matches the choices.
        var view = slot.get_node_or_null("ChoiceView")
        if view and mold_skin:
            mold_skin.release_choice(view)
        choice_box.remove_child(slot)
        slot.queue_free()
    for i in choices.size():
        var reason = _choice_status(choices[i])
        var slot: Control = kept.get(keys[i])
        if slot == null:
            slot = _make_choice_slot(choices[i], i, reason)
            slot.set_meta("key", keys[i])
            choice_box.add_child(slot)
        else:
            _set_choice_status(slot, choices[i], reason)
        choice_box.move_child(slot, i)

# A choice is a slot that the choice list positions, holding a free "ChoiceView"
# button, so a skin can lift or slide the view without the container resetting
# it. The view keeps each part in its own node:
#   ChoiceView/Content/Number, ChoiceView/Content/Text,
#   ChoiceView/Content/Status (why the choice cannot be taken; hidden when it can)
# The slot's meta "scene" and "index" say which choice it shows.
func _make_choice_slot(choice: Dictionary, index: int, reason: String) -> Control:
    var slot = Control.new()
    slot.custom_minimum_size = Vector2(0, CHOICE_MIN_HEIGHT)
    slot.mouse_filter = Control.MOUSE_FILTER_IGNORE
    slot.set_meta("scene", current_id)
    slot.set_meta("index", index)
    var view = Button.new()
    view.name = "ChoiceView"
    view.set_anchors_preset(Control.PRESET_FULL_RECT)
    view.pressed.connect(func(): _human_action(_choose(index)))
    slot.add_child(view)
    var content = HBoxContainer.new()
    content.name = "Content"
    content.mouse_filter = Control.MOUSE_FILTER_IGNORE
    content.set_anchors_preset(Control.PRESET_FULL_RECT)
    content.offset_left = CHOICE_PADDING.x
    content.offset_right = -CHOICE_PADDING.x
    content.add_theme_constant_override("separation", 10)
    view.add_child(content)
    var number = Label.new()
    number.name = "Number"
    number.text = "%d." % (index + 1)
    number.custom_minimum_size = Vector2(22, 0)
    number.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    number.add_theme_color_override("font_color", DIM_TEXT)
    content.add_child(number)
    var text = Label.new()
    text.name = "Text"
    text.text = choice["text"]
    text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    text.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    content.add_child(text)
    var status = Label.new()
    status.name = "Status"
    status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    status.add_theme_font_size_override("font_size", 13)
    status.add_theme_color_override("font_color", DIM_TEXT)
    content.add_child(status)
    _show_choice_status(view, reason)
    slot.resized.connect(_fit_choice_slot.bind(slot))
    if mold_skin:
        mold_skin.decorate_choice(view, choice, reason)
    return slot

func _set_choice_status(slot: Control, choice: Dictionary, reason: String) -> void:
    # The view is gone while a skin animates a chosen choice out.
    var view = slot.get_node_or_null("ChoiceView")
    if view == null or view.get_node("Content/Status").text == reason:
        return
    _show_choice_status(view, reason)
    _fit_choice_slot(slot)
    if mold_skin:
        mold_skin.update_choice(view, choice, reason)

func _show_choice_status(view: Button, reason: String) -> void:
    var status: Label = view.get_node("Content/Status")
    status.text = reason
    status.visible = reason != ""
    view.disabled = reason != ""
    view.get_node("Content/Text").modulate.a = 1.0 if reason == "" else 0.55

# Long choice text wraps; grow the slot so every line fits at its current width.
func _fit_choice_slot(slot: Control) -> void:
    var view = slot.get_node_or_null("ChoiceView")
    if view == null or slot.size.x <= 0:
        return
    var text: Label = view.get_node("Content/Text")
    var status: Label = view.get_node("Content/Status")
    var width = slot.size.x - CHOICE_PADDING.x * 2 - 22 - 10
    if status.visible:
        width -= status.get_minimum_size().x + 10
    var font_size = text.get_theme_font_size("font_size")
    var lines = text.get_theme_font("font").get_multiline_string_size(text.text, HORIZONTAL_ALIGNMENT_LEFT, maxf(width, 40), font_size)
    var height = maxf(CHOICE_MIN_HEIGHT, lines.y + CHOICE_PADDING.y * 2)
    if not is_equal_approx(slot.custom_minimum_size.y, height):
        slot.custom_minimum_size.y = height

# Keeps one chip per name in `flow`, so a chip lives as long as its flag is set
# or its node is missing. `kind` is "flag" or "missing". The "None" label shows
# while there are no chips.
func _sync_chips(flow: HFlowContainer, names: Array, kind: String) -> void:
    var shown = []
    for chip in flow.get_children():
        if not chip.has_meta("chip"):
            continue
        if chip.get_meta("chip") in names:
            shown.append(chip.get_meta("chip"))
            continue
        if mold_skin:
            mold_skin.release_chip(chip, kind) # The skin takes the chip out and frees it.
        else:
            flow.remove_child(chip)
            chip.queue_free()
    for chip_name in names:
        if chip_name in shown:
            continue
        var chip = _make_chip_label(chip_name)
        chip.set_meta("chip", chip_name)
        flow.add_child(chip)
        if mold_skin:
            mold_skin.decorate_chip(chip, kind)
    flow.get_node("None").visible = names.is_empty()

func _make_chip_label(text: String) -> Label:
    var chip = Label.new()
    chip.text = text
    chip.add_theme_font_size_override("font_size", 13)
    var style = StyleBoxFlat.new()
    style.bg_color = Color(0.12, 0.14, 0.2)
    style.set_corner_radius_all(9)
    style.content_margin_left = 8
    style.content_margin_right = 8
    style.content_margin_top = 1
    style.content_margin_bottom = 1
    chip.add_theme_stylebox_override("normal", style)
    return chip

func _human_action(error: String) -> void:
    if error != "":
        _log_message("Error: " + error)
    call_deferred("_refresh_ui")

func _log_message(msg: String) -> void:
    print("[Gull Point] ", msg)
    if log_text:
        var time = Time.get_time_string_from_system()
        log_text.append_text("[%s] %s\n" % [time, msg])

func _on_mcp_tool_called(tool_name: String, arguments: Dictionary, response: Dictionary) -> void:
    if tool_name.begins_with("vn_"):
        var shown_args = arguments.duplicate()
        shown_args.erase("_meta")
        var status = "Error" if response.get("isError", false) else "OK"
        var arg_text = JSON.stringify(shown_args)
        if arg_text.length() > 120:
            arg_text = arg_text.substr(0, 117) + "..."
        _log_message("AI Call: %s %s -> %s" % [tool_name, arg_text, status])
