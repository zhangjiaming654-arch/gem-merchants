extends "dueling_agent.gd"

# Adapter for domdomegg/splendor's public PPO checkpoint at 426fa50.
# GemMerchants validates every choice and never exposes a rival's blind cards.
const OBS_SIZE := 267
const HIDDEN := 512
const OUTPUTS := 77
const NOBLE_ORDER := [
	[4, 4, 0, 0, 0], [0, 4, 4, 0, 0], [0, 0, 4, 4, 0], [0, 0, 0, 4, 4], [4, 0, 0, 0, 4],
	[3, 3, 3, 0, 0], [0, 3, 3, 3, 0], [0, 0, 3, 3, 3], [3, 0, 0, 3, 3], [3, 3, 0, 0, 3],
]
const PAIRS := [[0, 1], [0, 2], [0, 3], [0, 4], [1, 2], [1, 3], [1, 4], [2, 3], [2, 4], [3, 4]]
const TRIPLES := [[0, 1, 2], [0, 1, 3], [0, 1, 4], [0, 2, 3], [0, 2, 4],
	[0, 3, 4], [1, 2, 3], [1, 2, 4], [1, 3, 4], [2, 3, 4]]

var _rival_reservations: Array[Dictionary] = []
var _observed_round := -1


func choose_action(game: GameState, difficulty: int) -> Dictionary:
	if game.players.size() != 2 or difficulty != HARD:
		return super(game, difficulty)
	_observe_rival(game)
	var legal := game.legal_actions()
	if legal.size() < 2:
		return {} if legal.is_empty() else legal[0]
	var logits := _logits(game)
	if logits.is_empty():
		return {}
	var best: Dictionary = {}
	var score := -INF
	for action: Dictionary in legal:
		var index := _action_index(action)
		if index < 0 or index >= OUTPUTS:
			push_error("Missing public PPO action mapping")
			return {}
		if logits[index] > score:
			score = logits[index]
			best = action
	return best


func choose_returns(game: GameState, difficulty: int) -> Array[int]:
	if game.players.size() != 2 or difficulty != HARD:
		return super(game, difficulty)
	var shadow: GameState = game.clone()
	var hand: Array = shadow.players[shadow.current].gems
	var result: Array[int] = [0, 0, 0, 0, 0, 0]
	for _step in game.required_discard():
		var logits := _logits(shadow)
		if logits.is_empty():
			return []
		var best := -1
		for color in GOLD + 1:
			if hand[color] > 0 and (best < 0 or logits[60 + color] > logits[60 + best]):
				best = color
		hand[best] -= 1
		shadow.bank[best] += 1
		result[best] += 1
	return result


func choose_noble(game: GameState, difficulty: int) -> int:
	if game.players.size() != 2 or difficulty != HARD:
		return super(game, difficulty)
	var logits := _logits(game)
	if logits.is_empty():
		return -1
	var best := -1
	var score := -INF
	for noble: Dictionary in game.eligible_nobles():
		var index := NOBLE_ORDER.find(noble.cost)
		if index < 0:
			push_error("Missing public PPO patron mapping")
			return -1
		if logits[66 + index] > score:
			score = logits[66 + index]
			best = noble.id
	return best


func _observe_rival(game: GameState) -> void:
	if _observed_round == game.round_number:
		return
	_observed_round = game.round_number
	var report: Dictionary = game.last_action
	if report.get("seat", game.current) != game.current:
		if report.get("type") == "reserve":
			_rival_reservations.append(report.get("card", {}))
		elif report.get("type") == "buy" and report.get("source") == "reserved":
			var slot: int = report.slot
			if slot >= 0 and slot < _rival_reservations.size():
				_rival_reservations.remove_at(slot)
	var actual_count: int = game.players[1 - game.current].reserved.size()
	while _rival_reservations.size() < actual_count:
		_rival_reservations.append({})
	if _rival_reservations.size() > actual_count:
		_rival_reservations.clear()


func _action_index(action: Dictionary) -> int:
	match action.type:
		"take":
			var gems: Array = action.gems
			if gems.size() == 1:
				return gems[0]
			if gems.size() == 2:
				return 25 + int(gems[0]) if gems[0] == gems[1] else 5 + PAIRS.find(gems)
			return 15 + TRIPLES.find(gems)
		"reserve":
			return 42 + int(action.tier) if action.source == "deck" else 30 + int(action.tier) * 4 + int(action.slot)
		"buy":
			return 57 + int(action.slot) if action.source == "reserved" else 45 + int(action.tier) * 4 + int(action.slot)
		"pass":
			return 76
	return -1


func _external_features(game: GameState) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for row: Array in game.market:
		for card: Dictionary in row:
			_card(out, card)
	for deck: Array in game.decks:
		out.append(deck.size() / 40.0)
	for amount in game.bank:
		out.append(amount / 7.0)
	for required: Array in NOBLE_ORDER:
		var present := false
		for noble: Dictionary in game.nobles:
			if noble.cost == required:
				present = true
				break
		out.append(float(present))
	for phase in ["action", "discard", "noble"]:
		out.append(float(game.phase == phase))
	out.append(minf(game.round_number / 60.0, 1.5))
	for offset in 2:
		var player: Dictionary = game.players[(game.current + offset) % 2]
		for amount in player.gems:
			out.append(amount / 10.0)
		for amount in player.discounts:
			out.append(amount / 7.0)
		out.append(player.score / 15.0)
		var known: Array = player.reserved if offset == 0 else _rival_reservations
		for slot in 3:
			_card(out, known[slot] if slot < known.size() else {})
		out.append(player.owned.size() / 20.0)
		out.append(player.nobles.size() / 5.0)
	assert(out.size() == OBS_SIZE)
	return out


func _card(out: PackedFloat32Array, card: Dictionary) -> void:
	if card.is_empty():
		for index in 12:
			out.append(0.0)
		return
	out.append(1.0)
	out.append(card.points / 5.0)
	for color in GOLD:
		out.append(float(color == card.color))
	for color in GOLD:
		out.append(card.cost[color] / 7.0)


func _logits(game: GameState) -> PackedFloat32Array:
	if not _open_external(String(hard_style.get("weights", ""))):
		return PackedFloat32Array()
	var hidden := _external_features(game)
	for index in range(3):
		hidden = _dense(_layers[index], hidden)
		if index < 2:
			for node in hidden.size():
				hidden[node] = maxf(0.0, hidden[node])
	return hidden


func _open_external(path: String) -> bool:
	if path == _loaded_path and not _layers.is_empty():
		return true
	var raw := FileAccess.get_file_as_bytes(path).to_float32_array()
	var sizes := [[OBS_SIZE, HIDDEN], [HIDDEN, HIDDEN], [HIDDEN, OUTPUTS]]
	var cursor := 0
	var layers: Array[Dictionary] = []
	for layer: Array in sizes:
		var split: int = cursor + layer[0] * layer[1]
		var end: int = split + layer[1]
		if end > raw.size():
			push_error("Incomplete public PPO checkpoint")
			return false
		layers.append({"size": layer[0], "weights": raw.slice(cursor, split), "bias": raw.slice(split, end)})
		cursor = end
	if cursor != raw.size():
		push_error("Invalid public PPO weight length")
		return false
	_loaded_path = path
	_layers = layers
	return true
