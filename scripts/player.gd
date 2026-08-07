extends CharacterBody3D

## 玩家 3D 移动控制脚本
## 挂载在 Player 节点上（CharacterBody3D，带碰撞，会被镜子等碰撞体挡住）。
## - WASD 键盘移动：通过 velocity + move_and_slide 移动（受碰撞约束）
## - 鼠标视角移动：
##   * 偏航(左右)：旋转 MeshInstance3D（头颅转身）+ 驱动 PhantomCamera 环绕偏航
##   * 俯仰(上下)：只驱动 PhantomCamera 环绕俯仰（头颅不俯仰，否则会让镜头侧滚）
## - 说明：PhantomCamera 第三人称会自动跟随 MeshInstance3D 的位置，但环绕角度不会
##   自动读取头颅旋转，必须通过 set_third_person_rotation 驱动 spring arm。

## WASD 移动速度（米/秒）
@export var move_speed: float = 5.0

## 重力加速度（米/秒²），用于把角色压在地板上
@export var gravity: float = 9.8

## 鼠标灵敏度（弧度/像素）
@export var mouse_sensitivity: float = 0.0025

## 俯仰角下限（度）
@export var min_pitch: float = -80.0
## 俯仰角上限（度）
@export var max_pitch: float = 80.0

## 跟随玩家的 PhantomCamera3D 节点路径（留空则在场景中自动查找）
@export var phantom_camera_path: NodePath

## 破碎镜子
# @export var stm_instance : STMInstance3D
@export var mirror : Mirror3D
# @export var stm_instance1 : STMInstance3D

@onready var _mesh_instance: MeshInstance3D = $MeshInstance3D

var _phantom_camera: PhantomCamera3D
# 当前偏航角（绕 Y，弧度），由鼠标 X 控制
var _yaw: float = 0.0
# 当前俯仰角（绕 X，弧度），由鼠标 Y 控制
var _pitch: float = 0.0


func _ready() -> void:
	# 以编辑器中的初始朝向作为起点，避免运行时视角跳变
	_yaw = _mesh_instance.global_rotation.y
	_pitch = 0.0
	# 显式解析 PhantomCamera 引用（@export 节点类型在运行时不一定自动解析，故用 NodePath + get_node）
	_phantom_camera = get_node_or_null(phantom_camera_path) as PhantomCamera3D
	if not is_instance_valid(_phantom_camera):
		_phantom_camera = _find_phantom_camera()
	if not is_instance_valid(_phantom_camera):
		push_warning("[Player] 未找到 PhantomCamera3D，鼠标视角将无法驱动镜头环绕")
	else:
		print("[Player] phantom_camera = ", _phantom_camera)
	_apply_rotation()
	# 捕获鼠标，实现鼠标视角控制
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
		# 鼠标左右 → 偏航
		_yaw -= event.relative.x * mouse_sensitivity
		# 鼠标上下 → 俯仰
		_pitch -= event.relative.y * mouse_sensitivity
		_pitch = clampf(_pitch, deg_to_rad(min_pitch), deg_to_rad(max_pitch))
		_apply_rotation()

	# ESC 释放 / 重新捕获鼠标，便于在窗口间操作
	if event.is_action_pressed("ui_cancel"):
		if Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
			Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
		else:
			Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

# Break the mesh when you press the SPACE key, restore it with R
func _input(event: InputEvent) -> void:
	# Check if the event is a key press
	var key_event = event as InputEventKey
	# Ignore invalid / repeat events so each press only triggers once
	if !mirror or !key_event or !key_event.is_pressed() or key_event.is_echo():
		return

	# Break the mirror when SPACE is pressed
	if key_event.keycode == KEY_SPACE:
		mirror.safe_break_window()
	# Restore the mirror when R is pressed
	elif key_event.keycode == KEY_R:
		mirror.restore_window()

func _physics_process(delta: float) -> void:
	# 重力：离开地面时下落，把角色压在地板上
	if not is_on_floor():
		velocity.y -= gravity * delta

	# 直接读取 WASD 按键（无需在 InputMap 中配置动作）
	var input_dir := Vector2.ZERO
	if Input.is_key_pressed(KEY_W): input_dir.y -= 1.0
	if Input.is_key_pressed(KEY_S): input_dir.y += 1.0
	if Input.is_key_pressed(KEY_A): input_dir.x -= 1.0
	if Input.is_key_pressed(KEY_D): input_dir.x += 1.0
	input_dir = input_dir.normalized()

	# 以头颅（MeshInstance3D）的全局朝向为基准计算移动方向，使 WASD 跟随视角
	var forward := -_mesh_instance.global_basis.z  # 头颅前方（-Z）
	forward.y = 0.0
	forward = forward.normalized()
	var right := _mesh_instance.global_basis.x  # 头颅右方（+X）
	right.y = 0.0
	right = right.normalized()

	# W(input_dir.y=-1)→前方，D(input_dir.x=+1)→右方
	var direction := forward * -input_dir.y + right * input_dir.x
	direction = direction.normalized()

	# 水平速度由输入驱动，垂直速度由重力驱动；move_and_slide 处理碰撞（含被镜子挡住）
	velocity.x = direction.x * move_speed
	velocity.z = direction.z * move_speed

	move_and_slide()


func _apply_rotation() -> void:
	# 头颅只偏航（转身）。俯仰不放头颅上，避免 Y 轴倾斜导致镜头侧滚。
	_mesh_instance.global_rotation = Vector3(0.0, _yaw, 0.0)
	# 镜头环绕角度（偏航+俯仰）由 spring arm 控制，这是第三人称下唯一能让镜头环绕的方式
	if is_instance_valid(_phantom_camera):
		_phantom_camera.set_third_person_rotation(Vector3(_pitch, _yaw, 0.0))


func _find_phantom_camera() -> PhantomCamera3D:
	var scene_root := get_tree().current_scene
	if is_instance_valid(scene_root):
		for n in scene_root.find_children("*", &"PhantomCamera3D", true, false):
			return n
	return null
