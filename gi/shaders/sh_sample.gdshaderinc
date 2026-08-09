// sh_sample.gdshaderinc — SH 结构体 + 3×3×3 手动单点采样（公共，被 sh_probe_lit.gdshader 与 sh_projection.glsl 引用）
// 依赖调用方在 include/拼接前定义宏：
//   SH_DIMS_F  (vec3  网格维度)
//   SH_DIMS_I  (ivec3 网格维度)
//   SH_C0..SH_C8 (sampler3D 系数)
//   SH_VALID    (sampler3D validity)
//   SH_OFFSET   (sampler3D 探针偏移，世界坐标增量)
//   SH_CELL_SIZE (float 格子边长；把世界偏移换算成 texel 单位)
// 并已声明对应 uniform。

// 9 个 SH 系数（标准实球谐，z 为极轴，与 sh_common.glsl 一致）
// 索引：0=L00, 1=L1,-1, 2=L1,0, 3=L1,1, 4=L2,-2, 5=L2,-1, 6=L2,0, 7=L2,1, 8=L2,2
struct SH {
	vec3 c0;
	vec3 c1;
	vec3 c2;
	vec3 c3;
	vec3 c4;
	vec3 c5;
	vec3 c6;
	vec3 c7;
	vec3 c8;
};

// 3×3×3 手动单点采样：texel 中心 fetch，tent(1.5) 权重，
// 跳过无效探针（validity<0.5），按有效权重归一化返回有效探针加权平均。
// vout = 有效权重占比（0=全无效 → 调用方用于环境光兜底）。
// 与硬件三线性（2×2×2 = 8 tap）不同，这里 27 tap 并显式剔除无效探针。
// 权重中心随各探针的偏移（SH_OFFSET）移动：重定位探针的实际位置 ≠ 网格中心，
// 若仍按网格中心定权，会把"已移走的探针"按旧位置加权，导致条纹/偏置。
SH sample_sh_3x3x3(vec3 uvw, out float vout) {
	vec3 fc = uvw * SH_DIMS_F - 0.5; // 采样点 texel 空间（texel i 中心在 i）
	ivec3 n = ivec3(round(fc));
	ivec3 dims = SH_DIMS_I;
	vec3 inv_dims = 1.0 / SH_DIMS_F;

	SH acc;
	acc.c0 = vec3(0.0); acc.c1 = vec3(0.0); acc.c2 = vec3(0.0);
	acc.c3 = vec3(0.0); acc.c4 = vec3(0.0); acc.c5 = vec3(0.0);
	acc.c6 = vec3(0.0); acc.c7 = vec3(0.0); acc.c8 = vec3(0.0);
	float wsum_valid = 0.0;
	float wsum_all = 0.0;

	for (int dz = -1; dz <= 1; dz++) {
		for (int dy = -1; dy <= 1; dy++) {
			for (int dx = -1; dx <= 1; dx++) {
				ivec3 idx = n + ivec3(dx, dy, dz);
				if (any(lessThan(idx, ivec3(0))) || any(greaterThan(idx, dims - 1))) {
					// 越界忽略
					continue;
				}
				vec3 u = (vec3(idx) + 0.5) * inv_dims; // texel 中心
				// 跳过无效探针
				if (texture(SH_VALID, u).r < 0.5) continue;

				// 纯网格距离权重（DDGI 标准：偏移只影响投影，不影响采样插值）
				vec3 d = abs(vec3(idx) - fc);
				vec3 w3 = max(vec3(0.0), 1.5 - d); // tent 半宽 1.5
				float w = w3.x * w3.y * w3.z;
				wsum_all += w;

				wsum_valid += w;
				acc.c0 += w * texture(SH_C0, u).rgb;
				acc.c1 += w * texture(SH_C1, u).rgb;
				acc.c2 += w * texture(SH_C2, u).rgb;
				acc.c3 += w * texture(SH_C3, u).rgb;
				acc.c4 += w * texture(SH_C4, u).rgb;
				acc.c5 += w * texture(SH_C5, u).rgb;
				acc.c6 += w * texture(SH_C6, u).rgb;
				acc.c7 += w * texture(SH_C7, u).rgb;
				acc.c8 += w * texture(SH_C8, u).rgb;
			}
		}
	}
	float inv = 1.0 / max(wsum_valid, 1e-4);
	acc.c0 *= inv; acc.c1 *= inv; acc.c2 *= inv; acc.c3 *= inv; acc.c4 *= inv;
	acc.c5 *= inv; acc.c6 *= inv; acc.c7 *= inv; acc.c8 *= inv;
	vout = wsum_valid / max(wsum_all, 1e-4);
	return acc;
}

// 2×2×2 手动三线性（等效硬件三线性）：8 tap，线性 mix 权重（partition of unity），
// 跨域（fc 跨整数边界）时离开邻域的邻居权重连续趋近 0、新邻居从 0 起，
// 网格接缝处天然平滑（对角探针权重在边缘趋近 0）。
// 注意：权重走标准三线性 mix，不感知探针偏移（SH_OFFSET）；
// 偏移感知版本见 sample_sh_3x3x3（4×4×4 邻域 + tent 权重）。
// 显式剔除无效探针并按有效权重归一化；vout = 有效权重占比。
SH sample_sh_2x2x2(vec3 uvw, out float vout) {
	vec3 fc = uvw * SH_DIMS_F - 0.5; // texel 空间（texel i 中心在 i）
	ivec3 n = ivec3(floor(fc));      // 左下角 texel
	vec3 f = fc - vec3(n);           // [0,1) 分数部分
	ivec3 dims = SH_DIMS_I;
	vec3 inv_dims = 1.0 / SH_DIMS_F;

	SH acc;
	acc.c0 = vec3(0.0); acc.c1 = vec3(0.0); acc.c2 = vec3(0.0);
	acc.c3 = vec3(0.0); acc.c4 = vec3(0.0); acc.c5 = vec3(0.0);
	acc.c6 = vec3(0.0); acc.c7 = vec3(0.0); acc.c8 = vec3(0.0);
	float wsum_valid = 0.0;
	float wsum_all = 0.0;

	for (int dz = 0; dz <= 1; dz++) {
		for (int dy = 0; dy <= 1; dy++) {
			for (int dx = 0; dx <= 1; dx++) {
				ivec3 idx = n + ivec3(dx, dy, dz);
				if (any(lessThan(idx, ivec3(0))) || any(greaterThan(idx, dims - 1))) {
					// 越界忽略
					continue;
				}
				vec3 u = (vec3(idx) + 0.5) * inv_dims; // texel 中心

				// 标准三线性 mix 权重：各轴选 (1-f) 或 f
				vec3 wl = mix(vec3(1.0) - f, f, vec3(float(dx), float(dy), float(dz)));
				float w = wl.x * wl.y * wl.z;
				wsum_all += w; // 名义权重（含无效探针，作 vout 分母）

				if (texture(SH_VALID, u).r < 0.5) continue; // 无效探针不贡献系数

				wsum_valid += w;
				acc.c0 += w * texture(SH_C0, u).rgb;
				acc.c1 += w * texture(SH_C1, u).rgb;
				acc.c2 += w * texture(SH_C2, u).rgb;
				acc.c3 += w * texture(SH_C3, u).rgb;
				acc.c4 += w * texture(SH_C4, u).rgb;
				acc.c5 += w * texture(SH_C5, u).rgb;
				acc.c6 += w * texture(SH_C6, u).rgb;
				acc.c7 += w * texture(SH_C7, u).rgb;
				acc.c8 += w * texture(SH_C8, u).rgb;
			}
		}
	}
	float inv = 1.0 / max(wsum_valid, 1e-4);
	acc.c0 *= inv; acc.c1 *= inv; acc.c2 *= inv; acc.c3 *= inv; acc.c4 *= inv;
	acc.c5 *= inv; acc.c6 *= inv; acc.c7 *= inv; acc.c8 *= inv;
	vout = wsum_valid / max(wsum_all, 1e-4);
	return acc;
}

// 单点采样 SH：直接在 texel 中心读取 9 系数（不做 3×3×3 加权插值）。
// 返回最邻近单个 texel 的 SH；validity 由调用方自行判断（vout=该 texel validity）。
// 用于需要"按探针精确取值"的场景（如重定位探针的原点查询）。
SH sample_sh(vec3 uvw, out float vout) {
	ivec3 dims = SH_DIMS_I;
	vec3 inv_dims = 1.0 / SH_DIMS_F;
	vec3 fc = clamp(uvw * SH_DIMS_F, vec3(0.0), vec3(dims) - 1e-3); // 钳到网格内
	ivec3 idx = ivec3(round(fc - 0.5)); // 取最邻近 texel
	idx = clamp(idx, ivec3(0), dims - 1);
	vec3 u = (vec3(idx) + 0.5) * inv_dims;

	SH sh;
	sh.c0 = texture(SH_C0, u).rgb;
	sh.c1 = texture(SH_C1, u).rgb;
	sh.c2 = texture(SH_C2, u).rgb;
	sh.c3 = texture(SH_C3, u).rgb;
	sh.c4 = texture(SH_C4, u).rgb;
	sh.c5 = texture(SH_C5, u).rgb;
	sh.c6 = texture(SH_C6, u).rgb;
	sh.c7 = texture(SH_C7, u).rgb;
	sh.c8 = texture(SH_C8, u).rgb;
	vout = texture(SH_VALID, u).r;
	return sh;
}

// 从 SH 系数场重建方向 dir 的入射 radiance：L(ω) = Σ_{l=0}^{8} c_l · y_l(ω)
// 注意：radiance 重建不带余弦核 A_l（与 irradiance E(n)=Σ A_l·c_l·y_l(n) 不同）。
vec3 cal_sh_radiance(in SH sh, vec3 dir) {
	float x = dir.x, y = dir.y, z = dir.z;
	float sh0 = 0.282095;
	float sh1 = 0.488603 * y;
	float sh2 = 0.488603 * z;
	float sh3 = 0.488603 * x;
	float sh4 = 1.092548 * x * y;
	float sh5 = 1.092548 * y * z;
	float sh6 = 0.315392 * (3.0 * z * z - 1.0);
	float sh7 = 1.092548 * x * z;
	float sh8 = 0.546274 * (x * x - y * y);

	return sh.c0 * sh0
		+ sh.c1 * sh1 + sh.c2 * sh2 + sh.c3 * sh3
		+ sh.c4 * sh4 + sh.c5 * sh5 + sh.c6 * sh6 + sh.c7 * sh7 + sh.c8 * sh8;
}

// Ramamoorthi-Hanrahan 2001 辐照度重建（标准实球谐归一化，z 为极轴）
// E(n) = Σ A_l · c_l · y_l(n)，余弦核 A_l 已卷积进常数 k1-k5
vec3 calc_irradiance(in SH sh, vec3 nor) {
	const float k1 = 0.429043; // L2 项（A2·y2 系数）
	const float k2 = 0.511664; // L1 项（A1·y1 系数，×2 因 ±m 配对）
	const float k3 = 0.743125; // L2,0 z² 项
	const float k4 = 0.886227; // L0,0 环境光（A0·y00 = π·0.282095）
	const float k5 = 0.247708; // L2,0 修正项
	return k1 * sh.c8 * (nor.x * nor.x - nor.y * nor.y) // L2,2
		+ k3 * sh.c6 * nor.z * nor.z                       // L2,0 z²
		+ k4 * sh.c0                                       // L0,0 环境光
		- k5 * sh.c6                                       // L2,0 修正
		+ 2.0 * k1 * sh.c4 * nor.x * nor.y                 // L2,-2
		+ 2.0 * k1 * sh.c7 * nor.x * nor.z                 // L2,1
		+ 2.0 * k1 * sh.c5 * nor.y * nor.z                 // L2,-1
		+ 2.0 * k2 * sh.c3 * nor.x                         // L1,1
		+ 2.0 * k2 * sh.c1 * nor.y                         // L1,-1
		+ 2.0 * k2 * sh.c2 * nor.z;                        // L1,0
}

// ---- calc_albedo：Fresnel 分裂的间接光着色（gdshader 与 compute 共用）----
// albedo/roughness 作参数传入（gdshader 传 uniform，compute 传表面值）。
// PI 用 SH_PI 宏：gdshader 定义为内置 PI，compute 定义为 PI_F。
vec3 calc_albedo(in SH _sh_, vec3 _norm_, vec3 _view_dir_, vec3 _albedo_, float _roughness_) {
	vec3 irradiance = calc_irradiance(_sh_, _norm_);
	vec3 reflect_dir = reflect(-_view_dir_, _norm_);
	vec3 radiance = max(vec3(0.0), cal_sh_radiance(_sh_, reflect_dir));

	// 菲涅尔(Schlick近似) + roughness：粗糙度衰减镜面，衰减部分转入漫反射保能量守恒
	float ndotv = max(dot(_norm_, _view_dir_), 0.0);
	float fresnel = 0.04 + (1.0 - 0.04) * pow(1.0 - ndotv, 5.0);
	float spec = fresnel * (1.0 - _roughness_);    // roughness=0→全镜面, roughness=1→纯漫反射

	// 能量守恒：(1-spec) 含了漫反射份额 + 被 roughness 衰减掉的镜面能量
	vec3 diffuse = (1.0 - spec) * _albedo_ * irradiance / SH_PI;
	vec3 glossy  = spec * radiance;

	return diffuse + glossy;
}
