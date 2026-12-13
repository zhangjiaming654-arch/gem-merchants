extends "merchant_ai_v15.gd"

const LeafModel = preload("duel_leaf_model_v16.gd")
const LeafFeatures = preload("duel_leaf_features_v16.gd")
var _expanded := LeafFeatures.new()
const SETTINGS_V16 := {
	"tact_start": 2,
	"tact_weight": 3.1,
	"tact_depth": 2,
	"tact_width": 4,
	"roll_samples": 2,
	"leaf_mix": 0.82,
	"budget_gap": 0.85,
	"budget_extra": 1
}


func _init() -> void:
	super()
	hard_style = SETTINGS_V16.duplicate()


func choose_action(game: GameState, difficulty: int) -> Dictionary:
	if difficulty != HARD or game.players.size() != 2 or game.final_round:
		return super(game, difficulty)
	if maxi(game.players[0].score, game.players[1].score) < int(hard_style.get("tact_start", 2)):
		return super(game, difficulty)
	var options := _rank_observed(game)
	if options.is_empty():
		return {}
	var best: Dictionary = options[0]
	if options.size() < 2 or not best.has("value"):
		return best.move
	var finalists: Array[Dictionary] = []
	var width := clampi(int(hard_style.get("tact_width", 4)), 2, 5)
	for index in mini(width, options.size()):
		var option: Dictionary = options[index]
		if option.value < best.value - 3.1:
			break
		finalists.append({"move": option.move, "prior": option.value, "total": 0.0, "worst": INF, "count": 0})
	if finalists.size() < 2:
		return best.move
	var depth := clampi(int(hard_style.get("tact_depth", 2)), 1, 4)
	var weight := float(hard_style.get("tact_weight", 2.7))
	var room := float(hard_style.get("budget_gap", 0.78))
	var extra := clampi(int(hard_style.get("budget_extra", 1)), 0, 2)
	var rng_saved := rng.state
	for stage in range(extra + 1):
		rng.state = rng_saved ^ (17333 * stage)
		var worlds := _beliefs(game)
		rng.state = rng_saved
		if worlds.is_empty():
			return finalists[0].move
		if not _expand(finalists, worlds, game.current, stage * 17, depth, weight):
			return best.move
		finalists.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.value > b.value)
		if finalists[0].value - finalists[1].value > room:
			break
		finalists.resize(2)
	return finalists[0].move


func _expand(finalists: Array[Dictionary], worlds: Array[GameState], seat: int, offset: int, depth: int, weight: float) -> bool:
	for candidate in finalists:
		for sample in worlds.size():
			var world: GameState = worlds[sample].clone()
			for actor in 2:
				_actors[actor].rng.seed = (rng.state & 0x7fffffff) + 1471 * (sample + offset) + 31 * actor
				_actors[actor].hard_style = LEARNED_SETTINGS
			if not _advance(world, candidate.move):
				return false
			var utility := _continue(world, seat, depth)
			candidate.total += utility
			candidate.worst = minf(candidate.worst, utility)
			candidate.count += 1
		candidate.value = candidate.prior + weight * (0.86 * candidate.total / candidate.count + 0.14 * candidate.worst)
	return true


func _continue(world: GameState, seat: int, depth: int) -> float:
	for ply in depth:
		if world.phase == "finished":
			break
		if not _advance(world, _actors[world.current].choose_action(world, HARD)):
			break
	return _end_value(world, seat)


func _end_value(game: GameState, seat: int) -> float:
	if game.phase == "finished":
		return super(game, seat)
	var mix := float(hard_style.get("leaf_mix", 0.5))
	if mix <= 0.0:
		return super(game, seat)
	var values := _expanded.describe(game, {"type": "pass"})
	var evidence := tanh(_leaf_logit(values) * 0.52) * (1.0 if game.current == seat else -1.0)
	return lerpf(super(game, seat), evidence, mix) if mix < 1.0 else evidence


func _leaf_logit(values: Array[float]) -> float:
	var count := values.size()
	var normalized := PackedFloat32Array()
	normalized.resize(count)
	var mean: Array = LeafModel.NET_MEAN
	var scale: Array = LeafModel.NET_SCALE
	var weights: Array = LeafModel.NET_WEIGHTS
	var hidden: Array = LeafModel.NET_HIDDEN
	var hidden_bias: Array = LeafModel.NET_HIDDEN_BIAS
	var output: Array = LeafModel.NET_OUTPUT
	var value: float = LeafModel.NET_BIAS
	var phase := clampf((maxf(values[0], values[1]) + 0.27 * maxf(values[3], values[4]) - 0.25) / 0.78, 0.0, 1.0)
	for i in count:
		normalized[i] = (values[i] - mean[i]) / scale[i]
		value += normalized[i] * (weights[i] + phase * weights[i + count])
	for column in hidden.size():
		var unit: float = hidden_bias[column]
		var weight: Array = hidden[column]
		for i in count:
			unit += normalized[i] * weight[i]
		value += tanh(unit) * output[column]
	return clampf(value, -6.0, 6.0)
