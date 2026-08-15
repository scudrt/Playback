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
## - 激光开门（手持 LazerGun 时持续发射，最长 laser_max_length 米）：
##   * 光束从枪口（LazerGun 原点）发出，指向当前相机中心点（准星射线方向）
##   * 光束命中完好镜面上"开关图像"的位置（即镜子中显示的场景 Switch）时开门；
##     判定方式是把 Switch 世界坐标投影到镜面，与光束打在镜面上的点比较
##   * 镜子破碎时碰撞体禁用、光束直接穿过，且无法触发开门条件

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

## 激光枪光束最大长度（米）：拾起 LazerGun 后从枪口沿视线发射，
## 命中完好镜子后穿过镜面继续延伸；破碎的镜子会让光束直接穿过但无法触发开门
@export var laser_max_length: float = 20.0
## 开门条件满足后播放 Open 动画的门 AnimationPlayer（LightOpenDoor/AnimationPlayer）
@export var door_animation_player: AnimationPlayer

## 开关命中判定阈值（镜面归一化 UV [-1,1] 空间，x 对应镜面宽度方向、y 对应高度方向）：
## 光束打在镜面上的点，与"Switch 投影到镜面的位置"的差值落在该矩形内，即视为射中镜子中的开关
@export var switch_hit_threshold: Vector2 = Vector2(0.12, 0.2)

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

# --- 激光开门（LazerGun） ---
# 光束可视化根节点（拾起 LazerGun 时启用；最多两段：枪口→镜面、镜面→开关）
var _beam_root: Node3D
var _beam_segments: Array[MeshInstance3D] = []
# 门是否已打开（只触发一次）
var _door_opened: bool = false
# 调试：上次打印过的激光命中信息（命中对象变化时才打印，避免每帧刷屏）
var _last_laser_hit_log: String = ""
# 开关节点（door_switch 分组），首次使用时缓存
var _door_switch_node: Node3D = null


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
	# 初始化激光光束可视化（默认隐藏，拾起 LazerGun 后显示）
	_setup_laser_beam()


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
	# 每帧更新激光光束（仅持枪时启用）
	_update_laser()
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

# --- 激光开门（LazerGun） ---

## 是否正手持 LazerGun（拾起后持续发射激光）
func _get_held_lazer_gun() -> Node3D:
	if _held_item != null and _held_item.name == "LazerGun":
		return _held_item
	return null

## 创建激光光束可视化（两段发光圆柱，段0=枪口→镜面，段1=镜面→开关/尽头）
func _setup_laser_beam() -> void:
	_beam_root = Node3D.new()
	_beam_root.name = "LaserBeam"
	_beam_root.visible = false
	add_child(_beam_root)
	for i in 2:
		var seg := MeshInstance3D.new()
		seg.name = "Segment%d" % i
		# 第二段（穿过镜面的检测光线）设为 HideInMirror 层：只供玩家主视角看到，
		# 镜子（Mirror3D 的 cull_mask 排除该层）中不显示，避免镜子中出现"检测用"光线
		if i == 1:
			seg.layers = 1 << 2  # HideInMirror（3d_render/layer_3 = 4）
		var cyl := CylinderMesh.new()
		cyl.top_radius = 0.02
		cyl.bottom_radius = 0.02
		cyl.height = 1.0
		cyl.radial_segments = 8
		seg.mesh = cyl
		seg.material_override = _make_laser_material()
		seg.visible = false
		_beam_root.add_child(seg)
		_beam_segments.append(seg)

## 激光材质：不透明贴图 + 叠加混合的发光绿色
func _make_laser_material() -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.albedo_color = Color(0.0, 1.0, 0.6, 1.0)
	mat.emission_enabled = true
	mat.emission = Color(0.0, 1.0, 0.6)
	mat.emission_energy_multiplier = 3.0
	return mat

## 每帧更新激光光束。检测与可视化分离：
## - 检测射线从相机准星（玩家瞄准处）出发：命中完好的镜子后，用命中点在镜面上的位置
##   与 Switch 投影到镜面的位置比较，判定是否射中"镜子中的开关"
## - 可视化：光线从枪口（LazerGun 原点）射向准星命中点，保证光线指向当前相机中心点；
##   无命中时射向准星方向 laser_max_length 处的点
## 镜子破碎时碰撞体禁用、光束直接穿过，且无法触发开门条件。
func _update_laser() -> void:
	var gun := _get_held_lazer_gun()
	if gun == null or _beam_root == null:
		if _beam_root:
			_beam_root.visible = false
		return
	var cam := get_viewport().get_camera_3d()
	if not is_instance_valid(cam):
		return
	_beam_root.visible = true
	# 起始点：LazerGun 原点即枪口位置（直接取枪的世界坐标最稳定，避免模型子节点偏移）
	var origin := gun.global_position
	# 准星射线（当前相机中心点）：玩家瞄准什么，激光就检测什么
	var center := get_viewport().get_visible_rect().size * 0.5
	var ray_origin := cam.project_ray_origin(center)
	var ray_dir := cam.project_ray_normal(center)
	var space := get_world_3d().direct_space_state
	# 排除枪与玩家自身（准星射线可能穿过玩家身体/手里物品）
	var exclude: Array[RID] = []
	if gun is CollisionObject3D:
		exclude.append((gun as CollisionObject3D).get_rid())
	if self is CollisionObject3D:
		exclude.append(get_rid())
	# 检测：从相机准星向前 raycast（与 _get_target() 的交互瞄准一致）
	var q := PhysicsRayQueryParameters3D.create(ray_origin, ray_origin + ray_dir * laser_max_length)
	q.collide_with_bodies = true
	q.collide_with_areas = false
	q.exclude = exclude
	var hit := space.intersect_ray(q)
	var aim_point: Vector3 = ray_origin + ray_dir * laser_max_length
	var hit_collider: Object = null
	if not hit.is_empty():
		aim_point = hit["position"]
		hit_collider = hit["collider"]
	_log_laser_hit("第一段", hit_collider)
	# 可视化：光线从枪口射向准星命中点；无命中时沿准星方向延伸，
	# 保证光线远端精确对准当前相机中心点（准星），不因枪口与相机错位而产生右侧偏移
	var beam_end: Vector3 = aim_point
	if hit.is_empty():
		beam_end = origin + ray_dir * laser_max_length
	_show_beam_segment(0, origin, beam_end)
	_hide_beam_segment(1)
	# 命中镜子本体（运行时创建的 MirrorBody）且镜子完好
	var mirror_body := hit_collider as StaticBody3D
	var hit_mirror := mirror_body != null and is_instance_valid(mirror) and mirror_body.get_parent() == mirror
	if hit_mirror and _mirror_intact():
		# 开门判定：射中"镜子中的开关"（命中点在镜面上的位置 ≈ Switch 投影到镜面的位置）
		if _is_switch_hit_on_mirror(aim_point):
			_trigger_door_open()
		# 第二段可视化：光线穿过镜面继续延伸；场景中的 Switch 同样排除，
		# 突出"命中的是镜子中的开关，而不是场景中的开关"
		var switch_node := _get_door_switch()
		if switch_node is CollisionObject3D:
			exclude.append((switch_node as CollisionObject3D).get_rid())
		exclude.append(mirror_body.get_rid())
		var q2 := PhysicsRayQueryParameters3D.create(aim_point, aim_point + ray_dir * laser_max_length)
		q2.collide_with_bodies = true
		q2.collide_with_areas = false
		q2.exclude = exclude
		var hit2 := space.intersect_ray(q2)
		var seg2_end: Vector3 = aim_point + ray_dir * laser_max_length
		if not hit2.is_empty():
			seg2_end = hit2["position"]
			_log_laser_hit("第二段", hit2["collider"])
		_show_beam_segment(1, aim_point, seg2_end)

## 镜子是否完好（镜面可见 = 未破碎）
func _mirror_intact() -> bool:
	return is_instance_valid(mirror) and mirror.mirror_quad.visible

## 场景中的开关节点（door_switch 分组），首次使用时缓存
func _get_door_switch() -> Node3D:
	if not is_instance_valid(_door_switch_node):
		_door_switch_node = get_tree().get_first_node_in_group("door_switch") as Node3D
	return _door_switch_node

## 判断光束打在镜面上的点是否射中了"镜子中的开关"。
## 把 Switch 的世界坐标与光束命中点都投影到镜面 quad 的局部坐标系（归一化 UV [-1,1]），
## 两者差值落在 switch_hit_threshold 矩形内即视为命中镜子中显示的开关。
func _is_switch_hit_on_mirror(hit_world: Vector3) -> bool:
	var switch_node := _get_door_switch()
	if switch_node == null or not is_instance_valid(mirror):
		return false
	var quad: MeshInstance3D = mirror.mirror_quad
	var quad_mesh := quad.mesh as QuadMesh
	if quad_mesh == null:
		return false
	var half: Vector2 = quad_mesh.size * 0.5
	if half.x <= 0.0 or half.y <= 0.0:
		return false
	var inv: Transform3D = quad.global_transform.affine_inverse()
	# 归一化到 [-1,1]：镜面 quad 中心在原点、尺寸为 size，X 对应宽度方向、Y 对应高度方向
	var switch_pos: Vector3 = inv * switch_node.global_position
	var hit_pos: Vector3 = inv * hit_world
	var switch_uv: Vector2 = Vector2(switch_pos.x, switch_pos.y) / half
	var hit_uv: Vector2 = Vector2(hit_pos.x, hit_pos.y) / half
	var delta := hit_uv - switch_uv
	return absf(delta.x) <= switch_hit_threshold.x and absf(delta.y) <= switch_hit_threshold.y

## 满足开门条件：播放门 AnimationPlayer 的 Open 动画（只触发一次）
func _trigger_door_open() -> void:
	if _door_opened:
		return
	_door_opened = true
	if is_instance_valid(door_animation_player):
		print("[Player] 开门条件满足，播放 Open 动画")
		door_animation_player.play("Open")

## 调试日志：激光命中对象变化时打印一次，用于确认射线到底打中了什么
func _log_laser_hit(segment: String, collider: Object) -> void:
	var name_str := "无"
	if collider is Node:
		var n := collider as Node
		name_str = n.name
		var p := n.get_parent()
		if p is Node:
			name_str += " (parent=%s)" % p.name
	var key := "%s|%s" % [segment, name_str]
	if key != _last_laser_hit_log:
		_last_laser_hit_log = key
		print("[Player] 激光%s命中: %s" % [segment, name_str])

## 把一段光束对齐到 a→b（a、b 为世界坐标）。
## 必须用 global_transform 设置，因为光束是 Player 的子节点（Player 带 180° 偏航和位置偏移），
## 用局部 transform 会把世界坐标错误地叠加到玩家变换上，导致光束被翻转/偏移。
func _show_beam_segment(index: int, a: Vector3, b: Vector3) -> void:
	if index >= _beam_segments.size():
		return
	var seg := _beam_segments[index]
	var delta := b - a
	var length := delta.length()
	if length < 0.001:
		seg.visible = false
		return
	var dir := delta / length
	var basis := Basis()
	basis.y = dir
	basis.x = dir.cross(Vector3.UP)
	if basis.x.length() < 0.001:
		basis.x = Vector3.RIGHT
	else:
		basis.x = basis.x.normalized()
	basis.z = basis.x.cross(dir)
	# 把长度烘焙进 Y 列（圆柱高度轴），避免依赖局部 scale 与父节点变换互相干扰
	var stretched := basis.scaled(Vector3(1.0, length, 1.0))
	seg.global_transform = Transform3D(stretched, (a + b) * 0.5)
	seg.visible = true

## 隐藏某段光束
func _hide_beam_segment(index: int) -> void:
	if index < _beam_segments.size():
		_beam_segments[index].visible = false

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
