extends RefCounted

const PortableAI = preload("res://scripts/portable_world17_ai.gd")
const LearnedAI = preload("res://scripts/merchant_ai_learned.gd")
const LEVELS := {0:"简单",1:"普通",5:"困难",9:"专家",14:"传说"}


func _trace(label: String) -> void:
	if not OS.get_environment("GEMMERCHANTS_CHECK_TRACE").is_empty():
		print("TRACE ", label)


func _drawn(board) -> void:
	board.queue_redraw()
	await board.get_tree().process_frame
	await RenderingServer.frame_post_draw


func _buttons(board, prefix: String) -> Array:
	return board.hot.filter(func(item: Dictionary) -> bool: return item.id.begins_with(prefix))


func _click(board, key: String) -> bool:
	for item: Dictionary in board.hot:
		if item.id != key:
			continue
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.position = item.rect.get_center()
		event.pressed = true
		board._input(event)
		event.pressed = false
		board._input(event)
		return true
	return false


func _capture(board, name: String) -> bool:
	var folder := OS.get_environment("GEMMERCHANTS_CARD_CAPTURES")
	return folder.is_empty() or board.get_viewport().get_texture().get_image().save_png(folder.path_join(name)) == OK


func _verify(board, rendered: bool) -> bool:
	board.odds_enabled=false
	var legacy := [0,1,5,5,5,5,9,9,9,9,9,14,14,14,14]
	for i in legacy.size():
		if board._duel_id(i)!=legacy[i] or board._duel_level_label(i)!=LEVELS[legacy[i]]:
			return false
	if board.DUEL_IDS!=LEVELS.keys() or board.DUEL_LEVELS.size()!=5:
		return false
	for seats in [3, 4]:
		board._set_seats(seats)
		board._set_order(0)
		if rendered:
			await _drawn(board)
			if _buttons(board, "diff").size() != 3:
				return false
		board._new_game(false)
		if board.game.players.size() != seats or not board._human_action():
			return false
		board._to_menu()
	board._set_seats(2)
	board._set_order(0)
	board._new_game(true)
	if board.tutorial_step != 0 or board._can_open_guidance():
		return false
	board._to_menu()
	board.coach_difficulty=1
	for i in LEVELS:
		print("CHECK_LEVEL ",i)
		if rendered:
			await _drawn(board)
			if _buttons(board,"diff").size()!=5 or not _buttons(board,"watch").is_empty() or not _click(board,"diff%d"%i):
				return false
			await _drawn(board)
			if i==14 and not _capture(board,"mentor-opponent.png"):
				return false
			if not _click(board,"play"):
				return false
		else:
			board._set_difficulty(i)
			board._new_game(false)
		if board.difficulty!=i or board._difficulty_name()!=LEVELS[i]:
			return false
		if i==5 and not board.ai is LearnedAI:
			return false
		if i==9 and (not board.ai is PortableAI or board.ai.hard_style.iterations!=8 or board.ai.hard_style.weights.get_file()!="weights.bin"):
			return false
		if i==14 and (not board.ai is PortableAI or board.ai.hard_style.worker.get_file()!="legend3.exe" or board.ai.hard_style.iterations!=120):
			return false
		board.game.setup(2,73231)
		if rendered:
			await _drawn(board)
			if not _click(board,"guide"):
				return false
			await _drawn(board)
			if _buttons(board,"coach").size()!=5 or not _click(board,"coach%d"%i):
				return false
		else:
			board._open_guidance()
			board._set_coach_difficulty(i)
		board._tick_guidance()
		var deadline := Time.get_ticks_msec()+46000
		while not board._can_use_guidance() and Time.get_ticks_msec()<deadline:
			await board.get_tree().process_frame
		if board.coach_difficulty!=i or not board._can_use_guidance() or board.coach_advice.reasons.is_empty():
			return false
		var expected=board.game.clone()
		if not expected.apply_action(board.coach_advice.action) or board._odds_supported()!=(i>=9):
			return false
		if i>=9:
			if rendered:
				await _drawn(board)
				if not _click(board,"odds_settings"):
					return false
			else:
				board._toggle_odds()
			while board.odds_result.is_empty() and Time.get_ticks_msec()<deadline:
				await board.get_tree().process_frame
			if not board._odds_text().ends_with("%") or board.odds_level!=i:
				return false
			print("ODDS_INSTALLED_OK ",i," ",board._odds_text())
			if rendered:
				await _drawn(board)
				if not _capture(board,"odds-coach.png") or not _click(board,"odds_settings"):
					return false
			else:
				board._toggle_odds()
		if rendered:
			await _drawn(board)
			if not _capture(board,"mentor-coach.png") or not _click(board,"use_guidance"):
				return false
		else:
			board._use_guidance()
		while not board.animation.is_empty() and Time.get_ticks_msec()<deadline:
			await board.get_tree().process_frame
		if board.game.last_action!=expected.last_action or board.game.current!=1:
			return false
		while (board.game.round_number<2 or not board.animation.is_empty()) and Time.get_ticks_msec()<deadline:
			await board.get_tree().process_frame
		if board.game.round_number!=2 or board.game.current!=0:
			return false
		if i>=9 and (board.ai.using_fallback or board.ai.search_work.get("evaluations",0)<1):
			return false
		if i==14:
			var original=board.mentor_coach
			if original==null or original.using_fallback or original.hard_style.worker.get_file()!="legend3.exe":
				return false
			board._open_guidance()
			board._tick_guidance()
			while not board._can_use_guidance() and Time.get_ticks_msec()<deadline:
				await board.get_tree().process_frame
			if not board._can_use_guidance() or original!=board.mentor_coach or original.search_work.get("allocated_roots",0)<2:
				return false
		board._to_menu()
		if board.mentor_coach!=null:
			return false
		print("GUIDE_AND_REPLY_OK ",i)
	return true


func check(board) -> void:
	var rendered := DisplayServer.get_name() != "headless"
	if not await _verify(board, rendered):
		push_error("CARD release menu, guidance or opponent check failed")
		board.get_tree().quit(1)
		return
	print(JSON.stringify({"card_release_verified": true, "rendered": rendered, "duel_levels": LEVELS,
		"seat_counts": [2,3,4], "use_guidance":true, "portable_reply":true}))
	board._to_menu()
	board.ai = null
	board.music.stop()
	for voice in board.audio_players:
		voice.stop()
		voice.stream = null
	await board.get_tree().create_timer(0.2).timeout
	board.get_tree().quit()
