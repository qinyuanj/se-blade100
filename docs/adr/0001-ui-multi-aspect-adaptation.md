---
status: amended
---

# 0001：多画幅 UI 适配架构（已按 #52 实机探针降级为纯 Lua 原地更新）

> **状态说明（Issue #52 实机门禁触发降级）**：2026-12-10 在蛋仔状态同步（SE）编辑器实机试玩中完成动态节点先验探针后，确认动态创建节点的声明式 `AdaptMode` 在运行期切换比例及自由比例拖拽窗口时**不联动**（`EuiManager:GetRootNode().Size` 永久停留在启动瞬间旧值，且中转容器改 `Size` 亦存在跨帧异步延迟与 `AnchorX/YAdaption` 百分制陷阱）。据此正式触发本 ADR 预留的降级门禁：**从「混合分层」平滑降级为方案 2「纯 Lua `UiLayout` 原地更新坐标与尺寸（需要时可安全复用容器 `Scale`）」**，后续 #53~#59 统一按纯 Lua 原地更新实施。

蛋仔状态同步（SE）编辑器的目标画幅横跨 `4:3` iPad、`16:10` 安卓平板、`16:9` 非全面屏、`19:9` / `20:9` 全面屏以及可实时拖拽的「自由比例」。原设计拟采用「声明式 `Adapt` 管锚定 + Lua 管缩放与约束」混合分层架构，并明确要求在编码前先通过编辑器实机探针验证 `World:CreateUnit` 动态节点的 `AdaptMode` 与容器 `Scale` 联动及 `HitTest` 准确性；若引擎运行期存在限制，则平滑降级为纯 Lua `UiLayout` 原地更新坐标与尺寸。

## Considered Options

1. **纯声明式 `Adapt`（不介入 Lua 重排）**
   - **否决原因**：引擎声明式约束仅支持单侧定距与双侧拉伸（比例定位不等于比例缩放），无法在 `4:3` 窄屏下同步缩小字号与组件尺寸、无法表达带 `min/max` 上下限的底部血条与复活商城宽度，也无法完成榜首追踪箭头对左下摇杆与右下跳跃键凹角的几何裁剪；且实机探针进一步证实其在运行期切比例时不随 `GetDeviceResolution()` 联动。
2. **完全放弃声明式，纯 Lua `UiLayout` 原地更新全部坐标与尺寸**（**#52 探针触发降级后已采纳**）
   - **采纳原因**：① 完全绕开 SE 引擎运行期 `rootNode.Size` 僵死与动态节点 `AdaptMode` 跨帧异步延迟缺陷；② 离线纯 Lua 单元测试可 100% 确定性校验全画幅零重叠、安全区与状态保留，无需手写模拟引擎 `Adapt` 隐式布局引擎；③ 经实机 `20:9` 五点角标与 `HitTest` 扫测验证，直接按 `EuiManager:GetDeviceResolution()` 写入 `Position`/`Size` 无裁剪无偏移，且容器 `Scale != 1` 下 `HitTest` 与视觉包围盒精确吻合。
3. **混合分层（声明式管区域锚定/铺满 + Lua 管跨档缩放/弹性上限/复杂避让）**（原首选，**因 #52 实机门禁未通过已降级退出**）
   - **退出原因**：实机探针证实挂在 `rootNode` 下的动态 `AdaptMode` 节点在试玩中切换比例或自由比例 Resize 窗口时完全不联动；若为维持声明式而额外引入 Lua 手控中转画布 `Size`，既无法省去帧循环监听 `GetDeviceResolution()`，又引入跨帧延迟、`AnchorX/YAdaption` 百分制 (`0~100`) 歧义与双写冲突风险，工程收益为负。

## 实机探针验证记录（Issue #52）

- **实验环境**：SE 编辑器 `v0.21.11`（`mode=se`），地图《百人转刀大比拼》，通过编辑时 `GameViewService:SetViewRatio` 切换 5 个固定预设与 `free`，并在 `free` 模式下直接调整编辑器主窗口尺寸（`1872×1080 → 1280×820`）。
- **关键实测结果**：
  1. **`rootNode.Size` 运行期僵死**：以 `4:3` 冷启动时 `rootNode.Size == GetDeviceResolution() == (1920, 1441)`；运行期无论热切至 `16:10`/`16:9`/`19:9`/`20:9` 还是自由比例拖拽窗口（`dr` 实时更新为 `1920×1200` / `1921×1080` / `2281×1080` / `2404×1080` / `1920×1413`），`rootNode.Size` 均永久保持 `(1920, 1441)` 不变，挂在其下的 `full`/`centerScaled`/`trScaled`/`brPct` 动态 `AdaptMode` 节点纹丝不动。
  2. **中转父容器改 `Size` 的延迟与单位陷阱**：建后设置 `AdaptMode` 首帧 `Size=(0,0)` 或停在旧坐标，需等待多帧才异步刷新；且 `AnchorX/YAdaption` 单位实为 `0~100` 百分数（传入 `0.5` 会定位到 `0.5%` 处）。
  3. **`HitTest` 与缩放精确匹配**：父容器 `Scale=(0.833, 0.833)` 时，居中/偏心/贴角三类测试按钮经 1px 步进扫测，`HitTest(worldPos)` 命中盒与 `ConvertToWorldPosition` 视觉包围盒一致（误差 `< 1px`），无热区偏移。
  4. **纯 Lua 定位无裁剪**：在 `rootNode.Size=(1920, 1441)` 僵死、当前 `dr=(2404, 1080)`（`20:9`）时，纯 Lua 按 `dr` 将 5 枚 `EUIImage` 标记放到四角与中心，实机截屏 5 点全准，未受 `rootNode.Size` 截断或偏移。

## Consequences

- **全量纯 Lua 原地重排**：战斗 HUD、复活商城、人屠榜/复活榜弹窗与 GM 面板统一在 `Init` 阶段缓存全部需重排节点句柄，在运行期 `EuiManager:GetDeviceResolution()` 变化时通过 `Relayout(sw, sh)` 同步、原地更新 `Position`/`Size`/`FontSize`（及可选的 `Scale`），保持零新建（`CreateUnit == 0`）、零查找（`FindFirstChild == 0`）与运行期交互状态完整保留。
- **禁止动态节点依赖 `AdaptMode`**：动态创建的 UI 节点不再启用或依赖引擎声明式 `Left/Right/Top/BottomAdaptMode`、`AnchorX/YAdaptMode` 驱动屏幕级布局，彻底杜绝引擎隐式拉扯与跨帧延迟。
- **保留逻辑区域分组与双轴数学模型**：`UiLayout` 仍按功能区（底部血条/刀阵、右上迷你榜/属性、右下道具栏、顶部事件横幅、复活商城、排行榜弹窗、GM 抽屉、榜首追踪箭头）组织布局快照，采用统一双轴缩放公式与 #52 实机校准的原生 CoreGui 安全区包络。
- **离线测试直接验证真实几何**：纯 Lua 单元测试无需模拟引擎 `AdaptMode` 求值器，直接基于 `UiLayout.Compute(sw, sh)` 与各视图 `Relayout(sw, sh)` 写入的真实 `Position`/`Size` 校验全画幅零重叠、安全区与状态保留契约。

## 动态 UI 原地重排清单（Relayout 登记）

以下本轮新增或经 `tests/native/repo_contracts_test.lua` 机械扫描的动态 UI 模块统一遵循纯 Lua `UiLayout` 原地重排，禁用 `AdaptMode` 与容器级 `set_scale`：

- `client/hud/ui_hud_view.lua`（战斗 HUD 总视图与画幅切换入口）
- `client/hud/hud_survival_section.lua`（底部生存同心环、血条与重铸区）
- `client/hud/hud_stats_section.lua`（右上属性入口、展开网格与属性加号详情/报价）
- `client/hud/hud_item_miniboard_section.lua`（左上 `人屠榜 Top3`、道具槽与左上原生帽/日志图标局部避让）
- `client/hud/hud_feedback_arrow_section.lua`（受击方向反馈与跳字）
- `client/hud/hud_tutorial_section.lua`（新手教学横幅、保护倒计时、重学与双招情境提示）
- `client/hud/hud_skill_section.lua`（右下双招圆钮、冷却遮罩秒数与键位徽标）
- `client/ui_kit/price_display.lua`（商城与详情商品报价行原地布局）
- `client/menus/ui_respawn_shop_view.lua`（复活商城面板、减时卡与详情弹窗）
- `client/menus/ui_leaderboard_view.lua`（人屠榜/复活榜弹窗）
- `client/devtools/gm/ui_gm_panel.lua`（GM 面板抽屉）

补充左上原生避让：Studio 左上第二列原生“帽子/日志”圆形图标实测逻辑包络超出早期 `nativeBarW`（`168*coreScale`）估算，新增 `zones.topLeftHat` 局部包络；`人屠榜 Top3` 顶缘下移到该包络底缘之下并保持左栏原横向走廊，面板第 2/3 行、`Top3` 入口按钮、教学提示与中央播报均与其零重叠。
