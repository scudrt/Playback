extends CharacterBody3D

## 玩家 3D 移动控制脚本
## 挂载在 Player 节点上（CharacterBody3D，带碰撞，会被镜子等碰撞体挡住）。
## - WASD 键盘移动：通过 velocity + move_and_slide 移动（受碰撞约束）
## - 鼠标视角移动：
##   * 偏航(左右)：旋转 MeshInstance3D（头颅转身）+ 驱动 PhantomCamera 环绕偏航
##   * 俯仰(上下)：只驱动 PhantomCamera 环绕俯仰（头颅不俯仰，否则会让镜头侧滚）
## - 说明：PhantomCamera 第三人称会自动跟随 MeshInstance3D 的位置，但环绕角度不会
##   自动读取头颅旋转，必须通过 set_third_person_rotation 驱动 spring arm。
## - 交互系统：
##   * 准星（屏幕中心）向前 raycast，检测范围内物体并显示交互文本
##   * E：拾取可装备物品（只能持有一件，拾取新物品自动放下旧的）/ 与可交互物品互动
##     * 准星没有对准任何可交互物体时，默认放下当前手持物品（从手里自由落体）
##   * R：回溯镜子状态（破碎则还原，未破碎不执行任何逻辑）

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

## 游戏内 UI（IngameUI 场景实例），用于显示交互文本与“按R回溯”提示
@export var ui: CanvasLayer

## 交互检测范围（米）：从准星（屏幕中心）向前发射 raycast
@export var interact_range: float = 3.0

@onready var _mesh_instance: MeshInstance3D = $MeshInstance3D
# 持握物品的挂载点（编辑器里摆在玩家身上），拾取到的物品会挂到它下面
@onready var _hand_item_anchor: Node3D = $MeshInstance3D/HandItemAnchor

var _phantom_camera: PhantomCamera3D
# 当前偏航角（绕 Y，弧度），由鼠标 X 控制
var _yaw: float = 0.0
# 当前俯仰角（绕 X，弧度），由鼠标 Y 控制
var _pitch: float = 0.0

# --- 物品系统 ---
# 当前装备的物品（只允许同时持有一件；拾取新物品会自动放下旧的）
var _held_item: Node3D = null
# 拾取前的父节点（放下/替换时 reparent 回去）
var _held_original_parent: Node = null
# 物品上的可视锚点（如 Sketchfab_model），用于把模型摆到持握位置
var _held_anchor: Node3D = null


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

# E 键交互（拾取/互动），R 键回溯镜子状态
func _input(event: InputEvent) -> void:
	var key_event = event as InputEventKey
	# Ignore invalid / repeat events so each press only triggers once
	if !key_event or !key_event.is_pressed() or key_event.is_echo():
		return

	# E：与准星所指物体交互（拾取可装备物品 / 互动可交互物品）
	if key_event.keycode == KEY_E:
		_interact()
	# R：回溯镜子状态（已破碎则还原；未破碎则 restore_window 内部直接返回，不执行任何逻辑）
	elif key_event.keycode == KEY_R:
		if mirror:
			mirror.restore_window()

func _process(_delta: float) -> void:
	# 持握物品跟随视角偏航
	_update_held_pose()
	# 每帧更新准星交互提示
	if ui:
		var target := _get_target()
		if target:
			ui.show_interaction(_build_interaction_text(target))
		else:
			ui.hide_interaction()

# --- 交互系统 ---

## 从准星（屏幕中心）向前发射 raycast，返回命中的可交互/可拾取节点
func _get_target() -> Node:
	var cam := get_viewport().get_camera_3d()
	if not is_instance_valid(cam):
		return null
	var center := get_viewport().get_visible_rect().size * 0.5
	var from := cam.project_ray_origin(center)
	var to := from + cam.project_ray_normal(center) * interact_range
	var space := get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.collide_with_bodies = true
	query.collide_with_areas = true
	var hit := space.intersect_ray(query)
	if hit.is_empty():
		return null
	# 向上查找：碰撞体可能是镜子 StaticBody 的 Child，或物品 Area3D 的 Child
	var n: Node = hit.get("collider")
	while is_instance_valid(n):
		if n.is_in_group("equippable") or n.is_in_group("interactable"):
			# 手里拿着的物品不参与检测
			if n == _held_item:
				return null
			return n
		n = n.get_parent()
	return null

func _build_interaction_text(target: Node) -> String:
	if target.is_in_group("equippable"):
		var drop_hint := "（自动放下当前物品）" if _held_item else ""
		return "按 E 拾取 %s%s" % [target.name, drop_hint]
	if target.is_in_group("interactable"):
		if _is_holding_hammer():
			return "按 E 砸碎镜子"
		return "按 E 拍打镜子"
	return ""

func _interact() -> void:
	var target := _get_target()
	if target == null:
		# 没有对准其他可交互/可拾取的物体：默认放下当前手持物品
		if _held_item:
			_drop_item()
		return
	if target.is_in_group("equippable"):
		_pickup(target as Node3D)
	elif target.is_in_group("interactable"):
		var mirror_obj := target as Mirror3D
		if mirror_obj:
			# 手持锤子 → 砸碎；空手（或持其他物品）→ 拍打晃动，不破碎
			if _is_holding_hammer():
				mirror_obj.safe_break_window()
			else:
				mirror_obj.wobble()

func _is_holding_hammer() -> bool:
	return _held_item != null and _held_item.name == "Hammer"

func _pickup(item: Node3D) -> void:
	if item == null or item == _held_item:
		return
	# 只允许持有一件物品：先放下当前物品（从当前位置自由落体掉落）
	if _held_item:
		_drop_item()
	_held_item = item
	_held_original_parent = item.get_parent()
	_held_anchor = item.get_node_or_null("Sketchfab_model") as Node3D
	# 拾取后物品不再有物理特性（冻结刚体），只剩显示作用；挂到 HandItemAnchor 下跟随玩家
	if item is RigidBody3D:
		var rb := item as RigidBody3D
		rb.freeze = true
		rb.linear_velocity = Vector3.ZERO
		rb.angular_velocity = Vector3.ZERO
	item.reparent(_hand_item_anchor, false)
	_update_held_pose()

func _drop_item() -> void:
	if _held_item == null:
		return
	var item := _held_item
	var parent := _held_original_parent
	_held_item = null
	_held_original_parent = null
	_held_anchor = null
	# 保持当前（手持）的全局变换，reparent 回场景后从手里位置自由落体
	if is_instance_valid(parent):
		item.reparent(parent, true)
	# 解冻恢复物理模拟：从当前位置受重力自然掉落，而不是放回原位置
	if item is RigidBody3D:
		(item as RigidBody3D).freeze = false

## 把持握物品对齐到 HandItemAnchor（物品挂在它下面，跟随玩家）。
## 物品原点可能不在模型几何中心（如 Hammer 的 Sketchfab_model 带偏移），
## 用锚点位置补偿，让模型主体落在 HandItemAnchor 处。
func _update_held_pose() -> void:
	if _held_item == null:
		return
	var local := Transform3D(Basis.IDENTITY, Vector3.ZERO)
	if _held_anchor:
		local.origin = -_held_anchor.position
	_held_item.transform = local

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
