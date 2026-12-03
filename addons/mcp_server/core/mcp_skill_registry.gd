extends RefCounted

## Agent Skills served over MCP (io.modelcontextprotocol/skills, SEP-2640).
## A skill is a folder with a SKILL.md (YAML frontmatter with name and description)
## and optional supporting files. Every file is a resource:
##     skill://<prefix>/<name>/<file path>
## Sources:
##   - a folder under res:// (add_directory): files are read once and digested,
##   - files in memory (add_files),
##   - a callback that builds the files on every read (add_dynamic; entry says "dynamic").
## Exported games only contain res:// files that Godot imports or that match the export
## filter, so add "*.md" (and your other skill file types) to the export's include filter.

signal changed()

const EXTENSION_ID := "io.modelcontextprotocol/skills"
const SKILL_FILE := "SKILL.md"
## Spec limits per skill.
const MAX_FILES := 512
const MAX_TOTAL_BYTES := 16777216
const LIST_PAGE_SIZE := 50
const DIRECTORY_PAGE_SIZE := 100
const DIRECTORY_MIME := "inode/directory"

const TEXT_MIME_TYPES := {
    "md": "text/markdown", "txt": "text/plain", "json": "application/json", "csv": "text/csv",
    "yaml": "application/yaml", "yml": "application/yaml", "gd": "text/x-gdscript", "cs": "text/x-csharp",
    "py": "text/x-python", "sh": "text/x-shellscript", "js": "text/javascript", "html": "text/html",
}
const BINARY_MIME_TYPES := { "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp", "svg": "image/svg+xml" }

class Skill extends RefCounted:
    var path: String                 # "<prefix>/<name>" or "<name>"
    var frontmatter: Dictionary
    var files: Dictionary = {}       # relative path -> PackedByteArray (static skills)
    var digests: Dictionary = {}     # relative path -> { "digest": String, "size": int }
    var build: Callable              # dynamic skills: func() -> Dictionary of relative path -> String | PackedByteArray

    func is_dynamic() -> bool:
        return build.is_valid()

## skill path -> Skill, in registration order.
var skills: Dictionary = {}
var _name_regex := RegEx.create_from_string("^[a-z0-9]+(-[a-z0-9]+)*$")

## Registers the skill in a res:// folder that holds a SKILL.md. Returns the skill path or "".
func add_directory(res_dir: String, prefix: String = "") -> String:
    var files := {}
    var problem := _read_tree(res_dir.trim_suffix("/"), "", files)
    if problem != "":
        push_error("[MCP Skills] %s: %s" % [res_dir, problem])
        return ""
    return add_files(prefix, files, res_dir.trim_suffix("/").get_file())

## Registers every direct subfolder of res_dir that holds a SKILL.md. Returns how many.
func add_directories_in(res_dir: String, prefix: String = "") -> int:
    var count := 0
    for sub in DirAccess.get_directories_at(res_dir):
        var dir := res_dir.trim_suffix("/") + "/" + sub
        if FileAccess.file_exists(dir + "/" + SKILL_FILE) and add_directory(dir, prefix) != "":
            count += 1
    return count

## Registers a skill from memory: files maps relative paths ("SKILL.md", "references/x.md")
## to String or PackedByteArray. expected_name (optional) must match the frontmatter name.
func add_files(prefix: String, files: Dictionary, expected_name: String = "") -> String:
    var skill := Skill.new()
    for rel in files:
        var content = files[rel]
        skill.files[str(rel)] = content.to_utf8_buffer() if content is String else content
    var problem := _setup(skill, prefix, expected_name)
    if problem == "":
        problem = _check_limits(skill)
    if problem != "":
        push_error("[MCP Skills] Skill not registered: %s" % problem)
        return ""
    for rel in skill.files:
        skill.digests[rel] = { "digest": _digest(skill.files[rel]), "size": skill.files[rel].size() }
    skills[skill.path] = skill
    changed.emit()
    return skill.path

## Registers a skill whose files are generated on every read (build: func() -> Dictionary).
## Its entry carries resources: "dynamic", so clients cannot verify it; prefer static skills.
func add_dynamic(prefix: String, build: Callable) -> String:
    var skill := Skill.new()
    skill.build = build
    var problem := _setup(skill, prefix, "")
    if problem != "":
        push_error("[MCP Skills] Dynamic skill not registered: %s" % problem)
        return ""
    skills[skill.path] = skill
    changed.emit()
    return skill.path

func remove(skill_path: String) -> void:
    if skills.erase(skill_path):
        changed.emit()

## skills/list page: { "skills": Array, "nextCursor": String } or {} for a bad cursor.
func list_page(cursor: Variant) -> Dictionary:
    var offset := 0
    if cursor is String and cursor != "":
        if not cursor.is_valid_int() or int(cursor) < 0:
            return {}
        offset = int(cursor)
    var all: Array = skills.values()
    var page: Array = []
    for i in range(offset, mini(offset + LIST_PAGE_SIZE, all.size())):
        page.append(entry(all[i]))
    return { "skills": page, "nextCursor": str(offset + LIST_PAGE_SIZE) if offset + LIST_PAGE_SIZE < all.size() else "" }

## The skill whose SKILL.md has this URI, or null.
func find_by_uri(uri: String) -> Skill:
    if not uri.begins_with("skill://") or not uri.ends_with("/" + SKILL_FILE):
        return null
    return skills.get(uri.trim_prefix("skill://").trim_suffix("/" + SKILL_FILE))

## The Skill entry of skills/list and skills/get.
func entry(skill: Skill) -> Dictionary:
    var out := { "uri": _uri(skill, SKILL_FILE), "frontmatter": _current_frontmatter(skill) }
    if skill.is_dynamic():
        out["resources"] = "dynamic"
    else:
        var resources: Array = []
        for rel in skill.files:
            resources.append({ "uri": _uri(skill, rel), "digest": skill.digests[rel]["digest"], "size": skill.digests[rel]["size"] })
        out["resources"] = resources
    return out

## resources/list entries: one per SKILL.md.
func resource_manifests() -> Array:
    var out: Array = []
    for skill in skills.values():
        var frontmatter := _current_frontmatter(skill)
        out.append({
            "uri": _uri(skill, SKILL_FILE),
            "name": str(frontmatter.get("name", "")),
            "description": str(frontmatter.get("description", "")),
            "mimeType": "text/markdown",
        })
    return out

## resources/read contents for a skill file, or [] when it is not one.
func read(uri: String) -> Array:
    var located := _locate(uri)
    if located.is_empty():
        return []
    var files := _files(located["skill"])
    var rel: String = located["rel"]
    if not files.has(rel):
        return []
    var bytes: PackedByteArray = files[rel]
    var extension := rel.get_extension().to_lower()
    if TEXT_MIME_TYPES.has(extension) or rel == SKILL_FILE:
        return [{ "uri": uri, "mimeType": TEXT_MIME_TYPES.get(extension, "text/markdown"), "text": bytes.get_string_from_utf8() }]
    return [{ "uri": uri, "mimeType": BINARY_MIME_TYPES.get(extension, "application/octet-stream"), "blob": Marshalls.raw_to_base64(bytes) }]

## resources/directory/read: direct children of a directory under skill://.
## Returns { "resources": Array, "nextCursor": String } or { "error": String }.
func read_directory(uri: String, cursor: Variant) -> Dictionary:
    if not uri.begins_with("skill://") or uri.ends_with("/"):
        return { "error": "%s is not a directory resource" % uri }
    var dir_path := uri.trim_prefix("skill://")
    var children := {}   # child path -> is_directory
    var found := false
    for skill in skills.values():
        for rel in _files(skill):
            var full: String = skill.path + "/" + rel
            if full == dir_path:
                return { "error": "%s is not a directory resource" % uri }
            if not full.begins_with(dir_path + "/"):
                continue
            found = true
            var rest := full.substr(dir_path.length() + 1)
            var slash := rest.find("/")
            if slash == -1:
                children[rest] = false
            else:
                children[rest.substr(0, slash)] = true
    if not found:
        return { "error": "No directory is served at %s" % uri }
    var offset := 0
    if cursor is String and cursor != "":
        if not cursor.is_valid_int() or int(cursor) < 0:
            return { "error": "Invalid cursor" }
        offset = int(cursor)
    var names: Array = children.keys()
    names.sort()
    var resources: Array = []
    for i in range(offset, mini(offset + DIRECTORY_PAGE_SIZE, names.size())):
        var child_name: String = names[i]
        var child_uri := uri + "/" + child_name
        if children[child_name]:
            resources.append({ "uri": child_uri, "name": child_name, "mimeType": DIRECTORY_MIME })
        else:
            var extension := child_name.get_extension().to_lower()
            resources.append({ "uri": child_uri, "name": child_name,
                "mimeType": TEXT_MIME_TYPES.get(extension, BINARY_MIME_TYPES.get(extension, "application/octet-stream")) })
    var next := str(offset + DIRECTORY_PAGE_SIZE) if offset + DIRECTORY_PAGE_SIZE < names.size() else ""
    return { "resources": resources, "nextCursor": next }

# --- Internals ---

func _setup(skill: Skill, prefix: String, expected_name: String) -> String:
    var files := _files(skill)
    if not files.has(SKILL_FILE):
        return "no SKILL.md"
    var frontmatter = parse_frontmatter(files[SKILL_FILE].get_string_from_utf8())
    if frontmatter is String:
        return "SKILL.md frontmatter: " + frontmatter
    var skill_name := str(frontmatter.get("name", ""))
    if not (frontmatter.get("description") is String) or frontmatter["description"] == "":
        return "SKILL.md frontmatter needs a description"
    if skill_name.length() > 64 or _name_regex.search(skill_name) == null:
        return "name '%s' must be 1-64 lowercase letters, digits and single hyphens" % skill_name
    if expected_name != "" and expected_name != skill_name:
        return "the folder '%s' must have the skill's name '%s'" % [expected_name, skill_name]
    var clean_prefix := prefix.strip_edges().trim_prefix("/").trim_suffix("/")
    skill.path = skill_name if clean_prefix == "" else clean_prefix + "/" + skill_name
    skill.frontmatter = frontmatter
    return ""

func _check_limits(skill: Skill) -> String:
    if skill.files.size() > MAX_FILES:
        return "%s has %d files (limit %d)" % [skill.path, skill.files.size(), MAX_FILES]
    var total := 0
    for rel in skill.files:
        total += skill.files[rel].size()
    if total > MAX_TOTAL_BYTES:
        return "%s is %d bytes (limit %d)" % [skill.path, total, MAX_TOTAL_BYTES]
    return ""

## Relative path -> bytes. Dynamic skills are built now.
func _files(skill: Skill) -> Dictionary:
    if not skill.is_dynamic():
        return skill.files
    var built = skill.build.call()
    var out := {}
    if built is Dictionary:
        for rel in built:
            var content = built[rel]
            out[str(rel)] = content.to_utf8_buffer() if content is String else content
    return out

func _current_frontmatter(skill: Skill) -> Dictionary:
    if not skill.is_dynamic():
        return skill.frontmatter
    var files := _files(skill)
    var parsed = parse_frontmatter(files.get(SKILL_FILE, PackedByteArray()).get_string_from_utf8())
    return parsed if parsed is Dictionary else skill.frontmatter

## { "skill": Skill, "rel": String } for a skill:// file URI, or {}.
func _locate(uri: String) -> Dictionary:
    if not uri.begins_with("skill://"):
        return {}
    var path := uri.trim_prefix("skill://")
    for skill_path in skills:
        if path.begins_with(skill_path + "/"):
            return { "skill": skills[skill_path], "rel": path.substr(skill_path.length() + 1) }
    return {}

static func _uri(skill: Skill, rel: String) -> String:
    return "skill://%s/%s" % [skill.path, rel]

static func _digest(bytes: PackedByteArray) -> String:
    var hashing := HashingContext.new()
    hashing.start(HashingContext.HASH_SHA256)
    if not bytes.is_empty():
        hashing.update(bytes)
    return "sha256:" + hashing.finish().hex_encode()

## Reads every file below res_dir into files (relative path -> bytes).
func _read_tree(res_dir: String, rel_dir: String, files: Dictionary) -> String:
    var dir := res_dir if rel_dir == "" else res_dir + "/" + rel_dir
    if not DirAccess.dir_exists_absolute(dir):
        return "folder not found"
    for file_name in DirAccess.get_files_at(dir):
        # Editor bookkeeping, not skill content.
        if file_name.ends_with(".import") or file_name.ends_with(".uid") or file_name == ".gdignore":
            continue
        var rel := file_name if rel_dir == "" else rel_dir + "/" + file_name
        var bytes := FileAccess.get_file_as_bytes(dir + "/" + file_name)
        if bytes.is_empty() and FileAccess.get_open_error() != OK:
            return "cannot read %s (exported game without it in the export filter?)" % rel
        files[rel] = bytes
        if files.size() > MAX_FILES:
            return "more than %d files" % MAX_FILES
    for sub in DirAccess.get_directories_at(dir):
        var problem := _read_tree(res_dir, sub if rel_dir == "" else rel_dir + "/" + sub, files)
        if problem != "":
            return problem
    return ""

## Parses the YAML frontmatter of a SKILL.md into a Dictionary, or returns an error String.
## Supports what skill frontmatter uses: "key: value" scalars (plain, quoted, true/false,
## integers), "key:" followed by an indented mapping (one level, e.g. metadata) or a
## "- item" list. Comments (#) and blank lines are skipped.
static func parse_frontmatter(text: String) -> Variant:
    var lines := text.replace("\r\n", "\n").split("\n")
    if lines.is_empty() or lines[0].strip_edges() != "---":
        return "must start with a --- line"
    var out := {}
    var open_key := ""
    var i := 1
    while i < lines.size():
        var line: String = lines[i]
        i += 1
        if line.strip_edges() == "---":
            return out
        if line.strip_edges() == "" or line.strip_edges().begins_with("#"):
            continue
        var indented := line.begins_with(" ") or line.begins_with("\t")
        if indented:
            if open_key == "":
                return "unexpected indented line '%s'" % line.strip_edges()
            var item := line.strip_edges()
            if item.begins_with("- "):
                if not (out[open_key] is Array):
                    if out[open_key] is Dictionary and out[open_key].is_empty():
                        out[open_key] = []
                    else:
                        return "mixed list and mapping under '%s'" % open_key
                out[open_key].append(_scalar(item.substr(2)))
                continue
            var colon := item.find(":")
            if colon <= 0 or not (out[open_key] is Dictionary):
                return "cannot parse '%s'" % item
            out[open_key][_unquote(item.substr(0, colon).strip_edges())] = _scalar(item.substr(colon + 1))
            continue
        var colon := line.find(":")
        if colon <= 0:
            return "cannot parse '%s'" % line
        var key := _unquote(line.substr(0, colon).strip_edges())
        var value := line.substr(colon + 1).strip_edges()
        if value == "":
            out[key] = {}
            open_key = key
        elif value == "|" or value == ">" or value.begins_with("|") or value.begins_with(">"):
            return "block scalars ('%s') are not supported; write '%s' on one line" % [value, key]
        else:
            out[key] = _scalar(value)
            open_key = ""
    return "no closing --- line"

static func _scalar(raw: String) -> Variant:
    var value := raw.strip_edges()
    if value.begins_with("\"") or value.begins_with("'"):
        return _unquote(value)
    var hash_at := value.find(" #")
    if hash_at != -1:
        value = value.substr(0, hash_at).strip_edges()
    if value == "true":
        return true
    if value == "false":
        return false
    if value.is_valid_int():
        return int(value)
    return value

static func _unquote(value: String) -> String:
    if value.length() >= 2 and ((value.begins_with("\"") and value.ends_with("\"")) or (value.begins_with("'") and value.ends_with("'"))):
        var inner := value.substr(1, value.length() - 2)
        return inner.replace("\\\"", "\"") if value.begins_with("\"") else inner.replace("''", "'")
    return value
