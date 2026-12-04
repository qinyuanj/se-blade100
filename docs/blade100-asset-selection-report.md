# 《百人转刀大比拼》动态资产盘点、实机原型验证与选型报告

> **目标地图**：`百人转刀大比拼`（`map_id: 6b121cf950507697a8f053a5`，`editor_mode: se`，实例 `--editor-instance 19859` / PID `28760`）  
> **验证范围**：`server/blade100/`、`client/blade100/`、`common/blade100/`、`data/OfficialAsset.lua`、`data/CustomAsset.lua`、`data/UINodes.lua` 及编辑器实机运行时/编辑态验证  
> **合规声明**：本报告仅基于只读源码审计与临时探针验证（验证结束后已全量删除临时节点并还原场景），**未修改任何正式玩法代码、配置或资产表**。

---

## 1. 执行摘要与核心结论速览

本轮在真实编辑器（`--editor-instance 19859`）下对《百人转刀大比拼》全部运行时动态渲染体、`Blade100_FX` 15 类战斗事件、HUD 21 处图标槽位完成了多源召回、几何/材质/染色/透明实测、客户端对象池跨帧压测与百人同屏 60m 峰值性能检验，核心结论如下：

### 1.1 R3 纯技术实测核心发现（唯一工程定型）
1. **引擎级材质契约（`SkinId` 强制要求）**：实机证实当 `RenderUnit` 仅赋值 `RenderMeshId` 而不应用默认皮肤 `SkinId`（`official://skin/<id>_0` 或 `SetRenderMeshWithDefaultSkin`）时，`official://mesh/20201038`、`official://mesh/90001` 退化为纯粉占位材质，`official://mesh/5000001` 锁定米白，现状 `official://mesh/54319`（`白色三角光锥`）四档颜色混为一团无法区分。**所有需 `ModelColor1/2` 染色的动态单位必须绑定默认 `SkinId`**。
2. **`Blade`（旋转刀阵）唯一技术定型**：**`official://mesh/57363`（`哥特长剑`）+ `official://skin/57363_0`** 是两派 7 候选中**唯一**同时满足 `3.0m / 7.0m` 碰撞线段严丝合缝对齐与 `Lv1~Lv10` 四档高饱和无偏色纯染的资产。精确变换为 **`CFrame.LookAlong(root, dir, Vector3.New(0, 1, 0)) * CFrame.FromEulerAnglesXYZ(math.pi / 2, 0, math.pi / 2)`**，精确缩放为 **`Scale = Vector3.New(0.35, len / 7.0, 0.25 * spec.thicknessScale)`**（将四档宽度系数 `1.00/1.15/1.30/1.50` 映射至俯视水平宽轴 `+Z`，`Lv1` 8 刀环绕 `rIn=0.6m` 零互穿）。现状 `official://mesh/54319` 存在中点枢轴+透明尾段导致的实际有效视觉长度缩水及四档色弱问题；`official://mesh/400702`、`official://mesh/58545`、`official://mesh/40611` 均无视 `ModelColor1` 染色而被淘汰；`official://mesh/54102`/`official://mesh/54121` 为弧形刀气非直线结构被淘汰。
3. **`SoulOrb`（灵魂强化球）基础球唯一技术定型**：还原 `--Duplicated Names!` 三个同名`球体`后，确定 **`official://mesh/90001` + `official://skin/90001_0`**（`Scale=(0.80,0.80,0.80)`，`offsetY=0`）为唯一合格基础球；淘汰过曝纯白无染色的 `official://mesh/55016`/`official://mesh/55015` 及偏青气泡 `official://mesh/54559`。`official://mesh/58885`（`球形水晶石`）合格，保留作 R4“晶珠轮廓”审美备选。
4. **`HeldItem` 对象池唯一架构推荐（实验 3）与位置重校**：
   - 试玩期 20 单位每 6 帧轮换实测表明：**A1（单池直改 `RenderMeshId`）**导致 `SkinId` 留空退化/残留旧皮肤（`4.30 ms`）；**A2（单池调 `SetRenderMeshWithDefaultSkin`）**虽第 0 帧即同步切换无闪烁，但 20 单位同步切皮肤均值 **`15.15 ms`**、峰值高达 **`26.00 ms`**（直接击穿 `16.67 ms` 帧预算）；**B（按 4 种道具分 4 个独立对象池，预绑定默认皮肤，切换仅改 `ModelVisible` 与 `PivotTo`）**均值 **`0.70 ms`**、峰值 **`1.00 ms`**（快 **21.6×**），**零闪烁、零延迟、零残留** -> **唯一工程推荐**。
   - 头顶比例复核重校：`official://mesh/50729`（`虚无传送门`）须收束至 **`Scale = (0.10, 0.10, 0.10)`**、**`offsetY = +2.65m`**（距草帽顶留 `0.40m` 空隙零穿帽）；`official://mesh/400833`（`震荡手雷`）在 `Scale = (0.65, 0.65, 0.65)`、`offsetY = +2.55m` 时须补 **`dx = +0.13m`（通用 `+0.20 * scale`）**、`dz = 0` 居中补偿。
5. **百人同屏 60m 峰值压测结论（实验 4）**：同屏 `318` 个活跃动态单位（`30` 组玩家 `240` 把 `official://mesh/57363` 以 `270°/s` 旋转 + `30` 个 `IceBlock` 含 `8` 个常驻 `ForceLoop` `official://effect/432` + `15` 个 `SoulOrb` + `25` 个 `HeldItem`）：
   - 复刻现状每帧无条件写入 `Scale`/`ModelColor1` 时：均值 `17.493 ms`（`57.2 FPS`），`P99 = 55.590 ms`、`max = 76.470 ms`；
   - **优化为脏检查（仅 `Scale`/`ModelColor1` 变化时写入，每帧仅 `PivotTo`）后**：均值 **`16.875 ms`（`59.3 FPS` vs 空闲基线 `59.5 FPS`）**，**`P99` 骤降 66.4% 至 `18.689 ms`**，Lua 回调均值仅 `2.020 ms`（单帧 `max = 42.717 ms` 源于试玩期单次 GC/引擎尖峰，`lua_peak = 30.000 ms`）。
   - 建议并发池上限：`blade_clash` 特效池 `≤ 16` / 音效池 `≤ 4`；`ice_hit` 特效池 `≤ 12` / 音效池 `≤ 3`。所有瞬时 `EffectUnit` 默认 `Duration=-1.0` 不会自动销毁，**必须显式设置 `Duration=0.7~1.0` 或走池化 `:Restart()`**。
6. **FX/SFX/HUD 实机筛选与淘汰**：
   - 全量 `41` 个 `official://audio/...` 零报错加载，检出 **`official://audio/14856`、`official://audio/5098`、`official://audio/7531`、`official://audio/7532` 仅 `0.017s` 一帧即止（强制淘汰）**，以及 `12151`/`5110`/`10718`/`10777` 超长尾音（`> 2.5s`）；
   - 全量 `51` 个 `official://effect/...` 零报错加载，实拍淘汰 **`official://effect/2125`（`光晕雷电`）`>8m` 刺眼遮挡**、`official://effect/2200` / `official://effect/2206`（`>8m` 超标循环粒子），并实证 `official://effect/4368`/`official://effect/3103` `>12m` 屏幕泛光遮蔽风险及 `official://effect/3290` `~1.5s` 短球壳特性；
   - 全量 `66` 个 HUD `official://image/...` 实拍淘汰 **`official://image/21701`（`黑底碎闪电`）不透明黑底**、**`official://image/20306` 空白失效**、**`official://image/15313` 扳手错配**、**`official://image/21749` 无向星芒**，完成 `LeaderArrow` 原生指向角校准。

### 1.2 R4 待用户拍板方案（5 项产品与审美决策）
1. **`Blade` 刀阵风格**：推荐定型 `official://mesh/57363`（`哥特长剑`）vs 保留补全 `SkinId` 后的 `official://mesh/54319`（`白色三角光锥`）。
2. **`IceBlock` 造型路线**：**方案 A 方正冰雕派**（普通 `official://mesh/250152` `Scale=1.2` + 稀有 `official://mesh/250152` `Scale=1.4`）vs **方案 B 晶石棱柱派**（普通 `official://mesh/250152`/`5000001` + 稀有 `official://mesh/59302` 或 `official://mesh/58884`）。
3. **`SoulOrb` 造型路线**：**`official://mesh/90001`（纯正金黄圆球）** vs **`official://mesh/58885`（半透切面球形水晶石）**。
4. **`HeldItem` 四件套风格路线**：**方案 A 高对比具象组合**（`official://mesh/40246` + `official://mesh/400833` + `official://mesh/50729` + `official://mesh/55887`）vs **方案 B 高饱和抽象符号组合**（`official://mesh/8000167` + `official://mesh/400794` + `official://mesh/50729` + `official://mesh/57969`）。
5. **`Blade100_FX` 华丽度与本期 P0/P1 范围**：**克制竞技风** vs **高饱和炫酷风**，以及 **P0 核心手感 vs P1 氛围全量** 分期范围确认。

---

## 2. R1：运行时动态资产 Manifest 与竞技场真实基准

### 2.1 3D 动态渲染体与常驻状态 Manifest（全量代码审计）

| 槽位 ID | 代码位置（文件:行号） | 当前占位方式 | 生成端与对象池结构 | 60m 视距并发量级 | 代码依赖的材质 / 变换契约 | 类型契约 |
|---|---|---|---|---|---|---|
| **`IceBlock_Normal`**（普通冰封 80%） | `server/blade100/se_host.lua:314-351`<br>`common/blade100/config.lua:66-85,308-316`<br>`common/blade100/protocol.lua:157-172` | Server `World:CreateUnit("RenderUnit")`，未设 `RenderMeshId`（引擎默认占位块） | Server 直创 + 销毁（`trackedIceUnits[id]`）；Client `icePool` 未接线 | 全图 `clamp(55+1.6P, 70, 220)`（100 人 ≈ `215` 个）；60m 均值 `15`，团战峰值 `25~35`（普通占 80% ≈ `12~28`） | 碰撞半径 `1.2m`（直径 `2.4m`），`y=2.0`；`ModelColor1=rgb(130,215,255)`、`ModelColor2=rgb(200,240,255)`；**`ModelAlpha = 0.55 + 0.45*(hp/maxHp)` 必须支持实时半透渐变** | `mesh` |
| **`IceBlock_Rare`**（稀有冰封 20%） | `server/blade100/se_host.lua:314-343`<br>`common/blade100/config.lua:299,317-324` | Server `RenderUnit` 无 `RenderMeshId` + 挂接 `EffectUnit`（`official://effect/432`, `ForceLoop=true, IsMute=true`） | Server 直创 + 销毁（随父 `Destroy()` 销毁） | 60m 均值 `3~4` 个，峰值 `6~10` 个（含常驻 `ForceLoop` 粒子） | 直径 `2.4m` 碰撞圆；`ModelColor1=rgb(255,205,70)`、`ModelColor2=rgb(195,90,255)`，`CastShadow=true`，`ModelAlpha=0.65+0.35*(hp/maxHp)`；外挂特效需轻量非遮挡（半径 `≤3m`） | `mesh` + `effect` |
| **`SoulOrb`**（灵魂强化球） | `server/blade100/se_host.lua:353-385`<br>`server/blade100/runtime.lua:842-867`<br>`common/blade100/config.lua:52-55,327-334` | Server `RenderUnit` 无 `RenderMeshId`，`Scale=1.6`，`ModelAlpha=0.95` | Server 直创 + 销毁（存活 `30.0s` 或拾取销毁） | 60m 并发 `5~20` 个（混战峰值 `~25` 个） | 拾取半径 `1.2m`（直径 `2.4m`），`y=victim.y`（`2.0`）；`ModelColor1=rgb(255,215,90)`、`ModelColor2=rgb(175,90,255)`、`ModelAlpha=0.95`、`CastShadow=true` | `mesh` |
| **`HeldItem_Snowball`**（冰雪球） | `common/blade100/config.lua:99-104,383-390`<br>`common/blade100/protocol.lua:188-202`<br>`client/blade100/blade_renderer.lua:48-49,91-107`<br>`client/blade100/init.lua:311-329` | Client `RenderUnit`，未设 `RenderMeshId`，仅靠 `ModelColor1=rgb(135,225,255)` | Client 单池 `self.heldPool` + `self.activeHeld[uid]` | 60m 同屏 `25~40` 玩家，约 `18~28` 个（4 类之和） | `y + HELD_ITEM_OFFSET_Y`（原 `2.2m`，实测需按枢轴校准 `2.20~2.65m` 防穿草帽），`ModelColor1=rgb(135,225,255)`，`glow=true` 待消费 | `mesh` |
| **`HeldItem_Flashbang`**（震撼弹） | 同上（`config.lua:101,387`） | 同上，未设 `RenderMeshId` | 同上 | 同上 | 头顶挂点，`ModelColor1=rgb(255,220,70)`（明黄），`glow=true`；暗蓝底需高对比剪影与偏心校准 | `mesh` |
| **`HeldItem_Teleport`**（传送符） | 同上（`config.lua:102,388`） | 同上，未设 `RenderMeshId` | 同上 | 同上 | 头顶挂点，`ModelColor1=rgb(185,100,255)`（亮紫），`glow=true`；避免与暗蓝底混色及穿帽 | `mesh` |
| **`HeldItem_Potion`**（恢复药） | 同上（`config.lua:103,389`） | 同上，未设 `RenderMeshId` | 同上 | 同上 | 头顶挂点，`ModelColor1=rgb(90,235,130)`（翠绿），`glow=false` | `mesh` |
| **`Blade`**（旋转刀阵） | `common/blade100/config.lua:293-306`<br>`common/blade100/geometry.lua:78-102`<br>`common/blade100/protocol.lua:95-154`<br>`client/blade100/init.lua:280-309` | 已绑定 `official://mesh/54319`（`白色三角光锥`），**未设 `SkinId`**，未校准枢轴透明尾段 | Client 单池 `self.pool` + `self.active[uid.."#"..slot]` | **高频核心**：25~40 人 × 8 刀 = **`200~320` 把同屏**，每帧 `PivotTo` | XZ 平面 `[rIn=0.6, rOut=0.6+length]`（`length ∈ [3.0,7.0]`, `y+1.0m`）；`CFrame.LookAlong` 朝外；**必须无偏色强响应 `Lv1~10` 四档 `ModelColor1`**（白蓝 `220,235,255` / 亮蓝 `70,180,255` / 亮紫 `190,90,255` / 炽红 `255,80,80`）与粗细倍率 `spec.thicknessScale`（`1.0/1.15/1.30/1.50`） | `mesh` |
| **`Fresnel_Status`**（状态边缘光） | `common/blade100/config.lua:337-380`<br>`client/blade100/init.lua:331-343` | 引擎内置 `EggyUnit:EnableFresnelEffect` | `self.fresnelModes[uid]` 脏缓存 | 同屏 `25~40` 人 | 优先级 `shield`(金) > `leader`(红) > `stun`(黄) > `slow`(冰蓝) > `none`；**缺陷：榜首/无敌覆盖眩晕/减速，需头顶 `effect` 补位** | 内置 + `effect` |

### 2.2 `Blade100_FX` 事件（15 种）与 HUD EUI（4 面板 21 图标槽位）Manifest
- **15 类 `Blade100_FX` 事件**（`server/blade100/runtime.lua`、`common/blade100/combat.lua`、`server/blade100/economy.lua` 发射；`client/blade100/hud_controller.lua` 消费）：当前 `client/blade100/init.lua` 仅接通 `show_tips`/UI 飘字横幅，**3D 特效与音效全部为空**。其中 `blade_clash`（60m `30~80 次/s`）、`ice_hit`（`10~30 次/s`）为最高频核心风险点；`ice_break`、`blade_break`、`player_hit`（`2~15 次/s`）为中高频反馈；`player_kill`（含 `isDoubleKill`）、`soul_orb_spawn/pickup`、`blade_reforge`、`held_item_used`（`Snowball`/`Flashbang`/`Teleport`/`Potion` 4 子类）、`control_applied`（`stun` 3s / `slow` 10s）、`player_respawn`、`leader_bounty`、`perm_item_purchased`、`keep_respawn_restored` 为中低频事件。
- **4 套 HUD/EUI 面板（21 处图标槽位）**：`Blade100_HudPanel`（道具图标 ×4 + 释放底框 + 属性图标 ×6 + 状态图标 ×3 + 榜首徽章）、`Blade100_LeaderArrow`（榜首追踪旋转箭头）、`Blade100_RespawnPanel`（6 项永久属性 + 减复活道具 + 金豆 + 乐园币）、`Blade100_LeaderboardPanel`（击杀榜 + 复活榜徽标）。

### 2.3 竞技场真实场景基准与截图链路说明
- **场景配色与主光照**（`editor-cli --editor-instance 19859` 编辑态只读实测）：
  - 地板（`Arena_Floor_Visual`）：16 块 `100×0.5×100` `official://mesh/20201038`（`official://skin/20201038_0`）组成 4×4 深靛蓝棋盘（深块 `rgb(29,38,56)` `#1D2638`、浅块 `rgb(37,48,71)` `#253047`），辅以 `rgb(54,74,104)` 40m 网格与 `±185m` 过渡警示带；四方地标分别为北极光方尖碑（青）、南黄金拱门（金）、东紫晶塔（紫）、西绯红堡垒（红）。
  - 光照（`Lighting`）：天空 `SkyBackground = 189`（`北极之光`），环境光 `AmbientColor = Color3(82,96,136)`（冷调蓝紫，强度 `0.9`），主光源 `Color3(255,248,244)`（暖白，强度 `2.2`、`Orientation=(50,-30,0)`、`FilmicTonemapEnabled=false`）。
- **相机与草帽蛋仔尺度基准**：
  - 地图默认视角：`FOV = 55.0°`, `Pitch = 23°`, `camera_distance = 23.0m`（高俯斜视角）。
  - **`EggyUnit`（`EditEgg`）实际尺标**：碰撞半径 `0.6m`（直径 `1.2m`），**因实际蛋仔角色戴有草帽，头顶帽檐高度达 `1.75~1.80m`**。因此刀阵旋转平面 `y + 1.0m` 穿过腰部，而原 `HELD_ITEM_OFFSET_Y = 2.20m` 若挂中枢轴或大直径道具会擦碰帽顶，**必须按枢轴与直径分档抬高至 `2.20~2.65m`**。
- **图底分离强制规范**：深靛蓝地面（`#1D2638~#253047`）叠加冷紫环境光下，动态单位**严禁使用深蓝、暗灰、纯黑或低亮度贴图**；必须采用高明度/高饱和配色配合明确几何剪影。
- **`screenshot game` 实测链路透明说明**：在当前非交互自动化桌面会话中（`Get-Process -Id 28760` `MainWindowHandle=0`），`$CLI --editor-instance 19859 screenshot game` 在编辑态触发 `FRAME_NEAR_BLACK`（`4,047 bytes`）、在试玩态与 EUI 编辑态触发 `FRAME_NEAR_WHITE`（`6,289 bytes`），均因后台未合成窗口交换链而失败。本验证全程采用引擎原生 **`World:CaptureScreenshot()`** 采集真实视口渲染帧（`1345×1009`、`306KB~1.22MB`，右上角带编辑态方位方块属编辑态原生标记），所有无效黑/白屏捕获已清理，全部交付截图均经 `read_file` 人工观片核验清晰有效。

![竞技场真实光照与草帽蛋仔基准](assets/blade100-selection/baseline_arena_edit.png)

---

## 3. R2：多源候选召回与严格类型契约

### 3.1 四源召回盘点与重名还原
1. **`data/OfficialAsset.lua`（全量解析 + 还原 `--Duplicated Names!` 同名注释行）**：
   - `effect` (`official://effect/...`)：有效 `885` 条 + 还原同名 `20` 条；
   - `icon` (`official://image/...`)：有效 `3,309` 条 + 还原同名 `384` 条；
   - `model` (`official://mesh/...`)：有效 `2,948` 条 + 还原同名 `122` 条；
   - `motion` (`official://animation/...`)：有效 `408` 条；
   - `sound` (`official://audio/...`)：有效 `965` 条 + 还原同名 `15` 条。
   - **重名还原关键收获**：从 `--Duplicated Names!` 注释行召回 **`球体` 三版本（`official://mesh/90001` / `55016` / `55015`）**、**`多重光束-现身`（`official://effect/2131` / `2629`）**、**`黄色光柱`（`official://effect/1033` / `169`）**、**`飞刀旋转`（`official://audio/14850` / `14856`）**、**`卡通命中`（`official://audio/14829` / `14853` / `14858`）**、**`达成目标`（`official://audio/12151` / `14836`）**、**`雪球`（`official://image/14164` / `14058`）**、**`治疗`（`official://image/12040`）**、**`箭头`（`official://image/20318`）**、**`飞剑`（`official://image/14135`）**、**`万剑归宗`（`official://image/14142`）**、**`心`（`official://image/20302` / `11062`）**、**`无敌`（`official://image/14177` / `14089`）**、**`护盾`（`official://image/14972`）**、**`晕`（`official://image/10064` / `10065`）**、**`极速冷却`（`official://image/15829`）**、**`皇冠`（`official://image/11000` / `11061`）**、**`奖杯`（`official://image/15776` / `11005`）** 等同名多版本候选。
2. **`data/CustomAsset.lua`（全量核查）**：包含还原 `--Duplicated Names!` 后，`model` 仅含 `ferry_boat`、`ferry_cart`、`fish_001 ~ fish_056`，`icon` 仅为鱼类图鉴贴图（继承自钓鱼项目模板），与《百人转刀大比拼》玩法题材及几何契约完全无关，**全量淘汰不选用**。
3. **编辑态 `AssetService` / `PrefabService`**：遍历 `GetAssetEidsByType` 查明 `RenderUnit` 预设 `832` 个、`WorldUnit` 预设 `6,861` 个、`EffectUnit` 预设 `845` 个、`SoundUnit` 预设 `2` 个，反查出未在 `OfficialAsset.lua` 按常规名收录的 8 个核心 `WorldUnit` 预设网格（`official://mesh/400702`, `58545`, `40611`, `40282`, `40246`, `40247`, `400833`, `90101`）。**Stage 2 实机验证 8/8 全部支持直接赋值给 `RenderUnit.RenderMeshId` 且与预设 `Size` 100% 一致**。
4. **`$CLI docs search --docset asset`**：预先核查 `official://mesh/57661`、`59302`、`57363`、`400797`、`7000253`、`57969` 及 `official://effect/1973` 等候选的包围盒半长、中心点偏移与视觉语义。

> **严格类型契约**：全案严格执行 **`mesh` / `effect` / `image` / `sound` 四类零混用**。以下 §3.2–§3.4 为经多源召回并完成实机筛选的全量候选清单（含来源与 `[DUP]` 标注）。

### 3.2 3D 模型槽位多源召回清单（`mesh` 与常驻 `effect`）

| 槽位 ID | 候选名称与完整 URI（关联 Preset） | 类型 | 来源（含 `[DUP]` 还原） | Stage 2 实机筛选结果 |
|---|---|---|---|---|
| **`IceBlock_Normal`**（4 选） | 1. `ugc_方块2.0` (`official://mesh/20201038`)<br>2. `炸弹人_冰块` (`official://mesh/250152`, `official://preset/100741`)<br>3. `浅蓝块状冰晶` (`official://mesh/54066`)<br>4. `基础方块` (`official://mesh/5000001`) | `mesh` | `Official` + `AssetService` | **入选：`250152`（首选）**、`5000001`（极简备选）；**淘汰：`20201038`（`ModelAlpha`失效）、`54066`（散碎小石砾）** |
| **`IceBlock_Rare`**（4 选 + 对照） | 1. `双旦冰雪节_冰晶菱形石1` (`official://mesh/57661`, `official://preset/103154`)<br>2. `ugc_钻石体` (`official://mesh/59302`, `official://preset/105238`)<br>3. `浅蓝块状冰晶` (`official://mesh/54066`)<br>4. `尖棱柱水晶石` (`official://mesh/58884`, `official://preset/104857`)<br>*(对照)* `炸弹人_冰块`大号 (`official://mesh/250152`) | `mesh` | `Official` + `AssetService` + `Docs` | **入选：`250152`（方正派）、`59302` / `58884`（晶石派）**；**淘汰：`57661`（自发光盖色与半透）、`54066`** |
| **`IceBlock_Rare_LoopFX`**（4 选） | 1. `金光点点` (`official://effect/432`)<br>2. `发光斜星` (`official://effect/2200`)<br>3. `星光闪闪` (`official://effect/2206`)<br>4. `寒冰环绕` (`official://effect/2989`) | `effect` | `Official` / `Config` | **入选：`432`（克制推荐）**、`2989`（备选）；**淘汰：`2200` / `2206`（`>8m` 视野遮挡）** |
| **`SoulOrb`**（4 选 + 候补） | 1. `球体` 版本 A (`official://mesh/90001`) **[DUP]**<br>2. `球体` 版本 B (`official://mesh/55016`) **[DUP]** *(候补 `official://mesh/55015` [DUP])*<br>3. `白色发光球体` (`official://mesh/54559`)<br>4. `球形水晶石` (`official://mesh/58885`, `official://preset/104858`) | `mesh` | `Official-Duplicated` + `Official` + `AssetService` | **入选：`90001`（唯一基础球）**、`58885`（晶珠派备选）；**淘汰：`55016`/`55015`（过曝白）、`54559`（青蓝气泡无染色）** |
| **`Blade_Energy`**（3 选） | 1. `白色三角光锥` (`official://mesh/54319`)<br>2. `白色平面刀片` (`official://mesh/54102`)<br>3. `白色细光刃` (`official://mesh/54121`) | `mesh` | `Official` / `Config` | **降级：`54319`**（需补 `SkinId` 且四档淡泛色）；**淘汰：`54102`/`54121`（弧形刀气非直线）** |
| **`Blade_ColdWeapon`**（4 选） | 1. `哥特长剑` (`official://mesh/57363`, `official://preset/102723`)<br>2. `武器剑` (`official://mesh/400702`, `official://preset/100525`)<br>3. `骑士团圣剑` (`official://mesh/58545`, `official://preset/104445`)<br>4. `魔法飞剑` (`official://mesh/40611`, `official://preset/101750`) | `mesh` | `Official` + `AssetService (WorldUnit Preset)` + `Docs` | **唯一推荐：`57363`**；**淘汰：`400702`/`58545`/`40611`（不响应四档 `ModelColor1`）** |
| **`HeldItem_Snowball`**（4 选） | 1. `雪球`(标准) (`official://mesh/40282`, `official://preset/1401090`)<br>2. `雪球`(圆球) (`official://mesh/400797`, `official://preset/102177`)<br>3. `冰冻弹` (`official://mesh/40246`, `official://preset/1401060`)<br>4. `八角雪花` (`official://mesh/8000167`, `official://preset/200138`) | `mesh` | `AssetService (WorldUnit Preset)` + `Official` + `Docs` | **4 项均合格**：优选 **`40246`**（具象）与 **`8000167`**（符号 `45°`） |
| **`HeldItem_Flashbang`**（4 选） | 1. `电击弹` (`official://mesh/40247`, `official://preset/1401070`)<br>2. `震荡手雷` (`official://mesh/400833`, `official://preset/102606`)<br>3. `雷电` (`official://mesh/400794`, `official://preset/102116`)<br>4. `爆炸炸弹` (`official://mesh/90101`, `official://preset/1401050`) | `mesh` | `AssetService (WorldUnit Preset)` + `Official` | **优选：`400833`**（具象，需 `dx=+0.13m`）与 **`400794`**（符号）；**淘汰：`40247`（固有粉紫撞色）**；`90101` 偏橙红 |
| **`HeldItem_Teleport`**（4 选） | 1. `传送球` (`official://mesh/40317`, `official://preset/1401170`)<br>2. `虚无传送门` (`official://mesh/50729`, `official://preset/200333`)<br>3. `白色双向箭头光符` (`official://mesh/54625`)<br>4. `符文环` (`official://mesh/58859`, `official://preset/200569`) | `mesh` | `Official` + `AssetService` | **唯一高可读优选：`50729`**（校准 `0.10`, `y+2.65`）；**淘汰：`40317`（暗橙小环）、`54625`（极细隐形）**；`58859` 过细 |
| **`HeldItem_Potion`**（4 选） | 1. `魔药瓶` (`official://mesh/50338`)<br>2. `神奇药水瓶` (`official://mesh/7000253`, `official://preset/1204155`)<br>3. `UGC_生命球` (`official://mesh/57969`, `official://preset/103637`)<br>4. `玻璃瓶` (`official://mesh/55887`, `official://preset/100467`) | `mesh` | `Official` + `AssetService` + `Docs` | **优选：`55887`**（具象）与 **`57969`**（符号）；`50338` 绿染偏弱；**淘汰：`7000253`（无视绿染呈淡蓝紫）** |

### 3.3 `Blade100_FX` 特效（17 子槽位）与音效（18 子槽位）全量召回与实机核验表

#### 3.3.1 特效候选清单（严格契约：`effect`，17 个事件/状态子槽位共 51 候选）

| 事件 / 状态子槽位 | 候选名称与完整 URI（来源含 `[DUP]`） | 实验 6 实机加载与核验结论 |
|---|---|---|
| `ice_hit` | 1. `冰锥击中` (`official://effect/2657`)<br>2. `冰雪-击中` (`official://effect/3095`)<br>3. `冰雪击中` (`official://effect/5879`) | 3/3 零报错加载；`2657` 最轻量（克制首选），`3095` 蓝冰爆点紧凑（炫酷备选） |
| `ice_break` | 1. `爆炸-冰` (`official://effect/320`)<br>2. `木板破碎` (`official://effect/277`)<br>3. `水滴破碎` (`official://effect/2354`) | 3/3 零报错加载；推荐 `320`（克制） / `2354`（炫酷） |
| `blade_clash` | 1. `刀光-快击` (`official://effect/2276`)<br>2. `火花碎屑` (`official://effect/2614`)<br>3. `扫射-火花` (`official://effect/2229`) | 3/3 零报错加载；`2276` 短刃火花（克制首选），`2614` 备选（池上限 `≤16`） |
| `blade_break` | 1. `寒冰刀光1` (`official://effect/2311`)<br>2. `飞剑命中` (`official://effect/2456`)<br>3. `蓝火碎屑` (`official://effect/2237`) | 3/3 零报错加载；推荐 `2311`（克制） / `2237`（炫酷） |
| `soul_orb_spawn` | 1. `光块-现身1` (`official://effect/2632`)<br>2. `方块光束-现身2` (`official://effect/2628`)<br>3. `多重光束-现身` (`official://effect/2131` **[DUP]**)<br>4. `多重光束-现身` 变体 (`official://effect/2629` **[DUP]**) | 4/4 零报错加载；推荐 `2632`（轻量不抢主视觉）；`2131` 适于炫酷风或重铸 |
| `player_hit` | 1. `光晕-击中` (`official://effect/2336`)<br>2. `命中金光` (`official://effect/5470`)<br>3. `击中-光束` (`official://effect/2223`) | 3/3 零报错加载；推荐 `2336` |
| `player_kill` | 1. `碎片-阵亡` (`official://effect/2032`)<br>2. `四破超神` (`official://effect/2891`)<br>3. `双重击破` (`official://effect/2073`) | 3/3 零报错加载；常规 `2032`，`isDoubleKill` 可切 `2073` |
| `soul_orb_pickup` | 1. `水滴现身` (`official://effect/2507`)<br>2. `星点烟雾-现身` (`official://effect/2495`)<br>3. `玄光缠绕-现身` (`official://effect/2477`) | 3/3 零报错加载；推荐 `2507` |
| `blade_reforge` | 1. `光芒万丈` (`official://effect/4368`)<br>2. `光柱-消失` (`official://effect/2322`)<br>3. `多重光束-现身` (`official://effect/2131` **[DUP]**)<br>4. `多重光束-现身` 变体 (`official://effect/2629` **[DUP]**) | 4/4 零报错加载；推荐 `2322`（克制） / `2131`（炫酷，短现身光束）；**`4368` 实拍 `>12m` 全屏泛光污染，严禁原尺寸使用** |
| `held_item_used`: `Snowball` | 1. `施法-雪球` (`official://effect/1231`)<br>2. `爆炸-雪球` (`official://effect/1228`)<br>3. `雪雾-击中` (`official://effect/2454`)<br>4. `冰冻区域` (`official://effect/2393`) | 4/4 零报错加载；推荐 `1228` |
| `held_item_used`: `Flashbang` | 1. `电流-炸开` (`official://effect/2264`)<br>2. `爆点闪电` (`official://effect/2550`)<br>3. `闪光特效` (`official://effect/4346`) | 3/3 零报错加载；推荐 `2264` |
| `held_item_used`: `Teleport` | 1. `传送` (`official://effect/2421`)<br>2. `传送落地` (`official://effect/4191`)<br>3. `向上传送` (`official://effect/4419`) | 3/3 零报错加载；起落点推荐 `2421` / `4191` |
| `held_item_used`: `Potion` | 1. `单体治疗` (`official://effect/3292`)<br>2. `施法-回血` (`official://effect/2653`)<br>3. `精灵碎片-回血` (`official://effect/2615`) | 3/3 零报错加载；推荐 `3292` |
| `control_applied`: `stun` | 1. `眩晕星星` (`official://effect/1973`)<br>2. `光晕雷电` (`official://effect/2125`) | **唯一推荐 `1973`**（`y+1.95` 不遮挡道具）；**淘汰 `2125`（实拍 `>8m` 刺眼黄绿光斑）** |
| `control_applied`: `slow` | 1. `寒冰环绕` (`official://effect/2989`)<br>2. `冰冻区域` (`official://effect/2393`)<br>3. `寒气扩散` (`official://effect/2988`) | 3/3 零报错加载；克制风不挂常驻特效（防 5~15 人 AOE 遮挡），炫酷风可选 `2989` 挂 `y+0.70` |
| `player_respawn` | 1. `护盾` (`official://effect/3290`)<br>2. `复活到存档点（不跟随）` (`official://effect/7902`)<br>3. `保护罩` (`official://effect/2126`) | 3/3 零报错加载；推荐 `3290`（含 `~1.5s` 蓝色六边形能量护盾球壳 + 底座贴花） |
| `leader_bounty` | 1. `黄色光柱` (`official://effect/1033` **[DUP]**)<br>2. `黄色光柱` 变体 (`official://effect/169` **[DUP]**)<br>3. `七彩光晕` (`official://effect/3103`) | 3/3 零报错加载；推荐 `1033`（克制）；**`3103` 实拍 `>12m` 泛光过重，炫酷风若用须缩至 `Scale≤0.5`** |

#### 3.3.2 音效候选清单（严格契约：`sound`，18 个事件子槽位共 41 个唯一候选）

| 触发事件 | 候选名称、完整 URI 与来源（含 `[DUP]`） | 实验 6 实测时长 & 筛选结论 |
|---|---|---|
| `ice_hit` | 1. `冰霜命中` (`official://audio/14849`)<br>2. `冰雪-击中` (`official://audio/10776`) | `14849`: `1.440s`；**`10776`: `0.988s`（首选，更短促）** |
| `ice_break` | 1. `打碎玻璃` (`official://audio/4876`)<br>2. `碎石裂开特效音效` (`official://audio/7037`)<br>3. `爆炸-冰` (`official://audio/10738`) | **`4876`: `1.307s`（克制首选）**；`7037`: `2.263s`；`10738`: `2.363s`（炫酷备选） |
| `blade_clash` | 1. `金属撞击轻` (`official://audio/4880`)<br>2. `金属撞击重` (`official://audio/4879`)<br>3. `激光命中轻` (`official://audio/14843`) | **`4880`: `0.636s`（唯一推荐）**；`14843`: `1.475s`；`4879`: `1.776s`（炫酷备选，须严控节流） |
| `blade_break` | 1. `飞刀旋转` (`official://audio/14850` **[DUP]**)<br>2. `飞刀旋转` 变体 (`official://audio/14856` **[DUP]**)<br>3. `飞叶快刀` (`official://audio/5098`) | **`14850`: `1.377s`（唯一可用）**；**淘汰 `14856`/`5098`（`0.017s` 首帧即止）** |
| `soul_orb_spawn` | 1. `魔法飞剑出现` (`official://audio/5105`)<br>2. `护盾生成` (`official://audio/14847`) | **`5105`: `0.318s`（轻快首选）**；`14847`: `1.329s` |
| `player_hit` | 1. `卡通命中` (`official://audio/14829` **[DUP]**)<br>2. `卡通命中` 变体1 (`official://audio/14853` **[DUP]**)<br>3. `卡通命中` 变体2 (`official://audio/14858` **[DUP]**) | **`14829`: `0.739s`（首选）**；`14858`: `0.904s`；`14853`: `1.844s` |
| `player_kill` | 1. `击败敌人-变异蛋狂潮` (`official://audio/5331`)<br>2. `双杀-超燃大乱斗` (`official://audio/7531`)<br>3. `三杀-超燃大乱斗` (`official://audio/7532`) | **`5331`: `2.345s`（唯一有效）**；**淘汰 `7531`/`7532`（`0.017s` 首帧即止）** |
| `soul_orb_pickup` | 1. `达成目标` (`official://audio/12151` **[DUP]**)<br>2. `达成目标` 变体 (`official://audio/14836` **[DUP]**)<br>3. `收到金币` (`official://audio/3814`) | **`3814`: `1.440s`（推荐）**；`14836`: `1.859s`；`12151` `>2.5s` 长尾慎用 |
| `blade_reforge` | 1. `提升等级UI` (`official://audio/4236`)<br>2. `金币，金币！！` (`official://audio/5061`)<br>3. `达成目标` (`official://audio/12151` **[DUP]**) | **`4236`: `1.439s`（克制推荐）**；**`5061`: `1.724s`（炫酷备选）**；`12151` `>2.5s` |
| `held_item_used`: `Snowball` | 1. `施法-雪球` (`official://audio/10744`)<br>2. `爆炸-雪球` (`official://audio/10759`)<br>3. `冰雪-击中` (`official://audio/10776`) | **`10744`: `0.502s`** / `10776`: `0.988s` / `10759`: `1.138s`（均可用） |
| `held_item_used`: `Flashbang` | 1. `打雷` (`official://audio/5110`)<br>2. `紫光落雷` (`official://audio/10774`)<br>3. `闪电1` (`official://audio/10718`) | **`10774`: `2.211s`（推荐，有限尾音）**；`5110`/`10718` `>2.5s` 长尾风险 |
| `held_item_used`: `Teleport` | 1. `传送门开启` (`official://audio/14828`)<br>2. `传送球` (`official://audio/5090`)<br>3. `传送门` (`official://audio/5075`) | **`14828`: `1.457s`（推荐）**；`5090`: `1.576s`；`5075`: `1.696s` |
| `held_item_used`: `Potion` | 1. `治疗魔法` (`official://audio/14855`)<br>2. `治疗区域` (`official://audio/10770`) | **`14855`: `1.898s`（推荐）**；`10770`: `2.454s` |
| `control_applied` | 1. `眩晕星星眼` (`official://audio/14866`)<br>2. `冰雪魔法命中` (`official://audio/14859`)<br>3. `冰雪-击中光圈` (`official://audio/10777`) | `stun`: **`14866` (`1.514s`)**；`slow`: **`14859` (`0.926s`)**；`10777` `>2.5s` 长尾慎用 |
| `player_respawn` | 1. `护盾生成` (`official://audio/14847`)<br>2. `蛋仔复活` (`official://audio/14837`)<br>3. `治疗区域` (`official://audio/10770`) | **`14847`: `1.329s`（推荐）**；`14837`: `2.283s`；`10770`: `2.454s` |
| `leader_bounty` | 1. `补刀赏金` (`official://audio/6803`)<br>2. `金币，金币！！` (`official://audio/5061`)<br>3. `击败敌人-变异蛋狂潮` (`official://audio/5331`) | **`6803`: `0.874s`（克制首选）**；`5061`: `1.724s`；`5331`: `2.345s` |
| `perm_item_purchased` | 1. `售卖界面点击物品` (`official://audio/12196`)<br>2. `收到金币` (`official://audio/3814`)<br>3. `小按钮通用点击音效` (`official://audio/5153`) | **`12196`: `0.471s`（推荐）**；`5153`: `0.084s`；`3814`: `1.440s` |
| `keep_respawn_restored` | 1. `蛋仔复活` (`official://audio/14837`)<br>2. `护盾生成` (`official://audio/14847`)<br>3. `达成目标` (`official://audio/14836` **[DUP]**) | **`14847`: `1.329s`（推荐）**；`14836`: `1.859s`；`14837`: `2.283s` |

### 3.4 HUD 与 EUI 图标全量召回与实机核验表（严格契约：`image`，21 槽位共 66 唯一候选）

| HUD 图标槽位 | 候选名称、完整 URI 与来源（含 `[DUP]`） | EUI 实拍筛选结论（透明底 / 清晰度 / 朝向） |
|---|---|---|
| **主动道具：`Snowball`** | `雪球` (`official://image/14164` **[DUP]**), `雪球` 变体 (`official://image/14058` **[DUP]**), `大雪球` (`official://image/14124`), `雪球术` (`official://image/15174`) | 全透明底清晰；推荐 `official://image/14058`（雪花球徽章）或 `14164` |
| **主动道具：`Flashbang`** | `震荡手雷` (`official://image/15183`), `掌心手雷` (`official://image/15569`), `震荡锤` (`official://image/16323`), `黑底碎闪电` (`official://image/21701`) | **淘汰 `official://image/21701`（不透明纯黑矩形底）**；推荐 `15569`（具象）或 `16323`（白锤轮廓） |
| **主动道具：`Teleport`** | `传送` (`official://image/14046`), `传送门` (`official://image/14954`), `快速通道` (`official://image/15865`) | 推荐 `official://image/14954`（紫色圆形传送门最贴合底框） |
| **主动道具：`Potion`** | `治疗试剂` (`official://image/15580`), `治愈之心` (`official://image/16313`), `回血` (`official://image/14497`), `治疗` (`official://image/12040` **[DUP]**) | 推荐 `official://image/14497`（高饱和翠绿回血）或 `15580`（药剂瓶） |
| **释放按钮底框 (`UseItemButton`)** | `物品格圆形科技框` (`official://image/16442`), `物品格圆形现代框` (`official://image/16430`), `圆环边框` (`official://image/11085`) | 推荐 `official://image/16442`（科技蓝圆环）或 `11085`（纯白圆环），中心全透明 |
| **榜首方向箭 (`LeaderArrow`)** | `橙色箭头` (`official://image/21553`), `金色星芒箭头` (`official://image/21749`), `箭头` (`official://image/20318` **[DUP]**), `黄色折角箭头` (`official://image/21586`) | **首选 `official://image/21553`（原生朝右 `0°`，零偏置直用）**；备选 `21586`（原生朝上 `+90°`）；**淘汰 `21749`（四向对称无方向）** |
| **刀级 (`bladeTier`)** | `刀鸣出鞘` (`official://image/16047`), `勇士之剑` (`official://image/16282`), `飞剑` (`official://image/14135` **[DUP]**) | 推荐 `official://image/14135`（蓝底飞剑）或 `16282` |
| **刀数 (`bladeCount`)** | `剑阵` (`official://image/15156`), `二刀流` (`official://image/15795`), `万剑归宗` (`official://image/14142` **[DUP]**) | 推荐 `official://image/15795`（交叉双剑 `48×48` 极锐利） |
| **转速 (`bladeSpeedDeg`)** | `旋风斩` (`official://image/14225`), `金色旋风` (`official://image/15313`), `旋风剑气` (`official://image/15462`) | **淘汰 `official://image/15313`（实拍为扳手图形语义错配）**；推荐 `15462` 或 `14225` |
| **刀长 (`bladeLength`)** | `巨刃` (`official://image/15727`), `充能长刃` (`official://image/15644`), `飞刀` (`official://image/16321`) | 推荐 `official://image/16321`（交叉飞刃）或 `15644` |
| **移速 (`moveSpeed`)** | `加速鞋` (`official://image/14050`), `加速` (`official://image/14498`), `加速1` (`official://image/20306`) | **淘汰 `official://image/20306`（实拍完全空白无图形）**；推荐 `14050`（蓝色飞翼鞋） |
| **生命 (`hp`)** | `内发光心形` (`official://image/20333`), `心` (`official://image/20302` **[DUP]**), `心` 变体 (`official://image/11062` **[DUP]**) | **推荐 `official://image/11062`（高亮正红心）**；`20333` 呈暗灰对比度过低 |
| **状态：`Invincible`** | `无敌` (`official://image/14177` **[DUP]**), `无敌` 变体 (`official://image/14089` **[DUP]**), `护盾` (`official://image/14972` **[DUP]**) | 推荐 `official://image/14089`（蓝色圆盾）或 `14177`（绿色圆盾） |
| **状态：`Stun`** | `晕` (`official://image/10064` **[DUP]**), `晕` 变体 (`official://image/10065` **[DUP]**), `不稳定晕眩` (`official://image/14769`) | 推荐 `official://image/10064`（高对比黄脸晕徽章） |
| **状态：`Slow`** | `冰冻领域` (`official://image/15306`), `极寒霜冻` (`official://image/14813`), `雪花` (`official://image/14018`) | 推荐 `official://image/14018`（蓝白雪花徽章，`48×48` 最清晰） |
| **减复活 (`respawn_charm`)** | `快速冷却` (`official://image/15072`), `极速冷却` (`official://image/15829` **[DUP]**), `时间戒指` (`official://image/16307`), `心之复苏` (`official://image/14599`) | 推荐 `official://image/15072`（冷却计时）或 `14599`（心之复苏） |
| **货币：`金豆子` (`gold`)** | `金豆子` (`official://image/15055`), `元宝` (`official://image/14175`), `金币` (`official://image/11132`) | 推荐 `official://image/15055` |
| **货币：`乐园币` (`gallery`)** | `乐园币` (`official://image/15056`), `投币` (`official://image/12060`), `双面币` (`official://image/15709`) | 推荐 `official://image/15056`（与 `15055` 色相/纹理清晰区隔） |
| **榜首徽章 (`leader`)** | `皇冠` (`official://image/11000` **[DUP]**), `皇冠` 变体 (`official://image/11061` **[DUP]**), `荣誉勋章` (`official://image/15271`) | 推荐 `official://image/11061`（星芒金皇冠）或 `11000` |
| **击杀榜 (`kill_board`)** | `热血战士` (`official://image/15278`), `荣誉勋章` (`official://image/15271`), `奖杯` (`official://image/15776` **[DUP]**) | 推荐 `official://image/15776`（金色圆形奖杯） |
| **复活榜 (`respawn_board`)** | `暴击重生` (`official://image/14319`), `心之复苏` (`official://image/14599`), `奖杯` 变体 (`official://image/11005` **[DUP]**) | 推荐 `official://image/11005`（银蓝奖杯，与击杀榜金奖杯对比鲜明） |

---

## 4. R3：实机原型验证数据与唯一技术推荐

### 4.1 全局引擎材质契约实测（`SkinId` 机制与 `RenderMeshId` 赋值）
1. **`Preset` 衍生 Mesh 直接赋值可行性**：实测 `official://mesh/400702`、`official://mesh/58545`、`official://mesh/40611`、`official://mesh/40282`、`official://mesh/40246`、`official://mesh/40247`、`official://mesh/400833`、`official://mesh/90101` **8/8 全部支持直接赋给 `RenderUnit.RenderMeshId`** 并准确加载几何体，无需退回 `WorldUnit` 预设创建。
2. **编辑态 vs 运行时赋值差异**：编辑态 `World:CreateUnit("RenderUnit", values)` 会忽略表内 `RenderMeshId`/`Scale`/`Parent`，须先创建再设属性；运行时可通过 `unit:SetRenderMeshWithDefaultSkin("official://mesh/...")`（或显式 `RenderMeshId` + `SkinId = "official://skin/<id>_0"`）一次性绑定模型与默认皮肤。
3. **`SkinId` 决定染色响应**：未设置 `SkinId`（`SkinId == ""`）时，`official://mesh/20201038`、`official://mesh/90001` 呈现纯粉占位材质，`official://mesh/5000001` 锁定米白，现状 `official://mesh/54319` 四档颜色混为淡白光；显式绑定 `official://skin/<id>_0` 后，合格模型立即恢复纯净 `ModelColor1/2` 染色响应。

### 4.2 3D 几何尺寸、枢轴校正、染色与透明度实测（实验 1 & 实验 2）

#### 4.2.1 `IceBlock_Normal` & `IceBlock_Rare` & `IceBlock_Rare_LoopFX`（碰撞圆半径 `1.2m` -> 直径 `2.4m`）

| 子槽位 & 完整 URI | 配套 `SkinId` | 原始尺寸 `(W,H,D)` | 枢轴位置 | 归一化 `Scale` & `offsetY`（相对 `y=2.0`） | `ModelColor1/2` 染色 | `ModelAlpha` (`1.0→0.78→0.55`) | 技术判定 |
|---|---|---|---|---|---|---|---|
| `Normal`: `official://mesh/250152` (`炸弹人_冰块`) | `official://skin/250152_0` | `(2.00, 2.00, 2.00)` | 底面 `(0,0,0)` | **`(1.2, 1.2, 1.2)`**, **`offsetY = -2.0`**（贴地 `y=0`） | **极佳**：蓝白裂块层次分明 | **完美平滑渐隐** | **R3 优选（造型/材质双满分）** |
| `Normal`: `official://mesh/5000001` (`基础方块`) | `official://skin/5000001_0` | `(1.00, 1.00, 1.00)` | 中心 `(0,0,0)` | **`(2.4, 2.4, 2.4)`**, **`offsetY = -0.80`**（贴地 `y=1.2`） | 良好：纯净天蓝（单色） | **完美平滑渐隐** | **合格备选（极简低遮挡）** |
| `Normal`: `official://mesh/20201038` (`ugc_方块2.0`) | `official://skin/20201038_0` | `(1.00, 1.00, 1.00)` | 中心 `(0,0,0)` | `(2.4, 2.4, 2.4)`, `offsetY = -0.80` | 需皮肤才可染色 | **完全失效（0.55 仍不透明）** | **淘汰（违反掉血透明契约）** |
| `Normal/Rare`: `official://mesh/54066` (`浅蓝块状冰晶`) | `official://skin/54066_0` | `(2.66, 0.98, 2.24)` | 底面附近 | `(0.90, 0.90, 0.90)` | — | — | **淘汰（5 颗散碎小石砾）** |
| `Rare`: `official://mesh/250152`（金紫大号） | `official://skin/250152_0` | `(2.00, 2.00, 2.00)` | 底面 `(0,0,0)` | **`(1.4, 1.4, 1.4)`**（高 `2.8m`）, **`offsetY = -2.0`**（贴地 `y=0`） | **极佳**：琥珀金+亮紫块 | **完美平滑渐隐** | **合格（方正冰雕派首选）** |
| `Rare`: `official://mesh/59302` (`ugc_钻石体`) | `official://skin/59302_0` | `(3.00, 2.50, 3.00)` | 底面 `(0,0,0)` | **`(0.80, 0.96, 0.80)`**, **`offsetY = -2.0`**（贴地 `y=0`） | 良好（顶黄底偏紫褐） | **良好渐隐** | **合格（晶石棱柱派首选）** |
| `Rare`: `official://mesh/58884` (`尖棱柱水晶石`) | `official://skin/58884_0` | `(2.25, 6.50, 2.50)` | 底面 `(0,0,0)` | **`(0.96, 0.55, 0.96)`**（压高至 `3.58m`）, **`offsetY = -2.0`**（贴地 `y=0`） | 中上（高亮粉紫为主） | **良好渐隐** | **合格（晶石棱柱备选）** |
| `Rare`: `official://mesh/57661` (`冰晶菱形石1`) | `official://skin/57661_0` | `(1.50, 3.50, 2.50)` | 底面 `(0,0,0)` | `(1.10, 0.96, 0.96)`, `offsetY = -2.0` | 弱（固有粉白自发光遮色） | 极弱（`0.55` 变化微弱） | **淘汰（自发光盖色与透明）** |
| `LoopFX`: `official://effect/432` (`金光点点`) | — | 半径 `~1.5m` | 挂载中心 | `ForceLoop=true, IsMute=true`（需置冰体中心 `y=1.4`） | 暖金点星，零遮挡 | — | **R3 推荐（克制轻量）** |
| `LoopFX`: `official://effect/2989` (`寒冰环绕`) | — | 半径 `~1.6m` | 挂载中心 | `ForceLoop=true, IsMute=true` | 青蓝旋转冰片 | — | 合格备选（炫酷冰雕风） |
| `LoopFX`: `official://effect/2200` / `official://effect/2206` | — | **半径 `> 8m`** | 挂载中心 | — | 巨型蓝星 / 刺眼十字光晕 | — | **强制淘汰（`>3m` 视野污染）** |

#### 4.2.2 `SoulOrb`（碰撞直径 `2.4m`，`y=2.0` 悬浮）

| 候选完整 URI & 名称 | 配套 `SkinId` | 原始尺寸 `(W,H,D)` | 枢轴位置 | 归一化 `Scale` & `offsetY` | 金紫染色 `(255,215,90)/(175,90,255)` & `Alpha=0.95` | 技术判定 |
|---|---|---|---|---|---|---|
| `official://mesh/90001` (`球体` 版本 A [DUP]) | `official://skin/90001_0` | `(3.00, 3.00, 3.00)` | 中心 `(0,0,0)` | **`(0.80, 0.80, 0.80)`**, `offsetY = 0.0` | **纯正高饱和金黄**，23m 俯视锐利 | **R3 唯一基础球推荐** |
| `official://mesh/58885` (`球形水晶石`) | `official://skin/58885_0` | `(3.50, 3.50, 3.50)` | 底面 `(0,0,0)` | **`(0.686, 0.686, 0.686)`**, **`offsetY = -1.20`** | 半透淡金粉多面晶球，23m 醒目 | **合格备选（晶珠派，R4 可选）** |
| `official://mesh/55016` / `official://mesh/55015` (`球体` B/C [DUP]) | `official://skin/55016_0` | `~10.0` | 中心 | `(0.24, 0.24, 0.24)` | **无光照过曝纯白，无视染色/透明** | **淘汰** |
| `official://mesh/54559` (`白色发光球体`) | `official://skin/54559_0` | `(17.96,17.98,15.0)` | 中心 | `(0.134,0.134,0.160)` | **冷青蓝气泡，无视金紫染色，与冰球混淆** | **淘汰** |

#### 4.2.3 `Blade`（旋转刀阵两派共 7 候选，对齐 XZ 平面 `[0.6, 0.6+len]` 碰撞线段，`y+1.0m`）

> **轴向映射与缩放系数定义**：本节中的 **`spec.thicknessScale`** 为 `Config.BLADE_TIERS` 定义的四档宽度倍率（`Lv1~2 = 1.00`、`Lv3~4 = 1.15`、`Lv5~7 = 1.30`、`Lv8~10 = 1.50`），区别于基础常数 `Config.BLADE_RENDER_THICKNESS = 0.36`。对 `official://mesh/57363` 应用右乘变换 **`CFrame.LookAlong(root, dir, Vector3.New(0, 1, 0)) * CFrame.FromEulerAnglesXYZ(math.pi / 2, 0, math.pi / 2)`**（`FromEulerAnglesXYZ` 为外部欧拉角 `Rz * Ry * Rx`）后：本地 `+X`（`Scale.x`）映射至世界竖直厚度 `+Y`、本地 `+Y`（`Scale.y`）映射至世界径向长度 `dir`、**本地 `+Z`（`Scale.z`）映射至世界俯视水平宽轴**。因此 `Scale = Vector3.New(0.35, len / 7.0, 0.25 * spec.thicknessScale)`：`Lv1` 护手实宽 `1.50×0.250 = 0.375m`（小于 `rIn=0.6m` 处 8 刀圆周弧距 `2π×0.6/8 = 0.471m`，**实机 8 刀环绕零互穿**）、`Lv3` `0.431m`、`Lv5` `0.488m`、`Lv8` `0.563m`（比 `Lv1` 增宽 `+50%`）。

| 派系 & 候选完整 URI | 原始尺寸 `(W,H,D)` | 长轴与极性 / 枢轴 | 精确变换组合（对齐 `LookAlong` `+Z`） | 归一化 `Scale` 与锚点 | 四档染色 (`Lv1/3/5/8`) & 标尺/互穿校验 | 技术判定 |
|---|---|---|---|---|---|---|
| 冷兵器 `official://mesh/57363` (`哥特长剑`) + `official://skin/57363_0` | `(0.50, 7.00, 1.50)` | 长轴 **`+Y`**，剑柄底 `(0,0,0)` -> 剑尖 `+Y` | **`CFrame.LookAlong(root, dir, Vector3.New(0,1,0)) * CFrame.FromEulerAnglesXYZ(math.pi/2, 0, math.pi/2)`** | **`Vector3.New(0.35, len / 7.0, 0.25 * spec.thicknessScale)`**，锚点 `root = pos + dir * 0.6` | **四档满分（银白/电蓝/亮紫/炽红无偏色）+ 颜色/水平宽双重递增 + 8 刀 `rIn=0.6m` 护手零互穿 + 毫米级对齐 `0.6→3.6/7.6m`** | **R3 唯一全指标满分推荐** |
| 能量 `official://mesh/54319` (`白色三角光锥` 现状) + `official://skin/54319_0` | `(0.71, 0.71, 2.00)` | 长轴 `+Z`，尖 `+Z`，中心枢轴；**`[-1,0]` 尾段渐变透明** | `CFrame.LookAlong(mid, dir, Vector3.New(0,1,0))` | `Vector3.New(Config.BLADE_RENDER_THICKNESS * spec.thicknessScale, 0.18, len / 2.0)`，锚点 `mid` | 无 `SkinId` 四档**全白无法区分**；加 `official://skin/54319_0` 后仅边沿淡染，且根部 `0.6~2.1m` 虚淡 | **技术降级（现状缺陷来源）** |
| `official://mesh/54102` / `official://mesh/54121` (`平面刀片/细光刃`) | `17.03` / `77.80` | **圆弧月牙刀气环** | — | — | 无法对齐直线碰撞体 | **淘汰** |
| `official://mesh/400702` / `official://mesh/58545` / `official://mesh/40611`（冷兵器其余 3 款） | `0.80` / `3.00` / `3.50` | `+Y` / `-Z` / `+X` | 可通过旋转对齐 | — | **全部无视 `ModelColor1`，Lv1~Lv8 四档同色** | **淘汰（违反四档颜色契约）** |

#### 4.2.4 `HeldItem`（4 类头顶挂件 × 4 候选全覆盖，按草帽头顶 `1.75~1.80m` 校准防穿模与偏心）

| 道具槽位 | 候选完整 URI & 名称 | 原始尺寸 `(W,H,D)` | 枢轴与偏心 | 校准 `Scale` & 旋转 | 挂点 `offsetY` / 水平补偿 | 图底分离、染色与实拍结论 |
|---|---|---|---|---|---|---|
| **Snowball** | `official://mesh/40246` (`冰冻弹`) | `(1.50, 1.50, 1.50)` | 中心 `(0,0,0)` | **`(0.55, 0.55, 0.55)`** | **`y + 2.55`** | **优选（具象派）**：自发光冰蓝球，23m 最亮眼 |
| **Snowball** | `official://mesh/8000167` (`八角雪花`) + `official://skin/8000167_0` | `(3.00, 0.10, 3.00)` | 中心 `(0,0,0)` | **`(0.35, 0.80, 0.35)` + `rotX=45°`** | **`y + 2.60`** | **优选（符号派）**：45° 倾斜面向俯视相机，23m 轮廓锐利 |
| **Snowball** | `official://mesh/400797` (`雪球` 圆球) + `official://skin/400797_0` | `(1.00, 1.00, 1.00)` | 底面 `(0,0,0)` | `(0.85, 0.85, 0.85)` | `y + 2.20` | 合格：光滑白球响应染色，亮度略逊 `40246` |
| **Snowball** | `official://mesh/40282` (`雪球` 标准) | `(1.50, 1.50, 1.50)` | 中心 `(0,0,0)` | `(0.55, 0.55, 0.55)` | `y + 2.55` | 合格：雪白颗粒球，亮度略逊 `40246` |
| **Flashbang** | `official://mesh/400833` (`震荡手雷`) + `official://skin/400833_0` | `(1.04, 1.54, 0.84)` | 中心偏 **`-X` `0.20*scale`** | **`(0.65, 0.65, 0.65)`** | **`y + 2.55`, `dx = +0.13m` (`+0.20*scale`), `dz = 0`** | **优选（具象派）**：完美响应荧光黄染色，加 `dx=+0.13m` 补偿后正对头顶中轴 |
| **Flashbang** | `official://mesh/400794` (`雷电`) + `official://skin/400794_0` | `(0.58, 2.15, 0.17)` | 底端 `(0,0,0)` | **`(0.45, 0.45, 0.45)`** | **`y + 2.20`** | **优选（符号派）**：明黄闪电，符号辨识度极高 |
| **Flashbang** | `official://mesh/40247` (`电击弹`) | `(1.50, 1.50, 1.50)` | 中心 `(0,0,0)` | `(0.55, 0.55, 0.55)` | `y + 2.55` | **淘汰（固有粉紫色无视黄染，与传送符撞色）** |
| **Flashbang** | `official://mesh/90101` (`爆炸炸弹`) | `(1.20, 1.50, 1.20)` | 中心附近 | `(0.58, 0.58, 0.58)` | `y + 2.55` | 不推荐：固有橙红色无视黄染，偏离黄色震撼弹 |
| **Teleport** | `official://mesh/50729` (`虚无传送门`) + `official://skin/50729_0` | `(8.00, 8.00, 1.50)` | 中心偏下 | **`(0.10, 0.10, 0.10)`**（直径 `0.80m`） | **`y + 2.65`**（底部 `~2.25m`，距帽顶留 `0.40m` 空隙） | **唯一高可读优选**：蓝紫漩涡门，重校后**零穿帽、零遮脸**且 23m 极醒目 |
| **Teleport** | `official://mesh/58859` (`符文环`) + `official://skin/58859_0` | `(10.00, 0.10, 1.00)` | 中心扁弧带 | `(0.10, 0.15, 0.15)` | `y + 2.65` | 不推荐：细环 23m 俯视极易融入网格背景，弱于 `50729` |
| **Teleport** | `official://mesh/40317` (`传送球`) | `(1.50, 1.50, 1.50)` | 中心 | `(0.65, 0.65, 0.65)` | `y + 2.55` | **淘汰（实为小暗橙黑环，非紫色且过暗）** |
| **Teleport** | `official://mesh/54625` (`白色双向箭头光符`) + `official://skin/54625_0` | `(30.00, 10.00, 1.24)` | 中心 | `(0.04, 0.08, 0.15)` | `y + 2.55` | **淘汰（极细暗淡空心线框，23m 不可见）** |
| **Potion** | `official://mesh/55887` (`玻璃瓶`) + `official://skin/55887_0` | `(5.50, 9.50, 5.50)` | 底端 `(0,0,0)` | **`(0.10, 0.10, 0.10)`** | **`y + 2.25`** | **极佳（具象派）**：半透高亮翠绿 `(90,235,130)` 药瓶，23m 最醒目 |
| **Potion** | `official://mesh/57969` (`UGC_生命球`) + `official://skin/57969_0` | `(1.00, 1.75, 2.00)` | 底端 `(0,0,0)` | **`(0.50, 0.50, 0.50)`** | **`y + 2.20`** | **优选（符号派）**：半透薄荷绿心形晶石 |
| **Potion** | `official://mesh/50338` (`魔药瓶`) + `official://skin/50338_0` | `(1.00, 1.50, 1.00)` | 底面 `(0,0,0)` | `(0.65, 0.65, 0.65)` | `y + 2.25` | 备选：呈银白微光瓶，绿染色明显偏弱于 `55887` |
| **Potion** | `official://mesh/7000253` (`神奇药水瓶`) + `official://skin/7000253_0` | `(1.00, 3.00, 2.00)` | 底面 `(0,0,0)` | `(0.35, 0.35, 0.35)` | `y + 2.25` | **淘汰（固有淡蓝紫无视绿色染色且体积偏小）** |

### 4.3 `HeldItem` 对象池跨帧切 Mesh 对比（实验 3）
在试玩态客户端（`play_session: a1a95f6`）对 20 个 `RenderUnit` 每 6 帧轮换 4 类已定型道具连续运行 120 帧（20 次批量切换），实测结果如下：

| 组别 | 实现方式 | 20 单位均值耗时 (ms) | 峰值耗时 (ms) | 第 0/1/2/3 帧状态 | 工程结论 |
|---|---|---|---|---|---|
| **A1** | 单池直改 `RenderMeshId`（不改 `SkinId`） | `4.3000` | `6.0000` | `SkinId` 持续为 `""`（空） | **不合格**：默认皮肤丢失导致染色/材质退化，且易残留旧 `SkinId` |
| **A2** | 单池调 `SetRenderMeshWithDefaultSkin(mesh)` | **`15.1500`** | **`26.0000`** | 第 0 帧即同步更新 `Size`/`SkinId`，无闪烁 | **不推荐**：每次切换同步重载皮肤触发 **`26ms` 尖峰**，击穿 60fps 预算 |
| **B** | **按 4 类道具分 4 个独立对象池**（预绑定默认皮肤，仅切 `ModelVisible`+`PivotTo`） | **`0.7000`** | **`1.0002`** | **第 0~3 帧 100% 同步准确，零闪烁/残留/延迟** | **唯一工程推荐**：性能快 **21.6×**，架构零隐患 |

### 4.4 百人同屏（60m 视距）高压性能压测与剔除红线（实验 4）
在试玩态客户端模拟 60m 峰压场景（**318 个活跃单位**：`30` 玩家 `240` 把 `official://mesh/57363` 刀阵 `270°/s` 旋转 + `30` `IceBlock` 含 `8` 个常驻 `ForceLoop` `official://effect/432` + `15` `SoulOrb` + `25` `HeldItem`）：

| 测试组 | 采样帧数 | 均值 `dt` (ms) | 等效 FPS | P95 `dt` (ms) | **P99 `dt` (ms)** | 最大尖峰 (ms) | Lua 回调均值 / 峰值 (ms) |
|---|---|---|---|---|---|---|---|
| 3s 空闲基线 | `179` | `16.793` | `59.5 FPS` | `16.966` | `18.042` | `19.132` | `0.000 / 0.000` |
| 5s 满载（每帧重写 `Scale`+`ModelColor1`+`PivotTo`） | `286` | `17.493` | `57.2 FPS` | `17.111` | `55.590` | `76.470` | `6.227 / 70.000` |
| **5s 满载（脏检查缓存 `Scale`/`ModelColor1`，仅帧更新 `PivotTo`）** | `297` | **`16.875`** | **`59.3 FPS`** | **`16.843`** | **`18.689`** | `42.717` | **`2.020 / 30.000`** |

- **性能定型结论**：选定低面数非多槽位皮肤资产可支撑 60m **318 单位满载稳定 59.3 FPS**；同时建议将 `client/blade100/init.lua:294-300` 改造为仅在刀级/刀长变化时写 `Scale`/`ModelColor1`，可将 **P99 尖峰降低 66.4%**（优化组单帧 `max = 42.717 ms` 源于试玩期单次 GC/引擎帧尖峰，对应 `lua_peak = 30.000 ms`，其 `P99 = 18.689 ms` 远优于未优化组 `55.590 ms`）。
- **并发池上限与生命周期强制规范**：
  - `blade_clash` 客户端池上限 **`EffectUnit ≤ 16`**（单帧最多新播 `2` 个，冷却 `0.10s`）、**`SoundUnit ≤ 4`**（全局间隔 `≥ 80ms`）；
  - `ice_hit` 客户端池上限 **`EffectUnit ≤ 12`**、**`SoundUnit ≤ 3`**；
  - 实测 `EffectUnit` 默认 `Duration = -1.0` **不会自动销毁**，生产代码必须显式写入 `Duration = 0.7~1.0`（或走池化 `:Restart()`）。

### 4.5 `Blade100_FX` 特效、音效与 HUD 图标实机加载与清洗（实验 6）
1. **音效（`sound`，41 个候选 URI 试玩态实机加载）**：
   - 全量 41 个 `official://audio/...` 均通过 `SoundUnit` 加载且 **`log trace` 零报错**；其中 `official://audio/5061`（`金币，金币！！`）实测有效播放时长 **`1.724s`**、零报错，适作炫酷风重铸/赏金备选。
   - **淘汰 4 个 `0.017s` 一帧即止失效音效**：`official://audio/14856`（`飞刀旋转-变体`）、`official://audio/5098`（`飞叶快刀`）、`official://audio/7531`（`双杀-超燃大乱斗`）、`official://audio/7532`（`三杀-超燃大乱斗`）均在创建/播放后 `~0.017s`（首帧）立即触发 `Ended`，实机不可用；对应由 `official://audio/14850`（`1.377s`）与 `official://audio/5331`/`official://audio/6803` 替代。
   - **长尾风险（`> 2.5s` `ended=false`）**：`official://audio/12151`、`5110`、`10718`、`10777` 持续超 `2.5s`，高频/密集控制场景建议选用有限短时长资产（如 `official://audio/4880` `0.636s`、`10776` `0.988s`、`14859` `0.926s`、`10774` `2.211s`）。
2. **特效（`effect`，51 个候选 URI 试玩态 + 编辑态真实光照实拍）**：
   - 全量 51 个 `official://effect/...` 加载 **`log trace` 零报错**；所有 `EffectUnit` 默认 `Duration = -1.0`，代码侧必须显式设 `Duration = 0.7~1.0` 或走固定池 `:Restart()`。其中 `official://effect/2131`（`多重光束-现身` [DUP]）试玩加载零报错，设定 `Duration = 0.7~1.0s` 后可作炫酷风重铸短光束备选。
   - **实拍强淘汰与生命周期特性**：
     - `official://effect/2125`（`光晕雷电`）产生 `> 8m` 刺眼黄绿光斑完全淹没角色（已淘汰，`stun` 唯一推荐 **`official://effect/1973` `眩晕星星`**）；
     - `official://effect/4368`（`光芒万丈`）与 `official://effect/3103`（`七彩光晕`）在编辑态产生 `> 12m` 全屏白紫泛光，须避让或大幅缩容；
     - `official://effect/3290`（`护盾`）在编辑态由“约 `1.5s` 蓝色六边形能量护盾球壳 + 底座八角星芒贴花”组成，即便设 `ForceLoop=true` 其球壳仍会在约 `~1.5s` 后播完消退仅余底座贴花（`fx_control_skills_closeup.png` 于 `0.35s` 抓拍完整展示其蓝色护盾球壳）。
3. **HUD 图标（`image`，66 个候选 URI EUI 实机铺设与 `read_file` 观片）**：
   - **实拍淘汰项**：`official://image/21701`（`黑底碎闪电`）带**不透明纯黑矩形底**（淘汰）；`official://image/20306`（`加速1`）**空白不可见**（淘汰）；`official://image/15313`（`金色旋风`）实为扳手图标语义错配（淘汰）；`official://image/21749`（`金色星芒箭头`）为四向对称星无指向性（淘汰）。
   - **`LeaderArrow` 原生指向校准**：对照 `protocol.lua:440` `screenAngleDeg`（`+X` 右向为 `0°`），**`official://image/21553`（`橙色箭头`）原生朝右 `0°`**（零偏置直用），`official://image/21586`（`黄色折角箭头`）原生朝上 `+90°`（需加 `±90°` 旋转偏置）。

### 4.6 经实机验证的完整 URI 与校正参数代码级参考表（R3 唯一技术推荐基准）

> 以下所有条目均写全 `official://(mesh|skin|effect|audio|image)/...` 完整 URI，且全部经编辑器 `19859` 实机加载与几何/材质/性能/视觉实测确认，供后续正式落地配置直接引用：

| 模块 / 槽位 | 推荐唯一（或技术定型）完整 URI | 配套 `SkinId` / 属性 | 实测几何 / 旋转 / 缩放 / 生命周期参数 | 备注 |
|---|---|---|---|---|
| **`Blade`**（唯一技术推荐） | `official://mesh/57363`（`哥特长剑`） | `official://skin/57363_0` | `root = pos + dir * 0.6`, `y + 1.0`, `CFrame.LookAlong(root, dir, Vector3.New(0,1,0)) * CFrame.FromEulerAnglesXYZ(math.pi/2, 0, math.pi/2)`, `Scale = Vector3.New(0.35, len / 7.0, 0.25 * spec.thicknessScale)` | `spec.thicknessScale` ∈ `{1.00, 1.15, 1.30, 1.50}`；仅刀级/刀长变化时写 `Scale`/`ModelColor1` |
| **`SoulOrb`**（基础球唯一） | `official://mesh/90001`（`球体` A） | `official://skin/90001_0` | `Scale = Vector3.New(0.80, 0.80, 0.80)`, `offsetY = 0.0`, `ModelAlpha = 0.95` | 备选晶珠派：`official://mesh/58885` + `official://skin/58885_0`, `Scale = 0.686`, `offsetY = -1.20` |
| **`IceBlock_Normal`** | `official://mesh/250152`（`炸弹人_冰块`） | `official://skin/250152_0` | `Scale = Vector3.New(1.2, 1.2, 1.2)`, `offsetY = -2.0`（贴地 `y = 0`）, `ModelAlpha ∈ [0.55, 1.0]` | 极简备选：`official://mesh/5000001` + `official://skin/5000001_0`, `Scale = 2.4`, `offsetY = -0.80`（`y = 1.2`） |
| **`IceBlock_Rare`** | `official://mesh/250152`（大号 `1.4`）或 `official://mesh/59302` / `official://mesh/58884` | 对应 `official://skin/250152_0` / `official://skin/59302_0` / `official://skin/58884_0` | 贴地 `y = 0`（`offsetY = -2.0`）：`250152` `Scale = (1.4, 1.4, 1.4)`；`59302` `Scale = (0.80, 0.96, 0.80)`；`58884` `Scale = (0.96, 0.55, 0.96)` | 常驻粒子：`official://effect/432` (`ForceLoop=true, IsMute=true`)；**注意：当 `250152` 贴地 `y=0`（高 `2.8m`）时，须将 `432` 挂点从 `y=2.0` 校准至冰块中心 `y = 1.4`（相对偏移 `+1.4m`），避免特效沉底！** |
| **`HeldItem` 对象池架构** | 4 类独立对象池 `heldPools[kind]`：<br>`Snowball`: `official://mesh/40246`<br>`Flashbang`: `official://mesh/400833`<br>`Teleport`: `official://mesh/50729`<br>`Potion`: `official://mesh/55887` | 初始化须调用 `unit:SetRenderMeshWithDefaultSkin("official://mesh/...")` 或显式绑定对应 `official://skin/40246_0`、`official://skin/400833_0`、`official://skin/50729_0`、`official://skin/55887_0` + `Scale` + `ModelColor1` | 切换仅改 `ModelVisible` + `PivotTo`：<br>`official://mesh/40246`: `Scale=(0.55,0.55,0.55)`, `offsetY=+2.55`；<br>`official://mesh/400833`: `Scale=(0.65,0.65,0.65)`, `offsetY=+2.55`, **`dx=+0.13m` (`+0.20*scale`), `dz=0`**；<br>`official://mesh/50729`: **`Scale=(0.10,0.10,0.10)`**, **`offsetY=+2.65`**；<br>`official://mesh/55887`: `Scale=(0.10,0.10,0.10)`, `offsetY=+2.25` | 符号派对应：<br>`official://mesh/8000167` + `official://skin/8000167_0` (`(0.35,0.80,0.35)`, `rotX=45°`, `y+2.60`)；<br>`official://mesh/400794` + `official://skin/400794_0` (`0.45`, `y+2.20`)；<br>`official://mesh/57969` + `official://skin/57969_0` (`0.50`, `y+2.20`) |
| **控制态补位策略** | `stun`: `official://effect/1973`；`slow`: 方案 A 仅状态图标+音效 / 方案 B 叠加 `official://effect/2989` | `ForceLoop = true, IsMute = true` | `official://effect/1973` 挂 `y + 1.95`（不遮挡 `y+2.55/2.65` 道具）；若选方案 B 炫酷风，`official://effect/2989` 挂 `y + 0.70` | 补足 `Fresnel` 被榜首/无敌覆盖时的控制态辨识；方案 A 避免多人 AOE 减速绕身碎冰遮挡视野 |
| **`Blade100_FX`（15 事件克制竞技基线）** | `ice_hit`: `official://effect/2657` + `official://audio/10776` (`0.988s`)<br>`ice_break`: `official://effect/320` + `official://audio/4876` (`1.307s`)<br>`blade_clash`: `official://effect/2276` + `official://audio/4880` (`0.636s`)<br>`blade_break`: `official://effect/2311` + `official://audio/14850` (`1.377s`)<br>`player_hit`: `official://effect/2336` + `official://audio/14829` (`0.739s`)<br>`player_kill`: `official://effect/2032` + `official://audio/5331` (`2.345s`)<br>`soul_orb_spawn`: `official://effect/2632` + `official://audio/5105` (`0.318s`)<br>`soul_orb_pickup`: `official://effect/2507` + `official://audio/3814` (`1.440s`)<br>`blade_reforge`: `official://effect/2322` + `official://audio/4236` (`1.439s`)<br>`Snowball`: `official://effect/1228` + `official://audio/10744` (`0.502s`)<br>`Flashbang`: `official://effect/2264` + `official://audio/10774` (`2.211s`)<br>`Teleport`: `official://effect/2421` + `official://audio/14828` (`1.457s`)<br>`Potion`: `official://effect/3292` + `official://audio/14855` (`1.898s`)<br>`control_applied`: `stun` `official://effect/1973`+`official://audio/14866`；`slow` `official://audio/14859` (`0.926s`)<br>`player_respawn`: `official://effect/3290` + `official://audio/14847` (`1.329s`)<br>`leader_bounty`: `official://effect/1033` + `official://audio/6803` (`0.874s`)<br>`perm_item_purchased`: `official://audio/12196` (`0.471s`)<br>`keep_respawn_restored`: `official://audio/14847` (`1.329s`) | 瞬时特效统一显式设 `Duration = 0.7~1.0` | `blade_clash` 池上限 `EffectUnit ≤ 16 / SoundUnit ≤ 4`（冷却 `0.10s`，音频节流 `≥80ms`）；`ice_hit` 池上限 `EffectUnit ≤ 12 / SoundUnit ≤ 3` | 高饱和炫酷风替换项见 §5.5 对比表 |
| **HUD 核心图标（技术校准项）** | `LeaderArrow`: `official://image/21553`（`0°` 朝右）<br>`UseItemButton`: `official://image/16442`（科技蓝）或 `official://image/11085`（白环）<br>`HeldItem` HUD: `official://image/14058` / `official://image/14164`, `official://image/15569` / `official://image/16323`, `official://image/14954`, `official://image/14497` / `official://image/15580`<br>属性: `official://image/14135`(级), `official://image/15795`(数), `official://image/15462`(速), `official://image/16321`(长), `official://image/14050`(移), `official://image/11062`(血)<br>状态/商城/榜: `official://image/14089`(无敌), `official://image/10064`(晕), `official://image/14018`(缓), `official://image/15072`(减CD), `official://image/15055`(金豆), `official://image/15056`(乐园币), `official://image/11061`(皇冠), `official://image/15776`(击杀), `official://image/11005`(复活) | 全部实拍确认透明底无黑边、`48×48` 清晰 | `official://image/21553` 零旋转偏置直接匹配 `screenAngleDeg` | 已剔除 `official://image/21701` / `official://image/20306` / `official://image/15313` / `official://image/21749` |

---

## 5. R4：产品与审美偏好待拍板方案（对比表 + 实机截图并排呈现）

以下 **5 项决策** 涉及产品审美取向或分期优先级，技术/性能均已在 §4 实机验证达标，特将候选对比表与实机截图并排呈现，**【待用户拍板】** 后再统一修改正式配置与客户端代码。

---

### 5.1 【待用户拍板 1】刀阵风格取向（`Blade`）

| 维度 | 方案 A：**写实冷兵器派 — `official://mesh/57363`（`哥特长剑`）** ★技术强烈推荐 | 方案 B：**能量光刃派 — `official://mesh/54319`（`白色三角光锥` 现状修复版）** |
|---|---|---|
| **完整 URI** | `official://mesh/57363` + `official://skin/57363_0` | `official://mesh/54319` + `official://skin/54319_0`（必须补 `SkinId`） |
| **精确变换与缩放** | `CFrame.LookAlong(root, dir, Vector3.New(0,1,0)) * CFrame.FromEulerAnglesXYZ(math.pi/2, 0, math.pi/2)`<br>`Scale = Vector3.New(0.35, len / 7.0, 0.25 * spec.thicknessScale)`（`Lv1` 8 刀环绕 `rIn=0.6m` 护手宽 `0.375m < 0.471m` 零互穿） | `CFrame.LookAlong(mid, dir, Vector3.New(0,1,0))`<br>`Scale = Vector3.New(Config.BLADE_RENDER_THICKNESS * spec.thicknessScale, 0.18, len / 2.0)` |
| **碰撞线段对齐** | **毫米级严丝合缝**：剑柄贴死 `0.6m`，剑尖精准对齐 `3.6m / 7.6m` | 中点枢轴且后半段 `[-1,0]` 透明渐隐，有效实长略偏短虚 |
| **四阶颜色辨识** | **极高**：银白 / 电蓝 / 亮紫 / 炽红全剑身纯正染色 + 水平剑宽逐级递增（`Lv1→Lv8` `+50%`） | 仅边缘淡泛色（加 `SkinId` 后仍带白芯），不加 `SkinId` 四档完全混白 |
| **百人 240 把性能** | `59.3 FPS` / `P99=18.69ms`（配合脏检查） | 同级轻量 |
| **审美取向** | 武器剑阵仪式感与压迫感强，近/远景一眼分清等级 | 抽象极简光锥，存在感偏弱 |

| `54319` vs `57363` 四档染色实拍 | `57363` 23m 实战俯视实拍（含 8 刀零互穿校验） |
|---|---|
| ![54319 vs 57363 四档对比](assets/blade100-selection/blade_54319_vs_57363.png) | ![刀阵 23m 实战俯视](assets/blade100-selection/blade_tiers_topdown.png) |
| ![刀阵 3m/7m 碰撞对齐](assets/blade100-selection/blade_align_closeup.png) | ![刀阵近景四档特写](assets/blade100-selection/blade_tiers_closeup.png) |

> **待用户拍板 1**：确认采用 **`official://mesh/57363`（`哥特长剑`，方案 A）**，还是保留修复 `SkinId` 后的 `official://mesh/54319`（`白色三角光锥`，方案 B）？

---

### 5.2 【待用户拍板 2】冰封造型路线（`IceBlock_Normal` / `IceBlock_Rare` / `LoopFX`）

| 维度 | 方案 A：**方正冰雕派**（★技术首选） | 方案 B：**晶石棱柱派** |
|---|---|---|
| **普通冰 (`80%`)** | `official://mesh/250152` + `official://skin/250152_0`（`Scale=(1.2,1.2,1.2)`, `offsetY=-2.0` 贴地 `y=0`） | `official://mesh/250152`（或极简 `official://mesh/5000001` + `official://skin/5000001_0` `Scale=(2.4,2.4,2.4)`, `offsetY=-0.80`） |
| **稀有冰 (`20%`)** | `official://mesh/250152` + `official://skin/250152_0` 大号（`Scale=(1.4,1.4,1.4)`, 金紫染色 `offsetY=-2.0` 贴地 `y=0`） | `official://mesh/59302` + `official://skin/59302_0`（`Scale=(0.80,0.96,0.80)`, `offsetY=-2.0`）或 `official://mesh/58884` + `official://skin/58884_0`（`Scale=(0.96,0.55,0.96)`, `offsetY=-2.0`） |
| **稀有常驻粒子** | `official://effect/432`（`金光点点`, 挂中心 `y=1.4`） | `official://effect/432`（`金光点点`）或 `official://effect/2989`（`寒冰环绕`） |
| **实机表现** | `2.4m` 投影严丝合缝，倒角裂块纹理 + 金紫对比 + 3 档 `ModelAlpha` 全满分 | 稀有冰轮廓呈多面钻/尖晶，更有“宝箱/矿石”区分度（`59302` 尖锥底略收窄） |

| 普通冰近景 & Alpha 渐隐 | 稀有冰近景对比 | 稀有常驻粒子对比 | 23m 实战俯视 |
|---|---|---|---|
| ![普通冰近景](assets/blade100-selection/ice_closeup.png) | ![稀有冰近景](assets/blade100-selection/ice_rare_closeup.png) | ![常驻粒子对比](assets/blade100-selection/ice_loopfx_closeup.png) | ![冰封 23m 实战俯视](assets/blade100-selection/ice_topdown.png) |

> **待用户拍板 2**：`IceBlock` 选择 **方案 A（方正冰雕统一造型 `official://mesh/250152` 大小/金紫区分 + `official://effect/432`）** 还是 **方案 B（普通方块 + 稀有 `official://mesh/59302` 钻石体 / `official://mesh/58884` 尖棱柱 + `official://effect/432` 或 `official://effect/2989`）**？

---

### 5.3 【待用户拍板 3】灵魂球造型路线（`SoulOrb`）

| 维度 | 方案 A：**纯正金黄圆球 — `official://mesh/90001`（`球体` A）** ★技术首选 | 方案 B：**切面晶珠 — `official://mesh/58885`（`球形水晶石`）** |
|---|---|---|
| **完整 URI & 参数** | `official://mesh/90001` + `official://skin/90001_0`, `Scale=(0.80,0.80,0.80)`, `offsetY=0.0` | `official://mesh/58885` + `official://skin/58885_0`, `Scale=(0.686,0.686,0.686)`, `offsetY=-1.20` |
| **视觉对比** | 纯正高亮金黄圆球，深靛蓝底上零干扰一眼定位 | 半透粉金多面晶球，若 `IceBlock` 选方正 `official://mesh/250152` 时轮廓区隔同样清晰 |

| 灵魂球近景对比（左 `58885` -> 右 `90001`） | 灵魂球 23m 实战俯视 |
|---|---|
| ![灵魂球近景](assets/blade100-selection/soulorb_closeup.png) | ![灵魂球 23m 俯视](assets/blade100-selection/soulorb_topdown.png) |

> **待用户拍板 3**：`SoulOrb` 选择 **方案 A（`official://mesh/90001` 纯正亮金球）** 还是 **方案 B（`official://mesh/58885` 切面水晶球）**？

---

### 5.4 【待用户拍板 4】头顶 4 类主动道具风格路线（`HeldItem`）

| 道具槽位 | 方案 A：**高对比具象道具派**（实体造型） | 方案 B：**高饱和抽象符号派**（远距图标感） |
|---|---|---|
| `Snowball` | `official://mesh/40246`（`冰冻弹`, `Scale=(0.55,0.55,0.55)`, `y+2.55`） | `official://mesh/8000167`（`八角雪花`, `Scale=(0.35,0.80,0.35)`, `rotX=45°`, `y+2.60`） |
| `Flashbang` | `official://mesh/400833`（`震荡手雷`, `Scale=(0.65,0.65,0.65)`, `y+2.55`, **`dx=+0.13m` 居中补偿**） | `official://mesh/400794`（`雷电`, `Scale=(0.45,0.45,0.45)`, `y+2.20`） |
| `Teleport` | `official://mesh/50729`（`虚无传送门`, **`Scale=(0.10,0.10,0.10)`**, **`y+2.65`** 零穿帽） | `official://mesh/50729`（同左，`official://mesh/58859` 细环 23m 过暗不建议） |
| `Potion` | `official://mesh/55887`（`玻璃瓶`, `Scale=(0.10,0.10,0.10)`, `y+2.25`） | `official://mesh/57969`（`UGC_生命球`, `Scale=(0.50,0.50,0.50)`, `y+2.20`）或混搭 `official://mesh/55887` |
| **对应 HUD 图标建议** | `official://image/14058` / `official://image/14164`, `official://image/15569`, `official://image/14954`, `official://image/15580` / `official://image/14497` | `official://image/14058`, `official://image/16323`, `official://image/14954`, `official://image/16313` / `official://image/14497` |

| 具象道具近景（10 款居中实装） | 符号道具近景（6 款实装） | 23m 实战俯视图底分离 |
|---|---|---|
| ![具象道具近景](assets/blade100-selection/held_realistic_closeup.png) | ![符号道具近景](assets/blade100-selection/held_symbolic_closeup.png) | ![道具 23m 实战俯视](assets/blade100-selection/held_topdown.png) |

> **待用户拍板 4**：头顶道具采用 **方案 A（具象派：`official://mesh/40246` + `official://mesh/400833` + `official://mesh/50729` + `official://mesh/55887`）**、**方案 B（符号派：`official://mesh/8000167` + `official://mesh/400794` + `official://mesh/50729` + `official://mesh/57969`）**，还是按单品混搭？

---

### 5.5 【待用户拍板 5】`Blade100_FX` 华丽度风格与本期 P0 / P1 落地范围

| 维度 | 方案 A：**克制竞技风**（★百人混战推荐） | 方案 B：**高饱和炫酷风**（强爽感/高光效） |
|---|---|---|
| **`ice_hit` / `ice_break`** | `official://effect/2657` + `official://audio/10776` (`0.988s`)；`official://effect/320` + `official://audio/4876` (`1.307s`) | `official://effect/3095` + `official://audio/14849` (`1.440s`)；`official://effect/2354` + `official://audio/10738` (`2.363s`) |
| **`blade_clash` / `blade_break`** | `official://effect/2276` + `official://audio/4880` (`0.636s`, 轻脆)；`official://effect/2311` + `official://audio/14850` (`1.377s`) | `official://effect/2614` + `official://audio/4879` (`1.776s`, 重金属)；`official://effect/2237` + `official://audio/14850` |
| **`blade_reforge` / `leader_bounty`** | `official://effect/2322` (`光柱-消失`) + `official://audio/4236` (`1.439s`)；`official://effect/1033` + `official://audio/6803` (`0.874s`) | `official://effect/2131`（短现身光束，`Duration=0.7~1.0`）或 `official://effect/4368`*(需缩 `Scale≤0.5`)* + `official://audio/5061` (`1.724s`)；`official://effect/3103`*(需缩 `Scale≤0.5`)* + `official://audio/5331` (`2.345s`) |
| **`control_applied` (`stun`/`slow`)** | `stun`: `official://effect/1973` (`y+1.95`) + `official://audio/14866` (`1.514s`)<br>`slow`: **不挂常驻绕身碎冰**（防 5~15 人 AOE 减速遮挡），仅保留 `Fresnel` 冰蓝光 + 状态图标 `official://image/14018` + `official://audio/14859` (`0.926s`) | `stun`: `official://effect/1973` (`y+1.95`) + `official://audio/14866`<br>`slow`: 叠加 `official://effect/2989`（`y+0.70` 绕身碎冰）+ `official://audio/14859` (`0.926s`) |
| **`player_respawn`** | `official://effect/3290`（`~1.5s` 蓝色六边形能量护盾球壳）+ `official://audio/14847` (`1.329s`) | `official://effect/3290` / `official://effect/2126` + `official://audio/14837` (`2.283s`) |
| **本期落地范围建议** | **P0（首期必落）**：`Blade` + `IceBlock` + `SoulOrb` + `HeldItem`×4 + 4 池重构 + 脏检查优化 + 核心战斗反馈（`ice_break` / `blade_clash` / `blade_break` / `player_kill` / `held_item_used`×4）+ 道具/`LeaderArrow` HUD 图标。<br>**P1（次期补齐）**：`ice_hit` 微粒、`blade_reforge`、`soul_orb_spawn/pickup`、`control_applied` 头顶晕星/冰环、`leader_bounty`、`perm_item_purchased` / `keep_respawn_restored` UI 音效及全套属性/状态/商城/排行榜图标。 | 可选择一次性全量 P0+P1 接入（需同步落地 `blade_clash`≤16/4 与 `ice_hit`≤12/3 并发池上限控制）。 |

| 控制与护盾 FX 蛋仔实拍（`3290` 护盾球壳 / `2989` / 淘汰 `2125` / `1973`） | 战斗 FX 强弱对比实拍（`3095` vs `4368`/`3103` 强泛光警示） |
|---|---|
| ![控制 FX 近景](assets/blade100-selection/fx_control_skills_closeup.png) | ![战斗 FX 近景](assets/blade100-selection/fx_combat_closeup.png) |

| HUD 图标实机总览 P1（道具/按钮/箭头/属性，`21701`黑底与`20306`空白实证） | HUD 图标实机总览 P2（状态/减CD/货币/皇冠/榜单，`48×48`清晰度） |
|---|---|
| ![HUD 图标总览 P1](assets/blade100-selection/hud_icons_probe.png) | ![HUD 图标总览 P2](assets/blade100-selection/hud_icons_probe_p2.png) |

> **待用户拍板 5**：`Blade100_FX` 采用 **克制竞技风（方案 A）** 还是 **高饱和炫酷风（方案 B，需限缩 `official://effect/4368` / `official://effect/3103` 缩放）**？以及本期按 **仅落 P0** 还是 **P0+P1 一次性全量落地**？

---

## 6. R5：环境清理与红线合规自检

| 核查项目 | 实测结果 | 判定 |
|---|---|---|
| 临时 3D 场景单位清理 | 已删除 `__Stage2_AssetProbe_TMP__` 及全部临时探针单位，`World:GetDescendants()` 精确恢复至基线 **`399`** | **通过** |
| 既有场景节点完整性 | `蛋仔：试玩出生点`、`出生点`、`_tmp_def`、`RareIce_Effect_432`、`Arena_Visual`、`Arena_Physics` 全部核验为 `true` | **通过** |
| 临时 EUI 节点清理 | 已删除 `__Stage2_EuiProbe_TMP__` 并退出 EUI 编辑器，`EUIService:GetDescendants()` 恢复初始 **`2`** 个画布（`画布0`、`结算画布（退出前展示）`），`IsInEUIEditMode() = false` | **通过** |
| 编辑器状态与相机还原 | 已执行 `play stop` 与 `CameraService:ResetCamera()`，`$CLI --editor-instance 19859 status --json` 返回 `edit_mode=true, in_game_runtime=false, editor_state="idle"` | **通过** |
| 正式代码/配置只读红线 | 本轮资产验证未修改任何 `server/`、`client/`、`common/`、`data/`、`tools/`、`tests/`、`eggy.json` 文件，仅新增本报告及 `docs/assets/blade100-selection/` 实机截图（注：工作区内若存在并行前端 UI 迭代变更非本资产选型任务产生） | **通过** |
