# 编码标准（/code-review Standards 轴）

本文件只记录本仓有具体证据的约束：已合并或返工的提交、PR 审查评论、ADR 的被否决方案与实机记录、现有契约测试及 CI。它不是通用 Lua 风格指南；没有本仓证据的偏好不在这里。

## 使用方式

1. **只审 diff 引入的问题**：以 `git diff --merge-base <fixed-point>` 的新增/修改/删除行为范围；删除行导致既有约束丢失也算本 diff 的问题。历史遗留不计入本次违规，但只要本 diff 修改了某条注释或测试标题字符串，该字符串整行即视为本 diff 触碰，行内残留的其他违规一并计入。
2. **先跳过 A 区**：A 区是 CI 与 `tests/native/repo_contracts_test.lua` 已经机械拦截的约束，Standards 轴不要重复报告。但若本 diff 修改了契约测试本身且未补等价断言，按三分法处理：① 删除/缩小保护**引擎、平台实测或 ADR 约束**的契约守卫 → **硬违规**（依据：PR #122 初版删去 `RenderUnit` `PivotTo` / `.LocalPlayer` 守卫，后于 `0a50d24` 恢复）；② 删除保护**当前存活符号**的模块隔离或单一真源守卫 → **判断项**（归 `JUD-5`）；③ 清理**已删除符号**的历史“墓碑”断言 → **合规，不报**（若同一循环混有旧名与现存符号名，只允许删旧名，不得连带删现存符号守卫）。
3. **引用规则编号与计数粒度**：每条发现写 `CODING_STANDARD.md#MECH-2` 或 `CODING_STANDARD.md#JUD-5`，并给出文件、行号、证据；不要只写“风格不一致”。同一行注释或标题命中多个禁用词合并计 1 条；同一 hunk 删除多项彼此独立的引擎/ADR 契约守卫时按独立约束拆分列出。
4. **区分严重级别**：
   - **硬违规**：① B 区高置信度规则命中（MECH-2 非已知误报项）；② 违反 ADR 或 `GLOSSARY.md` 的明确文字；③ 本 diff 删除或放宽了保护引擎/平台实测约束或 ADR 约束的契约测试守卫且未补等价断言（见第 2 条）。硬违规必须阻断合并。
   - **判断项**：C 区全部规则（`JUD-1`~`JUD-10`，含 `tests/unit/` 断言弱化；证据栏提及历史 PR 的“硬违规”仅标明规则来源，不改变 C 区统一作为判断项的默认定级）、MECH-4 低置信度提示与 Fowler 气味基线。必须给出具体理由和本仓证据；不能仅凭通用偏好定性。判断项不自动阻断合并。
5. **权威顺序**：CI / 契约测试 > ADR（含 amended 状态）与 `GLOSSARY.md` > 本文件 > `.agents/skills/` 中的通用引擎指南 > `/code-review` 自带的 Fowler 气味基线。冲突时以更靠前者为准，并在报告中显式写出冲突，不要静默选边（`docs/agents/domain.md:47-51` Flag ADR conflicts）。

## A 区：已被工具强制，无需重复审查

以下均由 CI 或契约测试自动执行，Standards 轴默认跳过。行号以本次交付为准；后续变更按 `it(...)` 用例名定位，不要按行号判断“未覆盖”。

| 编号 | 已强制约束 | 强制位置 |
| --- | --- | --- |
| A-1 | 全仓 Lua 语法（`luac -p`） | `.github/workflows/test.yml:65-74` |
| A-2 | 全量测试通过 | `.github/workflows/test.yml:77` |
| A-3 | blade100 三端源码禁止 `math.random` / `math.randomseed` | `tests/native/repo_contracts_test.lua:318-329` |
| A-4 | 分层边界：`common` 仅双端共享、零引擎全局、禁止跨端反向 `require`；纯服务端/客户端目录的依赖方向 | `repo_contracts_test.lua:331-435` |
| A-5 | SE 渲染与资产契约：`SkinId` 必绑、URI 类型严格、淘汰资产黑名单、`RenderUnit` 禁 `SetPosition` | `repo_contracts_test.lua:437-596` |
| A-6 | blade100 代码标识符不得引入 GLOSSARY 禁用同义漂移词 | `repo_contracts_test.lua:598-622` |
| A-7 | 原生动作禁用表、安全区与上限常量自洽 | `repo_contracts_test.lua:624-638` |
| A-8 | `eggy.json` / `policy.edn` / `uml-quality.json` / `.busted` / `.gitignore` 自洽 | `repo_contracts_test.lua:640-671` |
| A-9 | 道具跨端对齐、客户端独占资产不得回流 `common/config`、协议 Seam 单一真源 | `repo_contracts_test.lua:673-738` |
| A-10 | 深模块 `api.lua` 严格表面白名单与同层单向依赖 | `repo_contracts_test.lua:740-1334` |
| A-11 | 旧 adapter 符号、模块路径与测试替身路径不得残留 | `repo_contracts_test.lua:1336-1350` |
| A-12 | spoke 供应链台账、LF 无 BOM、仅 4 个编排模块经 `api.lua` 导入 | `repo_contracts_test.lua:1352-1599` |
| A-13 | 模块目录边界：零循环依赖、禁绕过 `api.lua` 门面穿透、禁 `init.lua` | `repo_contracts_test.lua:1600-1679` |
| A-14 | 玩家可见文案禁用词（`client/` 与 `common/` 的 Lua 字符串） | `repo_contracts_test.lua:1680-1713` |
| A-15 | 协议到 `HudController` 字段保真（`build_respawn_payload` 核心字段不被静默丢弃） | `repo_contracts_test.lua:1714-1754` |
| A-16 | 旧命名扫描豁免精确锁定 2 项 | `repo_contracts_test.lua:1755-1773` |
| A-17 | 三端运行时禁止调用或 `require` 沙箱裁剪库 `os` / `io` / `package` / `debug`（原 MECH-1） | `repo_contracts_test.lua:1775-1790` |
| A-18 | 一方 Lua、Markdown、JSON 使用 LF 且无 UTF-8 BOM（原 MECH-3） | `repo_contracts_test.lua:1792-1800` |

A-17/A-18 的注入负例与豁免路径自测见 `repo_contracts_test.lua:1802-1831`。快速复核工具：`lua tools/cli.lua test fast -- tests/native/repo_contracts_test.lua`。

## B 区：可以机械检查的规则（已做原型验证）

原型脚本：`docs/coding-standard/prototype_check.lua`。用法：`lua docs/coding-standard/prototype_check.lua <repo-root> <mode> [<fixed-point>]`。传入第三个参数时只保留本 diff 新增/修改行（或改动文件）上的命中，并在末尾输出 `diff_hits=M`（**仅以缩进明细行与 `diff_hits=M` 为本 diff 命中数**；表头 `hits=N` 是全仓基线计数）。审查时使用 `glossary2`、`titles`、`commentlang` 的 diff-only 模式；`osio` 与 `crlf` 仅保留为迁移前的原型证据，正式检查已由 A-17/A-18 接管。

### MECH-2 注释与测试用例名不得使用 GLOSSARY 的 `_Avoid_` 术语

- **规则**：新增/修改的 Lua 注释（含测试文件）以及测试 `it(...)` / `describe(...)` 用例名必须使用 `GLOSSARY.md` 推荐术语，不得使用该词条的 `_Avoid_` 词。匹配时仅豁免**完全位于已批准术语内部**的子串命中（如“传送”位于“传送符”、“刀耐”位于“刀耐久”）；不得先屏蔽推荐词，否则会漏掉“保底重铸”“灵魂强化球”这类禁用长短语。Markdown 文档不在脚本范围内，按 JUD-6 判断。
- **证据**：PR #137 两处硬违规均在注释（“掉落物拾取锁”应为“防瞬吸”、“角色菲涅尔”应为“蛋仔菲涅尔”）；PR #121 硬违规为测试描述残留“死亡态”“暂停锁”；PR #122 初版用例名“自动复活”在 `0a50d24` 改为“免费复活”。现有契约只扫代码标识符（A-6）与 `client/common` 字符串（A-14），不扫注释和测试标题。
- **原型结果**：早期干净/注入副本验证了 `os/io`、注释、标题、CRLF 与英文注释的误报/漏报。后续盲测又发现“先屏蔽推荐词”会漏掉包含推荐词的禁用长短语；改为嵌套豁免后，一次性清理前实际基线为 **126 条标题命中、3 条注释命中**，清理后两种扫描均为 **0**。
- **已知误报**：“角色”指引擎 `Character` 对象时可豁免，但本仓测试标题已统一直接写 `Character`；“冰”会作为其他词子串命中，须结合语境判断。合法推荐词内部的子串命中由脚本自动豁免。
- **适用范围**：Lua 注释与测试用例名（`common/server/client/tests/tools`，排除 `packages` 与 `EggyAPI.lua`）；**排除 `docs/adr/`**（ADR 会引用被否决方案与旧术语说明历史，不能按漂移处理）。
- **例外**：明确引用术语表或讨论禁用词本身的注释；纯代码/命令示例；引擎类名的中文直译（如 Character → 角色）。
- **检查命令**：`lua docs/coding-standard/prototype_check.lua <repo-root> glossary2 <fixed-point>` 与 `... titles <fixed-point>`。

### MECH-4 新增注释使用中文（低置信度，仅提示）

- **规则**：本 diff 新增的注释应使用中文；代码标识符、命令、ASCII 图示与外部原文引用除外。
- **证据**：`.agents/rules/teamai-context.md:17` 团队约定“仓库文档、代码注释……使用中文；代码标识符与文件名使用英文”；PR #169 审查亦引用该条。
- **原型结果**：干净副本 118 条注释中仅 1 条英文（`tests/support/interpreter.lua:2` 的用法示例，属例外）；注入英文注释后 1/1 命中。存在 1 个已知误报形态，因此**只作为提示，不作为阻断项**。
- **例外**：命令行用法示例、ASCII 图、`---@` 注解、`TODO/FIXME` 等指令、引用英文原文并附中文说明的行。
- **检查命令**：`lua docs/coding-standard/prototype_check.lua <repo-root> commentlang <fixed-point>`。

## C 区：只能判断性审查的规则

以下规则无法由简单脚本可靠判定。每条给出适用范围、例外和必须回答的审查问题；默认作为**判断项**报告，并引用证据。

### JUD-1 单一真源与分层归属

- **规则**：同一公式、谓词、枚举、视图投影或配置事实只能有一个真源；双端共享逻辑放 `common/kernel` 或 `common/protocol`，客户端独占逻辑（例如 UI 投影指纹）不得上移 `common/`，服务端逻辑不得复制到客户端（反之亦然）。新增共享谓词优先提取到已有归属模块，而不是在调用方各写一份。
- **证据**：PR #169 S-1/B-2——`Protocol.build_respawn_hud_memo` 被指出是客户端商城 UI 指纹，最终下沉 `client/ui_kit/respawn_hud_memo.lua`，并提取 `Stats.has_temp_speed_mod`；PR #125 阵亡前属性推导在 `protocol.lua`、`ui_respawn_shop_view.lua`、`formatLines` 三处重复；PR #120 掉落姿态合成三份；PR #137 `ICE_BLOCK_RADIUS_BY_KIND` 与 `ice_block_radius` 双定义；PR #119 34 行评分体逐字重复；PR #163 跨模块裸字符串 `"gold"`/`"gallery"`。
- **适用范围**：本 diff 新增/修改的跨文件重复、`common/` 中的客户端专属关注点、跨端各自维护的常量或投影。
- **例外**：ADR-0003 的 30Hz 零分配要求下，为复用预分配缓冲而保留的局部实现不算重复；A-12 的 spoke 导入白名单导致 `bootstrap.lua` 与 `host.lua` 的 `StaticScope` 重复是契约强制，应抑制“去重”建议（PR #169 已按仓库标准覆盖基线）；测试支撑层若已有共享 helper（`tests/support/`）应复用。
- **审查问题**：
  1. 这个公式/谓词/枚举/投影在本仓是否已有唯一真源？新代码是否在第二个地方重写了它？
  2. 它属于双端协议/内核，还是客户端独占/服务端独占？放在当前目录是否越层？
  3. 能否提取共享 helper 而不在热路径新增分配？不能的话，是否说明了原因？

### JUD-2 热路径零临时分配

- **规则**：服务端 30Hz 主循环与客户端每帧/高频消息路径不得**新增**随实体、掉落物或消息数量增长的临时表、字符串拼接或 `string.format`；优先复用模块级缓冲、标量字段、只读引用或既有批处理。低频状态消息、初始化、GM/调试路径与冷分支不算热路径。
- **证据**：ADR-0003:16,20 记录“`< 1.0 ms/tick` 预算与零分配红线”；PR #120 硬违规——`Protocol.loot_drop_visual_spec` 每次调用新建两个 `{x,y,z}` 表、客户端世界适配器（现 `client/world_fx/world_adapter.lua`）每帧每掉落物重走 `safe_get`；PR #147 硬违规——`client/app/bootstrap.lua:709` 在 `FrameUpdate` 每帧调用 `get_snapshot()` 分配 2~3 张表；PR #169 复审硬违规——`RespawnHudMemo.build` 每次 `hud_stats` 消息新建 3~4 张表，240 次交替消息分配 `256.05 KB`，修复后仅分配返回字符串。
- **原型结果**：词法启发式（按函数名匹配 `step_*`、`on_state_message`、`Relayout` 等并统计表构造/拼接）在干净 HEAD 报出 10 个函数、24 个分配样点，包含冷路径（`Economy:step_respawn_pause` 的返回表、`GmSandbox:step_dummy_patrol`、`CombatJuice2D:Relayout`）、低频消息（`respawn_state` 的 `nextRs`）与既有基线（`step_tick` 的 `fxEvents = {}`）。启发式无法区分调用频率与分支，**因此列为判断项，不做机械阻断**；新增分配仍可被该启发式提示后人工确认。
- **适用范围**：`server/app/runtime.lua` 的 `step_tick`/`on_step`、`server/ai_bots` 与 `server/combat_arena` 的 `step_*`、`client/app/bootstrap.lua` 帧回调、`client/hud/hud_controller.lua` 的 `hud_stats`/`on_fx_message` 路径，以及逐实体/逐掉落物循环。
- **例外**：Init/Relayout 的冷路径一次性分配；低频 `respawn_state`、`room_leaderboards`、GM 面板与调试路径；模块加载期预分配表；已存在的基线分配不在本 diff 范围内（但若本 diff 在其旁边新增分配，需指出）。
- **审查问题**：
  1. 这个函数每 tick/每帧调用，还是每个实体/掉落物/消息调用一次？新增分配是否随数量增长？
  2. 能否复用模块级缓冲、已有字段、只读配置引用或标量返回？
  3. 是否属于低频状态消息/冷分支/调试路径？若是，说明调用频率。
  4. 是否补充了能复现分配增长的测试或度量（如 PR #169 的 240 次交替消息分配断言）？

### JUD-3 注释政策：只留约束、契约与锚点，不得误删硬约束

- **规则**：注释只允许承载三类信息：① 经实测的外部引擎/平台/资产硬约束；② 函数签名无法表达的公开 API 契约；③ 过渡期重构的 ADR/issue 锚点（如 `#164`）。不写复述代码步骤的旁白。删除既有注释时，必须确认该约束已迁移到 ADR、契约测试或代码自解释处；全仓唯一的硬约束注释不得在清理中消失。
- **证据**：PR #169 硬违规 S-2/c-1——删除 `common/kernel/spatial_topology.lua:1-4` 的 `IsStaticOptimization=false`、`Arena_Physics`/`Arena_Visual` 隔离约束后全仓再无记录（后于 `0794d08` 恢复）；c-2 误删 SE 购买回调 3 参数签名、Windows `cmd start` 相对路径怪癖、`editor-cli` 错误码、官方网格实测包络；c-3 保留的注释出现过时秒数与截断半句；c-4 在 #164~#168 重构落地前删除排雷注释。PR #117/#29 确立了“清理非豁免注释”的基线。
- **适用范围**：本 diff 新增/删除/修改的 Lua 注释、文件头约束块、`docs/` 中与引擎/平台/资产有关的说明。
- **例外**：纯命令用法示例（`tests/support/interpreter.lua:2`）、ASCII 图示、引用外部原文；已由 ADR 完整记录且注释明确指向 ADR 的重复说明。
- **审查问题**：
  1. 新注释是否只是复述下一行代码？若是，删除。
  2. 它记录的是否是代码/测试无法表达的外部约束？是否有实测或 issue/commit 依据？
  3. 本 diff 是否删除了既有约束/公开契约注释？若删了，约束现在记录在哪里？能否给出新位置？
  4. 保留的注释是否仍与当前代码一致（数值、签名、行为）？

### JUD-4 ADR 同步与冲突显式声明

- **规则**：本 diff 改变 ADR 记录的行为、数值、状态语义或引擎事实时，必须同步更新 ADR（或将其标为 `amended` 并写原因），或在 PR/审查报告中显式声明 `Contradicts ADR-XXXX (title), but ...`；不得静默覆盖既有决策。
- **证据**：PR #118 硬违规——新事实“虚拟单位贴墙仅进 `Climbing`、零垂直抬升、须 `Jump()`”与 ADR-0003 原文“FakeHost 提供确定性攀爬抬升”“4.5 m/s 连续攀爬”冲突，PR 未声明，后续更新 ADR-0003 并标 `amended`；PR #137 判断项——ADR-0002 仍只写“出生/复活 5s”，未同步 AI 蛋仔 `2.0s` 分层；规则来源 `docs/agents/domain.md:47-51`。ADR-0001 也因 #52 实机探针触发降级并标 `amended`。
- **适用范围**：改动 `docs/adr/` 所描述常量、状态矩阵、协议字段、引擎调用方式或测试约束的 diff。
- **例外**：纯重命名/纯注释且不改变 ADR 语义的改动；ADR 明确列为否决方案的代码（不得实现）。
- **审查问题**：
  1. 本 diff 是否让某条 ADR 的陈述变成假？是哪一条、哪一段？
  2. 若与 ADR 冲突，PR 描述/提交说明/审查报告是否显式声明并给出重开理由？
  3. ADR 状态是否需要从 `accepted` 改为 `amended`，或在 Consequences 补记新分层/新数值？

### JUD-5 测试有效性与确定性

- **规则**：测试断言必须能因实现错误而失败；不得用类型/模式过滤把非法值静默跳过；新增或修改的行为要覆盖边界与非法状态；优先通过公开 Seam、快照或 `FakeHost` 驱动可观察行为，而不是直接读写内部字段；不得删除或弱化断言而不补等价校验，也不得把业务单测的精确期望值改为直接读取被测真源的自引用断言（除非另一处单测已独立锁定该真源字面量）；测试不得依赖无序 `pairs` 遍历顺序、墙钟或未固定随机种子。
- **证据**：PR #163 硬违规——`client_ui_style_layout_test.lua:111` 用 `elseif k:match("^FONT_") and type(v) == "number"` 作为分支过滤，非数字 `FONT_*` 被静默跳过；同时缺 `*_COLOR`/`*_OPACITY`/`SA_*`/`SPACE_*` 范围与同表多 `CurrencyType` 键边界。PR #121——用裸 `assert` 替代 `assert.is_true`、删除 fault/detach 断言未补等价校验；PR #118——4-tick 刷新“自证断言”、直接读 `aiState.climbPhase`/`controller.climbEnabled`；PR #137——保护期测试直接改 `aiState` 而非 `host:step_physics` 观察位移；PR #147——`combat_test_helpers.lua` 三处无序 `pairs`。
- **适用范围**：`tests/unit/`、`tests/native/`、`tests/support/` 中本 diff 新增/修改的用例与支撑代码。
- **例外**：纯配置形状/枚举完整性测试，或对已知表元素逐一执行无副作用的独立断言（全绿/失败集合与遍历顺序无关，不算违规；仅当 `pairs` 影响被测执行顺序、返回列表顺序或同分排序决胜时才算 `JUD-5` 非确定性问题）；针对同文件私有纯函数的白盒测试（须同时有公开行为测试）；GM/调试测试若明确标注调试边界可不按正式行为断言。
- **审查问题**：
  1. 把实现改错（返回错误值、漏掉一个分支、少算一个字段）时，这条断言会失败吗？
  2. 是否存在 `if/elseif` 过滤、`pairs` 跳过或空循环让非法输入不进入断言？
  3. 是否覆盖边界、非法状态、重复/回归场景？用例标题宣称的范围是否都断言了？
  4. 测试驱动的是公开 Seam/快照/物理位移，还是直接读写内部字段？
  5. 是否依赖遍历顺序、真实时间或随机源？随机测试是否显式固定 seed？

### JUD-6 领域术语、玩家文案与命名

- **规则**：代码标识符使用 `GLOSSARY.md` 的英文名，玩家可见文案使用对应中文术语，不引入 `_Avoid_` 同义词；新增领域概念必须先补 `GLOSSARY.md`（若涉及架构决策同时补 ADR），不能先在代码里造词。命名要揭示语义与单位/基准（如 0-based/1-based、帧、米、角度），重构后不得留下误导旧名。
- **证据**：PR #137 注释术语硬违规；PR #121 测试描述“死亡态”“暂停锁”硬违规；PR #163 判断项——`GLOSSARY.md` 仍写“乐园币复活 / 金豆保级复活”，而运行时已改为“立即复活 / 保级复活”，审查建议同步；PR #169 B-6/B-7/B-11——`segment_occluded_2d`/`yPlane` 名不副实、`RING1_KEYS0` 的 0/1 隐式编码基准、测试裸 `MASK = 11` 与裸坐标；PR #118——`CLIMB_SEG1_JUMP_DIST` 与 `CLIMB_SEG2_JUMP_DIST` 同为 `0.95` 却无语义区分。
- **适用范围**：本 diff 新增/修改的标识符、测试名、玩家可见字符串、GLOSSARY/ADR 相关文档。
- **例外**：外部引擎/官方 API 固定名称（`Enums`、`EggyUI`、`official://...`）；已有代码的第三方镜像（`common/packages/`）；机械规则 MECH-2 已覆盖的注释漂移不重复报。
- **审查问题**：
  1. 是否引入了 `GLOSSARY.md` 没有的新名词/新同义词？若有，是应该改回现有术语，还是本 PR 需要先更新 GLOSSARY？
  2. 玩家可见文案是否使用推荐中文术语，且与运行时实际行为一致？
  3. 名称是否暴露了单位、基准、状态或返回形态？旧名是否因本次重构变得误导？

### JUD-7 公开 Seam、信息隐藏与 test-only seam

- **规则**：公开模块（`api.lua` 门面）只暴露必要表面；返回给调用方的是只读快照/副本，不得把内部可变实体表直接交出去；生产代码不得保留仅测试使用的钩子、分支、注入点或未使用导出；测试不得绕过公开 Seam 直接改内部状态。新增公开符号需同步纳入 A-10/A-13 的契约白名单。
- **证据**：PR #147 C-1——`Runtime:spawn_bot(opts)` 返回可变内部 `bot` 实体表，改为 `RoomSnapshot.build_player(...)` 只读快照并加防篡改测试；PR #121/#122——“拆除 test-only seams”与收敛重复的服务端宿主测试 mock；PR #118/#137——测试直接读/写 `aiState`、`controller.climbEnabled` 被要求改为公开行为；PR #169 复审——移除零生产调用方的 `host.respawn_hud_memo` 注入钩子。
- **适用范围**：`*/api.lua`、`server/app/`、`client/app/`、`client/hud/`、`client/world_fx/`、`tests/support/` 中本 diff 新增/修改的公开函数、返回值、钩子与测试支撑。
- **例外**：经由子模块自身 `api.lua` 导出的公开类与函数（如直调 `Arena.new()` / `Arena:step_pvp`、`Economy.new()`）属于合法公开 Seam（PR #147 鼓励以此替代穿透 `Runtime` 私有字段）；相反，穿透编排层私有字段去 monkey-patch 内部协作者方法（如覆写 `rt.botManager.step_tick`）仍属耦合内部实现，按判断项提示。其余例外：A-10/A-13 已机械锁定的白名单本身；只读约定明确的预分配缓冲；显式 GM 端口。
- **审查问题**：
  1. 新公开函数是否返回内部表/状态，调用方能否篡改？是否应返回快照/副本或只读视图？
  2. 生产代码里是否有只有测试调用的参数、分支、钩子、导出？删掉后测试能否改走公开 Seam？
  3. 测试是否直接读写内部字段而不是通过快照/GM/FakeHost 公共端口？
  4. 新增/改名的公开符号是否需要更新 `repo_contracts_test.lua` 的表面白名单？

### JUD-8 死代码、死参数与重构残留

- **规则**：重构或行为替换后，删除失去消费者的字段、参数、局部变量、配置键与分支；不要为规格未要求的未来需求添加抽象、参数或钩子。发现“只写不读”或“只读不写”的状态，视为重构未收口。
- **证据**：PR #163——移除顶栏 `respawnCountLabel` 后 `fsSideBadge` 无消费方；PR #118——`CLIMB_SEG2_JUMP_DEPTH` 唯一消费者已删除仍被“校准”，`depthOnStep`/`climbSeg2Jumped` 只写不读；PR #147——`server/app/runtime.lua:31` 零引用 `self.host`；PR #125——`HudFeedbackArrowSection:show_tip` 无调用方、`VisualAssets.MULTI_KILL` 保留已删除路径的字段；PR #169 B-10——为单一 benchmark 引入 `DEFAULT_WEIGHT_OVERRIDES` 键值表属于过度抽象。
- **适用范围**：本 diff 删除调用方、替换实现、改签名或新增可配置项时。
- **例外**：对外公开且被文档/契约声明的 API 兼容字段（需有说明）；静态测试数据夹具中为自解释保留的描述性字段（注意：`tests/support/` 支撑模块中全仓零调用的函数、开关或参数分支不豁免，仍按死代码提示）；GM/调试工具中显式保留的测试入口。
- **审查问题**：
  1. 新增的字段/参数/函数/配置键在 diff 或全仓有读取方吗？
  2. 本 diff 是否删掉了某字段/参数的最后一个消费者，却保留了生产者或默认值？
  3. 新抽象是否只服务一个当前调用点、且规格没有要求？能否先内联到真实需求出现？

### JUD-9 魔数与配置真源

- **规则**：领域数值阈值、时间窗、坐标、尺寸应来自 `Config`、`Stats`、`SpatialTopology` 等已有真源，或提取为具名常量并由配置推导；测试中的裸数字应命名为局部常量、由配置推导，或在断言消息中带构件/单位标签。禁止在同一逻辑里散落同一魔数的多份副本。
- **证据**：PR #137——`segment_occluded_2d` 内联 `0.15` 魔数，抽出 `SAME_PLANE_Y_TOL`；PR #169 B-11——测试裸 `MASK = 11`、禁刷构件裸坐标、裸 `12` 帧时间窗；PR #118——`0.55/0.30/0.25/0.10/-1.0` 裸阈值与 `-999.0` 时间哨兵散落；PR #125——`DEBUG_TIP_DURATION = 3.2` 重复 `SessionUiTips.DURATION_NORMAL`；PR #163——字号/颜色/透明度范围常量应有范围断言。
- **适用范围**：本 diff 新增/修改的数值字面量、阈值、时间窗、坐标、测试期望值。
- **例外**：`0`、`1`、`-1` 等结构性索引；循环与数组下标；函数内部一次性公式常数但函数名已表达语义；测试期望值本身就是规格数字时可以直接写，但应具名或带断言消息。
- **审查问题**：
  1. 这个数字是玩法/引擎可调参数还是几何实测值？已有配置或常量是否已经定义它？
  2. 同一数值是否在本 diff 多处重复？能否由 `Config`/`Stats` 推导？
  3. 测试里的裸数字是否表达了领域含义（帧数、米、格、位掩码）？改名后是否更易读？

### JUD-10 UI 布局遵循 ADR-0001 原地重排

- **规则**：UI 面板遵循 ADR-0001 降级方案：在 `Init` 阶段缓存节点句柄，运行期按 `EuiManager:GetDeviceResolution()` 通过 `Relayout(sw, sh)` 原地更新 `Position`/`Size`/`FontSize`；动态节点不得依赖声明式 `AdaptMode` 或 `EuiPrimitives.set_scale`；重排阶段不得新建/查找节点。新增面板文件必须纳入契约测试的 ADR-0001 扫描清单。
- **证据**：ADR-0001 实机探针记录（`rootNode.Size` 运行期僵死、`AdaptMode` 不联动、`AnchorX/YAdaption` 为 0~100 百分制、纯 Lua 定位无裁剪）；契约测试 `repo_contracts_test.lua:1185-1208` 已锁定 `set_scale == nil`、8 个面板禁 `AdaptMode`、`UiLayout.Compute`；PR #125 审查确认新 UI 节点命名、缓存且重排零新建/零查找。
- **适用范围**：本 diff 新增/修改的 `client/hud/`、`client/menus/`、`client/devtools/gm/` 面板与 `client/ui_kit/` 布局代码。
- **例外**：`Init` 阶段的一次性节点创建与查找；`client/world_fx/` 的战斗特效/渲染单位生命周期（不属于 ADR-0001 的 UI 布局）；`AdaptMode` 仅出现在注释或测试的反向断言中。
- **审查问题**：
  1. 新面板/新节点是否只在 `Init` 创建并缓存，`Relayout` 路径是否零 `CreateUnit`/`FindFirstChild`？
  2. 是否引入 `AdaptMode`、`set_scale` 或依赖引擎声明式适配？
  3. 若新增面板文件，是否已加入 `repo_contracts_test.lua:1187-1196` 的扫描列表？

## 与 /code-review 自带气味基线的关系

`/code-review` 的 Standards 子代理自带 Fowler 气味基线（Mysterious Name、Duplicated Code、Feature Envy、Data Clumps、Primitive Obsession、Repeated Switches、Shotgun Surgery、Divergent Change、Speculative Generality、Message Chains、Middle Man、Refused Bequest）。它们始终是判断项；本仓标准覆盖规则如下：

- **热路径零分配优先于“提取 helper / 消除 Data Clumps”**：若提取会在 30Hz/每帧路径新增表或闭包，应保留内联/缓冲写法（JUD-2，PR #147 对 `Arena:spawn_kill_drops` 位置参数与复用缓冲的权衡即按此保留）。
- **契约白名单强制边界优先于“去重/删 Middle Man”**：spoke 只允许 4 个编排模块导入（A-12），因此 `bootstrap.lua`/`host.lua` 的重复 `StaticScope` 不得作为违规上报；`api.lua` 门面即使看起来只是转发，也是 A-10/A-13 强制的信息隐藏边界。
- **ADR 已否决方案不得作为建议重提**：ADR-0001 否决纯声明式 Adapt、混合分层；ADR-0002 否决单一状态允许伤人、无敌穿刀直砍、眩晕禁用刀阵；ADR-0003 否决常驻攀爬、运行时 `PhysicsService:Raycast` 探墙寻路；ADR-0004 否决维持禁用前扑及靠 `StateChanged` 自建前扑 CD/减速护栏。
- **通用引擎 skill 与本仓契约冲突时以本仓为准**：例如 `.agents/skills/eggy-se-lua-coding` 的“随机数底层已设种子”不适用于本仓三端确定性契约（A-3）；该类冲突应在报告中标注，而不是按 skill 放宽。

## 已确定的治理决策（2026-12-18）

- **接入（1C）**：仅保留根目录 `CODING_STANDARD.md`，不添加 `AGENTS.md` 指针，也不添加复数名 `CODING_STANDARDS.md`。发现依赖 `/code-review` 步骤 3 的全仓标准来源搜索；5 组独立发现实验均能找到本文件，但若未来替换审查流程，需重新验证不会只按复数文件名查找。
- **阻断（2A）**：硬违规必须阻断合并；C 区、MECH-4 与 Fowler 气味只作判断项，不自动阻断。
- **工具（3A）**：原 MECH-1/MECH-3 已迁入契约测试为 A-17/A-18，并随现有 CI 执行；MECH-2/MECH-4 继续由审查原型检查，不为消除语境误报而扩大 CI 白名单。
- **存量（4B）**：已一次性清理全部测试标题与 3 条注释的真实禁用词基线；此后按 diff 渐进审查，不再保留“旧标题暂不处理”的豁免。

## 维护约定

- 新增 A 区条目必须已有 CI/契约测试断言；新增 B 区条目必须先有隔离原型在干净副本与注入违规副本上的误报/漏报记录；新增 C 区条目必须附具体证据、适用范围、例外与审查问题。
- 不要在本文件加入通用 Lua 风格偏好；没有本仓证据的规则不收录。
