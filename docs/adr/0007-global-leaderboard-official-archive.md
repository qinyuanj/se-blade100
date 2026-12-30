---
status: accepted
---

# 0007：全服历史排行以宿主自定义存档为准

现有 `OrderedDataStore` 自建榜只供游戏内展示。为让地图详情页和游戏内显示同一份全服历史排名，选用宿主 `ArchiveService` 的两项整数自定义存档，分别累计玩家间击杀数和玩家复活次数。游戏内从 `RankService:GetEmbedRankListAsync` 读取宿主存档榜，接受查询结果最多约 10 分钟的延迟，避免双写产生两套成绩。本局排行和永久存档保持独立。

## 切换条件

先在独立的 `se_no_rules` 测试图配置一项整数存档和一个降序榜。发布测试图后，用同一玩家写入成绩、退出、快速重新进入并再次得分，核对跨房间累计值是否丢失、地图详情页展示、游戏内查询结果与 `rank_key` 对应关系。写后立即读回只能证明当前可见，不能证明退出后持久化或已经上榜。验证通过前不切换正式图，不增加胜负结算。

## 切换后的行为

- 新版从零起算，移除旧榜读写代码，不导入或删除旧榜数据。
- 以 `ArchiveService` 为唯一数据源，按名称绑定 `全服击杀数` 和 `全服复活数`（运行时解析存档 ID）。
- 进房时读取历史累计值，读取失败时禁止覆盖旧档；有效击杀或复活先在内存累计，遵循 ADR-0006 脱离战斗结算热路径后尽快写入最新绝对值，失败保留待写并有限重试；离房时尽力补写，不把离房回调作为唯一保存机会。
- 服务端每 60 秒异步调用 `RankService:GetEmbedRankListAsync` 刷新一次并由房间共享查询结果。
- 地图详情页保留贡献榜和投币榜，隐藏推荐榜；人屠榜和复活榜各展示前 100 名。
- 游戏内各展示前 10 名，提示同步延迟。先验证 `rank_key` 与玩家编号的对应关系，再按编号查询并缓存显示名，查询失败时显示 `rank_key`。

## 取舍

SE [记忆存储](https://u5-creator.s3.game.163.com/manual/se/whitepapers/memory-stores/README.html)可跨房间共享，但[单条有效期最长 45 天](https://u5-creator.s3.game.163.com/manual/se/whitepapers/memory-stores/expiration.html)。用它维护独立排名会让长期未回来的玩家掉榜，也无法替代宿主的存档榜。当前暂不引入 MemoryStore，也不维护第二套排行榜；跨房间快速重进的累计一致性纳入独立测试图验证，若实测丢分再评估补偿方案。

接口依据：[ArchiveService](https://u5-creator.s3.game.163.com/manual/se/game_api/service/ArchiveService.html)、[RankService](https://u5-creator.s3.game.163.com/manual/se/game_api/service/RankService.html)、[记忆存储最佳实践](https://u5-creator.s3.game.163.com/manual/se/whitepapers/memory-stores/best-practices.html)。
