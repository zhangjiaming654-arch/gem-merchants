extends SceneTree
var ui=preload("res://scripts/check_windows_card.gd").new()
func _initialize():
	go.call_deferred()
func go():
	var board=load("res://main.tscn").instantiate()
	root.add_child(board)
	await process_frame
	var ok=await verify(board)
	print("TOUCH_OK" if ok else "TOUCH_FAILED")
	board.queue_free()
	await process_frame
	await process_frame
	quit(0 if ok else 1)
func verify(b):
	b._to_menu()
	b._new_game(true)
	b.hot.clear()
	for n in 3:
		b.hit(Rect2(1100,210+83*n,110,65),"token%d"%n,b._toggle_token.bind(n))
	b.hit(Rect2(1097,526,289,43),"collect",b._collect)
	for key in ["token0","token1","token2","collect"]:
		await process_frame
		if not ui._click(b,key):
			print("MISSING ",key)
			return false
	await create_timer(1.0).timeout
	await process_frame
	if b.tutorial_step!=1:
		print("STEP ",b.tutorial_step)
		return false
	var target="card%d"%b.game.market[0][0].id
	var r=b._market_slot(0,0)
	var source={"source":"market","tier":0,"slot":0}
	var card=b.game.market[0][0]
	b.hot.clear()
	b.hit(r,target,b._open_card.bind(card,source,r),{"card":card,"source":source,"rect":r})
	for item in b.hot:
		if item.id!=target:
			continue
		for cancel in [true,false]:
			var tap=InputEventScreenTouch.new()
			tap.index=0
			tap.position=item.rect.get_center()
			tap.pressed=true
			b._input(tap)
			var move=InputEventScreenDrag.new()
			move.position=b.DROP.get_center()
			move.index=1
			b._input(move)
			if b.dragging:
				return false
			move.index=0
			b._input(move)
			if not b.dragging:
				return false
			await create_timer(.18).timeout
			tap.pressed=false
			tap.position=move.position
			tap.canceled=cancel
			b._input(tap)
			if b.dragging or b.finger!=-1:
				return false
			if cancel and not b.animation.is_empty():
				return false
		await create_timer(1.1).timeout
		print("DRAG ",b.tutorial_step," owned ",b.game.players[0].owned.size())
		if b.tutorial_step!=2 or b.game.players[0].owned.size()!=1:
			return false
		b._notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
		return b.view=="menu"
	print("MISSING ",target)
	return false