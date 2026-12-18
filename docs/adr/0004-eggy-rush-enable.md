---
status: accepted
---

# 0004：解禁蛋仔前扑（EggyRush）到引擎默认

`EggyRush` 自 #2 起与抓举、攀爬、滚蛋并列在 `DISABLED_CONTROLLER_STATES` 中，唯一留存的依据是已随 `e4e5f63` 删除的 `docs/FAQ.md` Q25 的笼统理由「会直接破坏转刀距离控制与冰雪球移速乘区体系」。此后 `EggyRoll` 已恢复默认（`baf3d3b`）、`Climbing` 已解禁（#63），该一揽子禁令对前扑不再自洽：已解禁的滚蛋与 10m 瞬移的传送符都合法地改变距离控制。故决定把 `EggyRush` 从 `DISABLED_CONTROLLER_STATES` 移除，解禁到引擎默认前扑——引擎未暴露任何前扑速度/距离/冷却参数，只能开关，沿用默认值与 `EggyRoll` 复归的先例。眩晕期与跳跃、滚动同在 `canMove` 门控下动态禁用；玩家、AI 蛋仔、假人全量生效；前扑只算移动，不是攻击手段。

## Considered Options

1. **维持禁用（原状）**
   - 否决原因：与已解禁的滚蛋（默认参数）和传送符（10m 瞬移）无法自洽——同为改变「距离控制」的位移手段，单独留前扑禁令说不清区别。
2. **解禁到引擎默认前扑（已采纳）**
   - 采纳原因：引擎对前扑没有可调参数，只可开关；按 `EggyRoll` 复归的同一先例直接沿用默认值，接受它对转刀距离控制与冰雪球移速乘区的冲击。
3. **解禁并自建护栏（只许平地位移、禁跳扑，或靠 `StateChanged` 回调自加 CD / 减速乘区）**
   - 否决原因：引擎无前扑参数，护栏只能代码侧兜底，成本高且不可靠。

## Consequences

- `Config.DISABLED_CONTROLLER_STATES` 移除 `EggyRush`（余 `EggyLiftStart`、`Dead`）；客户端 `disable_native_actions` 不再禁 `RushButton`；`repo_contracts_test`、`host_wiring_test`、`runtime_lifecycle_test`、`client_ui_init_test` 里「EggyRush 禁用」的断言需同步改写。
- 眩晕（`canMove == false`）须把 `EggyRush` 并入 `Jumping` / `EggyRoll` 同一条动态门控；**眩晕**词条补上「前扑」。
- 玩家、AI 蛋仔、GM 假人全量放开；本轮不新增 AI 的前扑决策。
- **前扑**只算移动，不是攻击手段（**刀阵**仍是唯一攻击手段）；接受引擎默认的落地硬直与接触位移，不另加护栏。术语表「窄断隙需靠跳跃滚动飞跃」是否因跳扑改变，需实机验证。
- 术语表新增 **前扑** (Rush) 词条，`_Avoid_`: 飞扑、前仆。
