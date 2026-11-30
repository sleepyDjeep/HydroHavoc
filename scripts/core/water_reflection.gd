class_name WaterReflection
extends Node

## Planar reflection for the water surface: a second camera is mirrored through the water
## plane and the scene re-rendered from below into a half-resolution SubViewport. The water
## shader samples that image with the screen UV flipped on x, so a prop standing above the
## pool appears mirrored under it instead of the surface only carrying a sky tint.
##
## The plane is the mean surface height of the wet cells, refreshed with the water mesh (30 Hz),
## not a per-pixel plane: the wave displacement is a few centimetres, far below what a mirror
## image at this camera distance shows. The water mesh is moved to its own render layer so the
## reflection pass cannot see itself (and recurse).
##
## This is a real mirrored render but not a screen-space effect, so it works on the
## Compatibility renderer the web build uses; the half-resolution target keeps the cost of the
## extra scene pass off the frame budget the bench pins.

## The mirror is a soft, low-contrast image under a translucent surface, so it is rendered at
## 40% of the screen every frame. A half-resolution pass cost about 2.5 ms of the 95th
## percentile; throttling the viewport to UPDATE_ONCE every other frame made that worse (a
## waiting render target stalls the pipeline), so the savings come from resolution alone.
const RESOLUTION_SCALE: float = 0.4

const WATER_LAYER: int = 2
## Nameplates sit on layer 3 (value 4); a mirrored billboard would show its text backwards.
const NAMEPLATE_LAYER: int = 4

var source_camera: Camera3D
var viewport: SubViewport
var mirror_camera: Camera3D
var texture: ViewportTexture
var _size: Vector2i = Vector2i.ZERO
var _frames: int = 0

func setup(camera: Camera3D, water_mesh: MeshInstance3D) -> void:
	source_camera = camera
	# Layer 2 only: the main camera sees everything, the mirror camera's mask skips this bit.
	water_mesh.layers = WATER_LAYER

	viewport = SubViewport.new()
	viewport.name = "ReflectionViewport"
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	viewport.transparent_bg = false
	viewport.msaa_3d = Viewport.MSAA_DISABLED
	add_child(viewport)
	viewport.world_3d = get_viewport().world_3d

	mirror_camera = Camera3D.new()
	mirror_camera.name = "ReflectionCamera"
	mirror_camera.cull_mask = 0xFFFFF & ~(WATER_LAYER | NAMEPLATE_LAYER)
	viewport.add_child(mirror_camera)
	mirror_camera.current = true
	texture = viewport.get_texture()

## Mirrors @source_camera through the horizontal plane at @plane_y and refreshes the target
## size if the window changed (the web canvas resizes independently of the project settings).
func update(plane_y: float) -> void:
	if mirror_camera == null or source_camera == null:
		return
	var screen: Vector2 = get_viewport().get_visible_rect().size
	var target: Vector2i = Vector2i(maxi(2, int(screen.x * RESOLUTION_SCALE)),
		maxi(2, int(screen.y * RESOLUTION_SCALE)))
	if target != _size:
		_size = target
		viewport.size = target
	mirror_camera.fov = source_camera.fov
	mirror_camera.near = source_camera.near
	mirror_camera.far = source_camera.far

	var source: Transform3D = source_camera.global_transform
	var position: Vector3 = source.origin
	position.y = 2.0 * plane_y - position.y
	# Directions reflect the same way positions do; the reflected "up" points down, which is
	# what makes the image upright in the mirror without flipping the camera's handedness
	# (a negative-determinant basis would invert triangle winding and cull every terrain face).
	var forward: Vector3 = -source.basis.z
	forward.y = -forward.y
	var up: Vector3 = source.basis.y
	up.y = -up.y
	if absf(forward.normalized().dot(up.normalized())) > 0.999:
		up = Vector3(0.0, 0.0, 1.0)
	mirror_camera.global_transform = Transform3D(Basis(), position)
	mirror_camera.look_at(position + forward, up)
