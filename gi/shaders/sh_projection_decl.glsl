// sh_projection_decl.glsl — projection 专用的只读采样器声明 + SH 采样宏映射
// 在 sh_sample.gdshaderinc 之前拼接，使公共采样函数能引用这些采样器。
// 前置 include：scene.glsl（提供 GRID_DIMS）

// PI_F 在此声明（早于 sh_sample.gdshaderinc 的 calc_albedo 使用 SH_PI→PI_F）
const float PI_F = 3.14159265359;

// ---- 只读（texture，bounce 查询用）----
layout(set = 0, binding = 11) uniform sampler3D coef0_read;
layout(set = 0, binding = 12) uniform sampler3D coef1_read;
layout(set = 0, binding = 13) uniform sampler3D coef2_read;
layout(set = 0, binding = 14) uniform sampler3D coef3_read;
layout(set = 0, binding = 15) uniform sampler3D coef4_read;
layout(set = 0, binding = 16) uniform sampler3D coef5_read;
layout(set = 0, binding = 17) uniform sampler3D coef6_read;
layout(set = 0, binding = 18) uniform sampler3D coef7_read;
layout(set = 0, binding = 19) uniform sampler3D coef8_read;
layout(set = 0, binding = 20) uniform sampler3D validity_read;
layout(set = 0, binding = 21) uniform sampler3D probe_offset_read;    // 探针偏移（世界坐标增量）

// 公共采样函数（sh_sample.gdshaderinc）的宏映射
#define SH_DIMS_F vec3(GRID_DIMS)
#define SH_DIMS_I GRID_DIMS
#define SH_PI PI_F
#define SH_C0 coef0_read
#define SH_C1 coef1_read
#define SH_C2 coef2_read
#define SH_C3 coef3_read
#define SH_C4 coef4_read
#define SH_C5 coef5_read
#define SH_C6 coef6_read
#define SH_C7 coef7_read
#define SH_C8 coef8_read
#define SH_VALID validity_read
#define SH_OFFSET probe_offset_read
#define SH_CELL_SIZE CELL_SIZE
