extends Node2D

const RoundRules := preload("res://scripts/round_rules.gd")
const SIZE := Vector2(640, 360)
const PREVIEW := Rect2(18, 74, 320, 240)
const BRIDGE_TIMEOUT := 3.0
const PAIR_RESULT_HOLD := 1.25
const INTRO_SECONDS := 1.4
const ROUND_CLEAR_SECONDS := 2.4
const FLYING_COLORS := [
	{"body": "8dbf4a", "wing": "dbe78a", "head": "286c4b"},
	{"body": "7aa8cf", "wing": "d9eef3", "head": "315d79"},
	{"body": "d3a15a", "wing": "f4d88a", "head": "77452b"},
]

var score_path := "user://highscores.json"
var settings_path := "user://settings.cfg"
var input_mode := "Mouse"
var state := "menu"
var paused_state := ""
var score := 0
var high_round := 1
var rules := RoundRules.new()
var ducks: Array[Dictionary] = []
var shots: Array[Dictionary] = []
var rng := RandomNumberGenerator.new()
var elapsed := 0.0
var state_left := 0.0
var pair_result_left := 0.0
var last_round_bonus := 0
var saved_run := false
var message := ""
var message_left := 0.0
var muzzle_flash := 0.0
var mascot_happy := false
var mascot_left := 0.0

var ui: Control
var buttons: Array[Dictionary] = []
var font: Font
var highscores: Dictionary = {}
var name_edit: LineEdit
var audio_players: Dictionary = {}
var udp := PacketPeerUDP.new()
var command_udp := PacketPeerUDP.new()
var camera_request := HTTPRequest.new()
var config_request := HTTPRequest.new()
var camera_texture: ImageTexture
var preview_timer := 0.0
var preview_busy := false
var preview_error := "Start the camera bridge to see a preview."
var calibration_points: Array[Vector2] = []
var saved_points: Array[Vector2] = []
var calibration_saved := false
var calibration_post_pending := false
var detector_load_pending := false
var bridge_status := "Camera bridge offline"
var bridge_last_seen := -100.0
var bridge_connected := false
var bridge_disconnect_dialog: AcceptDialog
var quit_dialog: ConfirmationDialog
var detector_settings: Dictionary = {"min_red": 210, "min_red_excess": 55}
var detector_settings_pending := false
var show_detection_preview := false
var camera_exposure_us := 5000
var camera_exposure_pending := false
var seen_shots: Array[String] = []
var seen_triggers: Array[String] = []
var current_shot_id := ""
var black_screen_active := false
var black_screen_duration := 0.03
var black_screen_elapsed := 0.0
var combat_started_at := 0.0

func _ready() -> void:
	Engine.max_fps = 60
	font = ThemeDB.fallback_font
	rng.randomize()
	ui = Control.new()
	ui.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ui.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(ui)
	bridge_disconnect_dialog = AcceptDialog.new()
	bridge_disconnect_dialog.title = "Bridge disconnected"
	bridge_disconnect_dialog.dialog_text = "Connection to the camera bridge was lost. Check that the bridge is running."
	add_child(bridge_disconnect_dialog)
	quit_dialog = ConfirmationDialog.new()
	quit_dialog.title = "Quit Wetland Hunt?"
	quit_dialog.dialog_text = "Are you sure you want to quit?"
	quit_dialog.ok_button_text = "QUIT"
	quit_dialog.cancel_button_text = "CANCEL"
	quit_dialog.confirmed.connect(func() -> void: get_tree().quit())
	add_child(quit_dialog)
	add_child(camera_request)
	add_child(config_request)
	camera_request.timeout = 1.0
	config_request.timeout = 2.0
	camera_request.request_completed.connect(_camera_received)
	config_request.request_completed.connect(_config_received)
	var result := udp.bind(4242, "127.0.0.1")
	if result != OK:
		bridge_status = "Input port 4242 unavailable"
	command_udp.set_dest_address("127.0.0.1", 4243)
	_load_settings()
	_load_scores()
	_load_audio()
	_show_menu()

func _load_audio() -> void:
	if DisplayServer.get_name() == "headless":
		return
	var sound_files := {
		"shot": "shot.wav",
		"reload": "reload.wav",
		"duck": "duck.wav",
		"hit": "death1.wav",
	}
	for sound in sound_files:
		var player := AudioStreamPlayer.new()
		var path: String = "res://assets/audio/" + str(sound_files[sound])
		if not ResourceLoader.exists(path):
			push_error("Missing audio resource: " + path)
			player.free()
			continue
		var stream := load(path)
		if not stream is AudioStream:
			push_error("Invalid audio resource: " + path)
			player.free()
			continue
		player.stream = stream
		player.volume_db = -10.0
		add_child(player)
		audio_players[sound] = player

func _exit_tree() -> void:
	for player in audio_players.values():
		if is_instance_valid(player):
			player.stop()
			player.stream = null
	udp.close()
	command_udp.close()

func _load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(settings_path) == OK:
		input_mode = str(cfg.get_value("game", "input", "Mouse"))
		if input_mode not in ["Mouse", "Lightgun"]:
			input_mode = "Mouse"

func _save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("game", "input", input_mode)
	if cfg.save(settings_path) != OK:
		_notice("Could not save settings")

func _load_scores() -> void:
	if not FileAccess.file_exists(score_path):
		return
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(score_path))
	if not parsed is Dictionary:
		return
	for key in parsed:
		var valid: Array = []
		if parsed[key] is Array:
			for entry in parsed[key]:
				if entry is Dictionary and entry.get("name") is String:
					var raw_score: Variant = entry.get("score")
					if raw_score is int or raw_score is float:
						valid.append({"name": _clean_name(entry.name), "score": maxi(0, int(raw_score))})
		valid.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.score > b.score)
		highscores[str(key)] = valid.slice(0, 10)

func _clean_name(value: String) -> String:
	var cleaned := ""
	for character in value.to_upper():
		if character in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789":
			cleaned += character
		if cleaned.length() == 8:
			break
	return cleaned if not cleaned.is_empty() else "AAA"

func _score_key() -> String:
	return input_mode

func _save_score() -> void:
	if saved_run:
		return
	var key := _score_key()
	var rows: Array = highscores.get(key, []).duplicate(true)
	rows.append({"name": _clean_name(name_edit.text), "score": score})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.score > b.score)
	highscores[key] = rows.slice(0, 10)
	var file := FileAccess.open(score_path + ".tmp", FileAccess.WRITE)
	if file == null:
		_notice("Could not save highscore")
		return
	file.store_string(JSON.stringify(highscores, "\t"))
	file.close()
	if DirAccess.rename_absolute(ProjectSettings.globalize_path(score_path + ".tmp"), ProjectSettings.globalize_path(score_path)) != OK:
		_notice("Could not save highscore")
		return
	saved_run = true
	_show_scores()

func _clear_ui() -> void:
	for child in ui.get_children():
		ui.remove_child(child)
		child.queue_free()
	buttons.clear()

func _button(text_value: String, rect: Rect2, action: Callable) -> Button:
	var button := Button.new()
	button.text = text_value
	button.position = rect.position
	button.size = rect.size
	button.add_theme_font_size_override("font_size", 12)
	button.add_theme_color_override("font_color", Color("f9f3d0"))
	button.add_theme_color_override("font_hover_color", Color.WHITE)
	for appearance in ["normal", "hover", "pressed", "focus"]:
		var style := StyleBoxFlat.new()
		style.bg_color = Color("315f4d") if appearance != "hover" else Color("477b61")
		style.border_color = Color("e2d98e")
		style.set_border_width_all(2)
		style.set_corner_radius_all(2)
		button.add_theme_stylebox_override(appearance, style)
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.pressed.connect(action)
	ui.add_child(button)
	buttons.append({"node": button, "action": action})
	return button

func _text(value: String, position: Vector2, size: int = 12, color: Color = Color("f9f3d0")) -> void:
	draw_string(font, position, value, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)

func _center(value: String, y: float, size: int = 18, color: Color = Color("f9f3d0")) -> void:
	_text(value, Vector2((SIZE.x - font.get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x) / 2.0, y), size, color)

func _notice(value: String, seconds: float = 2.0) -> void:
	message = value
	message_left = seconds

func _show_menu() -> void:
	state = "menu"
	ducks.clear()
	_clear_ui()
	_button("START HUNT", Rect2(222, 133, 196, 32), _start_game)
	_button("INPUT: " + input_mode, Rect2(222, 174, 196, 28), func() -> void:
		input_mode = "Lightgun" if input_mode == "Mouse" else "Mouse"
		_save_settings()
		_show_menu())
	_button("CALIBRATION", Rect2(122, 232, 124, 28), _show_calibration)
	_button("HIGHSCORES", Rect2(258, 232, 124, 28), _show_scores)
	_button("QUIT", Rect2(394, 232, 124, 28), func() -> void: quit_dialog.popup_centered())

func _start_game() -> void:
	_clear_ui()
	score = 0
	high_round = 1
	saved_run = false
	rules.reset_run()
	ducks.clear()
	shots.clear()
	seen_shots.clear()
	seen_triggers.clear()
	combat_started_at = Time.get_unix_time_from_system()
	state = "intro"
	state_left = INTRO_SECONDS
	mascot_happy = true
	mascot_left = INTRO_SECONDS
	_sound("duck")

func _begin_round() -> void:
	rules.begin_round(high_round)
	ducks.clear()
	shots.clear()
	state = "playing"
	pair_result_left = 0.0
	_spawn_pair()

func _spawn_pair() -> void:
	ducks.clear()
	rules.begin_pair()
	pair_result_left = 0.0
	combat_started_at = Time.get_unix_time_from_system()
	for index in range(RoundRules.DUCKS_PER_PAIR):
		var variant := rng.randi_range(0, 2)
		var direction := -1.0 if index == 0 else 1.0
		var position := Vector2(160.0 + index * 320.0, 282.0)
		var speed := 78.0 * rules.speed_multiplier()
		ducks.append({
			"id": rules.pair_number * 2 + index,
			"variant": variant,
			"position": position,
			"velocity": Vector2(direction * speed, rng.randf_range(-105.0, -75.0)),
			"phase": rng.randf_range(0.0, TAU),
			"age": 0.0,
			"flight_left": rules.flight_seconds() + rng.randf_range(-0.4, 0.4),
			"direction": direction,
			"turn_left": rng.randf_range(0.6, 1.5),
			"status": "flying",
		})

func _end_pair() -> void:
	if state != "playing" or pair_result_left > 0.0:
		return
	pair_result_left = PAIR_RESULT_HOLD
	mascot_happy = rules.hits > rules.escaped
	mascot_left = PAIR_RESULT_HOLD
	if rules.round_complete():
		last_round_bonus = rules.round_bonus()
		score += last_round_bonus
		state = "round_clear" if rules.round_passed() else "gameover"
		state_left = ROUND_CLEAR_SECONDS if state == "round_clear" else 0.0
		if state == "gameover":
			_end_game()

func _next_pair() -> void:
	if state != "playing":
		return
	_spawn_pair()

func _end_game() -> void:
	state = "gameover"
	_clear_ui()
	name_edit = LineEdit.new()
	name_edit.position = Vector2(254, 169)
	name_edit.size = Vector2(132, 26)
	name_edit.max_length = 8
	name_edit.placeholder_text = "Your initials"
	name_edit.add_theme_font_size_override("font_size", 14)
	ui.add_child(name_edit)
	for index in range(26):
		var letter := String.chr(65 + index)
		_button(letter, Rect2(168 + (index % 13) * 24, 207 + (index / 13) * 25, 22, 23), func() -> void:
			if name_edit.text.length() < 8:
				name_edit.text += letter)
	_button("DELETE", Rect2(206, 266, 100, 26), func() -> void:
		name_edit.text = name_edit.text.left(maxi(0, name_edit.text.length() - 1)))
	_button("SAVE SCORE", Rect2(316, 266, 118, 26), _save_score)
	_button("PLAY AGAIN", Rect2(206, 307, 100, 27), _start_game)
	_button("MENU", Rect2(316, 307, 118, 27), _show_menu)

func _show_scores() -> void:
	state = "scores"
	_clear_ui()
	_button("BACK", Rect2(260, 308, 120, 28), _show_menu)

func _pause() -> void:
	if state not in ["playing", "intro", "round_clear"]:
		return
	paused_state = state
	state = "paused"
	_clear_ui()
	_button("RESUME", Rect2(232, 160, 176, 32), _resume_game)
	_button("MAIN MENU", Rect2(232, 204, 176, 32), _show_menu)

func _resume_game() -> void:
	_clear_ui()
	state = paused_state

func _show_calibration() -> void:
	state = "calibration"
	_clear_ui()
	calibration_points.clear()
	calibration_saved = false
	preview_timer = 0.0
	show_detection_preview = false
	detector_settings_pending = false
	config_request.request("http://127.0.0.1:4244/calibration")
	_button("RESET", Rect2(360, 109, 92, 23), func() -> void:
		calibration_points.clear()
		calibration_saved = false)
	_button("SAVE", Rect2(463, 109, 92, 23), _save_calibration)
	_button("-", Rect2(500, 166, 28, 20), func() -> void:
		detector_settings["min_red"] = maxi(0, int(detector_settings.get("min_red", 210)) - 10)
		_save_detector_settings())
	_button("+", Rect2(534, 166, 28, 20), func() -> void:
		detector_settings["min_red"] = mini(255, int(detector_settings.get("min_red", 210)) + 10)
		_save_detector_settings())
	_button("-", Rect2(500, 192, 28, 20), func() -> void:
		detector_settings["min_red_excess"] = maxi(0, int(detector_settings.get("min_red_excess", 55)) - 5)
		_save_detector_settings())
	_button("+", Rect2(534, 192, 28, 20), func() -> void:
		detector_settings["min_red_excess"] = mini(255, int(detector_settings.get("min_red_excess", 55)) + 5)
		_save_detector_settings())
	_button("DETECTION PREVIEW", Rect2(360, 224, 202, 23), func() -> void:
		show_detection_preview = not show_detection_preview)
	_button("-", Rect2(500, 260, 28, 20), func() -> void:
		camera_exposure_us = maxi(100, camera_exposure_us - 1000)
		_save_camera_exposure())
	_button("+", Rect2(534, 260, 28, 20), func() -> void:
		camera_exposure_us = mini(100000, camera_exposure_us + 1000)
		_save_camera_exposure())
	_button("BACK", Rect2(360, 306, 202, 26), _show_menu)

func _save_detector_settings() -> void:
	detector_settings_pending = config_request.request(
		"http://127.0.0.1:4244/detector/settings",
		PackedStringArray(["Content-Type: application/json"]),
		HTTPClient.METHOD_POST,
		JSON.stringify(detector_settings)
	) == OK

func _save_camera_exposure() -> void:
	camera_exposure_pending = config_request.request(
		"http://127.0.0.1:4244/camera/exposure",
		PackedStringArray(["Content-Type: application/json"]),
		HTTPClient.METHOD_POST,
		JSON.stringify({"exposure_us": camera_exposure_us})
	) == OK

func _save_calibration() -> void:
	if calibration_points.size() != 4:
		_notice("Select all four corners first")
		return
	var points: Array = []
	for point in calibration_points:
		points.append([point.x, point.y])
	calibration_post_pending = config_request.request(
		"http://127.0.0.1:4244/calibration",
		PackedStringArray(["Content-Type: application/json"]),
		HTTPClient.METHOD_POST,
		JSON.stringify({"corners": points})
	) == OK
	if not calibration_post_pending:
		_notice("Camera bridge unavailable")

func _config_received(_result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	var parsed: Variant = null
	if not body.is_empty():
		parsed = JSON.parse_string(body.get_string_from_utf8())
	var had_error := code != 200 or not parsed is Dictionary
	if had_error:
		var detail := "Camera bridge unavailable"
		if parsed is Dictionary:
			detail = str(parsed.get("error", detail))
		if camera_exposure_pending:
			_notice("Exposure control not supported: " + detail)
		elif detector_settings_pending or calibration_post_pending:
			_notice(detail)
		detector_settings_pending = false
		calibration_post_pending = false
		camera_exposure_pending = false
		detector_load_pending = false
		return
	if parsed.has("detector"):
		detector_settings = parsed.detector
		detector_settings_pending = false
		detector_load_pending = false
		return
	if parsed.has("exposure_us"):
		camera_exposure_us = int(parsed.exposure_us)
		camera_exposure_pending = false
		return
	if parsed.has("corners"):
		saved_points.clear()
		var values: Variant = parsed.get("corners", [])
		if values is Array:
			for point in values:
				if point is Array and point.size() == 2:
					saved_points.append(Vector2(float(point[0]), float(point[1])))
		if calibration_post_pending:
			calibration_post_pending = false
			calibration_saved = true
			_notice("Calibration saved")
		elif state == "calibration" and not detector_load_pending:
			detector_load_pending = config_request.request("http://127.0.0.1:4244/detector/settings") == OK

func _camera_received(_result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	preview_busy = false
	if code != 200:
		preview_error = "No camera preview. Check the bridge."
		return
	var image := Image.new()
	if image.load_jpg_from_buffer(body) != OK:
		preview_error = "Camera returned an invalid image."
		return
	if camera_texture and camera_texture.get_width() == image.get_width() and camera_texture.get_height() == image.get_height():
		camera_texture.update(image)
	else:
		camera_texture = ImageTexture.create_from_image(image)
	preview_error = ""

func _process(delta: float) -> void:
	_poll_input()
	var now := Time.get_ticks_msec() / 1000.0
	_check_bridge_connection(now)
	Input.mouse_mode = Input.MOUSE_MODE_HIDDEN if state == "playing" and input_mode == "Lightgun" else Input.MOUSE_MODE_VISIBLE
	message_left = maxf(0.0, message_left - delta)
	muzzle_flash = maxf(0.0, muzzle_flash - delta)
	mascot_left = maxf(0.0, mascot_left - delta)
	for shot in shots:
		shot.ttl -= delta
	shots = shots.filter(func(shot: Dictionary) -> bool: return shot.ttl > 0.0)
	if black_screen_active:
		black_screen_elapsed += delta
		if black_screen_elapsed >= black_screen_duration:
			_signal_black_screen_ready()
			black_screen_active = false
			black_screen_elapsed = 0.0
	match state:
		"intro":
			state_left -= delta
			if state_left <= 0.0:
				_begin_round()
		"playing":
			_tick_game(delta)
		"round_clear":
			state_left -= delta
			if state_left <= 0.0:
				high_round += 1
				_begin_round()
		"calibration":
			preview_timer -= delta
			if preview_timer <= 0.0 and not preview_busy:
				preview_timer = 0.15
				preview_busy = camera_request.request(
					"http://127.0.0.1:4244/calibration/preview.jpg"
					if show_detection_preview else "http://127.0.0.1:4244/frame.jpg"
				) == OK
	queue_redraw()

func _tick_game(delta: float) -> void:
	elapsed += delta
	if pair_result_left > 0.0:
		pair_result_left = maxf(0.0, pair_result_left - delta)
		if pair_result_left == 0.0:
			_next_pair()
		return
	for duck in ducks:
		duck.age += delta
		duck.position += duck.velocity * delta
		match duck.status:
			"flying":
				duck.flight_left -= delta
				duck.turn_left -= delta
				var position: Vector2 = duck.position
				if position.x < 30.0 or position.x > 610.0:
					duck.velocity.x *= -1.0
					duck.direction *= -1.0
					duck.position.x = clampf(position.x, 30.0, 610.0)
				if position.y < 72.0 or position.y > 245.0:
					duck.velocity.y *= -1.0
					duck.position.y = clampf(position.y, 72.0, 245.0)
				if duck.turn_left <= 0.0:
					duck.turn_left = rng.randf_range(0.7, 1.6)
					duck.velocity = Vector2(
						duck.direction * rng.randf_range(55.0, 105.0) * rules.speed_multiplier(),
						rng.randf_range(-110.0, 100.0) * rules.speed_multiplier()
					)
				if duck.flight_left <= 0.0 or (rules.shots_left == 0 and duck.age > 2.8):
					duck.status = "escaping"
					duck.velocity = Vector2(duck.direction * 80.0, -220.0)
					rules.escape_duck()
			"hit":
				duck.velocity.y += 420.0 * delta
				if duck.position.y >= 286.0:
					duck.status = "retrieved"
					duck.velocity = Vector2.ZERO
			"escaping":
				if duck.position.y < -24.0:
					duck.status = "escaped"
					duck.velocity = Vector2.ZERO
	if rules.pair_complete():
		_end_pair()

func _shoot(point: Vector2, found: bool = true) -> void:
	if state != "playing":
		if state not in ["calibration", "paused"] and found:
			_activate_button(point)
		return
	if rules.shots_left <= 0:
		_notice("No shots left for this pair")
		return
	_sound("shot")
	muzzle_flash = 0.07
	shots.append({"point": point, "ttl": 0.18})
	if not found:
		rules.fire(false)
		_notice("Miss: laser point not detected")
		return
	for index in range(ducks.size() - 1, -1, -1):
		var duck: Dictionary = ducks[index]
		if duck.status == "flying" and _duck_hitbox(duck.position).has_point(point):
			score += rules.fire(true, int(duck.variant))
			duck.status = "hit"
			duck.velocity = Vector2(float(duck.direction) * 18.0, -30.0)
			mascot_happy = true
			mascot_left = 0.8
			_sound("hit")
			_notice("HIT  +%d" % rules.duck_value(int(duck.variant)))
			return
	rules.fire(false)
	_notice("MISS")

func _duck_hitbox(position: Vector2) -> Rect2:
	return Rect2(position + Vector2(-23, -17), Vector2(46, 34))

func _activate_button(point: Vector2) -> void:
	for item in buttons.duplicate():
		var button: Button = item.node
		if is_instance_valid(button) and button.get_global_rect().has_point(point):
			item.action.call()
			return

func _sound(key: String) -> void:
	if audio_players.has(key):
		audio_players[key].play()

func _signal_black_screen_ready() -> void:
	if current_shot_id.is_empty():
		return
	var request := HTTPRequest.new()
	add_child(request)
	request.request(
		"http://127.0.0.1:4244/shot/black-screen",
		PackedStringArray(["Content-Type: application/json"]),
		HTTPClient.METHOD_POST,
		JSON.stringify({"id": current_shot_id})
	)
	request.request_completed.connect(func(_result: int, _code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
		request.queue_free())

func _check_bridge_connection(now: float) -> void:
	if now - bridge_last_seen <= BRIDGE_TIMEOUT:
		return
	bridge_status = "Camera bridge offline"
	if bridge_connected:
		bridge_connected = false
		bridge_disconnect_dialog.popup_centered()

func _bridge_status_received(status: String, now: float) -> void:
	bridge_last_seen = now
	bridge_status = status
	bridge_connected = true
	if bridge_disconnect_dialog.visible:
		bridge_disconnect_dialog.hide()

func _poll_input() -> void:
	while udp.get_available_packet_count() > 0:
		var data: Variant = JSON.parse_string(udp.get_packet().get_string_from_utf8())
		if not data is Dictionary:
			continue
		if data.get("type") == "status":
			_bridge_status_received(str(data.get("message", "Camera bridge connected")), Time.get_ticks_msec() / 1000.0)
		elif data.get("type") == "lightgun_trigger" and input_mode == "Lightgun" and state != "calibration":
			var trigger_id := str(data.get("id", ""))
			if trigger_id.is_empty() or trigger_id in seen_triggers:
				continue
			seen_triggers.append(trigger_id)
			if seen_triggers.size() > 128:
				seen_triggers.pop_front()
			if state == "playing" and float(data.get("fired_at", 0.0)) < combat_started_at:
				continue
			current_shot_id = trigger_id
			black_screen_active = true
			black_screen_elapsed = 0.0
		elif data.get("type") == "shot" and input_mode == "Lightgun" and state != "calibration":
			var identifier := str(data.get("id", ""))
			var age := Time.get_unix_time_from_system() - float(data.get("fired_at", 0.0))
			if identifier.is_empty() or identifier in seen_shots or age > 0.8 or age < -1.0:
				continue
			seen_shots.append(identifier)
			if seen_shots.size() > 128:
				seen_shots.pop_front()
			if state == "playing" and float(data.get("fired_at", 0.0)) < combat_started_at:
				continue
			var x := float(data.get("x", -1.0))
			var y := float(data.get("y", -1.0))
			var valid := bool(data.get("found", false)) and x >= 0.0 and x <= 1.0 and y >= 0.0 and y <= 1.0
			_shoot(Vector2(x, y) * SIZE, valid)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_ESCAPE:
			if state in ["playing", "intro", "round_clear"]:
				_pause()
			elif state == "paused":
				_resume_game()
			else:
				_show_menu()
		elif event.keycode == KEY_F11:
			var fullscreen := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED if fullscreen else DisplayServer.WINDOW_MODE_FULLSCREEN)
		elif event.keycode == KEY_F8:
			var position := get_global_mouse_position() / SIZE
			command_udp.put_packet(JSON.stringify({"type": "simulate", "x": position.x, "y": position.y}).to_utf8_buffer())
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		if state == "calibration" and PREVIEW.has_point(event.position):
			if calibration_points.size() < 4:
				calibration_points.append((event.position - PREVIEW.position) / PREVIEW.size)
			return
		if input_mode == "Mouse":
			_shoot(event.position)

func _draw() -> void:
	_draw_field()
	if state in ["playing", "paused", "round_clear", "gameover"]:
		for duck in ducks:
			if duck.status != "retrieved":
				_draw_duck(duck)
		_draw_mascot()
		_draw_hud()
	if state == "playing":
		for shot in shots:
			var point: Vector2 = shot.point
			draw_line(point - Vector2(5, 5), point + Vector2(5, 5), Color.WHITE, 2)
			draw_line(point + Vector2(-5, 5), point + Vector2(5, -5), Color.WHITE, 2)
		if input_mode == "Mouse":
			_draw_crosshair(get_global_mouse_position())
		if muzzle_flash > 0.0:
			draw_rect(Rect2(0, 336, 640, 24), Color(1.0, 0.95, 0.7, 0.18))
	if state == "calibration":
		_draw_calibration()
	elif state in ["menu", "scores", "paused", "intro", "round_clear", "gameover"]:
		_draw_overlay()
	if message_left > 0.0:
		draw_rect(Rect2(130, 52, 380, 24), Color(0.06, 0.08, 0.08, 0.9))
		_center(message, 69, 12, Color("fff0a6"))
	if black_screen_active:
		draw_rect(Rect2(Vector2.ZERO, SIZE), Color.BLACK)

func _draw_field() -> void:
	draw_rect(Rect2(Vector2.ZERO, SIZE), Color("72c5dd"))
	draw_circle(Vector2(545, 66), 24, Color("f7e58a"))
	draw_colored_polygon(PackedVector2Array([
		Vector2(0, 220), Vector2(88, 148), Vector2(158, 220), Vector2(238, 131),
		Vector2(334, 220), Vector2(430, 142), Vector2(520, 220), Vector2(640, 125), Vector2(640, 300), Vector2(0, 300),
	]), Color("8bc06f"))
	draw_rect(Rect2(0, 250, 640, 110), Color("4d8a4f"))
	for x in range(0, 640, 18):
		var height := 12.0 + float((x * 7) % 13)
		draw_line(Vector2(x, 285), Vector2(x + 4, 285 - height), Color("75ad5e"), 2)
	for x in range(20, 640, 74):
		draw_circle(Vector2(x, 276 + (x % 21)), 8, Color("346c42"))
		draw_line(Vector2(x, 276 + (x % 21)), Vector2(x + 5, 257 + (x % 11)), Color("4a8c47"), 3)

func _draw_duck(duck: Dictionary) -> void:
	var point: Vector2 = duck.position
	var direction := float(duck.direction)
	var colors: Dictionary = FLYING_COLORS[int(duck.variant)]
	draw_set_transform(point, 0.0, Vector2(direction, 1.0))
	var flap := sin(float(duck.phase) + float(duck.age) * 18.0)
	draw_circle(Vector2.ZERO, 15, Color(colors.body))
	draw_colored_polygon(PackedVector2Array([Vector2(-6, 4), Vector2(-31, 8 + flap * 9), Vector2(-8, -6)]), Color(colors.wing))
	draw_colored_polygon(PackedVector2Array([Vector2(7, 5), Vector2(31, 9 - flap * 9), Vector2(10, -7)]), Color(colors.wing))
	draw_circle(Vector2(18, -9), 10, Color(colors.head))
	draw_colored_polygon(PackedVector2Array([Vector2(25, -11), Vector2(41, -6), Vector2(25, -3)]), Color("e8b34e"))
	draw_circle(Vector2(21, -12), 2, Color.BLACK)
	draw_line(Vector2(-8, 13), Vector2(-14, 20), Color("553f2f"), 2)
	draw_line(Vector2(4, 14), Vector2(9, 21), Color("553f2f"), 2)
	draw_set_transform(Vector2.ZERO)

func _draw_mascot() -> void:
	var x := 548.0
	var y := 330.0
	draw_rect(Rect2(x - 22, y - 54, 44, 54), Color("a86d43"))
	draw_colored_polygon(PackedVector2Array([
		Vector2(x - 22, y - 35), Vector2(x - 43, y - 18), Vector2(x - 21, y - 12)
	]), Color("75472f"))
	draw_circle(Vector2(x, y - 66), 24, Color("b77a4a"))
	draw_colored_polygon(PackedVector2Array([
		Vector2(x - 23, y - 82), Vector2(x - 36, y - 55), Vector2(x - 17, y - 63)
	]), Color("68412e"))
	draw_colored_polygon(PackedVector2Array([
		Vector2(x + 23, y - 82), Vector2(x + 36, y - 55), Vector2(x + 17, y - 63)
	]), Color("68412e"))
	draw_circle(Vector2(x, y - 60), 18, Color("d89b66"))
	draw_circle(Vector2(x, y - 68), 5, Color("352820"))
	draw_circle(Vector2(x - 9, y - 74), 3, Color.BLACK)
	draw_circle(Vector2(x + 9, y - 74), 3, Color.BLACK)
	if mascot_happy and mascot_left > 0.0:
		draw_arc(Vector2(x, y - 55), 11, 0.25, PI - 0.25, 12, Color("4c3023"), 3)
	draw_line(Vector2(x - 16, y - 20), Vector2(x - 30, y), Color("68412e"), 9)
	draw_line(Vector2(x + 16, y - 20), Vector2(x + 30, y), Color("68412e"), 9)

func _draw_crosshair(point: Vector2) -> void:
	draw_circle(point, 9, Color.WHITE, false, 1.0)
	draw_line(point + Vector2(-15, 0), point + Vector2(-5, 0), Color.WHITE, 2)
	draw_line(point + Vector2(5, 0), point + Vector2(15, 0), Color.WHITE, 2)
	draw_line(point + Vector2(0, -15), point + Vector2(0, -5), Color.WHITE, 2)
	draw_line(point + Vector2(0, 5), point + Vector2(0, 15), Color.WHITE, 2)

func _draw_hud() -> void:
	draw_rect(Rect2(0, 0, 640, 48), Color("183b3a"))
	_text("SCORE  %06d" % score, Vector2(14, 20), 15)
	_text("ROUND  %02d" % rules.round_number, Vector2(205, 20), 15, Color("ffe58b"))
	_text("HIT  %02d / %02d" % [rules.hits, rules.required_hits()], Vector2(344, 20), 15)
	_text("SHOTS " + "* ".repeat(rules.shots_left), Vector2(510, 20), 15, Color("ffe58b"))
	_text("DUCKS  %02d / %02d" % [rules.resolved, RoundRules.DUCKS_PER_ROUND], Vector2(14, 43), 10)
	_text("PAIR  %d / %d" % [rules.pair_number, RoundRules.PAIRS_PER_ROUND], Vector2(525, 43), 10)
	_text("ESC pause   F11 fullscreen", Vector2(10, 352), 10, Color("d6e7bb"))

func _draw_overlay() -> void:
	draw_rect(Rect2(93, 39, 454, 292), Color(0.05, 0.15, 0.13, 0.94))
	match state:
		"menu":
			_center("WETLAND HUNT", 90, 34, Color("ffe58b"))
			_center("AN ORIGINAL DUCK SHOOTING GAME", 113, 12)
			_center(bridge_status, 282, 10, Color("b9d8be"))
		"intro":
			_center("ROUND %d" % high_round, 154, 30, Color("ffe58b"))
			_center("HIT %d DUCKS TO ADVANCE" % rules.required_hits(), 193, 16)
		"paused":
			_center("PAUSED", 119, 28)
		"round_clear":
			_center("ROUND %d CLEAR" % high_round, 112, 28, Color("ffe58b"))
			_center("HIT %d OF 10" % rules.hits, 150, 16)
			_center("BONUS  +%d" % last_round_bonus, 184, 18)
		"gameover":
			_center("RUN OVER", 91, 28, Color("ffe58b"))
			_center("SCORE  %d" % score, 123, 22)
			_center("You needed %d hits; you made %d." % [rules.required_hits(), rules.hits], 151, 13)
		"scores":
			_center("HIGHSCORES", 78, 25, Color("ffe58b"))
			_center(input_mode + " INPUT", 101, 11)
			var rows: Array = highscores.get(_score_key(), [])
			if rows.is_empty():
				_center("No scores yet. Take the field!", 183, 14)
			for index in range(rows.size()):
				_text("%2d.  %-8s" % [index + 1, rows[index].name], Vector2(190, 125 + index * 17), 12)
				_text(str(rows[index].score), Vector2(405, 125 + index * 17), 12, Color("ffe58b"))

func _draw_calibration() -> void:
	draw_rect(Rect2(Vector2.ZERO, SIZE), Color("192d32"))
	_center("CAMERA CALIBRATION", 31, 18)
	_text("CAMERA PREVIEW", Vector2(18, 64), 11)
	draw_rect(PREVIEW, Color("101719"))
	if camera_texture:
		draw_texture_rect(camera_texture, PREVIEW, false)
	else:
		_text(preview_error, Vector2(34, 190), 10)
	var points := calibration_points if not calibration_points.is_empty() else saved_points
	for index in range(points.size()):
		var position: Vector2 = PREVIEW.position + points[index] * PREVIEW.size
		draw_circle(position, 4, Color("67e5d0"))
		_text(str(index + 1), position + Vector2(6, -5), 11, Color("67e5d0"))
		if index > 0:
			draw_line(PREVIEW.position + points[index - 1] * PREVIEW.size, position, Color("67e5d0"))
	if points.size() == 4:
		draw_line(PREVIEW.position + points[3] * PREVIEW.size, PREVIEW.position + points[0] * PREVIEW.size, Color("67e5d0"))
	var center := PREVIEW.position + PREVIEW.size * 0.5
	draw_line(center + Vector2(-12, 0), center + Vector2(12, 0), Color("00ffff"))
	draw_line(center + Vector2(0, -12), center + Vector2(0, 12), Color("00ffff"))
	_text("1. SELECT PROJECTOR CORNERS TL, TR, BR, BL", Vector2(360, 72), 10)
	_text("Points: %d / 4" % calibration_points.size(), Vector2(360, 91), 11, Color("b9d8be"))
	_text("2. LASER DETECTION", Vector2(360, 158), 10)
	_text("Min red %d" % detector_settings.get("min_red", 210), Vector2(360, 179), 10)
	_text("Red excess %d" % detector_settings.get("min_red_excess", 55), Vector2(360, 205), 10)
	_text("ON" if show_detection_preview else "OFF", Vector2(574, 240), 10, Color("ffe58b"))
	_text("3. CAMERA EXPOSURE  %d us" % camera_exposure_us, Vector2(360, 274), 10)
	_text("SAVED" if calibration_saved else "Not saved", Vector2(360, 347), 10, Color("67e58d") if calibration_saved else Color("b9d8be"))
