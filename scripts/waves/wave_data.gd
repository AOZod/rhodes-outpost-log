class_name WaveData
extends Resource
## 单个波次的静态参数描述（P2-D1）。
##
## 只描述"这一波怎么打"：持续多久、刷怪多快、最多同时存活多少敌人。
## 不负责生成敌人，也不负责显示 UI——生成由 EnemySpawner 执行，
## 节奏推进由 WaveManager 驱动，数值呈现由 HUD 完成。
## 波次压力只通过 spawn_interval 与 max_alive 体现：
## 敌人本身的属性（生命/攻击/防御/速度）不随波次变化（P2-D2 再引入成长）。
##
## 数据合法性由 is_valid() 统一校验：非法资源不能静默进入游戏，
## WaveManager 启动时会拒绝整组非法波次并报告错误。

## 本项目允许的单波最大存活敌人上限（全局硬上限，波次资源不得突破）。
## EnemySpawner 的 max_alive 上限同样引用此常量，数值只在此处定义一份。
const GLOBAL_MAX_ALIVE: int = 24

## 波次序号（从 1 开始；WaveManager 按数组顺序推进并校验序号连续）。
@export var wave_number: int = 1
## 波次持续时间（秒）。归零后停止本波新增刷怪并进入波次间隔。
@export var duration_seconds: float = 60.0
## 本波刷怪间隔（秒）。
@export var spawn_interval: float = 2.0
## 本波最大同时存活敌人数（依据 EnemyContainer 权威计数）。
@export var max_alive: int = 8

@export_group("Elite")
## 波次开始时生成的精英敌人场景（P2-D2）。elite_count_on_start 为 0 时可不配置。
@export var elite_enemy_scene: PackedScene
## 精英敌人的静态数据（P2-D2）。elite_count_on_start 为 0 时可不配置；
## 数量大于 0 时必须有效——Enemy 初始化需要 EnemyData 注入数值。
@export var elite_enemy_data: EnemyData
## 波次开始时请求生成的精英数量（0 = 本波无精英出场）。
## 精英占用与普通敌人相同的 max_alive 名额，不突破全局上限。
@export var elite_count_on_start: int = 0

@export_group("Fast Enemy")
## 普通周期刷怪抽中快速型源石虫的概率（P2-E1）。每次刷怪尝试独立抽取：
## 抽中走 fast 场景/数据，未抽中走普通场景/数据；0 = 本波不出快速型。
## 只影响普通周期刷怪——精英生成不参与本概率判断。
@export var fast_enemy_chance: float = 0.0

@export_group("Ranged Enemy")
## 普通周期刷怪抽中结晶喷射源石虫的概率（P2-E2）。每次刷怪尝试用同一个
## 随机值 r 三路分段选择：r < ranged_enemy_chance → 远程型；
## r < ranged_enemy_chance + fast_enemy_chance → 快速型；否则普通型。
## 两段概率不重叠；与快速型概率之和不得超过 1（is_valid 校验）。
## 两种特殊概率均为 0 时不消耗随机数（旧波次 RNG 行为不变）；
## 精英生成不参与本概率判断。
@export var ranged_enemy_chance: float = 0.0


## 数据合法性检查：持续时间、刷怪间隔必须大于 0；
## max_alive 必须大于 0 且不超过全局上限 GLOBAL_MAX_ALIVE；
## 精英配置（P2-D2）：数量不得为负、不得超过全局上限；
## 数量大于 0 时场景必须存在且可实例化、数据必须有效；
## 快速型概率（P2-E1）：必须位于 [0, 1]（越界视为非法资源，不静默进游戏）；
## 远程型概率（P2-E2）：必须位于 [0, 1]，且与快速型概率之和不超过 1
##（三路分段选择的前提——和超过 1 时普通型将被挤没了）。
func is_valid() -> bool:
	if duration_seconds <= 0.0:
		return false
	if spawn_interval <= 0.0:
		return false
	if max_alive <= 0 or max_alive > GLOBAL_MAX_ALIVE:
		return false
	if elite_count_on_start < 0 or elite_count_on_start > GLOBAL_MAX_ALIVE:
		return false
	if elite_count_on_start > 0:
		if elite_enemy_scene == null or not elite_enemy_scene.can_instantiate():
			return false
		if elite_enemy_data == null:
			return false
	if fast_enemy_chance < 0.0 or fast_enemy_chance > 1.0:
		return false
	if ranged_enemy_chance < 0.0 or ranged_enemy_chance > 1.0:
		return false
	if ranged_enemy_chance + fast_enemy_chance > 1.0:
		return false
	return true
