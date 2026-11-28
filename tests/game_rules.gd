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
	game._begin_round()
	check(game.rules.pair_number == 1 and game.ducks.size() == 2, "a pair contains two ducks")
	check(game.rules.shots_left == 3, "a pair starts with three shots")
	var duck: Dictionary = game.ducks[0]
	game._shoot(game._duck_hitbox(duck.position).position + Vector2(10, 10))
	check(game.score > 0 and game.rules.hits == 1 and game.rules.shots_left == 2, "duck hit consumes a shot and scores")
	game._shoot(Vector2.ZERO)
	check(game.rules.shots_left == 1 and game.rules.consecutive_misses == 1 and game.state == "playing", "three misses are not immediate game over")
	game._shoot(Vector2.ZERO)
	check(game.rules.shots_left == 0 and game.rules.consecutive_misses == 2, "third shot can be used as a miss")
	game._shoot(Vector2.ZERO)
	check(game.rules.shots_left == 0 and game.rules.consecutive_misses == 2, "empty pair cannot fire extra shots")
	game._tick_game(game.rules.flight_seconds() + 10.0)
	check(game.rules.resolved == 2 and game.pair_result_left == 0.0, "pair waits for the escape animation")
	game._tick_game(2.0)
	check(game.pair_result_left > 0.0 and game.ducks[1].status == "escaped", "pair ends after the duck leaves the screen")

	game._start_game()
	game._begin_round()
	game.rules.pair_number = 5
	game.rules.resolved = 8
	game.rules.hits = 8
	for target in game.ducks:
		target.position = Vector2(100.0 + 300.0 * game.rules.shots_fired, 120.0)
		game._shoot(target.position)
	game._tick_game(0.1)
	check(game.state == "playing" and game.ducks.all(func(target: Dictionary) -> bool: return target.status == "hit" and target.status_age > 0.0), "round waits while shot ducks fall")
	for step in range(120):
		if game.state != "playing":
			break
		game._tick_game(1.0 / 60.0)
	check(game.state == "round_clear", "round ends after shot ducks finish falling")

	game.rules.begin_round(1)
	for pair in range(5):
		game.rules.begin_pair()
		game.rules.fire(true, 0)
		game.rules.fire(true, 1)
		check(game.rules.pair_complete(), "pair %d resolves exactly two ducks" % (pair + 1))
	check(game.rules.pair_number == 5 and game.rules.round_complete(), "round contains exactly five two-duck pairs")
	check(game.rules.round_passed() == (game.rules.hits >= game.rules.required_hits()), "threshold controls round success")

	game.rules.reset_run()
	game.rules.begin_pair()
	for index in range(2):
		game.rules.fire(true, index % 3)
	game.rules.begin_pair()
	for index in range(3):
		game.rules.fire(false)
	check(game.rules.fire(true) == 0, "shots do not exceed the three-shot pair limit")
	game.rules.reset_run()
	for pair in range(5):
		game.rules.begin_pair()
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
