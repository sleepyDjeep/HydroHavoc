class_name WaterMeshBuilder
extends RefCounted

## Dynamically generates the 3D liquid mesh from heightfield water layers.
## Rebuilds surface quads and drop-skirts only where water volume exists.
##
## The mesh is assembled into packed arrays and handed to ArrayMesh directly. The previous
## version drove a SurfaceTool with three calls per vertex (~18k GDScript calls for a full
## grid) and then generated normals and tangents over the result; that rebuild rides on every
## 30 Hz simulation tick, and at ~4.5 ms it was the most expensive part of the frame the tick
## landed on. Normals are now the flat per-face normals a non-indexed SurfaceTool produces,
## computed where the triangle is added, and tangents are gone because the water shader
## samples no normal map.

const GRID_SIZE: int = FluidSim.GRID_SIZE
const HALF_GRID: float = GRID_SIZE * 0.5
const MIN_WATER: float = 0.02
## How far above the waterline the bank still reads as wet, in metres. A basin wall is one
## cell thick, so the wetness map spreads each wet cell's surface height to its neighbours;
## without that, the wall above the waterline is a dry texel and the band never appears.
const WET_BAND: float = 1.2

var water_material: ShaderMaterial
## 32x32 R8 wetness map, handed to the terrain shader so it can draw a wet band against the
## real waterline (see assets/shaders/terrain.gdshader).
var wetness_texture: ImageTexture
## The bytes last handed to wetness_texture. Headless (dummy renderer) cannot read a texture
## back, so tests/art_pass.gd checks this record instead.
var wetness_bytes: PackedByteArray = PackedByteArray()
## Mean surface height of the wet cells, in world units. The reflection camera is mirrored
## through this plane; the wave displacement is centimetres and does not move it visibly.
var water_level: float = 0.0
## Recent wetness that outlives the water that caused it: cells keep a byte of damp after the
## water recedes and dry out a little on every rebuild. The terrain shader draws it as the
## darker, glossier ground a drained cell leaves behind. Updated inside the existing wetness
## publish, so it adds no per-frame script work of its own.
const DAMP_DECAY: int = 4
var damp_bytes: PackedByteArray = PackedByteArray()
var damp_texture: ImageTexture

func _init(material: ShaderMaterial = null) -> void:
	water_material = material
	var zero: Image = Image.create(GRID_SIZE, GRID_SIZE, false, Image.FORMAT_R8)
	zero.fill(Color(0, 0, 0))
	wetness_texture = ImageTexture.create_from_image(zero)
	damp_texture = ImageTexture.create_from_image(zero)

## Publishes how wet each cell is, 0..1. A cell holding water is fully wet. A dry cell takes
## the highest surface among its neighbours within two cells, so the basin wall - which stands
## one cell beyond the pool's own ring - still gets a band above the waterline. The band is
## deliberately one-sided: ground below the surface is only wet if it holds water, otherwise a
## low plain outside the wall would read as flooded.
func _publish_wetness(sim: FluidSim) -> void:
	# The spread is a separable max (horizontal then vertical), five taps per pass: 10k reads
	# instead of scanning 25 neighbours per cell on every 30 Hz rebuild.
	var wide: PackedFloat32Array = PackedFloat32Array()
	wide.resize(sim.CELL_COUNT)
	for y in range(GRID_SIZE):
		var row: int = y * GRID_SIZE
		for x in range(GRID_SIZE):
			var best: float = 0.0
			for sx in range(maxi(0, x - 2), mini(GRID_SIZE, x + 3)):
				var neighbour: int = row + sx
				if sim.water[neighbour] > MIN_WATER:
					best = maxf(best, sim.terrain[neighbour] + sim.water[neighbour])
			wide[row + x] = best

	var data: PackedByteArray = PackedByteArray()
	data.resize(sim.CELL_COUNT)
	for y in range(GRID_SIZE):
		for x in range(GRID_SIZE):
			var index: int = y * GRID_SIZE + x
			var wet: float = 1.0 if sim.water[index] > MIN_WATER else 0.0
			if wet == 0.0:
				var water_surface: float = 0.0
				for sy in range(maxi(0, y - 2), mini(GRID_SIZE, y + 3)):
					water_surface = maxf(water_surface, wide[sy * GRID_SIZE + x])
				if water_surface > 0.0:
					var above: float = sim.terrain[index] - water_surface
					if above >= 0.0 and above <= WET_BAND:
						wet = 1.0 - smoothstep(0.0, WET_BAND, above)
			data[index] = int(clampf(wet, 0.0, 1.0) * 255.0)
	wetness_bytes = data
	var image: Image = Image.create_from_data(GRID_SIZE, GRID_SIZE, false, Image.FORMAT_R8, data)
	wetness_texture.update(image)

	# Dampness outlives the water: a cell that held water is soaked, and every dry rebuild dries
	# it a little. This runs in the same loop budget as the wetness publish above.
	var damp: PackedByteArray = PackedByteArray()
	damp.resize(sim.CELL_COUNT)
	var had_damp: bool = damp_bytes.size() == sim.CELL_COUNT
	for i in range(sim.CELL_COUNT):
		if sim.water[i] > MIN_WATER:
			damp[i] = 255
		elif had_damp:
			damp[i] = maxi(0, int(damp_bytes[i]) - DAMP_DECAY)
		else:
			damp[i] = 0
	damp_bytes = damp
	var damp_image: Image = Image.create_from_data(GRID_SIZE, GRID_SIZE, false, Image.FORMAT_R8, damp)
	damp_texture.update(damp_image)

func build_mesh(sim: FluidSim) -> ArrayMesh:
	# Published even when the arena is dry: the terrain then has no water to be wet against.
	_publish_wetness(sim)
	var vert_axis: int = GRID_SIZE + 1

	var is_wet: PackedByteArray = PackedByteArray()
	is_wet.resize(sim.CELL_COUNT)
	var has_any_water: bool = false

	var level_sum: float = 0.0
	var level_count: int = 0
	for i in range(sim.CELL_COUNT):
		var wet: bool = sim.water[i] > MIN_WATER
		is_wet[i] = 1 if wet else 0
		if wet:
			has_any_water = true
			level_sum += sim.terrain[i] + sim.water[i]
			level_count += 1

	water_level = level_sum / float(level_count) if level_count > 0 else 0.0
	if not has_any_water:
		return ArrayMesh.new()

	# Smoothed corner water surface heights, averaged over the wet cells touching the corner.
	var corner_heights: PackedFloat32Array = PackedFloat32Array()
	corner_heights.resize(vert_axis * vert_axis)
	for cz in range(vert_axis):
		for cx in range(vert_axis):
			var sum: float = 0.0
			var count: int = 0
			for sy in range(cz - 1, cz + 1):
				if sy < 0 or sy >= GRID_SIZE:
					continue
				var row: int = sy * GRID_SIZE
				for sx in range(cx - 1, cx + 1):
					if sx < 0 or sx >= GRID_SIZE:
						continue
					var idx: int = row + sx
					if is_wet[idx] == 1:
						sum += sim.terrain[idx] + sim.water[idx]
						count += 1
			corner_heights[cz * vert_axis + cx] = sum / float(max(count, 1)) if count > 0 else 0.0

	var vertices: PackedVector3Array = PackedVector3Array()
	var normals: PackedVector3Array = PackedVector3Array()
	var uvs: PackedVector2Array = PackedVector2Array()

	for z in range(GRID_SIZE):
		for x in range(GRID_SIZE):
			var cell_idx: int = z * GRID_SIZE + x
			if is_wet[cell_idx] == 0:
				continue

			var p00_idx: int = z * vert_axis + x
			var p10_idx: int = z * vert_axis + (x + 1)
			var p01_idx: int = (z + 1) * vert_axis + x
			var p11_idx: int = (z + 1) * vert_axis + (x + 1)

			var v00: Vector3 = Vector3(float(x) - HALF_GRID, corner_heights[p00_idx], float(z) - HALF_GRID)
			var v10: Vector3 = Vector3(float(x + 1) - HALF_GRID, corner_heights[p10_idx], float(z) - HALF_GRID)
			var v01: Vector3 = Vector3(float(x) - HALF_GRID, corner_heights[p01_idx], float(z + 1) - HALF_GRID)
			var v11: Vector3 = Vector3(float(x + 1) - HALF_GRID, corner_heights[p11_idx], float(z + 1) - HALF_GRID)

			var uv00: Vector2 = Vector2(float(x) / GRID_SIZE, float(z) / GRID_SIZE)
			var uv10: Vector2 = Vector2(float(x + 1) / GRID_SIZE, float(z) / GRID_SIZE)
			var uv01: Vector2 = Vector2(float(x) / GRID_SIZE, float(z + 1) / GRID_SIZE)
			var uv11: Vector2 = Vector2(float(x + 1) / GRID_SIZE, float(z + 1) / GRID_SIZE)

			_add_surface_triangle(vertices, normals, uvs, v00, v10, v11, uv00, uv10, uv11)
			_add_surface_triangle(vertices, normals, uvs, v00, v11, v01, uv00, uv11, uv01)

			# Perimeter water drop-skirts where water flows off the island edge
			if z == 0: # North drop
				_add_skirt_triangle(vertices, normals, uvs, v00, v10, Vector3(v10.x, -2.0, v10.z),
					uv00, uv10, uv10, Vector3(0.0, 0.0, -1.0))
				_add_skirt_triangle(vertices, normals, uvs, v00, Vector3(v10.x, -2.0, v10.z), Vector3(v00.x, -2.0, v00.z),
					uv00, uv10, uv00, Vector3(0.0, 0.0, -1.0))
			if z == GRID_SIZE - 1: # South drop
				_add_skirt_triangle(vertices, normals, uvs, v11, v01, Vector3(v01.x, -2.0, v01.z),
					uv11, uv01, uv01, Vector3(0.0, 0.0, 1.0))
				_add_skirt_triangle(vertices, normals, uvs, v11, Vector3(v01.x, -2.0, v01.z), Vector3(v11.x, -2.0, v11.z),
					uv11, uv01, uv11, Vector3(0.0, 0.0, 1.0))
			if x == 0: # West drop
				_add_skirt_triangle(vertices, normals, uvs, v01, v00, Vector3(v00.x, -2.0, v00.z),
					uv01, uv00, uv00, Vector3(-1.0, 0.0, 0.0))
				_add_skirt_triangle(vertices, normals, uvs, v01, Vector3(v00.x, -2.0, v00.z), Vector3(v01.x, -2.0, v01.z),
					uv01, uv00, uv01, Vector3(-1.0, 0.0, 0.0))
			if x == GRID_SIZE - 1: # East drop
				_add_skirt_triangle(vertices, normals, uvs, v10, v11, Vector3(v11.x, -2.0, v11.z),
					uv10, uv11, uv11, Vector3(1.0, 0.0, 0.0))
				_add_skirt_triangle(vertices, normals, uvs, v10, Vector3(v11.x, -2.0, v11.z), Vector3(v10.x, -2.0, v10.z),
					uv10, uv11, uv10, Vector3(1.0, 0.0, 0.0))

	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs

	var mesh: ArrayMesh = ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	if water_material:
		mesh.surface_set_material(0, water_material)
	return mesh

## Flat, upward-facing normal for a patch of water surface. The water is unindexed, so
## SurfaceTool's generated normals were per-face anyway; flipping to +Y keeps the surface lit
## from above no matter which winding the triangle was added with.
func _add_surface_triangle(vertices: PackedVector3Array, normals: PackedVector3Array,
		uvs: PackedVector2Array, v1: Vector3, v2: Vector3, v3: Vector3,
		uv1: Vector2, uv2: Vector2, uv3: Vector2) -> void:
	var normal: Vector3 = (v2 - v1).cross(v3 - v1)
	if normal.y < 0.0:
		normal = -normal
	normal = normal.normalized() if normal.length_squared() > 0.0 else Vector3.UP
	vertices.append(v1)
	vertices.append(v2)
	vertices.append(v3)
	normals.append(normal)
	normals.append(normal)
	normals.append(normal)
	uvs.append(uv1)
	uvs.append(uv2)
	uvs.append(uv3)

## The drop-skirt is a vertical wall, so its outward axis is known rather than derived.
func _add_skirt_triangle(vertices: PackedVector3Array, normals: PackedVector3Array,
		uvs: PackedVector2Array, v1: Vector3, v2: Vector3, v3: Vector3,
		uv1: Vector2, uv2: Vector2, uv3: Vector2, normal: Vector3) -> void:
	vertices.append(v1)
	vertices.append(v2)
	vertices.append(v3)
	normals.append(normal)
	normals.append(normal)
	normals.append(normal)
	uvs.append(uv1)
	uvs.append(uv2)
	uvs.append(uv3)
