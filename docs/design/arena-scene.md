# 百人转刀大比拼场景参考

本文档记录《百人转刀大比拼》当前编辑器场景树结构、空间分区与物理视觉契约。数值拓扑与碰撞查询以 [spatial_topology.lua](../../common/kernel/spatial_topology.lua) 为单一真源，战场地形术语以 [GLOSSARY.md](../../GLOSSARY.md) 为准。

## 1. 尺寸与标高

| 参数 | 数值 | 说明 |
| --- | --- | --- |
| 战场边界 | 200 m × 200 m | `ARENA_HALF_EXTENT = 100.0`，四向空气墙围合 |
| 安全边界 | 188 m × 188 m | `SAFE_HALF_EXTENT = 94.0`，外环发育带半径 76 m 至 94 m |
| 十字主干道 | 宽 18 m | 内缘 26 m，外缘 94 m，贯穿四向主地面 |
| 主地面标高 | `L0_Y = 0.0` | 默认战斗层 |
| 一层高台标高 | `L1_Y = 3.6` | 中央环廊与四个卫星高台台面，板厚 0.4 m，净空 3.2 m |
| 二层高台标高 | `L2_Y = 7.2` | 中央王座台面 |
| 攀爬分段高度 | 1.8 m | 单段攀爬墙高度，两段登顶一层或二层高台 |
| 断隙宽度 | 4.5 m / 8.0 m | 窄断隙靠跳跃滚动飞跃，宽断隙（7.5 m 至 8.5 m）需传送符横跨 |

## 2. 场景树结构

当前地图实例 `百人转刀大比拼` 的 `World` 顶层包含 4 个节点，无重名节点，无空文件夹。`ReplicatedStorage`、`ReplicatedFirst`、`Lighting`、`SoundService` 和 `EUIService` 下均无残留节点。

```text
World
├── __GlobalTriggerSystem__          (GlobalVar, FunctionLib)
├── 出生点
├── Arena_Physics                    (物理碰撞层, 7 个分区 Folder, 102 个节点, 95 个实体)
│   ├── Floor_Support                (1)   主地面承重底板
│   ├── AirWalls                     (4)   四向边界空气墙
│   ├── Central_Main_Quad            (45)  中央主区一层环廊、二层王座、宽坡、攀爬墙与护栏
│   ├── Satellite_NE_ClimbWalls      (16)  东北实心高台、南侧宽坡与东西双侧攀爬墙
│   ├── Satellite_NW_Interchange     (10)  西北十字立交高台与东侧宽坡
│   ├── Satellite_SE_PillarMaze      (10)  东南柱阵迷宫高台、地面柱阵与西侧宽坡
│   └── Satellite_SW_SuspendedIslands (9)  西南 5 座悬空浮岛高台与东侧宽坡
└── Arena_Visual                     (视觉表现层, 6 个功能域 Folder, 551 个节点, 525 个实体)
    ├── 01_Ground                    (136) Base_Tiles, Center_Anchor_Ring, Grid_20m, Safe_Transition_94m, Cross_Arms
    ├── 02_Perimeter                 (96)  Perimeter_Plinth, Perimeter_Rails, Perimeter_Pillars, Corner_Towers
    ├── 03_Central                   (110) 中央主区建筑与结构装饰
    ├── 04_Satellites                (112) NE (36), NW (28), SE (22), SW (22)
    ├── 05_Landmarks                 (69)  Perimeter_Landmarks (46), Spire_Landmarks (10), Halo_Details (10)
    └── 06_RunnerVision              (22)  跳落口与断隙传送视觉引导标识
```

## 3. 空间分区与立体通道

| 区域 | 坐标中心 | 高台结构 | 上行通道 | 下行与跨台 |
| --- | --- | --- | --- | --- |
| 中央主区 | `(0, 0)` | 一层环廊与二层王座 | 东西双宽坡登一层，南北双侧攀爬墙登一层与二层 | 8 处跳落口，二层西侧传送断隙 |
| 东北卫星高台 | `(54, -54)` | 实心高台，底层 4 根落地柱与中心核柱 | 南侧宽坡，东西双侧攀爬墙 | 2 处跳落口 |
| 西北卫星高台 | `(-54, -54)` | 十字立交高台 | 东侧宽坡 | 2 处跳落口 |
| 东南卫星高台 | `(54, 54)` | 柱阵迷宫高台，底层 4 根落地柱 | 西侧宽坡 | 2 处跳落口 |
| 西南卫星高台 | `(-54, 54)` | 5 座独立悬空浮岛高台 | 东侧宽坡 | 2 处跳落口，岛间窄断隙与宽断隙 |

6 处一层宽坡坡脚入口固定定义在 `SpatialTopology.RAMP_ENTRIES`，覆盖中央东西与四座卫星高台。上下层存在高度隔断，不同高度层的刀阵互不命中。

## 4. 物理、视觉与代码契约

1. **物理与渲染严格隔离。** `Arena_Physics` 内所有节点均不可见（`Visible = false`），仅承载碰撞、承重与攀爬属性。`Arena_Visual` 内所有节点均关闭碰撞与攀爬（`CanCollide = false`、`Climbable = false`）。
2. **高空地标柱为纯装饰。** `Arena_Visual/05_Landmarks/Spire_Landmarks` 与 `Halo_Details`（`y = 7.32` 至 `17.2`）共 20 个悬空柱、王冠与光环节点均无碰撞且无代码引用，可独立调整或删除。落地有碰撞的柱体仅存在于 `Arena_Physics` 的 `y = 0` 层。
3. **静态节点解耦命名。** 运行时代码不按名称查找静态场景节点，只按名查找动态容器与冰块节点（`BOT_CONTAINER_NAME`、`GM_DUMMY_CONTAINER_NAME`、`IceBlock_*`）。重构静态目录时，保持物理实体的世界坐标、尺寸、碰撞与可攀爬属性不变即可保证玩法等价。
4. **改地形必同步拓扑。** 修改 `Arena_Physics` 中任何高台承重面、宽坡、攀爬墙或柱体几何后，必须同步更新 [spatial_topology.lua](../../common/kernel/spatial_topology.lua) 并运行测试。
5. **攀爬墙禁止静态优化。** `Arena_Physics` 中所有 `Climbable = true` 的攀爬墙节点必须保持 `IsStaticOptimization = false`，否则运行时攀爬交互失效。详细配置与排查命令见 [climbing-system.md](climbing-system.md)。

## 5. 校验命令

```powershell
# 1. 仓库快速测试与机械契约检查
lua tools/cli.lua test fast

# 2. 编辑器实例与试玩日志检查（将 25400 替换为当前实例 PID）
& "$env:USERPROFILE\.eggitor\cli\editor-cli.exe" --editor-instance 25400 status --json
& "$env:USERPROFILE\.eggitor\cli\editor-cli.exe" log trace --text
```
