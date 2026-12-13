extends "res://scripts/table_ink.gd"

const Game = preload("res://scripts/game_state.gd")
const MerchantAI = preload("res://scripts/merchant_ai.gd")
const LearnedAI = preload("res://scripts/merchant_ai_learned.gd")
const PortableAI = preload("res://scripts/portable_world17_ai.gd")
# Stable IDs keep personal results tied to the policy that played the game.
const LEARNED_LEVEL := 5
const CANDIDATE_LEVEL := 9
const LEGEND_THREE := 14
const DUEL_IDS := [0, 1, LEARNED_LEVEL, CANDIDATE_LEVEL, LEGEND_THREE]
const Guidance = preload("res://scripts/guidance.gd")
const ChipFlights = preload("res://scripts/chip_flights.gd")
const LEVELS = ["一级", "二级", "三级"]
const DIFFICULTIES = ["简单", "普通", "困难"]
const AI_NOTES = [
	["偏好买得起的便宜牌", "拿筹带有随机性，侧重眼前收益。"],
	["会为目标牌筹备宝石", "权衡永久折扣、声望和贵族进度。"],
	["会估算下一回合的购牌机会", "留意对手抢牌、贵族竞争与终局冲分。"]
]
const DUEL_LEVELS := {
	0: ["简单", "优先买便宜牌", "取筹有一定随机性，适合熟悉规则。"],
	1: ["普通", "围绕目标牌取筹", "会权衡永久折扣、声望和贵族进度。"],
	LEARNED_LEVEL: ["困难", "根据自战经验判断局势", "比较行动后的筹码和购牌机会，也会考虑对手的威胁。"],
	CANDIDATE_LEVEL: ["专家", "提前推演对手的回应", "比较补牌、抢购与冲分的时机，优先选择能确定获胜的走法。"],
	LEGEND_THREE: ["传说", "关键回合深入推演", "接近的走法会反复比较，后手收官时还会核对下一轮能否锁定胜局。"],
}
const TUTORIAL = [
	["先取三色宝石", "在右侧供应区依次选白、蓝、绿，然后确认取筹。每次行动只能取筹、购牌或预留。"],
	["把发展牌拖入工坊", "把一级首张亮框的牌拖到下方工坊，也可点击该牌购买。新牌永久抵一枚同色成本。"],
	["预留一张发展牌", "点击亮框的二级牌，选择预留。供应区有黄金时会同时得到一枚，预留上限为三张。"],
	["支付时可选黄金", "点击下方预留牌并选择购买。尝试把一枚普通筹码换成黄金，再确认付款。"],
	["练习退回超额筹码", "刚才满足了练习贵族的到访条件。现在已有九枚筹码，取两枚同色宝石，再自选退回一枚。"],
	["回合与终局", "每回合结束最多保留十枚筹码。有人达到十五分时，完成当前整轮再结算。"]
]
const DROP = Rect2(667, 747, 288, 101)
const NAMES = ["你", "瑟琳", "赫洛", "伊莱"]
const TABLE_BRASS := Color("#986e42")
const SUITES = [preload("res://art/suite0.png"), preload("res://art/suite1.png"), preload("res://art/suite2.png"), preload("res://art/suite3.png"), preload("res://art/suite4.png")]
var fx := preload("res://scripts/lustre.gd").new()
var music := AudioStreamPlayer.new()
var music_on := true
var music_gain := -9.0
var pitch_tick := 0
var pass_version := -1
var pass_only := false
var game: Game
var ai
var view := "menu"
var seats := 2
# Human seat stays zero. Store a zero-based position in the turn order, -1 means draw.
var orders := {2:0,3:0,4:0}
var deal_seed := 0
var order_rng := RandomNumberGenerator.new()
var coach_waiting := false
var coach_quick := false
var log_offset := 0
var log_hit := Rect2()
var log_page := 0
var after_pick: Array = []
var newly_affordable := 0
const PREVIEW_INK := Color("#a4cbff")
const PREFERENCES := "user://table.cfg"
const ORDINAL := ["第一位","第二位","第三位","第四位"]
var difficulty := 1
var duel_hard_level := LEARNED_LEVEL
var muted := false
var cover: Texture2D
var merchant_table := preload("res://art/merchant-table.png")
var card_shade: GradientTexture2D
var hover_card := {}
var audio_players: Array[AudioStreamPlayer] = []
var sounds: Dictionary = {}
var modal := ""
var tutorial_step := -1
var tutorial_card := -1
var take_mode := 0
var selected_colors: Array[int] = []
var dialog_card := {}
var dialog_source := {}
var dialog_deck := 0
var dialog_rect := Rect2()
var payment_from_drop := false
var inspected_seat := 0
var payment: Array[int] = []
var returns: Array[int] = []
var ledger: Array[Dictionary] = []
var message := ""
var message_time := 0.0
var message_error := false
var next_ai := 0.0
var ai_thread := Thread.new()
var ai_pending_game: Game
var ai_pending_policy: RefCounted
var coach := Guidance.new()
var coach_difficulty := CANDIDATE_LEVEL
var coach_thread := Thread.new()
var coach_pending_policy: RefCounted
var mentor_coach: RefCounted
var mentor_coach_level := -1
var coach_request := 0
var coach_running_request := -1
var coach_back_modal := ""
var coach_advice := {}
var coach_position_version := -1
var position_version := 0
var coach_follow_up := false
var public_reservations := {}
var animation := {}
var market_arrivals := {}
var card_highlights := {}
var token_pulses := {}
var workshop_glow := 0.0
var modal_appearance := 1.0
var previous_modal := ""
var chip_flights := ChipFlights.new()
var pressed := {}
var grab_at := Vector2.ZERO
var drag_pos := Vector2.ZERO
var drag_twist := 0.0
var dragging := false
var last_reported_event := 0

var _candidate_probe: RefCounted

# The timeline advances only on completed turns. Never record actual deck order in the review.
const OddsProbe = preload("res://scripts/odds_probe.gd")
var odds_enabled := true
var odds_thread := Thread.new()
var odds_agent: RefCounted
var odds_level := -1
var odds_generation := 0
var odds_job := Vector3i(-1,-1,-1)
var odds_last := Vector3i(-1,-1,-1)
var odds_result := {}
var odds_started := 0
var timeline:Array[Dictionary]=[]
var working_entry:Dictionary={}
var comparing := false
var review_index:=-1
var review_origin:=""
var review_best:=-1

func _odds_supported() -> bool:
	return _guidance_mode() and coach_difficulty in [CANDIDATE_LEVEL, LEGEND_THREE]

func _reset_odds() -> void:
	odds_generation+=1
	odds_result={}
	while not timeline.is_empty() and timeline.back().text=="":
		timeline.pop_back()
	for item in timeline:
		item.erase("snapshot")
		item.erase("seen")
		item.waiting=false
	if not odds_thread.is_started():
		odds_agent=null
		odds_level=-1
	working_entry={}

func _clear_timeline() -> void:
	timeline.clear()
	review_index=-1
	review_best=-1
	review_origin=""

func _toggle_odds() -> void:
	if not _odds_supported():
		return
	odds_enabled=not odds_enabled
	if not odds_enabled:
		local_eligible=false
	_reset_odds()
	_remember()
	sound("pick")
	queue_redraw()

func _odds_key() -> Vector3i:
	return Vector3i(position_version,coach_difficulty,odds_generation)

func _tag_turn() -> Dictionary:
	if not odds_enabled or not _odds_supported() or game.phase!="action":
		return {}
	if timeline.is_empty() or timeline.back().stamp!=_odds_key():
		var entry:Dictionary={"stamp":_odds_key(),"round":game.round_number,"actor":game.current,
			"turn":(game.round_number-1)*2+int(game.current!=game.starter)+1,
			"snapshot":game.clone(),"seen":public_reservations.duplicate(true),"gap":0.0,"adjustment":_local_factor(),
			"waiting":true,"text":"","model":coach_difficulty,"forecast":{},"comparison":{}}
		timeline.append(entry)
	return timeline.back()

func _short_move(g, a:Dictionary) -> String:
	match a.get("type",""):
		"take":
			var s:="取 "
			for i in a.gems:
				s+=COLORS[i]
			return s
		"buy","reserve":
			if a.get("source")=="deck":
				return "暗抽"+LEVELS[a.tier]+"牌"
			var card:Dictionary=g.card_at(a)
			if card.is_empty():
				return "购买" if a.type=="buy" else "预留"
			return ("买 " if a.type=="buy" else "预留 ")+String(card.name)
	return "跳过"

func _move_tag(a:Dictionary)->String:
	if a.type=="take":
		var gems:Array=a.gems.duplicate()
		gems.sort()
		return str(gems)
	return "%s/%s/%d/%d"%[a.type,a.get("source",""),a.get("tier",-1),a.get("slot",-1)]

func _mark_turn(row:Dictionary,action:Dictionary)->void:
	if row.is_empty():
		return
	row.text=_short_move(row.snapshot,action) if row.has("snapshot") else _short_move(game,action)
	if row.actor==0 and action.type!="pass":
		row.actual=action.duplicate(true)
		if _can_use_guidance() and coach_advice.has("action"):
			row.coached=coach_advice.action.duplicate(true)
		elif coach_follow_up:
			row.coached=action.duplicate(true)

func _next_odds_task() -> Dictionary:
	for row in timeline:
		if row.waiting and row.stamp.z==odds_generation:
			return row
	for row in timeline:
		if not row.has("snapshot") or row.text=="" or row.stamp.z!=odds_generation:
			continue
		if row.actor==0 and row.has("actual") and not row.forecast.is_empty():
			var alt:Dictionary=row.get("coached",row.forecast.get("suggest",{}))
			if not alt.is_empty():
				row.suggestion=_short_move(row.snapshot,alt)
				if _move_tag(row.actual)!=_move_tag(alt):
					row.pair=[row.actual,alt]
					return row
				row.matched=true
		row.erase("snapshot")
		row.erase("seen")
	return {}

func _odds_done(row:Dictionary,result:Dictionary) -> void:
	if row.is_empty() or row.stamp.z!=odds_generation:
		return
	_personalize(result,row.adjustment,comparing)
	if comparing:
		row.comparison=result
		row.erase("pair")
		row.erase("snapshot")
		row.erase("seen")
	else:
		row.waiting=false
		row.forecast=result
		for prev in timeline:
			if prev.turn+1==row.turn and prev.stamp.z==row.stamp.z:
				prev.post=_chance(result)
		if row.stamp==_odds_key():
			odds_last=row.stamp
			odds_result=result
	queue_redraw()

func _tick_odds() -> void:
	if odds_thread.is_started():
		if odds_thread.is_alive():
			return
		var reply:Dictionary=odds_thread.wait_to_finish()
		_odds_done(working_entry,reply)
		working_entry={}
		if reply.is_empty() or odds_job.z!=odds_generation:
			odds_agent=null
			odds_level=-1
	if not odds_enabled or not _odds_supported():
		odds_agent=null
		odds_level=-1
		return
	_tag_turn()
	var task:=_next_odds_task()
	if task.is_empty():
		if game.phase=="finished":
			odds_agent=null
			odds_level=-1
		return
	if odds_level!=coach_difficulty or odds_agent==null:
		odds_agent=OddsProbe.new(coach_difficulty)
		odds_level=coach_difficulty
	odds_job=task.stamp
	working_entry=task
	comparing=task.has("pair")
	odds_started+=1
	var job:Callable=odds_agent.evaluate.bind(task.snapshot.clone(),task.seen.duplicate(true),task.gap,task.get("pair",[]).duplicate(true))
	if odds_thread.start(job)!=OK:
		_odds_done(task,{})
		working_entry={}
	queue_redraw()

func _chance(reading:Dictionary) -> int:
	if reading.is_empty():
		return -1
	if reading.get("exact",false):
		return 100 if reading.raw>0.75 else 0
	return clampi(roundi(100.*float(reading.raw)),1,99)

func _odds_text() -> String:
	if not odds_enabled:
		return "显示胜率"
	if game.phase=="finished":
		return "平局" if game.winners.size()>1 else ("已获胜" if 0 in game.winners else "已落败")
	if game.phase!="action":
		return "等待选择"
	if odds_last!=_odds_key():
		return "估算中…"
	if odds_result.is_empty():
		return "暂不可用"
	if odds_result.get("exact",false) and odds_result.raw==0.5:
		return "可保平"
	return "%d%%"%_chance(odds_result)

func _row_after(i:int) -> int:
	var r:=timeline[i]
	if r.text=="":
		return -1
	if r.has("post"):
		return r.post
	if i+1<timeline.size():
		var next:=timeline[i+1]
		if r.stamp.z==next.stamp.z:
			return _chance(next.forecast)
	elif game.phase=="finished" and r.stamp.z==odds_generation:
		return 100 if game.winners.size()==1 and 0 in game.winners else 0
	return -1

func _swing(i:int)->String:
	var a:=_chance(timeline[i].forecast)
	var b:=_row_after(i)
	if mini(a,b)<0:
		return "估算中" if timeline[i].waiting or (i+1<timeline.size() and timeline[i+1].waiting) else "记录不完整"
	return "%d%% → %d%%    %+d 个百分点"%[a,b,b-a]

func _key_turns()->Array[int]:
	var keys:Array[int]=[]
	for i in timeline.size():
		var test:Dictionary=timeline[i].comparison
		if test.is_empty():
			continue
		var gap:=float(test.proposed)-float(test.played)
		if gap>=maxf(.05,2.*float(test.se)):
			keys.append(i)
	keys.sort_custom(func(a:int,b:int)->bool:
		var x:Dictionary=timeline[a].comparison
		var y:Dictionary=timeline[b].comparison
		return x.proposed-x.played>y.proposed-y.played)
	return keys

func _key_move()->int:
	var choices:=_key_turns()
	return choices[0] if not choices.is_empty() else -1

func _last_turn()->int:
	for i in range(timeline.size()-1,-1,-1):
		if timeline[i].text!="":
			return i
	return -1

func _draw_review_link()->void:
	var idx:=_last_turn()
	if idx<0:
		return
	button(Rect2(501,40,85,38),"review_live","走势",_open_review,"outline",true,15)
	var pre:=_chance(timeline[idx].forecast)
	var post:=_row_after(idx)
	if mini(pre,post)>=0:
		var d:=post-pre
		var tint:Color=TEAL if d>0 else (RUST if d<0 else MUTED)
		right_text("上一步 %+d"%d,931,65,15,tint,true)

func _open_review()->void:
	if _last_turn()<0:
		return
	review_origin=modal
	modal="review"
	review_best=_key_move()
	review_index=review_best if review_origin=="results" and review_best>=0 else _last_turn()
	sound("pick")
	queue_redraw()

func _finish_review()->void:
	modal=review_origin
	review_origin=""
	queue_redraw()

func _focus_turn(i:int)->void:
	review_index=clampi(i,0,_last_turn())
	queue_redraw()

func _review_click()->void:
	_focus_turn(roundi((pointer.x-285.0)*(_last_turn()+1)/902.0-0.5))

func _draw_review()->void:
	var r:=Rect2(195,93,1050,710)
	_panel(r,"双人局  /  胜率复盘","我的胜率走势")
	button(Rect2(1116,122,99,40),"review_back","返回结算" if review_origin=="results" else "返回牌桌",_finish_review,"outline",true,15)
	var last:=_last_turn()
	if last<0:
		return
	var row:=timeline[review_index]
	var graph:=Rect2(285,243,902,202)
	var step:=graph.size.x/(last+1.)
	var tick:=maxi(1,ceili((last+1.)/10.))
	var keys:=_key_turns()
	var key:=keys[0] if not keys.is_empty() else -1
	var busy:=odds_thread.is_started()
	var note:="每步记录你的胜率  ·  平局不计胜"
	if busy:
		note="正在补齐分析…"
	right_text(note,1211,183,15,MUTED)
	box(Rect2(224,218,992,277),DARK,LINE,10)
	for pct in [0,25,50,75,100]:
		var yy:float=graph.end.y-graph.size.y*pct/100.
		right_text("%d%%"%pct,273,yy+5,14,AMBER if pct==50 else MUTED)
		draw_line(Vector2(285,yy),Vector2(1187,yy),Color("#655740") if pct==50 else Color("#21383a"),1.2)
	var hx:=graph.position.x+review_index*step
	box(Rect2(hx,graph.position.y,maxf(step,2.),graph.size.y),Color(.95,.77,.4,.11),Color.TRANSPARENT,0)
	for i in last+1:
		var data:=timeline[i]
		var x:=graph.position.x+step*i
		if i%tick==0 and x<1116:
			centered("开局" if data.turn==1 else "%d"%data.turn,Rect2(x-20,454,40,24),13,MUTED)
		var u:=_chance(data.forecast)
		var v:=_row_after(i)
		if u<0:
			continue
		var a:=Vector2(x,graph.end.y-graph.size.y*u/100.)
		if v>=0:
			var b:=Vector2(x+step,graph.end.y-graph.size.y*v/100.)
			draw_line(a,b,AMBER if i==review_index else TEAL,3.7 if i==review_index else 2.2,true)
			if i==last or i==review_index:
				draw_circle(b,4.,AMBER if i==review_index else TEAL,true,-1.,true)
		if i in keys:
			diamond(a,7 if i==review_index else 5,RUST)
		elif i==review_index or step>45:
			draw_circle(a,4.,AMBER if i==review_index else TEAL,true,-1.,true)
	right_text("第 %d 手"%timeline[last].turn,1191,473,13,MUTED)
	hit(graph.grow(5),"review_chart",_review_click)
	var who:="你" if row.actor==0 else "对手"
	txt("第 %d 轮  ·  %s    %s"%[row.round,who,row.text],228,543,21,INK,true)
	right_text(_swing(review_index),1205,543,20,AMBER,true)
	var body:=""
	var test:Dictionary=row.comparison
	var ink:=MUTED
	if row.actor!=0:
		body="对手行动后，胜率已换算为你的视角。"
	elif row.get("matched",false):
		body="你的选择与本次指导一致。"
		ink=TEAL
	elif not test.is_empty():
		var a:=roundi(test.played*100.)
		var b:=roundi(test.proposed*100.)
		var delta:=b-a
		var unsure:=absf(test.proposed-test.played)<maxf(.05,2.*test.se)
		body="同局面比较    实战 %d%%    ·    建议「%s」%d%%    ·    %s"%[a,row.suggestion,b,
			"差异不明显" if unsure else ("建议高 %d 个百分点"%delta if delta>0 else "实战高 %d 个百分点"%(-delta))]
		ink=AMBER if not unsure and delta>0 else TEAL
	elif busy or row.waiting:
		body="正在比较不同选择…"
	else:
		body="这一步没有可用的对照走法。"
	txt(body,228,586,17,ink,true)
	var source:="按同水平对局估算"
	if row.adjustment!=0.:
		source="已参考本机同难度战绩"
	txt("%s   ·   %s   ·   曲线包含实际补牌的影响。"%[_duel_level_label(row.model),source],228,628,15,MUTED)
	txt("走法比较共用 12 组模拟补牌，按主行动估算。点击曲线查看各手，菱形标出值得回看的选择。",228,654,15,MUTED)
	rule_line(228,676,984)
	button(Rect2(227,708,139,53),"review_prev","上一手",_focus_turn.bind(review_index-1),"outline",review_index>0,17)
	button(Rect2(380,708,139,53),"review_next","下一手",_focus_turn.bind(review_index+1),"outline",review_index<last,17)
	txt("第 %d 手    ·    共记录 %d 手"%[row.turn,last+1],548,741,17,MUTED)
	var prompt:="回看关键选择" if key>=0 else "暂无明显分歧"
	if keys.size()>1:
		prompt="回看关键选择  ·  %d 处"%keys.size()
		if review_index in keys:
			key=keys[(keys.find(review_index)+1)%keys.size()]
			prompt="下一处关键选择  ·  共 %d 处"%keys.size()
	button(Rect2(940,708,268,53),"review_key",prompt,_focus_turn.bind(key),"primary",key>=0,17)

# Optional local adjustment. No hands, move history, names or unseen cards are saved.
const PROFILE_PATH := "user://merchant_odds_local.cfg"
const MIN_LOCAL := 12
var local_enabled:=false
var local_eligible:=false
var local_guided:=false
var local_repeat:=false
var local_data:Dictionary={}
var local_confirm:=false
var local_io_ok:=true

func _read_profile() -> void:
	var file:=ConfigFile.new()
	if file.load(PROFILE_PATH)!=OK:
		return
	local_enabled=bool(file.get_value("odds","enabled",false))
	for level in range(LEGEND_THREE + 1):
		var values=file.get_value("matches",str(level),[])
		var kept:Array=[]
		if values is Array:
			for item in values:
				if item is Dictionary and item.get("outcome",-1) in [0,1,2] and item.get("deal") is String:
					kept.append(item)
				if kept.size()>=80:
					break
		if not kept.is_empty():
			local_data[level]=kept

func _write_profile() -> void:
	var file:=ConfigFile.new()
	file.set_value("odds","enabled",local_enabled)
	for level in local_data:
		file.set_value("matches",str(level),local_data[level])
	local_io_ok=file.save(PROFILE_PATH)==OK
	if not local_io_ok:
		_notify("本机战绩未能保存",true)

func _local_stats() -> Vector3i:
	var counts:=Vector3i.ZERO
	for item in local_data.get(difficulty,[]):
		counts[item.outcome]+=1
	return counts

func _profile_shift() -> float:
	if not local_enabled:
		return 0.
	var stats:=_local_stats()
	if stats.x+stats.y+stats.z<MIN_LOCAL:
		return 0.
	# A symmetric beta prior reduces variance at low sample sizes. Ties do not favor a seat.
	return clampf(log((stats.x+12.+0.5*stats.y)/(stats.z+12.+0.5*stats.y)),-1.,1.)

func _local_factor() -> float:
	var lead:int=maxi(game.players[0].score,game.players[1].score)
	var clock:float=clampf(float(game.round_number-1)/32.,0.,1.)
	var fade:=1.-maxf(clock,clampf(lead/15.,0.,1.))
	return _profile_shift()*fade

func _local_apply(p:float,shift:float) -> float:
	var ratio:=exp(shift)
	return p*ratio/(1.+p*(ratio-1.))

func _personalize(result:Dictionary,shift:float,comparison:bool) -> void:
	if shift==0. or result.is_empty() or result.get("exact",false) or result.has("reply_loss"):
		return
	if comparison:
		result.played=_local_apply(result.played,shift)
		result.proposed=_local_apply(result.proposed,shift)
		result.se*=exp(absf(shift))
	else:
		var rest:=1.-float(result.probs[1])
		if rest>0.00001:
			result.raw=rest*_local_apply(clampf(result.raw/rest,0.,1.),shift)
			result.probs[0]=result.raw
			result.probs[2]=rest-result.raw

func _record_local() -> void:
	if not local_enabled or not local_eligible or local_guided or local_repeat or not odds_enabled or not _odds_supported():
		return
	if ai is PortableAI and ai.using_fallback:
		return
	var id:=str(deal_seed).sha256_text().left(16)
	var rows:Array=local_data.get(difficulty,[])
	for sample in rows:
		if sample.deal==id:
			return
	rows.push_front({"deal":id,"outcome":1 if game.winners.size()>1 else (0 if 0 in game.winners else 2)})
	if rows.size()>80:
		rows.pop_back()
	local_data[difficulty]=rows
	local_eligible=false
	_write_profile()

func _open_profile() -> void:
	local_confirm=false
	modal="profile"
	queue_redraw()

func _close_profile() -> void:
	modal="coach"
	local_confirm=false
	queue_redraw()

func _change_profile(clear:bool) -> void:
	if clear and not local_confirm:
		local_confirm=true
		queue_redraw()
		return
	_reset_odds()
	if clear:
		local_data.clear()
		local_enabled=false
	else:
		local_enabled=not local_enabled
	local_eligible=local_enabled and not local_repeat and game.round_number==1 and not local_guided
	local_confirm=false
	_write_profile()
	queue_redraw()

func _draw_profile() -> void:
	var r:=Rect2(368,160,704,562)
	_panel(r,"双人局指导   /   仅保存在本机","个人胜率修正")
	var stat:=_local_stats()
	var n:=stat.x+stat.y+stat.z
	var note:="未启用"
	if local_enabled:
		note="还需 %d 局"%(MIN_LOCAL-n) if n<MIN_LOCAL else "已启用"
	right_text(note,1039,248,18,TEAL if local_enabled else MUTED,true)
	box(Rect2(397,296,645,80),DARK,LINE,9)
	txt("对手   %s"%_duel_level_label(difficulty),416,344,20,INK,true)
	right_text("%d 胜    %d 平    %d 负"%[stat.x,stat.y,stat.z],1020,345,22,AMBER,true)
	txt("同一难度满 12 局后，按最近 80 局的战绩小幅调整开局胜率。",400,417,17,INK)
	txt("越接近终局，战绩影响越小。能确定胜负时直接按规则判断。",400,450,17,MUTED)
	txt("只记录开启后的完整双人局，保存难度、结果和牌局编号摘要。",400,496,17,INK)
	txt("同牌换手、使用指导代走和中途退出的对局不计入。",400,529,17,MUTED)
	if local_confirm:
		txt("再次点击确认，将清空所有难度的本机战绩并停用修正。",400,580,16,RUST,true)
	elif local_enabled and not local_eligible:
		txt("本局不记录。新牌开局后开始统计。",400,580,16,AMBER)
	else:
		txt("关闭后停止记录和修正，已保存的战绩可以保留或清空。",400,580,16,MUTED)
	button(Rect2(398,625,163,51),"profile_clear","确认清空" if local_confirm else "清空战绩",_change_profile.bind(true),"danger" if local_confirm else "quiet",not local_data.is_empty(),16)
	button(Rect2(578,625,225,51),"profile_switch","关闭个人修正" if local_enabled else "开启记录与修正",_change_profile.bind(false),"selected" if local_enabled else "primary",true,17)
	button(Rect2(822,625,220,51),"profile_back","返回指导",_close_profile,"outline",true,17)

func _odds_button(rect: Rect2, in_panel: bool) -> void:
	var key := "odds_settings" if in_panel else "odds_table"
	if not odds_enabled:
		button(rect,key,"显示胜率",_toggle_odds,"outline",true,15)
		return
	button(rect,key,"",_toggle_odds,"quiet",true,15)
	var hovered := rect.has_point(pointer) and not keyboard
	var y := rect.position.y
	if hovered:
		y += 2.0 if down_id==key else -1.0
	txt("我的胜率",rect.position.x+12,y+25,15,INK,true)
	var label := _odds_text()
	var numeric := label.ends_with("%")
	right_text(label,rect.end.x-13,y+25,19 if numeric else 14,TEAL if numeric else MUTED,true)
	if numeric:
		var fraction := float(label.trim_suffix("%"))/100.0
		var w := rect.size.x-26.0
		box(Rect2(rect.position.x+13,y+rect.size.y-6,w,3),Color("#0a191d"),Color.TRANSPARENT,1)
		if fraction>0:
			box(Rect2(rect.position.x+13,y+rect.size.y-6,maxf(2.0,w*fraction),3),TEAL,Color.TRANSPARENT,1)


func _ready() -> void:
	order_rng.randomize()
	if not _testing():
		_read_table()
	if "--check-tide" in OS.get_cmdline_user_args():
		_candidate_probe = preload("res://scripts/tide_test.gd").new()
		_candidate_probe.check.call_deferred(self)
	elif "--check-odds" in OS.get_cmdline_user_args():
		_candidate_probe = preload("res://scripts/odds_test.gd").new()
		_candidate_probe.check.call_deferred(self)
	elif "--check-candidate" in OS.get_cmdline_user_args():
		_candidate_probe = preload("res://scripts/check_windows_card.gd").new()
		_candidate_probe.check.call_deferred(self)
	if ResourceLoader.exists("res://art/cover-painted.png"):
		cover = load("res://art/cover-painted.png")
	elif ResourceLoader.exists("res://art/cover.png"):
		cover = load("res://art/cover.png")
	card_shade = _make_card_shade()
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	add_child(chip_flights)
	add_child(fx)
	fx.stage(view,modal,false)
	chip_flights.landed.connect(_landed)
	for i in 12:
		var voice := AudioStreamPlayer.new()
		add_child(voice)
		audio_players.append(voice)
	for key in ["pick","select","touch","slide","take","buy","reserve","open","turn","noble","win","end","bad"]:
		sounds[key] = load("res://audio/%s.wav" % key)
	add_child(music)
	music.stream = preload("res://audio/harbour.wav")
	music.volume_db = -32
	var settings := ConfigFile.new()
	if settings.load("user://sound.cfg")==OK:
		muted = settings.get_value("mix","muted",false)
		music_on = settings.get_value("mix","music",true)
	if _testing() or DisplayServer.get_name()=="headless":
		muted=true
	if not muted and music_on and DisplayServer.get_name()!="headless":
		music.play()
	queue_redraw()

func _landed(color: int, at: Vector2) -> void:
	if modal.is_empty() and view == "board":
		fx.flash(at,GEMS[color],.69)
		sound("touch")

func _mix() -> void:
	if muted:
		for voice in audio_players:
			voice.stop()
	if muted or not music_on:
		music.stop()
	elif not music.playing:
		music.volume_db = -32
		music.play()
	var settings := ConfigFile.new()
	settings.set_value("mix","muted",muted)
	settings.set_value("mix","music",music_on)
	settings.save("user://sound.cfg")
	sound("pick")
	queue_redraw()

func _toggle_music() -> void:
	music_on = not music_on
	_mix()

func sound(kind: String) -> void:
	if muted:
		return
	for voice in audio_players:
		if not voice.playing:
			voice.stream = sounds[kind]
			pitch_tick = (pitch_tick + 1) % 5
			voice.pitch_scale = 1.0 + .024*(pitch_tick-2) if kind in ["select","pick","slide","touch"] else 1.0
			voice.volume_db = -4.0 if kind == "touch" else -1.5
			voice.play()
			return

func _process(delta: float) -> void:
	music_gain = -9.5 if view=="menu" else (-14.0 if modal.is_empty() else -17.0)
	music.volume_db = move_toward(music.volume_db,music_gain,delta*17)
	var redraw := dragging or not animation.is_empty()
	if previous_modal != modal:
		previous_modal = modal
		modal_appearance = 0.0
	if not modal.is_empty() and modal_appearance < 1.0:
		modal_appearance = minf(1.0, modal_appearance + 7.5 * delta)
		redraw = true
	if message_time > 0:
		message_time = maxf(0.0, message_time - delta)
		redraw = redraw or message_time == 0.0
	if dragging:
		var lean := clampf((pointer.x - drag_pos.x) * 0.0022, -0.17, 0.17)
		drag_twist = lerpf(drag_twist, lean, 1.0 - exp(-16.0 * delta))
		drag_pos = drag_pos.lerp(pointer, 1.0 - exp(-35.0 * delta))
	if workshop_glow > 0.0:
		workshop_glow = move_toward(workshop_glow, 0.0, delta * 2.6)
		redraw = true
	for color in token_pulses.keys():
		var pulse := move_toward(float(token_pulses[color]), 0.0, delta * 5.0)
		if pulse > 0.0:
			token_pulses[color] = pulse
		else:
			token_pulses.erase(color)
		redraw = true
	if not animation.is_empty():
		animation.elapsed = minf(animation.duration, animation.elapsed + delta)
		if animation.elapsed >= animation.duration:
			var after: Callable = animation.after
			animation = {}
			if after.is_valid():
				after.call()
	if next_ai > 0 and modal.is_empty() and animation.is_empty():
		next_ai = maxf(0, next_ai - delta)
		if next_ai == 0:
			_run_ai()
			redraw = true
	var active_result := view == "board" and game == ai_pending_game
	if ai_thread.is_started() and not ai_thread.is_alive() and (not active_result or modal.is_empty()):
		var action: Dictionary = ai_thread.wait_to_finish()
		if active_result:
			if ai_pending_policy is PortableAI and ai_pending_policy.using_fallback:
				_notify("推理不可用，已切换到备用策略", true)
			_apply_ai_action(action)
			redraw = true
		ai_pending_game = null
		ai_pending_policy = null
	chip_flights.visible = modal.is_empty()
	_tick_guidance()
	_tick_odds()
	fx.stage(view,modal,(modal=="coach" and coach_thread.is_started()) or (view=="board" and game.current!=0 and modal=="" and game.phase=="action"))
	var cards_in_motion := _update_card_motion(delta)
	if redraw or cards_in_motion:
		queue_redraw()

func _update_card_motion(delta: float) -> bool:
	var changed := false
	for id in market_arrivals.keys():
		market_arrivals[id] = float(market_arrivals[id]) + delta * 3.4
		if market_arrivals[id] >= 1.0:
			market_arrivals.erase(id)
		changed = true
	var target := ""
	if view == "board" and modal.is_empty() and not dragging and _human_action():
		var pointed: String = focus_key if keyboard else mouse_hit(pointer).get("id", "")
		if pointed.begins_with("card"):
			target = pointed
	if not target.is_empty() and not card_highlights.has(target):
		card_highlights[target] = 0.0
	for id in card_highlights.keys():
		var weight: float = card_highlights[id]
		var next := move_toward(weight, 1.0 if id == target else 0.0, 8.0 * delta)
		changed = changed or weight != next
		if id != target and is_zero_approx(next):
			card_highlights.erase(id)
		else:
			card_highlights[id] = next
	return changed

func _exit_tree() -> void:
	for voice in audio_players:
		voice.stop()
		voice.stream=null
	sounds.clear()
	if odds_thread.is_started():
		odds_thread.wait_to_finish()
	odds_agent = null
	music.stop()
	music.stream = null
	if ai_thread.is_started():
		ai_thread.wait_to_finish()
	if coach_thread.is_started():
		coach_thread.wait_to_finish()

var finger := -1
func _forget_touch() -> void:
	finger=-1
	pressed={}
	down_id=""
	dragging=false
	pointer=Vector2(-100,-100)
	queue_redraw()

func _notification(what: int) -> void:
	if what==NOTIFICATION_WM_GO_BACK_REQUEST:
		var active_drag:=dragging
		_forget_touch()
		if active_drag:
			return
		if coach_quick:
			_cancel_quick()
		elif modal=="" and view=="menu":
			get_tree().quit()
		elif modal=="" and tutorial_step>=0:
			_to_menu()
		else:
			_cancel()
		return
	if what in [NOTIFICATION_APPLICATION_PAUSED,NOTIFICATION_WM_WINDOW_FOCUS_OUT]:
		_forget_touch()

	if what == NOTIFICATION_WM_WINDOW_FOCUS_OUT and not pressed.is_empty():
		down_id = ""
		pressed = {}
		dragging = false
		queue_redraw()

func _input(event: InputEvent) -> void:
	if event is InputEventScreenTouch:
		if event.canceled:
			if event.index==finger:
				_forget_touch()
			return
		if event.pressed:
			if finger!=-1:
				return
			finger=event.index
		elif finger!=event.index:
			return
		var tap:=InputEventMouseButton.new()
		tap.button_index=MOUSE_BUTTON_LEFT
		tap.position=event.position
		tap.pressed=event.pressed
		_input(tap)
		if not event.pressed:
			_forget_touch()
		return
	if event is InputEventScreenDrag:
		if event.index==finger:
			var move:=InputEventMouseMotion.new()
			move.position=event.position
			_input(move)
		return
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_RIGHT:
			pressed = {}
			down_id = ""
			if coach_quick:
				_cancel_quick()
			elif dragging:
				dragging = false
			elif not modal.is_empty():
				_cancel()
			elif view=="board":
				_clear_selected()
			queue_redraw()
			return
		if view=="board" and modal.is_empty() and log_hit.has_point(event.position) and event.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
			_scroll_log(1 if event.button_index==MOUSE_BUTTON_WHEEL_UP else -1)
			return
	if coach_quick:
		if event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
			_cancel_quick()
		elif event is InputEventMouseButton and event.pressed and event.button_index==MOUSE_BUTTON_LEFT and mouse_hit(event.position).get("id","")=="cancel_quick":
			_cancel_quick()
		return
	if event is InputEventMouseMotion:
		var previous_target: String = mouse_hit(pointer).get("id", "")
		var was_keyboard := keyboard
		pointer = event.position
		keyboard = false
		if not pressed.is_empty() and not pressed.drag.is_empty() and pointer.distance_to(grab_at) > 15:
			if not dragging:
				drag_pos = pointer
				drag_twist = 0.0
				sound("slide")
			dragging = true
		if dragging or was_keyboard or previous_target != mouse_hit(pointer).get("id", ""):
			queue_redraw()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		queue_redraw()
		pointer = event.position
		keyboard = false
		if event.pressed:
			pressed = mouse_hit(pointer)
			down_id = pressed.get("id","")
			grab_at = pointer
		elif not pressed.is_empty():
			down_id = ""
			var release := pressed
			pressed = {}
			if dragging:
				dragging = false
				_drop_card(release.drag)
			elif release.rect.has_point(pointer):
				release.action.call()
	elif event is InputEventKey and event.pressed and not event.echo:
		queue_redraw()
		match event.keycode:
			KEY_H:
				if not dragging and pressed.is_empty() and _can_open_guidance():
					if modal=="":
						_preview_guidance()
					elif modal in ["discard","noble"]:
						_open_guidance()
			KEY_TAB:
				_move_focus(-1 if event.shift_pressed else 1)
				get_viewport().set_input_as_handled()
			KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
				if not keyboard and event.keycode!=KEY_SPACE and view=="board" and modal=="" and not dragging and pressed.is_empty() and _human_action() and _selection_ready():
					_collect()
					return
				if keyboard:
					for element in hot:
						if element.id == focus_key:
							element.action.call()
							return
			KEY_ESCAPE:
				down_id = ""
				pressed = {}
				_cancel()
			KEY_F11:
				var window := get_window()
				window.mode = Window.MODE_WINDOWED if window.mode == Window.MODE_FULLSCREEN else Window.MODE_FULLSCREEN

func _move_focus(dir: int) -> void:
	if hot.is_empty():
		return
	var current := -1 if dir > 0 else 0
	for i in hot.size():
		if hot[i].id == focus_key:
			current = i
			break
	keyboard = true
	focus_key = hot[posmod(current + dir, hot.size())].id

func _draw() -> void:
	hot.clear()
	if view == "menu":
		_draw_menu()
	else:
		_draw_board()
	if not modal.is_empty():
		scrim()
		var opening := 1.0-pow(1.0-modal_appearance,3)
		draw_set_transform(Vector2(0,8*(1-opening)))
		_draw_modal()
		draw_set_transform(Vector2.ZERO)
		if view == "board" and tutorial_step >= 0:
			button(Rect2(1286, 29, 120, 42), "modal_skip", "跳过教程", _to_menu, "outline", true, 15)
	if message_time > 0:
		_draw_message()
	if coach_quick:
		hot.clear()
		var pos := Rect2(502,32,436,52) if modal=="" else Rect2(502,119,436,52)
		box(pos,DARK,AMBER,8)
		txt("%s正在计算，完成后执行…"%_duel_level_label(coach_difficulty),pos.position.x+14,pos.position.y+32,16,INK,true)
		button(Rect2(pos.end.x-115,pos.position.y+8,103,36),"cancel_quick","取消",_cancel_quick,"outline",true,14)

func scrim() -> void:
	hot.clear()
	draw_rect(Rect2(Vector2.ZERO, SIZE), Color(0.025, 0.04, 0.032, lerpf(0.33, 0.75, modal_appearance)))

func _draw_menu() -> void:
	draw_rect(Rect2(Vector2.ZERO, SIZE), DARK)
	if cover:
		var factor := maxf(1440.0 / cover.get_width(), 900.0 / cover.get_height())
		var image_size := cover.get_size() * factor
		draw_texture_rect(cover, Rect2((SIZE - image_size) * 0.5, image_size), false)
	else:
		for i in range(16, 0, -1):
			draw_circle(Vector2(1080, 460), i * 26.0, Color("#153b2d").lerp(DARK, float(i) / 16.0))
		for i in range(5):
			gem(Vector2(912 + 84 * (i % 3), 435 + 116 * (i / 3)), 69, i)
	draw_texture_rect(preload("res://art/insignia.svg"),Rect2(63,51,52,52),false)
	txt("暮  曜  商  会",130,86,21,AMBER,true)
	ornament(Vector2(424,78),165,Color("#97774d"))
	txt("宝石商人", 64, 206, 85, Color("#4b2d1f"), true)
	txt("宝石商人", 62, 201, 85, INK, true)
	var duo := seats == 2
	var ids: Array = DUEL_IDS if duo else [0, 1, 2]
	var body := Rect2(62,232,554,477)
	gilded(body,true)
	txt("对局人数",94,282,17,INK,true)
	for i in 3:
		button(Rect2(194+i*132,255,123,39),"seats%d"%i,"%d 人"%(i+2),_set_seats.bind(i+2),"selected" if seats==i+2 else "quiet")
	txt("出手顺序",94,337,17,INK,true)
	var step := 396.0 / (seats+1)
	for i in range(seats+1):
		var order := i if i<seats else -1
		var caption: String = "随机" if i==seats else (["先手","后手"][i] if duo else ORDINAL[i])
		button(Rect2(194+step*i,310,step-9,39),"order%d"%order,caption,_set_order.bind(order),"selected" if orders[seats]==order else "quiet",true,16 if duo else 15)
	rule_line(94,370,488)
	txt("人机难度",94,401,18,INK,true)
	right_text(_difficulty_name(),580,401,17,TEAL,true)
	var pitch := 498.0 / ids.size()
	for index in ids.size():
		var i: int = ids[index]
		var caption: String = _duel_level_label(i) if duo else DIFFICULTIES[i]
		var tab := Rect2(94+index*pitch,415,pitch-10,40)
		button(tab,"diff%d"%i,caption,_set_difficulty.bind(i),"selected" if difficulty==i else "quiet",true,17)
	var notes: Array = DUEL_LEVELS[difficulty].slice(1) if duo else AI_NOTES[difficulty]
	rule_line(94,477,488)
	portrait(11,Rect2(95,498,59,59),Color("#ae8150"))
	txt(notes[0],173,515,17,AMBER,true)
	_wrap_text(notes[1],173,540,406,15,21,MUTED)
	button(Rect2(94,600,294,62),"play","开始对局",_new_game.bind(false),"primary",true,23)
	button(Rect2(402,600,179,62),"tutorial","新手教程",_new_game.bind(true),"outline",true,18)
	var y := 725
	button(Rect2(63,y,126,40),"menu_rules","游戏规则",_show_rules,"quiet",true,15)
	button(Rect2(201,y,127,40),"menu_sound","声音  关" if muted else "声音  开",_toggle_sound,"quiet",true,15)
	button(Rect2(340,y,127,40),"music","配乐  开" if music_on else "配乐  关",_toggle_music,"quiet",not muted,15)
	right_text("横屏轻触操作   ·   拖牌至工坊购买", 1377, 852, 14, INK)

func _testing() -> bool:
	return "--check-candidate" in OS.get_cmdline_user_args() or "--stage" in OS.get_cmdline_user_args()

func _read_table() -> void:
	_read_profile()
	var cfg := ConfigFile.new()
	if cfg.load(PREFERENCES)!=OK:
		return
	seats = clampi(int(cfg.get_value("play","seats",2)),2,4)
	duel_hard_level = maxi(LEARNED_LEVEL, _duel_id(int(cfg.get_value("play","duel",LEARNED_LEVEL))))
	difficulty = clampi(int(cfg.get_value("play","difficulty",1)),0,LEGEND_THREE if seats==2 else 2)
	if seats == 2:
		difficulty = _duel_id(difficulty)
		if difficulty >= 2:
			duel_hard_level = difficulty
	odds_enabled = bool(cfg.get_value("play","odds",true))
	coach_difficulty = _duel_id(int(cfg.get_value("play","coach",CANDIDATE_LEVEL)))
	for count: int in orders:
		orders[count] = clampi(int(cfg.get_value("order",str(count),0)),-1,count-1)

func _remember() -> void:
	if _testing():
		return
	var cfg := ConfigFile.new()
	cfg.set_value("play","seats",seats)
	cfg.set_value("play","duel",duel_hard_level)
	cfg.set_value("play","difficulty",difficulty)
	cfg.set_value("play","coach",coach_difficulty)
	cfg.set_value("play","odds",odds_enabled)
	for count: int in orders:
		cfg.set_value("order",str(count),orders[count])
	cfg.save(PREFERENCES)

func _set_order(order: int) -> void:
	orders[seats] = clampi(order,-1,seats-1)
	_remember()
	sound("pick")
	queue_redraw()

func _starting_seat() -> int:
	var order: int = orders[seats]
	return order_rng.randi_range(0,seats-1) if order<0 else posmod(-order,seats)

func _order_label(seat: int) -> String:
	var place := posmod(seat-game.starter,game.players.size())
	if game.players.size()==2:
		return "先手" if place==0 else "后手"
	return "第 %d 位"%(place+1)

func _set_seats(count: int) -> void:
	if seats != count and difficulty >= 2:
		difficulty = duel_hard_level if count == 2 else 2
	seats = count
	_remember()
	sound("pick")

func _set_difficulty(level: int) -> void:
	level = _duel_id(level) if seats == 2 else clampi(level, 0, 2)
	difficulty = level
	if seats == 2 and level >= 2:
		duel_hard_level = level
	_remember()
	sound("pick")

func _difficulty_name() -> String:
	return _duel_level_label(difficulty) if seats == 2 else DIFFICULTIES[difficulty]

# Migrate the old 15 settings only for duels. In multiplayer ID 2 is still hard.
static func _duel_id(level: int) -> int:
	if level < 2:
		return maxi(level, 0)
	if level <= 5:
		return LEARNED_LEVEL
	if level <= 10:
		return CANDIDATE_LEVEL
	return LEGEND_THREE

func _duel_level_label(level: int) -> String:
	return DUEL_LEVELS[_duel_id(level)][0]

func _toggle_sound() -> void:
	muted = not muted
	_mix()

func _show_rules() -> void:
	modal = "rules"
	queue_redraw()

func _notify(text: String, error := false) -> void:
	message = text
	message_error = error
	message_time = 2.8
	queue_redraw()
	if error:
		sound("bad")

func _draw_message() -> void:
	var width := clampf(FACE.get_string_size(message, HORIZONTAL_ALIGNMENT_LEFT, -1, 17).x + 56, 265, 1120)
	var r := Rect2((1440 - width) * 0.5, 845, width, 43)
	box(r, Color("#3a2521") if message_error else Color("#244235"), RUST if message_error else TEAL, 12)
	centered(message, r, 17, INK, true)

func _make_card_shade() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 0.28, 0.61, 1.0])
	gradient.colors = PackedColorArray([
		Color(0.06, 0.04, 0.03, 0.64), Color(0.06, 0.04, 0.03, 0.07),
		Color(0.06, 0.04, 0.03, 0.0), Color(0.06, 0.04, 0.03, 0.88)
	])
	var shade := GradientTexture2D.new()
	shade.gradient = gradient
	shade.width = 16
	shade.height = 96
	shade.fill_to = Vector2(0.0, 1.0)
	return shade

func _draw_board() -> void:
	draw_texture_rect(merchant_table, Rect2(Vector2.ZERO, SIZE), false, Color("#bfccd9"))
	box(Rect2(30,28,1380,844),Color(.014,.056,.106,.35),Color.TRANSPARENT,25)
	_draw_header()
	_draw_seats()
	hover_card = {}
	after_pick = _preview_inventory()
	newly_affordable = 0
	_draw_market()
	_draw_tray()
	_draw_supply()
	_draw_flying_card()

func _draw_header() -> void:
	gilded(Rect2(34, 29, 1372, 61))
	draw_texture_rect(preload("res://art/insignia.svg"),Rect2(44,39,39,39),false)
	txt("宝石商人", 88, 57, 23, INK, true)
	txt("暮曜商会", 89, 77, 13, AMBER.darkened(0.18))
	var phase_label := ""
	var human_turn := game.current == 0
	if tutorial_step >= 0:
		phase_label = "新手教程   ·   %d / %d" % [tutorial_step + 1, TUTORIAL.size()]
	elif game.phase == "finished":
		phase_label = "对局结束   ·   第 %d 轮" % game.round_number
	elif game.phase == "discard":
		phase_label = "%s退回超额筹码" % ("请" if human_turn else _name(game.current) + "正在")
	elif game.phase == "noble":
		phase_label = "%s选择到访贵族" % ("请" if human_turn else _name(game.current) + "正在")
	else:
		phase_label = "第 %d 轮   ·   %s" % [game.round_number, "你的回合" if human_turn else "%s正在行动" % _name(game.current)]
	var turn_box := Rect2(504, 37, 435, 43)
	if _odds_supported() and odds_enabled and _last_turn()>=0:
		_draw_review_link()
	else:
		ornament(Vector2(545,59),40,TABLE_BRASS)
		if human_turn:
			ornament(Vector2(895,59),40,TABLE_BRASS)
	centered(phase_label, turn_box, 18, AMBER.lightened(0.32), true)
	if game.final_round and game.phase != "finished" and tutorial_step < 0:
		txt("最后一轮", 945, 65, 16, AMBER, true)
	button(Rect2(213,40,94,38),"bgmusic","配乐开" if music_on else "配乐关",_toggle_music,"quiet",not muted,15)
	if _guidance_mode():
		if _odds_supported():
			_odds_button(Rect2(319,40,167,38),false)
		button(Rect2(1021, 40, 83, 38), "guide", "指导设置", _open_guidance, "outline", _can_open_guidance(), 15)
	button(Rect2(1113, 40, 83, 38), "rules", "规则", _show_rules, "quiet", true, 15)
	button(Rect2(1205, 40, 85, 38), "sound", "静音" if not muted else "开声", _toggle_sound, "quiet", true, 15)
	button(Rect2(1299, 40, 92, 38), "exit", "跳过教程" if tutorial_step >= 0 else "主菜单", _exit_request, "outline", true, 15)

func _name(seat: int) -> String:
	return NAMES[seat]

func _table_tray(r: Rect2) -> void:
	gilded(r)

func _seat_area(seat: int) -> Rect2:
	var stride := 106 if game.players.size()==4 else 137
	return Rect2(34,142+stride*posmod(seat-game.starter,game.players.size()),256,stride-9)

func _draw_seats() -> void:
	txt("商会席位",35,124,21,INK,true)
	right_text("练习" if tutorial_step>=0 else "%d 人  ·  %s"%[game.players.size(),_difficulty_name()],286,123,15,MUTED)
	for i in game.players.size():
		var player: Dictionary = game.players[i]
		var r := _seat_area(i)
		var p := r.position
		var active: bool = game.current==i and game.phase!="finished"
		var edge := AMBER if active else Color("#526465")
		var large := r.size.y>100
		var face := 49 if large else 34
		box(Rect2(p+Vector2(0,3),r.size),Color(0,.02,.03,.56),Color.TRANSPARENT,9)
		box(r,Color("#203d3d") if active else PANE,edge,9)
		portrait(10+i,Rect2(p+Vector2(11,10),Vector2.ONE*face),edge)
		txt(_name(i),p.x+face+23,p.y+31,19,INK,true)
		txt(_order_label(i),p.x+face+66,p.y+30,13,AMBER if game.starter==i else MUTED)
		right_text(str(player.score),r.end.x-44,p.y+33,24,AMBER,true)
		right_text("/ 15",r.end.x-11,p.y+31,14,MUTED)
		var bar := Rect2(p+Vector2(face+23,48 if large else 38),Vector2(218-face,4))
		box(bar,Color("#07151a"),Color.TRANSPARENT,2)
		if player.score>0:
			bar.size.x *= clampf(player.score/15.0,0,1)
			box(bar,AMBER,Color.TRANSPARENT,2)
		for row in 2:
			var y := r.end.y - (43 if large else 34) + row*(26 if large else 21)
			txt("折扣" if row==0 else "筹码",p.x+11,y+5,13,TEAL if row==0 else MUTED,true)
			var nums: Array = player.discounts if row==0 else player.gems
			for j in nums.size():
				var x := p.x+53+j*33
				gem(Vector2(x,y),7.3,j)
				txt(str(nums[j]),x+9,y+5,14,INK if nums[j]>0 else MUTED,nums[j]>0)
		if r.has_point(pointer) and not keyboard and modal.is_empty():
			box(r,Color(0.29,0.50,0.41,.12),TEAL,9)
		hit(r,"seat%d"%i,_open_player.bind(i))
	var feed_y := _seat_area(posmod(game.starter-1,game.players.size())).end.y+17
	if _guidance_mode():
		_draw_coach_shelf(feed_y)
		feed_y += 230
	box(Rect2(34,feed_y,256,862-feed_y),Color(.022,.057,.076,.79),Color("#415353"),10)
	txt("交易记录",50,feed_y+32,18,INK,true)
	rule_line(50,feed_y+47,224)
	log_page = floori((862-feed_y-53)/49)
	log_hit = Rect2(34,feed_y,256,862-feed_y)
	var count := mini(ledger.size(),log_page)
	if ledger.size()>count:
		button(Rect2(167,feed_y+10,49,29),"older","更早",_scroll_log.bind(count), "quiet",log_offset+count<ledger.size(),13)
		button(Rect2(224,feed_y+10,52,29),"newer","最新",_scroll_log.bind(-ledger.size()),"quiet",log_offset>0,13)
	for i in count:
		var entry: Dictionary = ledger[ledger.size()-1-log_offset-i]
		var y := feed_y+73+49*i
		diamond(Vector2(53,y-5),4,entry.color)
		txt(entry.title,65,y,14,AMBER if i==0 and log_offset==0 else INK,true)
		txt(entry.detail,65,y+19,13,MUTED)

func _draw_coach_shelf(y: float) -> void:
	var usable := _can_open_guidance() and modal==""
	var ready := usable and _can_use_guidance()
	var waiting := coach_waiting and usable
	var r := Rect2(34,y,256,216)
	gilded(r)
	portrait(15,Rect2(49,y+15,36,36),TABLE_BRASS)
	txt("指导",95,y+40,19,INK,true)
	button(Rect2(144,y+16,131,33),"coach_level",_duel_level_label(coach_difficulty)+"  ·  切换",_open_guidance,"outline",usable,14)
	rule_line(50,y+62,224)
	var title := "轮到你时可用"
	var text := "等待对手完成回合。"
	if ready:
		title = String(coach_advice.title).replace(" ","")
		text = coach_advice.reasons[0] if not coach_advice.reasons.is_empty() else "点击详情查看完整建议。"
	elif waiting:
		title = "正在分析局面…"
		text = "正在计算并准备执行。" if coach_quick else "可继续手动操作，建议只对当前局面有效。"
	elif usable:
		title = "这一步怎么走？"
		text = "点「查看建议」了解理由，或点「使用指导」直接走完本回合。"
	elif game.phase=="finished":
		title = "对局结束"
		text = ""
	txt(title,50,y+87,16 if title.length()<=13 else 14,AMBER,true)
	if text.length()>45:
		text = text.left(44)+"…"
	_wrap_text(text,50,y+111,224,14,20,MUTED)
	var label := "查看详情" if ready else ("分析中…" if waiting else "查看建议")
	button(Rect2(49,y+163,110,38),"preview_hint",label,_preview_guidance,"quiet",usable and not waiting,15)
	button(Rect2(166,y+163,109,38),"quick_use","使用指导",_quick_guidance,"primary" if ready else "selected",usable and not coach_quick,16)

func _hint_action() -> Dictionary:
	if modal=="" and not dragging and _can_use_guidance() and game.phase=="action":
		return coach_advice.get("action",{})
	return {}

func _mark_hint(r: Rect2) -> void:
	box(r.grow(3),Color.TRANSPARENT,AMBER,9,2)
	var p := Vector2(r.get_center().x,r.position.y-2)
	diamond(p,7,DARK)
	diamond(p,5,AMBER)

func _draw_market() -> void:
	txt("贵族",311,124,21,INK,true)
	txt("满足折扣即可到访",371,123,14,MUTED)
	right_text("发展牌   ·   牌底原价   /   亮框可买",1041,122,15,MUTED)
	var pitch := 735.0/maxi(3,game.nobles.size())
	for i in game.nobles.size():
		_draw_noble(Rect2(313+pitch*i,144,pitch-9,87),game.nobles[i])
	if game.nobles.is_empty():
		centered("贵族均已到访",Rect2(313,144,720,87),18,MUTED)
	for tier in range(3):
		var top := 251.0 + 149.0 * tier
		box(Rect2(308, top + 5, 748, 132), Color(0.024, 0.069, 0.054, 0.53), Color.TRANSPARENT, 12)
		var d := Rect2(313, top, 66, 130)
		_draw_deck(d, tier)
		for slot in range(4):
			var r := _market_slot(tier, slot)
			var card: Dictionary = game.market[tier][slot]
			if card.is_empty():
				box(r, Color(0.036, 0.087, 0.070, 0.64), Color("#3c6254"), 9)
				centered("空位", r, 15, MUTED.darkened(0.28))
			else:
				_market_card(r, card, {"source": "market", "tier": tier, "slot": slot})

func _draw_noble(r: Rect2, noble: Dictionary) -> void:
	var wide := r.size.x>=170
	var large := r.size.x>200
	var p := r.position
	var face := 71 if large else (46 if wide else 36)
	var x := p.x+face+16
	box(Rect2(p+Vector2(0,3),r.size),Color("#061113"),Color.TRANSPARENT,8)
	box(r,Color("#27222a"),Color("#aa8450"),8)
	portrait(noble.id if noble.id<10 else 14,Rect2(p+Vector2(8,8),Vector2.ONE*face),Color("#b5874e"))
	txt(noble.name,x,p.y+(29 if wide else 23),16 if wide else 14,INK,true)
	if large:
		right_text("+%d"%noble.points,r.end.x-10,p.y+29,16,AMBER,true)
		rule_line(x,p.y+41,r.end.x-x-10,Color("#6d5134"))
	else:
		txt("+%d 声望"%noble.points,x,p.y+(49 if wide else 41),13,AMBER)
	var start := x+8 if large else p.x+17
	var y := p.y+(62 if large else 68)
	for i in 5:
		if noble.cost[i]==0:
			continue
		var complete: bool = game.players[0].discounts[i]>=noble.cost[i]
		gem(Vector2(start,y),8.8,i)
		txt(str(noble.cost[i]),start+12,y+6,16,TEAL if complete else INK,true)
		if complete:
			rule_line(start-8,y+11,30,TEAL)
		start += 43 if large or wide else 40

func _draw_deck(r: Rect2, tier: int) -> void:
	var count: int = game.decks[tier].size()
	var enabled: bool = _human_action() and tutorial_step<0 and count>0
	var hover := enabled and r.has_point(pointer) and not keyboard
	var base: Color = [Color("#15504a"),Color("#203e5a"),Color("#573145")][tier]
	for n in [5,3,0]:
		box(Rect2(r.position+Vector2(0,n),r.size),base.lightened(.13) if hover else base,AMBER if hover else Color("#a18056"),7)
	box(r.grow(-4),Color.TRANSPARENT,Color(AMBER,.39),4)
	centered(LEVELS[tier],Rect2(r.position+Vector2(0,10),Vector2(66,24)),16,INK,true)
	ornament(r.get_center(),23,Color(AMBER,.38))
	draw_circle(r.get_center(),22,base.darkened(.36),true,-1,true)
	draw_arc(r.get_center(),22,0,TAU,40,Color(AMBER,.64),1,true)
	centered(str(count),r,23,INK,true)
	centered("暗抽",Rect2(r.position+Vector2(0,96),Vector2(66,19)),13,AMBER)
	if enabled:
		hit(r,"deck%d"%tier,_open_deck.bind(tier))
		var hint := _hint_action()
		if hint.get("source")=="deck" and hint.get("tier")==tier:
			_mark_hint(r)

func _preview_inventory() -> Array:
	if tutorial_step>=0 or game.final_round or not _human_action() or dragging or modal!="" or not _selection_ready():
		return []
	var projected: Array = game.players[0].gems.duplicate()
	for color in selected_colors:
		projected[color]+=1 if take_mode==0 else 2
	# The player has not chosen a discard yet, so never promise a future buy here.
	return projected if _total(projected)<=Game.TOKEN_LIMIT else []

func _affordable_after_pick(card: Dictionary) -> bool:
	if after_pick.is_empty():
		return false
	var gold: int = after_pick[5]
	var due := game.payable_cost(card,0)
	for color in 5:
		gold-=maxi(0,due[color]-after_pick[color])
	return gold>=0

func _market_card(r: Rect2, card: Dictionary, source: Dictionary) -> void:
	var tutorial_target := tutorial_step >= 0 and int(card.id) == tutorial_card
	var shown_in_practice := tutorial_step < 0 or tutorial_target
	var enabled := _human_action() and shown_in_practice
	var can_buy := shown_in_practice and _can_buy_card(card)
	var id := "card%d" % card.id
	var highlight := float(card_highlights.get(id, 0.0))
	if enabled and modal.is_empty() and ((keyboard and focus_key==id) or (not keyboard and r.has_point(pointer))):
		hover_card = card
	var is_flying: bool = dragging and not pressed.is_empty() and not pressed.drag.is_empty() and pressed.drag.card.id == card.id
	is_flying = is_flying or (not animation.is_empty() and animation.card.id == card.id)
	if is_flying:
		box(r, Color(0.032, 0.071, 0.053, 0.75), Color("#456050"), 9)
	else:
		var progress := clampf(float(market_arrivals.get(card.id,1.0)),0,1)
		var entry := 1.0 - pow(1.0 - progress, 3.0)
		var lift := 1.0 - pow(1.0 - highlight, 3.0)
		var displayed := r.grow(1.8 * lift - 7.0 * (1.0 - entry))
		displayed.position += Vector2(-6.0 * (1.0 - entry), -8.0 * (1.0 - entry) - 5.5 * lift)
		if progress<1:
			displayed.position.x -= 20*(1-entry)
			var center := displayed.get_center()
			draw_set_transform(center,-.08*(1-entry),Vector2(.77+.23*entry,.91+.09*entry))
			_card(Rect2(-displayed.size*.5,displayed.size),card,can_buy,false,tutorial_target)
			draw_set_transform(Vector2.ZERO)
		else:
			_card(displayed, card, can_buy, highlight > 0.0, tutorial_target)
	if enabled:
		if not can_buy and _affordable_after_pick(card):
			newly_affordable+=1
			var tag := Rect2(r.get_center().x-30,r.position.y+5,60,20)
			box(tag,Color("#193858"),PREVIEW_INK,4)
			centered("取后可付",tag,13,PREVIEW_INK,true)
		var hint := _hint_action()
		if hint.get("source") in ["reserved","market"] and game.card_at(hint).get("id",-1)==card.id:
			_mark_hint(r)
		var data := {"card": card, "source": source, "rect": r}
		hit(r, id, _open_card.bind(card, source, r), data)

func _can_buy_card(card: Dictionary) -> bool:
	return tutorial_step != 2 and not game.default_payment(card, 0).is_empty()

func _card_art_index(card: Dictionary) -> int:
	# The printed catalogue groups entries by tier, then by gem.
	if card.id>=1000:
		return 7 if card.id==1001 else 11
	match int(card.tier):
		1: return int(card.id)%8
		2: return 8+(int(card.id)-40)%6
		_: return 14+(int(card.id)-70)%4

func _draw_card_art(r: Rect2, card: Dictionary) -> void:
	var index := _card_art_index(card)
	var atlas: Texture2D = SUITES[card.color]
	var tile := atlas.get_size()/Vector2(5,4)
	var origin := tile*Vector2(index%5,floori(index/5.0))
	var source := Rect2(origin,tile).grow(-5)
	draw_texture_rect_region(atlas,r,source,Color.WHITE,false,true)
	draw_texture_rect(card_shade,r,false)

func _card(r: Rect2, card: Dictionary, affordable: bool, hover: bool, tutorial_focus := false) -> void:
	var tint: Color = GEMS[card.color]
	var rim := TEAL if affordable else (AMBER if hover or tutorial_focus else tint.darkened(.36))
	var featured := affordable or tutorial_focus
	var compact := r.size.y<114
	var p := r.position
	if featured:
		box(r.grow(5),Color(rim,.2),Color(rim,.42),11)
	box(Rect2(p+Vector2(0,5 if hover else 3),r.size),Color(.016,.018,.032,.88),Color.TRANSPARENT,8)
	box(r,DARK,rim,7,2 if featured or hover else 1)
	_draw_card_art(Rect2(p+Vector2(4,4),r.size-Vector2(8,33)),card)
	var points := Rect2(p+Vector2(5,5),Vector2(25,26))
	box(points,Color("#161721"),Color("#c49b61") if card.points>0 else LINE,5)
	centered(str(card.points),points,19,AMBER if card.points>0 else MUTED,true)
	var setting := Vector2(r.end.x-18,p.y+18)
	draw_circle(setting,14,DARK,true,-1,true)
	draw_arc(setting,14,0,TAU,24,tint,1.2,true)
	gem(setting,11,card.color)
	if affordable and r.size.x>=115:
		var tag := Rect2(r.get_center().x-21,p.y+4,42,20)
		box(tag,TEAL,Color("#defbef"),4)
		centered("可买",tag,13,DARK,true)
	if not compact:
		var name_band := Rect2(p.x+3,r.end.y-52,r.size.x-6,23)
		box(name_band,Color(.02,.04,.08,.69),Color.TRANSPARENT,1)
		centered(card.name,name_band,15,INK,true)
	rule_line(p.x+4,r.end.y-29,r.size.x-8,Color(rim,.75))
	var distinct := 0
	for n in card.cost:
		distinct+=int(n>0)
	if distinct==0:
		centered("免费购入",Rect2(p.x,r.end.y-28,r.size.x,25),13,TEAL,true)
	else:
		var step := minf(34,(r.size.x-9)/distinct)
		_cost_strip(card.cost,Vector2(r.get_center().x-(distinct-1)*step*.5-7,r.end.y-15),step,7.6 if step>=29 else 6.2,15 if step>=29 else 13)

func _cost_strip(values: Array, start: Vector2, step: float, radius: float, px: int) -> void:
	var x := start.x
	for i in values.size():
		if values[i] > 0:
			gem(Vector2(x, start.y), radius, i)
			txt(str(values[i]), x + radius + 3, start.y + px * 0.35, px, INK, true)
			x += step

func _draw_supply() -> void:
	_table_tray(Rect2(1078, 114, 328, 284))
	txt("公共供应", 1098, 151, 23, INK, true)
	for i in range(6):
		var r := Rect2(1097 + (i % 2) * 150, 172 + (i / 2) * 66, 139, 56)
		var enabled: bool = _can_select_token(i)
		var selected := i in selected_colors
		var hover := enabled and r.has_point(pointer) and not keyboard
		var tint: Color = GEMS[i]
		var well := r.position + Vector2(27, 28)
		box(r, tint.darkened(.71) if selected else DARK, tint if selected else (TEAL if hover else LINE), 9,2 if selected else 1)
		draw_circle(well + Vector2(0, 2), 20, Color(0.015, 0.013, 0.011, 0.66), true, -1.0, true)
		draw_circle(well, 19.0, tint.darkened(0.78), true, -1.0, true)
		draw_arc(well, 19.0, 0.08, TAU + 0.08, 28, tint.darkened(0.55), 1.0, true)
		var pulse := sin(float(token_pulses.get(i, 0.0)) * PI)
		for n in range(mini(game.bank[i],3),0,-1):
			draw_circle(well+Vector2(0,n*1.6-2),19,tint.darkened(.63),true,-1,true)
			draw_arc(well+Vector2(0,n*1.6-2),19,0,PI,26,tint.darkened(.36),1,true)
		draw_circle(well-Vector2(0,3),19,tint.darkened(.77),true,-1,true)
		draw_arc(well-Vector2(0,3),19,0,TAU,30,tint if selected else tint.darkened(.18),1.5,true)
		gem(well - Vector2(0, 3.0 + 4.0 * pulse + (2 if hover else 0)), 15.9 + 2.2 * pulse, i)
		if game.bank[i]==0:
			box(r.grow(-1),Color(.02,.04,.06,.57),Color.TRANSPARENT,8)
		txt(COLORS[i], r.position.x + 53, r.position.y + 34, 16, INK)
		right_text(str(game.bank[i]), r.end.x - 13, r.position.y + 35, 24, AMBER if selected else INK, true)
		if enabled:
			hit(r, "token%d" % i, _toggle_token.bind(i))
		var hint := _hint_action()
		if hint.get("type")=="take" and i in hint.gems:
			_mark_hint(r)
	_table_tray(Rect2(1078, 422, 328, 258))
	txt("取筹", 1098, 461, 21, INK, true)
	var can_take: bool = _human_action() and tutorial_step in [-1, 0, 4]
	button(Rect2(1097, 476, 139, 39), "three", "不同色", _set_take_mode.bind(0), "selected" if take_mode == 0 else "quiet", can_take and tutorial_step != 4, 16)
	button(Rect2(1247, 476, 139, 39), "pair", "两枚同色", _set_take_mode.bind(1), "selected" if take_mode == 1 else "quiet", can_take and tutorial_step != 0, 16)
	var target := _take_target()
	var count := selected_colors.size()
	var caption := "确认取筹   %d / %d" % [count, target] if take_mode == 0 else "确认取筹   %d / 2" % (count * 2)
	var ready := _selection_ready()
	if can_take and count>0:
		button(Rect2(1284,434,102,32),"clear_take","清空选择",_clear_selected,"outline",true,14)
	button(Rect2(1097, 526, 289, 43), "collect", caption, _collect, "primary", can_take and ready, 17)
	if tutorial_step >= 0:
		_draw_tutorial_tip()
		return
	rule_line(1098, 591, 288, TABLE_BRASS)
	if pass_version != position_version:
		pass_version = position_version
		var legal := game.legal_actions()
		pass_only = legal.size()==1 and legal[0].type=="pass"
	if _human_action() and pass_only:
		button(Rect2(1097, 595, 289, 64), "pass", "无可用行动 · 结束回合", _apply.bind({"type": "pass"}), "primary")
	elif not hover_card.is_empty():
		txt(hover_card.name,1099,618,16,INK,true)
		right_text("折扣后应付",1385,617,14,TEAL)
		var due := game.payable_cost(hover_card,0)
		if _total(due)==0:
			txt("免费购入",1099,652,17,TEAL,true)
		else:
			_cost_strip(due,Vector2(1110,645),48,10,17)
	elif not selected_colors.is_empty():
		txt("已选筹码",1099,619,16,INK,true)
		var selection := selected_colors.duplicate()
		if take_mode==1:
			selection.append(selection[0])
		for j in selection.size():
			gem(Vector2(1220+j*46,614),15,selection[j])
		var extra := _total(game.players[0].gems)+selection.size()-10
		if extra>0:
			txt("取后需退回 %d 枚筹码"%extra,1099,654,15,AMBER,true)
		elif game.final_round:
			txt("最后一轮，取筹后不能再购牌",1099,654,15,AMBER)
		elif newly_affordable>0:
			txt("按当前牌面，取后新增 %d 张可买牌"%newly_affordable,1099,654,15,PREVIEW_INK,true)
		else:
			txt("点上方按钮确认或清空选择" if ready else "轻触已选颜色可取消",1099,654,15,MUTED)
	elif game.current!=0:
		txt("%s正在行动"%_name(game.current),1099,624,17,AMBER,true)
		txt("可点左侧席位查看持牌和筹码",1099,650,15,MUTED)
	else:
		gem(Vector2(1110,621),11,5)
		txt("预留时可获黄金，能替任意色支付" if game.bank[5]>0 else "黄金已取完，仍可预留",1132,627,14,INK)
		txt("指向卡牌可查看折扣后价格",1099,653,14,MUTED)

func _draw_tutorial_tip() -> void:
	rule_line(1098, 580, 288, Color("#635439"))
	var lesson: Array = TUTORIAL[tutorial_step]
	txt(lesson[0], 1098, 606, 17, AMBER, true)
	if tutorial_step == TUTORIAL.size() - 1:
		button(Rect2(1097, 620, 289, 42), "finish_tutorial", "完成教程 · 返回主菜单", _to_menu, "primary")
	else:
		_wrap_text(lesson[1], 1098, 628, 283, 13, 18, MUTED)

func _draw_tray() -> void:
	_table_tray(Rect2(308, 708, 1098, 154))
	var me: Dictionary = game.players[0]
	txt("永久折扣", 330, 737, 18, INK, true)
	for i in range(5):
		var r := Rect2(330 + i * 62, 746, 55, 32)
		var count: int = me.discounts[i]
		var accent: Color = GEMS[i]
		box(r, accent.darkened(0.82) if count > 0 else Color("#0a191e"), accent.darkened(0.42) if count > 0 else Color("#415253"), 7)
		gem(r.position + Vector2(13, 16), 7.5, i)
		right_text("−%d" % count if count > 0 else "0", r.end.x - 7, r.position.y + 22, 16, accent if count > 0 else MUTED, count > 0)
	txt("持有筹码", 330, 799, 16, INK, true)
	right_text("%d / 10" % _total(me.gems), 632, 799, 14, AMBER)
	for i in range(6):
		var r := Rect2(330 + i * 51, 806, 47, 32)
		box(r, Color("#0a191e"), Color("#415253"), 7)
		gem(r.position + Vector2(13, 16), 7.0, i)
		right_text(str(me.gems[i]), r.end.x - 7, r.position.y + 22, 16, INK, true)
	txt("工坊", DROP.position.x, 740, 19, INK, true)
	right_text("发展牌 %d   ·   贵族 %d" % [me.owned.size(), me.nobles.size()], DROP.end.x, 740, 13, MUTED)
	var hovered := dragging and DROP.has_point(pointer)
	var good := false
	if dragging and not pressed.is_empty():
		good = _can_buy_card(pressed.drag.card)
	var rim := TEAL if good else RUST
	if not dragging:
		rim = Color("#6b5037").lerp(AMBER, workshop_glow)
	elif not hovered:
		rim = rim.darkened(0.31)
	var surface := rim.darkened(0.73) if hovered else Color("#0a191e").lerp(Color("#56311b"), workshop_glow)
	box(DROP, surface, rim, 9, 2 if hovered else 1)
	if dragging:
		for ix in [0, 1]:
			for iy in [0, 1]:
				frame_corner(DROP.position + Vector2(8 if ix == 0 else DROP.size.x - 8, 8 if iy == 0 else DROP.size.y - 8), Vector2(1 - 2 * ix, 1 - 2 * iy), rim)
	var drop_title := "拖牌购买"
	var sub := ""
	if dragging:
		drop_title = "松开以购买" if good else "筹码不足"
		sub = "松开后可确认支付方式" if good else "松开后卡牌会回到原位"
	if sub.is_empty():
		rosette(DROP.get_center()+Vector2(0,-14),19,rim.lightened(.3))
		centered(drop_title,Rect2(DROP.position+Vector2(0,21),DROP.size),17,INK,true)
	else:
		centered(drop_title, Rect2(DROP.position.x, DROP.position.y + 18, DROP.size.x, 30), 19, rim, true)
		centered(sub, Rect2(DROP.position.x, DROP.position.y + 50, DROP.size.x, 24), 13, MUTED)
	txt("预留牌", 979, 740, 19, INK, true)
	right_text("%d / 3" % me.reserved.size(), 1384, 740, 15, AMBER)
	for i in range(3):
		var r := _reserved_slot(i)
		if i < me.reserved.size():
			_market_card(r, me.reserved[i], {"source": "reserved", "slot": i})
		else:
			box(r,DARK,Color("#465353"),7)
			rosette(r.get_center(),14,Color("#405153"))

func _reserved_slot(index: int) -> Rect2:
	return Rect2(978 + index * 138, 747, 130, 101)


func _market_slot(tier: int, slot: int) -> Rect2:
	return Rect2(391 + 165 * slot, 251 + 149 * tier, 154, 130)

func _draw_flying_card() -> void:
	if dragging and not pressed.is_empty():
		var data: Dictionary = pressed.drag
		_draw_moving_card(drag_pos, data.rect.size * 1.035, drag_twist, data.card, _can_buy_card(data.card))
	elif not animation.is_empty():
		var progress: float = animation.elapsed / animation.duration
		var t := smoothstep(0.0,1.0,progress)
		var start: Rect2 = animation.start
		var finish: Rect2 = animation.finish
		var distance := start.get_center().distance_to(finish.get_center())
		var arc := sin(PI * progress)
		var center := start.get_center().lerp(finish.get_center(), t) - Vector2(0.0, arc * minf(28.0, distance * 0.12))
		var angle := lerpf(animation.spin, 0.0, t) + signf(finish.position.x - start.position.x) * arc * 0.095
		_draw_moving_card(center, start.size.lerp(finish.size, t), angle, animation.card, false)

func _draw_moving_card(center: Vector2, size: Vector2, angle: float, card: Dictionary, affordable: bool) -> void:
	var shrink := minf(1.0,size.x/142.0)
	draw_set_transform(center, angle,Vector2.ONE*shrink)
	var r := Rect2(-size*.5/shrink,size/shrink)
	box(Rect2(r.position + Vector2(6, 10), r.size), Color(0.015, 0.02, 0.016, 0.52), Color.TRANSPARENT, 14)
	_card(r, card, affordable, true)
	draw_set_transform(Vector2.ZERO)

func _wrap_text(value: String, x: float, baseline: float, width: float, px: int, leading: float, color := INK) -> void:
	var row := ""
	for c in value:
		if c == "\n" or (not row.is_empty() and FACE.get_string_size(row + c, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x > width):
			txt(row, x, baseline, px, color)
			baseline += leading
			row = ""
		if c != "\n":
			row += c
	if not row.is_empty():
		txt(row, x, baseline, px, color)

func _total(values: Array) -> int:
	var count := 0
	for n in values:
		count += int(n)
	return count

func _new_game(practice: bool, swap_deal := false) -> void:
	_reset_odds()
	_clear_timeline()
	local_repeat=swap_deal
	local_guided=false
	local_eligible=local_enabled and not practice and not swap_deal and seats==2 and odds_enabled and coach_difficulty>=CANDIDATE_LEVEL
	mentor_coach = null
	var start := 0
	if practice:
		deal_seed = 107
	elif swap_deal and seats==2 and game!=null:
		start = 1-game.starter
	else:
		deal_seed = order_rng.randi()
		start = _starting_seat()
	position_version += 1
	_invalidate_coach()
	pressed = {}
	down_id = ""
	dragging = false
	message_time = 0.0
	log_offset = 0
	coach_follow_up = false
	public_reservations.clear()
	ai = _new_opponent(practice)
	game = Game.new()
	game.setup(2 if practice else seats,deal_seed,start)
	for i in game.players.size():
		game.players[i].name = _name(i)
	tutorial_step = 0 if practice else -1
	tutorial_card = -1
	take_mode = 0
	selected_colors.clear()
	ledger.clear()
	animation = {}
	market_arrivals.clear()
	card_highlights.clear()
	token_pulses.clear()
	workshop_glow = 0.0
	chip_flights.clear()
	modal = ""
	next_ai = 0.0
	view = "board"
	if practice:
		game.market[0][0] = {"id": 1001, "tier": 1, "name": "翡翠工坊", "points": 0, "color": 2, "cost": [1,1,1,0,0]}
		game.market[1][1] = {"id": 1002, "tier": 2, "name": "朱砂商印", "points": 2, "color": 3, "cost": [0,0,0,1,0]}
		game.nobles.clear()
		game.nobles.append({"id": 101, "name": "练习贵族", "points": 3, "cost": [0,0,1,1,0]})
	var opening := "请完成当前练习"
	if not practice:
		opening = "你先手" if start==0 else "%s先手  ·  你%s"%[_name(game.starter),_order_label(0)]
		if game.current!=0:
			next_ai = .78
	_log("同牌换手" if swap_deal else ("随机开局" if not practice and orders[seats]<0 else "商会开场"),opening,AMBER)
	for row in 3:
		for slot in 4:
			market_arrivals[game.market[row][slot].id] = -.085*(slot+row*2)
	sound("open")
	queue_redraw()

func _new_opponent(practice: bool) -> RefCounted:
	return _policy_for(difficulty, not practice and seats == 2)

func _policy_for(level: int, duel: bool) -> RefCounted:
	if duel:
		match _duel_id(level):
			LEARNED_LEVEL:
				return LearnedAI.new()
			CANDIDATE_LEVEL:
				return PortableAI.new()
			LEGEND_THREE:
				return PortableAI.new(true, 120, true, false, true)
	return MerchantAI.new()

func _exit_request() -> void:
	if tutorial_step >= 0 or game.phase == "finished":
		_to_menu()
	else:
		modal = "exit"

func _to_menu() -> void:
	_reset_odds()
	_clear_timeline()
	mentor_coach = null
	_invalidate_coach()
	coach_follow_up = false
	view = "menu"
	modal = ""
	animation = {}
	market_arrivals.clear()
	card_highlights.clear()
	token_pulses.clear()
	workshop_glow = 0.0
	chip_flights.clear()
	pressed = {}
	dragging = false
	message_time = 0
	next_ai = 0
	queue_redraw()

func _cancel() -> void:
	if dragging:
		pressed = {}
		dragging = false
		return
	if modal=="profile":
		_close_profile()
		return
	if modal=="review":
		_finish_review()
		return
	if modal in ["discard", "noble", "results"]:
		return
	if modal == "coach":
		coach_follow_up = false
		modal = coach_back_modal
		queue_redraw()
		return
	if not modal.is_empty():
		modal = ""
		return
	if view == "board" and animation.is_empty():
		if not selected_colors.is_empty():
			selected_colors.clear()
		elif tutorial_step < 0:
			_exit_request()

func _human_action() -> bool:
	return game.current == 0 and game.phase == "action" and animation.is_empty() and tutorial_step < 5

func _guidance_mode() -> bool:
	return view == "board" and tutorial_step < 0 and game.players.size() == 2

func _can_open_guidance() -> bool:
	return _guidance_mode() and game.current == 0 and game.phase in ["action", "discard", "noble"] and animation.is_empty()

func _invalidate_coach() -> void:
	# An old worker may still be completing on its private clone. Its request
	# number and position must both match before the UI can use a reply.
	coach_request += 1
	coach_advice = {}
	coach_waiting = false
	coach_quick = false
	coach_back_modal = ""

func _request_coach() -> void:
	if coach_waiting or _can_use_guidance():
		return
	coach_request += 1
	coach_waiting = true
	coach_advice = {}
	queue_redraw()

func _preview_guidance() -> void:
	if not _can_open_guidance() or modal!="" or coach_quick:
		return
	if _can_use_guidance():
		_open_guidance()
		return
	_request_coach()
	sound("pick")

func _quick_guidance() -> void:
	if not _can_open_guidance() or modal not in ["","discard","noble"] or coach_quick or dragging:
		return
	if _can_use_guidance():
		_use_guidance()
		return
	coach_quick = true
	_request_coach()
	sound("pick")
	queue_redraw()

func _cancel_quick() -> void:
	coach_quick = false
	coach_follow_up = false
	_invalidate_coach()
	sound("pick")
	queue_redraw()

func _open_guidance() -> void:
	if not _can_open_guidance() or modal not in ["","discard","noble"] or coach_quick:
		return
	coach_back_modal = modal
	modal = "coach"
	_request_coach()
	focus_key = "coach%d" % coach_difficulty
	sound("pick")
	queue_redraw()

func _set_coach_difficulty(level: int) -> void:
	if coach_follow_up or coach_quick or not _can_open_guidance():
		return
	level = _duel_id(level)
	if coach_difficulty!=level:
		_reset_odds()
		coach_difficulty = level
		_remember()
		coach_advice = {}
		coach_waiting = false
	_request_coach()
	sound("pick")
	queue_redraw()

func _tick_guidance() -> void:
	if coach_thread.is_started():
		if coach_thread.is_alive():
			return
		var result: Dictionary = coach_thread.wait_to_finish()
		_accept_guidance(result)
	if not coach_waiting or coach_running_request == coach_request or not _can_open_guidance():
		return
	coach_running_request = coach_request
	coach_position_version = position_version
	if coach_difficulty == LEGEND_THREE:
		if mentor_coach == null or mentor_coach.using_fallback or mentor_coach_level!=coach_difficulty:
			mentor_coach_level = coach_difficulty
			mentor_coach = _policy_for(coach_difficulty,true)
		coach_pending_policy = mentor_coach
	else:
		coach_pending_policy = _policy_for(coach_difficulty,true)
	var position: Game = game.clone()
	if coach_pending_policy.has_method("prepare_guidance"):
		coach_pending_policy.prepare_guidance(position,public_reservations)
	var level := mini(coach_difficulty,2)
	if coach_thread.start(coach.recommend.bind(coach_pending_policy,position,level))!=OK:
		_accept_guidance(coach.recommend(coach_pending_policy,position,level))

func _accept_guidance(result: Dictionary) -> void:
	if coach_pending_policy is PortableAI and coach_pending_policy.using_fallback:
		result = {}
	coach_pending_policy = null
	if coach_running_request!=coach_request or coach_position_version!=position_version or not coach_waiting:
		return
	coach_waiting = false
	var execute := coach_quick or coach_follow_up
	coach_quick = false
	coach_advice = result
	if execute and _can_use_guidance() and modal in ["","coach","discard","noble"]:
		_use_guidance()
	elif result.is_empty() or execute:
		if modal=="coach" and coach_follow_up:
			_cancel()
		coach_follow_up = false
		_notify("指导暂时不可用，请重试或手动操作。",true)
	elif modal=="" and _can_use_guidance():
		sound("turn")
	queue_redraw()

func _can_use_guidance() -> bool:
	return _can_open_guidance() and not coach_advice.is_empty() and coach_running_request==coach_request and coach_position_version==position_version

func _use_guidance() -> void:
	if not _can_use_guidance() or modal not in ["","coach","discard","noble"]:
		return
	local_guided=true
	local_eligible=false
	var advice := coach_advice
	coach_advice = {}
	coach_follow_up = true
	if modal=="coach":
		modal = coach_back_modal
	match game.phase:
		"action":
			_play_guided_action(advice.action)
		"discard":
			returns.assign(advice.returned)
			_discard()
		"noble":
			_choose_noble(advice.noble_id)
	queue_redraw()

func _play_guided_action(action: Dictionary) -> void:
	if action.type in ["buy", "reserve"] and action.source != "deck":
		dialog_card = game.card_at(action)
		dialog_source = action
		dialog_rect = _market_slot(action.tier, action.slot) if action.source == "market" else _reserved_slot(action.slot)
		if action.type == "buy":
			payment.assign(action.payment)
			payment_from_drop = false
			_buy()
		else:
			_reserve()
	else:
		_apply(action)

func _take_target() -> int:
	var available := 0
	for i in range(5):
		available += int(game.bank[i] > 0)
	return mini(3, available)

func _can_select_token(index: int) -> bool:
	if index == 5 or not _human_action() or tutorial_step not in [-1, 0, 4]:
		return false
	return game.bank[index] > 0 if take_mode == 0 else game.bank[index] >= 4

func _toggle_token(index: int) -> void:
	if tutorial_step == 0 and index > 2:
		_notify("本步请选白、蓝、绿三种。", true)
		return
	if take_mode == 1:
		var reset := index in selected_colors
		selected_colors.clear()
		if not reset:
			selected_colors.append(index)
	elif index in selected_colors:
		selected_colors.erase(index)
	elif selected_colors.size() < _take_target():
		selected_colors.append(index)
	else:
		_notify("已经选满，点击已选颜色可取消。", true)
		return
	token_pulses[index] = 1.0
	sound("select" if index in selected_colors else "pick")

func _set_take_mode(mode: int) -> void:
	if take_mode != mode:
		take_mode = mode
		selected_colors.clear()
		sound("pick")
		if mode == 1:
			_notify("只能从至少剩四枚的色堆拿取两枚。")

func _clear_selected() -> void:
	if not selected_colors.is_empty():
		selected_colors.clear()
		sound("pick")
		queue_redraw()

func _selection_ready() -> bool:
	var target := _take_target() if take_mode==0 else 1
	return target>0 and selected_colors.size()==target and tutorial_step in [-1,0,4]

func _collect() -> void:
	if not _human_action() or not _selection_ready():
		return
	var gems := selected_colors.duplicate()
	if take_mode == 1 and gems.size() == 1:
		gems.append(gems[0])
	_apply({"type":"take", "gems":gems})

func _open_player(seat: int) -> void:
	inspected_seat = seat
	modal = "player"
	sound("pick")

func _open_card(card: Dictionary, source: Dictionary, from: Rect2) -> void:
	dialog_card = card
	dialog_source = source
	dialog_rect = from
	payment_from_drop = false
	modal = "card"
	if not DROP.has_point(pointer):
		sound("slide")

func _open_deck(tier: int) -> void:
	dialog_deck = tier
	modal = "deck"
	sound("pick")

func _drop_card(data: Dictionary) -> void:
	var card: Dictionary = data.card
	var origin: Rect2 = data.rect
	var from := Rect2(drag_pos - origin.size * 0.5, origin.size)
	if not DROP.has_point(pointer):
		_fly(card, from, origin, 0.22, Callable(), drag_twist)
		return
	_open_card(card, data.source, origin)
	if not _can_buy_card(card):
		modal = ""
		_notify("这张牌的筹码不足。" if tutorial_step != 2 else "本步请点击二级牌并选择预留。", true)
		_fly(card, from, origin, 0.24, Callable(), drag_twist)
		return
	modal = ""
	var landing := Rect2(DROP.get_center() - Vector2(53, 37), Vector2(106, 74))
	_fly(card, from, landing, 0.18, _start_payment.bind(true), drag_twist)

func _fly(card: Dictionary, from: Rect2, to: Rect2, seconds: float, after := Callable(), spin := 0.0) -> void:
	if from.get_center().distance_to(to.get_center())>120:
		sound("slide")
	animation = {"card": card, "start": from, "finish": to, "duration": seconds, "elapsed": 0.0, "after": after, "spin": spin}

func _start_payment(landed := false) -> void:
	modal = ""
	payment_from_drop = landed
	payment.assign(game.default_payment(dialog_card, 0))
	if payment.is_empty():
		_notify("这张牌的筹码不足。", true)
		return
	var cost := game.payable_cost(dialog_card, 0)
	if _total(cost) > payment[5] and game.players[0].gems[5] > payment[5]:
		modal = "payment"
		return
	_buy(landed)

func _adjust_payment(color: int, amount: int) -> void:
	var next := payment.duplicate()
	next[color] += amount
	next[5] -= amount
	if game.can_pay(dialog_card, next, 0):
		payment = next
		sound("pick")

func _buy(landed := false) -> void:
	var action := dialog_source.duplicate()
	action["type"] = "buy"
	action["payment"] = payment.duplicate()
	modal = ""
	if landed or payment_from_drop:
		_apply(action)
	else:
		var landing := Rect2(DROP.get_center() - Vector2(53, 37), Vector2(106, 74))
		_fly(dialog_card, dialog_rect, landing, 0.33, _apply.bind(action))

func _reserve() -> void:
	var action := dialog_source.duplicate()
	action["type"] = "reserve"
	modal = ""
	var end := _reserved_slot(game.players[0].reserved.size())
	_fly(dialog_card, dialog_rect, end, 0.28, _apply.bind(action))

func _reserve_hidden() -> void:
	modal = ""
	_apply({"type": "reserve", "source": "deck", "tier": dialog_deck})

func _apply(action: Dictionary) -> void:
	var recorded:=_tag_turn()
	if not game.apply_action(action):
		coach_follow_up = false
		_notify("这一步无法执行，请重新选择。", true)
		return
	_mark_turn(recorded,action)
	if action.type == "reserve" and action.source == "market":
		public_reservations[game.last_action.card.id] = true
	elif action.type == "buy" and action.source == "reserved":
		public_reservations.erase(game.last_action.card.id)
	if action.get("source") == "market":
		var dealt: Dictionary = game.market[action.tier][action.slot]
		if not dealt.is_empty():
			market_arrivals[dealt.id] = 0.0
	modal = ""
	_animate_chips(game.last_action)
	selected_colors.clear()
	last_reported_event = 0
	_record_events()
	match action.type:
		"take":
			sound("take")
		"reserve":
			sound("reserve")
			if game.last_action.seat==0:
				var idx: int = game.players[0].reserved.size()-1
				if action.source=="deck":
					market_arrivals[game.players[0].reserved[idx].id]=0.0
				fx.flash(_reserved_slot(idx).get_center(),AMBER,1.25)
		"buy":
			if game.last_action.seat == 0:
				workshop_glow = 1.0
				var color: int = game.last_action.card.color
				fx.flash(Vector2(357+62*color,762),GEMS[color],1.15,"%s色折扣 +1"%COLORS[color])
				fx.flash(DROP.get_center(),AMBER,1.54)
			sound("buy")
	_after_action()
	queue_redraw()

func _animate_chips(report: Dictionary) -> void:
	var colors: Array = []
	if report.type == "take":
		colors = report.gems
	elif report.type == "reserve" and report.gold:
		colors = [5]
	elif report.type == "buy":
		for i in range(6):
			if report.payment[i] > 0:
				colors.append(i)
	var shift := 0
	for color: int in colors:
		var bank_pos := Vector2(1124 + (color % 2) * 150, 200 + (color / 2) * 66)
		var seat_pos := Vector2(343 + color * 51, 822) if report.seat == 0 else Vector2(87 + color * 33, _seat_area(report.seat).end.y - (13 if game.players.size()==4 else 17))
		var out: bool = report.type == "buy"
		chip_flights.launch(color, seat_pos if out else bank_pos, bank_pos if out else seat_pos, 0.05 * shift)
		shift += 1

func _record_events() -> void:
	var entries := game.recent_events
	for i in range(last_reported_event, entries.size()):
		var kind := ""
		var detail := ""
		var color := AMBER
		var event: String = entries[i]
		var seat := int(game.last_action.get("seat", 0))
		if i == 0:
			match game.last_action.type:
				"take":
					kind = "%s取得宝石" % _name(seat)
					var picked := PackedStringArray()
					for index in game.last_action.gems:
						picked.append(COLORS[index])
					detail = "、".join(picked)
					color = TEAL
				"buy":
					var card: Dictionary = game.last_action.card
					kind = "%s购入发展牌" % _name(seat)
					if card.points > 0:
						kind += " · +%d 声望" % card.points
					detail = "%s · %s色折扣 +1" % [card.name, COLORS[card.color]]
					color = GEMS[card.color]
				"reserve":
					kind = "%s预留发展牌" % _name(seat)
					detail = game.last_action.card.name if game.last_action.has("card") else "从牌堆顶暗抽"
					if game.last_action.gold:
						detail += " · 得到黄金"
				_:
					kind = "%s结束回合" % _name(seat)
					detail = "全部合法行动已用尽"
		elif event.contains("到访") or event.contains("拜访"):
			kind = "贵族到访 · +3 声望"
			detail = "%s → %s" % [game.last_noble.name, _name(seat)]
			sound("noble")
			fx.visit(game.last_noble.id,game.last_noble.name,_name(seat))
		elif event.contains("15"):
			kind = "进入最后一轮"
			detail = "完成本轮的余下回合"
			_notify("%s达到 15 点声望，本轮结束后结算。" % _name(seat))
		elif event.contains("退回"):
			kind = "%s退回筹码" % _name(seat)
			detail = "筹码调整至上限 10 枚"
		if not kind.is_empty():
			_log(kind, detail, color)
	last_reported_event = entries.size()

func _scroll_log(delta: int) -> void:
	log_offset = clampi(log_offset+delta,0,maxi(0,ledger.size()-log_page))
	queue_redraw()

func _log(title: String, detail: String, color: Color) -> void:
	if log_offset>0:
		log_offset+=1
	ledger.append({"title": title, "detail": detail, "color": color})

func _after_action() -> void:
	position_version += 1
	_invalidate_coach()
	if game.phase == "finished":
		_record_local()
		modal = "results"
		message_time = 0
		sound("win" if 0 in game.winners else "end")
	elif game.current == 0 and game.phase == "discard":
		returns.assign([0,0,0,0,0,0])
		modal = "discard"
	elif game.current == 0 and game.phase == "noble":
		modal = "noble"
	elif tutorial_step >= 0:
		_advance_practice()
	elif game.current != 0:
		next_ai = 0.64
	elif game.last_action.get("seat",0)!=0:
		if game.last_noble.is_empty():
			sound("turn")
		fx.flash(Vector2(545,59),TEAL,.8)
	if coach_follow_up:
		if game.current == 0 and modal in ["discard", "noble"]:
			_open_guidance()
		else:
			coach_follow_up = false

func _advance_practice() -> void:
	tutorial_step += 1
	game.current = 0
	game.round_number = tutorial_step + 1
	tutorial_card = -1
	match tutorial_step:
		1:
			tutorial_card = 1001
		2:
			tutorial_card = 1002
		3:
			game.players[0].gems[3] += 1
			game.bank[3] -= 1
			tutorial_card = 1002
		4:
			take_mode = 1
			game.bank = [4, 3, 3, 3, 3, 0]
			game.players[0].gems = [0, 1, 1, 1, 1, 5]
		5:
			take_mode = 0
			modal = "tutorial_done"
			sound("win")

func _change_return(color: int, step: int) -> void:
	var candidate: int = returns[color] + step
	if candidate >= 0 and candidate <= game.players[0].gems[color] and _total(returns) + step <= game.required_discard(0):
		returns[color] = candidate
		sound("pick")

func _discard() -> void:
	if game.discard(returns):
		modal = ""
		sound("take")
		_record_events()
		_after_action()
	elif coach_follow_up:
		coach_follow_up = false
		_notify("请重新选择要退回的筹码。", true)

func _choose_noble(id: int) -> void:
	if game.choose_noble(id):
		modal = ""
		_record_events()
		_after_action()
	elif coach_follow_up:
		coach_follow_up = false
		_notify("请重新选择贵族。", true)

func _run_ai() -> void:
	var level := mini(difficulty, 2)
	var actor = ai
	match game.phase:
		"action":
			if actor is PortableAI:
				if ai_thread.is_started():
					next_ai = 0.05
					return
				ai_pending_policy = actor
				if ai_thread.start(ai_pending_policy.choose_action.bind(game.clone(), level)) == OK:
					ai_pending_game = game
					return
				ai_pending_policy = null
			_apply_ai_action(actor.choose_action(game, level))
		"discard":
			if game.discard(actor.choose_returns(game, level)):
				_record_events()
				_after_action()
		"noble":
			_choose_noble(actor.choose_noble(game, level))

func _apply_ai_action(action: Dictionary) -> void:
	if action.type in ["buy", "reserve"] and action.source != "deck":
		var card := game.card_at(action)
		var top := _seat_area(game.current)
		var finish := Rect2(top.get_center() - Vector2(46,36), Vector2(92,72))
		var from := _market_slot(action.tier, action.slot) if action.source == "market" else finish.grow(-9)
		_fly(card, from, finish, 0.27, _apply.bind(action))
	else:
		_apply(action)

func _panel(r: Rect2, kicker: String, title: String) -> void:
	box(r.grow(5), Color(0.035, 0.022, 0.016, 0.7), Color.TRANSPARENT, 20)
	gilded(r,true)
	rule_line(r.position.x + 19, r.position.y + 1, r.size.x - 38, Color("#986b45"))
	rosette(r.position + Vector2(36, 35), 10, AMBER)
	txt(kicker, r.position.x + 48, r.position.y + 41, 14, AMBER)
	txt(title, r.position.x + 28, r.position.y + 91, 32, INK, true)
	rule_line(r.position.x + 28, r.position.y + 109, r.size.x - 56)

func _close_button(r: Rect2) -> void:
	button(Rect2(r.end.x - 74, r.position.y + 24, 47, 38), "dismiss", "关闭", _cancel, "quiet", true, 14)

func _draw_modal() -> void:
	match modal:
		"rules":
			_draw_rules()
		"card":
			_draw_card_dialog()
		"deck":
			var r := Rect2(437, 287, 566, 305)
			_panel(r, "牌堆暗抽", "预留一张%s发展牌" % LEVELS[dialog_deck])
			var can_hold: bool = game.players[0].reserved.size() < 3
			var text := "只有你能查看暗抽牌。市场明牌保持原样。"
			if not can_hold:
				text = "预留区已满，先购入一张预留牌才能继续。"
			_wrap_text(text, 466, 431, 510, 17, 24, MUTED if can_hold else RUST)
			txt("同时获得一枚黄金" if game.bank[5] > 0 else "供应区黄金已用完", 466, 466, 17, AMBER)
			button(Rect2(466, 508, 171, 52), "back", "取消", _cancel)
			button(Rect2(650, 508, 324, 52), "reserve_hidden", "确认暗抽", _reserve_hidden, "primary", can_hold)
		"payment":
			_draw_payment()
		"discard":
			_draw_discard()
		"noble":
			_draw_noble_dialog()
		"coach":
			_draw_guidance()
		"results":
			_draw_results()
		"profile":
			_draw_profile()
		"review":
			_draw_review()
		"player":
			_draw_player_dialog()
		"exit":
			var r := Rect2(439, 319, 562, 262)
			_panel(r, "离开牌桌", "返回主菜单？")
			txt("当前对局将结束。", 467, 470, 18, MUTED)
			button(Rect2(467, 500, 238, 51), "continue", "继续对局", _cancel, "primary")
			button(Rect2(716, 500, 256, 51), "leave_yes", "结束并返回", _to_menu, "danger")
		"tutorial_done":
			var r := Rect2(404, 268, 632, 364)
			_panel(r, "教程完成", "进入正式对局")
			_wrap_text("轮到你时只能执行一种行动。回合末退回超额筹码，并接待一位符合条件的贵族。", 432, 418, 569, 17, 29)
			_wrap_text(TUTORIAL[5][1] + " 先比声望，再比谁购买的发展牌少。", 432, 485, 569, 17, 29, MUTED)
			button(Rect2(432, 556, 574, 49), "done", "返回主菜单", _to_menu, "primary")

func _draw_rules() -> void:
	var r := Rect2(318, 130, 804, 622)
	_panel(r, "规则速查", "从宝石到声望")
	_close_button(r)
	var rules := [
		["取筹", "从供应区取三种不同色各一枚，若可用颜色不足三种则各取一枚。也可从至少有四枚的色堆取两枚同色。"],
		["预留", "预留一张明牌，或从有牌的牌堆顶暗抽，最多留三张。有黄金就同时取一枚。"],
		["购买", "购买市场牌或自己的预留牌，每张已购牌永久抵一枚同色成本。黄金可替代任何色筹码。"],
		["回合末", "含黄金在内最多留十枚筹码，任选超额筹码退回。如有符合折扣条件的贵族，领取其中一位。"],
		["胜负", "有人回合末达到十五分，打完本轮再结算。声望高者胜，平分时已购发展牌少者胜，再相同则并列。"]
	]
	for i in rules.size():
		var y := 273 + i * 82
		txt(rules[i][0], 347, y, 17, AMBER, true)
		_wrap_text(rules[i][1], 460, y, 635, 17, 28, INK)
		if i < rules.size() - 1:
			rule_line(348, y + 46, 744, Color("#33463a"))
	txt("双人局可点「查看建议」获取指导。轻触筹码选择颜色，点「确认取筹」完成行动。", 346, 715, 15, MUTED)

func _draw_card_dialog() -> void:
	var r := Rect2(386, 239, 668, 423)
	_panel(r, "预留发展牌" if dialog_source.source == "reserved" else LEVELS[dialog_card.tier - 1] + "发展牌", dialog_card.name)
	_close_button(r)
	var can_buy := _can_buy_card(dialog_card)
	_card(Rect2(416, 373, 174, 153), dialog_card, can_buy, false)
	centered("印刷原价", Rect2(416, 529, 174, 23), 13, MUTED)
	txt("+%d 声望   ·   %s色永久折扣 +1" % [dialog_card.points, COLORS[dialog_card.color]], 618, 404, 20, INK, true)
	txt("折扣后应付", 618, 448, 15, TEAL, true)
	var due := game.payable_cost(dialog_card, 0)
	if _total(due) == 0:
		txt("免费购入", 619, 483, 18, TEAL)
	else:
		_cost_strip(due, Vector2(629, 478), 43, 10, 16)
	var can_reserve: bool = dialog_source.source == "market" and game.players[0].reserved.size() < 3 and tutorial_step in [-1, 2]
	if not can_buy and tutorial_step != 2:
		txt("当前筹码不足。", 618, 520, 16, RUST)
	if can_reserve:
		txt("预留时可获得一枚黄金。" if game.bank[5] > 0 else "供应区黄金已用完。", 618, 549, 15, MUTED)
	elif dialog_source.source == "market" and game.players[0].reserved.size() >= 3:
		txt("预留区已满。", 618, 549, 15, MUTED)
	button(Rect2(416, 584, 166, 49), "cancel_card", "返回", _cancel)
	button(Rect2(597, 584, 194, 49), "reserve", "预留", _reserve, "outline", can_reserve)
	button(Rect2(808, 584, 218, 49), "purchase", "购买", _start_payment, "primary", can_buy)

func _draw_payment() -> void:
	var r := Rect2(362, 225, 716, 453)
	_panel(r, "选择付款", "购买「%s」" % dialog_card.name)
	_close_button(r)
	txt("降低某一色的普通筹码用量，就会用黄金补足。", 391, 373, 17, MUTED)
	var cost := game.payable_cost(dialog_card, 0)
	var x := 396.0
	for i in range(5):
		if cost[i] <= 0:
			continue
		var tile := Rect2(x, 398, 114, 134)
		box(tile, DARK, LINE, 11)
		gem(tile.position + Vector2(26, 24), 9, i)
		txt(COLORS[i] + "色", x + 44, 428, 16, INK, true)
		centered("%d / %d" % [payment[i], cost[i]], Rect2(x, 446, 114, 29), 23, INK, true)
		button(Rect2(x + 10, 486, 41, 33), "payless%d" % i, "−", _adjust_payment.bind(i, -1), "quiet", payment[i] > 0 and payment[5] < game.players[0].gems[5], 21)
		button(Rect2(x + 63, 486, 41, 33), "paymore%d" % i, "+", _adjust_payment.bind(i, 1), "quiet", payment[i] < mini(cost[i], game.players[0].gems[i]) and payment[5] > 0, 21)
		x += 132
	gem(Vector2(406, 562), 11, 5)
	txt("使用黄金  %d / %d" % [payment[5], game.players[0].gems[5]], 429, 568, 18, AMBER, true)
	button(Rect2(391, 598, 222, 49), "cancel_payment", "返回", _cancel)
	button(Rect2(630, 598, 419, 49), "confirm_payment", "确认并购买", _buy, "primary", tutorial_step != 3 or payment[5] > 0)

func _draw_discard() -> void:
	var r := Rect2(355, 205, 730, 494)
	var required := game.required_discard(0)
	_panel(r, "回合末", "退回 %d 枚筹码" % required)
	_draw_choice_guidance(r)
	txt("可以退回任意颜色或黄金。确认后你将保留十枚筹码。", 384, 357, 17, MUTED)
	for i in range(6):
		var x := 382.0 + i * 112
		var tile := Rect2(x, 389, 103, 146)
		box(tile, DARK, AMBER if returns[i] > 0 else LINE, 10)
		gem(Vector2(x + 51.5, 416), 14, i)
		centered("%s · 持有 %d" % [COLORS[i], game.players[0].gems[i]], Rect2(x, 437, 103, 24), 12, MUTED)
		centered(str(returns[i]), Rect2(x, 465, 103, 25), 21, INK, true)
		button(Rect2(x + 9, 497, 36, 28), "retless%d" % i, "−", _change_return.bind(i, -1), "quiet", returns[i] > 0)
		button(Rect2(x + 58, 497, 36, 28), "retmore%d" % i, "+", _change_return.bind(i, 1), "quiet", returns[i] < game.players[0].gems[i] and _total(returns) < required)
	txt("已选择  %d / %d" % [_total(returns), required], 384, 584, 19, AMBER, true)
	button(Rect2(384, 614, 672, 52), "return_confirm", "确认退回", _discard, "primary", _total(returns) == required)

func _draw_noble_dialog() -> void:
	var r := Rect2(421, 204, 598, 497)
	_panel(r, "回合末", "选择一位贵族")
	_draw_choice_guidance(r)
	var eligible := game.eligible_nobles(0)
	txt("你满足多位贵族的条件，本回合请选择一位。", 449, 356, 16, MUTED)
	for i in eligible.size():
		var noble: Dictionary = eligible[i]
		var tile := Rect2(448, 377 + i * 55, 544, 45)
		button(tile, "choose_noble%d" % noble.id, "", _choose_noble.bind(noble.id), "outline")
		portrait(noble.id if noble.id<10 else 14,Rect2(tile.position+Vector2(7,6),Vector2(33,33)))
		txt(noble.name, tile.position.x + 55, tile.position.y + 30, 18, INK, true)
		_cost_strip(noble.cost, tile.position + Vector2(251, 23), 43, 7.5, 15)
		right_text("+%d 声望" % noble.points, tile.end.x - 19, tile.position.y + 29, 16, AMBER)

func _draw_choice_guidance(r: Rect2) -> void:
	if _can_open_guidance():
		button(Rect2(r.end.x-266,r.position.y+24,108,38),"choice_guide","查看指导",_open_guidance,"outline",true,15)
		button(Rect2(r.end.x-145,r.position.y+24,119,38),"choice_use","使用指导",_quick_guidance,"selected",true,15)

func _draw_guidance() -> void:
	var r := Rect2(355,208,730,484)
	var buttons_top := r.position.y + 147.0
	var advice_top := r.position.y + 248.0
	_panel(r, "双人局指导", "下一步建议")
	if _odds_supported():
		button(Rect2(565,r.position.y+26,145,39),"profile_open","个人修正 · 开" if local_enabled else "个人修正 · 关",_open_profile,"selected" if local_enabled else "outline",not coach_follow_up,15)
		_odds_button(Rect2(723,r.position.y+26,174,39),true)
		right_text("点击隐藏 · 平局不计胜" if odds_enabled else "根据当前指导模型估算",897,r.position.y+89,13,MUTED)
	else:
		right_text("专家、传说支持胜率预测",897,r.position.y+78,14,MUTED)
	portrait(15,Rect2(921,r.position.y+23,68,68))
	_close_button(r)
	txt("指导强度", 384, buttons_top - 11, 16, MUTED, true)
	for index in DUEL_IDS.size():
		var i: int = DUEL_IDS[index]
		var cell := Rect2(384 + index * 136, buttons_top, 126, 39)
		button(cell, "coach%d" % i, _duel_level_label(i), _set_coach_difficulty.bind(i), "selected" if i == coach_difficulty else "quiet", not coach_follow_up, 17)
	rule_line(384, advice_top - 46, 670)
	button(Rect2(r.end.x - 201, r.end.y - 67, 172, 43), "use_guidance", "使用指导", _use_guidance, "primary", _can_use_guidance(), 17)
	if coach_advice.is_empty():
		var pending := coach_waiting
		var waiting := "正在按指导完成回合…" if coach_follow_up else "正在分析当前局面…"
		txt(waiting if pending else "当前没有可用的建议。", 384, advice_top, 19, MUTED)
		return
	txt(coach_advice.title, 384, advice_top, 22, AMBER, true)
	for i in coach_advice.reasons.size():
		var reason_y: float = advice_top + 34 + i * 42
		diamond(Vector2(390, reason_y - 5), 3, TEAL)
		_wrap_text(coach_advice.reasons[i], 403, reason_y, 640, 16, 22, INK)

func _draw_results() -> void:
	var r := Rect2(416, 200, 608, 507)
	var champions := PackedStringArray()
	for i in game.winners:
		champions.append(_name(i))
	var title := "、".join(champions)
	title += "并列获胜" if game.winners.size() > 1 else ("获胜" if game.winners[0] != 0 else "赢得了对局")
	_panel(r, "最终结算 · 第 %d 轮" % game.round_number, title)
	if game.winners.size()==1:
		portrait(10+game.winners[0],Rect2(920,216,78,78))
	var summary := "声望最高者获胜"
	var top_score: int = game.players[game.winners[0]].score
	var tied := 0
	for competitor in game.players:
		if competitor.score==top_score:
			tied+=1
	if game.winners.size()>1:
		summary="声望和已购牌数均相同，并列获胜"
	elif tied>1:
		summary="声望相同，已购发展牌较少者获胜"
	txt(summary,446,606,16,AMBER)
	txt("席位", 447, 341, 15, MUTED)
	right_text("发展牌", 845, 341, 15, MUTED)
	right_text("总声望", 981, 341, 15, MUTED)
	var ranking := range(game.players.size())
	ranking.sort_custom(_ranks_before)
	for index in ranking.size():
		var seat: int = ranking[index]
		var player: Dictionary = game.players[seat]
		var y := 357 + index * 56
		var won := seat in game.winners
		box(Rect2(443, y, 554, 48), Color("#31402c") if won else DARK, AMBER if won else LINE, 8)
		portrait(seat+10,Rect2(455,y+6,36,36),AMBER if won else LINE)
		txt(_name(seat), 509, y + 31, 19, INK, won)
		right_text(str(player.owned.size()), 827, y + 31, 19)
		right_text(str(player.score), 962, y + 32, 22, AMBER, true)
	if game.players.size()==2:
		if _odds_supported() and odds_enabled and _last_turn()>=0:
			button(Rect2(443,481,554,53),"results_review","查看胜率复盘    ›",_open_review,"selected",true,18)
			var key_turn:=_key_move()
			if key_turn>=0:
				txt("建议回看第 %d 轮的选择"%timeline[key_turn].round,449,564,16,AMBER)
			else:
				txt("逐手回看局势变化，比较不同走法",449,564,16,MUTED)
		button(Rect2(443,630,146,50),"results_menu","主菜单",_to_menu)
		button(Rect2(600,630,171,50),"swap_deal","同牌换手",_new_game.bind(false,true),"outline")
		button(Rect2(782,630,215,50),"play_again","新牌再来一局",_new_game.bind(false),"primary")
		right_text("同牌换手保留初始牌序",995,605,14,MUTED)
	else:
		button(Rect2(443,630,247,50),"results_menu","返回主菜单",_to_menu)
		button(Rect2(704,630,293,50),"play_again","新牌再来一局",_new_game.bind(false),"primary")

func _ranks_before(left: int, right: int) -> bool:
	var a: Dictionary = game.players[left]
	var b: Dictionary = game.players[right]
	if a.score != b.score:
		return a.score > b.score
	if a.owned.size() != b.owned.size():
		return a.owned.size() < b.owned.size()
	return left < right

func _draw_player_dialog() -> void:
	var player: Dictionary = game.players[inspected_seat]
	var r := Rect2(338, 219, 764, 461)
	_panel(r, "公开账簿", "%s · %d 声望" % [_name(inspected_seat), player.score])
	portrait(inspected_seat+10,Rect2(936,243,66,66))
	_close_button(r)
	txt("永久折扣", 367, 367, 17, MUTED)
	txt("持有筹码", 367, 426, 17, MUTED)
	for i in range(6):
		var x := 498 + i * 95
		if i < 5:
			gem(Vector2(x, 359), 11, i)
			txt(str(player.discounts[i]), x + 20, 366, 22, INK, true)
		gem(Vector2(x, 418), 11, i)
		txt(str(player.gems[i]), x + 20, 425, 22, INK, true)
	rule_line(367, 455, 706)
	txt("已购发展牌  %d 张      预留  %d 张      到访贵族  %d 位" % [player.owned.size(), player.reserved.size(), player.nobles.size()], 367, 496, 18, INK)
	if not player.owned.is_empty():
		var bought := PackedStringArray()
		for card in player.owned:
			bought.append(card.name)
		_wrap_text("已购  " + "、".join(bought), 367, 542, 705, 15, 25, MUTED)
	if not player.nobles.is_empty():
		var titles := PackedStringArray()
		for noble in player.nobles:
			titles.append(noble.name)
		txt("到访  " + "、".join(titles), 367, 648, 15, AMBER)
