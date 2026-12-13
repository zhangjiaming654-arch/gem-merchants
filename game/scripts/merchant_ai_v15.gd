extends "merchant_ai_learned.gd"

const Deck = preload("data.gd")
const Learned = preload("merchant_ai_learned.gd")
var _policy := Learned.new()
var _actors := [Learned.new(), Learned.new()]
const GENERATION_SETTINGS := {
	"tact_start": 2,
	"tact_weight": 2.7,
	"tact_depth": 2,
	"tact_width": 2,
	"roll_samples": 2
}


func _init() -> void:
	super()
	hard_style = GENERATION_SETTINGS.duplicate()


func choose_action(game: GameState, difficulty: int) -> Dictionary:
	var leader := maxi(game.players[0].score, game.players[1].score) if game.players.size() == 2 else 0
	var threshold := int(hard_style.get("tact_start", 10))
	if difficulty != HARD or game.players.size() != 2 or game.final_round or leader < threshold:
		_policy.hard_style = LEARNED_SETTINGS
		_policy.rng.state = rng.state
		var choice := _policy.choose_action(game, difficulty)
		rng.state = _policy.rng.state
		return choice
	var options := _rank_observed(game)
	if options.is_empty():
		return {}
	var best: Dictionary = options[0]
	if options.size() < 2 or not best.has("value"):
		return best.move
	var perspectives := _beliefs(game)
	if perspectives.is_empty():
		return best.move
	var weight := float(hard_style.get("tact_weight", 4.5))
	var depth := clampi(int(hard_style.get("tact_depth", 3)), 1, 4)
	var width := clampi(int(hard_style.get("tact_width", 3)), 2, 4)
	var seat := game.current
	var winner: Dictionary = best.move
	var best_utility := -INF
	for index in mini(width, options.size()):
		var proposal: Dictionary = options[index]
		if proposal.value < best.value - 3.1:
			break
		var total := 0.0
		var worst := INF
		for scenario in perspectives.size():
			var position: GameState = perspectives[scenario].clone()
			for actor in 2:
				_actors[actor].rng.seed = (rng.state & 0x7fffffff) + 1471 * scenario + 31 * actor
				_actors[actor].hard_style = LEARNED_SETTINGS
			if not _advance(position, proposal.move):
				return best.move
			for ply in depth:
				if position.phase == "finished":
					break
				if not _advance(position, _actors[position.current].choose_action(position, 2)):
					return best.move
			var outcome := _end_value(position, seat)
			total += outcome
			worst = minf(worst, outcome)
		var value: float = proposal.value + weight * (0.86 * total / perspectives.size() + 0.14 * worst)
		if value > best_utility:
			best_utility = value
			winner = proposal.move
	return winner


func _advance(state: GameState, action: Dictionary) -> bool:
	var bot = _actors[state.current]
	if not state.apply_action(action):
		return false
	if state.phase == "discard" and not state.discard(bot.choose_returns(state, 2)):
		return false
	if state.phase == "noble" and not state.choose_noble(bot.choose_noble(state, 2)):
		return false
	return true


func _end_value(game: GameState, seat: int) -> float:
	if game.phase == "finished":
		if game.winners.size() > 1:
			return 0.0
		return 1.0 if seat in game.winners else -1.0
	var estimate := _critic(_describe_position(game), true)
	return tanh(estimate * 0.52) * (1.0 if game.current == seat else -1.0)


func _beliefs(game: GameState) -> Array[GameState]:
	# Condition on the catalogue, public cards and public stack sizes only.
	var me := game.current
	var seen := {}
	for row: Array in game.market:
		for card: Dictionary in row:
			if not card.is_empty():
				seen[card.id] = true
	for player: Dictionary in game.players:
		for card: Dictionary in player.owned:
			seen[card.id] = true
	for card: Dictionary in game.players[me].reserved:
		seen[card.id] = true
	var pools: Array = Deck.make_decks()
	var private_by_tier: Array[int] = []
	var private_total := 0
	for tier in pools.size():
		var possible: Array = []
		for card: Dictionary in pools[tier]:
			if not seen.has(card.id):
				possible.append(card)
		pools[tier] = possible
		var private_count: int = possible.size() - game.decks[tier].size()
		if private_count < 0:
			return []
		private_total += private_count
		private_by_tier.append(private_count)
	if private_total != game.players[1 - me].reserved.size():
		return []
	var worlds: Array[GameState] = []
	var belief_rng := RandomNumberGenerator.new()
	belief_rng.seed = rng.state ^ 5177390827
	for sample in clampi(int(hard_style.get("roll_samples", 2)), 1, 4):
		var world := GameState.new()
		world.current = me
		world.starter = game.starter
		world.round_number = game.round_number
		world.phase = game.phase
		world.final_round = game.final_round
		world.bank = game.bank.duplicate()
		world.market = game.market.duplicate(true)
		world.nobles = game.nobles.duplicate()
		for seat in game.players.size():
			var player: Dictionary = game.players[seat]
			world.players.append({
				"name": player.name, "score": player.score, "gems": player.gems.duplicate(),
				"discounts": player.discounts.duplicate(), "owned": player.owned.duplicate(),
				"nobles": player.nobles.duplicate(),
				"reserved": player.reserved.duplicate() if seat == me else [],
			})
		for tier in pools.size():
			var shuffled: Array = pools[tier].duplicate()
			for i in range(shuffled.size() - 1, 0, -1):
				var j := belief_rng.randi_range(0, i)
				var temp = shuffled[i]
				shuffled[i] = shuffled[j]
				shuffled[j] = temp
			for index in private_by_tier[tier]:
				world.players[1 - me].reserved.append(shuffled.pop_back())
			world.decks.append(shuffled)
		worlds.append(world)
	return worlds


func _rank_observed(game: GameState) -> Array[Dictionary]:
	var board := _read_board(game, HARD)
	var before := _duel_targets_value(board)
	var options: Array[Dictionary] = []
	var best := -INF
	for action in game.legal_actions():
		var card: Dictionary = {}
		if action.get("source", "deck") != "deck":
			card = game.card_at(action)
		var payment := game.default_payment(card) if action.type == "buy" else []
		var projected := _project(board, action, card, payment, HARD)
		var score := _move_value(board, projected, action, card, before, HARD)
		score += rng.randf_range(0.0, 0.07)
		best = maxf(best, score)
		options.append({
			"move": action, "after": projected, "board": board,
			"card": card, "score": score, "before": before,
		})
	if best >= 39.0 or board.final:
		options.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.score > b.score)
		return options.slice(0, 1)
	var sorted: Array[Dictionary] = []
	for option in options:
		if option.score < best - 6.4:
			continue
		var info := _after_features(option.after, option.move)
		option.value = option.score + 2.8 * _critic(info, true)
		sorted.append(option)
	sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.value > b.value)
	return sorted


func _describe_position(game: GameState) -> Array[float]:
	var board := _read_board(game, HARD)
	var pass_move := {"type": "pass"}
	return _after_features(_project(board, pass_move, {}, [], HARD), pass_move)
