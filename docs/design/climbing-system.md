# 百人转刀大比拼攀爬系统参考

本文档记录《百人转刀大比拼》攀爬能力的角色权限、场景物理约束、静态优化红线与排查命令。AI 蛋仔按需门控与四拍登台架构见 [ADR-0003](../adr/0003-bot-climbing-and-vertical-navigation.md)，场景分区与拓扑契约见 [arena-scene.md](arena-scene.md)。

## 1. 角色攀爬权限与参数

角色攀爬能力由服务端在 `SeHost.configure_character`（[se_host.lua](../../server/app/se_host.lua)）中初始化，并在运行期按角色类型门控。

| 角色类型 | 判定规则 | 初始 `ClimbEnabled` | 初始 `ControllerStateType.Climbing` | 运行期变化 | 攀爬速度 |
| --- | --- | --- | --- | --- | --- |
| 真人玩家 | `not Config.is_virtual_user_id(userId)` | `true` | `true` | 保持开启 | `Config.CLIMB_SPEED`（`4.5` m/s） |
| AI 蛋仔 | `Config.is_bot_user_id(userId)` 或 `tp.isBot == true` | `false` | `false` | 由 `BotManager` 经 `host.set_climb_enabled` 按需开关；眩晕、死亡或隐藏时强制关回 `false`。服务端虚拟 `EggyUnit` 贴墙仅进 `Climbing` 但零垂直抬升，须在门控开启后于段 1/段 2 分别触发原生 `Jump()` 借翻越衔接登顶 | `Config.CLIMB_SPEED`（`4.5` m/s） |
| GM 假人 | `Config.is_dummy_user_id(userId)` 或 `tp.isDummy == true` | `false` | `false` | 永久关闭 | `Config.CLIMB_SPEED`（`4.5` m/s） |

关键代码位置如下。

- 参数定义：`Config.CLIMB_SPEED = 4.5` 位于 [config.lua](../../common/kernel/config.lua)。
- 控制器开关：`apply_climb_gate` 同时设置 `ctrl.ClimbEnabled` 与 `ctrl:SetStateEnabled(Enums.ControllerStateType.Climbing, enabled)`，位于 [se_host.lua](../../server/app/se_host.lua)。
- 禁用状态表：`Config.DISABLED_CONTROLLER_STATES` 仅包含 `EggyLiftStart` 与 `EggyRush`，不得加入 `Climbing`（由 [repo_contracts_test.lua](../../tests/native/repo_contracts_test.lua) 机械校验）。
- AI 门控端口：`SubsystemPorts.build_bot_ports` 中的 `set_climb_enabled` 位于 [subsystem_ports.lua](../../server/app/subsystem_ports.lua)。

## 2. 场景攀爬墙清单与物理约束

全图共有 10 组两段式攀爬墙，每组由 1 个底层踏台（`*_Step1`，高 1.8 m，进深 3.0 m）与 1 个上段竖壁（`*_Wall2`，高 1.8 m，厚 0.4 m）组成，共 20 个物理节点。几何锚点以 `SpatialTopology.CLIMB_PORTALS`（[spatial_topology.lua](../../common/kernel/spatial_topology.lua)）为单一真源。

| 拓扑 ID | 所属分区（`Arena_Physics`） | 物理节点 | 标高跨越 |
| --- | --- | --- | --- |
| `climb_l1_n` | `Central_Main_Quad` | `L1_Climb_North_Step1`、`L1_Climb_North_Wall2` | `0.0 m` 至 `3.6 m` |
| `climb_l1_s` | `Central_Main_Quad` | `L1_Climb_South_Step1`、`L1_Climb_South_Wall2` | `0.0 m` 至 `3.6 m` |
| `climb_l2_n` | `Central_Main_Quad` | `L2_Climb_North_Step1`、`L2_Climb_North_Wall2` | `3.6 m` 至 `7.2 m` |
| `climb_l2_s` | `Central_Main_Quad` | `L2_Climb_South_Step1`、`L2_Climb_South_Wall2` | `3.6 m` 至 `7.2 m` |
| `climb_l2_west` | `Central_Main_Quad` | `L2_West_Climb_Step1`、`L2_West_Climb_Wall2` | `3.6 m` 至 `7.2 m` |
| `climb_ne_west` | `Satellite_NE_ClimbWalls` | `NE_Climb_West_Step1`、`NE_Climb_West_Wall2` | `0.0 m` 至 `3.6 m` |
| `climb_ne_east` | `Satellite_NE_ClimbWalls` | `NE_Climb_East_Step1`、`NE_Climb_East_Wall2` | `0.0 m` 至 `3.6 m` |
| `climb_nw_north` | `Satellite_NW_Interchange` | `NW_Climb_North_Step1`、`NW_Climb_North_Wall2` | `0.0 m` 至 `3.6 m` |
| `climb_se_north` | `Satellite_SE_PillarMaze` | `SE_Climb_North_Step1`、`SE_Climb_North_Wall2` | `0.0 m` 至 `3.6 m` |
| `climb_sw_north` | `Satellite_SW_SuspendedIslands` | `SW_Climb_North_Step1`、`SW_Climb_North_Wall2` | `0.0 m` 至 `3.6 m` |

上述 20 个物理节点必须同时满足以下属性。

| 属性 | 要求值 | 说明 |
| --- | --- | --- |
| `Climbable` | `true` | 允许角色挂墙攀爬 |
| `IsStaticOptimization` | `false` | 严禁开启组件静态优化（见第 3 节） |
| `BodyType` | `Static`（`1`） | 固定承重墙体 |
| `CanCollide` | `true` | 提供物理阻挡与踏台承重 |
| `CanQuery` | `true` | 供控制器检测墙面 |

## 3. 组件静态优化红线

不要对任何 `Climbable = true` 的场景物体开启 `IsStaticOptimization = true`。

- 引擎对 `IsStaticOptimization = true` 的物体仅创建渲染代理与静态物理体，运行时不再保留完整 `Unit` 对象。
- 在状态同步编辑器实测中，当 `*_Climb_*` 节点开启 `IsStaticOptimization = true` 时，即使 `Climbable = true`、`CanCollide = true` 且玩家控制器 `ClimbEnabled = true`，角色贴墙移动或起跳贴墙均无法进入 `Climbing` 状态。
- 取消单个子节点的 `IsStaticOptimization` 会沿父链向上级联祖先容器，不会取消同级兄弟节点的静态优化。地图中其余非攀爬静态建筑可继续保持 `IsStaticOptimization = true`。
- `Arena_Visual` 下对应的 `*_Climb_*_Sides` 与 `*_Climb_*_Top` 装饰外壳保持 `Climbable = false`、`CanCollide = false` 与 `CanQuery = false`，避免遮挡或干扰物理层。

## 4. 无法攀爬排查清单

当试玩中角色无法攀爬时，按以下顺序逐项检查。

1. 检查目标墙体的 `IsStaticOptimization` 是否为 `false`。
2. 检查目标墙体的 `Climbable`、`CanCollide` 与 `CanQuery` 是否均为 `true`。
3. 检查编辑器地图是否已同步仓库最新 Lua 脚本。若运行时 `require("common.kernel.config").CLIMB_SPEED` 为 `nil` 或玩家 `ClimbSpeed` 为默认 `3.0`，执行部署同步。
4. 在试玩的服务端与客户端检查玩家控制器的 `ClimbEnabled` 是否为 `true`，以及 `ctrl:GetStateEnabled(Enums.ControllerStateType.Climbing)` 是否启用。
5. 若仅 AI 蛋仔无法攀爬，检查 [bot_manager.lua](../../server/ai_bots/bot_manager.lua) 与 [arena_bot_brain.lua](../../server/ai_bots/arena_bot_brain.lua) 是否在门户对准阶段调用了 `set_climb_enabled(uid, true)`、在段 1/段 2 近墙（`<= AiConfig.CLIMB_JUMP_TRIGGER_DIST`）触发原生 `Jump()`，以及续推期是否按 `AiConfig.CLIMB_MOVE_REFRESH_TICKS` 绕过方向点积节流刷新 `move_player`。

## 5. 校验与维护命令

将下方命令中的 `19859` 替换为当前地图实例的 HTTP 端口或 PID（通过 `editor-instances list` 查询）。

检查全图可攀爬节点的 `IsStaticOptimization` 状态（预期 `climbTrueIsoTrue = 0`、`climbTrueIsoFalse = 20`）：

```powershell
$cli = "$env:USERPROFILE\.eggitor\cli\editor-cli.exe"
& $cli --editor-instance 19859 exec --platform editor --json "local w = editor:GetService('World'); local climbTrueIsoTrue, climbTrueIsoFalse = 0, 0; local function walk(n) for _,c in ipairs(n:GetChildren()) do local okC,cl=pcall(function() return c.Climbable end); local okS,iso=pcall(function() return c.IsStaticOptimization end); if okC and cl==true then if okS and iso==true then climbTrueIsoTrue = climbTrueIsoTrue + 1 else climbTrueIsoFalse = climbTrueIsoFalse + 1 end end; walk(c) end end; walk(w); return {climbTrueIsoTrue=climbTrueIsoTrue, climbTrueIsoFalse=climbTrueIsoFalse}"
```

同步仓库 Lua 代码到编辑器宿主与地图：

```powershell
lua tools/cli.lua deploy
lua tools/cli.lua deploy --apply
```

运行攀爬门控与物理相关单元测试：

```powershell
lua tools/cli.lua test fast -- tests/unit/blade100/climb_gate_and_vertical_physics_test.lua tests/unit/blade100/se_host_wiring_test.lua
```
