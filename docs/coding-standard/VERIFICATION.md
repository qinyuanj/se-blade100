# CODING_STANDARD.md 验证记录

日期：2026-12-18。验证对象为根目录 `CODING_STANDARD.md`、`docs/coding-standard/` 原型及 `tests/native/repo_contracts_test.lua` 新增契约。本文只记录可由本仓文件、提交、PR 审查或本地实验复查的证据，不采用外部 Lua 风格指南作为规则来源。

## 1. 治理决策与落地状态

| 事项 | 用户决定 | 落地结果 |
| --- | --- | --- |
| 接入方式 | 1C | 仅保留根目录 `CODING_STANDARD.md`；未修改 `AGENTS.md`，未添加复数名指针文件。 |
| 阻断口径 | 2A | 硬违规阻断合并；C 区、MECH-4 与 Fowler 气味只作判断项。 |
| 工具接入 | 3A | 原 MECH-1/MECH-3 已迁为 A-17/A-18 契约；MECH-2/MECH-4 继续由审查原型执行。未修改正式 CI 配置。 |
| 存量清理 | 4B | 最终 diff 清理 34 个测试文件中的 95 个标题，另清理 3 条注释；扫描基线归零。 |

没有遗留待决定的治理选项。

## 2. 规则到本仓证据的映射

### A 区：现有工具强制

- **A-1/A-2**：`.github/workflows/test.yml:65-77`，全仓 `luac -p` 与 `lua tools/cli.lua test full --compact`。
- **A-3~A-16**：`tests/native/repo_contracts_test.lua` 的 16 组既有契约，覆盖确定性随机源、分层与零引擎全局、SE 渲染/资产、标识符和玩家文案禁用词、原生状态、工程配置、协议字段保真、公开表面、目录边界、spoke 白名单与旧命名扫描豁免。
- **A-17（原 MECH-1）**：提交 `377f9b6` 记录 `code validate --strict` 报告 `sandbox forbids 'os' library`；`tools/editor_finalize.lua:185-201` 将严格校验用于部署前检查；引擎沙箱文档列出 `os/io/package/debug` 裁剪。正式断言见 `repo_contracts_test.lua:1775-1790`。
- **A-18（原 MECH-3）**：`.gitattributes:2` 固定 `eol=lf`；既有 spoke 契约已禁 CR/BOM。正式断言见 `repo_contracts_test.lua:1792-1800`，豁免 `server/_trigger/**` 与上游 `packages/**`。
- **A-17/A-18 负例**：`repo_contracts_test.lua:1802-1831` 覆盖四个库、`require`、注释/字符串屏蔽、BOM、CR/CRLF 与豁免路径。

### B 区：审查时机械检查

- **MECH-2**：PR #137 的注释术语硬违规、PR #121 的测试描述术语硬违规、PR #122 初版用例名在 `0a50d24` 的返工。检查 `it/describe` 标题与 Lua 注释，弥补 A-6/A-14 不覆盖这些位置的空白。
- **MECH-4**：`.agents/rules/teamai-context.md:17` 与 PR #169 审查。因 CLI 示例等天然例外，只提示、不阻断。

### C 区：只能判断性审查

| 规则 | 主要本仓证据 |
| --- | --- |
| JUD-1 单一真源与分层归属 | PR #169、#125、#120、#137、#119、#163 的重复实现与归属返工。 |
| JUD-2 热路径零临时分配 | ADR-0003 零分配红线；PR #120、#147、#169 复审的分配回归与修复。 |
| JUD-3 注释政策 | PR #169 误删 `spatial_topology.lua` 文件头引擎硬约束后于 `0794d08` 恢复；PR #117/#29 注释清理基线。 |
| JUD-4 ADR 同步 | `docs/agents/domain.md:47-51`；ADR-0001~0004；PR #118/#137 的 ADR 修订。 |
| JUD-5 测试有效性与确定性 | PR #163 类型过滤漏检、PR #121/#118/#137 断言问题、PR #147 无序 `pairs`、PR #122 中间档断言返工。 |
| JUD-6 术语与命名 | `GLOSSARY.md`、`docs/agents/domain.md:41-45`；PR #137/#121/#163/#169/#118。 |
| JUD-7 公开 Seam 与信息隐藏 | PR #147 只读快照、PR #121/#122 拆 test-only seam、PR #169 零消费注入钩子清理。 |
| JUD-8 死代码与重构残留 | PR #163/#118/#147/#125/#169 的死字段、死参数与无消费抽象。 |
| JUD-9 魔数与配置真源 | PR #137/#169/#118/#125 的阈值、坐标、时间窗与重复常量返工。 |
| JUD-10 UI 原地重排 | ADR-0001 实机探针与降级决策；`repo_contracts_test.lua` 的 UI 扫描；PR #125。 |

每条 C 区规则在 `CODING_STANDARD.md` 中均有适用范围、例外和具体审查问题，不能只凭气味名称定性。

## 3. 原型与负例结果

### 早期干净/注入副本

- `osio`：干净副本 0 命中；注入 `os.time()` 与 `io.open` 后 2/2 命中。
- `glossary2`：朴素子串方案会对“传送符/刀耐久”和 ADR 历史讨论产生大量误报；加入已批准术语嵌套豁免并排除 ADR 后，注入的 4 类历史违规全部命中，合法句 0 误报。
- `titles`： diff-only 模式在 `8835b92` 对 `334a725` 检出“自动复活”，在修复提交 `0a50d24` 上该违规消失。
- `crlf`：干净副本 0 命中；单文件注入 CRLF 后 1/1 命中。
- `commentlang`：干净副本仅命中一个 CLI 示例例外；注入英文注释后新增 1/1 命中。
- 热路径词法启发式在干净 HEAD 报出 10 个函数、24 个分配样点，包含低频与冷路径，证明不能可靠机械定级，因此保留为 JUD-2 判断项。

### 本轮修正的漏报

初版“先屏蔽推荐词”会漏掉“保底重铸”“灵魂强化球”“0 刀重铸”等禁用长短语。现改为：先收集推荐词区间，仅豁免完全位于推荐词内部的禁用子串。专用夹具实测：

- 推荐词“重铸”“传送符”“强化”均 0 命中。
- “保底重铸”“传送”“灵魂强化球”“0 刀重铸”“死亡快照”均被检出。
- 单引号与跨行标题可检出；`require("io")` 可检出，字符串中的 `debug.traceback()` 不误报。
- 一次性清理前的真实基线因此从旧报告的 90 条标题命中修正为 **126 条标题命中、3 条注释命中**；清理后 `TITLES hits=0`、`GLOSSARY2 hits=0`。

### A-17/A-18 正式契约的隔离变异验证

在 `HEAD=f920a15` 的隔离 worktree 中复制本次契约与文档：

1. 干净副本：`19 successes / 0 failures / 0 errors`。
2. 在 `server/app/host.lua` 注入合法语法的 `os.time()`，并将 `client/app/bootstrap.lua` 转为 CRLF。
3. 结果：`17 successes / 2 failures / 0 errors`，失败项恰好是“SE 沙箱契约”和“文本格式契约”。首次把注入放在 `return` 后曾额外触发语法/加载失败，调整为首行合法注入后复验得到上述精准两项失败。
4. 变异 worktree 已删除。

## 4. /code-review 发现实验

在隔离副本中执行 3 组模拟来源搜索与 2 组直接读取原始 skill 的无提示搜索，共 5 组独立实验：

- **exp_A**：仅放单数 `CODING_STANDARD.md`。有提示与无提示代理均通过根目录列表发现并排为第一来源。
- **exp_B**：在 `AGENTS.md` 加一行指针。两条路径均可发现，但该方案未被用户选择，未落地。
- **exp_C**：添加复数名指针文件。可命中 skill 的复数文件名必选条款，但该方案未被用户选择，未落地。

结论：当前 `/code-review` 的“搜索所有标准来源”步骤在 5/5 实验中能找到单数文件；但 skill 明写复数 `CODING_STANDARDS.md`，所以不能把“文件存在”解释为所有未来审查路径都必然发现。按用户选择的 1C，保留单文件，并在标准中记录替换审查流程时需要重验这一风险。

## 5. 未参与规则提炼的历史盲测

盲测对象：PR #122 初版 `334a725..8835b92`（25 文件，+888/-2055）。客观对照为作者后续修复提交 `0a50d24`，其中包括恢复误删的 `RenderUnit PivotTo` / `.LocalPlayer` 契约守卫、把用例名“自动复活”改为“免费复活”、补回自适应子步中间档断言。

| 组别 | 结果 | 关键观察 |
| --- | --- | --- |
| 无标准 `blind-control` | 1 硬违规、14 判断项 | 命中用例名禁用词，但把误删引擎契约守卫当作墓碑清理，且漏掉中间档断言丢失。 |
| 初版标准 `blind-treatment` | 2 硬违规、11 判断项 | 命中引擎契约守卫与中间档断言，但初版只扫注释，漏掉测试标题禁用词。 |
| 修订标准 `blind-treatment-v2` | 2 硬违规、13 判断项 | 同时命中引擎契约守卫与标题禁用词；正确排除同句 `Character` 误报；完整引用规则编号。 |
| 同批复验 `blind-treatment-r2` | 3 硬违规、9 判断项 | 将同 hunk 中两项独立引擎约束拆分计数，核心命中一致；反馈已用于澄清计数粒度、契约删除三分法、测试自引用与公开 Seam 边界。 |

两轮复验均证明：标准能把泛化气味审查转为可引用规则的稳定判断，并减少“提交粒度大”“参数成群”等不符合本仓热路径/测试收敛目标的泛化噪音。

## 6. 最终验证与改动边界

- `lua tools/cli.lua test fast --no-cache -- tests/native/repo_contracts_test.lua`：**19/19**。
- `lua tools/cli.lua test fast --no-cache --compact`：**599/599**。
- `lua tools/cli.lua test full --no-cache --compact`：**621/621**。
- CI 同范围 `luac -p`：**201 个 Lua 文件全部通过**；`git diff --check`：通过。
- `prototype_check.lua . titles`：**0**。
- `prototype_check.lua . glossary2`：**0**。
- `prototype_check.lua . osio`：**0**。
- `prototype_check.lua . crlf`：**0**。
- 逐行 diff 检查：除契约测试新增规则外，`tests/unit` 只有标题与指定注释变化；生产目录唯一变化是 `common/kernel/spatial_topology.lua` 的“拆冰→破冰”注释，没有可执行生产代码变化。
- `.github/workflows/test.yml`、`AGENTS.md`、`GLOSSARY.md`、ADR 均未修改；临时 worktree 已清理。
