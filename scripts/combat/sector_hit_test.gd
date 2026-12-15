class_name SectorHitTest
extends RefCounted
## 方向性扇形攻击区域与圆形碰撞体的相交测试（P2-C2.1）。
##
## 纯几何判定，不依赖物理空间帧同步：攻击结算时直接以当前坐标计算，
## 刚生成的敌人与移动中的敌人都能被立即正确判定，无漏判窗口。
##
## 判定语义：圆（敌人碰撞体）与扇形（顶点 origin、瞄准方向 direction、
## 总角度 total_angle、半径 radius）相交即命中——包括：
## 1. 圆心落在扇形内部（含恰好在边界上）；
## 2. 圆心在扇形外但碰撞体与扇形任一边界相交：
##    - 两条径向直边（origin → origin + 方向±半角 × radius）；
##    - 圆弧边界（以 origin 为圆心、radius 为半径、角度范围内的弧段）。
## 因此扇形边界附近的敌人按"碰撞体是否与区域接触"判定，
## 不使用任何固定容差；贴近但未接触的敌人不会误伤。
##
## 身后敌人（方向偏差超过半角且碰撞体够不到任何边界）永远不命中。

## 判定圆与扇形是否相交。
## origin：扇形顶点（玩家位置）；
## direction：瞄准方向（任意非零向量，内部归一化）；
## total_angle：扇形总角度（弧度，方向两侧各占一半）；
## radius：扇形半径（攻击距离）；
## circle_center / circle_radius：敌人碰撞体圆心与半径。
static func circle_overlaps_sector(
		origin: Vector2, direction: Vector2, total_angle: float,
		radius: float, circle_center: Vector2, circle_radius: float) -> bool:
	if total_angle <= 0.0 or radius <= 0.0 or circle_radius < 0.0:
		return false
	var dir := direction.normalized()
	if dir == Vector2.ZERO:
		return false
	var half_angle := total_angle * 0.5
	var to_center := circle_center - origin
	var distance := to_center.length()
	# 粗筛：圆整体在扇形半径之外（含碰撞体余量）→ 不可能相交。
	if distance - circle_radius > radius:
		return false
	# 扇形顶点被圆覆盖 → 圆必然与扇形相交。
	if distance <= circle_radius:
		return true
	var cos_half := cos(half_angle)
	var cos_angle := to_center.dot(dir) / distance
	if cos_angle >= cos_half:
		# 圆心方向在扇区角内：圆心在扇形内 → 相交；
		# 圆心超出半径 → 圆与弧边界相交（外距已由粗筛保证 ≤ radius + circle_radius）。
		if distance <= radius:
			return true
		return distance - circle_radius <= radius
	# 圆心方向在扇区角外：碰撞体仍可能与两条径向边或弧段相交。
	var edge_right := dir.rotated(half_angle) * radius
	var edge_left := dir.rotated(-half_angle) * radius
	if _segment_intersects_circle(origin, edge_right, circle_center, circle_radius):
		return true
	if _segment_intersects_circle(origin, edge_left, circle_center, circle_radius):
		return true
	# 弧段相交：两圆相交（内距条件），且交点角度落入扇区范围。
	if distance + circle_radius < radius:
		return false # 圆整体在半径圆内部，碰不到弧。
	var cos_phi := (distance * distance + radius * radius
			- circle_radius * circle_radius) / (2.0 * distance * radius)
	var phi := acos(clampf(cos_phi, -1.0, 1.0))
	var angle := acos(clampf(cos_angle, -1.0, 1.0))
	return angle - phi <= half_angle


## 线段与圆相交测试：线段上到圆心最近的点距离 ≤ 圆半径。
static func _segment_intersects_circle(
		from_point: Vector2, to_point: Vector2,
		circle_center: Vector2, circle_radius: float) -> bool:
	var segment := to_point - from_point
	var length_squared := segment.length_squared()
	if length_squared < 0.0001:
		return from_point.distance_to(circle_center) <= circle_radius
	var t := clampf(
		(circle_center - from_point).dot(segment) / length_squared, 0.0, 1.0
	)
	return (from_point + segment * t).distance_to(circle_center) <= circle_radius
