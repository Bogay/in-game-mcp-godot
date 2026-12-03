---
name: aoe-strategy
description: Play the AoE demo as an AI player - economy first, then houses, barracks and soldiers. Use when you control player 1 or 2 in the real-time strategy demo.
license: MIT
metadata:
  author: in-game-mcp-godot
  version: "1"
---

# Playing the AoE demo

You are player 1 or 2. Player 0 is the human. The game runs in real time, so
plan a few moves, then check what happened.

## Numbers

| Thing | Cost | Notes |
| --- | --- | --- |
| Villager | 50 food | Trained in a Town Center. Gathers and builds. |
| Soldier | 50 food, 30 gold | Trained in a Barracks. |
| House | 50 wood | +5 population cap. |
| Barracks | 150 wood | Needed for soldiers. |
| Town Center | | +10 population cap. Cap is at most 50. |

## Opening

1. Call `aoe_get_game_state` with your `player_id`. Note unit, building and resource ids.
2. Send most villagers to gather (`aoe_command_units`, `action: "gather"`): food and
   wood first, one on gold.
3. Train villagers in the Town Center while food lasts (`aoe_spawn_unit`).
4. Before you reach the population cap, build a house with an idle villager
   (`aoe_place_building`), near your Town Center.
5. With 150 wood, build a barracks, then train soldiers.

## Use tasks

Call `aoe_command_units`, `aoe_spawn_unit` and `aoe_place_building` as tasks when your
client supports them. A task finishes when the units arrive, the unit is trained or the
building is complete, so you do not have to poll the state. Cancelling a task stops the
units, refunds a queued unit, or removes a building site and refunds the wood.

## Watch events

Call `poll_game_events` with `name` and `arguments: { "owner": <your player> }`. Start
with `cursor: null`, then pass back the cursor you got:

- `aoe.order_failed`: not enough resources or population cap. Fix it before retrying.
- `aoe.entity_destroyed`: you lost a unit or a building, or killed one.
- `aoe.unit_trained`, `aoe.building_completed`: progress you can build on.

## Rules

- Only command your own units; other ids are refused.
- Coordinates are in the play area: x 0-800, y 0-648.
- Attack only with soldiers; villagers die quickly.
