extends Node

## 运行 SH9 自检：投影 max(0, d·z) 余弦波瓣并与解析解对比。

func _ready() -> void:
	var result := SH9.self_test()
	for key in result:
		print(key, " = ", "%.6f" % result[key])
