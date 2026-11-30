extends SceneTree

## Frame-budget bench: the run loop under a full prop budget, at both stream layouts.
##
##     godot --path . --script res://tools/bench.gd
##
## It is deliberately not part of tools/check.sh: the numbers depend on the GPU and the window
## manager, so a gate that fails on a slower machine would be noise. What it does give is a
## reproducible measurement of the cap that run_director.gd budgets for, at the two aspect
## ratios the stream layout supports.
##
## The prop budget is 36 mascot-equivalents; a rubber duck is 0.4, so 90 ducks saturate it.
## Vsync is switched off, otherwise every number is 16.7 ms by construction.
##
## A p95 on its own says a frame was slow, not why. Each sample therefore also records how
## many fixed-timestep catch-up steps ran in that frame and how long both those steps and the
## water-mesh rebuild took, so a tail can be attributed instead of guessed at.

const WARMUP_FRAMES: int = 120
const SAMPLE_FRAMES: int = 600
const DUCK_UNITS: float = 0.4
const PROP_BUDGET: float = 36.0

var main: Node

func _initialize() -> void:
	_run()

func _percentile(sorted_values: Array, fraction: float) -> float:
	var index: int = clampi(int(round(float(sorted_values.size() - 1) * fraction)), 0, sorted_values.size() - 1)
	return float(sorted_values[index])

func _summary(values: Array) -> Dictionary:
	var sorted_values: Array = values.duplicate()
	sorted_values.sort()
	var total: float = 0.0
	for value in sorted_values:
		total += float(value)
	return {
		"mean": total / float(maxi(sorted_values.size(), 1)),
		"p50": _percentile(sorted_values, 0.5),
		"p95": _percentile(sorted_values, 0.95),
		"max": float(sorted_values[sorted_values.size() - 1]) if not sorted_values.is_empty() else 0.0,
	}

func _measure(label: String, size: Vector2i) -> void:
	var trace: bool = label == "landscape" and OS.get_environment("HH_BENCH_TRACE") == "1"
	DisplayServer.window_set_size(size)
	await process_frame
	for i in range(WARMUP_FRAMES):
		await process_frame

	var samples: Array = []
	var last: int = Time.get_ticks_usec()
	for i in range(SAMPLE_FRAMES):
		await process_frame
		var now: int = Time.get_ticks_usec()
		samples.append({
			"ms": float(now - last) / 1000.0,
			"steps": int(main.sim_steps_last_frame),
			"sim_ms": float(main.sim_ms_last_frame),
			"water_ms": float(main.water_ms_last_frame),
			"rebuilds": int(main.water_rebuilds_last_frame),
			"plate_ms": float(main.prop_manager.nameplate_ms_last_frame),
			"plate_tests": int(main.prop_manager.plate_tests_last_frame),
		})
		if trace and samples.size() <= 240:
			print("      trace %3d: %6.2f ms, %d step(s), sim %.2f, water %.2f, rebuild %d, plates %.2f"
				% [samples.size() - 1, samples[samples.size() - 1]["ms"],
					samples[samples.size() - 1]["steps"], samples[samples.size() - 1]["sim_ms"],
					samples[samples.size() - 1]["water_ms"], samples[samples.size() - 1]["rebuilds"],
					samples[samples.size() - 1]["plate_ms"]])
		last = now

	var frame_ms: Array = []
	var sim_ms: Array = []
	var water_ms: Array = []
	var by_steps: Dictionary = {}
	for sample in samples:
		frame_ms.append(sample["ms"])
		sim_ms.append(sample["sim_ms"])
		water_ms.append(sample["water_ms"])
		var steps: int = sample["steps"]
		if not by_steps.has(steps):
			by_steps[steps] = []
		by_steps[steps].append(sample)

	var frame: Dictionary = _summary(frame_ms)
	var steps_summary: Dictionary = _summary(sim_ms)
	print("%s %dx%d: mean %.2f ms (%.0f fps), median %.2f ms, 95th %.2f ms, worst %.2f ms"
		% [label, size.x, size.y, frame["mean"], 1000.0 / maxf(frame["mean"], 0.001),
			frame["p50"], frame["p95"], frame["max"]])
	print("    sim steps: mean %.2f ms, 95th %.2f ms, worst %.2f ms"
		% [steps_summary["mean"], steps_summary["p95"], steps_summary["max"]])
	var water_summary: Dictionary = _summary(water_ms)
	print("    water rebuild: mean %.2f ms, 95th %.2f ms, worst %.2f ms"
		% [water_summary["mean"], water_summary["p95"], water_summary["max"]])
	var rebuild_frames: int = 0
	for sample in samples:
		if int(sample["rebuilds"]) > 0:
			rebuild_frames += 1
	print("    water rebuilt on %d of %d frames" % [rebuild_frames, samples.size()])
	var plate_ms: Array = []
	for sample in samples:
		plate_ms.append(sample["plate_ms"])
	var plate_summary: Dictionary = _summary(plate_ms)
	var plate_tests: Array = []
	for sample in samples:
		plate_tests.append(sample["plate_tests"])
	var test_summary: Dictionary = _summary(plate_tests)
	print("    nameplates: mean %.2f ms, 95th %.2f ms, worst %.2f ms; %.0f rect tests mean, %.0f worst"
		% [plate_summary["mean"], plate_summary["p95"], plate_summary["max"],
			test_summary["mean"], test_summary["max"]])

	# The tail, attributed: average cost of the two suspects on the frames at or above p95.
	var threshold: float = frame["p95"]
	var tail_count: int = 0
	var tail_sim: float = 0.0
	var tail_water: float = 0.0
	for sample in samples:
		if sample["ms"] >= threshold:
			tail_count += 1
			tail_sim += sample["sim_ms"]
			tail_water += sample["water_ms"]
	print("    frames at/above 95th: %d, averaged %.2f ms sim + %.2f ms water rebuild"
		% [tail_count, tail_sim / maxf(float(tail_count), 1.0), tail_water / maxf(float(tail_count), 1.0)])

	var step_keys: Array = by_steps.keys()
	step_keys.sort()
	for steps in step_keys:
		var group: Array = by_steps[steps]
		var group_ms: Array = []
		var group_sim: Array = []
		var group_water: Array = []
		for sample in group:
			group_ms.append(sample["ms"])
			group_sim.append(sample["sim_ms"])
			group_water.append(sample["water_ms"])
		var summary: Dictionary = _summary(group_ms)
		var group_sim_summary: Dictionary = _summary(group_sim)
		var group_water_summary: Dictionary = _summary(group_water)
		print("    %d step%s: %d frames, median %.2f ms, 95th %.2f ms, worst %.2f ms"
			% [steps, "" if steps == 1 else "s", group.size(),
				summary["p50"], summary["p95"], summary["max"]])
		var group_rebuilds: int = 0
		for sample in group:
			group_rebuilds += int(sample["rebuilds"])
		print("        in those frames: sim mean %.2f ms, water mean %.2f ms, %d rebuild(s)"
			% [group_sim_summary["mean"], group_water_summary["mean"], group_rebuilds])

	samples.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["ms"]) > float(b["ms"]))
	print("    worst frames:")
	for i in range(mini(5, samples.size())):
		var s: Dictionary = samples[i]
		print("      %.2f ms: %d step(s), sim %.2f ms, water %.2f ms"
			% [s["ms"], s["steps"], s["sim_ms"], s["water_ms"]])

	print("    draw calls %d, primitives %d, objects %d, video memory %.1f MB"
		% [
			int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
			int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
			int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
			Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
		])

func _run() -> void:
	await process_frame
	print("renderer: %s, adapter: %s, %d threads"
		% [
			RenderingServer.get_video_adapter_name(),
			RenderingServer.get_current_rendering_method(),
			OS.get_processor_count(),
		])
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)

	main = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	await process_frame
	main.cursor_root.visible = false
	main.hud.visible = false
	main.set_waves_active(true)
	main._start_run(0) # pin the arena: the recorded numbers belong to the starter basin

	# Fill the budget rather than spawning past it: a refused spawn would measure the cap
	# instead of the load the cap is supposed to survive.
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = 99
	var ducks: int = int(PROP_BUDGET / DUCK_UNITS)
	var spawned: int = 0
	for i in range(ducks):
		var prop: FloatingProp = main.prop_manager.spawn_prop(FloatingProp.PropClass.RUBBER_DUCK,
			"Bench%02d" % i, "Rose", 10, Vector3(rng.randf_range(-7.0, 7.0), 2.0, rng.randf_range(-7.0, 7.0)))
		if prop:
			spawned += 1
	print("spawned %d of %d ducks (%.1f of %.0f budget units)"
		% [spawned, ducks, float(spawned) * DUCK_UNITS, PROP_BUDGET])

	await _measure("landscape", Vector2i(1920, 1080))
	await _measure("portrait", Vector2i(1080, 1920))
	quit(0)
