# 百人转刀大比拼

本词汇表统一《百人转刀大比拼》中玩家、策划与研发共同使用的核心领域语言，不包含底层技术或工具链实现细节。每个概念均给出**中文**与**英文**对照：沟通与文档使用中文，代码标识符与模块命名若涉及该概念，统一使用括号内的英文。

## Language

### 核心战斗与刀阵

**刀阵（BladeRing）**:
环绕玩家持续旋转的全部刀子组成的攻防一体阵型，既是进攻武器也是物理护盾。
_Avoid_: 刀圈、飞刀群、环绕物 / KnifeCircle, OrbitBlades

**刀槽（BladeSlot）**:
刀阵上均匀分布的固定位置；槽内刀子碎裂后会保留物理缺口而不会重新排布。
_Avoid_: 刀位、轨道槽 / KnifeIndex

**刀耐久（BladeDurability）**:
单把刀在刀碰刀对抗中可承受的损耗值，归零时该刀碎裂消失。
_Avoid_: 刀血量、刀护甲 / BladeHP

**保底重铸（Reforge）**:
存活状态下刀阵内所有刀子全部碎裂后自动启动的再生倒计时，到期后自动再生 1 把满耐久刀以防陷入无刀死锁。
_Avoid_: 自动回刀、0 刀补偿、刀复活 / AutoRestore

**无敌保护罩（Shield）**:
出生或拾取无敌道具后获得的免疫伤害与控制的护盾状态，期间可破冰发育但不可撞碎他人刀阵或伤害其他玩家。
_Avoid_: 出生保护、无敌帧、金身 / Invincible, SpawnProtection

**受击保护（HitGuard）**:
同一攻击者在极短时间内连续命中同一目标本体时的伤害保护间隔，用于防止单瞬间叠加多次本体伤害。
_Avoid_: 无敌罩、霸体 / IFrame, DamageShield

### 竞技场与拾取物

**竞技场（Arena）**:
供 10~100 名玩家随时加入并展开实时乱斗的开放战斗区域。
_Avoid_: 地图、战场、场地 / Map, Field

**冰封道具（IceBlock）**:
刷新在竞技场内、需用刀阵击破且不消耗刀耐久的资源体，按血量与奖励价值分为普通冰封与稀有冰封。
_Avoid_: 冰块、资源箱、野怪 / FrozenBox, Crate

**升级道具（UpgradeItem）**:
击破冰封后即刻生效的成长或恢复类道具，拾取时同时会将刀阵中全部刀子恢复至满耐久。
_Avoid_: 被动道具、属性球、强化卡 / PassiveItem, BuffOrb

**持有道具（HeldItem）**:
击破冰封后顶在头顶备用、由玩家主动释放的消耗型道具（冰雪球 `Snowball`、震撼弹 `Flashbang`、传送符 `Teleport`、恢复药 `Potion`）；同时最多持有 1 种，拾取新道具会直接替换旧道具且不触发回刀。
_Avoid_: 主动技能、头顶道具、背包道具 / ActiveSkill, HeadItem

**灵魂强化球（SoulOrb）**:
玩家死亡时在原地掉落的无冰封即食战利品，触碰后立即获得随机升级并回满刀阵。
_Avoid_: 尸体掉落、经验球、击杀宝箱 / DeathDrop, LootBall

### 属性与成长

**局内属性（RunStats）**:
单次存活期间通过破冰与拾取灵魂强化球累积的成长档位，除金豆保级复活外死亡即清零。
_Avoid_: 临时属性、单局加成 / TempStats, SessionBuff

**永久属性（PermStats）**:
通过金豆购买并持久保留的开局基础成长档位，与局内属性叠加但设有独立的较低上限。
_Avoid_: 氪金属性、常驻加成 / PaidStats, MetaStats

**溢出补偿（OverflowBonus）**:
某项属性已达硬上限后再次获得同类升级时，转而触发的回满刀阵加额外回复生命的保底收益。
_Avoid_: 满级转化、重复补偿 / CapFallback

### 榜首、复活与商业化

**榜首（Leader）**:
当前房间内人屠榜排名第 1 的玩家，享有全图高亮与方向指引标记，自身属性不削弱。
_Avoid_: 领头羊、Boss、第一名 / King, TopPlayer

**榜首悬赏（LeaderBounty）**:
击杀当前榜首后立即获得的满血、满刀与额外随机升级奖励。
_Avoid_: 终结赏金、首杀奖励 / ShutdownReward

**自动复活（AutoRespawn）**:
死亡后等待复活倒计时结束的免费复活方式，复活后清空局内属性与持有道具、保留永久属性。
_Avoid_: 免费复活、默认复活 / FreeRespawn

**乐园币复活（CoinRespawn）**:
消耗乐园币立即跳过复活等待的复活方式，复活后清空局内属性与持有道具、保留永久属性。
_Avoid_: 投币复活、快速复活 / FastRespawn

**金豆保级复活（KeepRespawn）**:
消耗金豆立即跳过复活等待并完整保留局内属性、永久属性与持有道具，同时回满血量与刀阵的复活方式。
_Avoid_: 原地复活、保留复活、付费复活 / PaidRespawn, BeanRespawn

**减复活道具（RespawnCharm）**:
使用金豆购买的永久道具，用于缩短每次死亡的复活等待时间并设有购买上限。
_Avoid_: 复活加速卡、减 CD 道具 / RespawnItem

### 排行榜

**人屠榜（KillBoard）**:
按击杀玩家数排名的榜单，区分房间内实时榜与全服历史总榜。
_Avoid_: 击杀榜、战力榜 / SlayerRank

**复活榜（RespawnBoard）**:
按累计复活次数排名的榜单，区分房间内实时榜与全服历史总榜。
_Avoid_: 死亡榜、重生榜 / DeathRank

### GM 沙盒靶场

**批量撒点（BatchSpawn）**:
在 Studio 靶场中按指定数量一次性把多个假人铺满竞技场的调试操作；重复执行会先清空上一批假人再重新铺。
_Avoid_: 批量刷怪、一键铺怪 / MassSpawn

**撒点禁区（SpawnExclusionZone）**:
批量撒点时不落点的圆形区域，由场上最高等级刀阵的覆盖范围构成，避免新假人一出生就被最强刀阵扫碎。
_Avoid_: 安全区、避让区 / NoSpawnZone

### 竞技场 AI 与生态

**竞技场机器人（ArenaBot）**:
在正式对局中参与破冰发育、刀阵对抗、房间实时榜单与榜首悬赏的自动补位机器人单位；与真人共享同一套战斗、状态与道具权威规则，但不收发个人 UI、不参与商城且绝不污染全服历史总榜。
_Avoid_: 人机、假人、NPC / BotUnit, AiDummy, NPC

**人口水位（PopulationTarget）**:
房间内维持的“在线真人 + 竞技场机器人”目标活跃人数（默认 30 人，上限 100 人）；不足时按节流节奏自动补位，真人加入导致超额时优先在机器人死亡或处于视野外时优雅退场。
_Avoid_: 机器人上限、补位人数 / BotCap, RoomFillCount

**行为原型（BotArchetype）**:
决定竞技场机器人效用偏好的性格模板（发育流 `farmer`、好战流 `brawler`、拾荒流 `scavenger`、猎榜流 `hunter`），与难度梯队组合产生多层次生态行为差异。
_Avoid_: AI 类型、性格标签 / AiStyle, BotPersona
