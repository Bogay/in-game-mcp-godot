# Visual Guidelines for Examples

How to build and polish the visuals of the example demos. The card battler
(`card_battle_demo.gd` with `mold_skins/card_battle_mold_skin.gd`) is the
reference: when in doubt, copy its patterns. The visual novel follows it
closely; the AoE demo shows the real-time variant (§5.1).

The licence rules for Mold in `AGENTS.md` §4.E still apply and win over
anything here.

---

## 1. Principles

1. **The game logic does not know about visuals.** The rules code emits
   events and keeps state. It never calls tweens, never names a Mold class,
   and never waits for an animation.
2. **Every demo runs without Mold.** The plain visuals are the fallback. They
   can be simple, but they must be complete and readable.
3. **The MCP view is the truth.** Visual changes must never change tool
   names, tool schemas, or the state a tool returns.
4. **Show cause, then effect.** A player (or a person watching an agent play)
   should see what happened and why: the card flies, then the hit lands, then
   the number appears.
5. **Motion explains, it does not decorate.** Idle motion stays small. Strong
   motion (shake, flash, title cards) is kept for important events.

---

## 2. Architecture

### 2.1 Layers

| Layer | Owns | Example |
| --- | --- | --- |
| Rules | State and game events | `_play_card()`, `damage_dealt.emit(...)` |
| Plain UI | Node tree, layout, plain styles | `_setup_ui()`, `_refresh_ui()` |
| Skin (optional) | Mold drawing, motion, effects | `card_battle_mold_skin.gd` |

### 2.2 Game-event signals

- Declare one signal per thing a viewer should see: `card_played`,
  `damage_dealt`, `shield_gained`, `healed`, `enemy_acted`, `fight_started`,
  `turn_started`, `fight_ended`.
- Emit them where the rule resolves, **before** the UI redraws. Pass the
  values the effect needs (amount, blocked, HP left, source), so the skin
  does not have to work them out from snapshots.
- The plain UI does not connect to them. The skin connects in `setup()`.
- Do not add `if mold_skin:` calls inside rules code. Add a signal instead.

### 2.3 Skin hooks

The demo calls duck-typed hooks only from UI code, and only when a skin is
loaded:

| Hook | When |
| --- | --- |
| `setup(demo)` | Once, after `_setup_ui()`. Skin persistent nodes here. |
| `update_<thing>(...)` | From `_refresh_ui()`, for state shown every redraw (enemy, energy). Must be cheap and idempotent. |
| `decorate_<item>(view, ...)` | Once, when a view for an item is created. |
| `update_<item>(view, ...)` | When an existing view's state changes. |
| `release_<item>(view)` | When an item leaves. The skin may take the view and animate it out. |
| `reveal_text(label, duration)` | Instead of the demo's own typewriter, so the text waits for the transition before it (visual novel). |

A demo whose entities spawn in rules code (AoE) emits a `<entity>_spawned`
signal instead of calling `decorate_<item>()`; it calls `setup()` before
anything spawns.

### 2.4 Node tree rules

- **Give every visual part its own node.** Do not put several parts in one
  string (for example "Spark (1) Deal 6 damage." in one `Button.text`). Use
  separate `Name`, `Cost`, `Rules` labels and an empty `Art` control.
- **Wrap items that move in a slot.** A container moves the slot. The view
  inside the slot is free to scale, tilt or fly, because containers reset
  the transform of their direct children only.
- **Keep views alive while the item exists.** Match views to items by a
  stable internal id (`hand_uids`), not by index, and update them in place.
  Rebuild only lists that change rarely (reward choices).
- **Make persistent controls persistent.** Buttons such as End Turn are built
  once and shown or hidden by phase.
- **Document node paths the skin relies on** next to the code that builds
  them (see `_make_card_slot()`).
- Give each phase its own container (for example a reward panel) instead of
  reusing another phase's row.

---

## 3. Visual language

### 3.1 Palette

Use these tokens in skins. Define them as constants at the top of the skin.

| Token | Value | Use |
| --- | --- | --- |
| `GOLD` | `Color(0.96, 0.77, 0.42)` | Player, highlights, titles, energy |
| `INK` | `Color(0.05, 0.04, 0.08)` | Outlines, veils, text on gold |
| `HURT_RED` | `Color(0.95, 0.42, 0.38)` | Damage to anyone, defeat |
| `SHIELD_BLUE` | `Color(0.55, 0.75, 0.95)` | Shield, block, defend |
| `HEAL_GREEN` | `Color(0.56, 0.82, 0.62)` | Heal, buff to the player |
| `BURN_ORANGE` | `Color(1.0, 0.6, 0.25)` | Burn and other damage over time |

Some demos add tokens of their own. Keep them to that demo's skin:

| Token | Value | Demo | Use |
| --- | --- | --- | --- |
| `AI_VIOLET` | `Color(0.72, 0.64, 0.95)` | Visual novel | The AI co-writer's work: AI-written tag, unwritten scenes, "new scene" |
| `LAMP_LIGHT` | `Color(1.0, 0.88, 0.55)` | Visual novel | The lighthouse lamp, ending titles |
| `RESOURCE_COLORS` | food `(0.96, 0.7, 0.86)`, wood `(0.84, 0.64, 0.42)`, gold = `GOLD` | AoE | Deposits, sidebar icons, depletion puffs |
| `DUST` | `Color(0.78, 0.68, 0.5)` | AoE | Construction and rubble |
| `DIM_TEXT` | `Color(0.72, 0.72, 0.78)` | AoE | Orders that failed |

- One meaning per colour. Do not use red for anything except harm.
- Show "not available" by darkening (`darkened(0.5)`) or dimming text colour,
  not by hiding.

### 3.2 Shapes

- Rounded rectangles for cards and panels, pills (`roundness = 1.0`) for
  buttons and bars, discs for orbs and particles, hexagons for shields.
- Use gradients (`dual_directional`, `dual_radial`) for faces, a thin rim for
  edges, and an `INK` outline for small icons.

### 3.3 Text

- Text on effects gets an `INK` outline (`outline_size` 4 to 8).
- Damage numbers: 24 px, 32 px for big hits. Labels for status ("blocked",
  "+5 shield"): 15 to 18 px. Title cards: 42 px with a 15 px upper-case
  kicker above.

---

## 4. Motion

### 4.1 Durations and easing

| Kind | Duration | Easing |
| --- | --- | --- |
| Hover, press | 0.12 – 0.15 s | `TRANS_BACK`, `EASE_OUT` |
| Card deal / flip | 0.2 – 0.35 s, 0.08 – 0.16 s apart | `TRANS_BACK`, `EASE_OUT` |
| Hit, burst, ring | 0.3 – 0.45 s | `TRANS_QUAD`, `EASE_OUT` |
| Floating number | pop 0.2 s, rise 0.7 s, fade from 0.45 s | `TRANS_BACK` then `TRANS_QUAD` |
| Title card | in 0.15 s, hold 0.6 – 1.0 s, out 0.3 s | `TRANS_EXPO` for the rules |
| Idle loops | 1.4 – 14 s per cycle | sine |

### 4.2 Idle loops

- Use one helper: `_loop(owner, period, step)` with `t` from 0 to 1. The
  tween belongs to `owner`, so it stops when the owner is freed.
- **Every multiplier on `t` inside a loop must be an integer**
  (`_wave(t * 2.0)`, never `t * 0.5`). Otherwise the motion jumps when the
  loop wraps.
- Offset the phase per entity (`_phase_of(id)`) so things do not move in step.
- Never scale to exactly 0. Keep a small minimum (for example 0.03), because a
  zero scale makes a singular transform.

### 4.3 The effect timeline

Rules resolve at once, but effects must play in order. Put each event effect
on the timeline with `_queue(duration, action)`:

- An action starts when the effects queued before it have started, and holds
  the timeline for `duration`.
- An action that would start now is deferred one step, so it runs after the
  redraw and layout the event caused.
- Cap the backlog (`MAX_BACKLOG`, now 2.0 s). A fast agent must not leave a
  long replay behind.
- Effects that are the cause (a card leaving the hand) start at once and
  reserve the timeline (`busy_until`) for their effect.

### 4.4 Hover

- Grow from the bottom edge (`pivot_offset` at bottom-centre) and do not move
  the control. The hovered rect then still covers the resting rect, so the
  mouse cannot slip off and make the hover flicker.
- Raise the hovered item with `z_index = 1`.

---

## 5. Effects vocabulary

Use the same effect for the same meaning in every demo.

| Event | Effect |
| --- | --- |
| Item used (card played) | The real view lifts out of its slot, swoops to the target with a trail, and shrinks away |
| Damage to enemy | Burst, sparks, enemy shake and red flash, HP bar drops with a trailing ghost, red number |
| Damage to player | Screen shake, red edge vignette, red sparks, stat line flashes red |
| Big hit (≥ 10) | Bigger number, more sparks, extra shake |
| Damage over time | Rising embers in `BURN_ORANGE`, orange number |
| Block / shield | Expanding hex rings in `SHIELD_BLUE`, "+N shield" or "N blocked" |
| Heal | Green ring and rising motes, "+N" |
| Buff | Double red ring and rising sparks |
| Ongoing status | A persistent aura that lasts while the status lasts (embers, hex ward) |
| New item available | Deal in (rise and fade) or flip in (scale X from 0) |
| Item removed unused | Drop and fade out |
| Resource spent | Orb bursts and empties; refills pop back in |
| Fight start | Title card, then the enemy grows in, then its bar fills, then the hand deals |
| Win | Enemy bursts into motes and fades, banner, then the reward panel fades in |
| Run end | Title card ("Victory" or "Defeated") |
| Nothing left to do | The next action (End Turn) pulses |
| Choice taken | The chosen view lifts and fades upward; the other choices drop away |
| Choice opens (its target now exists) | Flip in (scale Y from 0.03, because the row is wide), sparks, a short note ("new scene") |
| Content made by the AI | `AI_VIOLET`: banner over the stage, a flash on the count, and its "missing" chip pops |
| Story ending | Title card, then the lighthouse lamp lights with a ring and sparks; the end row fades in |
| Jump / restart | A quick dark veil / a title card |
| Progress marker gained (flag) | Gold chip glows in, ring, "+ flag" |
| New character | Ring and banner in the character's colour |
| Order given (RTS) | Ping at the target (move: team ring; gather: dashed ring; build: diamond; attack: double red ring) and a small ring on each ordered unit |
| Construction (RTS) | Dashed scaffold; the body rises with progress; on completion it settles with a squash, dust and a gold ring |
| Resource brought home (RTS) | "+N wood" in the resource colour, and the player's sidebar cell flashes |
| Order failed (RTS) | Dim text only ("Population cap"), never red |
| Unit lost / building lost (RTS) | Burst and team-colour motes / rubble, a small shake and a banner |

### 5.1 Real-time demos

The effect timeline (§4.3) is for turn-based demos. In a real-time demo (AoE)
the game does not wait, so a queued effect would show the past:

- Fire each effect at once, at the event's map position.
- Cap the live effects (`MAX_FX`, `MAX_FLOATS`). Drop floating text first.
- Scale text to the map: about 13 px numbers and 18 px banners, because a
  unit is only about 20 px wide. Keep screen shake for lost buildings.

---

## 6. Text animation

- **Rise-in:** a `RichTextEffect` (`[rise]`) that lifts each character in with
  a small stagger. Use it for title cards and banners.
- **Typewriter:** tween `visible_ratio` from 0 to 1 on existing labels for new
  headings. Set the ratio to 0 when the event fires; it survives the text
  being set again.
- **Stat flash:** tint a stat label and let it fade back when the value
  changes.
- **Pop numbers:** start at 1.8× scale, settle, then rise and fade. Step them
  sideways so multi-hits do not stack.

---

## 7. Mold specifics

- Use `MoldStyle.transparent(...)` whenever the colour has alpha below 1.
  `modulate` fades work on any style.
- A Mold control drawn behind its parent's own content (text) needs
  `show_behind_parent = true`.
- `MoldPrimitiveControl.set_shape()` sets `sizing = AUTHORED`. Set
  `sizing = RECT` **after** it to stretch the shape over the control.
- Shapes in a `MoldUiLayer` are centred on their position, so rotation and
  scale pivot on the shape's centre.
- Mold's regular polygons point down. Rotate by `PI` to point up.
- Mold builds a control's mesh on its first frame. Do not recreate views on
  every redraw, or they may be replaced before they are ever drawn.
- To move a group of shapes as one, put them in a child `MoldUiLayer`.

---

## 8. Safety rules for effects

- **Never capture a node that may be freed** in a delayed callable. Use
  `weakref()` and check it, or bind the tween to the node itself.
- **Guard effects that belong to one fight or item.** Capture the fight
  (`var fight = demo.enemy`) and act only if `is_same(fight, shown_fight)`, so
  a late effect cannot change the next fight's visuals.
- **Do not reparent a control inside its own signal.** Defer it
  (`call_deferred`) when an event can fire from that control's `pressed`.
- **Mark views that are leaving** (`set_meta("flying", true)`) and make hover
  handlers ignore them.
- Use the skin's own `RandomNumberGenerator` for visuals. Never use the
  game's RNG.

---

## 9. Testing checklist

Headless runs (`./bin/godot --headless --path . -s res://<script>.gd`) cannot
show how things look, but they catch most breakage. Before you ask for a
visual review:

- [ ] Drive every event path with Mold loaded (play, end turn, win, reward,
      next fight, lose) and check for script errors.
- [ ] Run the same path with the skin turned off (seed
      `mold_skins.gd`'s `_scripts[<skin path>] = null`) and check the plain
      visuals still work.
- [ ] Check layout limits: every item's content fits its card or panel in
      both modes.
- [ ] Check persistent views are the same instances after an update.
- [ ] Call custom `RichTextEffect`s directly with a `CharFXTransform`; they
      only run when drawing, which headless skips.
- [ ] Check that leftover effects clear from the overlay after they end.
- [ ] Then play once with the mouse and once with an MCP agent to judge
      timing and feel.
