extends SceneTree

## Headless coverage for the run structure (scripts/core/run_director.gd) and its wiring into
## the real scene: the wave clock, the piece budget, the rain hand-off and the win/lose
## transitions.
##
## The director owns no nodes, so most of this drives it with a fake clock; the last block
## boots the real scene and checks that the rain it asks for actually reaches the fluid grid
## and the conservation ledger, and that the HUD readout follows.

const DT: float = 1.0 / 30.0

var checks: int = 0
var failures: int = 0

func _initialize() -> void:
	_run()

func _ok(condition: bool, label: String, detail: String = "") -> void:
	checks += 1
	var line: String = ("PASS " if condition else "FAIL ") + label
	if not detail.is_empty():
		line += "  " + detail
	print(line)
	if not condition:
		failures += 1

func _run() -> void:
	_ok(RunDirector.PIECE_BUDGET.size() == RunDirector.WAVE_COUNT,
		"every wave has a piece budget", "%d budgets" % RunDirector.PIECE_BUDGET.size())
	_ok(RunDirector.RAIN_L_PER_SEC.size() == RunDirector.WAVE_COUNT,
		"every wave has a rain rate", "%d rates" % RunDirector.RAIN_L_PER_SEC.size())

	# --- a wave starts with its budget and rate ---------------------------------------
	var d: RunDirector = RunDirector.new()
	_ok(d.state == RunDirector.State.READY, "a new run waits to be started")
	_ok(not d.use_piece(), "nothing can be placed before the run starts")
	d.start()
	_ok(d.state == RunDirector.State.PLAYING and d.wave == 1, "starting enters wave 1",
		"state %d wave %d" % [d.state, d.wave])
	_ok(d.pieces_left == RunDirector.PIECE_BUDGET[0], "wave 1 gets its piece budget",
		"%d pieces" % d.pieces_left)
	_ok(is_equal_approx(d.rain_rate(), RunDirector.RAIN_L_PER_SEC[0]),
		"wave 1 rains at its own rate", "%.2f L/s" % d.rain_rate())

	# --- the budget is finite and enforced ---------------------------------------------
	var used: int = 0
	while d.use_piece():
		used += 1
	_ok(used == RunDirector.PIECE_BUDGET[0] and d.pieces_left == 0,
		"the budget runs out exactly", "%d pieces" % used)
	_ok(not d.use_piece(), "a spent budget refuses another piece")

	# --- rain accrues at the wave rate and is handed over once --------------------------
	var rain_run: RunDirector = RunDirector.new()
	rain_run.start()
	rain_run.tick(10.0)
	var rain: float = rain_run.take_rain()
	var expected: float = RunDirector.RAIN_L_PER_SEC[0] * 10.0
	_ok(absf(rain - expected) < 0.01, "rain follows the wave rate",
		"%.2f L over 10 s (expected %.2f)" % [rain, expected])
	_ok(rain_run.take_rain() == 0.0, "rain is only handed over once")

	# --- clearing a wave pays a bonus and opens a break --------------------------------
	var bonus: Array = [0]
	rain_run.wave_cleared.connect(func(_wave: int, paid: int) -> void: bonus[0] = paid)
	rain_run.tick(RunDirector.WAVE_SECONDS)
	_ok(rain_run.state == RunDirector.State.BREAK, "a cleared wave opens the break")
	_ok(bonus[0] == RunDirector.WAVE_BONUS, "the wave bonus is paid", "+%d" % bonus[0])
	_ok(rain_run.take_rain() == 0.0, "rain stops while the break runs")
	rain_run.tick(RunDirector.BREAK_SECONDS)
	_ok(rain_run.state == RunDirector.State.PLAYING and rain_run.wave == 2,
		"the break leads into the next wave", "wave %d" % rain_run.wave)
	_ok(rain_run.pieces_left == RunDirector.PIECE_BUDGET[1], "the next wave brings its budget",
		"%d pieces" % rain_run.pieces_left)
	_ok(rain_run.rain_rate() > RunDirector.RAIN_L_PER_SEC[0], "later waves rain harder",
		"%.2f L/s" % rain_run.rain_rate())

	# --- five waves clear into a won run ------------------------------------------------
	var won_run: RunDirector = RunDirector.new()
	var won: Array = [null]
	won_run.run_finished.connect(func(finished_won: bool) -> void: won[0] = finished_won)
	won_run.start()
	for i in range(RunDirector.WAVE_COUNT):
		won_run.tick(RunDirector.WAVE_SECONDS)
		if i < RunDirector.WAVE_COUNT - 1:
			won_run.tick(RunDirector.BREAK_SECONDS)
	_ok(won_run.state == RunDirector.State.WON, "all five waves clear the run",
		"state %d after %d waves" % [won_run.state, won_run.waves_cleared])
	_ok(won[0] == true, "a cleared run reports a win")
	var frozen_pieces: int = won_run.pieces_left
	_ok(not won_run.use_piece() and won_run.pieces_left == frozen_pieces,
		"a won run takes no more pieces")

	# --- draining out ends the run immediately ------------------------------------------
	var lost_run: RunDirector = RunDirector.new()
	var lost: Array = [null]
	lost_run.run_finished.connect(func(finished_won: bool) -> void: lost[0] = finished_won)
	lost_run.start()
	var pieces_before: int = lost_run.pieces_left
	lost_run.lose()
	_ok(lost_run.state == RunDirector.State.LOST, "a drain overflow ends the run")
	_ok(lost[0] == false, "a lost run reports a loss")
	_ok(not lost_run.use_piece() and lost_run.pieces_left == pieces_before,
		"a lost run takes no more pieces")
	lost_run.tick(120.0)
	_ok(lost_run.state == RunDirector.State.LOST and lost_run.take_rain() == 0.0,
		"a lost run stays lost and stops raining")
	lost_run.lose()
	_ok(lost_run.state == RunDirector.State.LOST, "losing twice is harmless")

	# --- and the real scene wires it up ------------------------------------------------
	await _check_scene()
	await _check_scene_loss()

	print("--- %d checks, %d failures ---" % [checks, failures])
	quit(1 if failures > 0 else 0)

func _check_scene() -> void:
	await process_frame
	var main: GameManager = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	main.set_process(false)

	_ok(main.run != null and main.run.state == RunDirector.State.PLAYING,
		"the scene starts a run on boot")
	_ok(main.hud.wave_label.text.contains("WAVE 1"),
		"the HUD names the current wave", main.hud.wave_label.text)
	_ok(main.hud.pieces_label.text.contains(str(RunDirector.PIECE_BUDGET[0])),
		"the HUD counts the piece budget", main.hud.pieces_label.text)

	var sim: FluidSim = main.sim
	var before_added: float = sim.total_added_water
	main.sim_accum = 0.0
	main._process(DT)
	var added: float = sim.total_added_water - before_added
	_ok(added > 0.0, "a frame lets the wave's rain reach the field", "%.3f L" % added)

	# A drop costs one piece; the budget is what stops the sequence, not the queue.
	var pieces: int = main.run.pieces_left
	main.call("_apply_current_piece")
	_ok(main.run.pieces_left == pieces - 1, "a placement spends one piece",
		"%d -> %d" % [pieces, main.run.pieces_left])

	# The ledger must include the rain, or every wave would quietly create water. Step once
	# after the drop first: active_water_volume is only recomputed inside step(), so a drop
	# made since the last step legitimately shows up as a lag of exactly its own volume.
	main.sim_accum = 0.0
	main._process(DT)
	var expected: float = sim.total_added_water - sim.total_evaporated_water - sim.total_drained_water
	_ok(absf(expected - sim.active_water_volume) < 0.1,
		"rain is counted by the conservation ledger",
		"drift %.5f" % absf(expected - sim.active_water_volume))
	main.queue_free()
	await process_frame

func _check_scene_loss() -> void:
	await process_frame
	var main: GameManager = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	main.set_process(false)

	main.sim.total_spilled_water = GameManager.SPILL_THRESHOLD
	main.call("_process", DT)
	_ok(main.run.state == RunDirector.State.LOST, "crossing the drain threshold ends the run",
		"state %d" % main.run.state)
	_ok(main.hud.run_over_layer.visible, "the run-over overlay appears")
	_ok(main.hud.run_over_title.text.contains("LOST"), "the overlay says the run was lost",
		main.hud.run_over_title.text)

	# Restarting is gated on the run being over and resets the run, not the scene.
	main.call("_start_run")
	main.call("_process", DT)
	_ok(main.run.state == RunDirector.State.PLAYING and main.run.wave == 1,
		"a restart begins a fresh run")
	_ok(main.score == 0 and not main.hud.run_over_layer.visible,
		"a restart clears the score and the overlay")
	main.queue_free()
	await process_frame
