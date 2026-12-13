extends "res://scripts/table_ink.gd"
# Tiny independent canvas: glimmers and trails never invalidate the whole table.
var scene := ""
var busy := ""
var age := 0.0
var sparks: Array[Dictionary] = []
var patron: Dictionary = {}
var bloom := GradientTexture2D.new()

func _ready() -> void:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0,.25,1])
	g.colors = PackedColorArray([Color.WHITE,Color(1,1,1,.42),Color(1,1,1,0)])
	bloom.gradient = g
	bloom.width = 128
	bloom.height = 128
	bloom.fill = GradientTexture2D.FILL_RADIAL
	bloom.fill_from = Vector2(.5,.5)
	bloom.fill_to = Vector2(1,.5)

func stage(view: String, panel: String, thinking: bool) -> void:
	var state := view if panel.is_empty() else panel
	var indicator := state if thinking and state in ["board","coach"] else ""
	if scene == state and busy == indicator:
		return
	if scene != state:
		age = 0.0
		sparks.clear()
		patron.clear()
	scene = state
	busy = indicator
	queue_redraw()

func flash(p: Vector2, tint: Color, size := 1.0, label := "") -> void:
	sparks.append({"t":0.0,"p":p,"tint":tint,"size":size,"label":label})
	queue_redraw()

func visit(who: int, title: String, seat: String) -> void:
	patron = {"who":who if who<10 else 14,"title":title,"seat":seat,"age":0.0}

func _process(delta: float) -> void:
	age += delta
	var active := not sparks.is_empty() or not patron.is_empty()
	if not patron.is_empty():
		patron.age += delta
		if patron.age>1.95:
			patron.clear()
	for i in range(sparks.size()-1,-1,-1):
		var f := sparks[i]
		f.t += delta / (.84 if f.label != "" else .46)
		if f.t >= 1:
			sparks.remove_at(i)
	if active or not busy.is_empty() or scene == "menu" or (scene == "results" and age < 2.2):
		queue_redraw()

func halo(p: Vector2, radius: float, tint: Color) -> void:
	draw_texture_rect(bloom,Rect2(p-Vector2.ONE*radius,Vector2.ONE*radius*2),false,tint)

func star(p: Vector2, r: float, col: Color) -> void:
	if r<.6:
		return
	# Lines remain valid as a sparkle fades below one pixel.
	for dir in [Vector2.RIGHT,Vector2.DOWN]:
		var ray: Vector2 = dir*r
		draw_line(p-ray,p+ray,col,1.15,true)
	draw_circle(p,maxf(.65,r*.19),col,true,-1,true)

func _draw() -> void:
	if scene=="menu":
		halo(Vector2(1210,192),124+7*sin(age*2.1),Color(1,.57,.17,.22+.04*sin(age*3)))
		for i in 26:
			var t := fposmod(age*.094*(1.0+.2*(i%4))+i*.177,1.0)
			var p := Vector2(696+(i*167)%674+sin(i+age*.8)*19,728-453*t)
			var a := sin(t*PI)*.64
			halo(p,5.0+i%4,Color(1,.58,.16,a*.35))
			draw_circle(p,.75+(i%3)*.34,Color(1,.81,.41,a),true,-1,true)
		for i in 3:
			var timer := fposmod(age+float(i)*2.31,7.0)
			if timer<.91:
				star([Vector2(1034,568),Vector2(1143,593),Vector2(1262,624)][i],sin(timer*PI/.91)*14,Color(1,.96,.69,.91))
	if scene=="results" and age < 2.1:
		for i in 44:
			var t := clampf(age*.61-i%8*.031,0,1)
			var p := Vector2(720,200)+Vector2.from_angle(PI+.1+(PI-.2)*i/43.0)*Vector2(630,490)*t+Vector2(0,550*t*t)
			star(p,(2+i%6)*sin(t*PI),Color(AMBER,sin(t*PI)))
	if not busy.is_empty():
		var start := Vector2(858,59) if busy=="board" else Vector2(617,489)
		for i in 3:
			var beat := .5+.5*sin(age*5-i*1.2)
			diamond(start+Vector2(i*13,-beat*3),2.7+beat,Color(AMBER,.25+.75*beat))
	if not patron.is_empty() and scene=="board":
		var phase: float = smoothstep(0,.25,patron.age)*(1-smoothstep(1.65,1.95,patron.age))
		var r := Rect2(-286+phase*320,747,256,103)
		gilded(r,true)
		portrait(patron.who,Rect2(r.position+Vector2(14,15),Vector2(72,72)))
		txt(patron.title+"到访",r.position.x+99,789,16,INK,true)
		txt(patron.seat+"  +3 声望",r.position.x+99,822,18,AMBER,true)
	for f in sparks:
		var t: float = f.t
		var p: Vector2 = f.p
		var s: float = f.size
		var color: Color = f.tint
		halo(p,(34+50*t)*s,Color(color,.44*(1-t)))
		draw_arc(p,(13+24*sqrt(t))*s,0,TAU,32,Color(color,.83*(1-t)*(1-t)),1.8,true)
		for i in 9:
			var v := Vector2.from_angle(i*TAU/9+.21)
			var spot := p+v*(10+(24+(i%3)*12)*sqrt(t))*s+Vector2(0,10*t*t)
			star(spot,(3+i%4)*(1-t)*s,Color(color.lightened(.55),1-t))
		if f.label != "":
			var r := Rect2(p.x-56,p.y-29-32*(1-pow(1-t,3)),112,27)
			var alpha := 1-smoothstep(.68,1,t)
			box(r,Color(DARK,.96*alpha),Color(color,alpha),6)
			centered(f.label,r,14,Color(INK,alpha),true)
