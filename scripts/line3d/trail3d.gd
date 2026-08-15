@tool
extends Line3D
class_name Trail3D


@export_range(0.01, 1.0) var max_section_length: float = 0.1
@export var limit_mode: LimitMode = LimitMode.TIME:
	set(value):
		limit_mode = value
		notify_property_list_changed()
@export_range(0.01, 10.0) var time_limit: float = 3.0
@export_range(0.05, 100.0) var length_limit: float = 5.0

var _prev_pos: Vector3
var _times: PackedFloat64Array


func _enter_tree() -> void:

	super._enter_tree()
	_prev_pos = global_position
	process_priority = 9999
	use_global_space = true
	points.clear()
	_times.clear()
	_refresh()


func _exit_tree() -> void:

	super._exit_tree()


func _process(delta: float) -> void:

	_refresh()


func _validate_property(property: Dictionary) -> void:

	if property.name == "time_limit":
		if limit_mode != LimitMode.TIME:
			property.usage &= ~PROPERTY_USAGE_EDITOR
	elif property.name == "length_limit":
		if limit_mode != LimitMode.LENGTH:
			property.usage &= ~PROPERTY_USAGE_EDITOR
	elif property.name == "points":
		property.usage = PROPERTY_USAGE_NONE
	elif property.name == "use_global_space":
		property.usage = PROPERTY_USAGE_NONE
	else:
		super._validate_property(property)


func _set_use_global_space(use: bool) -> void:

	super._set_use_global_space(true)


func _refresh() -> void:

	_auto_rebuild = false

	var pos := global_position
	var time := Time.get_ticks_msec() / 1000.0

	while points.size() < 2:
		points.insert(0, pos)
	while _times.size() < 2:
		_times.insert(0, time)

	points[0] = pos
	_times[0] = time
	_prev_pos = pos

	if points.size() >= 2:

		var leading := points[1]
		var from_leading := pos - leading
		var dist_from_leading := from_leading.length()

		if dist_from_leading > max_section_length:
			var dir_from_leading := from_leading / dist_from_leading
			var d: float = max_section_length
			while d < dist_from_leading:
				points.insert(1, leading + dir_from_leading * d)
				_times.insert(1, time)
				d += max_section_length

	if limit_mode == LimitMode.LENGTH:

		var last_index := points.size() - 1
		var total_length := 0.0
		for i in last_index:
			total_length += points[i].distance_to(points[i + 1])

		var extra_length := total_length - length_limit

		while extra_length > 0:
			var last_point := points[last_index]
			var last_last_point := points[last_index - 1]
			var last_section_length := last_point.distance_to(last_last_point)
			if last_section_length > extra_length:
				var shortened_section_length := last_section_length - extra_length
				points[last_index] = last_last_point + (last_point - last_last_point) * (shortened_section_length / last_section_length)
			else:
				points.remove_at(last_index)
				_times.remove_at(last_index)
				last_index -= 1
			extra_length -= last_section_length

	elif limit_mode == LimitMode.TIME:

		var last_index := _times.size() - 1
		var total_time := 0.0
		for i in last_index:
			total_time += _times[i] - _times[i + 1]

		var extra_time := total_time - time_limit

		while extra_time > 0:
			var last_time := _times[last_index]
			var last_last_time := _times[last_index - 1]
			var last_section_duration := last_last_time - last_time
			if last_section_duration > extra_time:
				var shortened_section_duration := last_section_duration - extra_time
				_times[last_index] = last_last_time + (last_time - last_last_time) * (shortened_section_duration / last_section_duration)
			else:
				points.remove_at(last_index)
				_times.remove_at(last_index)
				last_index -= 1
			extra_time -= last_section_duration

	rebuild()


enum LimitMode {
	TIME,
	LENGTH
}
