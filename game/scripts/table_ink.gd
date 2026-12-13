extends Node2D

const FACE = preload("res://art/NotoSansSC.ttf")
const INK = Color("#fff0cf")
const MUTED = Color("#b2c5be")
const AMBER = Color("#ffc777")
const LINE = Color("#395053")
const PANE = Color("#12252a")
const DARK = Color("#08171d")
const TEAL = Color("#68f4cd")
const RUST = Color("#f18c77")
const GEMS = [
	Color("#fff7e4"), Color("#5fb3ff"), Color("#44e6a3"),
	Color("#ff6959"), Color("#bf87ff"), Color("#efbc64")
]
const COLORS = ["白", "蓝", "绿", "红", "黑", "黄金"]
const SIZE = Vector2(1440, 900)

const PORTRAITS = preload("res://art/guild.png")
var down_id := ""
var hot: Array[Dictionary] = []
var focus_key := ""
var keyboard := false
var pointer := Vector2(-100, -100)
var _styles: Dictionary = {}
var _regular: FontVariation
var _heavy: FontVariation
static var _gem_sprites: Dictionary[int, ImageTexture] = {}

func box(r: Rect2, fill: Color, edge := Color.TRANSPARENT, radius := 12, border := 1) -> void:
	var key := [fill, edge, radius, border]
	var skin: StyleBoxFlat
	if _styles.has(key):
		skin = _styles[key]
	else:
		skin = StyleBoxFlat.new()
		skin.bg_color = fill
		skin.border_color = edge
		skin.set_border_width_all(0 if edge.a == 0 else border)
		skin.set_corner_radius_all(radius)
		if _styles.size() > 256:
			_styles.clear()
		_styles[key] = skin
	draw_style_box(skin, r)

func txt(value: String, x: float, baseline: float, px: int, color := INK, weight := false) -> void:
	if _heavy == null:
		var weight_tag := TextServerManager.get_primary_interface().name_to_tag("wght")
		_regular = FontVariation.new()
		_regular.base_font = FACE
		_regular.variation_opentype = {weight_tag: 410}
		_regular.variation_embolden = 0.17
		_heavy = FontVariation.new()
		_heavy.base_font = FACE
		_heavy.variation_opentype = {weight_tag: 630}
		_heavy.variation_embolden = 0.32
	var font: Font = _heavy if weight else _regular
	draw_string(font, Vector2(x, baseline), value, HORIZONTAL_ALIGNMENT_LEFT, -1, px, color)

func centered(value: String, r: Rect2, px: int, color := INK, weight := false) -> void:
	var width := FACE.get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x
	txt(value, r.get_center().x - width * 0.5, r.get_center().y + px * 0.34, px, color, weight)

func right_text(value: String, x: float, baseline: float, px: int, color := INK, weight := false) -> void:
	var width := FACE.get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x
	txt(value, x - width, baseline, px, color, weight)

func rule_line(x: float, y: float, w: float, color := LINE) -> void:
	draw_line(Vector2(x, y), Vector2(x + w, y), color, 1, true)

func diamond(p: Vector2, r: float, color: Color) -> void:
	draw_colored_polygon(PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, 0), p + Vector2(0, r), p + Vector2(-r, 0)]), color)

func gem(p: Vector2, radius: float, index: int) -> void:
	if not _gem_sprites.has(index):
		_gem_sprites[index] = _bake_gem(index)
	var padding := Vector2.ONE * radius * 1.16
	draw_texture_rect(_gem_sprites[index], Rect2(p - padding, padding * 2.0), false)

static func _bake_gem(index: int) -> ImageTexture:
	var c: Color = GEMS[index]
	var contours := [
		[Vector2(-0.60,-0.88),Vector2(0.60,-0.88),Vector2(1,-0.37),Vector2(0.70,0.67),Vector2(0,0.98),Vector2(-0.70,0.67),Vector2(-1,-0.37)],
		[Vector2(-0.64,-0.75),Vector2(0.64,-0.75),Vector2(1,-0.21),Vector2(0.62,0.33),Vector2(0,0.96),Vector2(-0.62,0.33),Vector2(-1,-0.21)],
		[Vector2(-0.56,-0.82),Vector2(0.56,-0.82),Vector2(0.91,-0.46),Vector2(0.91,0.46),Vector2(0.56,0.82),Vector2(-0.56,0.82),Vector2(-0.91,0.46),Vector2(-0.91,-0.46)],
		[Vector2(0,-1),Vector2(0.68,-0.51),Vector2(0.88,0.20),Vector2(0.51,0.76),Vector2(0,0.93),Vector2(-0.51,0.76),Vector2(-0.88,0.20),Vector2(-0.68,-0.51)],
		[Vector2(0,-1),Vector2(0.82,-0.29),Vector2(0.70,0.55),Vector2(0,0.97),Vector2(-0.70,0.55),Vector2(-0.82,-0.29)],
		[Vector2(-0.43,-0.91),Vector2(0.43,-0.91),Vector2(0.91,-0.43),Vector2(0.91,0.43),Vector2(0.43,0.91),Vector2(-0.43,0.91),Vector2(-0.91,0.43),Vector2(-0.91,-0.43)]
	]
	var outer := PackedVector2Array()
	var inner := PackedVector2Array()
	for v: Vector2 in contours[index]:
		outer.append(v)
		inner.append(v * 0.60 + Vector2(-0.06, -0.08))
	var drawing := '<svg xmlns="http://www.w3.org/2000/svg" width="96" height="96" viewBox="-1.16 -1.16 2.32 2.32">'
	drawing += _gem_facet(outer, c)
	for j in outer.size():
		var k := (j + 1) % outer.size()
		var shade := 0.18 + 0.55 * float(j) / outer.size()
		var facet := c.darkened(shade) if j < outer.size() - 2 and j > 0 else c.lightened(0.27)
		drawing += _gem_facet(PackedVector2Array([outer[j], outer[k], inner[k], inner[j]]), facet)
	for j in inner.size():
		var k := (j + 1) % inner.size()
		var glint := c.lightened(0.52) if j == 1 else c.darkened(0.24 if j % 2 else 0.04)
		drawing += _gem_facet(PackedVector2Array([inner[j],inner[k], Vector2(-0.18, -0.04)]), glint)
	drawing += '<path d="M -.55 -.45 L -.35 -.68 L .29 -.68" fill="none" stroke="#ffffff" stroke-width=".085"/>'
	drawing += '<path d="M -.29 -.30 L .10 -.37" fill="none" stroke="#%s" stroke-width=".075" stroke-linecap="round"/></svg>' % c.lightened(0.65).to_html(false)
	var sprite := Image.new()
	sprite.load_svg_from_string(drawing)
	sprite.generate_mipmaps()
	return ImageTexture.create_from_image(sprite)

static func _gem_facet(vertices: PackedVector2Array, color: Color) -> String:
	var points := PackedStringArray()
	for p in vertices:
		points.append("%.3f,%.3f" % [p.x, p.y])
	return '<polygon points="%s" fill="#%s"/>' % [" ".join(points), color.to_html(false)]

func hit(r: Rect2, id: String, action: Callable, drag := {}) -> void:
	hot.append({"rect": r, "id": id, "action": action, "drag": drag})
	if keyboard and id == focus_key:
		box(r.grow(3), Color.TRANSPARENT, TEAL, 11, 2)

func button(r: Rect2, id: String, title: String, action: Callable, mode := "quiet", enabled := true, px := 17) -> void:
	var hover := enabled and not keyboard and r.has_point(pointer)
	var primary := mode == "primary"
	var chosen := mode == "selected"
	var fill := Color("#20383e")
	var edge := Color("#466066")
	var ink := INK
	if primary:
		fill = Color("#eaa550")
		edge = Color("#ffdf94")
		ink = Color("#331b0c")
	elif chosen:
		fill = Color("#135856")
		edge = Color("#73e2c4")
		ink = Color("#e4fff1")
	elif mode == "outline":
		fill = Color("#15252b")
		edge = Color("#977548")
	elif mode == "danger":
		fill = Color("#582c29")
		edge = RUST.darkened(0.3)
	if hover:
		fill = fill.lightened(0.11)
		edge = AMBER.lightened(0.36) if primary else TEAL
	if not enabled:
		fill = Color("#142125")
		edge = Color("#314347")
		ink = Color("#839493")
	var face := r
	var held := enabled and down_id == id and hover
	if enabled:
		box(Rect2(r.position + Vector2(0, 3 if primary else 2), r.size), Color("#754121") if primary else Color("#040e12"), Color.TRANSPARENT, 7)
		face.position.y += 2 if held else (-1 if hover else 0)
	box(face, fill.darkened(.13) if held else fill, edge, 7)
	if enabled:
		var shine := Color(1,.94,.71,.18 if primary else .046)
		box(Rect2(face.position+Vector2(2,1),Vector2(face.size.x-4,face.size.y*.46)),shine,Color.TRANSPARENT,5)
		if primary:
			box(face.grow(-4),Color.TRANSPARENT,Color("#b27133"),4)
			if r.size.x > 145:
				for x in [face.position.x+15,face.end.x-15]:
					diamond(Vector2(x,face.get_center().y),3.5,Color("#915829"))
		elif chosen:
			rule_line(face.get_center().x-10,face.end.y-3,20,TEAL)
	centered(title, face, px, ink, primary or chosen)
	if enabled:
		hit(r, id, action)

func portrait(index: int, r: Rect2, edge := AMBER) -> void:
	var tile := PORTRAITS.get_size() / 4.0
	var sample := Rect2(tile * Vector2(index%4, floori(index/4.0)),tile).grow(-6)
	var ratio := minf(1.0, r.size.x/r.size.y)
	sample = sample.grow_individual(-sample.size.x*(1-ratio)*.5,0,-sample.size.x*(1-ratio)*.5,0)
	box(r.grow(2),DARK,edge,3)
	draw_texture_rect_region(PORTRAITS,r,sample)

func rosette(p: Vector2, radius: float, edge: Color) -> void:
	for i in 8:
		var direction := Vector2.from_angle(TAU*i/8.0)
		var tip := p + direction*radius*(1.0 if i%2==0 else .77)
		var flank := direction.orthogonal()*radius*.15
		draw_colored_polygon(PackedVector2Array([p+flank,tip,p-flank]),edge)
	diamond(p,radius*.42,DARK)
	diamond(p,radius*.21,edge)

func ornament(p: Vector2, half: float, color: Color) -> void:
	rule_line(p.x-half,p.y,half-9,color)
	rule_line(p.x+9,p.y,half-9,color)
	diamond(p,4,color)
	for side in [-1,1]:
		diamond(p+Vector2(side*(half+1),0),2,color)

func gilded(r: Rect2, bright := false) -> void:
	var rim := Color("#d39956") if bright else Color("#976d42")
	box(Rect2(r.position+Vector2(0,5),r.size),Color(0.01,.02,.03,.66),Color.TRANSPARENT,12)
	box(r,Color("#09151b"),rim,12)
	box(r.grow(-4),PANE,Color("#554633"),9)
	rule_line(r.position.x+17,r.position.y+1,r.size.x-34,Color("#f1bc70"))
	for x in [r.position.x+9,r.end.x-9]:
		for y in [r.position.y+9,r.end.y-9]:
			diamond(Vector2(x,y),3,rim)

func mouse_hit(at: Vector2) -> Dictionary:
	for i in range(hot.size() - 1, -1, -1):
		if hot[i].rect.has_point(at):
			return hot[i]
	return {}

func frame_corner(p: Vector2, dir: Vector2, color: Color) -> void:
	draw_line(p, p + Vector2(dir.x * 13, 0), color, 1, true)
	draw_line(p, p + Vector2(0, dir.y * 13), color, 1, true)
