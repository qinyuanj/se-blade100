## Agent skills

### Issue tracker

Issues are tracked in GitHub Issues for `qinyuanj/se-blade100`. See `docs/agents/issue-tracker.md`.

### Triage labels

Uses the five default triage labels. See `docs/agents/triage-labels.md`.

### Development workflow

运行测试、执行 `deploy` / `sync` 或修改 `tools/` 前，阅读 `docs/agents/workflow.md`。CLI 必须在仓库根运行，宿主路径按 `EGGY_WORKSPACE` > 本地 `.eggy-workspace` 解析且无隐式默认值；同步默认 dry-run，写入与删除分别需要显式授权。

### UML Viewer

生成或刷新 UML、运行 CRAP/DRY/mutation 或修改 `policy.edn` / `uml-quality.json` 前，阅读 `docs/agents/uml-viewer.md`。

### Domain docs

Uses a single-context layout. See `docs/agents/domain.md`.
