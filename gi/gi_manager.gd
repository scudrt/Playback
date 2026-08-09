extends Node3D

## GI 管理器（Step 1 ~ 6）。
## Step 1：探针摆放（一次性）→ validity。
## Step 2/3：SH 投影（每帧 64 探针，双层：16 光源重要性 + 112 均匀）。
## Step 4：每 10 帧回读系数/validity → ImageTexture3D → 逐材质 uniform（供 Step 5 采样）。
## Step 6：probe-to-probe bounce（单缓冲，硬件三线性 sampler3D 采样系数场）。

const GRID_DIMS := Vector3i(15, 15, 15)
const GRID_ORIGIN := Vector3(-2.95, -0.45, -2.95)
const CELL_SIZE := 0.4
const PROBE_COUNT := 15 * 15 * 15
const LOCAL_SIZE := 64
const PROBES_PER_FRAME := 512
const READBACK_INTERVAL := 10
const NUM_COEFFS := 9
const GI_GAIN := 1.0 # Step5 表面着色亮度（康奈尔盒 LIGHT_LE=10，无 bounce 需放大）

var _rd: RenderingDevice
var _validity_tex: RID
var _offset_tex: RID       # 探针偏移纹理（R16G16B16A16 SFLOAT，世界坐标增量）
var _visibility_tex: RID   # 探针可见性掩码纹理（R32 SFLOAT，6 bit）
var _placement_pipeline: RID

# 单缓冲：一组 9 张系数纹理（既 imageStore 写 running mean，又 sampler3D 读 bounce）
var _coef_tex: Array = [] # [9 RID]
var _count_tex: RID
var _sampler_rid: RID # LINEAR sampler（bounce 三线性 + 片元采样共用）
var _projection_pipeline: RID
var _projection_uniform_set: RID

# Step 4：暴露给场景着色器
var _coef_tex3d: Array = [] # 9 ImageTexture3D
var _validity_tex3d: ImageTexture3D
var _offset_tex3d: ImageTexture3D
var _visibility_tex3d: ImageTexture3D

var _debug_mi: MultiMeshInstance3D
var _debug_visible := false # Step5 起默认隐藏点云，F1 切换
var _frame_index := 0
var _fps_label: Label


func _ready() -> void:
    _rd = RenderingServer.create_local_rendering_device()
    if _rd == null:
        push_error("GI: create_local_rendering_device 失败")
        return

    # ---- Step 1：摆放 ----
    var place_shader := _build_placement_shader()
    if not place_shader.is_valid():
        push_error("GI: 探针摆放着色器编译失败")
        return
    _placement_pipeline = _rd.compute_pipeline_create(place_shader)
    if not _rd.compute_pipeline_is_valid(_placement_pipeline):
        push_error("GI: 摆放计算管线创建失败")
        return
    _validity_tex = _create_validity_texture()
    _offset_tex = _create_offset_texture()
    _visibility_tex = _create_visibility_texture()
    var place_set := _create_placement_uniform_set(place_shader)
    _dispatch_placement(place_set)
    _rd.submit()
    _rd.sync()

    var validity_bytes := _rd.texture_get_data(_validity_tex, 0)
    if validity_bytes.size() < PROBE_COUNT * 4:
        push_error("GI: validity 回读为空")
        return
    var offset_bytes := _rd.texture_get_data(_offset_tex, 0)
    print("GI Step1 完成：探针 %d，剔除(几何内) %d" % [PROBE_COUNT, _count_invalid_bytes(validity_bytes)])

    # ---- Step 2/3 + Step 6：SH 投影（单缓冲 bounce）----
    _coef_tex = _create_coef_textures() # 单组 9 张
    _count_tex = _create_count_texture()
    _sampler_rid = _create_sampler()
    var proj_shader := _build_projection_shader()
    if not proj_shader.is_valid():
        push_error("GI: 投影着色器编译失败")
        return
    _projection_pipeline = _rd.compute_pipeline_create(proj_shader)
    if not _rd.compute_pipeline_is_valid(_projection_pipeline):
        push_error("GI: 投影计算管线创建失败")
        return
    _projection_uniform_set = _create_projection_uniform_set(proj_shader)
    if not _projection_uniform_set.is_valid():
        push_error("GI: 投影 uniform set 创建失败")
        return

    # ---- Step 4：纹理通路 ----
    _setup_tex3d_outputs(validity_bytes, offset_bytes)

    _build_debug_viz()
    _build_fps_display()
    var frames_per_round := (PROBE_COUNT + PROBES_PER_FRAME - 1) / PROBES_PER_FRAME
    var msg := "GI Step6 就绪：单缓冲 bounce，每帧 %d 探针，一轮 %d 帧（F1 点云显隐）"
    print(msg % [PROBES_PER_FRAME, frames_per_round])
    call_deferred("_apply_gi_materials") # Step5：场景就绪后替换材质


func _process(_delta: float) -> void:
    if _fps_label:
        _fps_label.text = "FPS: %d" % Engine.get_frames_per_second()
    if not _projection_pipeline.is_valid():
        return
    var base := (_frame_index * PROBES_PER_FRAME) % PROBE_COUNT
    _dispatch_projection(base, _frame_index)
    _rd.submit()
    _rd.sync()
    _frame_index += 1
    if _frame_index % READBACK_INTERVAL == 0:
        _update_outputs()


# 左上角渲染帧率显示
func _build_fps_display() -> void:
    var layer := CanvasLayer.new()
    layer.layer = 10
    add_child(layer)
    var label := Label.new()
    label.position = Vector2(10, 10)
    label.add_theme_color_override("font_color", Color(0, 1, 0))
    label.add_theme_font_size_override("font_size", 18)
    label.text = "FPS: 0"
    layer.add_child(label)
    _fps_label = label


# ---------------- Step 1 ----------------

func _read_file(path: String) -> String:
    var f := FileAccess.open(path, FileAccess.READ)
    if f == null:
        push_error("GI: 无法打开 %s" % path)
        return ""
    return f.get_as_text()


func _build_placement_shader() -> RID:
    var full := "#version 450\n" + _read_file("res://gi/shaders/scene.glsl") + "\n" \
        + _read_file("res://gi/shaders/sh_common.glsl") + "\n" \
        + _read_file("res://gi/shaders/probe_placement.glsl") + "\n"
    return _compile_compute(full)


func _create_image_uniform_set(shader: RID, tex: RID, binding: int) -> RID:
    var u := RDUniform.new()
    u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
    u.binding = binding
    u.add_id(tex)
    return _rd.uniform_set_create([u], shader, 0)


func _create_placement_uniform_set(shader: RID) -> RID:
    var uniforms: Array = []
    uniforms.append(_img_uniform(0, _validity_tex))
    uniforms.append(_img_uniform(1, _offset_tex))
    uniforms.append(_img_uniform(2, _visibility_tex))
    return _rd.uniform_set_create(uniforms, shader, 0)


func _dispatch_placement(uniform_set: RID) -> void:
    var cl := _rd.compute_list_begin()
    _rd.compute_list_bind_compute_pipeline(cl, _placement_pipeline)
    _rd.compute_list_bind_uniform_set(cl, uniform_set, 0)
    var groups := (PROBE_COUNT + LOCAL_SIZE - 1) / LOCAL_SIZE
    _rd.compute_list_dispatch(cl, groups, 1, 1)
    _rd.compute_list_end()


func _count_invalid_bytes(bytes: PackedByteArray) -> int:
    var n := 0
    for i in PROBE_COUNT:
        if bytes.decode_float(i * 4) < 0.5:
            n += 1
    return n


# ---------------- Step 2/3 + Step 6（单缓冲）----------------

func _build_projection_shader() -> RID:
    var full := "#version 450\n" + _read_file("res://gi/shaders/scene.glsl") + "\n" \
        + _read_file("res://gi/shaders/sh_common.glsl") + "\n" \
        + _read_file("res://gi/shaders/sh_projection_decl.glsl") + "\n" \
        + _read_file("res://gi/shaders/sh_sample.gdshaderinc") + "\n" \
        + _read_file("res://gi/shaders/sh_projection.glsl") + "\n"
    return _compile_compute(full)


# 单组 9 张系数纹理
func _create_coef_textures() -> Array:
    var group: Array = []
    for i in NUM_COEFFS:
        group.append(_create_3d_texture(RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT, 8))
    return group


# LINEAR sampler（bounc# LINEAR sampler（bounce 三线性 + 片元采样共用）
func _create_sampler() -> RID:
    var state := RDSamplerState.new()
    state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
    state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
    state.mip_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
    # 越界钳制到边缘（与 sh_projection.get_bounce_radiance / sh_probe_lit 的 uvw clamp 配套）
    state.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
    state.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
    state.repeat_w = RenderingDevice.SAMPLER_REPEAT_MODE_CLAMP_TO_EDGE
    return _rd.sampler_create(state)


# 单个 uniform set：coef 既绑 image（写）又绑 sampler3D（读 bounce）
func _create_projection_uniform_set(shader: RID) -> RID:
    var uniforms: Array = []
    # validity image (binding 0) — imageLoad 守护
    uniforms.append(_img_uniform(0, _validity_tex))
    # coef image (binding 1-9) — imageStore 写 running mean
    for i in NUM_COEFFS:
        uniforms.append(_img_uniform(1 + i, _coef_tex[i]))
    # count image (binding 10)
    uniforms.append(_img_uniform(10, _count_tex))
    # coef sampler3D (binding 11-19) — texture 三线性读 bounce
    for i in NUM_COEFFS:
        uniforms.append(_sampler_tex_uniform(11 + i, _sampler_rid, _coef_tex[i]))
    # validity sampler3D (binding 20) — texture 三线性读 bounce validity
    uniforms.append(_sampler_tex_uniform(20, _sampler_rid, _validity_tex))
    # offset sampler3D (binding 21) — texture 读探针偏移
    uniforms.append(_sampler_tex_uniform(21, _sampler_rid, _offset_tex))
    # visibility sampler3D (binding 22) — texture 读探针可见性掩码
    uniforms.append(_sampler_tex_uniform(22, _sampler_rid, _visibility_tex))
    return _rd.uniform_set_create(uniforms, shader, 0)


func _img_uniform(binding: int, tex: RID) -> RDUniform:
    var u := RDUniform.new()
    u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
    u.binding = binding
    u.add_id(tex)
    return u


func _sampler_tex_uniform(binding: int, sampler: RID, tex: RID) -> RDUniform:
    var u := RDUniform.new()
    u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
    u.binding = binding
    u.add_id(sampler) # 先 sampler
    u.add_id(tex)     # 再 texture
    return u


func _dispatch_projection(base: int, seed: int) -> void:
    var cl := _rd.compute_list_begin()
    _rd.compute_list_bind_compute_pipeline(cl, _projection_pipeline)
    _rd.compute_list_bind_uniform_set(cl, _projection_uniform_set, 0)
    var pc := PackedByteArray()
    pc.resize(8)
    pc.encode_u32(0, base)
    pc.encode_u32(4, seed)
    _rd.compute_list_set_push_constant(cl, pc, pc.size())
    var groups := (PROBES_PER_FRAME + LOCAL_SIZE - 1) / LOCAL_SIZE
    _rd.compute_list_dispatch(cl, groups, 1, 1)
    _rd.compute_list_end()


# ---------------- Step 4：纹理通路（暴露给场景着色器）----------------

func _setup_tex3d_outputs(validity_bytes: PackedByteArray, offset_bytes: PackedByteArray) -> void:
    for i in NUM_COEFFS:
        _coef_tex3d.append(_create_tex3d(Image.FORMAT_RGBAH, 8))
    _validity_tex3d = _create_tex3d(Image.FORMAT_RF, 4)
    _offset_tex3d = _create_tex3d(Image.FORMAT_RGBAH, 8)
    _visibility_tex3d = _create_tex3d(Image.FORMAT_RF, 4)
    _update_tex3d(_validity_tex3d, validity_bytes, Image.FORMAT_RF, 4) # validity 一次性
    _update_tex3d(_offset_tex3d, offset_bytes, Image.FORMAT_RGBAH, 8)
    var vis_bytes := _rd.texture_get_data(_visibility_tex, 0)
    _update_tex3d(_visibility_tex3d, vis_bytes, Image.FORMAT_RF, 4) # visibility 一次性


func _create_tex3d(format: int, bpp: int) -> ImageTexture3D:
    var w := GRID_DIMS.x
    var h := GRID_DIMS.y
    var d := GRID_DIMS.z
    var slice_size := w * h * bpp
    var zero := PackedByteArray()
    zero.resize(slice_size)
    var slices: Array = []
    for _z in d:
        slices.append(Image.create_from_data(w, h, false, format, zero))
    var t := ImageTexture3D.new()
    var err := t.create(format, w, h, d, false, slices)
    if err != OK:
        push_error("GI: ImageTexture3D.create 失败 (%d)" % err)
    return t


func _update_tex3d(tex3d: ImageTexture3D, bytes: PackedByteArray, format: int, bpp: int) -> void:
    var w := GRID_DIMS.x
    var h := GRID_DIMS.y
    var d := GRID_DIMS.z
    var slice_size := w * h * bpp
    var slices: Array = []
    for z in d:
        var slice := bytes.slice(z * slice_size, (z + 1) * slice_size)
        slices.append(Image.create_from_data(w, h, false, format, slice))
    tex3d.update(slices)


# 从 _coef_tex 回读并更新 ImageTexture3D（单缓冲，直接读）
func _update_outputs() -> void:
    if _debug_mi == null or _coef_tex.is_empty() or _coef_tex3d.is_empty():
        return
    for i in NUM_COEFFS:
        var bytes := _rd.texture_get_data(_coef_tex[i], 0)
        if bytes.size() < PROBE_COUNT * 8:
            push_error("GI: coef%d 回读尺寸不足" % i)
            return
        _update_tex3d(_coef_tex3d[i], bytes, Image.FORMAT_RGBAH, 8)
        if i == 0:
            _debug_dump_coef0(bytes)


# 诊断：打印 coef0 maxR 与中心探针 c0
func _debug_dump_coef0(bytes: PackedByteArray) -> void:
    var max_r := 0.0
    for idx in PROBE_COUNT:
        var r := absf(_half_to_float(int(bytes[idx * 8]) | (int(bytes[idx * 8 + 1]) << 8)))
        if r > max_r:
            max_r = r
    var ci := GRID_DIMS.x / 2
    var cj := GRID_DIMS.y / 2
    var ck := GRID_DIMS.z / 2
    var cidx := ci + cj * GRID_DIMS.x + ck * GRID_DIMS.x * GRID_DIMS.y
    var coff := cidx * 8
    var cr := _half_to_float(int(bytes[coff]) | (int(bytes[coff + 1]) << 8))
    var cg := _half_to_float(int(bytes[coff + 2]) | (int(bytes[coff + 3]) << 8))
    var cb := _half_to_float(int(bytes[coff + 4]) | (int(bytes[coff + 5]) << 8))
    # print("coef0 dump: maxR=%.4f  center c0=(%.4f,%.4f,%.4f)" % [max_r, cr, cg, cb])


# IEEE 754 binary16 -> float
func _half_to_float(h: int) -> float:
    var sign := (h >> 15) & 1
    var exp := (h >> 10) & 0x1F
    var mant := h & 0x3FF
    var val: float
    if exp == 0:
        val = float(mant) * pow(2.0, -24.0)
    elif exp == 31:
        val = 0.0
    else:
        val = (1.0 + float(mant) / 1024.0) * pow(2.0, float(exp) - 15.0)
    return -val if sign else val


# ---------------- 共用 ----------------

func _compile_compute(glsl: String) -> RID:
    var src := RDShaderSource.new()
    src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
    src.source_compute = glsl
    var spirv := _rd.shader_compile_spirv_from_source(src)
    if spirv == null:
        push_error("GI: 着色器编译失败（见控制台 GLSL 错误）")
        return RID()
    return _rd.shader_create_from_spirv(spirv)


func _create_3d_texture(format: int, bpp: int) -> RID:
    var fmt := RDTextureFormat.new()
    fmt.texture_type = RenderingDevice.TEXTURE_TYPE_3D
    fmt.width = GRID_DIMS.x
    fmt.height = GRID_DIMS.y
    fmt.depth = GRID_DIMS.z
    fmt.format = format
    fmt.usage_bits = (
        RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
        | RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
        | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
        | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
    )
    fmt.mipmaps = 1
    fmt.array_layers = 1
    var zero := PackedByteArray()
    zero.resize(GRID_DIMS.x * GRID_DIMS.y * GRID_DIMS.z * bpp)
    return _rd.texture_create(fmt, RDTextureView.new(), zero)


func _create_validity_texture() -> RID:
    return _create_3d_texture(RenderingDevice.DATA_FORMAT_R32_SFLOAT, 4)


func _create_offset_texture() -> RID:
    return _create_3d_texture(RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT, 8)


func _create_visibility_texture() -> RID:
    return _create_3d_texture(RenderingDevice.DATA_FORMAT_R32_SFLOAT, 4)


func _create_count_texture() -> RID:
    return _create_3d_texture(RenderingDevice.DATA_FORMAT_R32_SFLOAT, 4)


# 线性 idx -> 世界坐标，须与 probe_placement.glsl 解码一致
func _probe_world(idx: int) -> Vector3:
    var total_xy := GRID_DIMS.x * GRID_DIMS.y
    var k := floori(idx / total_xy)
    var rem := idx - k * total_xy
    var j := floori(rem / GRID_DIMS.x)
    var i := rem - j * GRID_DIMS.x
    return GRID_ORIGIN + Vector3(i, j, k) * CELL_SIZE


func _build_debug_viz() -> void:
    var mm := MultiMesh.new()
    mm.transform_format = MultiMesh.TRANSFORM_3D
    var sph := SphereMesh.new()
    sph.radius = 0.05
    sph.height = 0.1
    sph.radial_segments = 12
    sph.rings = 6
    mm.mesh = sph
    mm.instance_count = PROBE_COUNT
    var offset_bytes := _rd.texture_get_data(_offset_tex, 0)
    for idx in PROBE_COUNT:
        var base := _probe_world(idx)
        var off := idx * 8
        var ox := _half_to_float(int(offset_bytes[off]) | (int(offset_bytes[off + 1]) << 8))
        var oy := _half_to_float(int(offset_bytes[off + 2]) | (int(offset_bytes[off + 3]) << 8))
        var oz := _half_to_float(int(offset_bytes[off + 4]) | (int(offset_bytes[off + 5]) << 8))
        mm.set_instance_transform(idx, Transform3D.IDENTITY.translated(base + Vector3(ox, oy, oz)))

    _debug_mi = MultiMeshInstance3D.new()
    _debug_mi.multimesh = mm
    _debug_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
    # 探针小球统一用 sh_probe_lit.gdshader：按球心世界坐标采样 SH 场，
    # 球面法线给出方向性辐照度，形成 light-probe-ball 效果（接受深度测试）。
    _debug_mi.material_override = _make_gi_material(Vector3(1, 1, 1), GI_GAIN)
    add_child(_debug_mi)
    _debug_mi.visible = _debug_visible


# 构建 sh_probe_lit.gdshader 材质（场景表面与探针可视化共用）
func _make_gi_material(albedo: Vector3, gain: float, roughness: float = 0.9) -> ShaderMaterial:
    var shader: Shader = load("res://gi/shaders/sh_probe_lit.gdshader")
    if shader == null:
        push_error("GI: 无法加载 sh_probe_lit.gdshader")
        return null
    var mat := ShaderMaterial.new()
    mat.shader = shader
    mat.set_shader_parameter("albedo", albedo)
    mat.set_shader_parameter("gain", gain)
    mat.set_shader_parameter("roughness", roughness)
    for c in NUM_COEFFS:
        mat.set_shader_parameter("gi_coef%d" % c, _coef_tex3d[c])
    mat.set_shader_parameter("gi_validity", _validity_tex3d)
    mat.set_shader_parameter("gi_offset", _offset_tex3d)
    mat.set_shader_parameter("gi_visibility", _visibility_tex3d)
    mat.set_shader_parameter("gi_grid_origin", GRID_ORIGIN)
    mat.set_shader_parameter("gi_grid_dims", Vector3(GRID_DIMS))
    mat.set_shader_parameter("gi_cell_size", CELL_SIZE)
    return mat


# 把5面墙+方块+球换成 SH 着色材质 然后隐藏聚光灯
func _apply_gi_materials() -> void:
    var root := get_tree().current_scene
    for name in ["Floor", "Ceiling", "WallLeft", "WallRight", "WallBack", "Box", "Sphere"]:
        var n := root.get_node_or_null(NodePath(name))
        if not (n is MeshInstance3D):
            continue
        var mi := n as MeshInstance3D
        var albedo := Color(1, 1, 1)
        var roughness := 0.9
        var sm := mi.get_active_material(0) as StandardMaterial3D
        if sm != null:
            albedo = sm.albedo_color
            roughness = sm.roughness
        var alb3 := Vector3(albedo.r, albedo.g, albedo.b)
        mi.material_override = _make_gi_material(alb3, GI_GAIN, roughness)
    var sl := root.get_node_or_null("AreaLight/SpotLight3D")
    if sl is Light3D:
        sl.visible = false
    print("GI Step6: 5面墙+方块+球已应用 SH 着色（含 bounce）；聚光灯隐藏")


func _unhandled_input(event: InputEvent) -> void:
    if event is InputEventKey and event.pressed and not event.echo:
        if (event as InputEventKey).keycode == KEY_F1:
            _debug_visible = not _debug_visible
            if _debug_mi:
                _debug_mi.visible = _debug_visible


func _exit_tree() -> void:
    if _rd == null:
        return
    for t in _coef_tex:
        if t is RID and t.is_valid():
            _rd.free_rid(t)
    if _count_tex.is_valid():
        _rd.free_rid(_count_tex)
    if _validity_tex.is_valid():
        _rd.free_rid(_validity_tex)
    if _offset_tex.is_valid():
        _rd.free_rid(_offset_tex)
    if _visibility_tex.is_valid():
        _rd.free_rid(_visibility_tex)
    if _sampler_rid.is_valid():
        _rd.free_rid(_sampler_rid)
    if _projection_pipeline.is_valid():
        _rd.free_rid(_projection_pipeline)
    if _placement_pipeline.is_valid():
        _rd.free_rid(_placement_pipeline)
