extends RefCounted

const Data = preload("res://scripts/data.gd")
const GOLD := Data.GOLD
const TOKEN_LIMIT := 10
const RESERVE_LIMIT := 3
const WIN_SCORE := 15

var players: Array[Dictionary] = []
var market: Array = []
var decks: Array = []
var nobles: Array[Dictionary] = []
var bank: Array = []
var current := 0
var starter := 0
var round_number := 1
var phase := "finished"
var final_round := false
var winners: Array[int] = []
var last_action: Dictionary = {}
var last_noble: Dictionary = {}
var recent_events: Array[String] = []


func setup(player_count: int, seed_value: int = -1, first_seat: int = 0) -> void:
	var count := clampi(player_count, 2, 4)
	var random := RandomNumberGenerator.new()
	if seed_value < 0:
		random.randomize()
	else:
		random.seed = seed_value
	var opening_supply: int = [4, 5, 7][count - 2]
	bank = [opening_supply, opening_supply, opening_supply, opening_supply, opening_supply, 5]
	players.clear()
	for seat in count:
		players.append({
			"name": "你" if seat == 0 else "商人 %s" % ["琥珀", "青岚", "墨羽"][seat - 1],
			"gems": [0, 0, 0, 0, 0, 0], "discounts": [0, 0, 0, 0, 0],
			"owned": [], "reserved": [], "nobles": [], "score": 0,
		})
	market.clear()
	decks = Data.make_decks()
	for deck in decks:
		_shuffle(deck, random)
		var row: Array = []
		for slot in 4:
			row.append(deck.pop_back())
		market.append(row)
	nobles = Data.make_nobles()
	_shuffle(nobles, random)
	nobles.resize(count + 1)
	starter = posmod(first_seat, count)
	current = starter
	round_number = 1
	phase = "action"
	final_round = false
	winners.clear()
	last_action = {}
	last_noble = {}
	recent_events.clear()


func _shuffle(items: Array, random: RandomNumberGenerator) -> void:
	for i in range(items.size() - 1, 0, -1):
		var j := random.randi_range(0, i)
		var item: Variant = items[i]
		items[i] = items[j]
		items[j] = item


func payable_cost(card: Dictionary, seat: int = -1) -> Array:
	var player := players[current if seat < 0 else seat]
	var cost: Array = []
	for color in GOLD:
		cost.append(maxi(0, card.cost[color] - player.discounts[color]))
	return cost


func default_payment(card: Dictionary, seat: int = -1) -> Array:
	var player := players[current if seat < 0 else seat]
	var cost := payable_cost(card, seat)
	var payment: Array = [0, 0, 0, 0, 0, 0]
	for color in GOLD:
		payment[color] = mini(cost[color], player.gems[color])
		payment[GOLD] += cost[color] - payment[color]
	if payment[GOLD] > player.gems[GOLD]:
		return []
	return payment


func can_pay(card: Dictionary, payment: Array, seat: int = -1) -> bool:
	var player := players[current if seat < 0 else seat]
	if not _valid_token_counts(payment, player.gems):
		return false
	var cost := payable_cost(card, seat)
	var gold_needed := 0
	for color in GOLD:
		if payment[color] > cost[color]:
			return false
		gold_needed += cost[color] - payment[color]
	return payment[GOLD] == gold_needed


func required_discard(seat: int = -1) -> int:
	var player := players[current if seat < 0 else seat]
	return maxi(0, _sum_tokens(player.gems) - TOKEN_LIMIT)


func eligible_nobles(seat: int = -1) -> Array[Dictionary]:
	var player := players[current if seat < 0 else seat]
	var eligible: Array[Dictionary] = []
	for noble in nobles:
		var meets_requirements := true
		for color in GOLD:
			if player.discounts[color] < noble.cost[color]:
				meets_requirements = false
				break
		if meets_requirements:
			eligible.append(noble)
	return eligible


func legal_actions() -> Array[Dictionary]:
	var actions: Array[Dictionary] = []
	if phase != "action":
		return actions
	var available := _available_colors()
	match available.size():
		0:
			pass
		1, 2, 3:
			actions.append({"type": "take", "gems": available})
		_:
			for i in available.size() - 2:
				for j in range(i + 1, available.size() - 1):
					for k in range(j + 1, available.size()):
						actions.append({"type": "take", "gems": [available[i], available[j], available[k]]})
	for color in available:
		if bank[color] >= 4:
			actions.append({"type": "take", "gems": [color, color]})
	var player := players[current]
	var can_reserve: bool = player.reserved.size() < RESERVE_LIMIT
	for tier in market.size():
		for slot in market[tier].size():
			var card: Dictionary = market[tier][slot]
			if card.is_empty():
				continue
			if not default_payment(card).is_empty():
				actions.append({"type": "buy", "source": "market", "tier": tier, "slot": slot})
			if can_reserve:
				actions.append({"type": "reserve", "source": "market", "tier": tier, "slot": slot})
		if can_reserve and not decks[tier].is_empty():
			actions.append({"type": "reserve", "source": "deck", "tier": tier})
	for slot in player.reserved.size():
		if not default_payment(player.reserved[slot]).is_empty():
			actions.append({"type": "buy", "source": "reserved", "slot": slot})
	if actions.is_empty():
		actions.append({"type": "pass"})
	return actions


func apply_action(action: Dictionary) -> bool:
	if phase != "action":
		return false
	var player := players[current]
	var kind: String = str(action.get("type", ""))
	var report: Dictionary = {"type": kind, "seat": current}
	var event: String
	match kind:
		"take":
			var picks: Variant = action.get("gems")
			if not picks is Array or not _valid_take(picks):
				return false
			var colors := PackedStringArray()
			for color in picks:
				bank[color] -= 1
				player.gems[color] += 1
				colors.append(Data.COLORS[color])
			report.gems = picks.duplicate()
			event = "%s收取了宝石（%s）" % [player.name, "、".join(colors)]
		"reserve":
			var source: Variant = action.get("source")
			if player.reserved.size() >= RESERVE_LIMIT or source not in ["market", "deck"]:
				return false
			var card := card_at(action)
			if card.is_empty():
				return false
			_remove_card(action)
			player.reserved.append(card)
			var gold_received: bool = bank[GOLD] > 0
			if gold_received:
				bank[GOLD] -= 1
				player.gems[GOLD] += 1
			report.source = source
			report.tier = action.tier
			report.gold = gold_received
			if source == "market":
				report.card = card
				report.slot = action.slot
				event = "%s预留了「%s」" % [player.name, card.name]
			else:
				event = "%s从第%d级牌堆暗抽了一张预留牌" % [player.name, action.tier + 1]
			if gold_received:
				event += "，并获得 1 枚黄金"
		"buy":
			var source: Variant = action.get("source")
			if source not in ["market", "reserved"]:
				return false
			var card := card_at(action)
			if card.is_empty():
				return false
			var payment: Variant = action.get("payment", default_payment(card))
			if not payment is Array or not can_pay(card, payment):
				return false
			for color in bank.size():
				bank[color] += payment[color]
				player.gems[color] -= payment[color]
			_remove_card(action)
			player.owned.append(card)
			player.discounts[card.color] += 1
			player.score += card.points
			report.source = source
			report.card = card
			report.slot = action.slot
			report.tier = card.tier - 1
			report.payment = payment.duplicate()
			event = "%s购入「%s」" % [player.name, card.name]
			if card.points > 0:
				event += "，获得 %d 点声望" % card.points
		"pass":
			var actions := legal_actions()
			if actions.size() != 1 or actions[0].type != "pass":
				return false
			event = "%s没有可执行的行动" % player.name
		_:
			return false
	last_action = report
	last_noble = {}
	recent_events = [event]
	if required_discard() > 0:
		phase = "discard"
	else:
		_check_noble()
	return true


func card_at(action: Dictionary) -> Dictionary:
	var tier: Variant = action.get("tier", -1)
	var slot: Variant = action.get("slot", -1)
	match action.get("source"):
		"market":
			if tier is int and tier >= 0 and tier < market.size() and slot is int and slot >= 0 and slot < market[tier].size():
				return market[tier][slot]
		"reserved":
			var reserved: Array = players[current].reserved
			if slot is int and slot >= 0 and slot < reserved.size():
				return reserved[slot]
		"deck":
			if tier is int and tier >= 0 and tier < decks.size() and not decks[tier].is_empty():
				return decks[tier].back()
	return {}


func _remove_card(action: Dictionary) -> void:
	match action.source:
		"market":
			var deck: Array = decks[action.tier]
			market[action.tier][action.slot] = {} if deck.is_empty() else deck.pop_back()
		"reserved":
			players[current].reserved.remove_at(action.slot)
		"deck":
			decks[action.tier].pop_back()


func discard(gems: Array) -> bool:
	if phase != "discard":
		return false
	var player := players[current]
	if not _valid_token_counts(gems, player.gems) or _sum_tokens(gems) != required_discard():
		return false
	for color in bank.size():
		player.gems[color] -= gems[color]
		bank[color] += gems[color]
	last_action.discard = gems.duplicate()
	recent_events.append("%s退回了 %d 枚筹码" % [player.name, _sum_tokens(gems)])
	_check_noble()
	return true


func choose_noble(id: int) -> bool:
	if phase != "noble":
		return false
	for noble in eligible_nobles():
		if noble.id == id:
			_award_noble(noble)
			_finish_turn()
			return true
	return false


func _available_colors() -> Array:
	var available := []
	for color in GOLD:
		if bank[color] > 0:
			available.append(color)
	return available


func _valid_take(picks: Array) -> bool:
	if picks.is_empty() or picks.size() > 3:
		return false
	for color in picks:
		if not color is int or color < 0 or color >= GOLD or bank[color] <= 0:
			return false
	if picks.size() == 2 and picks[0] == picks[1]:
		return bank[picks[0]] >= 4
	if picks.size() != mini(3, _available_colors().size()):
		return false
	for color in picks:
		if picks.count(color) != 1:
			return false
	return true


func _valid_token_counts(gems: Array, held: Array) -> bool:
	if gems.size() != held.size():
		return false
	for color in gems.size():
		if not gems[color] is int or gems[color] < 0 or gems[color] > held[color]:
			return false
	return true


func _sum_tokens(gems: Array) -> int:
	var total := 0
	for amount in gems:
		total += amount
	return total


func _check_noble() -> void:
	var eligible := eligible_nobles()
	if eligible.size() > 1:
		phase = "noble"
		return
	if eligible.size() == 1:
		_award_noble(eligible[0])
	_finish_turn()


func _award_noble(noble: Dictionary) -> void:
	var player := players[current]
	player.nobles.append(noble)
	player.score += noble.points
	nobles.erase(noble)
	last_noble = noble
	recent_events.append("「%s」拜访%s，授予 %d 点声望" % [noble.name, player.name, noble.points])


func _finish_turn() -> void:
	if not final_round and players[current].score >= WIN_SCORE:
		final_round = true
		recent_events.append("%s达到 15 点声望，本轮结束后结算" % players[current].name)
	var next := (current + 1) % players.size()
	if next == starter:
		if final_round:
			_finish_game()
			return
		round_number += 1
	current = next
	phase = "action"


func _finish_game() -> void:
	var best_score := -1
	var fewest_cards := 0
	winners.clear()
	for seat in players.size():
		var player := players[seat]
		var score: int = player.score
		var card_count: int = player.owned.size()
		if score > best_score or (score == best_score and card_count < fewest_cards):
			winners = [seat]
			best_score = score
			fewest_cards = card_count
		elif score == best_score and card_count == fewest_cards:
			winners.append(seat)
	phase = "finished"


func clone():
	var copy = get_script().new()
	copy.players = players.duplicate(true)
	copy.market = market.duplicate(true)
	copy.decks = decks.duplicate(true)
	copy.nobles = nobles.duplicate(true)
	copy.bank = bank.duplicate()
	copy.current = current
	copy.starter = starter
	copy.round_number = round_number
	copy.phase = phase
	copy.final_round = final_round
	copy.winners = winners.duplicate()
	copy.last_action = last_action.duplicate(true)
	copy.last_noble = last_noble.duplicate(true)
	copy.recent_events = recent_events.duplicate()
	return copy
