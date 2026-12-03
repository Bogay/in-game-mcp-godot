---
name: vn-writing
description: Write new scenes for The Dark Lamp at Gull Point visual novel demo - tone, rules, limits and the writing workflow. Use before calling vn_write_node or vn_add_choice.
license: MIT
metadata:
  author: in-game-mcp-godot
  version: "1"
---

# Writing guide for The Dark Lamp at Gull Point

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

When you are unsure where the story should go, ask your user with vn_ask_reader, or
follow the in-game reader with vn_wait_for_reader.
