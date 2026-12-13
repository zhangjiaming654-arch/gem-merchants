extends RefCounted

const GameState = preload("res://scripts/game_state.gd")
const EASY := 0
const NORMAL := 1
const HARD := 2
const GOLD := GameState.GOLD

var rng := RandomNumberGenerator.new()


func choose_action(game: GameState, difficulty: int) -> Dictionary:
	var actions: Array = game.legal_actions()
	if actions.is_empty():
		return {}
	var board := _read_board(game, difficulty)
	var before := 0.0
	if difficulty != EASY:
		before = _best_purchase(board.cards, board, difficulty)
	var best: Dictionary = actions[0]
	var best_value := -INF
	for action: Dictionary in actions:
		var card: Dictionary = {}
		var payment: Array = []
		if action.get("source", "deck") != "deck":
			card = game.card_at(action)
		if action.type == "buy":
			payment = game.default_payment(card)
		var projected := _project(board, action, card, payment, difficulty)
		var value := _move_value(board, projected, action, card, before, difficulty)
		var noise := 0.07
		if difficulty == EASY:
			noise = 2.9
		value += rng.randf_range(0.0, noise)
		if value > best_value:
			best_value = value
			best = action
	return best


func choose_returns(game: GameState, difficulty: int) -> Array[int]:
	var board := _read_board(game, difficulty)
	var hand := _trim_hand(board, difficulty)
	var returned: Array[int] = []
	for color in range(6):
		returned.append(int(board.gems[color]) - int(hand[color]))
	return returned


func choose_noble(game: GameState, difficulty: int) -> int:
	var eligible: Array = game.eligible_nobles()
	if eligible.is_empty():
		return -1
	if difficulty == EASY:
		return int(eligible[rng.randi_range(0, eligible.size() - 1)].id)
	return int(_prefer_noble(eligible, _read_board(game, difficulty)).id)


func _read_board(game: GameState, difficulty: int) -> Dictionary:
	var player: Dictionary = game.players[game.current]
	var rivals: Array[Dictionary] = []
	var rival_high := 0
	for offset in range(1, game.players.size()):
		var seat: int = (game.current + offset) % game.players.size()
		var other: Dictionary = game.players[seat]
		rival_high = maxi(rival_high, other.score)
		if game.final_round and seat == game.starter:
			break
		rivals.append({"score": other.score, "discounts": other.discounts, "gems": other.gems})
	var cards: Array[Dictionary] = []
	for tier in range(game.market.size()):
		for slot in range(game.market[tier].size()):
			var card: Dictionary = game.market[tier][slot]
			if not card.is_empty():
				cards.append({"card": card, "source": "market"})
	for slot in range(player.reserved.size()):
		cards.append({"card": player.reserved[slot], "source": "reserved"})
	var board := {
		"cards": cards, "nobles": game.nobles, "bank": game.bank,
		"rivals": rivals, "rival_high": rival_high, "score": player.score,
		"gems": player.gems, "discounts": player.discounts, "final": game.final_round,
		"rush": clampf((maxi(player.score, rival_high - 1) - 4.0) / 10.0, 0.0, 1.0),
		"risk": {},
	}
	if difficulty == HARD:
		for entry: Dictionary in cards:
			if entry.source == "market":
				board.risk[entry.card.id] = _rival_pressure(entry.card, rivals, board.nobles)
	return board


func _project(board: Dictionary, action: Dictionary, card: Dictionary, payment: Array,
		difficulty: int) -> Dictionary:
	# Unrevealed replacement cards and opponents' private reservations stay unknown.
	var projected := board.duplicate()
	projected.gems = board.gems.duplicate()
	projected.bank = board.bank.duplicate()
	match action.type:
		"take":
			for color: int in action.gems:
				projected.gems[color] += 1
				projected.bank[color] -= 1
		"reserve":
			if projected.bank[GOLD] > 0:
				projected.gems[GOLD] += 1
				projected.bank[GOLD] -= 1
			if not card.is_empty():
				projected.cards = _replace_card(board.cards, card, true)
		"buy":
			for color in range(6):
				projected.gems[color] -= payment[color]
				projected.bank[color] += payment[color]
			projected.discounts = board.discounts.duplicate()
			projected.discounts[card.color] += 1
			projected.cards = _replace_card(board.cards, card, false)
			projected.score += card.points
	if _total(projected.gems) > GameState.TOKEN_LIMIT:
		var hand := _trim_hand(projected, difficulty)
		for color in range(6):
			projected.bank[color] += projected.gems[color] - hand[color]
		projected.gems = hand
	var eligible: Array[Dictionary] = []
	for noble: Dictionary in board.nobles:
		if _noble_distance(noble, projected.discounts) == 0:
			eligible.append(noble)
	if not eligible.is_empty():
		var award := eligible[0]
		if difficulty != EASY:
			award = _prefer_noble(eligible, board)
		projected.score += award.points
		projected.nobles = board.nobles.duplicate()
		projected.nobles.erase(award)
	return projected


func _move_value(board: Dictionary, projected: Dictionary, action: Dictionary, card: Dictionary,
		before: float, difficulty: int) -> float:
	if action.type == "pass":
		return -50.0
	var score_gain: int = projected.score - board.score
	var hand_gain: float = (_total(projected.gems) - _total(board.gems)) * 0.3
	hand_gain += (projected.gems[GOLD] - board.gems[GOLD]) * 0.8
	if difficulty == EASY:
		return _easy_value(board, projected, action, card, score_gain, hand_gain)
	var next := _best_purchase(projected.cards, projected, difficulty)
	var value := hand_gain
	match action.type:
		"buy":
			value = _purchase_value(card, board) + hand_gain * 0.65
			if difficulty == HARD:
				value += 0.45 * _pressure_for(board, card, action.source)
		"take":
			value += 0.85 * maxf(0.0, next - before)
			if projected.gems == board.gems:
				value -= 2.0
		"reserve":
			value -= 0.55
			value += 0.62 * maxf(0.0, next - before)
			if not card.is_empty():
				var missing := _missing(card, projected)
				if missing > 0 and missing <= 3:
					value += _purchase_value(card, board) * 0.12
				if difficulty == HARD:
					value += _pressure_for(board, card, action.source)
	if difficulty == HARD:
		# Re-evaluate the strongest public purchase still available on the following turn.
		value += next * (0.54 if action.type == "buy" else 0.38)
	if board.final:
		var denial := 0.0
		if not card.is_empty() and difficulty == HARD:
			denial = _pressure_for(board, card, action.source)
		return score_gain * 9.0 + denial - (0.35 if action.type == "buy" else 0.0)
	if projected.score >= GameState.WIN_SCORE:
		return 18.0 + score_gain * 2.0 + value * 0.25
	return value


func _easy_value(board: Dictionary, projected: Dictionary, action: Dictionary,
		card: Dictionary, score_gain: int, hand_gain: float) -> float:
	if board.final:
		return 6.0 * score_gain - (0.25 if action.type == "buy" else 0.0)
	if projected.score >= GameState.WIN_SCORE:
		return 20.0 + score_gain
	match action.type:
		"buy":
			return 4.1 + score_gain * 0.7 + hand_gain * 1.5
		"reserve":
			return 0.15 + hand_gain + (0.35 if not card.is_empty() else 0.0)
		_:
			return 1.5 + hand_gain - (2.0 if projected.gems == board.gems else 0.0)


func _purchase_value(card: Dictionary, board: Dictionary) -> float:
	var rush: float = board.rush
	var future_bonus := lerpf(2.75, 0.55, rush)
	var color_use := 0
	for entry: Dictionary in board.cards:
		if entry.card.cost[card.color] > board.discounts[card.color]:
			color_use += 1
	future_bonus += minf(color_use * 0.1, 0.5) * (1.0 - rush)
	var noble_progress := 0.0
	var already_eligible := false
	for noble: Dictionary in board.nobles:
		var distance := _noble_distance(noble, board.discounts)
		if distance == 0:
			already_eligible = true
		if board.discounts[card.color] < noble.cost[card.color]:
			var progress := 2.3 / float(distance)
			if distance == 1:
				progress = 3.0 * lerpf(0.9, 1.9, rush)
			noble_progress = maxf(noble_progress, progress)
	if already_eligible:
		noble_progress = minf(noble_progress, 0.85)
	var printed_remaining := 0
	for color in range(5):
		printed_remaining += maxi(0, card.cost[color] - board.discounts[color])
	return future_bonus + float(card.points) * lerpf(0.9, 1.9, rush) + noble_progress - printed_remaining * 0.11


func _best_purchase(cards: Array, board: Dictionary, difficulty: int) -> float:
	var best := 0.0
	var alternate := 0.0
	for entry: Dictionary in cards:
		var card: Dictionary = entry.card
		var missing := _missing(card, board)
		if missing >= 7:
			continue
		var distance := 1.0 + float(missing) * 0.48
		if difficulty == HARD:
			distance = _hard_distance(card, board, missing)
		var value := _purchase_value(card, board) / distance
		if difficulty == HARD:
			value *= 1.0 - 0.105 * minf(_pressure_for(board, card, entry.source), 3.0)
		if value > best:
			alternate = best
			best = value
		else:
			alternate = maxf(alternate, value)
	return best + (alternate * 0.18 if difficulty == HARD else 0.0)


func _trim_hand(board: Dictionary, difficulty: int) -> Array:
	var hand: Array = board.gems.duplicate()
	var proposed := board.duplicate()
	var keep_weights: Array[float] = []
	for color in range(5):
		var weight := 0.0
		for entry: Dictionary in board.cards:
			var required := maxi(0, entry.card.cost[color] - board.discounts[color])
			if required > 0:
				weight += minf(0.30, (entry.card.points + 1.0) * 0.045)
		keep_weights.append(weight)
	while _total(hand) > GameState.TOKEN_LIMIT:
		var discard_color := -1
		var best_value := -INF
		for color in range(6):
			if hand[color] == 0:
				continue
			var value := rng.randf() if difficulty == EASY else 0.0
			if color == GOLD:
				value -= 1.85
			elif difficulty != EASY:
				value -= keep_weights[color] / float(hand[color])
			if difficulty != EASY:
				hand[color] -= 1
				proposed.gems = hand
				value += _best_purchase(proposed.cards, proposed, difficulty)
				hand[color] += 1
			if value > best_value:
				best_value = value
				discard_color = color
		hand[discard_color] -= 1
	return hand


func _missing(card: Dictionary, board: Dictionary) -> int:
	var missing := 0
	for color in range(5):
		missing += maxi(0, card.cost[color] - board.discounts[color] - board.gems[color])
	return maxi(0, missing - board.gems[GOLD])


func _hard_distance(card: Dictionary, board: Dictionary, missing: int) -> float:
	if missing == 0:
		return 1.0
	var pay_total := 0
	var unavailable := 0
	var distinct := 0
	var pair := 0
	for color in range(GOLD):
		var cost := maxi(0, card.cost[color] - board.discounts[color])
		var need := maxi(0, cost - board.gems[color])
		pay_total += cost
		unavailable += maxi(0, need - board.bank[color])
		if need > 0 and board.bank[color] > 0:
			distinct += 1
		if need > 1 and board.bank[color] >= 4:
			pair = 2
	var gather := maxi(mini(3, distinct), pair)
	var after_gather := maxi(0, missing - gather)
	var scarcity := maxi(0, unavailable - board.gems[GOLD])
	var cap_shortfall := maxi(0, pay_total - GameState.TOKEN_LIMIT)
	return 1.0 + missing * 0.36 + after_gather * 0.43 + scarcity * 0.30 + cap_shortfall * 0.75


func _rival_pressure(card: Dictionary, rivals: Array, nobles: Array) -> float:
	var pressure := 0.0
	for other: Dictionary in rivals:
		if _missing(card, other) != 0:
			continue
		var gain: int = card.points
		for noble: Dictionary in nobles:
			if _noble_distance(noble, other.discounts) == 1 and other.discounts[card.color] < noble.cost[card.color]:
				gain += noble.points
				break
		var contest := 0.45 + float(gain) * 0.27
		if other.score + gain >= GameState.WIN_SCORE:
			contest += 1.7
		elif other.score >= 11:
			contest += 0.35
		pressure = maxf(pressure, contest)
	return pressure


func _pressure_for(board: Dictionary, card: Dictionary, source: String) -> float:
	return float(board.risk.get(card.id, 0.0)) if source == "market" else 0.0


func _prefer_noble(eligible: Array, board: Dictionary) -> Dictionary:
	var best: Dictionary = eligible[0]
	var value := -INF
	for noble: Dictionary in eligible:
		var priority := 0.0
		for rival: Dictionary in board.rivals:
			var distance := _noble_distance(noble, rival.discounts)
			priority += (1.0 + float(rival.score) * 0.08) / (1.0 + float(distance) * 2.0)
		if priority > value:
			best = noble
			value = priority
	return best


func _noble_distance(noble: Dictionary, discounts: Array) -> int:
	var distance := 0
	for color in range(5):
		distance += maxi(0, noble.cost[color] - discounts[color])
	return distance


func _replace_card(cards: Array, card: Dictionary, reserved: bool) -> Array[Dictionary]:
	var visible: Array[Dictionary] = []
	for entry: Dictionary in cards:
		if entry.card.id != card.id:
			visible.append(entry)
		elif reserved:
			visible.append({"card": card, "source": "reserved"})
	return visible


func _total(hand: Array) -> int:
	var total := 0
	for count: int in hand:
		total += count
	return total
