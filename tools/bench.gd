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

const WARMUP_FRAMES: int = 120
const SAMPLE_FRAMES: int = 600
const DUCK_UNITS: float = 0.4
const PROP_BUDGET: float = 36.0

func _initialize() -> void:
	_run()

func _percentile(sorted_values: Array, fraction: float) -> float:
	var index: int = clampi(int(round(float(sorted_values.size() - 1) * fraction)), 0, sorted_values.size() - 1)
	return float(sorted_values[index])

func _measure(label: String, size: Vector2i) -> void:
	DisplayServer.window_set_size(size)
	await process_frame
	for i in range(WARMUP_FRAMES):
		await process_frame

	var frames: Array = []
	var last: int = Time.get_ticks_usec()
	for i in range(SAMPLE_FRAMES):
		await process_frame
		var now: int = Time.get_ticks_usec()
		frames.append(float(now - last) / 1000.0)
		last = now
	frames.sort()

	var total: float = 0.0
	for value in frames:
		total += value
	var mean: float = total / float(frames.size())
	var median: float = _percentile(frames, 0.5)
	var p95: float = _percentile(frames, 0.95)
	var worst: float = float(frames[frames.size() - 1])

	print("%s %dx%d: mean %.2f ms (%.0f fps), median %.2f ms, 95th %.2f ms, worst %.2f ms"
		% [label, size.x, size.y, mean, 1000.0 / maxf(mean, 0.001), median, p95, worst])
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

	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	await process_frame
	main.cursor_root.visible = false
	main.hud.visible = false
	main.set_waves_active(true)
	main._start_run()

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
