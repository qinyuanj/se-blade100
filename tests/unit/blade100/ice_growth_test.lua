local FakeHost = require("tests.support.fake_host")
local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local Spawner = require("server.combat_arena.api").Spawner
local Runtime = require("server.app.api").Runtime

describe("blade100 dynamic ice target & refill quota (R-042, R-043)", function()
  it("在线人数为 10/20/50/100 时动态冰封目标数精确为 114/138/210/330 且受 [110, 330] 钳制", function()
    assert.are.equal(110, Spawner.target_ice_count(0))
    assert.are.equal(110, Spawner.target_ice_count(5))
    assert.are.equal(114, Spawner.target_ice_count(10))
    assert.are.equal(138, Spawner.target_ice_count(20))
    assert.are.equal(210, Spawner.target_ice_count(50))
    assert.are.equal(330, Spawner.target_ice_count(100))
    assert.are.equal(330, Spawner.target_ice_count(110))
  end)

  it("补刷节流单次最多补充缺口的 35%（向上取整）且至少 2 个", function()
    assert.are.equal(0, Spawner.refill_quota(114, 114))
    assert.are.equal(0, Spawner.refill_quota(120, 114))
    assert.are.equal(1, Spawner.refill_quota(113, 114))
    assert.are.equal(2, Spawner.refill_quota(112, 114))
    assert.are.equal(2, Spawner.refill_quota(111, 114))
    assert.are.equal(40, Spawner.refill_quota(0, 114))
    assert.are.equal(116, Spawner.refill_quota(0, 330))
  end)

  it("普通冰封占 80%、稀有冰封占 20% 且掉落严格遵循分层池", function()
    assert.are.equal("normal", Spawner.roll_ice_kind(function() return 0.0 end))
    assert.are.equal("normal", Spawner.roll_ice_kind(function() return 0.799 end))
    assert.are.equal("rare", Spawner.roll_ice_kind(function() return 0.80 end))
    assert.are.equal("rare", Spawner.roll_ice_kind(function() return 0.99 end))

    -- 验证普通池只产出 {1..6, 8, Teleport, Potion}，稀有池只产出 {1(2x), 2(2x), 7, Snowball, Flashbang}
    local normalAllowed = {
      blade_level = true, blade_count = true, blade_speed = true,
      blade_length = true, walk_speed = true, max_health = true,
      heal_all = true, Teleport = true, Potion = true,
    }
    local rareCounts = {}
    for step = 0, 99 do
      local r = (step + 0.5) / 100
      local dn = Spawner.roll_ice_drop("normal", function() return r end)
      assert.is_true(normalAllowed[dn.id] == true)
      local dr = Spawner.roll_ice_drop("rare", function() return r end)
      rareCounts[dr.id] = (rareCounts[dr.id] or 0) + 1
    end
    assert.is_nil(rareCounts.heal_all)
    assert.is_nil(rareCounts.Teleport)
    assert.is_nil(rareCounts.Potion)
    assert.is_true((rareCounts.blade_level or 0) > (rareCounts.shield or 0))
    assert.is_true((rareCounts.blade_count or 0) > (rareCounts.Snowball or 0))
    assert.is_true((rareCounts.Flashbang or 0) > 0)
  end)

  it("Runtime 目标数随 10/20/50/100 在线人数精确切换为 114/138/210/330", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 77 })
    local rt = Runtime.new(host)
    local checkpoints = { [10] = 114, [20] = 138, [50] = 210, [100] = 330 }
    for i = 1, 100 do
      rt:on_player_join("u" .. i, "U" .. i)
      if checkpoints[i] then
        assert.are.equal(checkpoints[i], rt:get_ice_target_count())
      end
    end
  end)
end)

describe("blade100 runtime dynamic ice refill & spacing (R-042, R-043)", function()
  local function count_map(tbl)
    local n = 0
    for _ in pairs(tbl) do
      n = n + 1
    end
    return n
  end

  it("每 2.0s 节流补刷冰封并按在线人数伸缩目标数，且全在安全区、不重叠不贴脸", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host)

    for i = 1, 10 do
      rt:on_player_join("p" .. i, "P" .. i)
    end
    assert.are.equal(114, rt:get_ice_target_count())

    -- 2.0s 前不补刷
    host:tick_frames(rt, 59, 1 / 30)
    assert.are.equal(0, count_map(host:get_ice_blocks()))

    -- 到达 2.0s（60 帧）触发首次节流补刷：ceil(114 * 0.35) = 40
    host:tick_frames(rt, 1, 1 / 30)
    local blocks = host:get_ice_blocks()
    assert.are.equal(40, count_map(blocks))

    -- 校验安全区 [-185, 185]^2、互相间距 >= 4.5m、距存活玩家 >= 8.0m、血量 30/80 且均已前置 roll 预览道具
    local list = {}
    for _, b in pairs(blocks) do
      list[#list + 1] = b
      assert.is_true(Geometry.is_in_safe_zone(b.x, b.z))
      assert.is_not_nil(b.rewardKind)
      assert.is_not_nil(b.rewardId)
      if b.kind == "normal" then
        assert.are.equal(30, b.hp)
        assert.are.equal(30, b.maxHp)
      else
        assert.are.equal("rare", b.kind)
        assert.are.equal(80, b.hp)
        assert.are.equal(80, b.maxHp)
      end
      for i = 1, 10 do
        local px, _, pz = host.get_player_position("p" .. i)
        assert.is_true(Geometry.xz_distance(b.x, b.z, px, pz) >= 8.0 - 1e-9)
      end
    end
    for i = 1, #list do
      for j = i + 1, #list do
        assert.is_true(Geometry.xz_distance(list[i].x, list[i].z, list[j].x, list[j].z) >= 4.5 - 1e-9)
      end
    end

    -- 扩容到 50 人时目标变为 210，持续运行多个 2.0s 周期后收敛至 210 并出现普通与稀有两类
    for i = 11, 50 do
      rt:on_player_join("p" .. i, "P" .. i)
    end
    assert.are.equal(210, rt:get_ice_target_count())
    for _ = 1, 20 do
      host:tick_frames(rt, 60, 1 / 30)
    end
    assert.are.equal(210, count_map(host:get_ice_blocks()))

    local normalCnt, rareCnt = 0, 0
    for _, b in pairs(host:get_ice_blocks()) do
      if b.kind == "normal" then
        normalCnt = normalCnt + 1
      elseif b.kind == "rare" then
        rareCnt = rareCnt + 1
      end
    end
    assert.is_true(normalCnt > 0 and rareCnt > 0)
    assert.is_true(normalCnt > rareCnt)
  end)

  it("所有候选刷新点被贴脸占据时跳过本次刷新而不会重叠或死循环", function()
    local host = FakeHost.new({
      start_time = 0.0,
      -- 固定落点 (0, 0)，玩家就在 (0, 0)，间距 < 8m 必被拒绝
      rand_seq = {},
      seed = 1,
    })
    local rt = Runtime.new(host)
    rt:on_player_join("p1", "Alice")
    host:set_player_position("p1", 0.0, 2.0, 0.0)

    local seq = {}
    for _ = 1, 5000 do
      seq[#seq + 1] = 0.5
    end
    host:set_rand_seq(seq)
    host:tick_frames(rt, 60, 1 / 30)

    assert.are.equal(0, count_map(host:get_ice_blocks()))
  end)
end)

describe("blade100 swept blade vs ice block & cooldown (R-020)", function()
  local function find_ice_by_kind(blocks, wantKind)
    local ids = {}
    for id, b in pairs(blocks) do
      if b.kind == wantKind then
        ids[#ids + 1] = id
      end
    end
    table.sort(ids)
    return ids[1] and blocks[ids[1]] or nil
  end

  it("几何扫掠扇区精确判定相交并计算最早命中比例 uHit", function()
    -- 圆在正前方 (3.0, 0), 半径 1.2, alpha_max = asin(0.4) ≈ 0.4115168
    local hit0, u0 = Geometry.swept_blade_circle_hit(0, 0, 0.6, 3.6, 0.0, 0.1, 3.0, 0.0, 1.2)
    assert.is_true(hit0)
    assert.is_near(0.0, u0, 1e-9)

    -- 起始在入口角之前 0.05 rad，本帧扫过 0.10 rad -> 在 u = 0.5 命中
    local enterAngle = -math.asin(1.2 / 3.0)
    local hit1, u1 = Geometry.swept_blade_circle_hit(0, 0, 0.6, 3.6, enterAngle - 0.05, 0.10, 3.0, 0.0, 1.2)
    assert.is_true(hit1)
    assert.is_near(0.5, u1, 1e-6)

    -- 已离开圆后继续前转 -> 不命中
    local hit2 = Geometry.swept_blade_circle_hit(0, 0, 0.6, 3.6, 0.5, 0.15, 3.0, 0.0, 1.2)
    assert.is_false(hit2)

    -- 超出外端 rOut + R -> 不命中
    local hit3 = Geometry.swept_blade_circle_hit(0, 0, 0.6, 3.6, -0.2, 0.4, 5.0, 0.0, 1.2)
    assert.is_false(hit3)
  end)

  it("无敌罩期间允许正常破冰，按 bladeMaxDur 扣冰封血量且不耗自身刀耐久，遵守 0.20s 冷却与 2.5m 高度差", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host)

    rt:on_player_join("seed_bot", "Seed")
    host:tick_frames(rt, 60, 1 / 30)
    rt:on_player_leave("seed_bot")

    local normalIce = find_ice_by_kind(host:get_ice_blocks(), "normal")
    assert.is_not_nil(normalIce)
    assert.are.equal(30, normalIce.hp)

    -- t = 2.0 加入 p1（带有 5s 无敌保护罩）并放到冰封左侧 2.0m（+X 方向扫掠穿过冰封）
    rt:on_player_join("p1", "Alice")
    local char1 = host:get_character("p1")
    assert.is_true(char1.attrs.B_ShieldEnd > host.now())

    -- 先测高度差 > 2.5m 不命中
    host:set_player_position("p1", normalIce.x - 2.0, normalIce.y + 2.6, normalIce.z)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(30, host:get_ice_blocks()[normalIce.id].hp)

    -- 回到同高度 -> 第 1 次命中扣 10 HP（剩 20），刀耐久与掩码不损耗
    host:set_player_position("p1", normalIce.x - 2.0, normalIce.y, normalIce.z)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(20, host:get_ice_blocks()[normalIce.id].hp)
    assert.are.equal(7, char1.attrs.B_Mask)
    local p1 = rt:get_player("p1")
    assert.same({ 10, 10, 10 }, p1.blades)

    -- 冷却 < 0.20s 内（接下来 5 帧共 5/30 = 0.167s）不再扣血
    host:tick_frames(rt, 5, 1 / 30)
    assert.are.equal(20, host:get_ice_blocks()[normalIce.id].hp)

    -- 第 6 帧满 0.20s 冷却后再次命中扣 10 HP（剩 10），仍不耗刀耐久
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(10, host:get_ice_blocks()[normalIce.id].hp)
    assert.same({ 10, 10, 10 }, p1.blades)
  end)
end)

describe("blade100 ice break ownership & deterministic tie-break (R-021)", function()
  local function find_normal_ice(blocks)
    local ids = {}
    for id, b in pairs(blocks) do
      if b.kind == "normal" then
        ids[#ids + 1] = id
      end
    end
    table.sort(ids)
    return blocks[ids[1]]
  end

  local function place_for_uhit(host, userId, ice, dist, uWant)
    local alphaMax = math.asin(Config.ICE_BLOCK_RADIUS / dist)
    local dTheta = math.rad(Config.BASE_BLADE_SPEED_DEG) * Config.FIXED_DT
    local phi = alphaMax + uWant * dTheta
    local px = ice.x - dist * math.cos(phi)
    local pz = ice.z - dist * math.sin(phi)
    host:set_player_position(userId, px, ice.y, pz)
  end

  it("同帧多人造成致命一击时优先归属扫掠最早命中者（无视 UserId 大小与入场顺序）", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host)

    rt:on_player_join("seed_bot", "Seed")
    host:tick_frames(rt, 60, 1 / 30)
    rt:on_player_leave("seed_bot")

    local ice = find_normal_ice(host:get_ice_blocks())
    assert.is_not_nil(ice)

    -- 先由临时玩家削减到 10 HP（留 1 刀致命）
    rt:on_player_join("prep", "Prep")
    host:set_player_position("prep", ice.x - 2.0, ice.y, ice.z)
    host:tick_frames(rt, 1, 1 / 30) -- 30 -> 20
    host:tick_frames(rt, 6, 1 / 30) -- 20 -> 10
    rt:on_player_leave("prep")
    assert.are.equal(10, host:get_ice_blocks()[ice.id].hp)

    -- 让 p_a_late 先入场（uHit = 0.75），p_z_early 后入场（uHit = 0.25）
    rt:on_player_join("p_a_late", "Late")
    rt:on_player_join("p_z_early", "Early")
    place_for_uhit(host, "p_a_late", ice, 3.0, 0.75)
    place_for_uhit(host, "p_z_early", ice, 3.0, 0.25)

    -- 设定冰箱前置预览道具为 blade_level；破冰只生成世界掉落物，不直接发奖
    local rtIce = rt.iceBlocks[ice.id]
    rtIce.rewardKind = "upgrade"
    rtIce.rewardId = "blade_level"
    rtIce.rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL
    host:tick_frames(rt, 1, 1 / 30)

    assert.is_nil(host:get_ice_blocks()[ice.id])
    -- 破冰瞬间两人均未直接升级（需等防瞬吸解锁后本体触碰拾取）
    assert.are.equal(1, host:get_character("p_z_early").attrs.B_Level)
    assert.are.equal(1, host:get_character("p_a_late").attrs.B_Level)

    local batches = host:get_fx_batches()
    local lastBatch = batches[#batches]
    local breakEvents = 0
    local spawnedDropId = nil
    for _, ev in ipairs(lastBatch) do
      if ev.type == "ice_break" and ev.iceId == ice.id then
        breakEvents = breakEvents + 1
        assert.are.equal("p_z_early", ev.killerId)
        assert.are.equal("blade_level", ev.rewardId)
        spawnedDropId = ev.dropId
      end
    end
    assert.are.equal(1, breakEvents)
    assert.is_not_nil(spawnedDropId)
    local drop = host:get_world_drops()[spawnedDropId]
    assert.is_not_nil(drop)
    assert.are.equal("blade_level", drop.rewardId)
  end)

  it("同帧扫掠命中时间相等时按 UserId 字典序唯一归属破冰者并生成世界掉落物", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host)

    rt:on_player_join("seed_bot", "Seed")
    host:tick_frames(rt, 60, 1 / 30)
    rt:on_player_leave("seed_bot")

    local ice = find_normal_ice(host:get_ice_blocks())
    rt:on_player_join("prep", "Prep")
    host:set_player_position("prep", ice.x - 2.0, ice.y, ice.z)
    host:tick_frames(rt, 1, 1 / 30)
    host:tick_frames(rt, 6, 1 / 30)
    rt:on_player_leave("prep")

    -- u_beta 先入场，u_alpha 后入场，两者均精确在 u = 0.50 命中
    rt:on_player_join("u_beta", "Beta")
    rt:on_player_join("u_alpha", "Alpha")
    place_for_uhit(host, "u_beta", ice, 3.0, 0.50)
    place_for_uhit(host, "u_alpha", ice, 3.0, 0.50)

    local rtIce = rt.iceBlocks[ice.id]
    rtIce.rewardKind = "upgrade"
    rtIce.rewardId = "blade_level"
    rtIce.rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL
    host:tick_frames(rt, 1, 1 / 30)

    assert.is_nil(host:get_ice_blocks()[ice.id])
    local lastBatch = host:get_fx_batches()[#host:get_fx_batches()]
    local sawBreak = false
    for _, ev in ipairs(lastBatch) do
      if ev.type == "ice_break" and ev.iceId == ice.id then
        sawBreak = true
        assert.are.equal("u_alpha", ev.killerId)
        assert.are.equal("blade_level", ev.rewardId)
      end
    end
    assert.is_true(sawBreak)
  end)
end)

describe("blade100 growth, caps, overflow, repair & held-item occupancy (R-001~003, R-010, R-013, R-030, R-035)", function()
  local function setup_arena_with_ice(kindWanted)
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host)
    rt:on_player_join("seed_bot", "Seed")
    host:tick_frames(rt, 60, 1 / 30)
    rt:on_player_leave("seed_bot")

    local found = {}
    local ids = {}
    for id, _ in pairs(host:get_ice_blocks()) do
      ids[#ids + 1] = id
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
      local b = host:get_ice_blocks()[id]
      if not kindWanted or b.kind == kindWanted then
        found[#found + 1] = b
      end
    end
    return host, rt, found
  end

  local function set_ice_preroll(rt, ice, kind, randVal)
    local rolled = Spawner.roll_ice_drop(kind, function() return randVal end)
    local rtIce = rt.iceBlocks[ice.id]
    rtIce.rewardKind = rolled.kind
    rtIce.rewardId = rolled.id
    rtIce.rewardType = rolled.type
    return rolled
  end

  local function find_drop_for_ice(host, iceId)
    local batches = host:get_fx_batches()
    for b = #batches, 1, -1 do
      for _, ev in ipairs(batches[b]) do
        if ev.type == "ice_break" and ev.iceId == iceId and ev.dropId then
          return host:get_world_drops()[ev.dropId], ev.dropId
        end
      end
    end
    return nil, nil
  end

  local function break_ice_with_roll(host, rt, userId, ice, randVal)
    set_ice_preroll(rt, ice, ice.kind, randVal)
    host:set_player_position(userId, ice.x - 2.0, ice.y, ice.z)
    while host:get_ice_blocks()[ice.id] do
      host:tick_frames(rt, 6, 1 / 30)
    end
    -- 破冰掉出世界掉落物：推进 0.45s 防瞬吸锁定期（15 帧 = 0.50s），再本体走到掉落物坐标拾取
    local drop = find_drop_for_ice(host, ice.id)
    assert.is_not_nil(drop)
    host:tick_frames(rt, 15, 1 / 30)
    host:set_player_position(userId, drop.x, drop.y or ice.y, drop.z)
    host:tick_frames(rt, 1, 1 / 30)
  end

  it("纯属性成长：1~6 项升级、硬上限、等额加血、减速状态下移速上限与满上限 20% 溢出补偿", function()
    local player = {
      permStats = { lv = 2, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      stats = Stats.compute({ lv = 2 }, nil, false),
      health = 70,
      blades = { 5, 0, 12 },
      shieldEnd = 0.0,
      stunEnd = 0.0,
      slowEnd = 10.0,
      heldItem = "",
      reforgeEnd = 5.0,
    }
    -- 已有 perm.lv = 2 -> 初始 Lv3(30耐)，再升 7 次到 Lv10(100耐)
    for _ = 1, 7 do
      local out = Stats.apply_upgrade(player, Config.UPGRADE_TYPE.BLADE_LEVEL, 1.0)
      assert.is_false(out.overflow)
    end
    assert.are.equal(10, player.stats.bladeLevel)
    assert.are.equal(100, player.stats.bladeMaxDur)
    assert.same({ 100, 100, 100 }, player.blades)
    assert.are.equal(0.0, player.reforgeEnd)

    -- 满 Lv10 后再拾取刀具等级+1 -> 触发溢出补偿：回满刀 + 20% maxHealth(20)
    player.blades[2] = 0
    local overLv = Stats.apply_upgrade(player, Config.UPGRADE_TYPE.BLADE_LEVEL, 1.0)
    assert.is_true(overLv.overflow)
    assert.is_true(overLv.atMax)
    assert.are.equal(20, overLv.healAmount)
    assert.are.equal(90, player.health)
    assert.same({ 100, 100, 100 }, player.blades)

    -- 生命上限+30%（type 6）：ΔMaxHP 等额增加到当前生命（90 + 30 = 120, MaxHP = 130）
    local hpOut = Stats.apply_upgrade(player, Config.UPGRADE_TYPE.MAX_HEALTH, 1.0)
    assert.is_false(hpOut.overflow)
    assert.are.equal(130, player.stats.maxHealth)
    assert.are.equal(120, player.health)

    -- 减速期间移速升至 +90% 硬上限（6.0 * 1.9 * 0.5 = 5.7），再拾取触发溢出补偿
    for _ = 1, 9 do
      local mvOut = Stats.apply_upgrade(player, Config.UPGRADE_TYPE.WALK_SPEED, 1.0)
      assert.is_false(mvOut.overflow)
    end
    assert.is_near(5.7, player.stats.walkSpeed, 1e-9)
    player.health = 50
    local overMv = Stats.apply_upgrade(player, Config.UPGRADE_TYPE.WALK_SPEED, 1.0)
    assert.is_true(overMv.overflow)
    assert.is_true(overMv.atMax)
    assert.are.equal(26, overMv.healAmount) -- 20% * 130 = 26
    assert.are.equal(76, player.health)

    -- 验证全部 6 项成长在满上限时均触发 20% 溢出回血 + 回满刀（含 Lv10/10刀/270°/s/7.5m/+90%/400HP）
    local maxed = {
      permStats = { lv = 2, cnt = 2, spd = 2, len = 2, move = 2, hp = 2 },
      runStats = { lv = 7, cnt = 5, spd = 7, len = 7, move = 7, hp = 7 },
      stats = Stats.compute({ lv = 2, cnt = 2, spd = 2, len = 2, move = 2, hp = 2 }, { lv = 7, cnt = 5, spd = 7, len = 7, move = 7, hp = 7 }, false),
      health = 100,
      blades = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
      shieldEnd = 0.0,
      stunEnd = 0.0,
      slowEnd = 0.0,
      heldItem = "",
      reforgeEnd = 0.0,
    }
    assert.are.equal(400, maxed.stats.maxHealth)
    assert.are.equal(10, maxed.stats.bladeCount)
    assert.are.equal(270, maxed.stats.bladeSpeedDeg)
    assert.is_near(7.5, maxed.stats.bladeLength, 1e-9)
    assert.is_near(11.4, maxed.stats.walkSpeed, 1e-9)

    for uType = 1, 6 do
      maxed.health = 100
      maxed.blades[1] = 0
      local ov = Stats.apply_upgrade(maxed, uType, 1.0)
      assert.is_true(ov.overflow)
      assert.is_true(ov.atMax)
      assert.are.equal(80, ov.healAmount) -- 20% * 400 = 80
      assert.are.equal(180, maxed.health)
      assert.are.equal(100, maxed.blades[1])
    end
  end)

  it("端到端破冰升满属性、变转速零跳变、满血吃回血道具修满全刀、溢出回血与无敌净化", function()
    local host, rt, normalList = setup_arena_with_ice("normal")
    assert.is_true(#normalList >= 12)

    rt:on_player_join("p1", "Alice")
    local p1 = rt:get_player("p1")
    local char1 = host:get_character("p1")

    -- 1) 升转速（type 3，普通池第3项 -> rand = 2.5/9）检查破冰掉落+解锁后拾取时相位零跳变 (< 1e-6 rad)
    set_ice_preroll(rt, normalList[1], "normal", 2.5 / 9.0)
    host:set_player_position("p1", normalList[1].x - 2.0, normalList[1].y, normalList[1].z)
    host:tick_frames(rt, 1, 1 / 30) -- 30 -> 20
    host:tick_frames(rt, 6, 1 / 30) -- 20 -> 10
    host:tick_frames(rt, 6, 1 / 30) -- 致命一击破冰生成世界掉落物
    assert.is_nil(host:get_ice_blocks()[normalList[1].id])
    local spdDrop = find_drop_for_ice(host, normalList[1].id)
    assert.is_not_nil(spdDrop)
    -- 防瞬吸期内本体贴脸也不拾取
    host:set_player_position("p1", spdDrop.x, spdDrop.y or normalList[1].y, spdDrop.z)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(90, p1.stats.bladeSpeedDeg)
    -- 等待 0.45s 锁定期结束，记录旧锚点并在拾取瞬间校验相位零跳变
    host:tick_frames(rt, 13, 1 / 30)
    local oldAnchor = {
      anchorTime = p1.anchor.anchorTime,
      anchorTheta = p1.anchor.anchorTheta,
      omegaRad = p1.anchor.omegaRad,
    }
    host:tick_frames(rt, 1, 1 / 30) -- 解锁并本体拾取升级转速
    local expectedTheta = Geometry.base_angle(oldAnchor, host.now())
    local afterTheta = Geometry.base_angle(p1.anchor, host.now())
    assert.are.equal(110, p1.stats.bladeSpeedDeg)
    assert.is_true(Geometry.angle_diff(expectedTheta, afterTheta) < 1e-6)
    assert.is_near(math.rad(110), char1.attrs.B_Omega, 1e-9)

    -- 2) 升刀数（type 2，普通池第2项 -> rand = 1.5/9）：3 -> 4 刀重新均布且满耐
    p1.blades[2] = 0
    break_ice_with_roll(host, rt, "p1", normalList[2], 1.5 / 9.0)
    assert.are.equal(4, char1.attrs.B_Count)
    assert.are.equal(15, char1.attrs.B_Mask)
    assert.same({ 10, 10, 10, 10 }, p1.blades)

    -- 3) 升刀长（type 4 -> rand = 3.5/9）与生命上限（type 6 -> rand = 5.5/9）
    p1.health = 60
    break_ice_with_roll(host, rt, "p1", normalList[3], 3.5 / 9.0)
    assert.is_near(3.5, char1.attrs.B_Len, 1e-9)
    break_ice_with_roll(host, rt, "p1", normalList[4], 5.5 / 9.0)
    assert.are.equal(130, char1.controller.maxHealth)
    assert.are.equal(90, char1.controller.health)

    -- 4) 满血拾取道具 8（heal_all -> rand = 6.5/9）依然消耗冰封并修满残损/缺失刀槽
    p1.health = 130
    p1.blades[1] = 3
    p1.blades[3] = 0
    rt:_sync_player(p1, host.now())
    assert.are.equal(11, char1.attrs.B_Mask) -- bit0(1) + bit1(2) + bit3(8) = 11
    break_ice_with_roll(host, rt, "p1", normalList[5], 6.5 / 9.0)
    assert.is_nil(host:get_ice_blocks()[normalList[5].id])
    assert.are.equal(15, char1.attrs.B_Mask)
    assert.same({ 10, 10, 10, 10 }, p1.blades)

    -- 5) 主动持有道具（Teleport -> 7.5/9, Potion -> 8.5/9）占槽静默替换且不修刀
    p1.blades[4] = 0
    rt:_sync_player(p1, host.now())
    break_ice_with_roll(host, rt, "p1", normalList[6], 7.5 / 9.0)
    assert.are.equal("Teleport", char1.attrs.B_HeldItem)
    assert.are.equal(7, char1.attrs.B_Mask) -- 未回满刀！

    break_ice_with_roll(host, rt, "p1", normalList[7], 8.5 / 9.0)
    assert.are.equal("Potion", char1.attrs.B_HeldItem)
    assert.are.equal(7, char1.attrs.B_Mask) -- 替换旧道具仍不修刀！

    -- 6) 满级 Lv10 后再破冰拾取道具 1 触发端到端溢出补偿（D7：回满刀 + 固定 +30 HP）与 FX/HUD 同步
    for _ = 1, 9 do
      Stats.apply_upgrade(p1, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
    end
    assert.are.equal(10, p1.stats.bladeLevel)
    p1.health = 80
    p1.blades[4] = 0
    rt:_sync_player(p1, host.now())
    break_ice_with_roll(host, rt, "p1", normalList[8], 0.05) -- 道具 1（Lv10 满配溢出）
    assert.are.equal(10, char1.attrs.B_Level)
    assert.are.equal(15, char1.attrs.B_Mask)
    assert.are.equal(110, char1.controller.health) -- 80 + 30 (Config.OVERFLOW_FLAT_HEAL) = 110

    local lastBatch = host:get_fx_batches()[#host:get_fx_batches()]
    local sawOverflow = false
    for _, ev in ipairs(lastBatch) do
      if ev.type == "loot_drop_pickup" and ev.overflow then
        sawOverflow = true
        assert.are.equal(30, ev.healAmount)
      end
    end
    assert.is_true(sawOverflow)
  end)

  it("稀有冰封道具 7 累加无敌时间并封顶 15s，同时净化眩晕与减速", function()
    local host, rt, rareList = setup_arena_with_ice("rare")
    -- 若第一批 25 个里不足 2 个稀有冰封，再补刷一批直到至少有 2 个稀有冰封
    while #rareList < 2 do
      host:tick_frames(rt, 60, 1 / 30)
      rareList = {}
      for _, b in pairs(host:get_ice_blocks()) do
        if b.kind == "rare" then
          rareList[#rareList + 1] = b
        end
      end
    end

    rt:on_player_join("p1", "Alice")
    local p1 = rt:get_player("p1")
    local char1 = host:get_character("p1")

    -- 模拟眩晕 + 减速 + 残余无敌（t=2.0 加入，shieldEnd=7.0 -> 先推进 1s 到 shieldRemain=4.0）
    host:tick_frames(rt, 30, 1 / 30)
    p1.stunEnd = host.now() + 3.0
    p1.slowEnd = host.now() + 10.0
    p1.stats = Stats.compute(p1.permStats, p1.runStats, true)
    rt:_sync_player(p1, host.now())
    assert.is_near(0.0, char1.controller.walkSpeed, 1e-9)
    assert.is_false(char1.controller.states.Jumping)

    -- 破稀有冰封掉道具 7（shield 在稀有池权重 [4/7, 5/7) -> 4.5/7）
    -- 破冰耗时约 1.6s（9次命中 * 0.2s），之后无敌剩余 < 15s，应净化眩晕与减速
    break_ice_with_roll(host, rt, "p1", rareList[1], 4.5 / 7.0)
    assert.are.equal(0.0, char1.attrs.B_StunEnd)
    assert.are.equal(0.0, char1.attrs.B_SlowEnd)
    assert.is_true(char1.controller.states.Jumping)
    assert.is_near(6.0, char1.controller.walkSpeed, 1e-9)
    local remain1 = char1.attrs.B_ShieldEnd - host.now()
    assert.is_true(remain1 > 10.0 and remain1 <= 15.0 + 1e-9)

    -- 紧接着再吃 1 个道具 7 -> 严格封顶 15.0s
    break_ice_with_roll(host, rt, "p1", rareList[2], 4.5 / 7.0)
    local remain2 = char1.attrs.B_ShieldEnd - host.now()
    assert.is_near(15.0, remain2, 0.25)
    assert.is_true(remain2 <= 15.0 + 1e-9)
  end)
end)




