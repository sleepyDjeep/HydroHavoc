class_name ArenaMaps
extends RefCounted

## The hand-built starting arenas. A map is a pure function over a fresh FluidSim: fill the
## island, raise the walls and pour the starter pool. Nothing here is random, so a map is the
## same arena every time it comes up and tests can measure it directly.
##
## The first entry is the original starter basin, unchanged, because the recorded rain rates,
## silhouettes and benchmark numbers were all measured on it. The other two hold a comparable
## starter volume in a different shape, and tests/map_variety.gd probes every map at wave 1's
## and wave 5's rain rate: an idle arena must survive wave 1 and must not survive wave 5, so a
## new layout cannot quietly turn a wave into a free pass or an unwinnable one.
##
## Nothing in the map list is loaded from disk: they are small enough to read as code, and a
## heightfield that is wrong is then a failing test rather than a missing asset.

const BASE_HEIGHT: float = 1.0
const GRID_SIZE: int = FluidSim.GRID_SIZE
const CURSOR_CELL: Vector2i = Vector2i(16, 16)

const MAPS: Array[Dictionary] = [
	{
		"id": "basin",
		"title": "Starter Basin",
		"blurb": "The original square reservoir in the middle of a flat island.",
	},
	{
		"id": "twin_basins",
		"title": "Twin Basins",
		"blurb": "Two smaller pools in opposite corners; no single pool carries the wave.",
	},
	{
		"id": "causeway",
		"title": "Causeway",
		"blurb": "One reservoir split by a low wall, so water has to be moved between halves.",
	},
]

static func count() -> int:
	return MAPS.size()

static func index_for(id: String) -> int:
	for i in range(MAPS.size()):
		if String(MAPS[i]["id"]) == id:
			return i
	return -1

static func id(index: int) -> String:
	return String(MAPS[clampi(index, 0, MAPS.size() - 1)]["id"])

static func title(index: int) -> String:
	return String(MAPS[clampi(index, 0, MAPS.size() - 1)]["title"])

## Fills `sim` with the arena at `index`. Call on a reset sim; the function only raises
## terrain and adds water, so a caller that resets first always gets the same arena.
static func apply(sim: FluidSim, index: int) -> void:
	var chosen: int = clampi(index, 0, MAPS.size() - 1)
	for y in range(GRID_SIZE):
		for x in range(GRID_SIZE):
			sim.set_terrain(x, y, BASE_HEIGHT)

	match id(chosen):
		"basin":
			_build_basin(sim)
		"twin_basins":
			_build_twin_basins(sim)
		"causeway":
			_build_causeway(sim)

static func _build_basin(sim: FluidSim) -> void:
	# The original map, kept cell-for-cell: the wall ring at 11..20 with the 6x6 pool inside.
	_wall(sim, 12, 11, 8, 1, 2.5)
	_wall(sim, 12, 20, 8, 1, 2.5)
	_wall(sim, 11, 12, 1, 8, 2.5)
	_wall(sim, 20, 12, 1, 8, 2.5)
	_pool(sim, 13, 13, 6, 6, 1.2)

static func _build_twin_basins(sim: FluidSim) -> void:
	# Two 4x4 pools, each in its own wall ring. The freeboard matches the basin: a taller wall
	# would make the opening waves easier than the rates were probed for.
	_wall(sim, 8, 9, 6, 1, 2.5)
	_wall(sim, 8, 14, 6, 1, 2.5)
	_wall(sim, 8, 10, 1, 4, 2.5)
	_wall(sim, 13, 10, 1, 4, 2.5)
	_pool(sim, 9, 10, 4, 4, 1.2)

	_wall(sim, 18, 17, 6, 1, 2.5)
	_wall(sim, 18, 22, 6, 1, 2.5)
	_wall(sim, 18, 18, 1, 4, 2.5)
	_wall(sim, 23, 18, 1, 4, 2.5)
	_pool(sim, 19, 18, 4, 4, 1.2)

static func _build_causeway(sim: FluidSim) -> void:
	# The basin ring with a low wall across the middle: the pool is one body of water, but a
	# bomb hole in the causeway changes which half drains first.
	_wall(sim, 12, 11, 8, 1, 2.5)
	_wall(sim, 12, 20, 8, 1, 2.5)
	_wall(sim, 11, 12, 1, 8, 2.5)
	_wall(sim, 20, 12, 1, 8, 2.5)
	_wall(sim, 12, 15, 8, 1, 2.0)
	_pool(sim, 13, 13, 6, 2, 1.2)
	_pool(sim, 13, 16, 6, 2, 1.2)

static func _wall(sim: FluidSim, x: int, y: int, width: int, height: int, top: float) -> void:
	for row in range(y, y + height):
		for col in range(x, x + width):
			sim.set_terrain(col, row, top)

static func _pool(sim: FluidSim, x: int, y: int, width: int, height: int, depth: float) -> void:
	for row in range(y, y + height):
		for col in range(x, x + width):
			sim.add_water(col, row, depth)
