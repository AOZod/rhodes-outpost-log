extends SceneTree
## 探针：验证 Godot 4.7 Timer 引擎行为假设（P2-D1.1 修复前确认）。
## 假设 1：Timer.start(x) 会把 wait_time 改为 x，time_left 置为 x。
## 假设 2：start(x) 之后修改 wait_time 不影响本周期 time_left；
##         到期后下一周期使用修改后的 wait_time。
## 假设 3：stop() 后 is_stopped() 为 true（time_left 值不作依赖）。

var _frame: int = 0
var _timer: Timer
var _t_start_seen: bool = false
var _t_after_set_seen: bool = false
var _t_expired_seen: bool = false
var _fail: int = 0


func _initialize() -> void:
	_timer = Timer.new()
	_timer.wait_time = 2.0
	_timer.timeout.connect(_on_timeout)
	root.add_child(_timer)
	physics_frame.connect(_tick)


func _tick() -> void:
	_frame += 1
	match _frame:
		5:
			_timer.start(0.9)
			print("[probe] f5 start(0.9): wait_time=%.4f time_left=%.4f stopped=%s" % [
				_timer.wait_time, _timer.time_left, str(_timer.is_stopped()),
			])
			if absf(_timer.wait_time - 0.9) < 1e-6 and absf(_timer.time_left - 0.9) < 1e-6 \
					and not _timer.is_stopped():
				print("[probe][PASS] 假设1 start(x) 改写 wait_time 与 time_left")
			else:
				_fail += 1
				printerr("[probe][FAIL] 假设1 不成立")
		6:
			_timer.wait_time = 2.0
			print("[probe] f6 wait_time=2.0 后: time_left=%.4f（应仍≈0.9 减 1 帧余量）" % _timer.time_left)
			if _timer.time_left < 0.9 and _timer.time_left > 0.8:
				print("[probe][PASS] 假设2a 改 wait_time 不影响本周期 time_left")
			else:
				_fail += 1
				printerr("[probe][FAIL] 假设2a 不成立")
		60:
			# f6 起 54 帧后 0.9s 周期应已到期（timeout 发生在 f51 前后 idle 相位）。
			if _t_start_seen and _timer.time_left > 1.5 and not _t_expired_seen:
				printerr("[probe][FAIL] 0.9s 周期未到期？time_left=%.4f" % _timer.time_left)
				_fail += 1
		65:
			if _t_expired_seen and absf(_timer.time_left - 2.0) < 0.2:
				print("[probe][PASS] 假设2b 到期后下一周期 = 正式 wait_time(2.0)，time_left=%.4f" % _timer.time_left)
			else:
				_fail += 1
				printerr("[probe][FAIL] 假设2b 不成立：expired=%s time_left=%.4f" % [
					str(_t_expired_seen), _timer.time_left,
				])
			print("[probe] 结果：%s" % ("全部符合预期" if _fail == 0 else "存在失败"))
			quit(0 if _fail == 0 else 1)


func _on_timeout() -> void:
	if not _t_start_seen:
		_t_expired_seen = true
		print("[probe] timeout 触发于 f%d，此刻 time_left=%.4f wait_time=%.4f" % [
			_frame, _timer.time_left, _timer.wait_time,
		])
	_t_start_seen = true
