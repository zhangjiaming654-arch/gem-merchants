extends "merchant_ai.gd"

const Model = preload("duel_value_model.gd")
const FEATURE_COUNT := 37
const LEARNED_SETTINGS := {
	"critic_neural": true,
	"critic_weight": 2.8,
	"critic_window": 6.4
}


func _init() -> void:
	hard_style = LEARNED_SETTINGS.duplicate()


func choose_action(game: GameState, difficulty: int) -> Dictionary:
	if difficulty != HARD or game.players.size() != 2:
		return super(game, difficulty)
	var actions := game.legal_actions()
	if actions.is_empty():
		return {}
	var board := _read_board(game, difficulty)
	var before := _duel_targets_value(board)
	var best := -INF
	var best_action: Dictionary = {}
	var candidates: Array[Dictionary] = []
	for action in actions:
		var card: Dictionary = {}
		if action.get("source", "deck") != "deck":
			card = game.card_at(action)
		var payment := game.default_payment(card) if action.type == "buy" else []
		var after := _project(board, action, card, payment, difficulty)
		var score := _move_value(board, after, action, card, before, difficulty)
		score += rng.randf_range(0.0, 0.07)
		if score > best:
			best = score
			best_action = action
		candidates.append({"action": action, "after": after, "score": score})
	if board.final or best >= 39.0:
		return best_action
	var weight := float(hard_style.get("critic_weight", 1.0))
	var neural := bool(hard_style.get("critic_neural", false))
	var threshold := float(hard_style.get("critic_window", 4.0))
	var strongest := -INF
	for item: Dictionary in candidates:
		if item.score < best - threshold:
			continue
		var features := _after_features(item.after, item.action)
		var value: float = item.score + weight * _critic(features, neural)
		if value > strongest:
			strongest = value
			best_action = item.action
	return best_action


func _critic(values: Array[float], neural: bool) -> float:
	var x := PackedFloat32Array()
	x.resize(FEATURE_COUNT)
	var mean: Array = Model.NET_MEAN if neural else Model.LINEAR_MEAN
	var scale: Array = Model.NET_SCALE if neural else Model.LINEAR_SCALE
	var coefs: Array = Model.NET_WEIGHTS if neural else Model.LINEAR_WEIGHTS
	var value: float = Model.NET_BIAS if neural else Model.LINEAR_BIAS
	var phase := clampf((maxf(values[0], values[1]) + 0.27 * maxf(values[3], values[4]) - 0.25) / 0.78, 0.0, 1.0)
	for i in range(FEATURE_COUNT):
		x[i] = (values[i] - mean[i]) / scale[i]
		value += x[i] * (coefs[i] + phase * coefs[i + FEATURE_COUNT])
	if neural:
		for column in Model.NET_HIDDEN.size():
			var local: float = Model.NET_HIDDEN_BIAS[column]
			var row: Array = Model.NET_HIDDEN[column]
			for i in range(FEATURE_COUNT):
				local += x[i] * row[i]
			value += tanh(local) * Model.NET_OUTPUT[column]
	return clampf(value, -6.0, 6.0)


func _after_features(own: Dictionary, action: Dictionary) -> Array[float]:
	var rival: Dictionary = own.duel_rival
	var hero_pool := _portfolio_signals(own, own.gems, own.discounts, false)
	var rival_pool := _portfolio_signals(own, rival.gems, rival.discounts, true)
	var held: int = _total(own.gems)
	var rival_held: int = _total(rival.gems)
	var private_count: int = own.duel_reserved + int(action.type == "reserve") - int(action.type == "buy" and action.get("source") == "reserved")
	var right_to_last := 1.0 if not own.duel_reply else 0.0
	var feature: Array[float] = [
		own.score * 0.063, rival.score * 0.063, (own.score - rival.score) * 0.10,
		own.duel_owned * 0.085, rival.owned * 0.085,
		held * 0.10, rival_held * 0.10, own.gems[GOLD] * 0.35, rival.gems[GOLD] * 0.35,
		own.bank[GOLD] * 0.20, right_to_last, 1.0 if own.final else 0.0,
		private_count * 0.33, (own.duel_owned - rival.owned) * 0.13,
		float(own.score >= GameState.WIN_SCORE), float(rival.score >= GameState.WIN_SCORE),
		_color_focus(own.discounts), _color_focus(rival.discounts),
		_noble_outlook(own.nobles, own.discounts), _noble_outlook(own.nobles, rival.discounts),
	]
	for value in hero_pool:
		feature.append(value)
	for value in rival_pool:
		feature.append(value)
	feature.append(float(action.type == "reserve" and action.get("source") == "deck"))
	return feature


func _color_focus(discounts: Array) -> float:
	var max_count := 0
	var sum := 0
	for color in range(GOLD):
		var count: int = discounts[color]
		max_count = maxi(max_count, count)
		sum += mini(3, count)
	return float(max_count) * 0.135 + float(sum) * 0.035


func _noble_outlook(nobles: Array, discounts: Array) -> float:
	var best := 0.0
	for noble: Dictionary in nobles:
		best = maxf(best, 1.0 / (1.0 + _noble_distance(noble, discounts)))
	return best


func _portfolio_signals(board: Dictionary, gems: Array, discounts: Array, market_only: bool) -> Array[float]:
	var best := 0.0
	var alternate := 0.0
	var accessible := 0.0
	var scored := 0.0
	var highest := 0
	var chain := 0.0
	var big := 0.0
	var untapped := 0
	for entry in board.cards:
		if market_only and entry.source != "market":
			continue
		var card: Dictionary = entry.card
		var missing: int = -gems[GOLD]
		var unavailable: int = -gems[GOLD]
		var total := 0
		var useful_colors := 0
		var double := false
		for color in range(GOLD):
			var cost := maxi(0, card.cost[color] - discounts[color])
			var gap := maxi(0, cost - gems[color])
			var supply: int = board.bank[color]
			total += cost
			missing += gap
			unavailable += maxi(0, gap - supply)
			if gap > 0 and supply > 0:
				useful_colors += 1
			if gap > 1 and supply >= 4:
				double = true
		var collect := maxi(mini(3, useful_colors), 2 if double else 0)
		var scarcity := maxi(0, unavailable)
		var tempo := 1.0 + float(maxi(0, missing)) * 0.28 + maxi(0, missing - collect) * 0.54 + scarcity * 0.45
		tempo += maxi(0, total - GameState.TOKEN_LIMIT) * 0.9
		var points: int = card.points
		var route := (points + 0.65) / tempo
		if route > best:
			alternate = best
			best = route
		else:
			alternate = maxf(alternate, route)
		if missing <= 0:
			accessible += 1.0
			scored += points * 0.22
			highest = maxi(highest, points)
		if points < 2:
			chain += 0.28 / tempo
		if points >= 3:
			big += 0.16 * points / tempo
		if total <= 3:
			untapped += 1
	return [best * 0.25, alternate * 0.25, accessible * 0.14, scored, highest * 0.2, chain, big, untapped * 0.18]
