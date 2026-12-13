extends SceneTree
const AI=preload("res://scripts/portable_world17_ai.gd")
const Game=preload("res://scripts/game_state.gd")
const Bot=preload("res://scripts/merchant_ai_v15.gd")
func _initialize():
	var g=Game.new()
	g.setup(2,917372)
	var bot=Bot.new()
	bot.rng.seed=19376
	var actors=[AI.new(),AI.new(true,120,true,false,true)]
	var samples=0
	for a in actors:
		a.rng.seed=823028
		if not a._start_worker():
			quit(1)
			return
	for i in range(100):
		if g.phase=="finished":
			break
		if i%4==0 or maxi(g.players[0].score,g.players[1].score)>=11:
			for a in actors:
				a.prepare_guidance(g,{})
				var q=a._position(g,g.legal_actions())
				var out=JSON.parse_string(a._native(JSON.stringify(q)))
				if not out.has("index"):
					print(out)
					quit(1)
					return
				print("VERIFY ",JSON.stringify([a.hard_style.mode,a._child.seed,q,out.index]))
			samples+=1
		if not bot._advance(g,bot.choose_action(g,2)):
			quit(2)
			return
	print("SAMPLES ",samples," ",g.phase)
	quit(0 if g.phase=="finished" else 3)