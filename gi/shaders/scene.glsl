// scene.glsl — 康奈尔盒场景：常量 + 场景解析求交 / 点测试 / 法线（include，无 #version）
// 5面墙（地板/天花板/左红/右绿/后白）+ 旋转方块 + 球
// 面光源在天花板中央，法线 -Y 向下投射

#define GRID_DIMS ivec3(15, 15, 15)
#define GRID_ORIGIN vec3(-2.95, -0.45, -2.95)	    // 网格锚点/原点（保持覆盖盒内 [-2.7,2.7]）
#define CELL_SIZE 0.4								// 探针放置间隔（密度减半）
#define SAMPLES_PER_ROUND 128						// 每帧采样数
#define LIGHT_SAMPLES 16							// 光源重要性采样数
#define PROBE_COUNT (15 * 15 * 15)					// 总探针数
#define OFFSET_EPS 0.05							// 探针重定位时沿法线偏移距离（防贴面）

// 天光radiance（封闭盒内无天光）
const vec3 SKY_RADIANCE = vec3(0.02);
// 环境光兜底：附近探针全无效时（几何体遮挡区域，如方块/球下方地板）
// irr=0 且 v=0 → 直接归一化会得黑；用此常量平滑过渡避免黑块。
const vec3 AMBIENT_IRR = vec3(0.02);
// 面光源信息：天花板中央 1.5×1.5，向下投射
const vec3 LIGHT_LE = vec3(4.0); // 光强
const vec3 LIGHT_CENTER = vec3(0.0, 4.8, 0.0);
const vec3 LIGHT_NORMAL = vec3(0.0, -1.0, 0.0);
const vec2 LIGHT_HALF_SIZE = vec2(0.75); // 1.5×1.5 → half 0.75

// ---- 场景几何信息（康奈尔盒 5×5×5 内部，墙厚 0.2）----
// 地板
const vec3 FLOOR_CENTER = vec3(0.0, -0.1, 0.0);
const vec3 FLOOR_HALF = vec3(2.7, 0.1, 2.7);
// 天花板
const vec3 CEIL_CENTER = vec3(0.0, 5.1, 0.0);
const vec3 CEIL_HALF = vec3(2.7, 0.1, 2.7);
// 左墙（红）
const vec3 WLEFT_CENTER = vec3(-2.6, 2.5, 0.0);
const vec3 WLEFT_HALF = vec3(0.1, 2.6, 2.7);
// 右墙（绿）
const vec3 WRIGHT_CENTER = vec3(2.6, 2.5, 0.0);
const vec3 WRIGHT_HALF = vec3(0.1, 2.6, 2.7);
// 后墙（白）
const vec3 WBACK_CENTER = vec3(0.0, 2.5, -2.6);
const vec3 WBACK_HALF = vec3(2.7, 2.6, 0.1);

// 旋转方块（绕 Y 轴 ~34° = 0.6 rad）
const vec3 BOX_CENTER = vec3(-1.0, 0.75, 0.8);
const vec3 BOX_HALF = vec3(0.75);
const float BOX_YAW = 0.6;

// 球
const vec3 SPHERE_CENTER = vec3(1.2, 1.0, -0.8);
const float SPHERE_R = 1.0;

// ---- 反照率（与 main.tscn 材质一致）----
const vec3 ALBEDO_FLOOR  = vec3(0.78, 0.78, 0.78); // 浅灰
const vec3 ALBEDO_CEIL   = vec3(0.78, 0.78, 0.78); // 浅灰
const vec3 ALBEDO_WLEFT  = vec3(0.75, 0.12, 0.12); // 红
const vec3 ALBEDO_WRIGHT = vec3(0.12, 0.75, 0.12); // 绿
const vec3 ALBEDO_WBACK  = vec3(0.78, 0.78, 0.78); // 浅灰
const vec3 ALBEDO_BOX    = vec3(0.78, 0.78, 0.78); // 浅灰
const vec3 ALBEDO_SPHERE = vec3(0.78, 0.78, 0.78); // 浅灰
const float ROUGHNESS_FLOOR  = 0.2;
const float ROUGHNESS_CEIL   = 0.8;
const float ROUGHNESS_WLEFT  = 0.8;
const float ROUGHNESS_WRIGHT = 0.8;
const float ROUGHNESS_WBACK  = 0.8;
const float ROUGHNESS_BOX    = 0.8;
const float ROUGHNESS_SPHERE = 0.1;

// 绕 Y 旋转 (x,z)：world->local 用 +yaw
vec2 rot_y_xz(vec2 v, float yaw) {
	float c = cos(yaw), s = sin(yaw);
	return vec2(c * v.x + s * v.y, -s * v.x + c * v.y);
}

// ---- 求交函数 ----

float intersect_sphere(vec3 ro, vec3 rd, vec3 c, float r) {
	vec3 oc = ro - c;
	float b = dot(oc, rd);
	float k = dot(oc, oc) - r * r;
	float disc = b * b - k;
	if (disc < 0.0) return -1.0;
	float sq = sqrt(disc);
	float t0 = -b - sq;
	if (t0 > 0.0) return t0;
	float t1 = -b + sq;
	return t1 > 0.0 ? t1 : -1.0;
}

float intersect_aabb(vec3 ro, vec3 rd, vec3 c, vec3 h) {
	vec3 invd = 1.0 / rd;
	vec3 tlo = (c - h - ro) * invd;
	vec3 thi = (c + h - ro) * invd;
	vec3 tmin = min(tlo, thi);
	vec3 tmax = max(tlo, thi);
	float t0 = max(max(tmin.x, tmin.y), tmin.z);
	float t1 = min(min(tmax.x, tmax.y), tmax.z);
	if (t1 < t0 || t1 <= 0.0) return -1.0;
	return t0 > 0.0 ? t0 : t1;
}

float intersect_box(vec3 ro, vec3 rd) {
	vec3 d = ro - BOX_CENTER;
	vec2 dxz = rot_y_xz(d.xz, BOX_YAW);
	vec2 rxz = rot_y_xz(rd.xz, BOX_YAW);
	vec3 lro = vec3(dxz.x, d.y, dxz.y);
	vec3 lrd = vec3(rxz.x, rd.y, rxz.y);
	return intersect_aabb(lro, lrd, vec3(0.0), BOX_HALF);
}

// 旋转方块表面法线（命中点 p → 世界空间法线）
vec3 box_normal_at(vec3 p) {
	vec3 d = p - BOX_CENTER;
	vec2 dxz = rot_y_xz(d.xz, BOX_YAW); // world->local
	vec3 lp = vec3(dxz.x, d.y, dxz.y);
	vec3 ad = abs(lp / BOX_HALF);
	vec3 n_local;
	if (ad.x >= ad.y && ad.x >= ad.z) n_local = vec3(sign(lp.x), 0.0, 0.0);
	else if (ad.y >= ad.z) n_local = vec3(0.0, sign(lp.y), 0.0);
	else n_local = vec3(0.0, 0.0, sign(lp.z));
	// local->world: 用 -yaw 旋转 XZ
	vec2 nxz = rot_y_xz(n_local.xz, -BOX_YAW);
	return vec3(nxz.x, n_local.y, nxz.y);
}

// 矩形面光源求交（法线固定 -Y，XZ 平面内）
float intersect_rect(vec3 ro, vec3 rd, vec3 c, vec3 n, vec2 half_size) {
	float denom = dot(rd, n);
	if (abs(denom) < 1e-6) return -1.0;
	float t = dot(c - ro, n) / denom;
	if (t <= 0.0) return -1.0;
	vec3 p = ro + rd * t;
	vec3 d = p - c;
	if (abs(d.x) > half_size.x || abs(d.z) > half_size.y) return -1.0;
	return t;
}

// 所有遮挡几何体的最近命中 t（<0 表示 miss）
float trace_geometry_nearest(vec3 ro, vec3 rd) {
    const float EPS = 0.0;
	float best = -1.0;
	float t;
	// 5 面墙
	t = intersect_aabb(ro, rd, FLOOR_CENTER, FLOOR_HALF);
	if (t > EPS && (best < 0.0 || t < best)) best = t;
	t = intersect_aabb(ro, rd, CEIL_CENTER, CEIL_HALF);
	if (t > EPS && (best < 0.0 || t < best)) best = t;
	t = intersect_aabb(ro, rd, WLEFT_CENTER, WLEFT_HALF);
	if (t > EPS && (best < 0.0 || t < best)) best = t;
	t = intersect_aabb(ro, rd, WRIGHT_CENTER, WRIGHT_HALF);
	if (t > EPS && (best < 0.0 || t < best)) best = t;
	t = intersect_aabb(ro, rd, WBACK_CENTER, WBACK_HALF);
	if (t > EPS && (best < 0.0 || t < best)) best = t;
	// 内部物体
	t = intersect_box(ro, rd);
	if (t > EPS && (best < 0.0 || t < best)) best = t;
	t = intersect_sphere(ro, rd, SPHERE_CENTER, SPHERE_R);
	if (t > EPS && (best < 0.0 || t < best)) best = t;
	return best;
}

// Step 6：带法线、反照率、粗糙度输出的最近命中（法线朝向盒内 / 球外）
float trace_geometry_nearest_n(vec3 ro, vec3 rd, out vec3 normal, out vec3 albedo, out float roughness) {
	float best = -1.0;
	normal = vec3(0.0, 1.0, 0.0);
	albedo = vec3(0.0);
	roughness = 1.0;
	float t;
	// 5 面墙：固定法线（朝向盒内）
	t = intersect_aabb(ro, rd, FLOOR_CENTER, FLOOR_HALF);
	if (t > 0.0 && (best < 0.0 || t < best)) { best = t; normal = vec3(0.0, 1.0, 0.0); albedo = ALBEDO_FLOOR; roughness = ROUGHNESS_FLOOR; }
	t = intersect_aabb(ro, rd, CEIL_CENTER, CEIL_HALF);
	if (t > 0.0 && (best < 0.0 || t < best)) { best = t; normal = vec3(0.0, -1.0, 0.0); albedo = ALBEDO_CEIL; roughness = ROUGHNESS_CEIL; }
	t = intersect_aabb(ro, rd, WLEFT_CENTER, WLEFT_HALF);
	if (t > 0.0 && (best < 0.0 || t < best)) { best = t; normal = vec3(1.0, 0.0, 0.0); albedo = ALBEDO_WLEFT; roughness = ROUGHNESS_WLEFT; }
	t = intersect_aabb(ro, rd, WRIGHT_CENTER, WRIGHT_HALF);
	if (t > 0.0 && (best < 0.0 || t < best)) { best = t; normal = vec3(-1.0, 0.0, 0.0); albedo = ALBEDO_WRIGHT; roughness = ROUGHNESS_WRIGHT; }
	t = intersect_aabb(ro, rd, WBACK_CENTER, WBACK_HALF);
	if (t > 0.0 && (best < 0.0 || t < best)) { best = t; normal = vec3(0.0, 0.0, 1.0); albedo = ALBEDO_WBACK; roughness = ROUGHNESS_WBACK; }
	// 旋转方块
	t = intersect_box(ro, rd);
	if (t > 0.0 && (best < 0.0 || t < best)) {
		best = t;
		normal = box_normal_at(ro + rd * t);
		albedo = ALBEDO_BOX;
		roughness = ROUGHNESS_BOX;
	}
	// 球
	t = intersect_sphere(ro, rd, SPHERE_CENTER, SPHERE_R);
	if (t > 0.0 && (best < 0.0 || t < best)) {
		best = t;
		normal = normalize((ro + rd * t) - SPHERE_CENTER);
		albedo = ALBEDO_SPHERE;
		roughness = ROUGHNESS_SPHERE;
	}
	return best;
}

// 点是否位于任意几何体内部（用于探针有效性剔除）
bool point_in_scene(vec3 p) {
	// 5 面墙
	if (all(greaterThanEqual(p, FLOOR_CENTER - FLOOR_HALF))
		&& all(lessThanEqual(p, FLOOR_CENTER + FLOOR_HALF))) return true;
	if (all(greaterThanEqual(p, CEIL_CENTER - CEIL_HALF))
		&& all(lessThanEqual(p, CEIL_CENTER + CEIL_HALF))) return true;
	if (all(greaterThanEqual(p, WLEFT_CENTER - WLEFT_HALF))
		&& all(lessThanEqual(p, WLEFT_CENTER + WLEFT_HALF))) return true;
	if (all(greaterThanEqual(p, WRIGHT_CENTER - WRIGHT_HALF))
		&& all(lessThanEqual(p, WRIGHT_CENTER + WRIGHT_HALF))) return true;
	if (all(greaterThanEqual(p, WBACK_CENTER - WBACK_HALF))
		&& all(lessThanEqual(p, WBACK_CENTER + WBACK_HALF))) return true;
	// 旋转方块
	vec3 d = p - BOX_CENTER;
	vec2 dxz = rot_y_xz(d.xz, BOX_YAW);
	if (abs(dxz.x) < BOX_HALF.x && abs(d.y) < BOX_HALF.y && abs(dxz.y) < BOX_HALF.z) return true;
	// 球
	if (length(p - SPHERE_CENTER) < SPHERE_R) return true;
	return false;
}

// ---- 探针重定位：对几何体内的探针，沿 6 轴方向找最近表面 ----
// 返回值：hit 距离（>0 命中），法线朝向探针外（点 → 表面外侧）
float probe_offset_ray(vec3 ro, vec3 rd, out vec3 normal) {
	normal = vec3(0.0);
	float best = -1.0;
	float t;
	t = intersect_aabb(ro, rd, FLOOR_CENTER, FLOOR_HALF);
	if (t > 0.0 && (best < 0.0 || t < best)) { best = t; normal = vec3(0.0, 1.0, 0.0); }
	t = intersect_aabb(ro, rd, CEIL_CENTER, CEIL_HALF);
	if (t > 0.0 && (best < 0.0 || t < best)) { best = t; normal = vec3(0.0, -1.0, 0.0); }
	t = intersect_aabb(ro, rd, WLEFT_CENTER, WLEFT_HALF);
	if (t > 0.0 && (best < 0.0 || t < best)) { best = t; normal = vec3(1.0, 0.0, 0.0); }
	t = intersect_aabb(ro, rd, WRIGHT_CENTER, WRIGHT_HALF);
	if (t > 0.0 && (best < 0.0 || t < best)) { best = t; normal = vec3(-1.0, 0.0, 0.0); }
	t = intersect_aabb(ro, rd, WBACK_CENTER, WBACK_HALF);
	if (t > 0.0 && (best < 0.0 || t < best)) { best = t; normal = vec3(0.0, 0.0, 1.0); }
	t = intersect_box(ro, rd);
	if (t > 0.0 && (best < 0.0 || t < best)) {
		best = t;
		normal = box_normal_at(ro + rd * t);
	}
	t = intersect_sphere(ro, rd, SPHERE_CENTER, SPHERE_R);
	if (t > 0.0 && (best < 0.0 || t < best)) {
		best = t;
		normal = normalize((ro + rd * t) - SPHERE_CENTER);
	}
	return best;
}

// 对体内探针 wp，沿 6 轴方向 ray-march 找最近表面，返回偏移后的世界坐标。
// 若 6 方向都 miss → 无法重定位，返回原坐标（保持 invalid）。
vec3 relocate_probe(vec3 wp) {
	const vec3 dirs[6] = vec3[6](
		vec3( 1.0,  0.0,  0.0), vec3(-1.0,  0.0,  0.0),
		vec3( 0.0,  1.0,  0.0), vec3( 0.0, -1.0,  0.0),
		vec3( 0.0,  0.0,  1.0), vec3( 0.0,  0.0, -1.0)
	);
	float best_dist = 1e9;
	vec3 best_dir   = vec3(0.0);
	vec3 best_normal = vec3(0.0, 1.0, 0.0);
	for (int d = 0; d < 6; d++) {
		vec3 n;
		float t = probe_offset_ray(wp, dirs[d], n);
		if (t > 0.0 && t < best_dist) {
			best_dist = t;
			best_dir   = dirs[d];
			best_normal = n;
		}
	}
	if (best_dist > 0.0 && best_dist < 1e8) {
		vec3 relocate_offset = best_dist * best_dir + best_normal * OFFSET_EPS;
		float len = length(relocate_offset);
		if (len > CELL_SIZE) {
			relocate_offset *= CELL_SIZE / len;
		}
		return wp + relocate_offset;
	}
	return wp; // 无法重定位
}
