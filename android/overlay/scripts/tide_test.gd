extends RefCounted

const TestUI = preload("res://scripts/check_windows_card.gd")
const Bot = preload("res://scripts/merchant_ai.gd")
var ui=TestUI.new()
func verify(b,gui:bool) -> bool:
	if not _check_profile(b):
		return false
	b.odds_enabled=true
	b._set_seats(2)
	b._set_difficulty(1)
	b.coach_difficulty=9
	b._new_game(false)
	b.next_ai=0.
	b.game.setup(2,327426,0)
	var g=b.game
	var cpu=Bot.new()
	cpu.rng.seed=332231
	var n:=0
	var actions:=0
	var live:=false
	while g.phase!="finished" and n<164:
		b.next_ai=0.
		n+=1
		if g.phase=="action":
			if gui and actions==16:
				var wait:=Time.get_ticks_msec()+60000
				while (b.odds_thread.is_started() or b.odds_last!=b._odds_key()) and Time.get_ticks_msec()<wait:
					await b.get_tree().process_frame
				await ui._drawn(b)
				if not ui._capture(b,"review-live.png") or not ui._click(b,"review_live"):
					return false
				await ui._drawn(b)
				if b.modal!="review" or not ui._click(b,"review_chart"):
					return false
				await ui._drawn(b)
				if not ui._click(b,"review_back") or b.modal!="":
					return false
				live=true
				b._open_guidance()
				await ui._drawn(b)
				if not ui._click(b,"profile_open"):
					return false
				await ui._drawn(b)
				if not ui._capture(b,"local-profile.png") or not ui._click(b,"profile_back"):
					return false
				b._cancel()
				if b.modal!="":
					return false
			var a:Dictionary=cpu.choose_action(g,2)
			if actions==0:
				a={"type":"take","gems":[0,2,3]}
			b._apply(a)
			actions+=1
		elif g.phase=="discard":
			b.returns.assign(cpu.choose_returns(g,2))
			b._discard()
		elif g.phase=="noble":
			b._choose_noble(cpu.choose_noble(g,2))
		else:
			return false
		b.next_ai=0.
		await b.get_tree().process_frame
	if g.phase!="finished" or b.modal!="results" or b.timeline.size()!=actions:
		print("TURN COUNT FAILED ",g.phase," ",actions," ",b.timeline.size())
		return false
	var stop:=Time.get_ticks_msec()+130000
	while Time.get_ticks_msec()<stop:
		await b.get_tree().process_frame
		if not b.odds_thread.is_started() and b._next_odds_task().is_empty():
			break
	var pairs:=0
	var same:=0
	for i in b.timeline.size():
		var row:Dictionary=b.timeline[i]
		if row.waiting or row.forecast.is_empty() or row.has("snapshot") or row.text=="" or row.actor!=i%2 or b._row_after(i)<0:
			print("BAD ROW ",i," ",row.keys()," ",row.forecast)
			return false
		if not row.comparison.is_empty():
			if row.actor!=0 or int(row.comparison.samples)!=12:
				return false
			pairs+=1
		if row.get("matched",false):
			same+=1
	var key:int=b._key_move()
	if pairs==0 or key<0 or b._row_after(actions-1)!=(100 if g.winners.size()==1 and g.winners[0]==0 else 0):
		print("REVIEW GAP ",pairs," ",key)
		return false
	print("TIMELINE_OK turns=",actions," compared=",pairs," matched=",same," key=",key," ",b.timeline[key].comparison)
	if gui:
		await ui._drawn(b)
		if not live or not ui._capture(b,"review-score.png") or not ui._click(b,"results_review"):
			return false
		await ui._drawn(b)
		if not ui._capture(b,"review-curve.png") or b.review_index!=key:
			return false
		if not ui._click(b,"review_chart"):
			return false
		await ui._drawn(b)
		if not ui._click(b,"review_prev"):
			return false
		await ui._drawn(b)
		if not ui._click(b,"review_next"):
			return false
		await ui._drawn(b)
		if not ui._click(b,"review_key") or b.review_index not in b._key_turns():
			return false
		b._cancel()
		if b.modal!="results":
			return false
	b._new_game(false,true)
	if b.timeline.size()!=0 or b._last_turn()!=-1:
		return false
	b.next_ai=0.
	b._tag_turn()
	b._toggle_odds()
	if not b.timeline.is_empty():
		return false
	b._toggle_odds()
	b._tag_turn()
	b._reset_odds()
	b.coach_difficulty=14
	b._tag_turn()
	if b.timeline.size()!=1 or b.timeline[0].turn!=1 or b.timeline[0].model!=14:
		return false
	b._to_menu()
	return true

func _check_profile(b)->bool:
	# QA never writes personal data in the installed user's profile.
	if not OS.get_environment("GEMMERCHANTS_CARD_CAPTURES").contains("card-android") or not OS.get_environment("APPDATA").contains("card-android"):
		return false
	b._set_seats(2)
	b._set_difficulty(1)
	b.odds_enabled=true
	b.coach_difficulty=9
	b.local_enabled=true
	b.local_data={}
	b._new_game(false)
	b.next_ai=0.
	b.game.winners.assign([0])
	for i in range(12):
		b.deal_seed=7001+i
		b.local_eligible=true
		b._record_local()
		if i<11 and b._profile_shift()!=0.:
			return false
	b.local_eligible=true
	b._record_local()
	b.local_data={}
	b._read_profile()
	if b._local_stats()!=Vector3i(12,0,0) or not b.local_io_ok or b._profile_shift()<=0.:
		return false
	var sample={"probs":[.48,.04,.48],"raw":.48}
	b._personalize(sample,b._local_factor(),false)
	if sample.raw<=.48 or absf(sample.probs[0]+sample.probs[2]-.96)>.00001:
		return false
	b.game.players[0].score=15
	if b._local_factor()!=0.:
		return false
	b.deal_seed=8998
	b.local_repeat=true
	b._record_local()
	b.local_repeat=false
	b.local_guided=true
	b._record_local()
	if b._local_stats()!=Vector3i(12,0,0):
		return false
	b._open_profile()
	b._change_profile(true)
	if b.local_data.is_empty():
		return false
	b._change_profile(true)
	if not b.local_data.is_empty() or b.local_enabled:
		return false
	b._to_menu()
	print("LOCAL_PROFILE_OK")
	return true

func check(b)->void:
	var ok=await verify(b,DisplayServer.get_name()!="headless")
	print("TIDE_REVIEW_OK" if ok else "TIDE_REVIEW_FAIL")
	await b.get_tree().create_timer(0.85).timeout
	b.get_tree().quit(0 if ok else 1)
