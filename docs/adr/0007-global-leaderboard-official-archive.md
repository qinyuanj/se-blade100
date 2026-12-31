---
status: accepted
---

# 0007：全服历史排行以宿主自定义存档为准

现有 `OrderedDataStore` 自建榜只供游戏内展示。为让地图详情页和游戏内显示同一份全服历史排名，选用宿主 `ArchiveService` 的两项整数自定义存档，分别累计玩家对其他玩家及 AI 蛋仔的击杀数（不计假人与自杀，AI 蛋仔自身不写档）和玩家复活次数。游戏内从 `RankService:GetEmbedRankListAsync` 读取宿主存档榜，接受查询结果最多约 10 分钟的延迟，避免双写产生两套成绩。本局排行和永久强化保持独立。

## 切换条件

先在独立的 `se_no_rules` 测试图配置一项整数存档和一个降序榜。发布测试图后，用同一玩家写入成绩、退出、快速重新进入并再次得分，核对跨房间累计值是否丢失、地图详情页展示、游戏内查询结果与 `rank_key` 对应关系。写后立即读回只能证明当前可见，不能证明退出后持久化或已经上榜。验证通过前不切换正式图，不增加胜负结算。

## 切换后的行为

- 新版从零起算，移除旧榜读写代码，不导入或删除旧榜数据。
- 以 `ArchiveService` 为唯一数据源，按名称绑定 `全服击杀数` 和 `全服复活数`（运行时解析存档 ID）。
- 进房时读取历史累计值，读取失败时禁止覆盖旧档；有效击杀或复活先在内存累计，遵循 ADR-0006 脱离战斗结算热路径后尽快写入最新绝对值，失败保留待写并有限重试；离房时尽力补写，不把离房回调作为唯一保存机会。
- 服务端每 60 秒异步调用 `RankService:GetEmbedRankListAsync` 刷新一次并由房间共享查询结果。
- 地图详情页保留贡献榜和投币榜，隐藏推荐榜；人屠榜和复活榜各展示前 100 名。
- 游戏内各展示前 10 名，提示同步延迟。先验证 `rank_key` 与玩家编号的对应关系，再按编号查询并缓存显示名，查询失败时显示 `rank_key`。

## 修订说明

- ADR-0006 原「阵亡收割进 `pendingQueue` 周期批处理」实现已删除且不恢复；继续保留其核心解耦约束：战斗结算热路径只做内存累计与脏标记，禁止同步存档 I/O；脱离结算帧后通过宿主异步任务写回最新绝对值，离房与关服仍保留同步兜底。
- 两项自定义数据按项独立降级：地图仅配置其中一项或两项均未配置时，已配置项正常读写与累计，未配置项记为跳过且不阻塞其他项；已配置项的读取失败/非法读数仍按读取失败保护旧档，并以有限退避补读。
- 全服榜刷新按宿主时钟的 60 秒期限触发，不随模拟 tick 数或掉帧补步上限漂移；只调用异步查询端口，调度不可用或返回失败/抛错时该榜按空榜完成本轮，不在主循环栈内退回同步查询，也不让 in-flight 状态永久挂起。
- 显示名优先级统一为：服务端真实解析的显示名（非空且不等于编号）→ 客户端当前房间名称表 → `rank_key`。服务端解析失败返回 `nil` 并缓存失败以避免重复查询，不把编号冒充为已解析名称。
- 全服人屠榜计分包含玩家对其他玩家与 AI 蛋仔的有效击杀（适配线上少人填房房间），假人与自杀及 AI 蛋仔完成的击杀仍不写入全服自定义存档。
- 服务端静默兜底与线上埋点：当按整型存档 ID 调用 `GetCustomArchive` / `SetCustomArchive` 异常时自动回退 `GetCustomArchiveByName` / `SetCustomArchiveByName`（明确未配置项仍按跳过处理）；离房回调若发生在引擎在线表移除玩家之后，允许当前活跃会话令牌绑定引用完成离房同步补写并随即失效；离房与关服将已抬升的历史成绩下界（`archiveFloor`）随 `Blade100_Perm_v2` 持久化（清空永久存档不清除该下界），用于跨房间快速重进读回旧值或零值时自愈回写；通过 `AnalyticsService:LogCustomEvent` 记录服务端存档读写与内嵌榜异常（严格清洗 `CustomField01..03`，客户端协议与界面零暴露）。

## 取舍

SE [记忆存储](https://u5-creator.s3.game.163.com/manual/se/whitepapers/memory-stores/README.html)可跨房间共享，但[单条有效期最长 45 天](https://u5-creator.s3.game.163.com/manual/se/whitepapers/memory-stores/expiration.html)。用它维护独立排名会让长期未回来的玩家掉榜，也无法替代宿主的存档榜。当前暂不引入 MemoryStore，也不维护第二套排行榜；跨房间快速重进的累计一致性纳入独立测试图验证，若实测丢分再评估补偿方案。

接口依据：[ArchiveService](https://u5-creator.s3.game.163.com/manual/se/game_api/service/ArchiveService.html)、[RankService](https://u5-creator.s3.game.163.com/manual/se/game_api/service/RankService.html)、[记忆存储最佳实践](https://u5-creator.s3.game.163.com/manual/se/whitepapers/memory-stores/best-practices.html)。
