extends SceneTree

## Art-pass regression: the props' surfaces ship as authored texture files, the terrain
## receives the water surface heightfield that draws its wet shoreline, and the water shader
## exposes the reflection and refraction uniforms it now uses. Runs headless, so a texture
## that stops importing or a uniform that gets renamed fails in CI instead of in a browser.
##
## What it cannot check is how any of it looks; `tests/measure_props.gd` still owns the
## rendered silhouette, and the local web boot check owns the shader compiling on WebGL 2.

const TEXTURES: Dictionary = {
	"duck": "res://assets/textures/duck_rubber.png",
	"iron": "res://assets/textures/anchor_iron.png",
	"wood": "res://assets/textures/crate_wood.png",
}

var checks: int = 0
var failures: int = 0

func _initialize() -> void:
	_run()

func _ok(condition: bool, label: String, detail: String = "") -> void:
	checks += 1
	if not condition:
		failures += 1
	print(("PASS " if condition else "FAIL ") + label + ("" if detail.is_empty() else "  " + detail))

func _uniform_names(material: ShaderMaterial) -> Array:
	var names: Array = []
	for entry in material.shader.get_shader_uniform_list():
		names.append(String(entry["name"]))
	return names

## Every albedo texture a prop actually renders with, wherever the mesh or its override sits.
func _albedo_textures(node: Node, found: Array) -> void:
	if node is MeshInstance3D:
		var instance: MeshInstance3D = node as MeshInstance3D
		var material: Material = instance.material_override
		if material == null and instance.mesh and instance.mesh.get_surface_count() > 0:
			material = instance.mesh.surface_get_material(0)
		if material is StandardMaterial3D:
			var texture: Texture2D = (material as StandardMaterial3D).albedo_texture
			if texture != null:
				found.append(texture)
	for child in node.get_children():
		_albedo_textures(child, found)

func _prop_albedo(prop_class: FloatingProp.PropClass) -> Array:
	var prop: FloatingProp = FloatingProp.new()
	prop.setup(null, prop_class, "ArtCheck", "Rose", 10)
	root.add_child(prop)
	var found: Array = []
	_albedo_textures(prop, found)
	prop.free()
	return found

func _run() -> void:
	# Suspend once: quit() from _initialize() without an await hangs instead of exiting.
	await process_frame

	for key in TEXTURES:
		var texture: Texture2D = load(TEXTURES[key])
		_ok(texture != null, key + " surface ships as a texture file", TEXTURES[key])
		_ok(texture != null and texture.get_width() >= 128 and texture.get_height() >= 128,
			key + " texture resolution", "%dx%d" % [texture.get_width(), texture.get_height()] if texture else "missing")

	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame

	var terrain: ShaderMaterial = main.terrain_material
	var water: ShaderMaterial = main.water_material
	var terrain_uniforms: Array = _uniform_names(terrain)
	var water_uniforms: Array = _uniform_names(water)

	_ok("wetness_texture" in terrain_uniforms, "terrain shader takes the wetness map")
	_ok("damp_texture" in terrain_uniforms and "damp_strength" in terrain_uniforms,
		"terrain shader takes the receding-water dampness map")
	# Screen and depth textures are built-in hints, not settable uniforms, so the shader source
	# is the honest place to check that the refraction sample still exists.
	var water_code: String = water.shader.code
	_ok("hint_screen_texture" in water_code and "texture(screen_texture" in water_code,
		"water shader samples the scene for refraction")
	_ok("sky_color" in water_uniforms, "water shader has a sky reflection colour")
	_ok("reflection_strength" in water_uniforms, "water shader has a reflection strength")
	_ok("refraction_strength" in water_uniforms, "water shader has a refraction strength")
	_ok("screen_mix" in water_uniforms and "foam_strength" in water_uniforms,
		"water shader can turn off the web-incompatible screen copy and foam")
	_ok("reflection_texture" in water_uniforms and "planar_strength" in water_uniforms,
		"water shader takes the planar reflection and its strength")
	_ok("caustic_strength" in water_uniforms and "caustic_color" in water_uniforms
			and "caustic_scale" in water_uniforms, "water shader has caustic light uniforms")
	_ok("caustic_pattern" in water_code and "world_pos" in water_code,
		"water shader generates caustics from world position and time")
	_ok(water.get_shader_parameter("caustic_strength") != null,
		"water material sets the caustic strength")
	_ok("reflection_plane_y" in water_uniforms and "reflection_height_scale" in water_uniforms,
		"water shader takes the per-cell reflection plane and height scale")
	_ok("world_pos.y - reflection_plane_y" in water_code and "reflection_projection" in water_code,
		"the mirror lookup is offset by the cell's height above the mean plane")
	_ok(is_equal_approx(float(water.get_shader_parameter("reflection_height_scale")), 0.08),
		"water material sets a non-zero per-cell height scale",
		str(water.get_shader_parameter("reflection_height_scale")))

	# The planar reflection is a second camera, not a shader-only look: it has to exist, render
	# to a viewport, and skip both the water (or it would recurse) and the nameplates (or their
	# mirrored text would show backwards in the pool).
	var mirror: WaterReflection = main.water_reflection
	_ok(mirror != null and mirror.viewport != null and mirror.mirror_camera != null
			and mirror.texture != null, "the water reflection renders through a mirror camera",
		"%s viewport" % mirror.viewport.size if mirror != null else "missing")
	_ok(mirror != null and main.water_mesh_instance.layers == WaterReflection.WATER_LAYER
			and (mirror.mirror_camera.cull_mask & WaterReflection.WATER_LAYER) == 0,
		"the mirror camera skips the water mesh")
	_ok(mirror != null and (mirror.mirror_camera.cull_mask & WaterReflection.NAMEPLATE_LAYER) == 0,
		"the mirror camera skips the nameplates")
	_ok(main.water_builder.water_level > 0.0,
		"the reflection plane sits on the starter pool", "%.2f m" % main.water_builder.water_level)
	_ok(water.get_shader_parameter("reflection_texture") != null,
		"the water material receives the reflection texture")

	var surface: Variant = terrain.get_shader_parameter("wetness_texture")
	var texture_ok: bool = surface is ImageTexture and surface.get_width() == FluidSim.GRID_SIZE \
		and surface.get_height() == FluidSim.GRID_SIZE
	_ok(texture_ok, "terrain receives the 32x32 wetness map",
		"%dx%d" % [surface.get_width(), surface.get_height()] if surface is ImageTexture else "not set")

	# The boot run builds the starter pool, so the wetness map must include the pool and the
	# ring of wall cells above it before the first player action. The dummy renderer cannot
	# read a texture back, so this checks the bytes the texture was built from.
	var wet_cells: int = 0
	var before: PackedByteArray = main.water_builder.wetness_bytes.duplicate()
	for value in before:
		if value > 0:
			wet_cells += 1
	_ok(wet_cells > 0, "the wetness map carries the starter pool and its bank",
		"%d wet cells" % wet_cells)

	var duck_textures: Array = _prop_albedo(FloatingProp.PropClass.RUBBER_DUCK)
	_ok(not duck_textures.is_empty() and duck_textures[0].resource_path == TEXTURES["duck"],
		"rubber duck renders the authored rubber texture",
		duck_textures[0].resource_path if not duck_textures.is_empty() else "flat colour")
	var crate_textures: Array = _prop_albedo(FloatingProp.PropClass.GIFT_CRATE)
	_ok(not crate_textures.is_empty() and crate_textures[0].resource_path == TEXTURES["wood"],
		"gift crate renders the authored plank texture",
		crate_textures[0].resource_path if not crate_textures.is_empty() else "untextured")
	var anchor_textures: Array = _prop_albedo(FloatingProp.PropClass.HEAVY_ANCHOR)
	_ok(not anchor_textures.is_empty() and anchor_textures[0].resource_path == TEXTURES["iron"],
		"heavy anchor renders the authored iron texture",
		anchor_textures[0].resource_path if not anchor_textures.is_empty() else "flat colour")
	var mascot_textures: Array = _prop_albedo(FloatingProp.PropClass.STREAMER_MASCOT)
	_ok(not mascot_textures.is_empty(), "streamer mascot keeps its imported albedo",
		"textured" if not mascot_textures.is_empty() else "untextured")

	# A new drop must move the heightfield, otherwise the wet band would be a still frame.
	_ok(water.get_shader_parameter("reflection_strength") != null
			and water.get_shader_parameter("refraction_strength") != null,
		"water material sets its reflection and refraction uniforms")
	if texture_ok:
		main.sim.add_water(2, 2, 1.0)
		main.rebuild_water(true)
		await process_frame
		var plane_before: float = float(water.get_shader_parameter("reflection_plane_y"))
		main.sim.add_water(20, 20, 20.0)
		main.rebuild_water(true)
		await process_frame
		var plane_after: float = float(water.get_shader_parameter("reflection_plane_y"))
		_ok(is_equal_approx(plane_after, main.water_builder.water_level)
				and not is_equal_approx(plane_after, plane_before),
			"the reflection plane follows the pool's surface height",
			"%.3f -> %.3f m" % [plane_before, plane_after])
		var damp_tex: Variant = terrain.get_shader_parameter("damp_texture")
		_ok(damp_tex is ImageTexture and damp_tex.get_width() == FluidSim.GRID_SIZE,
			"terrain receives the 32x32 dampness map",
			"%dx%d" % [damp_tex.get_width(), damp_tex.get_height()] if damp_tex is ImageTexture else "not set")
		# Wet a bank cell, drain it, and the cell must stay damp and dry out on later rebuilds.
		var cell: int = main.sim.get_index(4, 4)
		main.sim.add_water(4, 4, 5.0)
		main.rebuild_water(true)
		await process_frame
		var damp_wet: int = main.water_builder.damp_bytes[cell]
		main.sim.water[cell] = 0.0
		main.rebuild_water(true)
		await process_frame
		var damp_drained: int = main.water_builder.damp_bytes[cell]
		_ok(damp_wet == 255 and damp_drained > 0 and damp_drained < damp_wet,
			"a drained cell keeps damp ground and starts drying",
			"%d -> %d" % [damp_wet, damp_drained])
		for i in range(70):
			main.rebuild_water(true)
		_ok(main.water_builder.damp_bytes[cell] == 0,
			"damp ground dries out after repeated dry rebuilds",
			str(main.water_builder.damp_bytes[cell]))
		var readme: String = FileAccess.get_file_as_string("res://README.md")
		_ok("damp ground" in readme and "not flowing water or puddles" not in readme,
			"README describes the shipped dampness behaviour",
			"README.md" if "damp ground" in readme else "stale limitation text")
		var after: PackedByteArray = main.water_builder.wetness_bytes
		_ok(after != before, "the wetness map follows the water")

	main.queue_free()
	await process_frame

	print("--- %d checks, %d failures ---" % [checks, failures])
	quit(1 if failures > 0 else 0)
