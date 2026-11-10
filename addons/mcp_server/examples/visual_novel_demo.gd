extends Control

# Visual novel ("The Dark Lamp at Gull Point") where the AI is a co-writer.
# The story is a graph of nodes. A human reads and picks choices; the AI can
# read the story, play it, and write new nodes at runtime. Every story node is
# also an MCP resource (vn://node/<id>), so writing a node sends
# notifications/resources/list_changed and the client sees the new page.
# The seed story leaves some choices pointing at unwritten nodes on purpose.

# Optional MoldGodot visuals; plain visuals are used when Mold is not installed.
const MoldSkins = preload("res://addons/mcp_server/examples/mold_skins/mold_skins.gd")
const MOLD_SKIN_PATH = "res://addons/mcp_server/examples/mold_skins/visual_novel_mold_skin.gd"

const START_NODE = "start"
const MAX_NODES = 60 # Caps the resource list so it cannot flood the client context.
const MAX_CHOICES = 4
const MAX_TEXT_LENGTH = 400
const MAX_PAGE_SIZE = 20
const NODE_URI_PREFIX = "vn://node/"
const CHARACTERS_URI = "vn://characters"
const GUIDE_URI = "vn://writing-guide"
const TOOL_NAMES = ["vn_get_current", "vn_choose", "vn_list_nodes", "vn_write_node", "vn_add_choice", "vn_add_character", "vn_jump"]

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
var portrait: ColorRect
var portrait_letter: Label
var speaker_label: Label
var text_label: RichTextLabel
var choice_box: VBoxContainer
var stats_label: Label
var log_text: RichTextLabel
var shown_id: String = ""
var dialogue_box: PanelContainer
var mold_skin = null # Duck-typed; see mold_skins/visual_novel_mold_skin.gd

func _ready() -> void:
    id_regex.compile("^[a-z0-9_]{1,40}$")
    _load_seed_story()
    mold_skin = MoldSkins.create_skin(MOLD_SKIN_PATH)
    _setup_ui()
    if mold_skin:
        mold_skin.setup(self, dialogue_box)
    MCPServer.tool_called.connect(_on_mcp_tool_called)
    _register_mcp_capabilities()
    _log_message("System: Story ready with %d nodes. Ask the AI to write the missing scenes." % nodes.size())
    _refresh_ui()

func _exit_tree() -> void:
    for tool_name in TOOL_NAMES:
        MCPServer.unregister_tool_name(tool_name)
    MCPServer.unregister_resource_uri(CHARACTERS_URI)
    MCPServer.unregister_resource_uri(GUIDE_URI)
    for node_id in nodes:
        MCPServer.unregister_resource_uri(NODE_URI_PREFIX + node_id)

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
    if choice.has("set_flag"):
        flags[choice["set_flag"]] = true
    history.append(current_id)
    current_id = choice["next"]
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
    current_id = node_id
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

func _register_node_resource(node_id: String) -> void:
    MCPServer.register_dynamic_resource(
        NODE_URI_PREFIX + node_id,
        "Story node: %s" % node_id,
        "application/json",
        "One scene of the story: speaker, text and choices.",
        func() -> String:
            return JSON.stringify(_node_view(node_id), "  ")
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
        _on_get_current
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
        _on_choose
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
        _on_list_nodes
    )
    MCPServer.register_function(
        "vn_write_node",
        "Writes a new story node, or rewrites one the AI wrote before. Seed nodes cannot be overwritten. Read vn://writing-guide first. The node becomes the resource vn://node/<id>.",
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
        _on_write_node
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
        _on_add_choice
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
        _on_add_character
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
        _on_jump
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
    for node_id in nodes:
        _register_node_resource(node_id)

# --- Tool Callback Handlers ---
func _on_get_current(_args: Dictionary) -> Dictionary:
    var view = _node_view(current_id)
    view["flags"] = flags.keys()
    view["recent_history"] = history.slice(max(0, history.size() - 5))
    return _ok(view)

func _on_choose(args: Dictionary) -> Dictionary:
    var error = _choose(int(args.get("choice_index", -1)))
    if error != "":
        return _error(error)
    call_deferred("_refresh_ui")
    return _on_get_current({})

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
    if existing.is_empty():
        # A new resource: the client gets notifications/resources/list_changed.
        call_deferred("_register_node_resource", node_id)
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

    # Portrait: a colored card with the speaker's initial.
    var portrait_row = CenterContainer.new()
    portrait_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
    stage.add_child(portrait_row)
    portrait = ColorRect.new()
    portrait.custom_minimum_size = Vector2(160, 200)
    portrait_row.add_child(portrait)
    portrait_letter = Label.new()
    portrait_letter.set_anchors_preset(Control.PRESET_FULL_RECT)
    portrait_letter.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    portrait_letter.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    portrait_letter.add_theme_font_size_override("font_size", 72)
    portrait_letter.add_theme_color_override("font_color", Color(0.07, 0.1, 0.16))
    portrait.add_child(portrait_letter)

    # Dialogue box
    var box = PanelContainer.new()
    var box_style = StyleBoxFlat.new()
    box_style.bg_color = Color(0.03, 0.05, 0.09, 0.92)
    box_style.border_color = Color(0.3, 0.38, 0.5)
    box_style.set_border_width_all(1)
    box_style.set_corner_radius_all(10)
    box_style.set_content_margin_all(16)
    box.add_theme_stylebox_override("panel", box_style)
    stage.add_child(box)
    dialogue_box = box

    var box_content = VBoxContainer.new()
    box_content.add_theme_constant_override("separation", 8)
    box.add_child(box_content)

    speaker_label = Label.new()
    speaker_label.add_theme_font_size_override("font_size", 20)
    box_content.add_child(speaker_label)

    text_label = RichTextLabel.new()
    text_label.fit_content = true
    text_label.custom_minimum_size = Vector2(0, 70)
    text_label.add_theme_font_size_override("normal_font_size", 18)
    box_content.add_child(text_label)

    choice_box = VBoxContainer.new()
    choice_box.add_theme_constant_override("separation", 6)
    box_content.add_child(choice_box)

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

    stats_label = Label.new()
    stats_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    stats_label.add_theme_color_override("font_color", Color(0.56, 0.82, 0.62))
    sidebar.add_child(stats_label)

    log_text = RichTextLabel.new()
    log_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
    log_text.scroll_following = true
    log_text.add_theme_font_size_override("normal_font_size", 12)
    sidebar.add_child(log_text)
    if mold_skin:
        sidebar.add_child(MoldSkins.make_credit_label())

func _refresh_ui() -> void:
    if text_label == null:
        return
    var node: Dictionary = nodes[current_id]
    var speaker: Dictionary = characters.get(node["speaker"], { "name": node["speaker"], "color": "#ffffff" })
    var color = Color.html(speaker["color"])

    portrait.visible = speaker["name"] != ""
    portrait_letter.text = speaker["name"].substr(0, 1)
    if mold_skin:
        mold_skin.show_speaker(node["speaker"], speaker)
        # The lighthouse lamp comes back on when a branch reaches an ending.
        mold_skin.set_lamp_lit(node["choices"].is_empty())
    else:
        portrait.color = color
    # Narration has no speaker: hide the name line instead of showing a placeholder.
    speaker_label.visible = speaker["name"] != ""
    speaker_label.text = speaker["name"]
    speaker_label.add_theme_color_override("font_color", color)
    text_label.text = node["text"]

    # Typewriter effect only when the scene changes, not on every refresh.
    if shown_id != current_id:
        shown_id = current_id
        text_label.visible_ratio = 0.0
        create_tween().tween_property(text_label, "visible_ratio", 1.0, 0.02 * node["text"].length())

    for child in choice_box.get_children():
        child.queue_free()
    var choices: Array = node["choices"]
    if choices.is_empty():
        var end_label = Label.new()
        end_label.text = "~ The End ~"
        end_label.add_theme_color_override("font_color", Color(0.95, 0.76, 0.31))
        choice_box.add_child(end_label)
        var restart = Button.new()
        restart.text = "Read again from the start"
        restart.pressed.connect(func(): _human_action(_jump(START_NODE, true)))
        choice_box.add_child(restart)
    for i in choices.size():
        var btn = Button.new()
        var reason = _choice_status(choices[i])
        btn.text = choices[i]["text"] if reason == "" else "%s  (%s)" % [choices[i]["text"], reason]
        btn.disabled = reason != ""
        btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
        btn.pressed.connect(func(): _human_action(_choose(i)))
        choice_box.add_child(btn)

    var ai_count = 0
    for node_id in nodes:
        if nodes[node_id]["author"] == "ai":
            ai_count += 1
    var missing = _missing_targets()
    stats_label.text = "Scene: %s\nNodes: %d (AI-written: %d, max %d)\nFlags: %s\nNot written yet: %s" % [
        current_id, nodes.size(), ai_count, MAX_NODES,
        ", ".join(flags.keys()) if not flags.is_empty() else "none",
        ", ".join(missing) if not missing.is_empty() else "none"]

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
