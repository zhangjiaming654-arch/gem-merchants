extends RefCounted

func wait_ready(board) -> bool:
	var stop := Time.get_ticks_msec()+25000
	while board.odds_last!=board._odds_key() and Time.get_ticks_msec()<stop:
		await board.get_tree().process_frame
	return board.odds_last==board._odds_key() and board.odds_result.has("raw") and board._odds_text().ends_with("%")


func _terminal_risk(board)->bool:
	var sample:String='{"players":[{"gems":[2,0,2,0,1,2],"discounts":[3,3,2,1,2],"score":12,"owned":[2,8,13,18,20,28,40,53,67,75,83],"nobles":[],"reserved":[{"card":77,"tier":2,"public":true},{"card":47,"tier":1,"public":false},{"card":41,"tier":1,"public":false}]},{"gems":[2,0,2,1,2,2],"discounts":[3,1,1,1,3],"score":11,"owned":[1,4,12,16,44,54,56,59,87],"nobles":[],"reserved":[{"card":255,"tier":2,"public":false},{"card":255,"tier":1,"public":false},{"card":255,"tier":2,"public":false}]}],"legal":[],"current":1,"viewer":0,"turns":57,"phase":"action","final_round":false,"bank":[0,4,0,3,1,1],"market":[29,36,32,3,69,62,58,43,78,73,71,85],"remaining":[26,16,10],"nobles":[0,4,5]}'
	for level in [9,14]:
		var agent=board.OddsProbe.new(level)
		if not agent._start_worker():
			return false
		var pipe: FileAccess=agent._child.stdio
		if not pipe.store_line(sample):
			return false
		var a:Dictionary=JSON.parse_string(pipe.get_line())
		if not a.has("reply_loss") or absf(float(a.reply_loss)-5./11.)>.00001 or a.raw>6./11.+.00001:
			return false
		var before:float=a.raw
		board._personalize(a,0.7,false)
		if absf(before-a.raw)>.00001:
			return false
		pipe.store_line('{"players":[{"gems":[2,0,2,0,1,2],"discounts":[3,3,2,1,2],"score":12,"owned":[2,8,13,18,20,28,40,53,67,75,83],"nobles":[],"reserved":[{"card":77,"tier":2,"public":true},{"card":47,"tier":1,"public":false},{"card":41,"tier":1,"public":false}]},{"gems":[2,0,2,1,2,2],"discounts":[3,1,1,1,3],"score":11,"owned":[1,4,12,16,44,54,56,59,87],"nobles":[],"reserved":[{"card":255,"tier":2,"public":false},{"card":255,"tier":1,"public":false},{"card":81,"tier":2,"public":true}]}],"legal":[],"current":1,"viewer":0,"turns":57,"phase":"action","final_round":false,"bank":[0,4,0,3,1,1],"market":[29,36,32,3,69,62,58,43,78,73,71,85],"remaining":[26,16,10],"nobles":[0,4,5]}')
		var result:Dictionary=JSON.parse_string(pipe.get_line())
		if not result.get("exact",false) or board._chance(result)!=0:
			return false
		agent._close_worker()
		print("SNOW_OK ",level," concealed=",before," visible=",result.raw)
	return true

func verify(board) -> bool:
	if not _terminal_risk(board):
		print("SNOW_FAIL")
		return false
	board.odds_enabled=true
	board._set_seats(2)
	board._set_difficulty(0)
	board.coach_difficulty=5
	board._new_game(false)
	if board._odds_supported():
		return false
	board.next_ai=0.0
	board.game.setup(2,36801,0)
	var saved = board.game.clone()
	for level in [9,14]:
		board._reset_odds()
		board.coach_difficulty=level
		if not await wait_ready(board):
			print("ODDS_FAIL_LEVEL ",level)
			return false
		var v=int(board.odds_result.simulations)
		if (level==9 and v!=8) or (level==14 and v>120):
			return false
		var jobs=board.odds_started
		for i in 5:
			await board.get_tree().process_frame
		if board.odds_started!=jobs or board._can_use_guidance() or board.game.bank!=saved.bank or board.game.decks!=saved.decks or board.game.players!=saved.players:
			return false
		print("ODDS_LEVEL_OK ",level," ",board._odds_text()," searches ",v)
	board.game.setup(2,455,1)
	board.position_version+=1
	var rival=board.game
	var act={"type":"reserve","source":"deck","tier":0}
	if not rival.apply_action(act):
		return false
	board.position_version+=1
	if not await wait_ready(board):
		return false
	var secret=board.odds_agent._public_request(rival.clone(),{})
	if secret.viewer!=1 or secret.current!=1 or secret.players[0].reserved[0].card!=255:
		return false
	if not rival.apply_action({"type":"take","gems":[0,1,2]}):
		return false
	board.position_version+=1
	var other=board.odds_agent._public_request(rival.clone(),{})
	if other.viewer!=1 or other.current!=0 or other.players[0].reserved[0].card!=255:
		return false
	var altered=rival.clone()
	altered.players[1].reserved[0]=altered.decks[0][0]
	if other!=board.odds_agent._public_request(altered,{}):
		return false
	if not await wait_ready(board) or int(board.odds_result.simulations)!=0:
		return false
	print("ODDS_PRIVACY_AND_ROTATION_OK")
	board.game.setup(2,8192,1)
	board.position_version+=1
	board._tick_odds()
	board._toggle_odds()
	var active=board.odds_started
	while board.odds_thread.is_started():
		await board.get_tree().process_frame
	board.position_version+=1
	for i in 4:
		await board.get_tree().process_frame
	if board.odds_started!=active or board.odds_agent!=null or board._odds_text()!="显示胜率":
		return false
	board._toggle_odds()
	board._tick_odds()
	board._reset_odds()
	board.coach_difficulty=9
	board.game.setup(2,78880,0)
	board.position_version+=1
	if not await wait_ready(board) or board.odds_level!=9 or int(board.odds_result.simulations)!=8:
		return false
	var start=Time.get_ticks_usec()
	board.position_version+=1
	if not await wait_ready(board):
		return false
	print("ODDS_STALE_AND_TOGGLE_OK warm_ms=",(Time.get_ticks_usec()-start)/1000.0)
	board.game.phase="discard"
	if board._odds_text()!="等待选择":
		return false
	board.game.phase="finished"
	board.game.winners.assign([1])
	if board._odds_text()!="已落败":
		return false
	board._to_menu()
	if board.odds_agent!=null or board._odds_supported():
		return false
	return true

func check(board) -> void:
	var ok=await verify(board)
	print("ODDS_ALL_OK" if ok else "ODDS_FAILED")
	board.get_tree().quit(0 if ok else 1)
