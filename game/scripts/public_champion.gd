extends "public_ppo.gd"

const GameData = preload("res://scripts/data.gd")
const UNKNOWN := 255
const RUST_COLORS := ["white", "blue", "green", "red", "black"]

var _ids := {}
var _own_public: Array[bool] = []
var _known_rival: Array[Dictionary] = []
var _child: Dictionary = {}
var last_targets := PackedFloat32Array()
var search_work: Dictionary = {}


func choose_action(game: GameState, difficulty: int) -> Dictionary:
	var legal := game.legal_actions()
	if game.players.size() != 2 or difficulty != HARD:
		return {}
	_note_rival_move(game)
	last_targets.clear()
	var action: Dictionary
	if legal.size() == 1 and legal[0].type == "pass":
		action = legal[0]
	else:
		var response := _query(game, legal)
		var index := int(response.get("index", -1))
		if index < 0 or index >= legal.size():
			return {}
		action = legal[index]
		if response.get("targets") is Array and response.targets.size() == legal.size():
			last_targets = PackedFloat32Array(response.targets)
	record_action(action)
	return action


func record_action(action: Dictionary) -> void:
	if action.type == "reserve":
		_own_public.append(action.source == "market")
	elif action.type == "buy" and action.source == "reserved":
		_own_public.remove_at(action.slot)


func observe_turn(game: GameState) -> void:
	_note_rival_move(game)


func choose_returns(game: GameState, _difficulty: int) -> Array[int]:
	var answer := _query(game, [])
	var values: Array[int] = []
	for amount in answer.get("return", []):
		values.append(int(amount))
	return values


func choose_noble(game: GameState, _difficulty: int) -> int:
	var answer := _query(game, [])
	var external_id := int(answer.get("noble", -1))
	if external_id >= 0 and external_id < NOBLE_ORDER.size():
		for noble: Dictionary in game.eligible_nobles():
			if noble.cost == NOBLE_ORDER[external_id]:
				return noble.id
	return -1


func _note_rival_move(game: GameState) -> void:
	if _observed_round == game.round_number:
		return
	_observed_round = game.round_number
	var report: Dictionary = game.last_action
	if report.get("seat", game.current) == game.current:
		return
	if report.get("type") == "reserve":
		var visible: bool = report.source == "market"
		_known_rival.append({"public": visible, "tier": report.tier, "card": report.get("card", {})})
	elif report.get("type") == "buy" and report.source == "reserved":
		_known_rival.remove_at(report.slot)


func _query(game: GameState, legal: Array[Dictionary]) -> Dictionary:
	if not _start_worker():
		return {}
	var input := _position(game, legal)
	if input.is_empty():
		return {}
	var pipe: FileAccess = _child.stdio
	if not pipe.store_line(JSON.stringify(input)):
		push_error("Could not write to the public champion worker")
		return {}
	var line := pipe.get_line()
	if line.is_empty():
		var detail := ""
		if not OS.is_process_running(_child.pid):
			detail = _child.stderr.get_as_text()
		push_error("Public champion produced no reply: %s" % detail)
		return {}
	var result = JSON.parse_string(line)
	if not result is Dictionary or result.has("error"):
		push_error("Public champion response: %s" % JSON.stringify(result))
		return {}
	search_work = result.get("work", {})
	return result


func _position(game: GameState, legal: Array[Dictionary]) -> Dictionary:
	var players: Array[Dictionary] = []
	for seat in [game.starter, 1 - game.starter]:
		var player: Dictionary = game.players[seat]
		var held: Array[Dictionary] = []
		if seat == game.current:
			if _own_public.size() != player.reserved.size():
				push_error("Lost the public flags for own reservations")
				return {}
			for slot in player.reserved.size():
				var card: Dictionary = player.reserved[slot]
				held.append({"card": _id(card), "tier": card.tier - 1, "public": _own_public[slot]})
		else:
			if _known_rival.size() != player.reserved.size():
				push_error("Lost the public record of opponent reservations")
				return {}
			for known: Dictionary in _known_rival:
				held.append({"card": _id(known.card) if known.public else UNKNOWN,
					"tier": known.tier, "public": known.public})
		players.append({"gems": player.gems, "discounts": player.discounts, "score": player.score,
			"owned": player.owned.map(func(card: Dictionary) -> int: return _id(card)),
			"nobles": player.nobles.map(func(noble: Dictionary) -> int: return NOBLE_ORDER.find(noble.cost)),
			"reserved": held})
	var market: Array[int] = []
	for row: Array in game.market:
		for card: Dictionary in row:
			market.append(_id(card))
	var current := int(game.current != game.starter)
	return {"current": current, "turns": (game.round_number - 1) * 2 + current,
		"phase": game.phase, "final_round": game.final_round, "bank": game.bank, "market": market,
		"remaining": game.decks.map(func(deck: Array) -> int: return deck.size()),
		"nobles": game.nobles.map(func(noble: Dictionary) -> int: return NOBLE_ORDER.find(noble.cost)),
		"players": players, "legal": legal.map(_wire_action)}


func _wire_action(action: Dictionary) -> Dictionary:
	if action.type == "take":
		var tokens := [0, 0, 0, 0, 0]
		for color in action.gems:
			tokens[color] += 1
		return {"type": "take", "tokens": tokens}
	if action.get("source") == "deck":
		return {"type": "reserve_deck", "tier": action.tier}
	if action.get("source") == "reserved":
		return {"type": "buy_reserved", "slot": action.slot}
	return {"type": String(action.type) + "_market", "slot": action.tier * 4 + action.slot}


func _start_worker() -> bool:
	if not _child.is_empty():
		return true
	if not _load_id_mapping(String(hard_style.get("cards", ""))):
		return false
	var executable: String = hard_style.get("worker", "")
	var model: String = hard_style.get("weights", "")
	var iterations := str(int(hard_style.get("iterations", 24)))
	var seed_value := str(rng.randi())
	var arguments := PackedStringArray([model, iterations, seed_value])
	if hard_style.has("search_plan") or hard_style.has("torch_python"):
		arguments.append(String(hard_style.get("search_plan", "fixed")))
	if hard_style.has("torch_python"):
		arguments.append(String(hard_style.torch_python))
		arguments.append(String(hard_style.torch_backend))
	_child = OS.execute_with_pipe(executable, arguments)
	if _child.is_empty():
		push_error("Could not start the public champion worker")
	return not _child.is_empty()


func _load_id_mapping(path: String) -> bool:
	var source := FileAccess.open(path, FileAccess.READ)
	if source == null:
		push_error("Could not read the external card mapping")
		return false
	source.get_csv_line()
	var signatures := {}
	while not source.eof_reached():
		var row := source.get_csv_line()
		if row.size() != 9:
			continue
		var cost: Array[int] = []
		for index in range(4, 9):
			cost.append(int(row[index]))
		var key := _signature(int(row[1]), int(row[3]), RUST_COLORS.find(row[2]), cost)
		signatures[key] = int(row[0])
	source.close()
	for deck: Array in GameData.make_decks():
		for card: Dictionary in deck:
			var key := _signature(card.tier, card.points, card.color, card.cost)
			if not signatures.has(key):
				push_error("Card mismatch at local ID %d" % card.id)
				return false
			_ids[card.id] = signatures[key]
	if _ids.size() != 90 or signatures.size() != 90:
		push_error("Expected unique matching signatures for all 90 cards")
		return false
	return true


func _signature(tier: int, points: int, color: int, cost: Array) -> String:
	return "%d:%d:%d:%s" % [tier, points, color, JSON.stringify(cost)]


func _id(card: Dictionary) -> int:
	return UNKNOWN if card.is_empty() else int(_ids[card.id])


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and not _child.is_empty():
		if hard_style.has("search_measurement") and not search_work.is_empty():
			print("SEARCH_WORK ", JSON.stringify({"policy": hard_style.search_measurement,
				"work": search_work}))
		_child.stdio.close()
