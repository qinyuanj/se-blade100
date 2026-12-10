# se-blade100

- 运行时代码：`common/`（纯 Lua 零引擎依赖）、`server/`、`client/`；工具链：`tools/`。
- 仓库 CLI 与测试（Windows 仓库根）：`lua tools/cli.lua --help`、`lua tools/cli.lua test fast` / `full`。
- 机械契约检查见 `tests/native/repo_contracts_test.lua`。

## Agent skills

### Issue tracker

GitHub Issues on `qinyuanj/se-blade100` (via `gh` CLI). See `docs/agents/issue-tracker.md`.

### Triage labels

Default five canonical roles (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context (`GLOSSARY.md` at repo root + `docs/adr/`). See `docs/agents/domain.md`.
