# P2-D6 交接报告 · 完整数据台账（2026-11-19）

> 配套代码附录：`docs/p2d6_handoff_code.md`（11 个代码文件全文+资源+场景关键行，217KB，自动拼接与磁盘一致）。
> 完成状态：P2-D6 全部完成，按约定停止，不进 P2-D7，等待 ChatGPT 审核。

## 一、任务 A：历史基线核对（无文件改动）

- 17 套件实录（P2-D5 末基线复核）：TOTAL=**586 PASS / 0 FAIL / 0 SCRIPT ERROR**，与 P2-D5 报告一致。
- 逐套件：phase1=12 / p2a=13 / p2b_combat=16 / p2b_system=12 / p2c1_exp=24 / p2c1_integration=24 / p2c2_melee=19 / p2c2_stats=18 / p2c2_upgrade=36 / p2c2_sector=42 / p2c2_physics=34 / p2d1_waves=55 / p2d1_spawn_pause=50 / p2d2_elite=54 / p2d3_fang_skill=49 / p2d4_deployment=**55** / p2d5=73。
- **586 vs 585 差异定论**：p2d4 实测 55 vs P2-D4 报告 54，差的 1 条 = p2d4_deployment F9 占位说明断言（`_pass("F9 敌人之间物理碰撞与群集行为由 P2-C2.2 既有套件回归覆盖…")` 无条件调用；P2-D4 报告统计口径未计入）。无 git 仓库无法考古，以实测 586 为准，本轮不加不减旧断言。
- spawn_pause 10/10 全绿、waves 10/10 全绿（RNG 脆性 0 次）。

## 二、本轮完整回归（任务书十五节）

- **18 套件（17 旧 + p2d6 新）全部 exit=0 / 0 FAIL / 0 SCRIPT ERROR**。
- 精确口径（grep "PASS]"）：671 = 586（旧，与基线完全一致）+ 85（p2d6 新增）。
- 唯二旧文件适配（任务书允许，断言数不变）：
  - `tests/smoke_test_p2c2_physics.gd` C1：mask 18→50（含 2/16/32），断言目的不变，34 条不变。
  - `tests/smoke_test_p2d5_deployed_combat.gd`：`EXPECTED_MAX_HP` 80→120 常量驱动全部 HP 期望 + F7 两处 HUD 文本 "75/80"→"75/120"，73 条不变。
- p2d6 单套件 **10 连跑**：10/10 exit=0、PASS=85、FAIL=0（RNG/时序脆性 0 次）。

## 三、p2d6 新套件断言台账（85 ≥ 65 达标）

| 组 | 数量 | 覆盖 |
|----|------|------|
| A 数据 | 11 | tres 全字段（远程 8 参数+blocks_enemies）、Resource 无 current_hp/cooldown（运行时态不入 Resource） |
| B 多部署 | 13 | 双部署同场、DP 事务 6+8、满员拒绝、per-type 冷却互不阻塞、死亡不删另一名、撤回不影响攻击 |
| C 冷却 | 11 | 双撤回双冷却、暂停冻结快照、波间推进、对称独立、DP=0 拒绝、死亡冷却、幂等、满血 |
| D 战斗 | 14 | 双单位同敌 8+12 双结算、间隔时序（2.0s=120 帧）、范围 180、精英索敌、死亡信号幂等、暂停/波间/STOPPED |
| E 索敌 | 12 | 三目标分化、防抖 60 帧、重索敌、无敌窗共享/独立、单通道、离区停伤、回区续接 |
| F 物理 | 11 | 前线阻挡/远程不阻挡（走透 <12）、远程可被接触、玩家 mask 配置、敌敌碰撞、真撞墙、重叠部署拒绝（近点+远点成功） |
| G HUD | 13 | 双按钮文案/禁用态、双 HP 行、双冷却、撤回死亡互不影响、暂停/波间/STOPPED、重开重置、布局结构 |
| **计** | **85** | |

## 四、交付文件清单（磁盘实况）

| 文件 | 状态 | 行数 |
|------|------|------|
| scripts/deployment/deployable_operator_data.gd | 修改：+`@export blocks_enemies: bool = true` | 39 |
| scripts/deployment/support_operator.gd | 修改：setup() 碰撞层 16/32、_ready 视觉分支 | 247 |
| scripts/deployment/deployment_controller.gd | **整文件重写**：多实例 UnitRuntime/per-type | 639 |
| scripts/game/game_world.gd | 修改：+`@export deployable_unit_data_ranged` + setup 第 7 参 | ~300 |
| scenes/game/game_world.tscn | 修改：+ext_resource 17_rangeddata + 属性 | - |
| scripts/util/pixel_art_generator.gd | 修改：+_RANGED_PALETTE/_RANGED_PATTERN/make_ranged_operator_texture | - |
| scripts/ui/hud.gd | 大改：双按钮/双 HP 行/per-type 冷却/旧 API 兼容推断 | 672 |
| scenes/ui/hud.tscn | 修改：+DeployButtonRanged/UnitHpRowRanged 三件套/StyleBoxFlat_ranged_hp_fill | - |
| scripts/main/main.gd | 修改：双按钮装配/per-type 信号/**按钮路由修复** | 185 |
| scenes/enemies/originium_slug.tscn | 修改：ContactArea mask 18→**50** | - |
| scenes/enemies/elite_originium_slug.tscn | 修改：ContactArea mask 18→**50** | - |
| resources/deployment/support_operator_ranged.tres | **新建**（8 参数全配） | - |
| resources/deployment/support_operator_prototype.tres | 修改：max_hp 80→**120** | - |
| tests/smoke_test_p2c2_physics.gd | 适配：C1 mask 50（断言数不变 34） | - |
| tests/smoke_test_p2d5_deployed_combat.gd | 适配：EXPECTED_MAX_HP 120（断言数不变 73） | - |
| tests/smoke_test_p2d6_multi_deployment.gd | **新建**（85 断言 7 组 A-G） | 1721 |
| tests/diag_deployment_p2d6.gd | **新建** GUI 探针（27 断言 21 阶段） | 662 |
| docs/p2d6_handoff_code.md | 新建（完整代码附录） | 217KB |
| probe_p6_*.png | 24 张（12 场景 × 2 分辨率） | - |

- **project.godot 未修改**（本轮零改动；无新增 Autoload、无渲染/拉伸变更）。
- 运行时状态不入 Resource：UnitRuntime 为 DeploymentController 内部 Reflected 类（`class UnitRuntime`），Resource 只存静态配置。

## 五、GUI 实机验证（任务书十六节）

- 640×360：exit=0，**27 OK / 0 NG**；800×600：exit=0，**27 OK / 0 NG**。
- 断言覆盖：初始双按钮装配 / 前线部署扣 6 DP+120 满血+按钮"撤回" / 远程部署扣 8 DP+55 满血+双 HP 行 / 双按钮"撤回"文案 / 远程 180 射程攻击计数 / 前线受接触伤害（HP 115/120 实测）/ 前线撤回互不影响（远程在场+独立冷却） / 前线冷却文案"再部署 Xs" / 再部署成功 / 远程离场前线继续作战 / 升级暂停+双冷却冻结 / 波间前线在场攻击系统未冻结 / 芬穿行（落点距远程 2.0px）/ 失败链 STOPPED / 重开归零（IDLE/DP 0/双冷却清零）。
- 截图 24 张（probe_p6_*_{640,800}.png），深度核验 4 张：both_deployed（双按钮"撤回支援/撤回远程"+双 HP 行 120/120+55/55+三单位同框）、ranged_sniping（前线 115/120 受击+远程满血挡刀+敌 5 只）、front_recalled（前线冷却 15s+远程 55/55 在场+按钮分化）、failed（"行动失败"红字+副标题+重新开始+血 0/115+部署"已终止"双按钮禁用）。

## 六、GUI 探针发现并修复的真 bug（产品级）

`main.gd _handle_deploy_button_for`：旧实现按**聚合状态**路由（DEPLOYED/REDEPLOY_COOLDOWN → recall）——前线在场时聚合态为 DEPLOYED，按远程按钮被误送 `recall_unit(远程)`（无在场单位）→ 无声失败。**修复**：per-type 意图路由——选位中→cancel；**该类型**在场→recall 该类型；其余→enter_placement_mode（冷却/满员/DP 由控制器资格检查内部拒绝）。修复后 p2d4/p2d5/p2d6 三套件回归全绿（单类型语义不变）。

## 七、已知问题（不隐瞒）

1. **fixed-fps GUI 渲染滞后**：逻辑超速于渲染（约 20 逻辑帧/渲染帧），瞬时 UI（死亡面板）需 ≥240 逻辑帧晚帧截图（f60 早帧 visible=true 但画面未含）。探针已用 f240；实机游玩无影响（渲染帧率正常）。
2. **远程 55HP 生存窗口短**：敌群围攻前线失败转火时远程 15-20s 内阵亡属正常数值表现（55/(5.45÷0.7)≈7s 裸奔），探针以"前线挡刀+死亡互不影响"语义断言，数值平衡留给 P2-D7。
3. **波间索敌真空**：波间刷怪停止+残敌清光时单位无目标、攻击计数不涨（攻击系统未冻结，语义正常），探针佐证改"在场+累计攻击>0"。
4. **800 tag 截图为逻辑层**：stretch viewport 下 get_image() 抓 640×360 逻辑内容，800 窗口交互由探针断言验证（与 P2-D5 交付口径一致）。
5. p2d6 E13/F4/F5 依赖瞬移压制索敌竞态（芬瞬移左墙），正式路径未改动。
