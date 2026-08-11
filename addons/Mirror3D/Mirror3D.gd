@tool
class_name Mirror3D
extends Node3D

## The size of the mirror quad mesh in units.
@export var size:Vector2 = Vector2(1, 1) :
	set(value):
		config_dirty = true
		size = value
	#end
#end
## The number of pixels to render per unit.
@export var pixels_per_unit:int = 200 :
	set(value):
		config_dirty = true
		pixels_per_unit = value
	#end
#end
## If true, uses a linear (anti-aliased) filter, otherwise, uses a nearest (aliased) filter.
@export var use_linear_filter:bool = true :
	set(value):
		config_dirty = true
		use_linear_filter = value
	#end
#end
## The modulate applied to the mirror.
@export var color:Color = Color(0.9, 0.97, 0.94) :
	set(value):
		config_dirty = true
		color = value
	#end
#end
## The amount to use the distortion texture.
@export_range(0, 100, 0.01) var distortion:float = 0.0 :
	set(value):
		config_dirty = true
		distortion = value
	#end
#end
## The noise texture to distort the mirror with.
@export var distortion_texture:Texture2D = null :
	set(value):
		config_dirty = true
		distortion_texture = value
	#end
#end
## The mask texture the mirror uses.
@export var mask_texture:Texture2D = null :
	set(value):
		config_dirty = true
		mask_texture = value
	#end
#end
## The visibility layers rendered by the mirror.
@export_flags_3d_render var cull_mask:int = 0xFFFFF :
	set(value):
		config_dirty = true
		cull_mask = value
	#end
#end
## The minimum distance of objects the mirror will render.
@export var cull_near:float = 0.05
## The maximum distance of objects the mirror will render.
@export var cull_far:float = 50.0
## The maximum distance of the player camera before the mirror is frozen.
@export var freeze_distance:float = 50.0
## The maximum number of mirror updates per second. If negative, unlimited.
@export var max_fps:float = -1.0
## Duration (seconds) of the shard lerp-back animation when restoring a broken mirror.
@export var restore_duration:float = 1.0
## Thickness (depth) of the mirror's own collision box, kept in sync with the mirror size.
@export var collision_depth: float = 0.1:
	set(value):
		collision_depth = value
		if _mirror_shape:
			_mirror_shape.size = Vector3(size.x, size.y, value)

## The viewport used to render the mirror.
@onready var mirror_viewport:SubViewport = $Viewport
## The viewport camera used to sample the mirror.
@onready var mirror_camera:Camera3D = $Viewport/Camera
## The quad mesh instance used to display the mirror.
@onready var mirror_quad:MeshInstance3D = $Quad
@onready var breakable_quad : CSGPolygon3D = $BreakQuad
## If true, the mirror will be reconfigured on the next frame.
var config_dirty:bool = true
## The number of seconds since the mirror was updated.
var time_since_update:float = 0.0
## If true, the mirror will be updated on the next frame regardless of max_fps.
var time_update_dirty:bool = true

# --- MIRROR BODY COLLISION ---
# Mirror's own StaticBody3D, sized to match `size`. Disabled while broken so
# shards/objects can pass through, re-enabled when the mirror is restored.
var _mirror_body: StaticBody3D
var _mirror_collision: CollisionShape3D
var _mirror_shape: BoxShape3D

# --- WOBBLE ---
# Decaying rotation shake used for the "empty-hand slap" interaction.
var _wobble_tween: Tween

func _ready():
	breakable_quad.visible = false
	# Listen for the breakable glass finishing a restore so we can swap visibility back.
	if breakable_quad.has_signal("restore_complete"):
		breakable_quad.connect("restore_complete", _on_breakable_restore_complete)
	# Build the mirror's own collision body at runtime only (not in the editor).
	if not Engine.is_editor_hint():
		_create_mirror_body()

func safe_break_window():
	mirror_quad.visible = false
	breakable_quad.visible = true
	breakable_quad.safe_break_window()
	# Disable the mirror's own collision so the broken shards can fly through.
	if _mirror_collision:
		_mirror_collision.disabled = true

## Restores a broken mirror: lerps the shards back into place, then re-shows the mirror.
func restore_window() -> void:
	# Nothing to do if the mirror isn't currently broken.
	if mirror_quad.visible:
		return
	breakable_quad.restore_window(restore_duration)

func _on_breakable_restore_complete() -> void:
	mirror_quad.visible = true
	breakable_quad.visible = false
	# Re-enable the mirror's own collision now that it is whole again.
	if _mirror_collision:
		_mirror_collision.disabled = false

## Empty-hand interaction: makes the intact mirror wobble like slapped
## reinforced glass, without breaking it. Does nothing if already broken.
func wobble() -> void:
	if not mirror_quad.visible:
		return
	if is_instance_valid(_wobble_tween):
		_wobble_tween.kill()
	var base := rotation
	_wobble_tween = create_tween()
	_wobble_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	# Decaying oscillation: swing around Y + slight twist around Z.
	var swings: Array[Vector3] = [
		Vector3(0.0, 0.06, 0.02),
		Vector3(0.0, -0.04, -0.015),
		Vector3(0.0, 0.02, 0.008),
	]
	for swing in swings:
		_wobble_tween.tween_property(self, "rotation", base + swing, 0.07)
	_wobble_tween.tween_property(self, "rotation", base, 0.1)

## Builds the mirror's own StaticBody3D collision, sized to match `size`.
func _create_mirror_body() -> void:
	_mirror_body = StaticBody3D.new()
	_mirror_body.name = "MirrorBody"
	add_child(_mirror_body)

	_mirror_collision = CollisionShape3D.new()
	_mirror_body.add_child(_mirror_collision)

	_mirror_shape = BoxShape3D.new()
	_mirror_shape.size = Vector3(size.x, size.y, collision_depth)
	_mirror_collision.shape = _mirror_shape

## Updates the mirror.
func _process(delta:float)->void:
	# Ensure visible
	if !is_visible_in_tree():
		return
	#end
	
	# Get player camera viewing mirror
	var player_camera:Camera3D
	if Engine.is_editor_hint():
		player_camera = Engine.get_singleton(&"EditorInterface").get_editor_viewport_3d().get_camera_3d()
	else:
		player_camera = get_viewport().get_camera_3d()
	#end
	# Ensure player camera exists
	if !is_instance_valid(player_camera):
		return
	#end
	
	# Ensure enough time passed since last update
	if time_update_dirty:
		time_update_dirty = false
	else:
		if max_fps >= 0:
			time_since_update += delta
			if time_since_update < (1.0 / max_fps):
				mirror_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
				return
			#end
		#end
	#end
	mirror_viewport.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
	time_since_update = 0.0
	
	# Freeze mirror if player is far away
	if global_position.distance_to(player_camera.global_position) >= freeze_distance:
		mirror_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
		return
	else:
		mirror_viewport.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
	#end
	
	# Configure mirror
	if config_dirty:
		if !is_instance_valid(breakable_quad):
			breakable_quad = $BreakQuad
		config_dirty = false
		var viewport_texture:ViewportTexture = mirror_viewport.get_texture()
		var quad_material:ShaderMaterial = mirror_quad.get_active_material(0)
		mirror_camera.cull_mask = cull_mask
		mirror_quad.mesh.size = size
		mirror_viewport.size = size * pixels_per_unit
		breakable_quad.polygon = PackedVector2Array([
			Vector2(-size.x / 2, -size.y / 2)
			, Vector2(-size.x / 2, size.y / 2)
			, Vector2(size.x / 2, size.y / 2)
			, Vector2(size.x / 2, -size.y / 2)
		])
		if _mirror_shape:
			_mirror_shape.size = Vector3(size.x, size.y, collision_depth)
		quad_material.set_shader_parameter(&"color", color)
		quad_material.set_shader_parameter(&"mirror_texture_linear", viewport_texture if use_linear_filter else null)
		quad_material.set_shader_parameter(&"mirror_texture_nearest", viewport_texture if !use_linear_filter else null)
		quad_material.set_shader_parameter(&"use_mirror_texture_linear", use_linear_filter)
		quad_material.set_shader_parameter(&"distortion_texture_linear", distortion_texture if use_linear_filter else null)
		quad_material.set_shader_parameter(&"distortion_texture_nearest", distortion_texture if !use_linear_filter else null)
		quad_material.set_shader_parameter(&"use_distortion_texture_linear", use_linear_filter)
		quad_material.set_shader_parameter(&"distortion_strength", distortion)
		quad_material.set_shader_parameter(&"mask_texture_linear", mask_texture if use_linear_filter else null)
		quad_material.set_shader_parameter(&"mask_texture_nearest", mask_texture if !use_linear_filter else null)
		quad_material.set_shader_parameter(&"use_mask_texture_linear", use_linear_filter)
	#end
	
	# Transform mirror camera to opposite side of mirror plane
	var mirror_normal:Vector3 = mirror_quad.global_basis.z
	var mirror_transform:Transform3D = get_mirror_transform(mirror_normal, mirror_quad.global_position)
	mirror_camera.global_transform = mirror_transform * player_camera.global_transform
	
	# Look perpendicular into mirror plane for frustum camera
	mirror_camera.global_transform = mirror_camera.global_transform.looking_at(
		(mirror_camera.global_position / 2.0) + (player_camera.global_position / 2.0),
		mirror_quad.global_basis.y
	)
	var camera_to_mirror_offset:Vector3 = mirror_quad.global_position - mirror_camera.global_position
	
	# Get near and far cull distances
	var near:float = abs(camera_to_mirror_offset.dot(mirror_normal)) + cull_near
	var far:float = camera_to_mirror_offset.length() + cull_far
	
	# Transform offset to camera's local coordinate system (frustum offset uses local space)
	var cam_to_mirror_offset_camera_local:Vector3 = mirror_camera.global_basis.inverse() * camera_to_mirror_offset
	var frustum_offset := Vector2(cam_to_mirror_offset_camera_local.x, cam_to_mirror_offset_camera_local.y)
	mirror_camera.set_frustum(size.x, frustum_offset, near, far)
#end

## Calculates the transformation that mirrors through the plane with the normal and offset.
static func get_mirror_transform(normal:Vector3, offset:Vector3)->Transform3D:
	var basis_x:Vector3 = Vector3(1, 0, 0) - (2 * Vector3(normal.x * normal.x, normal.x * normal.y, normal.x * normal.z))
	var basis_y:Vector3 = Vector3(0, 1, 0) - (2 * Vector3(normal.y * normal.x, normal.y * normal.y, normal.y * normal.z))
	var basis_z:Vector3 = Vector3(0, 0, 1) - (2 * Vector3(normal.z * normal.x, normal.z * normal.y, normal.z * normal.z))
	var origin:Vector3 = 2 * normal.dot(offset) * normal
	return Transform3D(basis_x, basis_y, basis_z, origin)
#end
