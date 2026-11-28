extends SceneTree

var game
var failed := false

func _initialize() -> void:
	call_deferred("_run")

func verify(value: bool, label: String) -> void:
	if not value:
		failed = true
		push_error("FAIL: " + label)
	else:
		print("PASS: " + label)

func wait_for(predicate: Callable, seconds: float = 3.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000)
	while Time.get_ticks_msec() < deadline:
		if predicate.call():
			return true
		await process_frame
	return false

func _run() -> void:
	game = load("res://scripts/main.gd").new()
	game.score_path = "res://.tools/test-state/bridge-scores.json"
	game.settings_path = "res://.tools/test-state/bridge-settings.cfg"
	root.add_child(game)
	game._show_calibration()
	verify(await wait_for(func() -> bool: return game.camera_texture != null), "camera preview reaches calibration menu")
	var initial_preview: ImageTexture = game.camera_texture
	await create_timer(0.2).timeout
	verify(game.camera_texture == initial_preview, "camera preview texture updates in place")
	for point in [Vector2(0.08, 0.12), Vector2(0.91, 0.08), Vector2(0.94, 0.88), Vector2(0.06, 0.93)]:
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = true
		click.position = game.PREVIEW.position + point * game.PREVIEW.size
		game._unhandled_input(click)
	verify(game.calibration_points.size() == 4, "four preview clicks record projector corners")
	game._save_calibration()
	verify(await wait_for(func() -> bool: return game.calibration_saved), "HTTP calibration save is acknowledged")

	game.input_mode = "Lightgun"
	game._show_menu()
	game.command_udp.put_packet(JSON.stringify({"type": "simulate", "x": 0.5, "y": 0.42}).to_utf8_buffer())
	verify(await wait_for(func() -> bool: return game.state == "intro"), "mock laser operates the Start Hunt button")
	verify(await wait_for(func() -> bool: return game.state == "playing"), "round begins")
	var before: int = int(game.score)
	verify(await wait_for(func() -> bool: return not game.ducks.is_empty() and game.ducks[0].status == "flying", 4.0), "duck launches after its delay")
	await create_timer(0.55).timeout
	var duck: Dictionary = game.ducks[0]
	var point: Vector2 = duck.position
	game.command_udp.put_packet(JSON.stringify({
		"type": "simulate", "x": point.x / 640.0, "y": point.y / 360.0
	}).to_utf8_buffer())
	verify(await wait_for(func() -> bool: return game.score > before), "mock camera pipeline hits a moving duck")
	verify(game.rules.hits == 1 and game.rules.shots_left == 2, "lightgun hit advances score and shot count")

	verify(not game.seen_shots.is_empty(), "completed lightgun shot was recorded")
	if game.seen_shots.is_empty():
		game.free()
		quit(1)
		return
	var last_id: String = game.seen_shots[-1]
	var sender := PacketPeerUDP.new()
	sender.set_dest_address("127.0.0.1", 4242)
	sender.put_packet(JSON.stringify({
		"type": "shot", "found": true, "x": point.x / 640.0, "y": point.y / 360.0,
		"id": last_id, "fired_at": Time.get_unix_time_from_system()
	}).to_utf8_buffer())
	await create_timer(0.05).timeout
	verify(game.score > before and game.rules.shots_left == 2, "duplicate shot result is ignored")
	sender.close()
	game.free()
	await process_frame
	quit(1 if failed else 0)
