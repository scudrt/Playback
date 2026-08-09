shader_type spatial;
render_mode unshaded;

// 由 gi_manager._apply_gi_materials 逐材质 set（比 global uniform 更可靠）
uniform sampler3D gi_coef0;
uniform sampler3D gi_coef1;
uniform sampler3D gi_coef2;
uniform sampler3D gi_coef3;
uniform sampler3D gi_coef4;
uniform sampler3D gi_coef5;
uniform sampler3D gi_coef6;
uniform sampler3D gi_coef7;
uniform sampler3D gi_coef8;
uniform sampler3D gi_validity;
uniform sampler3D gi_offset; // 探针偏移（世界坐标增量，供 sample_sh_3x3x3 偏移感知定权）
uniform vec3 gi_grid_origin;
uniform vec3 gi_grid_dims;
uniform float gi_cell_size;

uniform vec3 albedo = vec3(1.0);
uniform float roughness = 0.9; // 表面粗糙度（0=镜面，1=纯漫反射），由 gi_manager 从材质传入
uniform float fresnel_f0 = 0.04; // 垂直入射反射率（非金属≈0.04，金属 0.7~1.0）
uniform float fresnel_scale = 1.0; // 镜面项整体强度（0=纯漫反射）
uniform vec3 gi_ambient = vec3(0.05); // 附近探针全无效时的环境光兜底（防黑块）

varying vec3 world_pos;
varying vec3 world_nrm;

// 公共采样函数（sh_sample.gdshaderinc）的宏映射：把 SH_C0..8/SH_VALID/SH_OFFSET/SH_DIMS
// 映射到本 shader 的 uniform，然后 include 公共的 SH 结构体 + sample_sh_3x3x3
#define SH_DIMS_F gi_grid_dims
#define SH_DIMS_I ivec3(gi_grid_dims)
#define SH_C0 gi_coef0
#define SH_C1 gi_coef1
#define SH_C2 gi_coef2
#define SH_C3 gi_coef3
#define SH_C4 gi_coef4
#define SH_C5 gi_coef5
#define SH_C6 gi_coef6
#define SH_C7 gi_coef7
#define SH_C8 gi_coef8
#define SH_VALID gi_validity
#define SH_OFFSET gi_offset
#define SH_CELL_SIZE gi_cell_size
#define SH_PI PI // gdshader 内置 PI
#include "res://gi/shaders/sh_sample.gdshaderinc"

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_nrm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec3 extent = gi_grid_dims * gi_cell_size;
	// 采样坐标按网格映射；权重在 sample_sh_3x3x3 内偏移感知（按探针实际位置定权）
	vec3 uvw = clamp((world_pos - gi_grid_origin) / extent, vec3(0.0), vec3(1.0));

    vec3 n = normalize(world_nrm);
    vec3 view_dir = normalize((INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
    vec3 reflect_dir = reflect(-view_dir, n);

	// 2×2×2 手动三线性（等效硬件三线性），跳过无效探针并按有效权重归一化
	float validity;
	SH sh = sample_sh_2x2x2(uvw, validity);

	ALBEDO = calc_albedo(sh, n, view_dir, albedo, roughness);
    // ALBEDO = vec3(validity / 27.0);
}
