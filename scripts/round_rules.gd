class_name DuckRoundRules
extends RefCounted

const DUCKS_PER_ROUND := 10
const MAX_DUCKS_PER_WAVE := 2
const SHOTS_PER_WAVE := 3

var round_number := 1
var wave_number := 0
var ducks_scheduled := 0
var hits := 0
var escaped := 0
var resolved := 0
var shots_left := SHOTS_PER_WAVE
var shots_fired := 0
var shots_missed := 0
var consecutive_misses := 0

func reset_run() -> void:
	round_number = 1
	_reset_round()

func begin_round(number: int = round_number) -> void:
	round_number = maxi(1, number)
	_reset_round()

func _reset_round() -> void:
	wave_number = 0
	ducks_scheduled = 0
	hits = 0
	escaped = 0
	resolved = 0
	shots_left = SHOTS_PER_WAVE
	shots_fired = 0
	shots_missed = 0
	consecutive_misses = 0

func begin_wave(duck_count: int) -> void:
	assert(duck_count >= 1 and duck_count <= MAX_DUCKS_PER_WAVE and ducks_scheduled + duck_count <= DUCKS_PER_ROUND)
	wave_number += 1
	ducks_scheduled += duck_count
	shots_left = SHOTS_PER_WAVE

func required_hits() -> int:
	return mini(10, 6 + int((round_number - 1) / 2))

func speed_multiplier() -> float:
	return minf(2.0, 1.0 + (round_number - 1) * 0.10)

func flight_seconds() -> float:
	return maxf(3.8, 8.0 - (round_number - 1) * 0.35)

func duck_value(variant: int) -> int:
	return [500, 700, 900][clampi(variant, 0, 2)] + (round_number - 1) * 50

func fire(landed: bool, variant: int = 0) -> int:
	if shots_left <= 0:
		return 0
	shots_left -= 1
	shots_fired += 1
	if landed:
		hits += 1
		resolved += 1
		consecutive_misses = 0
		return duck_value(variant)
	shots_missed += 1
	consecutive_misses += 1
	return 0

func escape_duck() -> void:
	escaped += 1
	resolved += 1

func wave_complete() -> bool:
	return ducks_scheduled > 0 and resolved >= ducks_scheduled

func round_complete() -> bool:
	return resolved >= DUCKS_PER_ROUND

func round_passed() -> bool:
	return hits >= required_hits()

func round_bonus() -> int:
	if not round_passed():
		return 0
	var bonus := hits * 100 + round_number * 250
	if hits == DUCKS_PER_ROUND:
		bonus += 1000
	return bonus
