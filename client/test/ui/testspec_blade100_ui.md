# Testspec：blade100_ui

## 一、模块信息

| 字段 | 值 |
|------|-----|
| 模块路径 | `client.blade100.init`（子视图：`client.blade100.ui_hud_view`、`client.blade100.ui_respawn_shop_view`、`client.blade100.ui_leaderboard_view`） |
| 入口方法 | `Init.Init(opts)` / `Init.start(opts)`（子视图：`UiHudView.Init(ctx)`、`UiRespawnShopView.Init(ctx)`、`UiLeaderboardView.Init(ctx)`） |
| 挂载根节点 | `euiManager:GetRootNode()` |

## 二、节点清单

### UI 层级树

```text
(root)
├── panel_combatHud [Layout]  全屏
│   ├── panel_topBarOuter [Image]  贴顶水平居中
│   │   └── panel_topBarInner [Image]  居中
│   │       ├── img_hpBg [Image]  靠上
│   │       │   ├── bar_hp [LoadingBar]  居中覆盖
│   │       │   ├── bar_shieldOverlay [LoadingBar]  居中覆盖 ◇
│   │       │   └── label_hp [TextLabel]  居中
│   │       ├── label_topSummary [TextLabel]  靠下
│   │       └── badge_leaderTop [Image]  右侧 ◇
│   │           ├── img_leaderCrown [Image]  左侧
│   │           └── label_leaderTag [TextLabel]  右侧
│   ├── panel_bladeSlotsOuter [Image]  贴顶水平居中
│   │   └── panel_bladeSlots [Image]  居中
│   │       ├── img_bladeSlot_{i} [Image]  左侧排列（i=1..8；i=1..3 初始可见，i=4..8 ◇）
│   │       │   └── label_bladeSlot_{i} [TextLabel]  居中
│   │       └── label_bladeAlive [TextLabel]  右侧
│   ├── panel_reforge [Image]  贴顶水平居中 ◇
│   │   ├── img_reforgeRingBg [Image]  左侧
│   │   │   ├── ring_reforge [ProgressTimer]  居中覆盖
│   │   │   └── img_reforgeIcon [Image]  居中
│   │   ├── label_reforge [TextLabel]  右侧
│   │   └── fx_reforgeWarn [Effect]  左侧 ◇
│   ├── panel_ctrlShield [Image]  贴顶水平居中 ◇
│   │   ├── panel_ctrlShield_icon [Image]  左侧
│   │   └── panel_ctrlShield_label [TextLabel]  右侧
│   ├── panel_ctrlStun [Image]  贴顶水平居中 ◇
│   │   ├── panel_ctrlStun_icon [Image]  左侧
│   │   └── panel_ctrlStun_label [TextLabel]  右侧
│   ├── panel_ctrlSlow [Image]  贴顶水平居中 ◇
│   │   ├── panel_ctrlSlow_icon [Image]  左侧
│   │   └── panel_ctrlSlow_label [TextLabel]  右侧
│   ├── panel_stat_{key} [Image]  左侧纵向排列（共6个: lv, cnt, spd, len, move, hp）
│   │   └── panel_stat_{key}_inner [Image]  居中
│   │       ├── img_statIcon_{key} [Image]  左侧
│   │       ├── label_stat_{key} [TextLabel]  居中
│   │       └── badge_statCap_{key} [Image]  右侧 ◇
│   │           └── label_statCap_{key} [TextLabel]  居中
│   ├── btn_useHeldItem [Button]  右下角（跳跃键左上方 45°）
│   │   ├── img_heldItemBorder [Image]  居中覆盖
│   │   ├── img_heldItemIcon [Image]  居中 ◇
│   │   ├── label_heldItem [TextLabel]  靠下
│   │   ├── badge_heldKey [Image]  右上角
│   │   │   └── label_heldKey [TextLabel]  居中
│   │   └── badge_heldLock [Image]  底部 ◇
│   │       └── label_heldLock [TextLabel]  居中
│   ├── panel_miniBoard [Image]  右上角
│   │   └── btn_openBoards [Image]  居中
│   │       ├── img_miniTrophy [Image]  左上角
│   │       ├── label_miniTitle [TextLabel]  贴顶
│   │       ├── label_miniOpenHint [TextLabel]  右上角
│   │       ├── label_miniRow_{i} [TextLabel]  纵向排列（共3个, i=1..3）
│   │       └── bg_miniSelf [Image]  贴底
│   │           └── label_miniSelf [TextLabel]  居中
│   └── panel_fxBanner [Image]  贴顶水平居中 ◇
│       └── panel_fxBannerInner [Image]  居中
│           ├── badge_fxBannerTag [Image]  左侧
│           │   └── label_fxBannerTag [TextLabel]  居中
│           └── label_fxBanner [TextLabel]  右侧
├── img_leaderArrow [Image]  屏幕安全环游走 ◇
├── bg_leaderArrowDist [Image]  榜首箭下方 ◇
│   └── label_leaderArrowDist [TextLabel]  居中
├── mask_respawn [Image]  全屏 ◇
│   └── panel_respawnShop [Image]  居中
│       ├── btn_closeRespawn [Button]  右上角 ◇
│       ├── label_respawn_title [TextLabel]  贴顶水平居中
│       ├── panel_respawnStatusBar [Image]  靠上
│       │   ├── label_respawnCountdown [TextLabel]  左侧
│       │   ├── label_respawnCount [TextLabel]  右侧
│       │   └── img_respawnProgressBg [Image]  贴底
│       │       └── bar_respawnProgress [LoadingBar]  居中覆盖
│       ├── panel_pauseLockBanner [Image]  靠上 ◇
│       │   ├── img_pauseLockIcon [Image]  左侧
│       │   ├── label_pauseLockText [TextLabel]  居中
│       │   └── btn_cancelPause [Button]  右侧
│       ├── panel_respawnLeft [Image]  左侧
│       │   ├── label_respawnLeftTitle [TextLabel]  贴顶
│       │   ├── panel_keepRespawnBorder [Image]  靠上
│       │   │   └── panel_keepRespawnCard [Image]  居中
│       │   │       ├── img_keepBeanIcon [Image]  左上角
│       │   │       ├── label_keepCardTitle [TextLabel]  贴顶
│       │   │       ├── label_keepLossSummary [TextLabel]  居中
│       │   │       └── btn_shop_blade100_keep_respawn [Button]  贴底
│       │   ├── panel_coinRespawnBorder [Image]  居中
│       │   │   └── panel_coinRespawnCard [Image]  居中
│       │   │       ├── img_coinGalleryIcon [Image]  左上角
│       │   │       ├── label_coinCardTitle [TextLabel]  贴顶
│       │   │       ├── label_coinCardDesc [TextLabel]  居中
│       │   │       └── btn_shop_blade100_coin_respawn [Button]  贴底
│       │   └── panel_autoRespawnBar [Image]  贴底
│       │       └── label_autoRespawnStatus [TextLabel]  居中
│       └── panel_respawnRight [Image]  右侧
│           ├── label_respawnRightTitle [TextLabel]  贴顶
│           └── panel_shopCardBorder_{goodsId} [Image]  网格排列（共7个: perm_lv..perm_hp, respawn_charm）
│               └── panel_shopCard_{goodsId} [Image]  居中
│                   ├── slot_shop_{goodsId} [Image]  左侧
│                   │   ├── slot_shop_{goodsId}_border [Image]  居中覆盖
│                   │   └── slot_shop_{goodsId}_icon [Image]  居中
│                   ├── label_shopName_{goodsId} [TextLabel]  靠上
│                   ├── label_shopTier_{goodsId} [TextLabel]  居中
│                   ├── label_shopTotal_{goodsId} [TextLabel]  靠下
│                   ├── btn_shop_{goodsId} [Button]  右侧
│                   └── img_shopCapped_{goodsId} [Image]  右上角 ◇
└── mask_leaderboards [Image]  全屏 ◇
    └── panel_leaderboards [Image]  居中
        ├── btn_closeBoards [Button]  右上角
        ├── label_leaderboards_title [TextLabel]  贴顶水平居中
        ├── panel_boardTabsBar [Image]  靠上
        ├── btn_tab_{key} [Image]  横向排列（共4个: kill, respawn, contribution, coin）
        │   ├── btn_tab_{key}_label [TextLabel]  居中
        │   └── bar_tabAccent_{key} [Image]  贴顶 ◇
        ├── panel_scopeBar [Image]  靠上
        │   ├── btn_scope_room [Image]  左侧
        │   │   └── btn_scope_room_label [TextLabel]  居中
        │   ├── btn_scope_global [Image]  左侧
        │   │   └── btn_scope_global_label [TextLabel]  居中
        │   └── label_scopeHint [TextLabel]  右侧
        ├── list_boardRows [ListView]  靠下
        │   └── row_board_{i} [Image]  纵向排列（共10个, i=1..10） ◇
        │       └── row_boardBg_{i} [Image]  居中
        │           ├── img_rowRankIcon_{i} [Image]  左侧 ◇
        │           ├── label_rowRank_{i} [TextLabel]  左侧
        │           ├── label_rowName_{i} [TextLabel]  居中
        │           ├── label_rowScore_{i} [TextLabel]  右侧
        │           └── label_rowTag_{i} [TextLabel]  右侧
        ├── label_boardEmptyHint [TextLabel]  居中 ◇
        └── panel_platformBoardHint [Image]  靠下 ◇
            ├── img_platformBoardIcon [Image]  靠上
            ├── label_platformBoardTitle [TextLabel]  居中
            ├── label_platformBoardDesc [TextLabel]  靠下
            └── btn_openPlatformBoard [Button]  贴底
```

> ◇ = 初始隐藏 (Visible=false)

### 节点属性表

| Name | 类型 | 父节点 Name | 初始可见性 | 说明 |
|------|------|-------------|-----------|------|
| `panel_combatHud` | Layout | (root) | true | 战斗 HUD 全屏透传容器 |
| `panel_topBarOuter` | Image | `panel_combatHud` | true | 顶部血条面板外框 |
| `panel_topBarInner` | Image | `panel_topBarOuter` | true | 顶部血条面板内底 |
| `img_hpBg` | Image | `panel_topBarInner` | true | 主血条底槽 |
| `bar_hp` | LoadingBar | `img_hpBg` | true | 主生命值进度条 |
| `bar_shieldOverlay` | LoadingBar | `img_hpBg` | false | 无敌护盾金色叠加条 |
| `label_hp` | TextLabel | `img_hpBg` | true | 生命数值标签 |
| `label_topSummary` | TextLabel | `panel_topBarInner` | true | 刀等级、单刀攻耐与击杀数摘要 |
| `badge_leaderTop` | Image | `panel_topBarInner` | false | 自身榜首状态角标 |
| `img_leaderCrown` | Image | `badge_leaderTop` | true | 榜首皇冠图标 |
| `label_leaderTag` | TextLabel | `badge_leaderTop` | true | "榜首"文案 |
| `panel_bladeSlotsOuter` | Image | `panel_combatHud` | true | 刀槽面板外框 |
| `panel_bladeSlots` | Image | `panel_bladeSlotsOuter` | true | 刀槽容器内底 |
| `img_bladeSlot_{i}` | Image | `panel_bladeSlots` | 1..3:true / 4..8:false | 1~8 号分格刀槽灯 |
| `label_bladeSlot_{i}` | TextLabel | `img_bladeSlot_{i}` | true | 刀槽编号或碎裂叉号 |
| `label_bladeAlive` | TextLabel | `panel_bladeSlots` | true | 当前存活刀数文本 |
| `panel_reforge` | Image | `panel_combatHud` | false | 0 刀保底重铸告警面板 |
| `img_reforgeRingBg` | Image | `panel_reforge` | true | 重铸环底图 |
| `ring_reforge` | ProgressTimer | `img_reforgeRingBg` | true | 0 刀 3s 扇形重铸进度环 |
| `img_reforgeIcon` | Image | `img_reforgeRingBg` | true | 重铸维修图标 |
| `label_reforge` | TextLabel | `panel_reforge` | true | 重铸剩余秒数 |
| `fx_reforgeWarn` | Effect | `panel_reforge` | false | 0 刀危机循环特效 |
| `panel_ctrlShield` | Image | `panel_combatHud` | false | 无敌控制状态徽标 |
| `panel_ctrlShield_icon` | Image | `panel_ctrlShield` | true | 无敌状态图标 |
| `panel_ctrlShield_label` | TextLabel | `panel_ctrlShield` | true | 无敌剩余秒数 |
| `panel_ctrlStun` | Image | `panel_combatHud` | false | 眩晕禁动状态徽标 |
| `panel_ctrlStun_icon` | Image | `panel_ctrlStun` | true | 眩晕状态图标 |
| `panel_ctrlStun_label` | TextLabel | `panel_ctrlStun` | true | 眩晕剩余秒数 |
| `panel_ctrlSlow` | Image | `panel_combatHud` | false | 减速状态徽标 |
| `panel_ctrlSlow_icon` | Image | `panel_ctrlSlow` | true | 减速状态图标 |
| `panel_ctrlSlow_label` | TextLabel | `panel_ctrlSlow` | true | 减速剩余秒数 |
| `panel_stat_{key}` | Image | `panel_combatHud` | true | 左侧 6 项常驻成长属性微标外框 |
| `panel_stat_{key}_inner` | Image | `panel_stat_{key}` | true | 微标内底 |
| `img_statIcon_{key}` | Image | `panel_stat_{key}_inner` | true | 属性图标 |
| `label_stat_{key}` | TextLabel | `panel_stat_{key}_inner` | true | 属性当前数值 |
| `badge_statCap_{key}` | Image | `panel_stat_{key}_inner` | false | 满上限 MAX 金印 |
| `label_statCap_{key}` | TextLabel | `badge_statCap_{key}` | true | "MAX"文本 |
| `btn_useHeldItem` | Button | `panel_combatHud` | true | 右下主动道具实木槽按钮（初始 Disabled=true） |
| `img_heldItemBorder` | Image | `btn_useHeldItem` | true | 实木边框装饰 |
| `img_heldItemIcon` | Image | `btn_useHeldItem` | false | 当前持有道具图标 |
| `label_heldItem` | TextLabel | `btn_useHeldItem` | true | 道具中文名称 |
| `badge_heldKey` | Image | `btn_useHeldItem` | true | PC 快捷键角标底板 |
| `label_heldKey` | TextLabel | `badge_heldKey` | true | "[E]"快捷键文本 |
| `badge_heldLock` | Image | `btn_useHeldItem` | false | 眩晕禁用锁红标 |
| `label_heldLock` | TextLabel | `badge_heldLock` | true | "眩晕禁用"文本 |
| `panel_miniBoard` | Image | `panel_combatHud` | true | 右上迷你人屠榜外框 |
| `btn_openBoards` | Image | `panel_miniBoard` | true | 迷你榜整卡点击入口（可触发 OnClicked） |
| `img_miniTrophy` | Image | `btn_openBoards` | true | 奖杯图标 |
| `label_miniTitle` | TextLabel | `btn_openBoards` | true | "人屠榜 Top3"标题 |
| `label_miniOpenHint` | TextLabel | `btn_openBoards` | true | "四榜 ▶"入口提示 |
| `label_miniRow_{i}` | TextLabel | `btn_openBoards` | true | 迷你榜第 1~3 名行文本 |
| `bg_miniSelf` | Image | `btn_openBoards` | true | 本人排名高亮底条 |
| `label_miniSelf` | TextLabel | `bg_miniSelf` | true | 本人排名与击杀文本 |
| `panel_fxBanner` | Image | `panel_combatHud` | false | 中上方高优 FX 轻播报条外框 |
| `panel_fxBannerInner` | Image | `panel_fxBanner` | true | 高优播报条内底 |
| `badge_fxBannerTag` | Image | `panel_fxBannerInner` | true | 高优事件分类标签底板 |
| `label_fxBannerTag` | TextLabel | `badge_fxBannerTag` | true | 分类短标（如击杀/悬赏/重铸/眩晕/保级） |
| `label_fxBanner` | TextLabel | `panel_fxBannerInner` | true | 高优事件播报内容 |
| `img_leaderArrow` | Image | (root) | false | 榜首追踪方向箭 |
| `bg_leaderArrowDist` | Image | (root) | false | 榜首距离胶囊底板 |
| `label_leaderArrowDist` | TextLabel | `bg_leaderArrowDist` | true | 榜首实时距离（米） |
| `mask_respawn` | Image | (root) | false | 死亡复活全屏半透遮罩 |
| `panel_respawnShop` | Image | `mask_respawn` | true | 死亡复活与永久商城主弹窗 |
| `btn_closeRespawn` | Button | `panel_respawnShop` | false | 模态外壳关闭按钮（死亡态禁用并隐藏） |
| `label_respawn_title` | TextLabel | `panel_respawnShop` | true | 弹窗标题 |
| `panel_respawnStatusBar` | Image | `panel_respawnShop` | true | 顶部共用复活倒计时状态条 |
| `label_respawnCountdown` | TextLabel | `panel_respawnStatusBar` | true | 自动复活倒计时秒数 |
| `label_respawnCount` | TextLabel | `panel_respawnStatusBar` | true | 本局已复活次数与减复活统计 |
| `img_respawnProgressBg` | Image | `panel_respawnStatusBar` | true | 复活倒计时进度槽 |
| `bar_respawnProgress` | LoadingBar | `img_respawnProgressBg` | true | 复活倒计时进度条 |
| `panel_pauseLockBanner` | Image | `panel_respawnShop` | false | 15s 支付暂停锁横幅 |
| `img_pauseLockIcon` | Image | `panel_pauseLockBanner` | true | 锁图标 |
| `label_pauseLockText` | TextLabel | `panel_pauseLockBanner` | true | 支付暂停锁剩余时间提示 |
| `btn_cancelPause` | Button | `panel_pauseLockBanner` | true | 取消支付并恢复倒计时按钮 |
| `panel_respawnLeft` | Image | `panel_respawnShop` | true | 左栏：复活方式抉择容器 |
| `label_respawnLeftTitle` | TextLabel | `panel_respawnLeft` | true | 左栏标题 |
| `panel_keepRespawnBorder` | Image | `panel_respawnLeft` | true | 金豆保级复活金边强调框 |
| `panel_keepRespawnCard` | Image | `panel_keepRespawnBorder` | true | 金豆保级复活强引导卡 |
| `img_keepBeanIcon` | Image | `panel_keepRespawnCard` | true | 金豆图标 |
| `label_keepCardTitle` | TextLabel | `panel_keepRespawnCard` | true | 保级复活卡片标题 |
| `label_keepLossSummary` | TextLabel | `panel_keepRespawnCard` | true | 将清零局内成长与 3s 快照保障说明 |
| `btn_shop_blade100_keep_respawn` | Button | `panel_keepRespawnCard` | true | 金豆保级复活主按钮 |
| `panel_coinRespawnBorder` | Image | `panel_respawnLeft` | true | 乐园币复活卡片外框 |
| `panel_coinRespawnCard` | Image | `panel_coinRespawnBorder` | true | 乐园币复活卡片内底 |
| `img_coinGalleryIcon` | Image | `panel_coinRespawnCard` | true | 乐园币图标 |
| `label_coinCardTitle` | TextLabel | `panel_coinRespawnCard` | true | 乐园币复活卡片标题 |
| `label_coinCardDesc` | TextLabel | `panel_coinRespawnCard` | true | 乐园币复活说明 |
| `btn_shop_blade100_coin_respawn` | Button | `panel_coinRespawnCard` | true | 乐园币立即复活按钮 |
| `panel_autoRespawnBar` | Image | `panel_respawnLeft` | true | 自动复活说明底条 |
| `label_autoRespawnStatus` | TextLabel | `panel_autoRespawnBar` | true | 自动复活等待公式与状态文案 |
| `panel_respawnRight` | Image | `panel_respawnShop` | true | 右栏：永久成长商城容器 |
| `label_respawnRightTitle` | TextLabel | `panel_respawnRight` | true | 右栏标题 |
| `panel_shopCardBorder_{goodsId}` | Image | `panel_respawnRight` | true | 7 张商城卡片边框（perm_lv..perm_hp, respawn_charm） |
| `panel_shopCard_{goodsId}` | Image | `panel_shopCardBorder_{goodsId}` | true | 商城卡片内底 |
| `slot_shop_{goodsId}` | Image | `panel_shopCard_{goodsId}` | true | 实木物品格底图 |
| `slot_shop_{goodsId}_border` | Image | `slot_shop_{goodsId}` | true | 实木物品格边框 |
| `slot_shop_{goodsId}_icon` | Image | `slot_shop_{goodsId}` | true | 商品官方图标 |
| `label_shopName_{goodsId}` | TextLabel | `panel_shopCard_{goodsId}` | true | 商品中文名称 |
| `label_shopTier_{goodsId}` | TextLabel | `panel_shopCard_{goodsId}` | true | 永久档位与局内增量 |
| `label_shopTotal_{goodsId}` | TextLabel | `panel_shopCard_{goodsId}` | true | 合算总值与硬上限对比 |
| `btn_shop_{goodsId}` | Button | `panel_shopCard_{goodsId}` | true | 商品购买按钮 |
| `img_shopCapped_{goodsId}` | Image | `panel_shopCard_{goodsId}` | false | 满档锁定徽标 |
| `mask_leaderboards` | Image | (root) | false | 排行榜全屏半透遮罩 |
| `panel_leaderboards` | Image | `mask_leaderboards` | true | 四大排行榜主弹窗 |
| `btn_closeBoards` | Button | `panel_leaderboards` | true | 关闭排行榜按钮 |
| `label_leaderboards_title` | TextLabel | `panel_leaderboards` | true | 排行榜标题 |
| `panel_boardTabsBar` | Image | `panel_leaderboards` | true | 4 Tab 书签条底槽 |
| `btn_tab_{key}` | Image | `panel_leaderboards` | true | 4 个书签 Tab（kill/respawn/contribution/coin） |
| `btn_tab_{key}_label` | TextLabel | `btn_tab_{key}` | true | Tab 中文标题 |
| `bar_tabAccent_{key}` | Image | `btn_tab_{key}` | false | 选中态顶部高亮条 |
| `panel_scopeBar` | Image | `panel_leaderboards` | true | 本局实时/全服历史切换条 |
| `btn_scope_room` | Image | `panel_scopeBar` | true | "本局实时 Top10"切换按钮 |
| `btn_scope_global` | Image | `panel_scopeBar` | true | "全服历史 Top10"切换按钮 |
| `label_scopeHint` | TextLabel | `panel_scopeBar` | true | 榜单刷新周期说明 |
| `list_boardRows` | ListView | `panel_leaderboards` | true | Top10 榜单滚动列表（10 行复用池） |
| `row_board_{i}` | Image | `list_boardRows` | false | 榜单第 i 行外框（i=1..10） |
| `row_boardBg_{i}` | Image | `row_board_{i}` | true | 榜单第 i 行背景 |
| `img_rowRankIcon_{i}` | Image | `row_boardBg_{i}` | false | 前 3 名皇冠/奖牌图标 |
| `label_rowRank_{i}` | TextLabel | `row_boardBg_{i}` | true | 排名数字（#1..#10） |
| `label_rowName_{i}` | TextLabel | `row_boardBg_{i}` | true | 玩家昵称（缺省兜底 UID） |
| `label_rowScore_{i}` | TextLabel | `row_boardBg_{i}` | true | 击杀数或复活次数 |
| `label_rowTag_{i}` | TextLabel | `row_boardBg_{i}` | true | 榜首悬赏标签或 UID 尾注 |
| `label_boardEmptyHint` | TextLabel | `panel_leaderboards` | false | 空榜单占位提示 |
| `panel_platformBoardHint` | Image | `panel_leaderboards` | false | 平台原生榜单（贡献/投币）引导面板 |
| `img_platformBoardIcon` | Image | `panel_platformBoardHint` | true | 平台榜单图标 |
| `label_platformBoardTitle` | TextLabel | `panel_platformBoardHint` | true | 平台榜单标题 |
| `label_platformBoardDesc` | TextLabel | `panel_platformBoardHint` | true | 平台托管说明 |
| `btn_openPlatformBoard` | Button | `panel_platformBoardHint` | true | 打开平台原生榜单按钮 |

## 三、交互逻辑

### 功能组：战斗扫视 HUD（血条、刀槽重铸、控制状态与属性微标）

#### 交互 1：主血条、护盾叠加条与刀阵缺口实时更新

| 字段 | 内容 |
|------|------|
| 触发方式 | 自动触发 |
| 触发节点 | `panel_combatHud` |
| 效果描述 | 接收服务端状态或本地帧步进后，经脏检查更新血条百分比与生命数值、无敌护盾条显隐、榜首皇冠角标、1~8 号分格刀槽存活/碎裂缺口（不重排槽位），以及左侧 6 项常驻成长微标与满上限 MAX 徽标 |

**中间态：**

| 节点 | 属性变化 | 持续时间 |
|------|---------|---------|
| `bar_hp` | Percent = 当前生命百分比（0~100） | 持续到下次血量变化 |
| `bar_shieldOverlay` | Visible = true，Percent = 护盾剩余百分比 | 最多 MAX_SHIELD_DURATION 秒 |
| `badge_leaderTop` | Visible = true（当玩家为当前榜首时） | 持续到榜首易主 |
| `img_bladeSlot_{i}` | Visible = true（i <= bladeCount）；碎裂槽位 Opacity = 0.55，文本显示叉号 | 持续到修复或重铸 |
| `badge_statCap_{key}` | Visible = true（当对应属性达硬上限时） | 持续到局内重置 |

**结束态：**

| 节点 | 属性恢复 |
|------|---------|
| `bar_shieldOverlay` | Visible = false，Percent = 0 |
| `badge_leaderTop` | Visible = false |

#### 交互 2：0 刀保底 3 秒扇形重铸读条

| 字段 | 内容 |
|------|------|
| 触发方式 | 自动触发 |
| 触发节点 | `panel_reforge` |
| 效果描述 | 存活状态下当所有刀槽碎裂且重铸剩余时间大于 0 时，隐藏纯文本存活数并弹出重铸面板，扇形进度环与倒计时同步递减，并触发循环警告特效；重铸完成或死亡时收起 |

**中间态：**

| 节点 | 属性变化 | 持续时间 |
|------|---------|---------|
| `panel_reforge` | Visible = true | REFORGE_DURATION 秒 |
| `fx_reforgeWarn` | Visible = true | REFORGE_DURATION 秒 |
| `ring_reforge` | Percent = 剩余重铸时间百分比（100 递减到 0） | REFORGE_DURATION 秒 |
| `label_reforge` | Text = 保留 1 位小数的秒数（如 "2.1s"） | REFORGE_DURATION 秒 |
| `label_bladeAlive` | Visible = false | REFORGE_DURATION 秒 |

**结束态：**

| 节点 | 属性恢复 |
|------|---------|
| `panel_reforge` | Visible = false |
| `fx_reforgeWarn` | Visible = false |
| `label_bladeAlive` | Visible = true |

#### 交互 3：控制状态独立倒计时与主动道具实木槽交互

| 字段 | 内容 |
|------|------|
| 触发方式 | 点击 |
| 触发节点 | `btn_useHeldItem` |
| 效果描述 | 持有道具且未处于眩晕/死亡状态时按钮启用，显示道具中文名与图标，点击后向服务端发起使用主动道具意图；处于无敌、眩晕或减速时分别显示对应控制徽标并独立按 0.1s 刻度倒计时，眩晕期间按钮置灰禁用并显示眩晕禁用红标，点击被拦截提示 |

**中间态：**

| 节点 | 属性变化 | 持续时间 |
|------|---------|---------|
| `panel_ctrlShield` | Visible = true（无敌中） | 最多 MAX_SHIELD_DURATION 秒 |
| `panel_ctrlStun` | Visible = true（眩晕中） | 最多 3 秒 |
| `panel_ctrlSlow` | Visible = true（减速中） | 最多 10 秒 |
| `btn_useHeldItem` | 可用时 Disabled = false、Opacity = 1.0；眩晕或无道具时 Disabled = true、Opacity = 0.78 | 持续到状态变化 |
| `badge_heldLock` | Visible = true（持有道具且眩晕中） | 眩晕持续期间 |

**结束态：**

| 节点 | 属性恢复 |
|------|---------|
| `panel_ctrlShield` | Visible = false |
| `panel_ctrlStun` | Visible = false |
| `panel_ctrlSlow` | Visible = false |
| `badge_heldLock` | Visible = false |

### 功能组：榜首追踪与分层 FX 防刷屏

#### 交互 4：榜首追踪方向箭边缘游走与距离淡出

| 字段 | 内容 |
|------|------|
| 触发方式 | 自动触发 |
| 触发节点 | `img_leaderArrow` |
| 效果描述 | 当榜首存活且距本地玩家不小于 25m 时显示方向箭与距离标签，坐标经热区避让算法裁剪到顶部系统栏、左右安全区、左下摇杆及右下跳跃区之外，并按实时朝向旋转与显示米数；距离小于 25m 或自己即为榜首时隐藏 |

**中间态：**

| 节点 | 属性变化 | 持续时间 |
|------|---------|---------|
| `img_leaderArrow` | Visible = true，Opacity = 1.0 | 持续到距离小于 25m 或榜首死亡 |
| `bg_leaderArrowDist` | Visible = true，Opacity = 1.0 | 持续到距离小于 25m 或榜首死亡 |

**结束态：**

| 节点 | 属性恢复 |
|------|---------|
| `img_leaderArrow` | Visible = false，Opacity = 0.0 |
| `bg_leaderArrowDist` | Visible = false，Opacity = 0.0 |

#### 交互 5：高优战斗事件轻播报条与低优事件冷却节流

| 字段 | 内容 |
|------|------|
| 触发方式 | 自动触发 |
| 触发节点 | `panel_fxBanner` |
| 效果描述 | 高优事件（保底重铸、榜首悬赏、击杀/被击杀、保级补恢复、眩晕）展示中上方自定义轻播报条，由帧步进计时 1.8 秒后自动隐藏；高频低优事件（非 0 刀碎刀、破冰按 dropKind 分类、受击、灵魂球等）按 0.8 秒同类型冷却节流后走原生飘字提示 |

**中间态：**

| 节点 | 属性变化 | 持续时间 |
|------|---------|---------|
| `panel_fxBanner` | Visible = true | BANNER_DURATION 秒（帧步进驱动） |

**结束态：**

| 节点 | 属性恢复 |
|------|---------|
| `panel_fxBanner` | Visible = false |

### 功能组：死亡复活与永久成长商城

#### 交互 6：死亡弹窗、15 秒支付暂停锁与取消恢复

| 字段 | 内容 |
|------|------|
| 触发方式 | 点击 |
| 触发节点 | `btn_shop_blade100_keep_respawn` / `btn_shop_blade100_coin_respawn` / `btn_cancelPause` |
| 效果描述 | 玩家阵亡后显示全屏遮罩与左右分栏商城弹窗，实时刷新自动复活倒计时与进度条；金豆保级卡片动态列出将被清零的局内成长项与持有道具；点击付费复活后开启 15 秒支付暂停锁，露出暂停横幅与取消按钮冻结倒计时；点击取消支付恢复按钮解除暂停锁继续倒计时 |

**中间态：**

| 节点 | 属性变化 | 持续时间 |
|------|---------|---------|
| `mask_respawn` | Visible = true | 持续到复活完成 |
| `panel_pauseLockBanner` | Visible = true（isPaused = true 时） | 最长 RESPAWN_PAUSE_MAX_SECONDS 秒 |
| `btn_cancelPause` | Disabled = false | 暂停锁期间 |

**结束态：**

| 节点 | 属性恢复 |
|------|---------|
| `mask_respawn` | Visible = false |
| `panel_pauseLockBanner` | Visible = false |

#### 交互 7：永久成长商城购买与满档置灰锁定

| 字段 | 内容 |
|------|------|
| 触发方式 | 点击 |
| 触发节点 | `btn_shop_{goodsId}` |
| 效果描述 | 点击未满档的永久属性或减复活道具购买按钮后拉起对应商品购买面板；达到上限（永久属性 2 档、减复活道具 12 个）时对应按钮置灰禁用、文案切换为已满档并显示满档锁印，再次点击被本地拦截提示 |

**中间态：**

| 节点 | 属性变化 | 持续时间 |
|------|---------|---------|
| `btn_shop_{goodsId}` | 满档时 Disabled = true，ButtonText = "已满档" | 永久保持 |
| `img_shopCapped_{goodsId}` | Visible = true | 永久保持 |

### 功能组：四大排行榜 4 Tab 弹窗

#### 交互 8：点击右上角迷你榜打开与关闭四榜弹窗

| 字段 | 内容 |
|------|------|
| 触发方式 | 点击 |
| 触发节点 | `btn_openBoards` |
| 效果描述 | 点击右上角迷你人屠榜卡片后打开四大排行榜弹窗，默认定位到人屠榜本局实时 Top10；点击弹窗右上角关闭按钮后收起排行榜弹窗 |

**中间态：**

| 节点 | 属性变化 | 持续时间 |
|------|---------|---------|
| `mask_leaderboards` | Visible = true | 持续到点击 `btn_closeBoards` |

**结束态：**

| 节点 | 属性恢复 |
|------|---------|
| `mask_leaderboards` | Visible = false |

#### 交互 9：排行榜 4 个书签 Tab 与房间/全服子范围切换

| 字段 | 内容 |
|------|------|
| 触发方式 | 点击 |
| 触发节点 | `btn_tab_{key}` / `btn_scope_room` / `btn_scope_global` / `btn_openPlatformBoard` |
| 效果描述 | 切换至人屠榜或复活榜时显示子范围切换栏及 10 行列表复用池（支持本局实时 Top10 与全服历史 Top10 切换，全服缺省昵称自动回退房间缓存昵称或 UID，本人行高亮显示）；切换至贡献榜或投币榜时隐藏子范围栏与列表，显示平台原生榜单引导卡及入口按钮，点击按钮通知外部打开平台榜单 |

**中间态：**

| 节点 | 属性变化 | 持续时间 |
|------|---------|---------|
| `bar_tabAccent_{key}` | Visible = true（当前激活 Tab） | 持续到切换其他 Tab |
| `panel_scopeBar` | Visible = true（kill/respawn）；Visible = false（contribution/coin） | 持续到切换 Tab |
| `panel_platformBoardHint` | Visible = true（contribution/coin）；Visible = false（kill/respawn） | 持续到切换 Tab |
| `row_board_{i}` | Visible = true（前 N 条有效榜单行） | 持续到榜单数据刷新或关闭 |

## 四、关键常量

| 常量名 | 值 | 用途 |
|--------|-----|------|
| `BANNER_DURATION` | 1.8 | 高优战斗轻播报条自动停留时间（秒） |
| `TIP_THROTTLE_SECONDS` | 0.8 | 低优高频战斗事件同类型冷却节流间隔（秒） |
| `REFORGE_DURATION` | 3.0 | 0 刀保底重铸进度环总时长（秒） |
| `MAX_BLADE_SLOTS` | 8 | 战斗 HUD 刀阵分格槽位最大数量 |
| `MAX_SHIELD_DURATION` | 15.0 | 无敌护盾叠加条百分比换算基准上限（秒） |
| `LEADER_ARROW_FADE_DIST` | 25.0 | 榜首追踪方向箭显示距离阈值（米） |
| `MAX_PERM_STEPS` | 2 | 6 项永久成长属性各自最大购买档位 |
| `MAX_RESPAWN_CHARMS` | 12 | 减复活道具最大购买数量 |
| `RESPAWN_CHARM_REDUCTION` | 5 | 每个减复活道具缩短等待时间（秒） |
| `RESPAWN_PAUSE_MAX_SECONDS` | 15.0 | 发起付费复活时的倒计时暂停锁最大时长（秒） |
| `LEADERBOARD_TOP_LIMIT` | 10 | 四大排行榜列表复用池最大行数 |
| `LEADERBOARD_BROADCAST_INTERVAL` | 3.0 | 房间实时排行榜与榜首状态服务端同步周期（秒） |

## 五、设计意图

本模块群为《百人转刀大比拼》的完整运行时客户端 UI，采用蛋仔浅白底座与星露谷实木信息卡融合风格，通过“0.2s 战斗扫视层”与“死亡/休整决策层”分离，保证百人乱斗场景下的低遮挡高可读性以及阵亡等待期间的商业化与成长决策效率。

玩家核心操作路径如下：战斗期间通过顶部主血条、8 分格刀槽（碎裂保留缺口、0 刀切换 3 秒扇形重铸环）、左侧 6 项常驻属性微标与中心外围控制胶囊快速把握战况；在右下角跳跃键左上方 45° 安全扇区通过实木道具槽（或 PC 端 E 键）释放主动道具；通过边缘避让游走的榜首追踪箭追击或规避榜首，点击右上角常驻 Top3 迷你榜随时呼出四大排行榜 4 Tab 弹窗查阅房间实时或全服历史排名。阵亡时全屏聚焦左右分栏复活商城弹窗，左栏强引导金豆保级复活（明示清零损失与 3 秒支付快照保障）并提供乐园币与自动复活选项，点击付费复活即触发 15 秒支付暂停锁并支持随时取消恢复；右栏提供 6 项永久属性与减复活道具购买及局内硬上限对照。

在性能与稳定性边界上，所有视图通过 `Init` 一次性建树并缓存控件引用，配合脏检查过滤使运行期零递归节点遍历、零无效属性写入；高频战报通过分层防刷屏机制避免消息队列拥塞；双画幅自适应布局确保在 16:9、19.5:9 全面屏及异常分辨率回退下均不遮挡左下摇杆、右下跳跃与顶部原生系统栏；所有视图在 `Destroy` 时显式断开信号连接并移除根节点，杜绝重复挂载与内存泄漏。
