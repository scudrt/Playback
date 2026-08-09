class_name SH9
extends RefCounted

## L2 阶实球谐函数（9 系数，RGB 三通道）的投影与重建。
##
## 基函数采用 Ramamoorthi–Hanrahan 常用约定，投影与重建共用同一组基，保证自洽。
## 系数索引对应的基函数：
##   c[0]: Y00            = 0.282095
##   c[1]: Y1-1           = 0.488603 * y
##   c[2]: Y10            = 0.488603 * z
##   c[3]: Y11            = 0.488603 * x
##   c[4]: Y2-2           = 1.092548 * xy
##   c[5]: Y2-1           = 1.092548 * yz
##   c[6]: Y20            = 0.315392 * (3z^2 - 1)
##   c[7]: Y21            = 1.092548 * xz
##   c[8]: Y22            = 0.546274 * (x^2 - y^2)

const NUM_COEFFS := 9

## 余弦（Lambert）核对各带的衰减权重：A0 = π, A1 = 2π/3, A2 = π/4
## 用于将投影得到的 radiance SH 卷积成漫反射 irradiance。
const COSINE_KERNEL: Array[float] = [
	PI,
	TAU / 3.0, TAU / 3.0, TAU / 3.0,
	PI / 4.0, PI / 4.0, PI / 4.0, PI / 4.0, PI / 4.0,
]

var c: Array[Vector3]  # 9 个 RGB 系数


func _init() -> void:
	c.resize(NUM_COEFFS)
	zero()


func zero() -> void:
	for i in NUM_COEFFS:
		c[i] = Vector3.ZERO


## 归一化方向 dir 处的 9 个实 SH 基函数值。
static func basis(dir: Vector3) -> PackedFloat32Array:
	var x := dir.x
	var y := dir.y
	var z := dir.z
	return PackedFloat32Array([
		0.282095,
		0.488603 * y,
		0.488603 * z,
		0.488603 * x,
		1.092548 * x * y,
		1.092548 * y * z,
		0.315392 * (3.0 * z * z - 1.0),
		1.092548 * x * z,
		0.546274 * (x * x - y * y),
	])


## 累加一个方向采样（蒙特卡洛投影的一步）：c_i += radiance * y_i(dir)
func add_sample(dir: Vector3, radiance: Vector3) -> void:
	var b := basis(dir)
	for i in NUM_COEFFS:
		c[i] += radiance * b[i]


## 投影归一化：均匀球面采样 num_samples 次后调用，c_i *= 4π / N
func finish(num_samples: int) -> void:
	var w := 4.0 * PI / float(num_samples)
	for i in NUM_COEFFS:
		c[i] *= w


## 一步到位：将球面方向采样 dirs 及对应辐射率 colors 投影为 SH 系数。
static func project(dirs: PackedVector3Array, colors: PackedVector3Array) -> SH9:
	assert(dirs.size() == colors.size() and dirs.size() > 0)
	var sh := SH9.new()
	for i in dirs.size():
		sh.add_sample(dirs[i], colors[i])
	sh.finish(dirs.size())
	return sh


## 重建：方向 dir 处的函数值 f(dir) ≈ Σ c_i * y_i(dir)
func evaluate(dir: Vector3) -> Vector3:
	var b := basis(dir)
	var r := Vector3.ZERO
	for i in NUM_COEFFS:
		r += c[i] * b[i]
	return r


## 漫反射辐照度重建（余弦核卷积）：E(normal) = Σ A_l * c_i * y_i(normal)
## 若本对象存的是 radiance SH，这里返回法线 normal 处表面的 diffuse irradiance。
func evaluate_irradiance(normal: Vector3) -> Vector3:
	var b := basis(normal)
	var r := Vector3.ZERO
	for i in NUM_COEFFS:
		r += c[i] * (b[i] * COSINE_KERNEL[i])
	return r


func add(other: SH9) -> void:
	for i in NUM_COEFFS:
		c[i] += other.c[i]


func multiply_scalar(s: float) -> void:
	for i in NUM_COEFFS:
		c[i] *= s


## 均匀（近似）球面采样方向，Fibonacci 螺旋分布。
static func fibonacci_sphere(n: int) -> PackedVector3Array:
	var dirs := PackedVector3Array()
	dirs.resize(n)
	var golden := PI * (3.0 - sqrt(5.0))
	for i in n:
		var y := 1.0 - 2.0 * (float(i) + 0.5) / float(n)
		var r := sqrt(maxf(0.0, 1.0 - y * y))
		var phi := golden * float(i)
		dirs[i] = Vector3(cos(phi) * r, y, sin(phi) * r)
	return dirs


## 自检：投影解析余弦波瓣 f(d) = max(0, d·z)，与解析 SH 系数对比。
## 解析解：c0 = √π/2 ≈ 0.886227，c2 = √(π/3) ≈ 1.023328，c6 = √(5π)/8 ≈ 0.495416，
## 法线 +z 处 irradiance 精确值 = 2π/3 ≈ 2.094395（L2 截断约低估 0.7%，属正常）。
static func self_test(num_samples := 4096) -> Dictionary:
	var dirs := fibonacci_sphere(num_samples)
	var colors := PackedVector3Array()
	colors.resize(num_samples)
	for i in num_samples:
		colors[i] = Vector3.ONE * maxf(0.0, dirs[i].z)
	var sh := SH9.project(dirs, colors)
	return {
		"c0": sh.c[0].x, "c0_expected": 0.886227,
		"c2": sh.c[2].x, "c2_expected": 1.023328,
		"c6": sh.c[6].x, "c6_expected": 0.495416,
		"irradiance_z": sh.evaluate_irradiance(Vector3(0, 0, 1)).x,
		"irradiance_z_expected": TAU / 3.0,
	}
