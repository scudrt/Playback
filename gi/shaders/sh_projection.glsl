// sh_projection.glsl — compute：SH 投影 + probe-to-probe bounce（Step 6，单缓冲）
// 前置 include（gi_manager._build_projection_shader 拼接）：
//   scene.glsl, sh_common.glsl, sh_projection_decl.glsl, sh_sample.gdshaderinc
// 光源层：LIGHT_SAMPLES 条矩形重要性采样，pdf = d²/(A·cosθ_l)
// 均匀层：均匀球面，命中几何体查 bounce（3×3×3 单点采样），命中光源计 0
// 单缓冲：coef 既 imageStore（写 running mean）又 texture（读 bounce）
//   数据竞争可接受——running mean 统计上仍收敛，bounce 下一轮读到最终值


layout(local_size_x = 64) in;

layout(push_constant, std430) uniform PC {
	int base_probe;   // 本帧起始探针线性索引
	uint frame_seed;  // 随机种子（每帧变化）
};

// ---- 读写（imageStore / imageLoad）----
layout(set = 0, binding = 0, r32f) uniform image3D validity_img;
layout(set = 0, binding = 1, rgba16f) uniform image3D coef0;
layout(set = 0, binding = 2, rgba16f) uniform image3D coef1;
layout(set = 0, binding = 3, rgba16f) uniform image3D coef2;
layout(set = 0, binding = 4, rgba16f) uniform image3D coef3;
layout(set = 0, binding = 5, rgba16f) uniform image3D coef4;
layout(set = 0, binding = 6, rgba16f) uniform image3D coef5;
layout(set = 0, binding = 7, rgba16f) uniform image3D coef6;
layout(set = 0, binding = 8, rgba16f) uniform image3D coef7;
layout(set = 0, binding = 9, rgba16f) uniform image3D coef8;
layout(set = 0, binding = 10, r32f) uniform image3D count_img;

// pcg hash
uint pcg(uint state) {
	state = state * 747796405u + 2891336453u;
	uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
	return (word >> 22u) ^ word;
}

// 均匀球面采样（z 为极轴，与 sh_basis 一致）
vec3 uniform_sphere(uint s) {
	uint a = pcg(s);
	uint b = pcg(a);
	float u = float(a) / 4294967296.0; // [0,1)
	float v = float(b) / 4294967296.0; // [0,1)
	float z = 1.0 - 2.0 * u;		   // [-1,1]
	float r = sqrt(max(0.0, 1.0 - z * z));
	float phi = 2.0 * PI_F * v;
	return vec3(r * cos(phi), r * sin(phi), z);
}

// 在面光源矩形上均匀采点（XZ 平面内）
vec3 sample_light_point(uint s) {
	uint a = pcg(s);
	uint b = pcg(a);
	float u = (float(a) / 4294967296.0) * 2.0 - 1.0; // [-1,1]
	float v = (float(b) / 4294967296.0) * 2.0 - 1.0;
	return LIGHT_CENTER + vec3(u * LIGHT_HALF_SIZE.x, 0.0, v * LIGHT_HALF_SIZE.y);
}

// ---- Step 6：probe-to-probe bounce ----
// 命中点 p（法线 n 朝向射线来源）→ 3×3×3 单点采样 9 系数 + validity
// → calc_albedo（Fresnel 分裂）得 bounced radiance
// albedo/roughness：命中几何体的表面属性
vec3 get_bounce_radiance(vec3 pos, vec3 norm, vec3 ray_dir, vec3 albedo, float roughness) {
	vec3 uvw = clamp((pos - GRID_ORIGIN) / (vec3(GRID_DIMS) * CELL_SIZE), vec3(0.0), vec3(1.0));

	// 2×2×2 手动三线性（等效硬件三线性），跳过无效探针并按有效权重归一化
	float v;
	SH sh = sample_sh_2x2x2(uvw, v);
	return calc_albedo(sh, norm, ray_dir, albedo, roughness);
}

// 均匀层用：命中光源返回 0（防双计），命中几何体返回 bounce，miss 返回天光
vec3 trace_bounce(vec3 ro, vec3 rd) {
	float tL = intersect_rect(ro, rd, LIGHT_CENTER, LIGHT_NORMAL, LIGHT_HALF_SIZE);
	vec3 gn;
	vec3 geoAlbedo;
	float geoRoughness;
	float tg = trace_geometry_nearest_n(ro, rd, gn, geoAlbedo, geoRoughness);
	if (tg > 0.0 && (tL <= 0.0 || tg < tL)) {
		// 命中几何体 → 在命中点查 bounce
		vec3 hit = ro + rd * tg;
		// 确保法线朝向射线来源（表面对着探针）
		if (dot(gn, rd) > 0.0) return vec3(0.0);
		return get_bounce_radiance(hit, gn, rd, geoAlbedo, geoRoughness);
	}
	if (tL > 0.0) return vec3(0.0); // 命中光源，均匀层不计
	return SKY_RADIANCE;
}

void main() {
	int tid = int(gl_GlobalInvocationID.x);
	int probe_idx = base_probe + tid;
	if (probe_idx < 0 || probe_idx >= PROBE_COUNT) return;

	// 线性 idx -> (i,j,k)
	ivec3 dims = GRID_DIMS;
	int total_xy = dims.x * dims.y;
	int k = probe_idx / total_xy;
	int rem = probe_idx - k * total_xy;
	int j = rem / dims.x;
	int i = rem - j * dims.x;
	ivec3 cell = ivec3(i, j, k);

	// 无效探针（几何体内且无法重定位）永不写入
	if (imageLoad(validity_img, cell).r < 0.5) return;

	// 探针偏移：重定位探针的实际世界坐标 = grid 坐标 + offset
	vec3 uvw_center = (vec3(cell) + 0.5) / vec3(GRID_DIMS);
	vec3 probe_offset = texture(probe_offset_read, uvw_center).rgb;
	vec3 worldPos = GRID_ORIGIN + vec3(cell) * CELL_SIZE + probe_offset;

	float b[9];
	vec3 accL[9]; // 光源层累积
	vec3 accU[9]; // 均匀层累积
	for (int c = 0; c < 9; c++) { accL[c] = vec3(0.0); accU[c] = vec3(0.0); }

	// ---- 光源层：重要性采样矩形面光源 ----
	float light_area = 4.0 * LIGHT_HALF_SIZE.x * LIGHT_HALF_SIZE.y; // A
	for (int s = 0; s < LIGHT_SAMPLES; s++) {
		uint seed = pcg((uint(probe_idx) * 73856093u) ^ (uint(s) * 19349663u) ^ frame_seed);

		vec3 lightPoint = sample_light_point(seed);
		vec3 toL = lightPoint - worldPos;
		float dist = length(toL);
		vec3 dir = toL / dist;

		// float cosTheta = dir.y; // = dot(dir, -LIGHT_NORMAL)
		float cosTheta = abs(dir.y); // TODO: 先忽略光源normal 让背面也能打到
		if (cosTheta <= 1e-5) continue;

		// 遮挡测试：几何体在探针与光源点之间则贡献 0
		float tgeo = trace_geometry_nearest(worldPos, dir);
		if (tgeo > 0 && tgeo < dist) continue;

		// pdf = dist²/(A·cosθ)，1/pdf = A·cosθ/dist²
		float inv_pdf = light_area * cosTheta / (dist * dist);
		vec3 contrib = LIGHT_LE * inv_pdf;
		sh_basis(dir, b);
		for (int c = 0; c < 9; c++) accL[c] += contrib * b[c];
	}

	// ---- 均匀层：均匀球面，命中几何体查 bounce，命中光源计 0 ----
	const int N_U = SAMPLES_PER_ROUND - LIGHT_SAMPLES;
	for (int s = 0; s < N_U; s++) {
		uint seed = pcg((uint(probe_idx) * 92777433u) ^ (uint(s) * 719393u) ^ frame_seed ^ 0x5a5a5a5au);
		vec3 dir = uniform_sphere(seed);

		vec3 rad = trace_bounce(worldPos, dir);
		sh_basis(dir, b);
		for (int c = 0; c < 9; c++) accU[c] += rad * b[c];
	}

	// 合并：光源层 (1/N_L) + 均匀层 (4π/N_U)
	float invNL = 1.0 / float(LIGHT_SAMPLES);
	float wU = (4.0 * PI_F) / float(N_U);
	vec3 est[9];
	for (int c = 0; c < 9; c++) est[c] = accL[c] * invNL + accU[c] * wU;

	// running mean: mean' = mix(mean, round_est, N/(count+N))
	// 单缓冲：imageLoad 读该探针累积值，mix 正确
	float old_count = imageLoad(count_img, cell).r;
	float alpha = float(SAMPLES_PER_ROUND) / (old_count + float(SAMPLES_PER_ROUND));

	vec3 m;
	m = mix(imageLoad(coef0, cell).rgb, est[0], alpha); imageStore(coef0, cell, vec4(m, 1.0));
	m = mix(imageLoad(coef1, cell).rgb, est[1], alpha); imageStore(coef1, cell, vec4(m, 1.0));
	m = mix(imageLoad(coef2, cell).rgb, est[2], alpha); imageStore(coef2, cell, vec4(m, 1.0));
	m = mix(imageLoad(coef3, cell).rgb, est[3], alpha); imageStore(coef3, cell, vec4(m, 1.0));
	m = mix(imageLoad(coef4, cell).rgb, est[4], alpha); imageStore(coef4, cell, vec4(m, 1.0));
	m = mix(imageLoad(coef5, cell).rgb, est[5], alpha); imageStore(coef5, cell, vec4(m, 1.0));
	m = mix(imageLoad(coef6, cell).rgb, est[6], alpha); imageStore(coef6, cell, vec4(m, 1.0));
	m = mix(imageLoad(coef7, cell).rgb, est[7], alpha); imageStore(coef7, cell, vec4(m, 1.0));
	m = mix(imageLoad(coef8, cell).rgb, est[8], alpha); imageStore(coef8, cell, vec4(m, 1.0));

	imageStore(count_img, cell, vec4(old_count + float(SAMPLES_PER_ROUND), 0.0, 0.0, 0.0));
}
