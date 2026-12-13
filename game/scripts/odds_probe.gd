extends "res://scripts/portable_world17_ai.gd"

const BUDGET := {9:8,14:120}
func _init(level:int) -> void:
	super(level!=9,BUDGET[level],true)
	hard_style.worker = hard_style.worker.get_base_dir().path_join("odds3.exe" if level==14 else "odds.exe")
	rng.seed = 211237

func _public_request(position: GameState, visible: Dictionary) -> Dictionary:
	var moving := position.current
	position.current = 0
	prepare_guidance(position,visible)
	var options: Array[Dictionary] = []
	if moving==0:
		for action in position.legal_actions():
			if action.type!="pass":
				options.append(action)
	var request := _position(position,options)
	position.current = moving
	if request.is_empty():
		return {}
	request.viewer = int(position.starter!=0)
	request.current = int(moving!=position.starter)
	request.turns = (position.round_number-1)*2+int(request.current)
	return request

func evaluate(position:GameState, visible:Dictionary, rating:float, pair:Array) -> Dictionary:
	if not _start_worker():
		return {}
	var request := _public_request(position,visible)
	if request.is_empty():
		return {}
	request.rating = rating
	if not pair.is_empty():
		request.compare=[_wire_action(pair[0]),_wire_action(pair[1])]
	var pipe: FileAccess = _child.stdio
	if not pipe.store_line(JSON.stringify(request)):
		return {}
	var reply = JSON.parse_string(pipe.get_line())
	if not reply is Dictionary:
		return {}
	if not pair.is_empty():
		for k in ["played","proposed","se"]:
			if not reply.has(k) or not is_finite(reply[k]) or reply[k]<0 or reply[k]>1:
				return {}
		return reply
	if not reply.has("raw") or not reply.get("probs") is Array or reply.probs.size()!=3:
		return {}
	var total := 0.0
	for p in reply.probs:
		if not is_finite(p) or p<0 or p>1.00001:
			return {}
		total+=float(p)
	if absf(total-1.)>0.001:
		return {}
	if reply.get("choice")!=null and position.current==0 and int(reply.choice)>=0 and int(reply.choice)<request.legal.size():
		reply.suggest = position.legal_actions()[int(reply.choice)]
	return reply
