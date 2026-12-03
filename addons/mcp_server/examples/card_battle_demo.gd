extends Control

# Turn-based card battler ("Lantern Duel") showing phase-scoped MCP tools.
# The tool list follows the game phase: cards_play_card / cards_end_turn exist
# only on the player's turn, cards_choose_reward only after a won fight, and
# cards_new_run only when the run is over. Each swap sends
# notifications/tools/list_changed so the client re-discovers the tools.
# A human can play the same game with the mouse at the same time.

# Optional MoldGodot visuals; plain visuals are used when Mold is not installed.
const MoldSkins = preload("res://addons/mcp_server/examples/mold_skins/mold_skins.gd")
const MOLD_SKIN_PATH = "res://addons/mcp_server/examples/mold_skins/card_battle_mold_skin.gd"

# --- Game Events ---
# Emitted while the rules resolve, so a presentation layer (such as the Mold
# skin) can animate each step. They fire before the UI redraws from state in
# _refresh_ui(); the plain UI does not use them.
# card_uid identifies this copy of the card while it is in hand (see hand_uids).
signal card_played(card_id: String, hand_index: int, card_uid: int)
# target is "enemy" or "player". amount is the HP lost after shield; hp is what is left.
# source is "card", "burn" or "attack".
signal damage_dealt(target: String, amount: int, blocked: int, hp: int, source: String)
signal shield_gained(target: String, amount: int)
signal healed(target: String, amount: int)
signal enemy_acted(intent: Dictionary)
signal fight_started(enemy_name: String, fight_number: int, fight_count: int)
signal turn_started(turn: int)
signal fight_ended(enemy_name: String, won: bool)

const UI_URI = "ui://cards/table"
const CATALOG_URI = "cards://catalog"
const DECK_URI = "cards://deck"

const ALWAYS_TOOLS = ["cards_get_state"]
const PHASE_TOOLS = {
    "player_turn": ["cards_play_card", "cards_end_turn"],
    "reward": ["cards_choose_reward"],
    "game_over": ["cards_new_run"],
}
const ALL_PHASE_TOOLS = ["cards_play_card", "cards_end_turn", "cards_choose_reward", "cards_new_run"]

const CARD_SIZE = Vector2(112, 140)
const MAX_ENERGY = 3
const HAND_SIZE = 5
const PLAYER_MAX_HP = 50
const HEAL_BETWEEN_FIGHTS = 8
const REWARD_CHOICES = 3

const CARDS = {
    "spark": { "name": "Spark", "cost": 1, "text": "Deal 6 damage.", "damage": 6 },
    "ward": { "name": "Ward", "cost": 1, "text": "Gain 5 shield.", "shield": 5 },
    "flare": { "name": "Flare", "cost": 2, "text": "Deal 5 damage. Apply 3 Burn.", "damage": 5, "burn": 3 },
    "kindle": { "name": "Kindle", "cost": 0, "text": "Draw 2 cards.", "draw": 2 },
    "ember_rain": { "name": "Ember Rain", "cost": 2, "text": "Deal 4 damage 3 times.", "damage": 4, "hits": 3 },
    "mirror_glass": { "name": "Mirror Glass", "cost": 1, "text": "Gain 4 shield. Deal 3 damage.", "shield": 4, "damage": 3 },
    "second_wind": { "name": "Second Wind", "cost": 1, "text": "Heal 4 HP.", "heal": 4 },
}
const STARTER_DECK = ["spark", "spark", "spark", "spark", "spark", "ward", "ward", "ward", "ward", "flare"]
const REWARD_POOL = ["flare", "kindle", "ember_rain", "mirror_glass", "second_wind"]

# Enemies repeat their intent pattern. "buff" adds strength to later attacks.
const ENCOUNTERS = [
    { "name": "Moth Swarm", "hp": 22, "color": "#b9a6d9", "pattern": [
        { "type": "attack", "value": 5 }, { "type": "attack", "value": 7 }] },
    { "name": "Ash Golem", "hp": 38, "color": "#a08a78", "pattern": [
        { "type": "defend", "value": 8 }, { "type": "attack", "value": 10 }, { "type": "attack", "value": 6 }] },
    { "name": "Umbral Warden", "hp": 55, "color": "#6f7fc9", "pattern": [
        { "type": "attack", "value": 8 }, { "type": "buff", "value": 3 }, { "type": "attack", "value": 12 }] },
]

# --- Game State ---
var phase: String = ""
var result: String = "" # "won" or "lost" once phase is game_over
var turn: int = 0
var player_hp: int = PLAYER_MAX_HP
var player_shield: int = 0
var energy: int = 0
var deck: Array = [] # master deck (card ids), kept between fights
var draw_pile: Array = []
var discard_pile: Array = []
var hand: Array = []
var hand_uids: Array = [] # Internal: one uid per card in hand, so the UI can follow each copy.
var next_card_uid: int = 0
var encounter_index: int = 0
var enemy: Dictionary = {}
var reward_choices: Array = []
var rng := RandomNumberGenerator.new()
var registered_phase_tools: Array = []
var mold_skin = null # Duck-typed; see mold_skins/card_battle_mold_skin.gd
var shown_reward_key: String = ""

# --- UI Controls ---
var enemy_label: RichTextLabel
var enemy_figure: ColorRect
var enemy_letter: Label
var enemy_hp_bar: ProgressBar
var player_label: RichTextLabel
var hand_box: HFlowContainer
var reward_panel: PanelContainer
var reward_title: Label
var reward_row: HBoxContainer
var skip_button: Button
var action_box: HBoxContainer
var energy_label: Label
var end_turn_button: Button
var new_run_button: Button
var phase_label: Label
var tools_label: Label
var log_text: RichTextLabel

func _ready() -> void:
    rng.randomize()
    mold_skin = MoldSkins.create_skin(MOLD_SKIN_PATH)
    _setup_ui()
    if mold_skin:
        mold_skin.setup(self)
    MCPServer.tool_called.connect(_on_mcp_tool_called)
    _register_static_mcp_capabilities()
    MCPServer.register_skill_directory(SKILL_DIR, SKILL_PREFIX)
    MCPServer.instructions = INSTRUCTIONS
    _log_message("System: Lantern Duel ready. Connect an MCP client and call cards_get_state.")
    _start_run()

const INSTRUCTIONS = "You play a turn-based card battle. Call cards_get_state first: it lists the phase and which tools that phase allows (the tool list changes with the phase). Read cards://catalog for card effects, and the tactics skill skill://lantern-duel/card-battle-tactics/SKILL.md."
## Strategy notes as an Agent Skill, served as skill:// resources.
const SKILL_DIR = "res://addons/mcp_server/examples/skills/card-battle-tactics"
const SKILL_PREFIX = "lantern-duel"

func _exit_tree() -> void:
    if MCPServer.instructions == INSTRUCTIONS:
        MCPServer.instructions = ""
    for tool_name in ALWAYS_TOOLS + ALL_PHASE_TOOLS:
        MCPServer.unregister_tool_name(tool_name)
    for uri in [UI_URI, CATALOG_URI, DECK_URI]:
        MCPServer.unregister_resource_uri(uri)
    MCPServer.unregister_skill(SKILL_PREFIX + "/card-battle-tactics")

# --- Game Rules ---
func _start_run() -> void:
    deck = STARTER_DECK.duplicate()
    MCPServer.notify_resource_updated(DECK_URI)
    player_hp = PLAYER_MAX_HP
    encounter_index = 0
    result = ""
    _log_message("Game: New run started.")
    _start_encounter()

func _start_encounter() -> void:
    var data: Dictionary = ENCOUNTERS[encounter_index]
    enemy = {
        "name": data["name"],
        "color": data["color"],
        "hp": data["hp"],
        "max_hp": data["hp"],
        "shield": 0,
        "burn": 0,
        "strength": 0,
        "intent_index": 0,
    }
    draw_pile = deck.duplicate()
    _shuffle(draw_pile)
    discard_pile = []
    _clear_hand()
    turn = 0
    _log_message("Game: Fight %d/%d vs %s." % [encounter_index + 1, ENCOUNTERS.size(), enemy["name"]])
    fight_started.emit(enemy["name"], encounter_index + 1, ENCOUNTERS.size())
    _start_player_turn()

func _start_player_turn() -> void:
    turn += 1
    energy = MAX_ENERGY
    player_shield = 0
    _draw_cards(HAND_SIZE)
    turn_started.emit(turn)
    _set_phase("player_turn")

func _draw_cards(count: int) -> void:
    for i in count:
        if draw_pile.is_empty():
            draw_pile = discard_pile
            discard_pile = []
            _shuffle(draw_pile)
        if draw_pile.is_empty():
            return
        hand.append(draw_pile.pop_back())
        hand_uids.append(next_card_uid)
        next_card_uid += 1

func _clear_hand() -> void:
    hand = []
    hand_uids = []

func _shuffle(pile: Array) -> void:
    # Use our own RNG so a run can be seeded later for reproducible AI tests.
    for i in range(pile.size() - 1, 0, -1):
        var j = rng.randi_range(0, i)
        var tmp = pile[i]
        pile[i] = pile[j]
        pile[j] = tmp

func _current_intent() -> Dictionary:
    var pattern: Array = ENCOUNTERS[encounter_index]["pattern"]
    var intent: Dictionary = pattern[enemy["intent_index"] % pattern.size()].duplicate()
    if intent["type"] == "attack":
        intent["value"] += enemy["strength"]
    return intent

# Returns an error string, or "" when the card was played.
# expected_id guards against stale indices: indices shift after every play.
func _play_card(hand_index: int, expected_id: String = "") -> String:
    if phase != "player_turn":
        return "You can only play cards on your turn (phase is '%s')." % phase
    if hand_index < 0 or hand_index >= hand.size():
        return "hand_index %d is out of range (hand has %d cards)." % [hand_index, hand.size()]
    var card_id: String = hand[hand_index]
    if expected_id != "" and expected_id != card_id:
        return "Card at hand_index %d is '%s', not '%s'. The hand changed; re-read it." % [hand_index, card_id, expected_id]
    var card: Dictionary = CARDS[card_id]
    if card["cost"] > energy:
        return "Not enough energy for %s (cost %d, energy %d)." % [card["name"], card["cost"], energy]

    energy -= card["cost"]
    card_played.emit(card_id, hand_index, hand_uids[hand_index])
    hand.remove_at(hand_index)
    hand_uids.remove_at(hand_index)
    discard_pile.append(card_id)
    for i in card.get("hits", 1):
        if card.has("damage"):
            _damage_enemy(card["damage"])
    if card.has("shield"):
        player_shield += card["shield"]
        shield_gained.emit("player", card["shield"])
    if card.has("burn"):
        enemy["burn"] += card["burn"]
    if card.has("heal"):
        _heal_player(card["heal"])
    if card.has("draw"):
        _draw_cards(card["draw"])
    _log_message("Game: Played %s." % card["name"])

    if enemy["hp"] <= 0:
        _win_encounter()
    return ""

func _damage_enemy(amount: int) -> void:
    var absorbed = min(enemy["shield"], amount)
    enemy["shield"] -= absorbed
    enemy["hp"] = max(0, enemy["hp"] - (amount - absorbed))
    damage_dealt.emit("enemy", amount - absorbed, absorbed, enemy["hp"], "card")

func _heal_player(amount: int) -> void:
    var before = player_hp
    player_hp = min(PLAYER_MAX_HP, player_hp + amount)
    healed.emit("player", player_hp - before)

func _end_turn() -> String:
    if phase != "player_turn":
        return "You can only end the turn during your turn (phase is '%s')." % phase
    discard_pile.append_array(hand)
    _clear_hand()

    # Enemy turn: burn ticks first and ignores shield.
    if enemy["burn"] > 0:
        var hp_before = enemy["hp"]
        enemy["hp"] = max(0, enemy["hp"] - enemy["burn"])
        damage_dealt.emit("enemy", hp_before - enemy["hp"], 0, enemy["hp"], "burn")
        _log_message("Game: %s takes %d burn damage." % [enemy["name"], enemy["burn"]])
        enemy["burn"] -= 1
        if enemy["hp"] <= 0:
            _win_encounter()
            return ""

    enemy["shield"] = 0
    var intent = _current_intent()
    enemy_acted.emit(intent)
    match intent["type"]:
        "attack":
            var absorbed = min(player_shield, intent["value"])
            var hp_before = player_hp
            player_shield -= absorbed
            player_hp = max(0, player_hp - (intent["value"] - absorbed))
            damage_dealt.emit("player", hp_before - player_hp, absorbed, player_hp, "attack")
            _log_message("Game: %s attacks for %d (%d blocked)." % [enemy["name"], intent["value"], absorbed])
        "defend":
            enemy["shield"] += intent["value"]
            shield_gained.emit("enemy", intent["value"])
            _log_message("Game: %s gains %d shield." % [enemy["name"], intent["value"]])
        "buff":
            enemy["strength"] += intent["value"]
            _log_message("Game: %s grows stronger (+%d attack)." % [enemy["name"], intent["value"]])
    enemy["intent_index"] += 1

    if player_hp <= 0:
        result = "lost"
        _log_message("Game: You were defeated.")
        fight_ended.emit(enemy["name"], false)
        _set_phase("game_over")
    else:
        _start_player_turn()
    return ""

func _win_encounter() -> void:
    _log_message("Game: %s is defeated!" % enemy["name"])
    fight_ended.emit(enemy["name"], true)
    _clear_hand()
    encounter_index += 1
    if encounter_index >= ENCOUNTERS.size():
        result = "won"
        _log_message("Game: You cleared every fight. Victory!")
        _set_phase("game_over")
        return
    _heal_player(HEAL_BETWEEN_FIGHTS)
    reward_choices = []
    var pool = REWARD_POOL.duplicate()
    _shuffle(pool)
    reward_choices = pool.slice(0, REWARD_CHOICES)
    _set_phase("reward")

func _choose_reward(choice_index: int) -> String:
    if phase != "reward":
        return "There is no reward to choose (phase is '%s')." % phase
    if choice_index >= reward_choices.size():
        return "choice_index %d is out of range (%d choices)." % [choice_index, reward_choices.size()]
    if choice_index >= 0:
        deck.append(reward_choices[choice_index])
        MCPServer.notify_resource_updated(DECK_URI)
        _log_message("Game: Added %s to the deck." % CARDS[reward_choices[choice_index]]["name"])
    else:
        _log_message("Game: Skipped the reward.")
    reward_choices = []
    _start_encounter()
    return ""

func _set_phase(new_phase: String) -> void:
    phase = new_phase
    # Swap tools after the current tool call has returned, not in the middle of it.
    call_deferred("_sync_phase_tools")
    call_deferred("_refresh_ui")

# --- Phase-Scoped Tool Registry ---
func _sync_phase_tools() -> void:
    var wanted: Array = PHASE_TOOLS.get(phase, [])
    var changed := false
    for tool_name in registered_phase_tools.duplicate():
        if not wanted.has(tool_name):
            MCPServer.unregister_tool_name(tool_name)
            registered_phase_tools.erase(tool_name)
            changed = true
    for tool_name in wanted:
        if not registered_phase_tools.has(tool_name):
            _register_phase_tool(tool_name)
            registered_phase_tools.append(tool_name)
            changed = true
    if changed:
        _log_message("MCP: tools/list_changed -> %s" % ", ".join(ALWAYS_TOOLS + registered_phase_tools))
    _refresh_tools_label()

func _register_phase_tool(tool_name: String) -> void:
    var ui_meta = { "ui": { "resourceUri": UI_URI } }
    match tool_name:
        "cards_play_card":
            MCPServer.register_function(
                "cards_play_card",
                "Plays one card from your hand. Only available on your turn. Costs energy; read the hand from cards_get_state.",
                {
                    "type": "object",
                    "properties": {
                        "hand_index": { "type": "integer", "minimum": 0, "description": "0-based index of the card in the current hand" },
                        "card_id": { "type": "string", "description": "Optional. The card id you expect at hand_index; the call fails if the hand changed." }
                    },
                    "required": ["hand_index"]
                },
                _on_play_card,
                ui_meta,
                {
                    "title": "Play Card",
                    "annotations": { "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false }
                }
            )
        "cards_end_turn":
            MCPServer.register_function(
                "cards_end_turn",
                "Ends your turn. Unplayed cards are discarded, the enemy acts on its shown intent, then you draw a new hand.",
                { "type": "object", "properties": {}, "required": [] },
                _on_end_turn,
                ui_meta,
                {
                    "title": "End Turn",
                    "annotations": { "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false }
                }
            )
        "cards_choose_reward":
            MCPServer.register_function(
                "cards_choose_reward",
                "After a won fight, adds one offered card to your deck (or skips with -1) and starts the next fight.",
                {
                    "type": "object",
                    "properties": {
                        "choice_index": { "type": "integer", "minimum": -1, "description": "0-based index into reward_choices, or -1 to skip" }
                    },
                    "required": ["choice_index"]
                },
                _on_choose_reward,
                ui_meta,
                {
                    "title": "Choose Reward",
                    "annotations": { "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false }
                }
            )
        "cards_new_run":
            MCPServer.register_function(
                "cards_new_run",
                "Starts a new run with the starter deck. Only available when the run is over.",
                { "type": "object", "properties": {}, "required": [] },
                _on_new_run,
                {},
                {
                    "title": "Start New Run",
                    "annotations": { "readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false }
                }
            )

func _register_static_mcp_capabilities() -> void:
    MCPServer.register_function(
        "cards_get_state",
        "Returns the card battle state: phase, your HP/shield/energy, your hand, the enemy and its next intent, and which tools the current phase allows.",
        { "type": "object", "properties": {}, "required": [] },
        _on_get_state,
        { "ui": { "resourceUri": UI_URI } },
        {
            "title": "Get Card Battle State",
            "annotations": { "readOnlyHint": true, "openWorldHint": false }
        }
    )
    MCPServer.register_dynamic_resource(
        CATALOG_URI,
        "Card Catalog",
        "application/json",
        "Every card in the game with cost and effect. Static.",
        func() -> String:
            return JSON.stringify(CARDS, "  ")
    )
    MCPServer.register_dynamic_resource(
        DECK_URI,
        "Current Deck",
        "application/json",
        "Card ids in the player's master deck, with counts.",
        func() -> String:
            var counts = {}
            for card_id in deck:
                counts[card_id] = counts.get(card_id, 0) + 1
            return JSON.stringify({ "size": deck.size(), "cards": counts }, "  ")
    )
    MCPServer.register_dynamic_resource(
        UI_URI,
        "Lantern Duel Table",
        "text/html;profile=mcp-app",
        "Interactive card table: click cards to play them, end the turn, or pick a reward.",
        _get_table_html
    )

# --- Tool Callback Handlers ---
func _on_get_state(_args: Dictionary) -> Dictionary:
    return _ok_with_state("")

func _on_play_card(args: Dictionary) -> Dictionary:
    return _respond(_play_card(int(args.get("hand_index", -1)), str(args.get("card_id", ""))), "Card played.")

func _on_end_turn(_args: Dictionary) -> Dictionary:
    return _respond(_end_turn(), "Turn ended.")

func _on_choose_reward(args: Dictionary) -> Dictionary:
    return _respond(_choose_reward(int(args.get("choice_index", -1))), "Reward resolved.")

func _on_new_run(_args: Dictionary) -> Dictionary:
    if phase != "game_over":
        return _respond("The run is still going (phase is '%s')." % phase, "")
    _start_run()
    return _ok_with_state("New run started.")

func _respond(error: String, success_message: String) -> Dictionary:
    if error != "":
        # Tell the model how to recover; its tool list may be stale.
        return { "isError": true, "content": [{ "type": "text", "text": error + " Call cards_get_state to see the phase and available tools." }] }
    return _ok_with_state(success_message)

func _ok_with_state(message: String) -> Dictionary:
    var payload = { "state": _state_snapshot() }
    if message != "":
        payload["message"] = message
    return { "isError": false, "content": [{ "type": "text", "text": JSON.stringify(payload, "  ") }] }

func _state_snapshot() -> Dictionary:
    var hand_data = []
    for i in hand.size():
        var card: Dictionary = CARDS[hand[i]]
        hand_data.append({
            "hand_index": i,
            "id": hand[i],
            "name": card["name"],
            "cost": card["cost"],
            "text": card["text"],
            "playable": phase == "player_turn" and card["cost"] <= energy,
        })
    var rewards = []
    for i in reward_choices.size():
        var card: Dictionary = CARDS[reward_choices[i]]
        rewards.append({ "choice_index": i, "id": reward_choices[i], "name": card["name"], "cost": card["cost"], "text": card["text"] })
    var state = {
        "phase": phase,
        "available_tools": ALWAYS_TOOLS + PHASE_TOOLS.get(phase, []),
        "fight": "%d/%d" % [min(encounter_index + 1, ENCOUNTERS.size()), ENCOUNTERS.size()],
        "turn": turn,
        "player": {
            "hp": player_hp,
            "max_hp": PLAYER_MAX_HP,
            "shield": player_shield,
            "energy": energy,
            "max_energy": MAX_ENERGY,
        },
        "hand": hand_data,
        "draw_pile_count": draw_pile.size(),
        "discard_pile_count": discard_pile.size(),
        "deck_size": deck.size(),
    }
    if phase == "player_turn":
        state["enemy"] = {
            "name": enemy["name"],
            "hp": enemy["hp"],
            "max_hp": enemy["max_hp"],
            "shield": enemy["shield"],
            "burn": enemy["burn"],
            "strength": enemy["strength"],
            "next_intent": _current_intent(),
        }
    if phase == "reward":
        state["reward_choices"] = rewards
    if phase == "game_over":
        state["result"] = result
    return state

# --- MCP App (HTML widget) ---
func _get_table_html() -> String:
    # Embed state as JSON instead of %-formatting so CSS/JS need no escaping.
    var state_json = JSON.stringify(_state_snapshot()).replace("</", "<\\/")
    return """<!DOCTYPE html>
<html>
<head>
<meta charset="UTF-8">
<title>Lantern Duel</title>
<style>
  body { margin: 0; padding: 16px; background: #14111c; color: #eee6d8; font-family: system-ui, sans-serif; }
  h1 { font-size: 18px; margin: 0 0 4px; color: #f5c46b; }
  .muted { color: #9a90a8; font-size: 12px; }
  .row { display: flex; gap: 10px; flex-wrap: wrap; margin: 12px 0; }
  .panel { background: #201b2b; border: 1px solid #3a3150; border-radius: 10px; padding: 10px 12px; flex: 1; min-width: 200px; }
  .card { width: 120px; min-height: 150px; background: #2c2440; border: 1px solid #5c4b80; border-radius: 10px;
          padding: 8px; cursor: pointer; text-align: left; color: inherit; font: inherit; }
  .card:hover { border-color: #f5c46b; }
  .card:disabled { opacity: 0.4; cursor: not-allowed; }
  .cost { float: right; background: #f5c46b; color: #14111c; border-radius: 50%; width: 20px; height: 20px;
          text-align: center; font-weight: bold; font-size: 12px; line-height: 20px; }
  .name { font-weight: bold; margin-bottom: 6px; }
  .text { font-size: 12px; color: #c9bfd8; }
  .btn { background: #f5c46b; color: #14111c; border: 0; border-radius: 8px; padding: 8px 14px; font-weight: bold; cursor: pointer; }
  #console { font-family: monospace; font-size: 11px; color: #8fd19e; max-height: 90px; overflow-y: auto; }
</style>
</head>
<body>
<h1>Lantern Duel</h1>
<div class="muted" id="sub"></div>
<div class="row" id="status"></div>
<div class="row" id="cards"></div>
<div class="row" id="actions"></div>
<div id="console"></div>
<script>
const STATE = """ + state_json + """;

function el(tag, cls, text) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
}
function log(msg) {
  const c = document.getElementById('console');
  c.appendChild(el('div', '', msg));
  c.scrollTop = c.scrollHeight;
}
function callTool(name, args) {
  // Lock the table until the result arrives: hand indices shift after each play.
  document.querySelectorAll('button').forEach(b => b.disabled = true);
  log('-> ' + name + ' ' + JSON.stringify(args));
  window.parent.postMessage({ jsonrpc: '2.0', method: 'tools/call', params: { name: name, arguments: args } }, '*');
}
function cardButton(card, onClick, enabled) {
  const b = el('button', 'card');
  b.appendChild(el('span', 'cost', String(card.cost)));
  b.appendChild(el('div', 'name', card.name));
  b.appendChild(el('div', 'text', card.text));
  b.disabled = !enabled;
  b.onclick = onClick;
  return b;
}

let current = STATE;

function render(s) {
current = s;
['status', 'cards', 'actions'].forEach(id => document.getElementById(id).textContent = '');
document.getElementById('sub').textContent =
  'Fight ' + s.fight + ' · Turn ' + s.turn + ' · Phase: ' + s.phase;
const status = document.getElementById('status');
const you = el('div', 'panel');
you.appendChild(el('div', 'name', 'You'));
you.appendChild(el('div', 'text', 'HP ' + s.player.hp + '/' + s.player.max_hp + ' · Shield ' + s.player.shield +
  ' · Energy ' + s.player.energy + '/' + s.player.max_energy));
status.appendChild(you);
if (s.enemy) {
  const foe = el('div', 'panel');
  const i = s.enemy.next_intent;
  foe.appendChild(el('div', 'name', s.enemy.name));
  foe.appendChild(el('div', 'text', 'HP ' + s.enemy.hp + '/' + s.enemy.max_hp + ' · Shield ' + s.enemy.shield +
    ' · Burn ' + s.enemy.burn + ' · Next: ' + i.type + ' ' + i.value));
  status.appendChild(foe);
}

const cards = document.getElementById('cards');
const actions = document.getElementById('actions');
if (s.phase === 'player_turn') {
  s.hand.forEach(c => cards.appendChild(cardButton(c, () => callTool('cards_play_card', { hand_index: c.hand_index, card_id: c.id }), c.playable)));
  const end = el('button', 'btn', 'End turn');
  end.onclick = () => callTool('cards_end_turn', {});
  actions.appendChild(end);
} else if (s.phase === 'reward') {
  s.reward_choices.forEach(c => cards.appendChild(cardButton(c, () => callTool('cards_choose_reward', { choice_index: c.choice_index }), true)));
  const skip = el('button', 'btn', 'Skip reward');
  skip.onclick = () => callTool('cards_choose_reward', { choice_index: -1 });
  actions.appendChild(skip);
} else if (s.phase === 'game_over') {
  cards.appendChild(el('div', 'name', s.result === 'won' ? 'Victory!' : 'Defeated.'));
  const again = el('button', 'btn', 'New run');
  again.onclick = () => callTool('cards_new_run', {});
  actions.appendChild(again);
}
}

render(STATE);

window.addEventListener('message', (event) => {
  const data = event.data;
  if (!data || data.jsonrpc !== '2.0') return;
  if (data.error) {
    log('<- error: ' + data.error.message);
    render(current);
    return;
  }
  if (!data.result) return;
  // Tool results carry the new state as JSON text: re-render from it.
  const text = (data.result.content && data.result.content[0] && data.result.content[0].text) || '';
  try {
    const payload = JSON.parse(text);
    log('<- ' + (payload.message || 'ok'));
    render(payload.state || current);
  } catch (e) {
    log('<- ' + text);
    render(current);
  }
});
</script>
</body>
</html>
"""

# --- Human UI ---
func _setup_ui() -> void:
    set_anchors_preset(Control.PRESET_FULL_RECT)

    var bg = ColorRect.new()
    bg.color = Color(0.08, 0.07, 0.11)
    bg.set_anchors_preset(Control.PRESET_FULL_RECT)
    add_child(bg)

    var root = HBoxContainer.new()
    root.set_anchors_preset(Control.PRESET_FULL_RECT)
    root.add_theme_constant_override("separation", 0)
    add_child(root)

    var main = VBoxContainer.new()
    main.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    main.add_theme_constant_override("separation", 16)
    var main_margin = MarginContainer.new()
    main_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    for side in ["left", "right", "top", "bottom"]:
        main_margin.add_theme_constant_override("margin_" + side, 20)
    main_margin.add_child(main)
    root.add_child(main_margin)

    enemy_label = _make_rich_label(110)
    main.add_child(enemy_label)

    # Enemy figure: a colored block with the enemy's initial and an HP bar.
    var stage = CenterContainer.new()
    stage.size_flags_vertical = Control.SIZE_EXPAND_FILL
    main.add_child(stage)
    var figure_box = VBoxContainer.new()
    figure_box.add_theme_constant_override("separation", 8)
    stage.add_child(figure_box)
    enemy_figure = ColorRect.new()
    enemy_figure.custom_minimum_size = Vector2(160, 120)
    figure_box.add_child(enemy_figure)
    enemy_letter = Label.new()
    enemy_letter.set_anchors_preset(Control.PRESET_FULL_RECT)
    enemy_letter.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    enemy_letter.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    enemy_letter.add_theme_font_size_override("font_size", 64)
    enemy_letter.add_theme_color_override("font_color", Color(0.08, 0.07, 0.11))
    enemy_figure.add_child(enemy_letter)
    enemy_hp_bar = ProgressBar.new()
    enemy_hp_bar.custom_minimum_size = Vector2(160, 14)
    enemy_hp_bar.show_percentage = false
    var bar_fill = StyleBoxFlat.new()
    bar_fill.bg_color = Color(0.88, 0.48, 0.48)
    enemy_hp_bar.add_theme_stylebox_override("fill", bar_fill)
    figure_box.add_child(enemy_hp_bar)

    player_label = _make_rich_label(60)
    main.add_child(player_label)

    # Flow layout so a big hand (after Kindle) wraps instead of pushing the sidebar.
    # It holds card slots; see _make_card_slot().
    hand_box = HFlowContainer.new()
    hand_box.custom_minimum_size = Vector2(0, 150)
    hand_box.add_theme_constant_override("h_separation", 8)
    hand_box.add_theme_constant_override("v_separation", 8)
    main.add_child(hand_box)

    # Reward choices get their own panel, shown only in the reward phase.
    reward_panel = PanelContainer.new()
    reward_panel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
    var reward_style = StyleBoxFlat.new()
    reward_style.bg_color = Color(0.11, 0.09, 0.16)
    reward_style.border_color = Color(0.36, 0.29, 0.5)
    reward_style.set_border_width_all(1)
    reward_style.set_corner_radius_all(8)
    reward_style.set_content_margin_all(14)
    reward_panel.add_theme_stylebox_override("panel", reward_style)
    reward_panel.visible = false
    main.add_child(reward_panel)
    var reward_box = VBoxContainer.new()
    reward_box.add_theme_constant_override("separation", 10)
    reward_panel.add_child(reward_box)
    reward_title = Label.new()
    reward_title.text = "Choose a card for your deck"
    reward_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    reward_title.add_theme_color_override("font_color", Color(0.96, 0.77, 0.42))
    reward_box.add_child(reward_title)
    reward_row = HBoxContainer.new()
    reward_row.alignment = BoxContainer.ALIGNMENT_CENTER
    reward_row.add_theme_constant_override("separation", 12)
    reward_box.add_child(reward_row)
    skip_button = Button.new()
    skip_button.text = "Skip"
    skip_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
    skip_button.pressed.connect(func(): _human_action(_choose_reward(-1)))
    reward_box.add_child(skip_button)

    # Energy and the turn actions. These nodes persist; _refresh_ui() shows them by phase.
    action_box = HBoxContainer.new()
    action_box.add_theme_constant_override("separation", 10)
    main.add_child(action_box)
    energy_label = Label.new()
    action_box.add_child(energy_label)
    end_turn_button = Button.new()
    end_turn_button.text = "End Turn"
    end_turn_button.pressed.connect(func(): _human_action(_end_turn()))
    action_box.add_child(end_turn_button)
    new_run_button = Button.new()
    new_run_button.text = "New Run"
    new_run_button.pressed.connect(_start_run)
    action_box.add_child(new_run_button)

    # Sidebar: MCP view of the game
    var sidebar_bg = PanelContainer.new()
    sidebar_bg.custom_minimum_size = Vector2(340, 0)
    var style = StyleBoxFlat.new()
    style.bg_color = Color(0.05, 0.05, 0.08)
    style.content_margin_left = 14
    style.content_margin_right = 14
    style.content_margin_top = 14
    style.content_margin_bottom = 14
    sidebar_bg.add_theme_stylebox_override("panel", style)
    root.add_child(sidebar_bg)

    var sidebar = VBoxContainer.new()
    sidebar.add_theme_constant_override("separation", 8)
    sidebar_bg.add_child(sidebar)

    var title = Label.new()
    title.text = "MCP: Phase-Scoped Tools"
    title.add_theme_font_size_override("font_size", 18)
    title.add_theme_color_override("font_color", Color(0.96, 0.77, 0.42))
    sidebar.add_child(title)

    phase_label = Label.new()
    sidebar.add_child(phase_label)

    tools_label = Label.new()
    tools_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    tools_label.add_theme_color_override("font_color", Color(0.56, 0.82, 0.62))
    sidebar.add_child(tools_label)

    log_text = RichTextLabel.new()
    log_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
    log_text.scroll_following = true
    log_text.add_theme_font_size_override("normal_font_size", 12)
    sidebar.add_child(log_text)
    if mold_skin:
        sidebar.add_child(MoldSkins.make_credit_label())

func _make_rich_label(min_height: float) -> RichTextLabel:
    var label = RichTextLabel.new()
    label.bbcode_enabled = true
    label.fit_content = true
    label.custom_minimum_size = Vector2(0, min_height)
    return label

func _refresh_ui() -> void:
    if enemy_label == null:
        return
    phase_label.text = "Phase: %s" % phase

    if phase == "reward":
        enemy_label.text = "[font_size=26][color=#8fd19e]%s defeated![/color][/font_size]  (fight %d/%d cleared)\nHP restored by %d. Pick a card for your deck." % [
            enemy["name"], encounter_index, ENCOUNTERS.size(), HEAL_BETWEEN_FIGHTS]
        enemy_figure.visible = true
        enemy_hp_bar.visible = false
        enemy_letter.text = enemy["name"].substr(0, 1)
        if mold_skin:
            mold_skin.update_enemy(enemy, phase, {})
        else:
            enemy_figure.color = Color(enemy["color"]).darkened(0.6)
    elif phase == "player_turn":
        var intent = _current_intent()
        var intent_text = "\nNext intent: [b]%s %d[/b]" % [intent["type"], intent["value"]]
        enemy_label.text = "[font_size=26][color=#e07a7a]%s[/color][/font_size]  (fight %d/%d)\nHP %d/%d   Shield %d   Burn %d   Strength %d%s" % [
            enemy["name"], min(encounter_index + 1, ENCOUNTERS.size()), ENCOUNTERS.size(),
            enemy["hp"], enemy["max_hp"], enemy["shield"], enemy["burn"], enemy["strength"], intent_text]
        enemy_figure.visible = true
        enemy_hp_bar.visible = true
        enemy_letter.text = enemy["name"].substr(0, 1)
        enemy_hp_bar.max_value = enemy["max_hp"]
        enemy_hp_bar.value = enemy["hp"]
        if mold_skin:
            mold_skin.update_enemy(enemy, phase, intent)
        else:
            enemy_figure.color = Color(enemy["color"])
    else:
        var banner = "[color=#8fd19e]Victory! Every fight is cleared.[/color]" if result == "won" else "[color=#e07a7a]Defeated.[/color]"
        enemy_label.text = "[font_size=26]%s[/font_size]" % banner
        enemy_figure.visible = false
        enemy_hp_bar.visible = false

    player_label.text = "[font_size=20][color=#f5c46b]You[/color][/font_size]   HP %d/%d   Shield %d   Draw %d   Discard %d   Deck %d" % [
        player_hp, PLAYER_MAX_HP, player_shield, draw_pile.size(), discard_pile.size(), deck.size()]
    energy_label.text = "Energy %d/%d" % [energy, MAX_ENERGY]

    var fighting = phase == "player_turn"
    hand_box.visible = fighting
    energy_label.visible = fighting
    end_turn_button.visible = fighting
    reward_panel.visible = phase == "reward"
    new_run_button.visible = phase == "game_over"
    if mold_skin:
        mold_skin.update_energy(energy, MAX_ENERGY)

    _sync_hand_slots()

    # Reward cards are rebuilt only when the choices change. Mold builds a
    # control's mesh on its first frame, so rebuilding on every refresh (e.g. each
    # time an AI polls cards_get_state) can replace cards before they are drawn.
    var reward_key = "%s|%s" % [phase, reward_choices]
    if reward_key == shown_reward_key:
        return
    shown_reward_key = reward_key
    for slot in reward_row.get_children():
        slot.queue_free()
    if phase == "reward":
        for i in reward_choices.size():
            reward_row.add_child(_make_card_slot(CARDS[reward_choices[i]], true, func(): _human_action(_choose_reward(i)), "reward"))

# Keeps one slot per card in hand, matched by uid, so each card's view lives
# exactly as long as the card is in hand. Cards that stay keep their view (only
# playability updates), new cards get a new one, and cards that left are released.
func _sync_hand_slots() -> void:
    var wanted: Array = hand_uids if phase == "player_turn" else []
    var kept = {}
    for slot in hand_box.get_children():
        var uid = slot.get_meta("uid")
        if uid in wanted:
            kept[uid] = slot
        else:
            # Leave the tree now, so the indices below match the hand.
            var view = slot.get_node_or_null("CardView")
            if view and mold_skin:
                mold_skin.release_card(view)
            hand_box.remove_child(slot)
            slot.queue_free()
    for i in wanted.size():
        var card: Dictionary = CARDS[hand[i]]
        var playable = card["cost"] <= energy
        var slot: Control = kept.get(wanted[i])
        if slot == null:
            slot = _make_card_slot(card, playable, _on_human_play.bind(wanted[i]), "hand")
            slot.set_meta("uid", wanted[i])
            hand_box.add_child(slot)
        else:
            _set_card_playable(slot.get_node_or_null("CardView"), card, playable)
        hand_box.move_child(slot, i)

# A card is a fixed-size slot that the container positions, holding a free
# "CardView" button, so a skin can lift, tilt or fly the view without the
# container resetting it. The view keeps each part in its own node:
#   CardView/Content/Header/Name, CardView/Content/Header/Cost,
#   CardView/Content/Art (empty space for card art), CardView/Content/Rules
# `where` is "hand" or "reward".
func _make_card_slot(card: Dictionary, playable: bool, on_press: Callable, where: String) -> Control:
    var slot = Control.new()
    slot.custom_minimum_size = CARD_SIZE
    slot.mouse_filter = Control.MOUSE_FILTER_IGNORE
    var view = _make_card_view(card)
    view.disabled = not playable
    view.get_node("Content").modulate.a = 1.0 if playable else 0.5
    view.pressed.connect(on_press)
    slot.add_child(view)
    if mold_skin:
        mold_skin.decorate_card(view, card, playable, where)
    return slot

func _set_card_playable(view: Button, card: Dictionary, playable: bool) -> void:
    # The view is gone while a skin flies a played card out.
    if view == null or view.disabled == not playable:
        return
    view.disabled = not playable
    view.get_node("Content").modulate.a = 1.0 if playable else 0.5
    if mold_skin:
        mold_skin.update_card(view, card, playable)

func _make_card_view(card: Dictionary) -> Button:
    var view = Button.new()
    view.name = "CardView"
    view.set_anchors_preset(Control.PRESET_FULL_RECT)
    view.pivot_offset = CARD_SIZE * 0.5
    var content = VBoxContainer.new()
    content.name = "Content"
    content.mouse_filter = Control.MOUSE_FILTER_IGNORE
    content.set_anchors_preset(Control.PRESET_FULL_RECT)
    content.set_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 8)
    view.add_child(content)
    var header = HBoxContainer.new()
    header.name = "Header"
    header.mouse_filter = Control.MOUSE_FILTER_IGNORE
    content.add_child(header)
    var name_label = _make_card_label("Name", card["name"])
    name_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART # "Mirror Glass" does not fit on one line.
    name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    header.add_child(name_label)
    header.add_child(_make_card_label("Cost", "(%d)" % card["cost"]))
    var art = Control.new()
    art.name = "Art"
    art.mouse_filter = Control.MOUSE_FILTER_IGNORE
    art.size_flags_vertical = Control.SIZE_EXPAND_FILL
    content.add_child(art)
    var rules = _make_card_label("Rules", card["text"])
    rules.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    rules.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    rules.add_theme_font_size_override("font_size", 12)
    content.add_child(rules)
    var states = {
        "normal": Color(0.36, 0.29, 0.5),
        "hover": Color(0.96, 0.77, 0.42),
        "pressed": Color(0.96, 0.77, 0.42),
        "disabled": Color(0.2, 0.18, 0.25),
    }
    for state in states:
        var style = StyleBoxFlat.new()
        style.bg_color = Color(0.17, 0.14, 0.25) if state != "disabled" else Color(0.11, 0.1, 0.14)
        style.border_color = states[state]
        style.set_border_width_all(2)
        style.set_corner_radius_all(8)
        style.set_content_margin_all(8)
        view.add_theme_stylebox_override(state, style)
    return view

func _make_card_label(node_name: String, text: String) -> Label:
    var label = Label.new()
    label.name = node_name
    label.text = text
    label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    return label

# Bound to a card's uid: its hand index shifts as other cards are played.
func _on_human_play(card_uid: int) -> void:
    var hand_index = hand_uids.find(card_uid)
    if hand_index >= 0:
        _human_action(_play_card(hand_index))

func _human_action(error: String) -> void:
    if error != "":
        _log_message("Error: " + error)
    call_deferred("_refresh_ui")

func _refresh_tools_label() -> void:
    if tools_label:
        tools_label.text = "Registered tools:\n- " + "\n- ".join(ALWAYS_TOOLS + registered_phase_tools)

func _log_message(msg: String) -> void:
    print("[Lantern Duel] ", msg)
    if log_text:
        var time = Time.get_time_string_from_system()
        log_text.append_text("[%s] %s\n" % [time, msg])

func _on_mcp_tool_called(tool_name: String, arguments: Dictionary, response: Dictionary) -> void:
    if tool_name.begins_with("cards_"):
        var shown_args = arguments.duplicate()
        shown_args.erase("_meta")
        var status = "Error" if response.get("isError", false) else "OK"
        _log_message("AI Call: %s %s -> %s" % [tool_name, JSON.stringify(shown_args), status])
        if tool_name != "cards_get_state": # Read-only; nothing to redraw.
            call_deferred("_refresh_ui")
