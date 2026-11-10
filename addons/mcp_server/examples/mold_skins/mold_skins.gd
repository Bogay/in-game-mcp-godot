extends RefCounted

# Optional MoldGodot visuals for the example scenes.
#
# Mold (https://dkliao.itch.io/mold) is non-commercial and must not be
# redistributed, so this repo does not ship it. When `res://addons/mold/` is
# present, the demos load a skin script from this folder; otherwise they keep
# their plain built-in visuals.
#
# Rules for skin scripts, so a checkout without Mold still runs cleanly:
# - Only this loader may load them, at runtime, never via preload or a type hint.
# - No `class_name`; demos call them through duck-typed methods.

const MOLD_PROBE_PATH = "res://addons/mold/ui/mold_ui_layer.gd"
const CREDIT_TEXT = "Visuals made with Mold by DK Liao (Chosen Concept)\ndkliao.itch.io/mold  #MadeWithMold"

static var _scripts: Dictionary = {}

static func is_available() -> bool:
    # Check a script, not plugin.cfg: plugin.cfg is not included in exports.
    return ResourceLoader.exists(MOLD_PROBE_PATH)

# Returns a new skin instance, or null when Mold or the skin cannot be used.
static func create_skin(skin_path: String) -> Object:
    if not _scripts.has(skin_path):
        _scripts[skin_path] = _load_skin_script(skin_path)
    var script: Script = _scripts[skin_path]
    return script.new() if script != null else null

static func _load_skin_script(skin_path: String) -> Script:
    if not is_available():
        print("[Mold Skins] Mold not installed; using plain visuals. Get it at https://dkliao.itch.io/mold")
        return null
    var script = load(skin_path)
    if script == null or not script.can_instantiate():
        push_warning("[Mold Skins] Mold is installed but '%s' failed to load; using plain visuals." % skin_path)
        return null
    print("[Mold Skins] Using Mold visuals: ", skin_path.get_file())
    return script

static func make_credit_label() -> Label:
    var label = Label.new()
    label.text = CREDIT_TEXT
    label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    label.add_theme_font_size_override("font_size", 11)
    label.add_theme_color_override("font_color", Color(0.62, 0.58, 0.7))
    return label
