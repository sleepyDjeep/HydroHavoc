class_name PropManager
extends Node3D

## Spawns, manages, and cleans up floating props (ducks, crates, anchors, mascots)
## connecting stream donations directly to 3D physical entities in the water.

signal prop_vaporized_in_steam(prop_name: String, donor: String, bonus_pts: int)
signal prop_plunged(prop_name: String, donor: String)
## Emitted instead of spawning when the live-prop budget is already spent.
signal prop_spawn_blocked(prop_name: String, used: float)

## A sixteen-character plate is roughly 120 px wide at 720p while the prop it labels is
## about 60 px, so props that drift close put their text on top of each other and over the
## neighbour's geometry. This pass lays the plates out in screen space, where the
## collisions actually happen: it prefers a smaller plate over a higher one, so names stay
## near the prop they belong to, and it remembers last frame's choice so a plate does not
## hop rows as two props drift past each other.
const PLATE_STACK_LIMIT: int = 6
const PLATE_GAP_PX: float = 10.0
## Shrink steps, largest first. The smallest keeps the line at ~16 px at 720p, above the
## 11 px the legibility check asserts and above the old 0.12 m text that read badly.
const PLATE_SCALES: Array[float] = [1.0, 0.85, 0.72, 0.6]

## Live-prop budget, in mascot-equivalents, because a mascot is by far the most expensive
## thing a donor can drop: the 2026 gameplay benchmark (fixed 60 fps, this machine) measured
## 32 mascots at 10.96 ms median / 13.27 ms p95 against a 6.14 ms empty frame, and 32 crates
## at 8.81 ms. Nothing else brakes gift spam - props leave only by boiling or plunging - so
## this is a hard ceiling: past it spawn_prop() refuses the prop and the game says so.
## 36 units is the top of the safe band (~36 mascots, or a mixed pile of about 64), not the
## point where frames start missing.
const PROP_BUDGET: float = 36.0
## Cost of each class in those units, scaled from the measured per-prop frame cost.
const PROP_WEIGHTS: Dictionary = {
	FloatingProp.PropClass.STREAMER_MASCOT: 1.0,
	FloatingProp.PropClass.HEAVY_ANCHOR: 0.6,
	FloatingProp.PropClass.GIFT_CRATE: 0.5,
	FloatingProp.PropClass.RUBBER_DUCK: 0.4,
}

var fluid_sim: FluidSim
var active_props: Array[FloatingProp] = []

func _ready() -> void:
	pass

func setup(p_sim: FluidSim) -> void:
	fluid_sim = p_sim

## Read by tools/bench.gd alongside the sim and water timings: plate layout is the other
## per-frame pass that touches every prop, so a tail can be checked against it too.
var nameplate_ms_last_frame: float = 0.0
## Rectangle intersection tests the last layout pass ran. Diagnostic only: it shows whether a
## slow pass is the search rather than the projections.
var plate_tests_last_frame: int = 0
## Plate count the last full layout solved for. A change means a plate has no settled slot.
var _last_plate_count: int = -1

func _process(_delta: float) -> void:
	plate_tests_last_frame = 0
	var start_usec: int = Time.get_ticks_usec()
	_stagger_nameplates()
	nameplate_ms_last_frame = float(Time.get_ticks_usec() - start_usec) / 1000.0

func _plate_rect(centre: Vector2, full: Vector2, scale: float, lift_px: float) -> Rect2:
	var size: Vector2 = full * scale
	return Rect2(centre - size * 0.5 - Vector2(0.0, lift_px), size)

## Screen bounds of a world-space box, from its eight projected corners.
func _screen_rect(cam: Camera3D, box: AABB) -> Rect2:
	var lo: Vector2 = Vector2(INF, INF)
	var hi: Vector2 = Vector2(-INF, -INF)
	for i in range(8):
		var corner: Vector3 = box.position + Vector3(
			box.size.x if (i & 1) else 0.0,
			box.size.y if (i & 2) else 0.0,
			box.size.z if (i & 4) else 0.0)
		var p: Vector2 = cam.unproject_position(corner)
		lo = lo.min(p)
		hi = hi.max(p)
	return Rect2(lo, hi - lo)

## Plate-on-plate is the unreadable case and is never allowed while a slot exists.
## Plate-on-prop only costs some contrast (the text is bright with a heavy outline), so it
## is a preference: in a genuinely dense pile the layout drops it rather than stacking a
## name a metre and a half above the prop it belongs to.
## Both neighbour lists are sorted left to right, so a candidate only has to look at the
## props and plates whose x range can reach it. Testing all 90 in a full pile made this pass
## the largest per-frame spike in the bench (101k rectangle tests in one frame).
func _fits(rect: Rect2, prop: FloatingProp, placed: Array, prop_entries: Array,
		max_width: float, avoid_props: bool) -> bool:
	# Placed rects were appended in centre-x order. Going backwards, the first one whose right
	# edge is more than two plate-widths left of the candidate proves everything before it is
	# out of reach too.
	var j: int = placed.size() - 1
	while j >= 0:
		var taken: Rect2 = placed[j]
		if taken.end.x < rect.position.x - 2.0 * max_width:
			break
		plate_tests_last_frame += 1
		if rect.intersects(taken):
			return false
		j -= 1
	if not avoid_props:
		return true

	var i: int = _first_entry_at_or_after(prop_entries, rect.position.x - max_width)
	while i < prop_entries.size():
		var entry: Dictionary = prop_entries[i]
		var other_rect: Rect2 = entry["rect"]
		if other_rect.position.x > rect.end.x:
			break
		if entry["prop"] != prop:
			# the plate sits above its own prop by design
			plate_tests_last_frame += 1
			if rect.intersects(other_rect):
				return false
		i += 1
	return true

## First entry whose rect starts at or after x. Used to skip the props far to the left of a
## candidate plate without walking them.
func _first_entry_at_or_after(entries: Array, x: float) -> int:
	var lo: int = 0
	var hi: int = entries.size()
	while lo < hi:
		var mid: int = (lo + hi) >> 1
		var mid_rect: Rect2 = entries[mid]["rect"]
		if mid_rect.position.x < x:
			lo = mid + 1
		else:
			hi = mid
	return lo

## True when no two plates overlap. Layout only has to solve the stacking problem when this
## stops holding: a settled pile drifts by a pixel without needing a new arrangement, and a
## full solve of 90 plates was the bench's largest per-frame cost outside the sim tick.
func _plates_clear(rects: Array, max_width: float) -> bool:
	for i in range(rects.size()):
		var rect: Rect2 = rects[i]
		var j: int = i - 1
		while j >= 0:
			var other: Rect2 = rects[j]
			if other.end.x < rect.position.x - 2.0 * max_width:
				break
			plate_tests_last_frame += 1
			if rect.intersects(other):
				return false
			j -= 1
	return true

## Every plate at full size above its own prop, with the same plate-on-plate and
## plate-on-prop clearance the solver asks for. Used to grow plates back once a pile has
## drifted apart, without running the full solve.
func _natural_layout_fits(items: Array, prop_entries: Array, max_width: float) -> bool:
	var placed: Array[Rect2] = []
	for item in items:
		var rect: Rect2 = _plate_rect(item["centre"], item["size"], 1.0, 0.0)
		if not _fits(rect, item["prop"], placed, prop_entries, max_width, true):
			return false
		placed.append(rect)
	return true

func _stagger_nameplates() -> void:
	if active_props.is_empty():
		return
	if active_props.size() < 2:
		return

	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null:
		return

	var prop_rects: Dictionary = {}
	var items: Array = []
	var max_plate_width: float = 0.0
	for prop in active_props:
		if not is_instance_valid(prop) or prop.has_plunged or not prop.nameplate_label:
			continue
		prop_rects[prop] = _screen_rect(cam, prop.visual_box_world())
		var anchor: Vector3 = prop.nameplate_anchor_world()
		var plate: Vector2 = prop.nameplate_size_world()
		var centre: Vector2 = cam.unproject_position(anchor)
		# Two different scales, because the camera looks down at the arena. A billboarded
		# plate is measured against the camera plane, but the lift moves it along world up,
		# which projects shorter by the cosine of the camera pitch (about 30% here). Using
		# one scale for both made plates look narrower than they draw and lifted them less
		# than intended, which is how two plates fitted the same slot.
		var half_right: Vector3 = cam.global_transform.basis.x * maxf(plate.x, 0.1) * 0.5
		var width_px: float = cam.unproject_position(anchor - half_right).distance_to(
			cam.unproject_position(anchor + half_right))
		var px_per_plate_m: float = maxf(centre.distance_to(
			cam.unproject_position(anchor + cam.global_transform.basis.y)), 0.001)
		var px_per_world_m: float = maxf(centre.distance_to(
			cam.unproject_position(anchor + Vector3.UP)), 0.001)
		var item_size: Vector2 = Vector2(width_px, maxf(plate.y, 0.1) * px_per_plate_m)
		max_plate_width = maxf(max_plate_width, item_size.x)
		items.append({
			"prop": prop,
			"centre": centre,
			"size": item_size,
			"px_per_m": px_per_world_m,
		})
	items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["centre"].x < b["centre"].x)

	var prop_entries: Array = []
	for item in items:
		var entry_prop: FloatingProp = item["prop"]
		prop_entries.append({"prop": entry_prop, "rect": prop_rects[entry_prop]})
	prop_entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var rect_a: Rect2 = a["rect"]
		var rect_b: Rect2 = b["rect"]
		return rect_a.position.x < rect_b.position.x)

	var current_rects: Array = []
	for item in items:
		var item_prop: FloatingProp = item["prop"]
		current_rects.append(_plate_rect(item["centre"], item["size"],
			item_prop.nameplate_scale, item_prop.nameplate_lift * item["px_per_m"]))
	if current_rects.size() == _last_plate_count and _plates_clear(current_rects, max_plate_width):
		# Nothing overlaps, so there is no stacking problem to solve. If every plate can also
		# sit at full size in its natural spot, put it back there: a plate that was shrunk for
		# a pile should not stay small once the pile has drifted apart.
		if _natural_layout_fits(items, prop_entries, max_plate_width):
			for item in items:
				var natural_prop: FloatingProp = item["prop"]
				natural_prop.nameplate_scale = 1.0
				natural_prop.nameplate_lift = 0.0
		return
	_last_plate_count = current_rects.size()

	var placed: Array[Rect2] = []
	for item in items:
		var prop: FloatingProp = item["prop"]
		var centre: Vector2 = item["centre"]
		var full: Vector2 = item["size"]
		var px_per_m: float = item["px_per_m"]

		# The current placement is tried first, so a settled cluster stays settled.
		var choices: Array = [[prop.nameplate_scale, prop.nameplate_lift * px_per_m]]
		for level in range(PLATE_STACK_LIMIT + 1):
			for scale in PLATE_SCALES:
				choices.append([scale, level * (full.y * scale + PLATE_GAP_PX)])

		var last_scale: float = PLATE_SCALES[PLATE_SCALES.size() - 1]
		var chosen: Rect2 = _plate_rect(centre, full, last_scale,
			PLATE_STACK_LIMIT * (full.y * last_scale + PLATE_GAP_PX))
		var chosen_scale: float = last_scale
		var placed_ok: bool = false
		for avoid_props in [true, false]:
			for choice in choices:
				var rect: Rect2 = _plate_rect(centre, full, choice[0], choice[1])
				if _fits(rect, prop, placed, prop_entries, max_plate_width, avoid_props):
					chosen = rect
					chosen_scale = choice[0]
					placed_ok = true
					break
			if placed_ok:
				break
		placed.append(chosen)
		prop.nameplate_scale = chosen_scale
		# Convert the chosen lift back to world units for the 3D label.
		prop.nameplate_lift = maxf(0.0, (centre.y - full.y * chosen_scale * 0.5) - chosen.position.y) / px_per_m

func prop_weight(prop_class: FloatingProp.PropClass) -> float:
	return float(PROP_WEIGHTS.get(prop_class, 1.0))

## Weight of the props still in play. Plunged props are already falling out of the arena and
## stop rendering, so they stop counting here too: the cap follows what is drawn.
func used_budget() -> float:
	var total: float = 0.0
	for prop in active_props:
		if is_instance_valid(prop) and not prop.has_plunged:
			total += prop_weight(prop.prop_class)
	return total

func spawn_prop(prop_class: FloatingProp.PropClass, donor: String, tier: String, val: int, spawn_pos: Vector3) -> FloatingProp:
	# Before anything is built, so a refused spawn leaves no splash, no vfx and no tracking.
	var weight: float = prop_weight(prop_class)
	var used: float = used_budget()
	if used + weight > PROP_BUDGET + 0.0001:
		emit_signal("prop_spawn_blocked", _get_prop_display_name(prop_class), used)
		return null

	var prop: FloatingProp = FloatingProp.new()
	prop.position = spawn_pos
	# Configure before the node enters the tree: _ready() builds the visuals, so the
	# class has to be assigned first or every prop renders as the RUBBER_DUCK default.
	prop.setup(fluid_sim, prop_class, donor, tier, val)
	add_child(prop)

	prop.plunged_over_waterfall.connect(_on_prop_plunged)
	prop.boiled_in_steam.connect(_on_prop_boiled)

	active_props.append(prop)

	# Trigger initial entry splash wave in the water grid
	if fluid_sim:
		var wave_power: float = 0.5
		if prop_class == FloatingProp.PropClass.HEAVY_ANCHOR:
			wave_power = 1.6
		fluid_sim.inject_splash_wave(spawn_pos.x, spawn_pos.z, wave_power)

	_spawn_splash_vfx(spawn_pos)
	return prop

func check_evaporate_props_in_radius(center_x: int, center_y: int, radius: int) -> int:
	var half: float = float(FluidSim.GRID_SIZE) * 0.5
	var center_world: Vector2 = Vector2(float(center_x) - half + 0.5, float(center_y) - half + 0.5)
	var r2: float = float(radius * radius)
	var total_bonus: int = 0

	for i in range(active_props.size() - 1, -1, -1):
		var p: FloatingProp = active_props[i]
		if not is_instance_valid(p) or p.has_plunged:
			continue

		var p_pos2: Vector2 = Vector2(p.position.x, p.position.z)
		if center_world.distance_squared_to(p_pos2) <= r2:
			var pts: int = p.gift_value * 25
			total_bonus += pts
			Sfx.play("boil")
			emit_signal("prop_vaporized_in_steam", _get_prop_display_name(p.prop_class), p.donor_name, pts)
			_spawn_steam_confetti_vfx(p.position)
			active_props.remove_at(i)
			p.trigger_steam_boil()

	return total_bonus

func _on_prop_plunged(prop: FloatingProp) -> void:
	Sfx.play("plunge")
	emit_signal("prop_plunged", _get_prop_display_name(prop.prop_class), prop.donor_name)
	active_props.erase(prop)

func _on_prop_boiled(prop: FloatingProp) -> void:
	active_props.erase(prop)

func _get_prop_display_name(p_class: FloatingProp.PropClass) -> String:
	match p_class:
		FloatingProp.PropClass.RUBBER_DUCK:
			return "Rubber Duck"
		FloatingProp.PropClass.GIFT_CRATE:
			return "Gift Crate"
		FloatingProp.PropClass.HEAVY_ANCHOR:
			return "Heavy Anchor"
		FloatingProp.PropClass.STREAMER_MASCOT:
			return "Streamer Mascot"
		_:
			return "Prop"

func _spawn_splash_vfx(pos: Vector3) -> void:
	Sfx.play("splash")
	# A lit, nearly opaque white torus read as a solid donut lying on the water. An unshaded
	# additive ring that fades out reads as spray instead, and the thin profile keeps it from
	# covering the prop it belongs to.
	var ring: MeshInstance3D = MeshInstance3D.new()
	var torus: TorusMesh = TorusMesh.new()
	torus.inner_radius = 0.26
	torus.outer_radius = 0.34
	ring.mesh = torus
	ring.position = Vector3(pos.x, pos.y + 0.06, pos.z)

	var mat: StandardMaterial3D = StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.albedo_color = Color(0.55, 0.85, 1.0, 0.55)
	ring.material_override = mat
	add_child(ring)

	var tw: Tween = create_tween().set_parallel(true)
	tw.tween_property(ring, "scale", Vector3(3.4, 0.25, 3.4), 0.5).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tw.tween_property(mat, "albedo_color:a", 0.0, 0.5).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tw.chain().tween_callback(ring.queue_free)

## Soft round falloff, generated once: a plain sphere is a hard-edged ball, and a puff needs
## alpha that reaches zero at its rim or the quad shows its own square.
static var _puff_texture: ImageTexture

func puff_texture() -> ImageTexture:
	if _puff_texture:
		return _puff_texture
	var size: int = 64
	var img: Image = Image.create(size, size, false, Image.FORMAT_RGBA8)
	var centre: Vector2 = Vector2(size, size) * 0.5
	for y in size:
		for x in size:
			var d: float = (Vector2(x + 0.5, y + 0.5) - centre).length() / (size * 0.5)
			var a: float = clampf(1.0 - d, 0.0, 1.0)
			img.set_pixel(x, y, Color(1.0, 1.0, 1.0, a * a))
	_puff_texture = ImageTexture.create_from_image(img)
	return _puff_texture

func _spawn_steam_confetti_vfx(pos: Vector3) -> void:
	# Three billboarded soft puffs rising and fading, with the group freed once they are gone.
	var puff: Node3D = Node3D.new()
	puff.position = pos
	add_child(puff)
	var offsets: Array[Vector3] = [
		Vector3(0.0, 0.2, 0.0),
		Vector3(-0.4, -0.05, 0.25),
		Vector3(0.35, 0.1, -0.25),
	]
	for i in offsets.size():
		var quad: MeshInstance3D = MeshInstance3D.new()
		var mesh: QuadMesh = QuadMesh.new()
		mesh.size = Vector2(1.5, 1.5)
		quad.mesh = mesh
		quad.position = offsets[i]
		quad.scale = Vector3.ONE * 0.45
		var mat: StandardMaterial3D = StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		mat.albedo_texture = puff_texture()
		mat.albedo_color = Color(1.0, 0.97, 0.92, 0.5)
		quad.material_override = mat
		puff.add_child(quad)

		var tw: Tween = create_tween().set_parallel(true)
		tw.tween_property(quad, "scale", Vector3.ONE * (2.2 + float(i) * 0.35), 0.6) \
			.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
		tw.tween_property(quad, "position", offsets[i] + Vector3(0.0, 1.7 + float(i) * 0.2, 0.0), 0.6)
		tw.tween_property(mat, "albedo_color:a", 0.0, 0.6).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)

	var done: Tween = create_tween()
	done.tween_interval(0.65)
	done.tween_callback(puff.queue_free)
