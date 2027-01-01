---
status: accepted
---

# 0005：关闭引擎原生头顶显示并以自定义场景名牌作为头顶名牌唯一真源

引擎 `EggyUnit` 的 `BaseController` 默认开启原生头顶名称与血条显示（`DisplayDistanceType = Viewer`），而本工程将虚拟单位的 `EggyUnit.Name` 固定为 `Bot_<uid>` / `Dummy_<uid>` 内部标识以供容器扫描与兜底寻址，业务**显示名**则通过 `B_DisplayName` 属性与排行榜协议下发；与此同时，客户端在 `killStreak >= 1` 时又额外挂载 `EUISceneNode` 连杀牌，导致有连杀角色头顶出现双名叠加、0 连杀 **AI 蛋仔** 露出内部 `Bot_...` 名称，且引擎侧保底血量（`ctrl.Health >= 1`）也与真实业务血量不一致。故决定全局关闭所有角色控制器的引擎原生头顶显示（`DisplayDistanceType = None`、`HPBarShowMode = None`），保留虚拟单位 `EggyUnit.Name` 内部稳定标识不变，统一由客户端 `EUISceneNode` 读取 `B_DisplayName` 独占承载**头顶名牌**：其他存活蛋仔 `0` 连杀起常显显示名，本地玩家 `0` 连杀隐藏、`>= 1` 连杀起显示 `显示名 [连杀]`，`>= 5` 连杀切换**红名**样式，**阵亡**后隐藏。

补充（#239）：原生头顶名称与血条的全局关闭策略不变；`头顶名牌` 仍是不含血条的**唯一身份名牌**。为让玩家在命中对手后追踪真实战斗生命，允许在名牌附近（或本地 0 连杀无名牌对手的原名牌位置附近）挂接独立的**受击血条**场景节点：它只绘制生命比例、不含名称文本，不取代也不复用身份名牌文本牌。血条比例只读取服务端由 `B_Health` / `B_MaxHealth` 同源计算的单一原子比例属性 `B_HealthRatio`（真源仍为战斗生命属性），绝不读取带 `>= 1` 保底的引擎 `Controller.Health`；由 `player_hit` 受击事件创建与刷新计时，本人击中者优先且不受 15 米限制，其余目标仅 15 米内可见，同屏最多 6 条，末次受伤 3 秒后渐隐、再受伤重置计时，可见期间随属性同步立即反映治疗与生命上限变化，**阵亡**、离场与跨命立即销毁，复活后旧命受击重放不会重建或覆盖当前命血条。

补充（#236 第四轮，替代第三轮版本配对）：受击血条只绘制比例、不显示 HP 数字，而 SE 属性跨键复制无顺序保证，双键加版本号在客户端也无法可靠拼回同一拍数据。因此服务端在 `Protocol.pack_player_attrs` 中由战斗生命 `hp / maxHp` 同源计算单一原子比例 `B_HealthRatio`（上限无效时写 `0`，比例收敛在 `0..1`），经 `host.sync_player` 与其他属性一样按值变化写入（不强写同值通知，同时保留 `B_Health` / `B_MaxHealth` 供兼容消费，移除 `B_HealthVer` 配对触发器）。客户端 `world_port` 直接缓存该单一回调值（`value == nil` 时只回读该键自身 `GetAttribute("B_HealthRatio")`），不完整订阅回退路径每帧直接读取同一键；单键内部 FIFO 与同值不重发语义天然保证旧比例不会覆盖新比例，也无需因 `B_MaxHealth` 不变而停更。`BladeRenderer` 只读缓存中的 `B_HealthRatio` 并做 `0..1` 数值范围校验，不再暂存或拼对 `hp`/`maxHp`；跨命安全继续由单键 FIFO、`B_LifeId` 缓存清理/换角色清缓存与受击事件 `event.lifeId` 门控（新命重建受击记录清 `lastSelfHitAt`）保证。

## Considered Options

1. **保留引擎原生名牌并将 `EggyUnit.Name` 直接改为中文显示名，自定义牌只画连杀数字**
   - **否决原因**：① 破坏 `Bot_<uid>` / `Dummy_<uid>` 在容器发现、`is_bot_name` 兜底识别与调试排障中的稳定寻址标识职责；② 原生名牌无法统一承载“本地玩家 0 连杀免遮挡隐藏、1 连杀起同排展示连杀数、5 连杀整体切换红名放大字号”，仍会残留双层排版错位与引擎保底血条失真风险。
2. **关闭引擎原生头顶名称与血条，升级客户端 `EUISceneNode` 为唯一头顶名牌（已采纳）**
   - **采纳原因**：`B_DisplayName` 与排行榜、战斗播报共用 `playerState.name` 单一真源；同一 `userId` 在 0 连杀、普通连杀与红名之间原地复用场景文本节点更新字号与颜色，既根除双名叠加与 `Bot_...` 暴露，又避免连杀跳变时的节点频繁销毁重建。身份名牌继续独占文本标识职责，受击血条作为无文本的独立比例图层挂接在名牌附近，不引入第二块身份牌。
3. **为展示受击生命而重新开启引擎原生血条，或让名牌文本牌兼任常驻血条（否决）**
   - **否决原因**：引擎原生血条读取 `Controller.Health`（业务血量归零后仍保底为 1），且无法表达“本人击中优先、15 米范围、六条上限、3 秒渐隐”与跨命重放隔离规则；常驻或文本牌内嵌血条则会改变唯一身份名牌的显隐语义并造成多人无受击时的头顶遮挡。

## Consequences

- 服务端角色配置（`configure_character`）与客户端角色跟踪侧双端将 `Controller.DisplayDistanceType` 与 `HPBarShowMode` 设为隐藏；虚拟单位 `EggyUnit.Name` 保持 `Bot_<uid>` / `Dummy_<uid>` 不变。
- `PresentationRules.derive_player_presentation` 区分本地玩家与他人视角的名牌显隐（他人存活即显，本地存活且 `killStreak >= 1` 才显），视距维持 `CLIENT_VIEW_DISTANCE`（`60m`）自动距离剔除；身份名牌自身不内嵌血条，受击血条独立于身份名牌显隐规则，由 `BladeRenderer` 按受击事件与生命属性驱动。
- 视距内同屏存活角色常驻单标签 `EUISceneNode`，须按标量脏检更新文本与配色，仅在角色阵亡、离场或目标失效时按 `Visible = false -> RemoveFromParent() -> Destroy()` 契约回收；受击血条节点同样遵循先隐藏子节点与根节点、再 `RemoveFromParent()`、最后显式 `Destroy()` 的销毁契约，不得残留浮空。
