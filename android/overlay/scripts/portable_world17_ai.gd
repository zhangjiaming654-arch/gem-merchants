extends "public_champion.gd"

const Fallback = preload("res://scripts/merchant_ai_v17.gd")

var using_fallback := false
var _fallback := Fallback.new()


func _init(zero_search: bool = false, iterations: int = -1, mentor := false, second := false, third := false) -> void:
	hard_style={"mode":"legend" if third else "expert","iterations":iterations if iterations>=0 else 8}

func prepare_guidance(game: GameState, public_reservations: Dictionary) -> void:
	# A new coach can join midgame. Start from the public reservation record rather
	# than trying to infer that history from the rival's latest move.
	_own_public.clear()
	for card: Dictionary in game.players[game.current].reserved:
		_own_public.append(public_reservations.has(card.id))
	_known_rival.clear()
	for card: Dictionary in game.players[1 - game.current].reserved:
		var visible := public_reservations.has(card.id)
		_known_rival.append({"public": visible, "tier": card.tier - 1, "card": card if visible else {}})
	_observed_round = game.round_number


func choose_action(game: GameState, difficulty: int) -> Dictionary:
	if not using_fallback:
		var result := super.choose_action(game, difficulty)
		if not result.is_empty():
			return result
		_use_fallback()
	return _fallback.choose_action(game, difficulty)


func choose_returns(game: GameState, difficulty: int) -> Array[int]:
	if not using_fallback:
		var result := super.choose_returns(game, difficulty)
		if result.size() == 6:
			return result
		_use_fallback()
	return _fallback.choose_returns(game, difficulty)


func choose_noble(game: GameState, difficulty: int) -> int:
	if not using_fallback:
		var result := super.choose_noble(game, difficulty)
		if result >= 0:
			return result
		_use_fallback()
	return _fallback.choose_noble(game, difficulty)


func _use_fallback() -> void:
	using_fallback = true
	_fallback.rng.seed = rng.randi()
	_close_worker()


