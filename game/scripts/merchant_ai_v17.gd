extends "merchant_ai_v16.gd"

const LatePolicy = preload("merchant_ai.gd")
var _finishing_actors := [LatePolicy.new(), LatePolicy.new()]
const SETTINGS_V17 := {
	"tact_start": 2,
	"tact_weight": 3.1,
	"tact_depth": 2,
	"tact_width": 4,
	"roll_samples": 2,
	"leaf_mix": 0.82,
	"budget_gap": 0.85,
	"budget_extra": 1,
	"endgame_start": 10,
	"endgame_plies": 6,
	"endgame_weight": 0.78
}


func _init() -> void:
	super()
	hard_style = SETTINGS_V17.duplicate()


func _continue(world: GameState, seat: int, depth: int) -> float:
	var short := super(world, seat, depth)
	if world.phase == "finished":
		return short
	var leader := maxi(world.players[0].score, world.players[1].score)
	if leader < int(hard_style.get("endgame_start", 10)):
		return short
	for actor in 2:
		_finishing_actors[actor].rng.state = _actors[actor].rng.state
	var additional := clampi(int(hard_style.get("endgame_plies", 4)), 1, 6)
	for ply in additional:
		var choice: Dictionary = _finishing_actors[world.current].choose_action(world, HARD)
		if not _advance(world, choice) or world.phase == "finished":
			break
	var longer := _end_value(world, seat)
	return lerpf(short, longer, float(hard_style.get("endgame_weight", 0.72)))
