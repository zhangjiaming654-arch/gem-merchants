extends Node2D

const Ink = preload("res://scripts/table_ink.gd")
signal landed(color: int, at: Vector2)
const FLIGHT_DURATION := 0.43

var _flights: Dictionary = {}
var _paused := false

func launch(color: int, origin: Vector2, destination: Vector2, delay: float) -> void:
	var chip := Ink.new()
	chip.position = origin
	chip.hide()
	chip.draw.connect(_draw_chip.bind(chip, color))
	add_child(chip)
	var flight := create_tween().bind_node(chip)
	_flights[chip] = flight
	if delay > 0:
		flight.tween_interval(delay)
	flight.tween_callback(chip.show)
	flight.tween_method(_move_chip.bind(chip, origin, destination), 0.0, 1.0, FLIGHT_DURATION)
	flight.tween_callback(_remove_chip.bind(chip,color,destination))
	if _paused:
		flight.pause()

func active_count() -> int:
	return _flights.size()

func set_paused(paused: bool) -> void:
	if paused == _paused:
		return
	_paused = paused
	for flight: Tween in _flights.values():
		if paused:
			flight.pause()
		else:
			flight.play()

func clear() -> void:
	for chip: Node2D in _flights:
		var flight: Tween = _flights[chip]
		flight.kill()
		chip.hide()
		chip.queue_free()
	_flights.clear()
	_paused = false

func _draw_chip(chip: Node2D, color: int) -> void:
	chip.draw_circle(Vector2(0, 6), 12, Color(0.02, 0.03, 0.026, 0.48), true, -1.0, true)
	chip.draw_circle(Vector2.ZERO, 19, Color("#372817"), true, -1.0, true)
	chip.draw_circle(Vector2.ZERO, 17.5, Ink.GEMS[color].darkened(.68), true, -1.0, true)
	chip.draw_arc(Vector2.ZERO,17.5,0,TAU,32,Ink.AMBER,1.6,true)
	chip.gem(Vector2.ZERO, 14, color)
	chip.diamond(Vector2(-7,-8),2.4,Color.WHITE)

func _move_chip(t: float, chip: Node2D, origin: Vector2, destination: Vector2) -> void:
	# Keep the rendered chip geometry intact and animate only its transform.
	var arc := sin(t * PI)
	var lift := clampf(origin.distance_to(destination) * 0.115, 36.0, 103.0)
	chip.position = origin.lerp(destination, smoothstep(0.0, 1.0, t)) - Vector2(0, lift * arc)
	chip.scale = Vector2.ONE * (0.72 + 0.48 * arc - .25 * smoothstep(.82,1,t))
	chip.rotation = signf(destination.x - origin.x) * 0.32 * arc
	chip.modulate = Color(1.0, 1.0, 1.0, 1.0 - 0.65 * smoothstep(0.84, 1.0, t))

func _remove_chip(chip: Node2D,color: int,destination: Vector2) -> void:
	landed.emit(color,destination)
	_flights.erase(chip)
	chip.queue_free()
