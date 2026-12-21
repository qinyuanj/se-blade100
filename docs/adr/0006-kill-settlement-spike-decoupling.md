---
status: accepted
---

# 0006：击杀结算热路径与重开销副作用解耦（掉落物分帧物化、对象池复用与阵亡禁同步刷榜）

在百人 `30Hz` 战场的满配或高等级近身混战中，瞬时击杀（尤其同 tick 多人阵亡或**终结**红名）会在单个 `step_tick` 内同步叠加多重高开销副作用：每件**击杀掉落**（单死 `3~6` 件、多死成倍放大）同步重建全房排除表并发起 `PhysicsService:Raycast`、满 `160` 上限时逐件全表扫描 `Destroy` 旧 `RenderUnit` 再 `CreateUnit` 新实例并连写 `9` 项同步属性；真人阵亡时 `LeaderboardStore:flush_player` 直接在 `Heartbeat` 栈内同步调用 `OrderedDataStore` 云端存储 I/O；客户端同帧全量创建无每帧预算上限的 `EffectUnit`/`SoundUnit` 并叠加 `45ms` 人为打击顿帧（Hitstop），共同引发瞬杀卡死尖峰。在不改变任何掉落数量、上限与战斗规则的前提下，决定将权威阵亡结算与重开销引擎/存储副作用解耦：阵亡当帧立即完成状态切换、**阵亡快照**、随机掉落抽取与落点锁定，超额掉落物进入待物化队列按每 tick 预算分批激活（**防瞬吸**与掉落物保留时长自实际现形帧起算）；服务端掉落 `RenderUnit` 改为隐藏池化复用、`O(1)` 队列淘汰与射线排除表缓存复用；阵亡热路径禁止同步刷写 `OrderedDataStore`；客户端增加单帧新建特效/音效预算（超额次要环境反馈直接丢弃不补播），并在当帧已掉帧（引擎 `RunService.FrameUpdate` 帧步长 `> 33ms`）时自动跳过人为打击顿帧。

## Considered Options

1. **调低玩法数值（削减高等级击杀掉落件数、终结奖励或全场 160 件掉落上限）**
   - **否决原因**：直接削弱高成长击杀与终结的正反馈闭环，且无法消除真人阵亡同步写 `OrderedDataStore` 与同 tick 多死下的引擎 `CreateUnit/Destroy` 尖峰。
2. **维持阵亡同 tick 全量同步生成，仅做局部 Lua 表微优化**
   - **否决原因**：SE 真机跨界瓶颈主要集中在同帧突发多次 `Raycast`、`World:CreateUnit/Destroy` 属性复制及同步存储 RPC，纯 Lua 局部减配无法削平同 tick 多死峰值。
3. **权威状态当帧结算 + 掉落按帧预算物化与 `RenderUnit` 池化 + 阵亡仅入队刷榜 + 客户端反馈限流（已采纳）**
   - **采纳原因**：保持全部战斗与掉落规则不变；超额掉落仅延后 `1~2 tick`（`33~66ms`）现形且防瞬吸自现形帧起算，保证玩家看得清、不盲吸；将单帧突发的引擎实例创建/销毁与阻塞式存储 I/O 削平到 `< 5ms/tick` 预算内。

## Consequences

- 待物化掉落队列与受害者后续生命周期解耦：即便阵亡者在 `1~2 tick` 内触发**保级复活**或 **AI 蛋仔** 退场，已锁定的击杀掉落仍照常刷出，仅在房间整体重置时清空；同 tick 多次阵亡的战斗冷却清理与击杀者 HUD 发送须合并去重。
- 真人阵亡仅将全服历史榜脏增量收割进内存 `pendingQueue`，交由既有周期批处理、退房 `leave` 与关服 `BindToClose` 统一持久化；本局实时榜仍即时更新，仅极端进程硬崩溃（未触发 `BindToClose`）的数秒窗口存在增量延迟风险。
- 实施须遵循「先补离线高等级多死基准 + 实机试玩探针采样（单帧耗时、阵亡数、掉落物化/淘汰数、射线次数、FX/HUD 数、GC 增量），再落地服务端治理与客户端预算门控，并依据实机长帧数据按需跟进客户端 FX 分帧」。

## Implementation Notes

- 预算与门控参数集中在 `common/kernel/config.lua`：`KILL_DROP_MATERIALIZE_PER_TICK`（每 tick 掉落物化上限，默认 `3`）、`MAX_NEW_EFFECTS_PER_FRAME`（默认 `4`）、`MAX_NEW_SOUNDS_PER_FRAME`（默认 `3`）、`HITSTOP_DURATION`（`0.045`）、`HITSTOP_SKIP_FRAME_DT`（`0.033`）；玩法数值（普通击杀 `3` 件、关卡结算额外 `3` 件、全场 `160` 件上限、`KILL_PICKUP_LOCK_SEC=0.35`、`DROP_TTL_SEC=25`）一律不变。
- 服务端：`Arena:spawn_kill_drops` 只在预算内落地，超额部分锁定落点与奖励后进入 `_pendingDropSpecs` 队列；`Arena:step_pending_kill_drops` 每 tick 按预算出队物化，`Arena:clear_pending_kill_drops` 在房间关闭时清空。`Runtime:step_tick` 的顺序为「先出队、再入队」，避免当帧新掉落被立即抽干。
- 掉落淘汰：`LootDrop` 以入队顺序维护强化队列与全量队列，保留「最旧强化优先，无强化才回退最旧任意掉落」语义，保证全场 `160` 件上限在任何掉落构成下均不被突破；移除掉落为 `O(1)`。
- 宿主侧：掉落 `RenderUnit` 按「模型/皮肤/缩放/发光」外观身份分池，回收时置 `ModelVisible=false` 不销毁、复用时改 `Name` 与位姿；静态射线复用同一 `RaycastParams` 与排除表，仅在角色/冰块增删时按脏标记重建并重新赋值 `FilterDescendantsInstances`。
- 客户端：`FxPlayer` 每帧重置特效/音效新建计数，仅对次要环境反馈施加硬预算（超额当帧直接丢弃、不补播）；`FxPlayer:ingest_fx_batch` 将帧步长透传给 `BladeRenderer:on_combat_fx`，顿帧门控以引擎 `RunService.FrameUpdate` 提供的帧步长为唯一依据（无该参数时不做门控），避免把服务端时钟跳变误判为掉帧。
- 实机探针：`tools/e2e/kill_settlement_probe.lua`（引擎侧只读采样，跨 `exec` 两阶段布防/采集）与 `tools/e2e/kill_settlement_probe.ps1`（编排试玩启停与采样窗口）。
