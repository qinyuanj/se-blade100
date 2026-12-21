---
status: accepted
---

# 0005：关闭引擎原生头顶显示并以自定义场景名牌作为头顶名牌唯一真源

引擎 `EggyUnit` 的 `BaseController` 默认开启原生头顶名称与血条显示（`DisplayDistanceType = Viewer`），而本工程将虚拟单位的 `EggyUnit.Name` 固定为 `Bot_<uid>` / `Dummy_<uid>` 内部标识以供容器扫描与兜底寻址，业务**显示名**则通过 `B_DisplayName` 属性与排行榜协议下发；与此同时，客户端在 `killStreak >= 1` 时又额外挂载 `EUISceneNode` 连杀牌，导致有连杀角色头顶出现双名叠加、0 连杀 **AI 蛋仔** 露出内部 `Bot_...` 名称，且引擎侧保底血量（`ctrl.Health >= 1`）也与真实业务血量不一致。故决定全局关闭所有角色控制器的引擎原生头顶显示（`DisplayDistanceType = None`、`HPBarShowMode = None`），保留虚拟单位 `EggyUnit.Name` 内部稳定标识不变，统一由客户端 `EUISceneNode` 读取 `B_DisplayName` 独占承载**头顶名牌**：其他存活蛋仔 `0` 连杀起常显显示名，本地玩家 `0` 连杀隐藏、`>= 1` 连杀起显示 `显示名 [连杀]`，`>= 5` 连杀切换**红名**样式，**阵亡**后隐藏。

## Considered Options

1. **保留引擎原生名牌并将 `EggyUnit.Name` 直接改为中文显示名，自定义牌只画连杀数字**
   - **否决原因**：① 破坏 `Bot_<uid>` / `Dummy_<uid>` 在容器发现、`is_bot_name` 兜底识别与调试排障中的稳定寻址标识职责；② 原生名牌无法统一承载“本地玩家 0 连杀免遮挡隐藏、1 连杀起同排展示连杀数、5 连杀整体切换红名放大字号”，仍会残留双层排版错位与引擎保底血条失真风险。
2. **关闭引擎原生头顶名称与血条，升级客户端 `EUISceneNode` 为唯一头顶名牌（已采纳）**
   - **采纳原因**：`B_DisplayName` 与排行榜、战斗播报共用 `playerState.name` 单一真源；同一 `userId` 在 0 连杀、普通连杀与红名之间原地复用场景文本节点更新字号与颜色，既根除双名叠加与 `Bot_...` 暴露，又避免连杀跳变时的节点频繁销毁重建。

## Consequences

- 服务端角色配置（`configure_character`）与客户端角色跟踪侧双端将 `Controller.DisplayDistanceType` 与 `HPBarShowMode` 设为隐藏；虚拟单位 `EggyUnit.Name` 保持 `Bot_<uid>` / `Dummy_<uid>` 不变。
- `PresentationRules.derive_player_presentation` 区分本地玩家与他人视角的名牌显隐（他人存活即显，本地存活且 `killStreak >= 1` 才显），视距维持 `CLIENT_VIEW_DISTANCE`（`60m`）自动距离剔除；角色头顶统一不显示血条。
- 视距内同屏存活角色常驻单标签 `EUISceneNode`，须按标量脏检更新文本与配色，仅在角色阵亡、离场或目标失效时按 `Visible = false -> RemoveFromParent() -> Destroy()` 契约回收。
