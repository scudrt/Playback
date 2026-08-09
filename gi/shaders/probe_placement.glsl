// probe_placement.glsl — compute：探针摆放 + 点剔除 + 重定位（启动时一次性 dispatch）
// 前置 include：scene.glsl（常量、point_in_scene、relocate_probe）

layout(local_size_x = 64) in;

layout(set = 0, binding = 0, r32f) uniform image3D validity_img;
layout(set = 0, binding = 1, rgba16f) uniform image3D offset_img;
layout(set = 0, binding = 2, r32f) uniform image3D visibility_img;

// 6 主轴方向（与 relocate_probe 一致）
vec3 axis_dirs(int d) {
	if (d == 0) return vec3( 1.0,  0.0,  0.0);
	if (d == 1) return vec3(-1.0,  0.0,  0.0);
	if (d == 2) return vec3( 0.0,  1.0,  0.0);
	if (d == 3) return vec3( 0.0, -1.0,  0.0);
	if (d == 4) return vec3( 0.0,  0.0,  1.0);
	return vec3( 0.0,  0.0, -1.0);
}

void main() {
	uint idx = gl_GlobalInvocationID.x;
	if (idx >= uint(PROBE_COUNT)) return;

	// 线性 idx -> (i,j,k)，与 GDScript 解码顺序一致：idx = i + dims.x*(j + dims.y*k)
	ivec3 dims = GRID_DIMS;
	int total_xy = dims.x * dims.y;
	int k = int(idx) / total_xy;
	int rem = int(idx) - k * total_xy;
	int j = rem / dims.x;
	int i = rem - j * dims.x;
	ivec3 cell = ivec3(i, j, k);

	vec3 wp = GRID_ORIGIN + vec3(cell) * CELL_SIZE;

	vec3 relocated = relocate_probe(wp);
	bool inside = point_in_scene(relocated);
	vec3 offset = relocated - wp;

	imageStore(validity_img, cell, vec4(inside ? 0.0 : 1.0, 0.0, 0.0, 0.0));
	imageStore(offset_img, cell, vec4(offset, 1.0));
}
