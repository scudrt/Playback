@tool

extends MeshInstance3D
class_name Line3D


enum TextureMode {
	TILE,
	SCALE,
	REPEAT
}

enum BillboardMode {
	VIEW,
	PLANE,
	NONE,
	Y_AXIS,
}

enum BlendMode {
	SOLID,
	TRANSPARENT_MIX,
	TRANSPARENT_ADDITIVE
}

@export_range(0.0, 1.0) var width: float = 1:
	set(value):
		width = value
		_try_auto_rebuild()
@export var width_curve: Curve = Curve.new():
	set(value):
		width_curve = value
		width_curve.min_value = 1.0
		width_curve.max_value = 1.0
		width_curve.add_point(Vector2(0.0, 1.0))
		_try_auto_rebuild()
@export var gradient: Gradient = Gradient.new():
	set(value):
		gradient = value
		_try_auto_rebuild()
@export var alpha: float = 1.0:
	set(value):
		alpha = value
		_try_auto_rebuild()
@export var use_global_space: bool = false : set = _set_use_global_space
@export var points: PackedVector3Array:
	set(value):
		points = value
		_try_auto_rebuild()

@export_group("Texture")
@export var use_texture: bool = false:
	set(value):
		use_texture = value
		_update_shader_params()
@export var texture_map: Texture2D:
	set(value):
		texture_map = value
		_update_shader_params()
@export var texture_mode: TextureMode = TextureMode.TILE:
	set(value):
		texture_mode = value
		_update_shader_params()
@export var texture_scale: Vector2 = Vector2(1.0, 1.0):
	set(value):
		texture_scale = value
		_update_shader_params()
@export var texture_offset: float = 0.0:
	set(value):
		texture_offset = value
		_update_shader_params()

@export_group("Rendering")
@export var billboard_mode: BillboardMode = BillboardMode.VIEW:
	set(value):
		billboard_mode = value
		_update_shader_params()
@export var blend_mode: BlendMode = BlendMode.TRANSPARENT_MIX:
	set(value):
		blend_mode = value
		_update_shader_params()
@export_range(0.0, 1.0) var softness: float = 0.0:
	set(value):
		softness = value
		_update_shader_params()

@export_group("Curve")
@export var use_curve: bool = false:
	set(value):
		use_curve = value
		_try_auto_rebuild()
@export var curve_height: float = 1.0:
	set(value):
		curve_height = value
		_try_auto_rebuild()
@export var curve_segments: int = 20:
	set(value):
		curve_segments = value
		_try_auto_rebuild()

var _vertices: PackedVector3Array
var _tangents: PackedVector3Array
var _colors: PackedColorArray
var _uvs: PackedVector2Array
var _indices: PackedInt32Array
var _arrays: Array
var _auto_rebuild: bool = true
@export var _shader_material: ShaderMaterial:
	set(value):
		_shader_material = value
		_setup_material()
		_try_auto_rebuild()


func _init() -> void:

	_arrays.resize(Mesh.ARRAY_MAX)
	_arrays[Mesh.ARRAY_VERTEX] = _vertices;
	_arrays[Mesh.ARRAY_NORMAL] = _tangents;
	_arrays[Mesh.ARRAY_COLOR] = _colors;
	_arrays[Mesh.ARRAY_TEX_UV] = _uvs;
	_arrays[Mesh.ARRAY_INDEX] = _indices;


func _enter_tree() -> void:

	_setup_material()
	rebuild()

	if Engine.is_editor_hint():
		set_process(true)


func _exit_tree() -> void:

	if Engine.is_editor_hint():
		set_process(false)


func _validate_property(property: Dictionary) -> void:

	if property.name == "mesh":
		property.usage = PROPERTY_USAGE_NONE


func _setup_material() -> void:
	if not mesh:
		mesh = ArrayMesh.new()
	if not _shader_material:
		var shader = load("res://assets/shader/line3d.gdshader")
		_shader_material = ShaderMaterial.new()
		_shader_material.shader = shader
	self.set_material_override(_shader_material)
	_update_shader_params()

func _update_shader_params() -> void:

	if not _shader_material:
		return
	
	_shader_material.set_shader_parameter("use_texture", use_texture)
	_shader_material.set_shader_parameter("texture_map", texture_map)
	_shader_material.set_shader_parameter("texture_mode", int(texture_mode))
	_shader_material.set_shader_parameter("texture_scale", texture_scale)
	_shader_material.set_shader_parameter("texture_offset", texture_offset)
	_shader_material.set_shader_parameter("billboard_mode", int(billboard_mode))
	_shader_material.set_shader_parameter("blend_mode", int(blend_mode))
	_shader_material.set_shader_parameter("softness", softness)


func rebuild() -> void:

	if not is_inside_tree():
		return

	if not mesh:
		mesh = ArrayMesh.new()

	var am := mesh as ArrayMesh
	am.clear_surfaces()

	var working_points := points
	if use_curve and points.size() >= 2:
		working_points = _generate_curve_points()

	var point_count := working_points.size()
	if point_count < 2:
		return

	_vertices.resize(point_count * 2)
	_tangents.resize(point_count * 2)
	_colors.resize(point_count * 2)
	_uvs.resize(point_count * 2)
	_indices.resize(point_count * 2)

	var half_width := width / 2
	var inv_global_tf: Transform3D

	if use_global_space:
		inv_global_tf = global_transform.inverse()

	for i in point_count:

		var j0 := i * 2
		var j1 := j0 + 1

		var p := working_points[i]
		if use_global_space:
			p = inv_global_tf * p
		_vertices[j0] = p
		_vertices[j1] = p

		var tangent: Vector3
		if i == 0:
			tangent = (working_points[i + 1] - p).normalized()
		elif i == point_count - 1:
			tangent = (p - working_points[i - 1]).normalized()
		else:
			tangent = (p - working_points[i - 1]).lerp(working_points[i + 1] - p, 0.5).normalized()
		_tangents[j0] = tangent
		_tangents[j1] = tangent

		var u := float(i) / (point_count - 1)

		var c := gradient.sample(u)
		c.a *= alpha
		_colors[j0] = c
		_colors[j1] = c

		# var v := half_width * width_curve.sample(u)
		var v := half_width
		_uvs[j0] = Vector2(u, -v)
		_uvs[j1] = Vector2(u, v)

		_indices[j0] = j0
		_indices[j1] = j1

	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLE_STRIP, _arrays)
	
	# if _shader_material:
	# 	self.set_material_override(_shader_material)


func _generate_curve_points() -> PackedVector3Array:

	if points.size() < 2:
		return points
	
	var curve_points := PackedVector3Array()
	var start := points[0]
	var end := points[points.size() - 1]
	
	var mid_point := (start + end) / 2.0
	mid_point.y += curve_height
	
	var segments: int = max(curve_segments, 2)
	for i in range(segments + 1):
		var t: float = float(i) / segments
		var point: Vector3 = _quadratic_bezier(start, mid_point, end, t)
		curve_points.append(point)
	
	return curve_points


func _quadratic_bezier(p0: Vector3, p1: Vector3, p2: Vector3, t: float) -> Vector3:

	var one_minus_t := 1.0 - t
	return one_minus_t * one_minus_t * p0 + 2.0 * one_minus_t * t * p1 + t * t * p2


func _try_auto_rebuild() -> void:

	# if Engine.is_editor_hint() and _auto_rebuild:
	rebuild()


func _set_use_global_space(use: bool) -> void:

	use_global_space = use
	if Engine.is_editor_hint():
		rebuild()


func set_curve_from_two_points(start: Vector3, end: Vector3, height: float = 1.0) -> void:

	curve_height = height
	points = PackedVector3Array([start, end])
