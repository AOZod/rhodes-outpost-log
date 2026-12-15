# 罗德岛外勤记录 — 项目长期记忆

## 协作模式（2026-12-03 更新）
- **ChatGPT 已不可用（用户 2026-12-03 明确：不再输出《复制给 ChatGPT 的反馈》代码块）**。GLM 接管全职责：规划+审查+开发。流程保留：前置审计（只读）→ 任务书 → 开发 → 全量回归 → 交付报告，完成即停等用户裁决，验收依据真实测试证据而非自我评价。
- 开发路线图：D:/_下载/罗德岛外勤记录_后续开发任务路线图.txt（P2-E5~E6、E8、F1~F4 已完成；E7 部分覆盖 → P3 起按序推进）。

## 项目基线（2026-11-19，P2-D6 完成待 ChatGPT 审核）
- Godot 4.7.2 mono（D:/__MyGame/Godot_4.7.2_dotNET/.../Godot_v4.7.2-stable_mono_win64.exe）；GDScript Only；Mobile 渲染；640x360 viewport+keep+integer+nearest+snap_2d
- 主场景 Main 装配 GameSession/GameWorld/HUD/UpgradeController；无 EventBus 全信号通信；静态 data/*.tres，运行时态禁写回 Resource
- 碰撞层：墙1/玩家2/敌4/拾取8/前线单位16/远程单位32（P2-D6）；敌 mask=21（不含32 可穿远程）；ContactArea mask=**50**（2+16+32）；玩家 mask=1；单位 layer16/32 mask=0
- 统一防御公式 final=max(1, raw*100/(100+def))；芬 HP100/防20/攻20/速120/隔1.2/程44/拾取8；普通虫 HP30/速40/接触6/经验1；精英 HP120/速32/接触8/经验5（占 max_alive 名额、跨波遗留）
- 测试基线：18 套件 **671 断言**（旧 17=586+p2d6=85）；586 差异定论=p2d4 F9 占位断言统计口径

## 架构要点
- EnemyContainer 计数权威（注册表幂等注销）；add_to_group 在 _enter_tree；死亡链 Enemy.die→orb 于死亡位置
- 接触伤害：首触立即+每 0.8s 周期；0.7s 无敌窗（玩家/单位各自独立）；ai_enabled=false 冻结
- 敌动态索敌：combat_targets 组+0.25s 重评估+16px 切换优势；接触三规则（追逐优先/静态首触/单通道续接）
- AutoAttackController：60° 前向扇形（SectorHitTest 纯几何含敌碰撞半径）；索敌按中心点≤range、命中按碰撞体相交；冷却浮点坑=先递减后检查+ε1e-5
- OperatorRuntimeStats（RefCounted）属性唯一持有者；ATTACK_INTERVAL 下限 0.3
- WaveManager 五态机（PREPARING/ACTIVE/INTERMISSION/COMPLETED/STOPPED）是 spawner 唯一控制者；Spawner pause/resume 快照语义；改 spawn_interval 必须 set_spawn_interval
- UpgradeController：暂停不暂停 SceneTree；选择后必先 _panel.close() 再判断续开
- FangSkillController（玩家子组件；历史命名、行为通用、类名不改）：SP 1/s、30SP 触发+6DP、while 溢出结转、波间照常、终止态停
- **P3-A 干员数据架构**：OperatorData 新增 skill_data（替代死字段 skill_id；GameWorld 优先玩家数据，关卡 @export skill_data 仅回退且 tscn 已删配置行）/attack_mode（ATTACK_MODE_SECTOR_THRUST）/sector_angle_degrees（默认 60）/pickup_range（默认 12）/visual_id（VISUAL_FANG，分发在 OperatorPlayer._apply_visual）+ is_valid()；OperatorRuntimeStats 持 attack_mode+sector_angle（弧度，钳制 1~360°）；AutoAttackController 删 SECTOR_TOTAL_ANGLE 改读 stats.sector_angle，未知模式 _mode_supported=false 禁用；hud.setup_skill() 数据化技能名（p2d3 E1 用 contains 不受影响）
- DPManager：try_spend_dp 唯一扣费通道
- **DeploymentController（P2-D6 多实例）**：UnitRuntime per-type（_units/_unit_order）、per-type 资格/冷却/信号 unit_cooldown_changed、聚合 State 兼容（冷却优先重算）、MAX_TOTAL_DEPLOYED=2、无参接口=第一类型、_on_unit_defeated 实例匹配门控、扣费在 _execute_place 成功链内
- main 按钮路由=per-type 意图（选位→cancel/该类型在场→recall/否则 enter_placement_mode）——聚合状态路由是真 bug 已修
- 输入坐标：event.position 已是逻辑视口坐标（引擎 _make_input_local）；warp 与 click 必须隔帧
- HUD：MarginContainer+VBox 信号驱动；双按钮/双 HP 行(120/55)/per-type 冷却；装配后须主动推现值

## 测试体系（--headless -s --fixed-fps 60，physics_frame 驱动，printerr 落 stderr）
- 28 套件 **1233 断言**（27=1168+p3a=65；明细见各日日志）；GUI 探针 diag_*：multires_hud/upgrade_ui/sector_attack/waves_hud/wave_fail/elite/skill/deployment/deployment_p2d5/deployment_p2d6/p2f1/p2f2/p2f3/p2f4a/p2f4b/p2f4c/p2e7/p3a
- **P2-F2 暂停系统**：GameWorld._menu_paused 持有标志（set_action_active(true) 在持有期被忽略，恢复唯一通道 set_menu_paused(false)）；ESC 路由在 main._unhandled_input（升级面板可见→完全旁路；选位 ESC 由 DeploymentController 取消并 set_input_as_handled）；暂停面板=HUD PausePanel（继续→信号交装配层，重新/菜单复用 _on_restart/_on_menu_pressed）
- **P2-F4-B 升级卡片**：候选=Button 容器（text=名称保 U7/press_candidate）+子 VBox 四行 Label（全 IGNORE）；theme=upgrade_card_theme.tres 仅挂 ChoicesBox（focus 青框 vs hover 白框）；焦点链 _focus_first_card deferred grab；_clear_choices 先 remove_child 再 queue_free（否则重开旧卡占 child(0) 焦点残留）
- **P2-F3 结算统计**：RunSummaryStats（RefCounted 纯数据+freeze 冻结守卫）+RunSummaryTracker（集中采集：spawner.enemy_died=击杀唯一权威链、wave_started+intermission_started 取 max=到达波次、level_changed/upgrade_applied/unit_deployed；main 创建随场景释放）；main 死亡/完成时 settle→set_run_summary→show panel（settle 幂等=失败优先）；HUD 结算统计区只展示不采集；get_spawner() 新访问器
- 核心坑：①DONE 必 quit/_finish 否则空转挂起 SIGTERM；②fixed-fps GUI 渲染滞后 ~20 帧→瞬时 UI 用晚帧截图；③800/1024/1366 tag 截图=逻辑层 640x360（stretch viewport），交互靠断言；④freed 对象断言先 is_instance_valid、类型化 Node 参数在传参处即抛错（用 Variant）；⑤spawn 重叠被物理 recovery 分离→夹具禁重叠；⑥索敌竞态：敌 spawn 近芬会切目标→芬瞬移远点压制；⑦queue_free 帧末才删、同帧物理查询仍见→部署位检查前用同步 free；⑧探针信号连接/清零必须在 add_child 前；⑨波间断言禁硬编码帧位、轮询 state；⑩受控投射物须在暂停入口同帧生成（提前生成飞满 MAX_LIFETIME=2s 被回收→断言空比较）；⑪SceneTree 测试 _tick 内禁用 await physics_frame（信号重入失控阶段机），一律帧计数；⑫阶段机 enum 改名必须核对全部 next/case（跳级=超时假 FAIL）；⑬玩家静止时接触距离死亡的经验球仍在拾取圈内→升级类断言先清场防背景拾取噪声；⑭tscn 批量改 parent 用全局字符串替换会漏带后缀路径（须逐节点断言或改后全树校验）；⑮Theme 挂中间节点经祖先回退影响全子树——隔离空 Theme 无效，需精确挂载到目标节点；⑯BaseButton 键盘激活（ui_accept）释放时才 emit pressed→注入须 press+release 两事件；⑰stretch viewport 下鼠标注入=窗口像素坐标+Input.parse_input_event（root.push_input 会把逻辑坐标当窗口坐标错位）；⑱focus stylebox 叠加绘制覆盖 hover→视觉验证 hover 须用非焦点卡；⑲SceneTree 测试无 get_viewport()，用 root
- **P2-F4-A UI 视觉系统**（2026-12-01）：resources/ui/game_theme.tres（Button 五态）精确挂载 FailedPanel/CompletePanel/PausePanel+两个部署按钮；三面板 Center 下 PanelBox 共享底衬（StyleBoxFlat_sheet）；Dim 保持 0.72；部署提示随 theme 容器化达标；升级面板（动态 Button）与主菜单样式未受影响
- 新增 class_name 后先 `--headless --editor --quit-after 2` 刷全局类缓存；bash 直跑 GUI exe（PowerShell 撞 HTTP_PROXY）；GUI 截图用 get_viewport().get_texture() 落盘
