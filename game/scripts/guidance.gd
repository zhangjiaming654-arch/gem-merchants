extends RefCounted

const Game = preload("res://scripts/game_state.gd")
const Data = preload("res://scripts/data.gd")
const COLORS := Data.COLORS
const GOLD := Data.GOLD
const TIER_NAMES := ["一级", "二级", "三级"]


func recommend(actor, game: Game, level: int) -> Dictionary:
	match game.phase:
		"discard":
			var returned: Array = actor.choose_returns(game, level)
			var advice := _discard_advice(game, returned)
			if not advice.is_empty():
				advice.returned = returned
			return advice
		"noble":
			var noble_id: int = actor.choose_noble(game, level)
			var advice := _noble_advice(game, noble_id)
			if not advice.is_empty():
				advice.noble_id = noble_id
			return advice
		"action":
			var move: Dictionary = actor.choose_action(game, level).duplicate(true)
			var advice := {}
			match move.get("type", ""):
				"take":
					advice = _take_advice(game, move)
				"buy":
					advice = _buy_advice(game, move)
				"reserve":
					advice = _reserve_advice(game, move)
				"pass":
					advice = {"title": "结束回合", "reasons": ["当前筹码和预留位没有可用的取筹、购牌或预留行动。"]}
			if not advice.is_empty():
				advice.action = move
			return advice
	return {}


func _take_advice(game: Game, move: Dictionary) -> Dictionary:
	var how_many := [0, 0, 0, 0, 0, 0]
	var held: Array = game.players[game.current].gems
	var after := held.duplicate()
	for color in move.gems:
		how_many[color] += 1
		after[color] += 1
	var reasons: Array[String] = []
	var target := _best_target(game, held, after, true)
	if target.is_empty():
		var distinct := 0
		for count in how_many:
			distinct += int(count > 0)
		if distinct > 1:
			reasons.append("一次补入 %d 种颜色，后续可以根据市场变化选择目标。" % distinct)
		else:
			reasons.append("公共供应有 4 枚这一色，本回合可以一次拿走 2 枚。")
	else:
		reasons.append("这些筹码能补上「%s」缺少的 %d 枚。%s" % [target.name, target.progress, _gap_description(target.gap)])
	var excess := _total(after) - Game.TOKEN_LIMIT
	if excess > 0:
		reasons.append("取完需退回 %d 枚筹码。若继续追这张牌，优先保留它所需的颜色。" % excess)
	return {"title": "取 %s" % _format_tokens(how_many), "reasons": reasons}


func _buy_advice(game: Game, move: Dictionary) -> Dictionary:
	var card := game.card_at(move)
	if card.is_empty():
		return {}
	var payment: Array = move.get("payment", game.default_payment(card))
	if not game.can_pay(card, payment):
		return {}
	move.payment = payment
	var reasons: Array[String] = []
	var costs := _format_tokens(payment)
	if costs.is_empty():
		reasons.append("现有永久折扣已经抵清这张牌的成本。")
	else:
		reasons.append("按当前折扣和手牌，可以付 %s。" % costs)
	var reward := "获得 %d 点声望，并永久减少 1 枚%s色成本。" % [card.points, COLORS[card.color]]
	if card.points == 0:
		reward = "获得 1 枚永久%s色折扣，以后每次购买都能少付 1 枚该色筹码。" % COLORS[card.color]
	reasons.append(reward)
	var discounts: Array = game.players[game.current].discounts.duplicate()
	discounts[card.color] += 1
	var nobles := _nobles_met(game, discounts)
	if not nobles.is_empty():
		reasons.append("这一步还能满足贵族到访条件，可额外获得 %d 点声望。" % nobles[0].points)
	return {"title": "购买「%s」" % card.name, "reasons": reasons}


func _reserve_advice(game: Game, move: Dictionary) -> Dictionary:
	var gold := int(game.bank[GOLD] > 0)
	var reasons: Array[String] = []
	if move.source == "deck":
		reasons.append("从牌堆顶加入一张未知牌，市场明牌继续留在原位。")
		if gold > 0:
			reasons.append("可同时获得 1 枚黄金，用来补之后任意颜色的缺口。")
		return {"title": "从%s牌堆暗抽预留" % TIER_NAMES[move.tier], "reasons": reasons}
	var card := game.card_at(move)
	if card.is_empty():
		return {}
	reasons.append("先把这张明牌留在你的预留区，其他席位就无法抢先买走。")
	if gold > 0:
		var held: Array = game.players[game.current].gems.duplicate()
		held[GOLD] += 1
		reasons.append("预留会拿到 1 枚黄金。%s" % _gap_description(_missing(game.payable_cost(card), held)))
	return {"title": "预留「%s」" % card.name, "reasons": reasons}


func _discard_advice(game: Game, returned: Array) -> Dictionary:
	var held: Array = game.players[game.current].gems
	if returned.size() != held.size() or _total(returned) != game.required_discard():
		return {}
	var after := held.duplicate()
	for i in returned.size():
		if returned[i] < 0 or returned[i] > held[i]:
			return {}
		after[i] -= returned[i]
	var reasons: Array[String] = ["退回后正好保留 %d 枚筹码。" % _total(after)]
	var target := _best_target(game, held, after, false)
	if not target.is_empty():
		reasons.append("保留了朝「%s」继续购牌的筹码。%s" % [target.name, _gap_description(target.gap)])
	return {"title": "退回 %s" % _format_tokens(returned), "reasons": reasons}


func _noble_advice(game: Game, id: int) -> Dictionary:
	for noble in game.eligible_nobles():
		if noble.id != id:
			continue
		var reasons: Array[String] = ["当前永久折扣已达到到访条件，可获得 %d 点声望。" % noble.points]
		var rival_discounts: Array = game.players[1 - game.current].discounts
		var gap := 0
		for i in GOLD:
			gap += maxi(0, noble.cost[i] - rival_discounts[i])
		if gap <= 2:
			reasons.append("对手也接近这位贵族的要求，先接待就能锁定这 3 点声望。")
		return {"title": "接待「%s」" % noble.name, "reasons": reasons}
	return {}


func _best_target(game: Game, before: Array, after: Array, require_progress: bool) -> Dictionary:
	var available: Array = game.players[game.current].reserved.duplicate()
	for row: Array in game.market:
		available.append_array(row)
	var strongest := -INF
	var target: Dictionary = {}
	for card: Dictionary in available:
		if card.is_empty():
			continue
		var due := game.payable_cost(card)
		if _total(due) > Game.TOKEN_LIMIT:
			continue
		var gap := _missing(due, after)
		var progress := _missing(due, before) - gap
		if gap > 3 or (require_progress and progress <= 0):
			continue
		var value: float = -gap + card.points * 0.24 + progress * 0.35
		if value > strongest:
			strongest = value
			target = {"name": card.name, "gap": gap, "progress": progress}
	return target


func _nobles_met(game: Game, discounts: Array) -> Array[Dictionary]:
	var ready: Array[Dictionary] = []
	for noble: Dictionary in game.nobles:
		var qualified := true
		for color in GOLD:
			if discounts[color] < noble.cost[color]:
				qualified = false
				break
		if qualified:
			ready.append(noble)
	return ready


func _missing(due: Array, gems: Array) -> int:
	var gap := -int(gems[GOLD])
	for color in GOLD:
		gap += maxi(0, due[color] - gems[color])
	return maxi(0, gap)


func _gap_description(gap: int) -> String:
	return "按当前牌面和筹码，下一次行动可买入。" if gap == 0 else "算上黄金后还差 %d 枚。" % gap


func _format_tokens(gems: Array) -> String:
	var names := PackedStringArray()
	for i in gems.size():
		if gems[i] > 0:
			names.append("%d 枚%s" % [gems[i], "黄金" if i == GOLD else COLORS[i] + "色"])
	return "、".join(names)


func _total(values: Array) -> int:
	var total := 0
	for amount in values:
		total += int(amount)
	return total
