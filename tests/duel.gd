extends SceneTree
const AI=preload("res://scripts/portable_world17_ai.gd")
const Game=preload("res://scripts/game_state.gd")
func _initialize():
	for starter in 2:
		var g=Game.new()
		g.setup(2,917372,starter)
		var actors=[AI.new(),AI.new(true,120,true,false,true)]
		var turns=0
		for i in 2:
			actors[i].rng.seed=81483+i
		while g.phase!="finished" and turns<120:
			var a=actors[g.current]
			var action=a.choose_action(g,2)
			if a.using_fallback or action.is_empty() or not g.apply_action(action):
				printerr("failed ",turns,action)
				quit(1)
				return
			if g.phase=="discard" and not g.discard(a.choose_returns(g,2)):
				quit(2)
				return
			if g.phase=="noble" and not g.choose_noble(a.choose_noble(g,2)):
				quit(3)
				return
			if a.using_fallback:
				quit(4)
				return
			turns+=1
		if g.phase!="finished":
			quit(5)
			return
		print("DUEL_OK starter=",starter," turns=",turns," scores=",g.players[0].score," ",g.players[1].score)
	quit()