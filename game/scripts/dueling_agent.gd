extends "res://scripts/merchant_ai.gd"

const Features = preload("duel_features.gd")
var _observer := Features.new()
var _loaded_path := ""
var _layers: Array[Dictionary] = []


func choose_action(game: GameState, difficulty: int) -> Dictionary:
	if game.players.size() != 2 or difficulty != HARD:
		return super(game, difficulty)
	var legal := game.legal_actions()
	if legal.size() < 2:
		return {} if legal.is_empty() else legal[0]
	var scores := values(game, legal)
	if scores.is_empty():
		return {}
	var best := 0
	for index in range(1, scores.size()):
		if scores[index] > scores[best]:
			best = index
	return legal[best]


func values(game: GameState, legal: Array[Dictionary]) -> PackedFloat32Array:
	return values_observation(_observer.observe(game, legal))


func values_observation(position: Dictionary) -> PackedFloat32Array:
	if not _load_weights(String(hard_style.get("weights", ""))):
		return PackedFloat32Array()
	var state := _dense(_layers[0], position.state)
	for index in state.size():
		state[index] = maxf(0.0, state[index])
	var context := _dense(_layers[1], state)
	var value := _dense(_layers[2], state)[0]
	var weights: PackedFloat32Array = _layers[4].weights
	var bias: float = _layers[4].bias[0]
	var scores := PackedFloat32Array()
	var advantage_sum := 0.0
	for action: PackedFloat32Array in position.actions:
		var activation := _dense(_layers[3], action)
		var advantage := bias
		for index in activation.size():
			advantage += weights[index] * maxf(0.0, activation[index] + context[index])
		advantage_sum += advantage
		scores.append(advantage)
	var offset := value - advantage_sum / scores.size()
	for index in scores.size():
		scores[index] += offset
	return scores


func _load_weights(path: String) -> bool:
	if path == _loaded_path and not _layers.is_empty():
		return true
	var pack = JSON.parse_string(FileAccess.get_file_as_string(path)) if not path.is_empty() else null
	if not pack is Dictionary or pack.get("schema") != 1 or not pack.get("layers") is Array or pack.layers.size() != 5:
		push_error("Unusable RL weight file: %s" % path)
		return false
	var width := int(pack.get("metadata", {}).get("width", 0))
	var dimensions := [[width, Features.STATE_SIZE], [width, width], [1, width],
		[width, Features.ACTION_SIZE], [1, width]]
	var loaded: Array[Dictionary] = []
	for index in dimensions.size():
		var spec: Array = dimensions[index]
		var layer: Dictionary = pack.layers[index]
		if width < 1 or layer.bias.size() != spec[0] or layer.weights.size() != spec[0]:
			push_error("Wrong RL output dimension at layer %d" % index)
			return false
		var weights := PackedFloat32Array()
		for row: Array in layer.weights:
			if row.size() != spec[1]:
				push_error("Wrong RL input dimension at layer %d" % index)
				return false
			weights.append_array(PackedFloat32Array(row))
		loaded.append({"size": spec[1], "bias": PackedFloat32Array(layer.bias), "weights": weights})
	_loaded_path = path
	_layers = loaded
	return true


func _dense(layer: Dictionary, input: PackedFloat32Array) -> PackedFloat32Array:
	var rows: PackedFloat32Array = layer.bias.duplicate()
	var weights: PackedFloat32Array = layer.weights
	var width: int = layer.size
	var offset := 0
	for row in rows.size():
		var activation: float = rows[row]
		for column in width:
			activation += weights[offset + column] * input[column]
		rows[row] = activation
		offset += width
	return rows
