extends RefCounted

const Game = preload("res://scripts/game_state.gd")
const GOLD := Game.GOLD
const STATE_SIZE := 241
const ACTION_SIZE := 48
const MAX_ACTIONS := 45


func observe(game: Game, legal: Array[Dictionary]) -> Dictionary:
	assert(game.players.size() == 2 and game.phase == "action")
	var own: Dictionary = game.players[game.current]
	var rival: Dictionary = game.players[1 - game.current]
	var state := PackedFloat32Array([
		float(game.current == game.starter), float(game.final_round), minf(game.round_number / 32.0, 2.0),
		own.score / 15.0, rival.score / 15.0, own.owned.size() / 20.0, rival.owned.size() / 20.0,
		own.reserved.size() / 3.0, rival.reserved.size() / 3.0,
	])
	for gems: Array in [game.bank, own.gems, rival.gems]:
		for color in GOLD + 1:
			state.append(gems[color] / (5.0 if color == GOLD else 4.0))
	for discounts: Array in [own.discounts, rival.discounts]:
		for amount in discounts:
			state.append(amount / 6.0)
	for tier in range(3):
		state.append(game.decks[tier].size() / float(40 - tier * 10))
	var market: Array[Dictionary] = []
	for row: Array in game.market:
		var visible: Array[Dictionary] = []
		for card: Dictionary in row:
			if not card.is_empty():
				visible.append(card)
		market.append_array(visible)
		_append_cards(state, visible, 4)
	_append_cards(state, own.reserved, 3)
	var nobles := _sorted_cards(game.nobles)
	for slot in range(3):
		var noble: Dictionary = nobles[slot] if slot < nobles.size() else {}
		state.append(float(not noble.is_empty()))
		state.append(float(noble.get("points", 0)) / 3.0)
		for color in GOLD:
			state.append(0.0 if noble.is_empty() else noble.cost[color] / 4.0)
	var targets := market.duplicate()
	targets.append_array(own.reserved)
	var public_reply := _public_replies(game, market, rival)
	var actions: Array[PackedFloat32Array] = []
	for move: Dictionary in legal:
		actions.append(_action_features(game, move, own, rival, targets, public_reply))
	assert(state.size() == STATE_SIZE and actions.size() <= MAX_ACTIONS)
	return {"state": state, "actions": actions}


func _action_features(game: Game, move: Dictionary, own: Dictionary, rival: Dictionary,
		targets: Array[Dictionary], public_reply: Dictionary) -> PackedFloat32Array:
	var taking: bool = move.type == "take"
	var buying: bool = move.type == "buy"
	var reserving: bool = move.type == "reserve"
	var blind: bool = move.get("source", "") == "deck"
	var own_slot: bool = move.get("source", "") == "reserved"
	var card := {} if blind else game.card_at(move)
	var tier: int = int(move.get("tier", -1)) if card.is_empty() else int(card.tier) - 1
	var values := PackedFloat32Array([
		float(taking), float(buying), float(reserving and not blind), float(blind),
		float(own_slot), float(move.type == "pass"),
		float(tier == 0), float(tier == 1), float(tier == 2),
	])
	_append_card(values, card)
	var hand: Array = own.gems.duplicate()
	var discounts: Array = own.discounts
	var gain := 0
	var change_in_reserve := int(reserving) - int(own_slot and buying)
	if taking:
		for color in move.gems:
			hand[color] += 1
	elif buying:
		var payment := game.default_payment(card)
		for color in GOLD + 1:
			hand[color] -= payment[color]
		discounts = own.discounts.duplicate()
		discounts[card.color] += 1
		gain = int(card.points) + _noble_gain(game.nobles, discounts)
	elif reserving and game.bank[GOLD] > 0:
		hand[GOLD] += 1
	for color in GOLD:
		values.append(0.0 if card.is_empty() else maxi(0, card.cost[color] - own.discounts[color]) / 8.0)
	for color in GOLD:
		values.append(0.0 if card.is_empty() else maxi(0, card.cost[color] - rival.discounts[color] - rival.gems[color]) / 8.0)
	var raw_total := 0
	for color in GOLD + 1:
		raw_total += int(hand[color])
		values.append((hand[color] - own.gems[color]) / 5.0)
	var next_buy := 0
	var near_buy := 0
	var removed: int = int(card.get("id", -1)) if buying else -1
	for target: Dictionary in targets:
		if target.id == removed or target.points <= near_buy and target.points <= next_buy:
			continue
		var gap := _missing(target, hand, discounts)
		if gap == 0:
			next_buy = maxi(next_buy, target.points)
		if gap <= 1:
			near_buy = maxi(near_buy, target.points)
	var blocks := 0
	if not card.is_empty() and (buying or reserving) and not own_slot and card.id == public_reply.best_card:
		blocks = int(public_reply.best) - int(public_reply.second)
	values.append_array(PackedFloat32Array([
		maxi(0, raw_total - Game.TOKEN_LIMIT) / 3.0, gain / 8.0,
		_missing(card, hand, discounts) / 12.0 if reserving and not card.is_empty() else 0.0,
		blocks / 8.0, (own.reserved.size() + change_in_reserve) / 3.0,
		raw_total / 13.0, hand[GOLD] / 5.0, next_buy / 5.0, near_buy / 5.0,
		(next_buy - int(public_reply.own_best)) / 5.0, maxi(0, Game.TOKEN_LIMIT - raw_total) / 10.0,
	]))
	assert(values.size() == ACTION_SIZE)
	return values


func _public_replies(game: Game, market: Array[Dictionary], rival: Dictionary) -> Dictionary:
	var own: Dictionary = game.players[game.current]
	var best := 0
	var second := 0
	var best_card := -1
	var own_best := 0
	for card: Dictionary in market:
		if card.points > own_best and _missing(card, own.gems, own.discounts) == 0:
			own_best = card.points
		if _missing(card, rival.gems, rival.discounts) != 0:
			continue
		var gain: int = int(card.points) + _noble_gain(game.nobles, rival.discounts, card.color)
		if gain > best:
			second = best
			best = gain
			best_card = card.id
		else:
			second = maxi(second, gain)
	for card: Dictionary in own.reserved:
		if card.points > own_best and _missing(card, own.gems, own.discounts) == 0:
			own_best = card.points
	return {"best": best, "second": second, "best_card": best_card, "own_best": own_best}


func _missing(card: Dictionary, hand: Array, discounts: Array) -> int:
	var gap: int = -hand[GOLD]
	for color in GOLD:
		gap += maxi(0, card.cost[color] - hand[color] - discounts[color])
	return maxi(0, gap)


func _noble_gain(nobles: Array, discounts: Array, extra_color := -1) -> int:
	var best := 0
	for noble: Dictionary in nobles:
		var fulfilled := true
		for color in GOLD:
			if discounts[color] + int(color == extra_color) < noble.cost[color]:
				fulfilled = false
				break
		if fulfilled:
			best = maxi(best, noble.points)
	return best


func _append_cards(output: PackedFloat32Array, cards: Array, slots: int) -> void:
	var ordered := _sorted_cards(cards)
	for slot in slots:
		_append_card(output, ordered[slot] if slot < ordered.size() else {})


func _append_card(output: PackedFloat32Array, card: Dictionary) -> void:
	if card.is_empty():
		for index in range(12):
			output.append(0.0)
		return
	output.append(1.0)
	output.append(card.points / 5.0)
	for color in GOLD:
		output.append(float(color == card.color))
	for color in GOLD:
		output.append(card.cost[color] / 8.0)


func _sorted_cards(cards: Array) -> Array:
	var ordered := cards.duplicate()
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.id < b.id)
	return ordered
