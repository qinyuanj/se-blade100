# UML Viewer

生成或刷新 UML、运行 CRAP/DRY/mutation，或修改 `policy.edn` / `uml-quality.json` 前阅读本文。工具链使用 Windows x64，并从仓库根运行。

## 模型范围

`policy.edn` 是模型来源的唯一配置：以 `client`、`common`、`server` 为命名空间根，启用层次化展示。三个 `packages` 目录属于默认模型，用于查看核心业务能力。

默认模型聚焦运行时代码。`tools/`、`tools/sim/blade100_sim.py`、`tests/`、`data/` 和 `EggyAPI.lua` 不在当前策略中；编辑器 API 作为外部边界理解。当前策略不声明 `:levels`，目录与命名空间是唯一分组依据。

IR 输出为 `docs/uml/se-blade100.edn`。修改源码或 `policy.edn` 后重新生成；生成文件由工具维护。

## 质量范围

`uml-quality.json` 与模型范围有意不同：`server/_trigger` 和三个 `packages` 目录只参与 UML 展示，不参与 CRAP、DRY 或 mutation。质量结果因此只反映配置实际包含的入口代码，不能代表 packages 的质量。

当前 `tests/native` 主要覆盖 `tools/` 与 CLI，没有加载真实运行时 packages。覆盖率、CRAP 和 mutation 结果应按这个测试边界解读。质量检查是本地报告，不是 CI 门禁。

## DSH 操作

依次调用工具，并在每次质量调用返回后再开始下一次：

1. `uml_crap`：标准整树检查，省略 `targets`。
2. `uml_dry`：重复结构检查，阈值由 `uml-quality.json` 管理。
3. 两项结果均为 `validResult: true` 后调用 `uml_ir`。
4. `uml_ir` 成功后调用 `uml_display`，显式传 `path: "docs/uml/se-blade100.edn"`。若查看器未自动发现新图，重新运行 `uml_ir` 后再使用该显式路径。

任一质量结果为 `validResult: false` 时，记录其 `reason` 与实际退出码，修复对应配置或工具问题，再从质量检查开始。只有有效的最新质量结果和成功的 IR 才能进入后续步骤。

### Mutation

`.busted` 的 `mutate` lane 复用 `tests/native` 的直接文件，并通过 `recursive = false` 与 slow 测试隔离。它仅供 Viewer 按需调用；项目 CLI 的公开测试任务仍为 `fast` 和 `full`。

调用 `uml_mutate` 时，将本次所有目标文件放在同一个 `targets` 数组中，共享一次覆盖率运行和基线。目标必须属于 `uml-quality.json` 声明的质量范围。

本机 mutation 依赖 Lua 5.4、Busted、LuaCov、`cluacov` 和 `luacov-reporter-lcov`。这些依赖不属于当前 CI 工具链。

## 本地产物

`docs/uml/`、`.metrics/`、`target/` 和 `/.toolcache/` 都是可重新计算的本地内容，已由 `.gitignore` 排除。每个工作树从自己的源码与配置生成产物。

## 故障排查

- **质量结果无效**：使用工具返回的 version-1 记录定位 `reason` 和退出码；快照文件不能替代该记录。
- **策略或范围变更**：同时检查 `policy.edn` 的模型范围与 `uml-quality.json` 的质量范围，保留两者有意不同的边界。
- **图未刷新**：先取得有效质量结果，再成功运行 `uml_ir`，最后按上述显式路径运行 `uml_display`。
