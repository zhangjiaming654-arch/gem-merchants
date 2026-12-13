extends "merchant_ai_v17.gd"

const CHIP_OVERFLOW_WEIGHT := 0.32
const RESERVATION_WEIGHT := 0.85
const ROUTE_WEIGHT := 0.55


func _init() -> void:
	super()
	hard_style.merge({
		"chip_overflow": CHIP_OVERFLOW_WEIGHT,
		"reservation_discipline": RESERVATION_WEIGHT,
		"efficient_routes": ROUTE_WEIGHT,
		"score_tempo": 0.38,
		"noble": 0.65
	})


func choose_action(game: GameState, difficulty: int) -> Dictionary:
	if difficulty == HARD and game.players.size() == 2 and not game.final_round:
		var leader := maxi(game.players[0].score, game.players[1].score)
		if leader < int(hard_style.get("tact_start", 2)):
			# Use the same revised root ranking before deeper search is enabled.
			var options := _rank_observed(game)
			return {} if options.is_empty() else options[0].move
	return super(game, difficulty)


func _read_board(game: GameState, difficulty: int) -> Dictionary:
	var board := super(game, difficulty)
	if not board.has("duel_rival") or board.final:
		return board
	if _setting("efficient_routes") > 0.0:
		board.efficient_targets = _efficient_targets(board.duel_targets)
		board.route_before = _best_efficient_route(board)
	return board


func _move_value(board: Dictionary, projected: Dictionary, action: Dictionary,
		card: Dictionary, before: float, difficulty: int) -> float:
	var value := super(board, projected, action, card, before, difficulty)
	if board.final or not board.has("duel_rival") or value >= 39.0:
		return value
	match action.type:
		"take":
			value -= _setting("chip_overflow") * _overflow_cost(board, projected, action)
		"reserve":
			if _setting("reservation_discipline") > 0.0:
				value -= _setting("reservation_discipline") * _reservation_cost(board, projected, card)
		"buy":
			var scores := maxi(board.score, board.duel_rival.score - 1)
			var conversion := clampf((scores - 3.0) / 7.0, 0.0, 1.0)
			var discounts := clampf((int(board.duel_owned) - 2.0) / 4.0, 0.0, 1.0)
			var points: int = projected.score - board.score
			value += maxf(conversion, discounts * 0.65) * _setting("score_tempo") * (points - 0.8)
	if board.has("efficient_targets") and action.type != "pass":
		var route_after := _best_efficient_route(projected)
		var route_before: float = board.route_before
		if action.type == "buy" and card.id in board.efficient_targets:
			# Completing a route has value even though that target leaves the market.
			route_after += _efficient_route(board.duel_by_id[card.id], board) * 0.75
		value += _setting("efficient_routes") * (route_after - route_before)
	return value


func _setting(key: String) -> float:
	return float(hard_style.get(key, 0.0))


func _overflow_cost(board: Dictionary, projected: Dictionary, action: Dictionary) -> float:
	var overflow := maxi(0, _total(board.gems) + action.gems.size() - GameState.TOKEN_LIMIT)
	if overflow == 0:
		return 0.0
	if projected.gems == board.gems:
		return overflow * 1.8
	if _improves_purchase(board, projected, 1):
		# A full hand can still make a worthwhile exchange for a useful color.
		return overflow * 0.30
	return float(overflow)


func _reservation_cost(board: Dictionary, projected: Dictionary, card: Dictionary) -> float:
	var hand := _total(board.gems)
	var secured := false
	var pays_in := 4
	if not card.is_empty():
		pays_in = _missing(card, projected)
		var pressure := _pressure_for(board, card, "market")
		if pressure >= 2.0:
			var original := _duel_public_reply(board)
			var reply := _duel_public_reply(projected)
			if original.x >= GameState.WIN_SCORE and reply.x < GameState.WIN_SCORE:
				return 0.0
			secured = original.x - reply.x >= 2
	var unlocking: bool = projected.gems[GOLD] > board.gems[GOLD] and _improves_purchase(board, projected, 0)
	var occupation := 0.19 * int(board.duel_reserved)
	var crowding := maxi(0, hand - 6) * 0.18
	if pays_in <= 1 or unlocking:
		return (occupation + crowding) * 0.26
	var conversion_risk := 0.32 + 0.18 * mini(4, maxi(0, pays_in - 2))
	return (occupation + crowding + conversion_risk) * (0.48 if secured else 1.0)


func _improves_purchase(board: Dictionary, projected: Dictionary, margin: int) -> bool:
	for entry: Dictionary in projected.cards:
		if _missing(entry.card, projected) <= margin and _missing(entry.card, board) > margin:
			return true
	return false


func _efficient_targets(targets: Array) -> Dictionary:
	var selected := {}
	for target: Dictionary in targets:
		if target.card.tier != 2 or target.card.points != 2:
			continue
		var printed: Array = target.card.cost.filter(func(amount: int) -> bool: return amount > 0)
		printed.sort()
		if printed == [5] or printed == [1, 2, 4]:
			selected[target.card.id] = true
	return selected


func _best_efficient_route(board: Dictionary) -> float:
	var best := 0.0
	for id in board.efficient_targets:
		if board.duel_by_id.has(id):
			best = maxf(best, _efficient_route(board.duel_by_id[id], board))
	return best


func _efficient_route(target: Dictionary, board: Dictionary) -> float:
	var missing := _missing(target.card, board)
	if missing > 4 or target.total > GameState.TOKEN_LIMIT:
		return 0.0
	var support := 0
	for color in GOLD:
		var gap := maxi(0, int(target.cost[color]) - int(board.gems[color]))
		support += mini(gap, int(board.bank[color]))
	var shortage := maxi(0, missing - support)
	var availability := 1.0 / (1.0 + 0.55 * float(target.pressure))
	return availability / (1.0 + 0.70 * missing + 1.6 * shortage)
