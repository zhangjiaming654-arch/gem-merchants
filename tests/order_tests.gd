extends SceneTree

var b
var driver := preload("res://scripts/check_windows_card.gd").new()
var folder := OS.get_environment("GEMMERCHANTS_CARD_CAPTURES")

func _initialize():
	go.call_deferred()
func check(ok:bool,label:String):
	if not ok:
		print("FAIL "+label)
		quit(1)
		await create_timer(60).timeout
	print("PASS "+label)
func shot(label:String):
	await create_timer(.19).timeout
	await driver._drawn(b)
	await check(driver._capture(b,label+".png"),label)
func click(key:String):
	await driver._drawn(b)
	await check(driver._click(b,key),key)
func key(code:Key):
	var e:=InputEventKey.new()
	e.keycode=code
	e.pressed=true
	b._input(e)
func mouse(code:MouseButton,pos:Vector2):
	var e:=InputEventMouseButton.new()
	e.pressed=true
	e.button_index=code
	e.position=pos
	b._input(e)
func until(f:Callable,timeout:=6.0):
	var end=Time.get_ticks_msec()+int(timeout*1000)
	while not f.call() and Time.get_ticks_msec()<end:
		await process_frame
	await check(f.call(),"condition before timeout")
func go():
	b=load("res://main.tscn").instantiate()
	root.add_child(b)
	await process_frame
	b.odds_enabled=false
	b.order_rng.seed=177617
	for n in [2,3,4]:
		await click("seats%d"%(n-2))
		await click("diff1")
		for order in n:
			await click("order%d"%order)
			if order==n-1:await shot("order-menu%d"%n)
			await click("play")
			var s=posmod(-order,n)
			await check(b.game.starter==s and b.game.current==s and (b.next_ai>0)==(s!=0),"starter %d players %d position %d"%[s,n,order+1])
			if order>0:
				await until(func():return b.game.current==0 and b.game.phase=="action")
			await check(b.game.round_number==1 and b.ledger.size()==1+order,"AI opener chain ends on human")
			if order==n-1:await shot("order-board%d"%n)
			b._to_menu()
		await click("order-1")
		var freq=[]
		freq.resize(n)
		freq.fill(0)
		for i in 1200:
			freq[b._starting_seat()]+=1
		print("DRAW ",n," ",freq)
		await check(freq.min()>0,"all random seats")
		await click("play")
		await check(b.ledger[0].title=="随机开局","random opening")
		b._to_menu()
	await click("seats0")
	await click("order1")
	await click("tutorial")
	await check(b.game.starter==0 and b.game.current==0 and b.next_ai==0,"tutorial stays human first")
	await click("exit")
	await click("order0")
	await click("play")
	b.coach_difficulty=1
	await click("preview_hint")
	await until(func():return b._can_use_guidance())
	await check(b.modal=="" and b.game.last_action.is_empty(),"preview has no side effects")
	await shot("advice")
	var expected=b.game.clone()
	await check(expected.apply_action(b.coach_advice.action),"legal cached choice")
	await click("preview_hint")
	await check(b.modal=="coach","read detailed reasons")
	await click("dismiss")
	await click("quick_use")
	await until(func():return b.game.current==1)
	await check(b.game.last_action==expected.last_action and b.coach_advice.is_empty(),"visible suggestion executed once")
	await until(func():return b.game.current==0)
	await click("quick_use")
	await until(func():return b.game.current==1)
	await check(not b.coach_quick and b.game.round_number==2,"one click without preview")
	await until(func():return b.game.current==0)
	key(KEY_H)
	await until(func():return b._can_use_guidance())
	await check(b.modal=="","H preview")
	var available=b.game._available_colors().slice(0,3)
	print("BANK ",b.game.bank," available ",available)
	for color in available:await click("token%d"%color)
	mouse(MOUSE_BUTTON_RIGHT,Vector2(103,82))
	await check(b.selected_colors.is_empty(),"right-click clear")
	for color in available:await click("token%d"%color)
	await shot("take-ready")
	key(KEY_ENTER)
	await check(b.game.last_action.type=="take" and b.game.current==1 and b.coach_advice.is_empty(),"Enter takes, invalidates hint")
	await until(func():return b.game.current==0)
	await click("older")
	await check(b.log_offset>0,"history older")
	mouse(MOUSE_BUTTON_WHEEL_DOWN,b.log_hit.get_center())
	await click("newer")
	await check(b.log_offset==0,"history latest")
	b._to_menu()
	await click("play")
	var start=b.game.clone()
	var seed_before=b.deal_seed
	# Trigger final round on a controlled state. Give both seats exactly one action.
	b.game.players[0].score=15
	b._apply({"type":"take","gems":[1,2,3]})
	await until(func():return b.modal=="results")
	await check(b.game.last_action.seat==1 and b.game.round_number==1,"first player finish grants last reply")
	await click("swap_deal")
	await check(b.game.starter==1 and b.game.current==1 and b.deal_seed==seed_before and start.market==b.game.market and start.decks==b.game.decks and start.nobles==b.game.nobles,"same initial deal, seats reversed")
	b.game.players[1].score=15
	await until(func():return b.game.current==0)
	await check(b.game.final_round and b.game.phase=="action","AI first grants player final response")
	b._apply({"type":"take","gems":[1,2,3]})
	await check(b.modal=="results" and b.game.round_number==1,"second player closes same round")
	await click("play_again")
	await check(b.game.starter==0 and b.deal_seed!=seed_before,"fresh deal restores preference")
	b.game.players[0].discounts=[1,0,0,0,0]
	b.game.players[0].gems=[0,0,0,0,0,1]
	b.game.market[0][0].cost=[2,1,1,1,0]
	for i in 3:await click("token%d"%i)
	await shot("projection")
	await check(b.newly_affordable>0 and b._affordable_after_pick(b.game.market[0][0]) and not b._can_buy_card(b.game.market[0][0]),"projection includes gold and discount")
	await check(b.game.market[0][0].cost==[2,1,1,1,0] and b.game.players[0].gems==[0,0,0,0,0,1],"preview does not mutate actual inventory")
	b.game.final_round=true
	await check(b._preview_inventory().is_empty(),"final round hides future buys")
	b.game.final_round=false
	await click("clear_take")
	await click("pair")
	await click("token3")
	await check(b._preview_inventory()==[0,0,0,2,0,1],"double take projection")
	b._to_menu()
	await click("play")
	b.game.players[0].gems=[2,2,2,2,2,0]
	for i in 3:await click("token%d"%i)
	await check(b._preview_inventory().is_empty(),"discard hides future buys")
	b._apply({"type":"take","gems":[1,2,3]})
	await click("choice_use")
	await until(func():return b.game.current==1)
	await check(b._total(b.game.players[0].gems)==10,"direct discard guidance")
	b._to_menu()
	await click("play")
	b.game.players[0].discounts=[4,4,4,4,4]
	b._apply({"type":"take","gems":[1,2,3]})
	await shot("choose-patron")
	await click("choice_use")
	await until(func():return b.game.current==1)
	await check(b.game.players[0].nobles.size()==1,"direct noble guidance")
	b._to_menu()
	await click("play")
	b.game.players[0].gems=[2,2,2,2,2,0]
	b.game.players[0].discounts=[4,4,4,4,4]
	b._apply({"type":"take","gems":[1,2,3]})
	await click("choice_use")
	await until(func():return b.game.current==1)
	await check(b.game.players[0].nobles.size()==1 and b._total(b.game.players[0].gems)==10,"automatic chained discard + noble")
	b._to_menu()
	await click("seats2")
	await click("order3")
	await click("diff2")
	b.coach_difficulty=6
	b._remember()
	await check(not b._testing() and FileAccess.file_exists(b.PREFERENCES),"preference file")
	b.queue_free()
	await process_frame
	await process_frame
	b=load("res://main.tscn").instantiate()
	root.add_child(b)
	await process_frame
	await check(b.seats==4 and b.difficulty==2 and b.orders[4]==3 and b.orders[2]==0 and b.coach_difficulty==9 and not b.odds_enabled,"persist after reload")
	var legacy := ConfigFile.new()
	legacy.set_value("play","seats",2)
	legacy.set_value("play","difficulty",11)
	legacy.set_value("play","coach",13)
	legacy.set_value("order","2",1)
	legacy.save(b.PREFERENCES)
	b._read_table()
	await check(b.difficulty==14 and b.coach_difficulty==14 and b.orders[2]==1,"legacy duel settings")
	b._set_seats(3)
	await check(b.difficulty==2,"multiplayer hard")
	b._set_seats(2)
	await check(b.difficulty==14,"restore duel policy")
	b.music.stop()
	for voice in b.audio_players:voice.stop()
	await create_timer(.25).timeout
	b.queue_free()
	await process_frame
	await process_frame
	print("ORDER_OK")
	quit()
