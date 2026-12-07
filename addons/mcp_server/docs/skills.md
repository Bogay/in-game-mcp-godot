# Agent Skills

Serve `SKILL.md` folders that teach a model how to use your game.


[Agent Skills](https://agentskills.io/specification) teach a model how to use your game: which tool to call first, a strategy, a test routine. A skill is a folder with a `SKILL.md` (YAML frontmatter with `name` and `description`, then Markdown) and optional supporting files:

```text
res://addons/mcp_server/examples/skills/aoe-strategy/
└── SKILL.md
res://addons/mcp_server/skills/godot-playtest/
├── SKILL.md
└── references/report-template.md
```

```gdscript
MCPServer.register_skill_directory("res://addons/mcp_server/skills/godot-playtest")   # skill://godot-playtest/SKILL.md
MCPServer.register_skill_directory("res://my_game/skills/boss-guide", "my-game")      # skill://my-game/boss-guide/SKILL.md
MCPServer.register_skills_in("res://my_game/skills", "my-game")                      # every subfolder with a SKILL.md
MCPServer.register_skill("my-game", { "SKILL.md": text, "notes.md": more_text })     # from memory
MCPServer.register_dynamic_skill("my-game", func(): return { "SKILL.md": build_text() })  # rebuilt on every read
MCPServer.unregister_skill("my-game/boss-guide")
```

- The folder name must equal the frontmatter `name` (lowercase letters, digits, single hyphens, max 64). Invalid skills are refused with an error. Frontmatter supports one-line values, quoted strings, and one level of nesting such as `metadata:`.
- Files are read and SHA-256 digested at registration; limits are 512 files and 16 MiB per skill. Dynamic skills are listed with `resources: "dynamic"` (no digests), so some clients will not load them.
- `2026-07-28` clients get `skills/list`, `skills/get` and `resources/directory/read`. Every client can read the files with `resources/read`, and each `SKILL.md` is in `resources/list`. Point to skills from your `instructions`, as the demos do.
- **Exports:** `.md` files are not resources, so Godot leaves them out of exported games. Add `*.md` (and your other skill file types) to the export preset's *Filters to export non-resource files* (`include_filter`).
