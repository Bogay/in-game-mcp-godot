---
name: card-battle-tactics
description: Win the Lantern Duel card battle demo - read the enemy intent, spend all energy, block big hits and pick rewards that scale. Use when playing the card battle demo.
license: MIT
metadata:
  author: in-game-mcp-godot
  version: "1"
---

# Lantern Duel tactics

Three fights in a row: Moth Swarm (22 HP), Ash Golem (38 HP), Umbral Warden (55 HP).
You have 50 HP, 3 energy per turn and draw 5 cards. You heal 8 HP between fights.

## Each turn

1. Call `cards_get_state`. It tells you the phase, your hand, your energy and the
   enemy's next intent. Only the tools of the current phase exist.
2. If the intent is an attack bigger than your shield, play enough `Ward` (5 shield)
   or `Mirror Glass` to cover most of it.
3. Spend the rest of your energy on damage. Unspent energy is lost.
4. Call `cards_end_turn`.

## Cards

| Card | Cost | Effect |
| --- | --- | --- |
| Spark | 1 | 6 damage |
| Ward | 1 | 5 shield |
| Flare | 2 | 5 damage and 3 Burn |
| Kindle | 0 | Draw 2 (play it first) |
| Ember Rain | 2 | 4 damage 3 times |
| Mirror Glass | 1 | 4 shield and 3 damage |
| Second Wind | 1 | Heal 4 |

`cards://catalog` has the full card list and `cards://deck` your current deck.

## Rewards

After a won fight, `cards_choose_reward` offers 3 cards. Prefer `Ember Rain` and
`Kindle` early, and `Mirror Glass` before the Umbral Warden, whose attacks grow after
it buffs.

## Enemies

- **Moth Swarm** attacks for 5, then 7. Race it down.
- **Ash Golem** defends for 8, then hits for 10 and 6. Save damage for its attack turns.
- **Umbral Warden** hits for 8, buffs +3, then hits for 12 (plus buffs). Block the big turn.
