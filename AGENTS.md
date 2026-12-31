# se-blade100

- 运行时代码：`common/`（纯 Lua 零引擎依赖）、`server/`、`client/`；工具链：`tools/`。
- 仓库 CLI 与测试（Windows 仓库根）：`lua tools/cli.lua --help`、`lua tools/cli.lua test fast` / `full`。
- 机械契约检查见 `tests/native/repo_contracts_test.lua`。

## CI 门禁

普通代码 PR 跑 `luac -p`、`luacheck . --no-color --codes` 和部署、同步传输回归。仅改 Markdown 或 `docs/` 时沿用路径豁免。
为 PR 添加 `ci-full` 标签，或在 Actions 的 `test` 选择分支手动运行全量。主线代码推送及每天 18:13 UTC 也跑 `lua tools/cli.lua test full --compact`。夜间失败只报告，不阻塞发布。

## Agent skills

### Issue tracker

GitHub Issues on `qinyuanj/se-blade100` (via `gh` CLI). See `docs/agents/issue-tracker.md`.

### Triage labels

Default five canonical roles (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context (`GLOSSARY.md` at repo root + `docs/adr/`). See `docs/agents/domain.md`.

## 编辑器与 UI 开发补充约定

以下约定来自 2026-12-16 的本地实践，记录在仓库指令中；`eggy-se-editor-cli`、`eggy-se-ui-dev` 等团队技能保持团队仓原样，不覆盖技能文件。

### 试玩、截图与分辨率

- `play start` / `play restart` 成功只确认启动请求已提交。必须轮询 `$CLI status --json` 到 `in_game_runtime=true`，再等待约 3 秒待 Lua `space` 就绪后才注入运行时代码；过早 `exec` 会报 `game VM not running`。
- `play stop` 成功后必须轮询到 `edit_mode=true`、`in_game_runtime=false`、`editor_state=idle`，再执行下一次编辑或启动。`play_session` 可能保留最近一次试玩会话 ID，不能用它是否为空判断当前是否在试玩。
- 预览分辨率只能在编辑模式切换，启动试玩后无法更改。多分辨率验收按「编辑模式切分辨率 → `play start` → `screenshot game` → `play stop` 回编辑模式」循环。
- `screenshot game` 要求编辑器窗口在前台且非最小化，否则触发 `FRAME_NEAR_BLACK`。

### 向量与颜色

- 传给引擎 API 与 EUI 节点属性的向量和颜色使用 `Vector2.New` / `Vector3.New` / `Color.New`；纯 Lua 离线配置表可保留 `{ r, g, b, a }` 并在边界适配器统一转换。

### EUI 踩坑补充

- 销毁 `EUISceneNode`：先设子 label 与 root `Visible = false`，再 `RemoveFromParent()` 并显式调用 `Destroy()`。只调 `RemoveFromParent() + Release()` 会让 3D 头顶文本永久残留浮空，不随玩家阵亡消失。
- `EggyUnit:SetScale` 必须传 `Vector3.New(s, s, s)`，不要传三个数字，否则运行时报 `attempt to index a number value (local 'scale')`，体型缩放失效。
