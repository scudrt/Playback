extends Camera3D

## 运行时飞行漫游相机。
## 控制：
##   鼠标右键 —— 切换视角模式（捕获鼠标转头/释放）
##   Esc      —— 释放鼠标
##   鼠标移动 —— 转头（偏航/俯仰，无 roll）
##   W A S D / 方向键 —— 水平移动
##   Space    —— 上升
##   C        —— 下降
##   Shift    —— 加速
##   滚轮     —— 调整基础速度

@export var move_speed := 6.0
@export var sprint_multiplier := 3.0
@export var look_sensitivity := 0.0022
@export var min_speed := 0.5
@export var max_speed := 60.0

var _yaw := 0.0
var _pitch := 0.0
var _captured := false


func _ready() -> void:
    # 从当前 transform 提取偏航/俯仰，保留场景里设定的初始视角
    var b := transform.basis
    _yaw = atan2(b.z.x, b.z.z)
    _pitch = asin(clampf(-b.z.y, -1.0, 1.0))
    _apply_rotation()


func _input(event: InputEvent) -> void:
    if event is InputEventMouseButton:
        var mb := event as InputEventMouseButton
        match mb.button_index:
            MOUSE_BUTTON_RIGHT:
                if mb.pressed:
                    _captured = not _captured
                    Input.mouse_mode = (
                        Input.MOUSE_MODE_CAPTURED if _captured else Input.MOUSE_MODE_VISIBLE
                    )
            MOUSE_BUTTON_WHEEL_UP:
                if _captured:
                    move_speed = clampf(move_speed * 1.1, min_speed, max_speed)
            MOUSE_BUTTON_WHEEL_DOWN:
                if _captured:
                    move_speed = clampf(move_speed / 1.1, min_speed, max_speed)
    elif event is InputEventKey and event.pressed and not event.echo:
        if (event as InputEventKey).keycode == KEY_ESCAPE and _captured:
            _captured = false
            Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
    elif event is InputEventMouseMotion and _captured:
        var m := event as InputEventMouseMotion
        _yaw -= m.relative.x * look_sensitivity
        _pitch -= m.relative.y * look_sensitivity
        _pitch = clampf(_pitch, deg_to_rad(-89.0), deg_to_rad(89.0))
        _apply_rotation()


func _process(delta: float) -> void:
    if not _captured:
        return
    var fwd := -transform.basis.z
    fwd.y = 0.0
    fwd = fwd.normalized()
    var right := transform.basis.x
    right.y = 0.0
    right = right.normalized()

    var move := Vector3.ZERO
    if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
        move += fwd
    if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
        move -= fwd
    if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
        move += right
    if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
        move -= right
    if Input.is_key_pressed(KEY_SPACE):
        move += Vector3.UP
    if Input.is_key_pressed(KEY_C):
        move -= Vector3.UP

    var speed := move_speed
    if Input.is_key_pressed(KEY_SHIFT):
        speed *= sprint_multiplier
    if move != Vector3.ZERO:
        position += move.normalized() * speed * delta


func _apply_rotation() -> void:
    # Ry(yaw) * Rx(pitch)：偏航绕世界 Y，俯仰绕局部 X，保证无 roll
    transform.basis = Basis(Vector3.UP, _yaw) * Basis(Vector3.RIGHT, _pitch)
