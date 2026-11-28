extends SceneTree

var checks := 0
var failures := 0

func check(condition: bool, label: String) -> void:
	checks += 1
	if not condition:
		failures += 1
		push_error("FAIL: " + label)

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	DirAccess.make_dir_recursive_absolute("res://.tools/test-state")
	var game = load("res://scripts/main.gd").new()
	game.score_path = "res://.tools/test-state/highscores.json"
	game.settings_path = "res://.tools/test-state/settings.cfg"
	root.add_child(game)
	game.set_process(false)

	check(game.rules.required_hits() == 6, "first round requires six hits")
	check(game.rules.required_hits() == game.rules.required_hits(), "requirement remains stable within a round")
	game.rules.begin_round(3)
	check(game.rules.required_hits() == 7, "required hits rise with later rounds")
	game.rules.begin_round(20)
	check(game.rules.required_hits() == 10, "required hits cap at ten")
	check(is_equal_approx(game.rules.speed_multiplier(), 2.0), "duck speed caps at a playable limit")
	check(game.rules.flight_seconds() >= 3.8, "flight time never becomes too short")

	game._start_game()
	game.rng.seed = 12345
	var wave_sizes := {}
	var directions := {}
	var positions := {}
	var solo_sides := {}
	var delays := {}
	for wave in range(80):
		game._begin_round()
		var first: Dictionary = game.ducks[0]
		wave_sizes[game.ducks.size()] = true
		if game.ducks.size() == 1:
			solo_sides[first.position.x < 320.0] = true
		positions[first.position.x] = true
		delays[first.launch_left] = true
		check(first.status == "waiting" and first.launch_left >= 0.8 and first.launch_left <= 2.5 and first.position.y == 335.0 and first.velocity.y < 0.0, "wave waits before launching from the reeds")
		if game.ducks.size() == 2:
			var second: Dictionary = game.ducks[1]
			directions[Vector2(first.direction, second.direction)] = true
			check(second.status == "waiting" and second.launch_left > first.launch_left, "two ducks launch at staggered times")
	check(wave_sizes.size() == 2 and wave_sizes.has(1) and wave_sizes.has(2), "waves vary between one and two ducks")
	check(solo_sides.size() == 2, "single ducks can launch from either side")
	check(directions.size() == 4, "both ducks choose directions independently")
	check(positions.size() > 1 and delays.size() > 1, "launch positions and delays vary between waves")
	while game.ducks.size() != 2:
		game._begin_round()
	check(game.rules.wave_number == 1 and game.rules.shots_left == 3, "a wave starts with three shots")
	var waiting_position: Vector2 = game.ducks[0].position
	var waiting_flight: float = game.ducks[0].flight_left
	game._shoot(waiting_position)
	check(game.rules.shots_left == 3 and game.rules.hits == 0, "waiting ducks cannot be shot and do not consume ammunition")
	game._tick_game(float(game.ducks[0].launch_left) - 0.01)
	check(game.ducks.all(func(target: Dictionary) -> bool: return target.status == "waiting") and game.ducks[0].position == waiting_position and game.ducks[0].flight_left == waiting_flight, "waiting ducks do not move or use flight time")
	game.ducks[0].turn_left = 0.0
	var launch_y: float = game.ducks[0].position.y
	game._tick_game(0.1)
	check(game.ducks[0].status == "flying" and game.ducks[1].status == "waiting" and game.ducks[0].position.y < launch_y and game.ducks[0].position.y > 245.0 and game.ducks[0].velocity.y < 0.0, "first duck rises smoothly while the second waits")
	game.ducks[0].position = Vector2(200, 300)
	game._shoot(game.ducks[0].position)
	game._tick_game(0.01)
	check(game.ducks[0].status == "hit" and game.ducks[1].status == "waiting" and game.wave_result_left == 0.0, "shot duck keeps falling while the next duck waits to launch")
	var shots_after_hit: int = game.rules.shots_left
	game._shoot(game.ducks[1].position)
	check(game.rules.shots_left == shots_after_hit, "shots are preserved between staggered launches")
	game._tick_game(float(game.ducks[1].launch_left) + 0.01)
	check(game.ducks[1].status == "flying" and game.ducks[1].age < 0.02, "second duck starts its flight after its own delay")
	game.ducks[1].turn_left = 0.0
	for step in range(20):
		if game.ducks[1].position.y <= 245.0:
			break
		game._tick_game(0.1)
	check(game.ducks[1].position.y <= 245.0, "duck reaches the normal flight area before changing course")
	while true:
		game._begin_round()
		if game.ducks.size() == 2:
			break
	for target in game.ducks:
		target.launch_left = 0.0
	game._tick_game(0.01)
	var duck: Dictionary = game.ducks[0]
	var score_before: int = game.score
	game._shoot(game._duck_hitbox(duck.position).position + Vector2(10, 10))
	check(game.score > score_before and game.rules.hits == 1 and game.rules.shots_left == 2, "duck hit consumes a shot and scores")
	game._shoot(Vector2.ZERO)
	check(game.rules.shots_left == 1 and game.rules.consecutive_misses == 1 and game.state == "playing", "three misses are not immediate game over")
	game._shoot(Vector2.ZERO)
	check(game.rules.shots_left == 0 and game.rules.consecutive_misses == 2, "third shot can be used as a miss")
	game._shoot(Vector2.ZERO)
	check(game.rules.shots_left == 0 and game.rules.consecutive_misses == 2, "empty wave cannot fire extra shots")
	game._tick_game(game.rules.flight_seconds() + 10.0)
	check(game.rules.resolved == 2 and game.wave_result_left == 0.0, "wave waits for the escape animation")
	game._tick_game(2.0)
	check(game.wave_result_left > 0.0 and game.ducks[1].status == "escaped", "wave ends after the duck leaves the screen")

	game._start_game()
	game._begin_round()
	game.rules.ducks_scheduled = 9
	game.rules.resolved = 9
	game.rules.hits = 9
	game._spawn_wave()
	check(game.ducks.size() == 1 and game.rules.ducks_scheduled == 10, "last wave is capped to the remaining duck")
	game.ducks[0].launch_left = 0.0
	game._tick_game(0.01)
	for target in game.ducks:
		target.position = Vector2(100.0 + 300.0 * game.rules.shots_fired, 120.0)
		game._shoot(target.position)
	game._tick_game(0.1)
	check(game.state == "playing" and game.ducks.all(func(target: Dictionary) -> bool: return target.status == "hit" and target.status_age > 0.0), "round waits while shot ducks fall")
	for step in range(120):
		if game.ducks[0].position.y >= 360.0 or game.state != "playing":
			break
		game._tick_game(1.0 / 60.0)
	check(game.state == "playing" and game.ducks[0].status == "hit" and game.ducks[0].position.y >= 360.0, "shot duck falls behind the reeds until it leaves the screen")
	for step in range(120):
		if game.state != "playing":
			break
		game._tick_game(1.0 / 60.0)
	check(game.ducks[0].status == "retrieved" and game.ducks[0].position.y >= 396.0, "duck is removed only after its sprite leaves the screen")
	check(game.state == "round_clear", "round ends after shot ducks finish falling")

	game._start_game()
	game.rng.seed = 24680
	game._begin_round()
	for step in range(2000):
		if game.state != "playing":
			break
		game._tick_game(0.1)
	check(game.state == "gameover" and game.rules.resolved == 10 and game.rules.ducks_scheduled == 10, "a complete unattended round resolves exactly ten ducks")

	game.rules.begin_round(1)
	for count in [1, 2, 1, 2, 2, 1, 1]:
		game.rules.begin_wave(count)
		check(not game.rules.wave_complete(), "wave remains incomplete before its ducks resolve")
		for index in range(count):
			game.rules.fire(true, index)
		check(game.rules.wave_complete(), "wave completes when all scheduled ducks resolve")
	check(game.rules.ducks_scheduled == 10 and game.rules.round_complete(), "mixed waves contain exactly ten ducks per round")
	check(game.rules.round_passed() == (game.rules.hits >= game.rules.required_hits()), "threshold controls round success")

	game.rules.reset_run()
	game.rules.begin_wave(2)
	for index in range(2):
		game.rules.fire(true, index % 3)
	game.rules.begin_wave(2)
	for index in range(3):
		game.rules.fire(false)
	check(game.rules.fire(true) == 0, "shots do not exceed the three-shot wave limit")
	game.rules.reset_run()
	for wave in range(5):
		game.rules.begin_wave(2)
		game.rules.fire(true, 0)
		game.rules.fire(true, 1)
	check(game.rules.round_bonus() >= 1000, "perfect round receives a bonus")

	game.score = 1234
	game.highscores.clear()
	game.saved_run = false
	game._end_game()
	game.name_edit.text = "duck!"
	game._save_score()
	game.highscores.clear()
	game._load_scores()
	var rows: Array = game.highscores.get(game._score_key(), [])
	check(rows.size() == 1 and rows[0].name == "DUCK" and rows[0].score == 1234, "scores survive reload")
	game.input_mode = "Lightgun"
	game._save_settings()
	game.input_mode = "Mouse"
	game._load_settings()
	check(game.input_mode == "Lightgun", "input setting survives reload")

	print("Game rules: %d checks, %d failures" % [checks, failures])
	await process_frame
	game.free()
	await process_frame
	quit(1 if failures else 0)
