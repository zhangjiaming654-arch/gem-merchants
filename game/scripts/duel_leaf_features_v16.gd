extends "merchant_ai_learned.gd"


func describe(game: GameState, action: Dictionary) -> Array[float]:
	var board := _read_board(game, HARD)
	var card: Dictionary = {}
	if action.get("source", "deck") != "deck":
		card = game.card_at(action)
	var payment := game.default_payment(card) if action.type == "buy" else []
	return _after_features(_project(board, action, card, payment, HARD), action)


func _after_features(own: Dictionary, action: Dictionary) -> Array[float]:
	var append_to := super(own, action)
	var rival: Dictionary = own.duel_rival
	append_to.append_array(_tempo_signals(own, own.gems, own.discounts, own.score, false))
	append_to.append_array(_tempo_signals(own, rival.gems, rival.discounts, rival.score, true))
	return append_to


func _tempo_signals(board: Dictionary, gems: Array, discounts: Array, score: int, public_only: bool) -> Array[float]:
	var now := 0
	var one := 0
	var two := 0
	var options := 0.0
	var quality := 0.0
	var into_win := 7.0
	var zero_paid := 0
	var secondary := 0.0
	var noble_gain := 0.0
	var best_margin := 0.0
	var shortfall_for_three := 7.0
	var end_options := 0
	var by_color: Array[int] = []
	for color in range(GOLD):
		by_color.append(_duel_claim_points(board.nobles, discounts, color))
	for entry in board.cards:
		if public_only and entry.source != "market":
			continue
		var card: Dictionary = entry.card
		var gap: int = -gems[GOLD]
		var shortage: int = -gems[GOLD]
		var sum := 0
		var mixed := 0
		var mixed_twice := 0
		var pairs := 0
		var spare_after_pair := false
		for color in range(GOLD):
			var cost := maxi(0, card.cost[color] - discounts[color])
			var need := maxi(0, cost - gems[color])
			var supply: int = board.bank[color]
			sum += cost
			gap += need
			shortage += maxi(0, need - supply)
			if need > 0 and supply > 0:
				mixed += 1
				mixed_twice += mini(2, mini(need, supply))
			if need > 1 and supply >= 4:
				pairs += 1
				spare_after_pair = spare_after_pair or need > 2
		if sum > GameState.TOKEN_LIMIT:
			continue
		var reach_one := maxi(mini(3, mixed), 2 if pairs > 0 else 0)
		var reach_two := mini(6, mixed_twice)
		if pairs > 0:
			reach_two = maxi(reach_two, 2 + mini(3, mixed - (0 if spare_after_pair else 1)))
		if pairs > 1:
			reach_two = maxi(reach_two, 4)
		var distance := 0.0
		if gap > 0:
			distance = 1.0 if gap <= reach_one else 2.0
			if gap > reach_two:
				distance = 2.4 + (gap - reach_two) * 0.32
			distance += maxi(0, shortage) * 0.58
		var gain := int(card.points) + by_color[card.color]
		if distance == 0.0:
			now = maxi(now, gain)
			zero_paid += int(sum == 0)
		if distance <= 1.0:
			one = maxi(one, gain)
		if distance <= 2.0:
			two = maxi(two, gain)
			options += float(mini(3, gain)) * 0.09
		var scoring_rate := gain / (1.0 + distance)
		if scoring_rate > quality:
			secondary = quality
			quality = scoring_rate
		else:
			secondary = maxf(secondary, scoring_rate)
		if score + gain >= GameState.WIN_SCORE:
			into_win = minf(into_win, distance)
			end_options += int(distance <= 1.0)
		if gain >= 3:
			shortfall_for_three = minf(shortfall_for_three, distance)
		noble_gain = maxf(noble_gain, float(by_color[card.color]) / (distance + 1.0))
		best_margin = maxf(best_margin, float(gain) / (1.0 + sum * 0.29))
	return [
		now * 0.18, one * 0.18, two * 0.18, options, quality * 0.22,
		(7.0 - into_win) / 7.0, zero_paid * 0.13, secondary * 0.22,
		noble_gain * 0.34, best_margin * 0.25, (7.0 - shortfall_for_three) / 7.0, end_options * 0.27,
	]
