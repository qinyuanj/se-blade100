# 开发工作流

修改仓库 CLI、运行测试或在仓库与编辑器宿主之间同步前，阅读本文。

## 工具链

本仓 CLI 仅支持 Windows，必须在仓库根运行，统一使用：

- Lua 5.4.6
- LuaRocks 3.12.2
- Busted 2.3.0-1
- LuaFileSystem 1.9.0-1
- dkjson 2.11-1
- Windows 自带 `robocopy.exe`（仅 deploy 需要）

本地安装：

```powershell
luarocks --local install busted 2.3.0-1
luarocks --local install luafilesystem 1.9.0-1
luarocks --local install dkjson 2.11-1
```

确保 `%APPDATA%\luarocks\bin` 在 `PATH` 中。公开命令只有 `test`、`deploy`、`sync`，参数以以下命令为准：

```powershell
lua tools/cli.lua --help
lua tools/cli.lua <子命令> --help
```

## 编辑器宿主

`deploy` 与 `sync` 共用编辑器宿主定位，仓库不提供隐式默认宿主。按以下优先级解析当前地图的 `LuaSource_<地图名>` 绝对路径：

1. 环境变量 `EGGY_WORKSPACE`（非空时优先）：
   ```powershell
   $env:EGGY_WORKSPACE = "D:/path/to/LuaSource_<地图名>"
   ```
2. 仓库根本地配置文件 `.eggy-workspace`（已被 `.gitignore` 忽略，不提交进仓库）：单行写入绝对路径，支持正/反斜杠，自动忽略空行、首尾空白与 `#` 注释行。

两者都未设置、为空或填写了相对路径都是用法错误（退出码 2）。仓库根与宿主目录分开管理；宿主 `eggy.json` 含本机绑定信息，不复制进仓库，仓库根的 `eggy.json` 只保留地图模式配置。

## deploy：仓库到宿主

```powershell
# 默认：只预览新增、修改、删除与未变项
lua tools/cli.lua deploy

# 应用不含删除的计划
lua tools/cli.lua deploy --apply

# 应用包含删除的计划
lua tools/cli.lua deploy --apply --allow-delete

# 只清理仓库拥有的宿主三端条目，不复制、不做编辑器收尾
lua tools/cli.lua deploy --clean
lua tools/cli.lua deploy --clean --apply --allow-delete
```

部署范围仅为 `client/`、`common/`、`server/` 根下的一级条目，包括各端 `packages/`。宿主三端之外的 `eggy.json`、`data/`、`unit_scripts/` 等内容不属于部署范围。

计划含删除而缺少 `--allow-delete` 时，命令退出 2，并在任何镜像、清理或编辑器 push 之前停止。编辑器地图中的三端删除候选也在磁盘写入前预检。宿主日志清理同样只在已授权删除时执行。

正常 apply 使用 `robocopy /MIR`，随后依次执行 `code validate`、必要的 `code push` 与 `code diff` 复核。`editor-cli` 缺失、宿主未绑定或地图未打开时会跳过编辑器收尾，退出码仍为 0，但末行是：

```text
editor_verified=false reason=<原因>
```

只有 `editor_verified=true` 才表示编辑器内代码已校验并同步。

## sync：宿主到仓库

```powershell
# 默认：只预览
lua tools/cli.lua sync

# 应用不含删除的计划
lua tools/cli.lua sync --apply

# 应用包含删除的计划
lua tools/cli.lua sync --apply --allow-delete
```

回同步范围是 `EggyAPI.lua`、`EggyEditorAPI.lua` 和整个 `data/`。不回灌 `eggy.json` 或三端 `packages/`。文本行尾统一为 LF，二进制内容保持不变，未变文件不重写；任何来源缺失都会整体失败，不产生部分写入。

`data/.gitkeep` 只用于跟踪空目录，不参与比较或删除。`EggyEditorAPI.lua` 是本地生成物，继续由 `.gitignore` 排除。

## 测试

```powershell
lua tools/cli.lua test fast
lua tools/cli.lua test full
```

- `fast`：离线单元测试与真实 CLI 帮助入口测试。
- `full`：`fast` 加 `tests/native/slow/` 的 transport 测试。
- transport 测试使用临时假仓库、临时宿主、真实 Lua 子进程和真实 `robocopy`，不读取或修改真实宿主，不连接编辑器。
- `--jobs N` 可并行 fast 文件；slow 段始终串行。`--compact` 只压缩成功输出，不隐藏失败。
- 裸 `busted` 等同 full；日常推荐通过 CLI 运行。

GitHub Actions 在 Pull Request 与 `main` push 时运行 full 和全部 Lua 文件的 `luac -p` 语法检查；纯 Markdown 与 `docs/` 变更不触发。CLI 帮助由 full 中的真实入口测试覆盖。CI 使用 `windows-latest`，按上述固定版本缓存 hererocks 工具链，仅缓存未命中时安装；不使用工具链 Release，不执行真实 deploy/sync，也不需要编辑器凭据。

## 退出码

| 退出码 | 含义 |
|---|---|
| 0 | 成功；dry-run 成功也属于此类 |
| 1 | 业务失败、测试失败或编辑器收尾失败 |
| 2 | 用法错误、未知参数或缺少删除授权 |
| 3 | `busted` 或 `robocopy` 等外部工具不可用 |

## 迁移来源

CLI 迁移自 `se-fish` 2026-12-03 的当前工作树，包含当时尚未提交的 `deploy_plan.lua` 修改。本仓只保留 `deploy`、`sync`、`test` 及其必要依赖，并采用 [ADR-0001](../adr/0001-safe-synchronization.md) 的显式写入与删除授权模型。
