class_name RunDirector
extends RefCounted

## The run structure the prototype was missing: five waves of rising water.
##
## A wave hands the player a finite piece budget and starts rain falling at a fixed rate.
## The player's job is to keep the drain meter (water that has left the arena over the rim)
## under its threshold for the wave's duration: dig basins, build dams, freeze the flow and
## boil water off. A cleared wave pays a bonus and opens a short break; the run is won after
## the last wave and lost the moment the drain overflows.
##
## The rates are not invented. `.verify/rain_probe.gd` (a throwaway probe over the real
## starter map, 45 s per rate) measured how much water a *passive* arena spills:
##
##     rate 0.4 L/s -> 15.8 L     rate 0.8 L/s -> 31.5 L     rate 1.2 L/s -> 47.3 L
##     rate 0.6 L/s -> 23.7 L     rate 1.0 L/s -> 39.4 L     rate 1.6 L/s -> 63.1 L
##
## The 35 L drain threshold sits inside that band, so wave 1 (0.7 L/s, ~27 L spilled
## passively) rewards any competent response, while wave 5 (1.5 L/s) overflows a passive
## arena about 27 s in. The ramp between them assumes the player boils, freezes or digs;
## that assumption has NOT been play-tested by a human yet.
##
## The map rotation is held to the same test: tests/map_variety.gd rains a passive wave on
## every arena at wave 1's and wave 5's rate and requires the same split (27.6-28.4 L and
## 59.1-60.9 L on the three shipped maps), so a new layout cannot make an idle wave free or
## unwinnable.
##
## This class is deliberately pure: it owns no nodes and no fluid state, so tests can drive
## it with a fake clock (tests/run_loop_test.gd).

signal wave_started(wave: int, pieces: int, rain_per_second: float, seconds: float)
signal wave_cleared(wave: int, bonus: int)
signal run_finished(won: bool)

enum State { READY, PLAYING, BREAK, WON, LOST }

const WAVE_COUNT: int = 5
const WAVE_SECONDS: float = 45.0
const BREAK_SECONDS: float = 6.0
## Shrinking supply: the later waves ask more of the player with fewer pieces.
const PIECE_BUDGET: Array[int] = [16, 15, 14, 13, 12]
## See the measurement table above.
const RAIN_L_PER_SEC: Array[float] = [0.7, 0.9, 1.1, 1.3, 1.5]
const WAVE_BONUS: int = 400

var state: State = State.READY
var wave: int = 0
var time_left: float = 0.0
var pieces_left: int = 0
var waves_cleared: int = 0
## Litres that have fallen but not yet been handed to the fluid sim.
var rain_pending: float = 0.0

func start() -> void:
	if state != State.READY:
		return
	wave = 0
	_advance_wave()

func is_playing() -> bool:
	return state == State.PLAYING

func is_over() -> bool:
	return state == State.WON or state == State.LOST

## The rain rate for the current wave, in litres per second.
func rain_rate() -> float:
	return RAIN_L_PER_SEC[clampi(wave - 1, 0, RAIN_L_PER_SEC.size() - 1)]

func tick(delta: float) -> void:
	if delta <= 0.0 or is_over():
		return
	match state:
		State.PLAYING:
			rain_pending += rain_rate() * delta
			time_left -= delta
			if time_left <= 0.0:
				_clear_wave()
		State.BREAK:
			time_left -= delta
			if time_left <= 0.0:
				_advance_wave()

## Hands the caller the litres that have fallen since the last call, and clears the counter.
func take_rain() -> float:
	var volume: float = rain_pending
	rain_pending = 0.0
	return volume

## Consumes one piece from the wave's budget. False means the drop must be refused.
func use_piece() -> bool:
	if state != State.PLAYING or pieces_left <= 0:
		return false
	pieces_left -= 1
	return true

## The drain overflowed: the run is over, whatever the wave clock says.
func lose() -> void:
	if is_over():
		return
	state = State.LOST
	time_left = 0.0
	rain_pending = 0.0
	run_finished.emit(false)

func _advance_wave() -> void:
	wave += 1
	if wave > WAVE_COUNT:
		return
	state = State.PLAYING
	time_left = WAVE_SECONDS
	pieces_left = PIECE_BUDGET[clampi(wave - 1, 0, PIECE_BUDGET.size() - 1)]
	rain_pending = 0.0
	wave_started.emit(wave, pieces_left, rain_rate(), WAVE_SECONDS)

func _clear_wave() -> void:
	time_left = 0.0
	rain_pending = 0.0
	waves_cleared += 1
	var bonus: int = WAVE_BONUS * wave
	wave_cleared.emit(wave, bonus)
	if wave >= WAVE_COUNT:
		state = State.WON
		run_finished.emit(true)
	else:
		state = State.BREAK
		time_left = BREAK_SECONDS
