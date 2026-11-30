extends SceneTree

## Headless coverage for the hand-built arena rotation (scripts/core/arena_maps.gd).
##
## A map is more than a different picture: it has to hold a starter pool, must not start the
## run already draining over the rim, must leave the cursor cell buildable, and must keep the
## measured wave ramp honest. Each map is probed passively for a whole wave at wave 1's rate
## (the arena must survive it) and at wave 5's rate (it must not), which is the same passive
## test the original rain rates came from. The scene then proves the rotation: boot is the
## starter basin, each restart moves to the next map, the cycle wraps, and props and water are
## reset rather than inherited.

const DT: float = 1.0 / 30.0
const WAVE_SECONDS: float = 45.0
const MIN_STARTER_VOLUME: float = 25.0
const MAX_STARTER_VOLUME: float = 55.0

var checks: int = 0
var failures: int = 0

func _initialize() -> void:
	_run()

func _ok(condition: bool, label: String, detail: String = "") -> void:
	checks += 1
	if not condition:
		failures += 1
	print(("PASS " if condition else "FAIL ") + label + ("" if detail.is_empty() else "  " + detail))

## Terrain and water together, so two maps cannot look different in the pool but be identical
## walls (or the reverse). Fixed point arithmetic keeps it exact across runs.
func _signature(sim: FluidSim) -> int:
	var hash: int = 17
	for i in range(FluidSim.CELL_COUNT):
		var terrain: int = int(round(sim.terrain[i] * 1000.0))
		var water: int = int(round(sim.water[i] * 1000.0))
		hash = int((hash * 131 + terrain * 3 + water) % 2147483647)
	return hash

func _rim_dry(sim: FluidSim) -> bool:
	for i in range(FluidSim.GRID_SIZE):
		for cell in [Vector2i(i, 0), Vector2i(i, FluidSim.GRID_SIZE - 1),
				Vector2i(0, i), Vector2i(FluidSim.GRID_SIZE - 1, i)]:
			if sim.get_water(cell.x, cell.y) > 0.0:
				return false
	return true

## The cursor starts here, so the cell has to be inside the island and not inside a wall, or
## the first placement preview lands on a cliff. Placement itself is allowed in water.
func _cursor_clear(sim: FluidSim) -> bool:
	var c: Vector2i = ArenaMaps.CURSOR_CELL
	if not sim.is_in_bounds(c.x, c.y):
		return false
	if sim.get_terrain(c.x, c.y) > 2.0:
		return false
	for dy in range(-1, 3):
		for dx in range(-1, 3):
			if not sim.is_in_bounds(c.x + dx, c.y + dy):
				return false
	return true

func _terrain_sane(sim: FluidSim) -> bool:
	for i in range(FluidSim.CELL_COUNT):
		var h: float = sim.terrain[i]
		if is_nan(h) or is_inf(h) or h < 0.0 or h > 15.0:
			return false
	return true

## Rain a whole wave onto a passive arena and count what left over the rim. This is how the
## original rain rates were probed, so a new layout is held to the same test.
func _passive_spill(index: int, rate: float) -> float:
	var sim: FluidSim = FluidSim.new()
	ArenaMaps.apply(sim, index)
	var steps: int = int(round(WAVE_SECONDS / DT))
	for i in range(steps):
		sim.rain(rate * DT)
		sim.step(DT)
	return sim.total_spilled_water

func _run() -> void:
	await process_frame

	_ok(ArenaMaps.count() >= 2, "the project has more than one arena",
		"%d hand-built maps" % ArenaMaps.count())

	var ids: Dictionary = {}
	var signatures: Dictionary = {}
	for i in range(ArenaMaps.count()):
		var map_id: String = ArenaMaps.id(i)
		var map_title: String = ArenaMaps.title(i)
		var sim: FluidSim = FluidSim.new()
		ArenaMaps.apply(sim, i)
		var signature: int = _signature(sim)
		ids[map_id] = true
		signatures[signature] = true

		_ok(not map_id.is_empty() and not map_title.is_empty(),
			"map %d is named" % i, "%s / %s" % [map_id, map_title])
		_ok(ArenaMaps.index_for(map_id) == i, "map id finds its own index", map_id)
		_ok(_terrain_sane(sim), "%s terrain stays finite and in range" % map_id)
		_ok(sim.total_added_water >= MIN_STARTER_VOLUME
				and sim.total_added_water <= MAX_STARTER_VOLUME,
			"%s starts with a pool, not an ocean or an empty bowl" % map_id,
			"%.1f L" % sim.total_added_water)
		_ok(_rim_dry(sim), "%s does not start draining over the rim" % map_id)
		_ok(_cursor_clear(sim), "%s leaves the cursor cell buildable" % map_id,
			"cell %s terrain %.1f" % [ArenaMaps.CURSOR_CELL, sim.get_terrain(16, 16)])

		var wave1_spill: float = _passive_spill(i, RunDirector.RAIN_L_PER_SEC[0])
		var wave5_spill: float = _passive_spill(i, RunDirector.RAIN_L_PER_SEC[RunDirector.WAVE_COUNT - 1])
		_ok(wave1_spill < GameManager.SPILL_THRESHOLD,
			"%s survives wave 1 with no player" % map_id,
			"%.1f L spilled (threshold %.0f)" % [wave1_spill, GameManager.SPILL_THRESHOLD])
		_ok(wave1_spill > 5.0, "%s still drains in wave 1" % map_id,
			"%.1f L spilled" % wave1_spill)
		_ok(wave5_spill >= GameManager.SPILL_THRESHOLD,
			"%s overflows an idle arena in wave 5" % map_id,
			"%.1f L spilled (threshold %.0f)" % [wave5_spill, GameManager.SPILL_THRESHOLD])

	_ok(ids.size() == ArenaMaps.count(), "every map id is unique",
		"%d ids" % ids.size())
	_ok(signatures.size() == ArenaMaps.count(), "every map layout is unique",
		"%d layouts" % signatures.size())

	await _check_rotation()

	print("--- %d checks, %d failures ---" % [checks, failures])
	quit(1 if failures > 0 else 0)

func _check_rotation() -> void:
	var main: GameManager = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	main.set_process(false)
	main.set_waves_active(false)

	_ok(main.map_index == 0 and main.current_map_id == ArenaMaps.id(0),
		"a fresh boot starts on the starter basin", main.current_map_id)
	# The boot frame has already rained and stepped the sim, so take the reference from a
	# freshly built basin rather than from whatever the first frame left behind.
	main.call("_start_run", 0)
	var first_signature: int = _signature(main.sim)
	var first_volume: float = _starter_volume(0)

	# A prop left over from the previous run must not survive the restart onto the next map.
	var prop: FloatingProp = main.prop_manager.spawn_prop(FloatingProp.PropClass.RUBBER_DUCK,
		"Rotate", "Rose", 10, Vector3(0.0, 2.0, 0.0))
	_ok(prop != null and main.prop_manager.active_props.size() == 1,
		"a prop is live before the restart")

	main.call("_start_run")
	_ok(main.map_index == 1 and main.current_map_id == ArenaMaps.id(1),
		"a restart moves to the next arena", main.current_map_id)
	_ok(_signature(main.sim) != first_signature, "the next arena is a different layout")
	_ok(main.prop_manager.active_props.is_empty(), "the restart clears the previous props")
	_ok(is_equal_approx(main.sim.total_added_water, _starter_volume(main.map_index)),
		"the restart replaces the pool rather than adding to it",
		"%.1f L" % main.sim.total_added_water)

	var second_signature: int = _signature(main.sim)
	main.call("_start_run")
	_ok(main.map_index == 2 and _signature(main.sim) != second_signature,
		"the rotation keeps moving", main.current_map_id)

	main.call("_start_run")
	_ok(main.map_index == 0 and _signature(main.sim) == first_signature,
		"the rotation wraps back to the starter basin", main.current_map_id)
	_ok(is_equal_approx(main.sim.total_added_water, first_volume),
		"the basin comes back with its original pool", "%.1f L" % main.sim.total_added_water)

	# Pinning is what the bench uses: an explicit index must not consume the rotation.
	main.call("_start_run", 2)
	_ok(main.map_index == 2 and main.current_map_id == ArenaMaps.id(2),
		"an explicit map index pins the arena", main.current_map_id)
	main.call("_start_run")
	_ok(main.map_index == 0, "a pinned run still advances from its index", main.current_map_id)

	main.queue_free()
	await process_frame

func _starter_volume(index: int) -> float:
	var sim: FluidSim = FluidSim.new()
	ArenaMaps.apply(sim, index)
	return sim.total_added_water
