---
name: godot-playtest
description: Play-test a running Godot game through its in-game MCP server and report bugs with evidence. Use when asked to test, explore or check a game scene.
license: MIT
metadata:
  author: in-game-mcp-godot
  version: "1"
---

# Play-testing a Godot game

You are connected to a game that is running right now. Everything you do happens in
the live game, so act like a careful tester: change one thing, then look.

## Tools you may find

Games choose which tools to register. Use what `tools/list` offers:

| Tool | Use it to |
| --- | --- |
| `get_scene_tree` | See the node structure. Start shallow (depth 2-3), then narrow with a root path. |
| `inspect_node` | Read one node's script variables (`filter: "essential"` adds position and scale). |
| `take_screenshot` | See the frame. Fails in headless runs; then rely on state tools. |
| `simulate_input` | Press a game action (preferred), a key or the mouse for `duration_ms`. |
| `control_time` | Pause, step a paused game `step_frames` at a time, or change speed. |
| `get_game_logs` | Read engine errors and warnings. Pass `after_seq` to see only new ones. |
| `list_exposed` | See the values and methods the game lets you change, then use `set_exposed_property` / `call_exposed_method`. |
| `poll_game_events` | Read game events since your last cursor. |

Game-specific tools (for example `aoe_*`, `cards_*`, `vn_*`) usually describe the
state better than the generic ones. Read the server instructions first.

## Loop

1. **Baseline.** Read the state (game tool or `get_scene_tree`), take a screenshot if
   possible, and call `get_game_logs` to note the current `next_seq`.
2. **Act once.** One input, one tool call or one property change.
3. **Observe.** Read the state again, poll events, and call `get_game_logs` with the
   saved `after_seq`. Errors that appear right after your action are the best leads.
4. **Narrow it down.** When something looks wrong, pause with `control_time` and step
   frames to see when it starts. Repeat the action to check that it happens again.
5. **Restore.** Put back values you changed and resume normal speed.

## Rules

- Never assume an input worked: check the state after it.
- Prefer game actions over raw keys; actions do not depend on keyboard layouts.
- Keep tool results small: use paths, depth limits, filters and paging.
- Stop and report when the game crashes or the server stops answering.

## Report

Write findings with the template in `references/report-template.md`: what you did,
what you expected, what happened, how often, and the log lines or event payloads that
show it.
