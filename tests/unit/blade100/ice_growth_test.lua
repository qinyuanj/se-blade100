local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Stats = require("common.kernel.api").Stats
local Spawner = require("server.combat_arena.spawner")
local Rng = require("server.core.api").Rng
local Runtime = require("server.app.api").Runtime

describe("blade100 dynamic ice target & refill quota (R-042, R-043)", function()
  it("200m 缩图后在线人数为 10/20/50/100 时动态冰块目标数精确为 68/82/124/180 且受 [64, 180] 钳制", function()
    assert.are.equal(64, Spawner.target_ice_count(0))
    assert.are.equal(64, Spawner.target_ice_count(5))
    assert.are.equal(68, Spawner.target_ice_count(10))
    assert.are.equal(82, Spawner.target_ice_count(20))
    assert.are.equal(124, Spawner.target_ice_count(50))
    assert.are.equal(180, Spawner.target_ice_count(100))
    assert.are.equal(180, Spawner.target_ice_count(110))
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

  it("普通冰块占 80%、稀有冰块占 20% 且掉落严格遵循两层分层池与类别解耦", function()
    assert.are.equal("normal", Spawner.roll_ice_kind(function() return 0.0 end))
    assert.are.equal("normal", Spawner.roll_ice_kind(function() return 0.799 end))
    assert.are.equal("rare", Spawner.roll_ice_kind(function() return 0.80 end))
    assert.are.equal("rare", Spawner.roll_ice_kind(function() return 0.99 end))

    local expectedPoolMeta = {
      normal = { upW = 74, heldW = 26 },
      rare = { upW = 68, heldW = 32 },
      rare_high = { upW = 64, heldW = 36 },
    }
    for poolKey, meta in pairs(expectedPoolMeta) do
      local pool = Config.ICE_DROP_POOLS[poolKey]
      assert.is_table(pool)
      assert.are.equal(meta.upW, pool.categoryWeights.upgrade)
      assert.are.equal(meta.heldW, pool.categoryWeights.held)
      local heldFound = {}
      for _, entry in ipairs(pool.held) do
        heldFound[entry.id] = entry.weight
      end
      for _, itemId in ipairs(Config.HELD_ITEM_ORDER) do
        assert.is_true((heldFound[itemId] or 0) > 0, poolKey .. " 缺少持有道具 " .. itemId)
      end
    end

    for _, poolKey in ipairs({ "normal", "rare", "rare_high" }) do
      for _, entry in ipairs(Config.ICE_DROP_POOLS[poolKey].upgrades) do
        assert.are_not.equal("shield", entry.id)
        assert.are_not.equal("heal_all", entry.id)
      end
    end

    local normalAllowedUpgrades = {
      blade_level = true, blade_count = true, blade_speed = true,
      blade_length = true, walk_speed = true, max_health = true,
    }
    local rareUpgradeCounts = {}
    local rareHighUpgradeCounts = {}
    local normalHeldSeen = {}
    local rareHeldSeen = {}
    local rareHighHeldSeen = {}

    local function seq_rand(seq)
      local idx = 0
      return function()
        idx = idx + 1
        return seq[idx] or 0.0
      end
    end

    for step = 0, 99 do
      local r = (step + 0.5) / 100
      local dnUp = Spawner.roll_ice_drop("normal", seq_rand({ 0.0, r }))
      assert.are.equal("upgrade", dnUp.kind)
      assert.is_true(normalAllowedUpgrades[dnUp.id] == true)

      local dnHeld = Spawner.roll_ice_drop("normal", seq_rand({ 0.99, r }))
      assert.are.equal("held", dnHeld.kind)
      normalHeldSeen[dnHeld.id] = true

      local drUp = Spawner.roll_ice_drop("rare", seq_rand({ 0.0, r }))
      assert.are.equal("upgrade", drUp.kind)
      rareUpgradeCounts[drUp.id] = (rareUpgradeCounts[drUp.id] or 0) + 1

      local drHeld = Spawner.roll_ice_drop("rare", seq_rand({ 0.99, r }))
      assert.are.equal("held", drHeld.kind)
      rareHeldSeen[drHeld.id] = true

      local drhUp = Spawner.roll_ice_drop("rare", seq_rand({ 0.0, r }), { layer = 1 })
      assert.are.equal("upgrade", drhUp.kind)
      rareHighUpgradeCounts[drhUp.id] = (rareHighUpgradeCounts[drhUp.id] or 0) + 1

      local drhHeld = Spawner.roll_ice_drop("rare", seq_rand({ 0.99, r }), { layer = 2 })
      assert.are.equal("held", drhHeld.kind)
      rareHighHeldSeen[drhHeld.id] = true
    end

    assert.is_nil(rareUpgradeCounts.heal_all)
    assert.is_nil(rareUpgradeCounts.shield)
    assert.is_true((rareUpgradeCounts.blade_level or 0) > (rareUpgradeCounts.blade_length or 0))
    assert.is_true((rareUpgradeCounts.blade_count or 0) > (rareUpgradeCounts.blade_speed or 0))
    assert.is_true((rareHighUpgradeCounts.blade_level or 0) > (rareHighUpgradeCounts.blade_length or 0))

    for _, itemId in ipairs(Config.HELD_ITEM_ORDER) do
      assert.is_true(normalHeldSeen[itemId] == true)
      assert.is_true(rareHeldSeen[itemId] == true)
      assert.is_true(rareHighHeldSeen[itemId] == true)
    end

    local normalUpgrades = Config.ICE_DROP_POOLS.normal.upgrades
    local origWeight = normalUpgrades[1].weight
    local ok, err = pcall(function()
      normalUpgrades[1].weight = 9999
      local heldCount = 0
      for step = 0, 99 do
        local rCat = (step + 0.5) / 100
        local drop = Spawner.roll_ice_drop("normal", seq_rand({ rCat, 0.25 }))
        if drop.kind == "held" then
          heldCount = heldCount + 1
        end
      end
      assert.are.equal(26, heldCount)
    end)
    normalUpgrades[1].weight = origWeight
    assert.is_true(ok, err)
  end)

  it("跨袋/跨池干旱期控制与强控防干旱：压低连续 upgrade 与强控 P95 间隔且 10000 次抽样精确收敛（<=1.5pp）", function()
    local min32, nom32 = Spawner.compute_held_quotas(99)
    assert.are.same({ Teleport = 5, Potion = 4, SpeedBoost = 4, Snowball = 4, InvulnerableShield = 4, Flashbang = 3 }, min32)
    assert.are.same({ Teleport = 6, Potion = 5, SpeedBoost = 5, Snowball = 5, InvulnerableShield = 5, Flashbang = 4 }, nom32)

    local min150, nom150 = Spawner.compute_held_quotas(150)
    assert.are.same({ Teleport = 7, Potion = 7, SpeedBoost = 7, Snowball = 6, InvulnerableShield = 6, Flashbang = 5 }, min150)
    assert.are.same({ Teleport = 9, Potion = 8, SpeedBoost = 8, Snowball = 7, InvulnerableShield = 7, Flashbang = 6 }, nom150)

    local min25, nom25 = Spawner.compute_held_quotas(25)
    assert.are.same({ Teleport = 1, Potion = 1, SpeedBoost = 1, Snowball = 1, InvulnerableShield = 1, Flashbang = 1 }, min25)
    for _, itemId in ipairs(Config.HELD_ITEM_ORDER) do
      assert.is_true(nom25[itemId] >= 2)
    end

    local function percentile(sorted, p)
      if #sorted == 0 then
        return 0
      end
      local idx = math.ceil(#sorted * p)
      if idx < 1 then
        idx = 1
      elseif idx > #sorted then
        idx = #sorted
      end
      return sorted[idx]
    end

    local hardCcSet = {
      [Config.HELD_ITEM.SNOWBALL] = true,
      [Config.HELD_ITEM.FLASHBANG] = true,
    }
    local poolMix = {
      { key = "normal", kind = Config.ICE_KIND.NORMAL, anchor = nil, prob = 0.80 },
      { key = "rare", kind = Config.ICE_KIND.RARE, anchor = nil, prob = 0.15 },
      { key = "rare_high", kind = Config.ICE_KIND.RARE, anchor = { layer = 2 }, prob = 0.05 },
    }
    local function pick_pool_spec(u)
      if u < 0.80 then
        return poolMix[1]
      elseif u < 0.95 then
        return poolMix[2]
      end
      return poolMix[3]
    end

    local totalDraws = 10000
    local seqRng = Rng.new(20260417)
    local drawSpecs = {}
    local poolDrawCounts = { normal = 0, rare = 0, rare_high = 0 }
    for i = 1, totalDraws do
      local spec = pick_pool_spec(seqRng.nextFloat())
      drawSpecs[i] = spec
      poolDrawCounts[spec.key] = poolDrawCounts[spec.key] + 1
    end

    local function run_sample(useStateful)
      local rng = Rng.new(20260418)
      local bag = useStateful and Spawner.new_drop_bag() or nil
      local heldCount = 0
      local heldById = { Teleport = 0, Snowball = 0, Potion = 0, Flashbang = 0, SpeedBoost = 0, InvulnerableShield = 0 }
      local upStreak, maxUpStreak = 0, 0
      local upRuns = {}
      local lastCcIdx = 0
      local ccGaps = {}
      local nonCcRun, maxNonCcRun = 0, 0

      for i = 1, totalDraws do
        local spec = drawSpecs[i]
        local drop = useStateful
          and Spawner.roll_ice_drop_stateful(bag, spec.kind, rng.nextFloat, spec.anchor, nil)
          or Spawner.roll_ice_drop(spec.kind, rng.nextFloat, spec.anchor)
        if drop.kind == "upgrade" then
          upStreak = upStreak + 1
          if upStreak > maxUpStreak then
            maxUpStreak = upStreak
          end
        else
          if upStreak > 0 then
            upRuns[#upRuns + 1] = upStreak
          end
          upStreak = 0
          heldCount = heldCount + 1
          heldById[drop.id] = (heldById[drop.id] or 0) + 1
          if hardCcSet[drop.id] then
            if lastCcIdx > 0 then
              ccGaps[#ccGaps + 1] = i - lastCcIdx
            end
            lastCcIdx = i
            nonCcRun = 0
          else
            nonCcRun = nonCcRun + 1
            if nonCcRun > maxNonCcRun then
              maxNonCcRun = nonCcRun
            end
          end
        end
      end
      if upStreak > 0 then
        upRuns[#upRuns + 1] = upStreak
      end

      table.sort(upRuns)
      table.sort(ccGaps)
      return {
        heldCount = heldCount,
        heldById = heldById,
        maxUpStreak = maxUpStreak,
        upRunP95 = percentile(upRuns, 0.95),
        upRunP99 = percentile(upRuns, 0.99),
        maxNonCcRun = maxNonCcRun,
        ccGapP95 = percentile(ccGaps, 0.95),
      }
    end

    local stateful = run_sample(true)
    local stateless = run_sample(false)

    assert.is_true(stateful.upRunP95 <= 5, "stateful upRunP95=" .. tostring(stateful.upRunP95))
    assert.is_true(stateful.upRunP99 <= 7, "stateful upRunP99=" .. tostring(stateful.upRunP99))
    assert.is_true(stateful.upRunP95 <= stateless.upRunP95 - 4,
      "expected stateful upRunP95 << stateless (" .. stateful.upRunP95 .. " vs " .. stateless.upRunP95 .. ")")
    assert.is_true(stateful.maxUpStreak < stateless.maxUpStreak,
      "expected stateful maxUpStreak < stateless (" .. stateful.maxUpStreak .. " vs " .. stateless.maxUpStreak .. ")")
    assert.is_true(stateful.ccGapP95 <= 32, "stateful ccGapP95=" .. tostring(stateful.ccGapP95))
    assert.is_true(stateful.ccGapP95 <= stateless.ccGapP95 - 5,
      "expected stateful ccGapP95 significantly lower than stateless (" .. stateful.ccGapP95 .. " vs " .. stateless.ccGapP95 .. ")")
    assert.is_true(stateful.maxNonCcRun < stateless.maxNonCcRun,
      "expected stateful maxNonCcRun < stateless (" .. stateful.maxNonCcRun .. " vs " .. stateless.maxNonCcRun .. ")")

    local expectedHeldTotal = 0
    local expectedById = { Teleport = 0, Snowball = 0, Potion = 0, Flashbang = 0, SpeedBoost = 0, InvulnerableShield = 0 }
    for _, spec in ipairs(poolMix) do
      local pool = Config.ICE_DROP_POOLS[spec.key]
      local nPool = poolDrawCounts[spec.key]
      local heldRate = pool.categoryWeights.held / (pool.categoryWeights.upgrade + pool.categoryWeights.held)
      local expPoolHeld = nPool * heldRate
      expectedHeldTotal = expectedHeldTotal + expPoolHeld
      local wSum = 0
      for _, e in ipairs(pool.held) do
        wSum = wSum + e.weight
      end
      for _, e in ipairs(pool.held) do
        expectedById[e.id] = expectedById[e.id] + expPoolHeld * (e.weight / wSum)
      end
    end

    local actualHeldRate = stateful.heldCount / totalDraws
    local targetHeldRate = expectedHeldTotal / totalDraws
    assert.is_true(math.abs(actualHeldRate - targetHeldRate) <= 0.015,
      string.format("held rate drift: actual=%.4f target=%.4f", actualHeldRate, targetHeldRate))

    for _, itemId in ipairs(Config.HELD_ITEM_ORDER) do
      local actualShare = stateful.heldById[itemId] / stateful.heldCount
      local targetShare = expectedById[itemId] / expectedHeldTotal
      assert.is_true(math.abs(actualShare - targetShare) <= 0.015,
        string.format("%s share drift: actual=%.4f target=%.4f", itemId, actualShare, targetShare))
    end

    local normalPool = Config.ICE_DROP_POOLS.normal
    local origUpW = normalPool.categoryWeights.upgrade
    local origHeldW = normalPool.categoryWeights.held
    local okStock, errStock = pcall(function()
      normalPool.categoryWeights.upgrade = 0
      normalPool.categoryWeights.held = 100

      local bagStock = Spawner.new_drop_bag()
      bagStock.lastHeldId = Config.HELD_ITEM.POTION
      bagStock.nonCcHeldStreak = 2
      local rngStock = Rng.new(20260419)
      local d1 = Spawner.roll_ice_drop_stateful(bagStock, Config.ICE_KIND.NORMAL, rngStock.nextFloat, nil, {
        counts = { Teleport = 0, Snowball = 0, Potion = 2, Flashbang = 2, SpeedBoost = 2, InvulnerableShield = 2 },
        minQuota = { Teleport = 2, Snowball = 2, Potion = 2, Flashbang = 2, SpeedBoost = 2, InvulnerableShield = 2 },
        nominalQuota = { Teleport = 6, Snowball = 6, Potion = 5, Flashbang = 5, SpeedBoost = 5, InvulnerableShield = 5 },
      })
      assert.are.equal(Config.HELD_ITEM.SNOWBALL, d1.id)
      assert.are.equal(0, bagStock.nonCcHeldStreak)

      bagStock.lastHeldId = Config.HELD_ITEM.TELEPORT
      bagStock.nonCcHeldStreak = 2
      local d2 = Spawner.roll_ice_drop_stateful(bagStock, Config.ICE_KIND.NORMAL, rngStock.nextFloat, nil, {
        counts = { Teleport = 2, Snowball = 2, Potion = 2, Flashbang = 2, SpeedBoost = 2, InvulnerableShield = 2 },
        minQuota = { Teleport = 2, Snowball = 2, Potion = 2, Flashbang = 2, SpeedBoost = 2, InvulnerableShield = 2 },
        nominalQuota = { Teleport = 6, Snowball = 6, Potion = 5, Flashbang = 5, SpeedBoost = 5, InvulnerableShield = 5 },
      })
      assert.is_true(hardCcSet[d2.id] == true, "expected hard CC in Pass 2 when preferCc=true, got " .. tostring(d2.id))
      assert.are.equal(0, bagStock.nonCcHeldStreak)
    end)
    normalPool.categoryWeights.upgrade = origUpW
    normalPool.categoryWeights.held = origHeldW
    assert.is_true(okStock, errStock)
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

  it("每 2.0s 节流补刷冰块并按在线人数伸缩目标数，且全在安全区、不重叠不贴脸", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host.ports)

    for i = 1, 10 do
      rt:on_player_join("p" .. i, "P" .. i)
      rt:on_intent("p" .. i, { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    end

    host:tick_frames(rt, 59, 1 / 30)
    assert.are.equal(0, count_map(host:get_ice_blocks()))

    host:tick_frames(rt, 1, 1 / 30)
    local blocks = host:get_ice_blocks()
    assert.are.equal(24, count_map(blocks))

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
        local px, py, pz = host.ports.world.get_player_position("p" .. i)
        if Geometry.height_diff_ok(b.y, py) then
          assert.is_true(Geometry.xz_distance(b.x, b.z, px, pz) >= Config.ICE_MIN_PLAYER_DIST - 1e-9)
        end
      end
    end
    for i = 1, #list do
      for j = i + 1, #list do
        if Geometry.height_diff_ok(list[i].y, list[j].y) then
          assert.is_true(Geometry.xz_distance(list[i].x, list[i].z, list[j].x, list[j].z) >= 4.5 - 1e-9)
        end
      end
    end

    for _ = 1, 10 do
      host:tick_frames(rt, 60, 1 / 30)
    end
    assert.are.equal(68, count_map(host:get_ice_blocks()))

    local existingIceIds = {}
    for id in pairs(host:get_ice_blocks()) do
      existingIceIds[id] = true
    end
    for i = 11, 50 do
      rt:on_player_join("p" .. i, "P" .. i)
      rt:on_intent("p" .. i, { kind = Config.INTENT_KIND.SKIP_TUTORIAL })
    end
    for _ = 1, 20 do
      host:tick_frames(rt, 60, 1 / 30)
    end
    local crowdedBlocks = host:get_ice_blocks()
    local crowdedCount = count_map(crowdedBlocks)
    assert.is_true(crowdedCount > 68 and crowdedCount <= 124, "高密度下安全间距优先于补满目标数")
    for id, b in pairs(crowdedBlocks) do
      if not existingIceIds[id] then
        for i = 1, 50 do
          local px, py, pz = host.ports.world.get_player_position("p" .. i)
          if Geometry.height_diff_ok(b.y, py) then
            assert.is_true(Geometry.xz_distance(b.x, b.z, px, pz) >= Config.ICE_MIN_PLAYER_DIST - 1e-9)
          end
        end
      end
    end

    local normalCnt, rareCnt = 0, 0
    for _, b in pairs(crowdedBlocks) do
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
    local alive = {
      { x = -85.0, y = 0.0, z = 0.0 },
    }
    local function constant_rand()
      return 0.5
    end
    local ix = Spawner.pick_ice_position({}, alive, constant_rand)
    assert.is_nil(ix)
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
    local hit0, u0 = Geometry.swept_blade_circle_hit(0, 0, 0.6, 3.6, 0.0, 0.1, 3.0, 0.0, 1.2)
    assert.is_true(hit0)
    assert.is_near(0.0, u0, 1e-9)

    local enterAngle = -math.asin(1.2 / 3.0)
    local hit1, u1 = Geometry.swept_blade_circle_hit(0, 0, 0.6, 3.6, enterAngle - 0.05, 0.10, 3.0, 0.0, 1.2)
    assert.is_true(hit1)
    assert.is_near(0.5, u1, 1e-6)

    local hit2 = Geometry.swept_blade_circle_hit(0, 0, 0.6, 3.6, 0.5, 0.15, 3.0, 0.0, 1.2)
    assert.is_false(hit2)

    local hit3 = Geometry.swept_blade_circle_hit(0, 0, 0.6, 3.6, -0.2, 0.4, 5.0, 0.0, 1.2)
    assert.is_false(hit3)
  end)

  it("出生保护期间允许正常破冰，按 bladeMaxDur 扣冰块耐久且不耗自身刀耐久，遵守 0.20s 冷却与 2.5m 高度差", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("seed_bot", "Seed")
    host:tick_frames(rt, 60, 1 / 30)
    rt:on_player_leave("seed_bot")

    local normalIce = find_ice_by_kind(host:get_ice_blocks(), "normal")
    assert.is_not_nil(normalIce)
    assert.are.equal(30, normalIce.hp)

    rt:on_player_join("p1", "Alice")
    local char1 = host:get_character("p1")
    assert.is_true(char1.attrs.B_ProtectedEnd > host.ports.clock.now())
    assert.are.equal(0.0, char1.attrs.B_InvulnerableEnd)

    host:set_player_position("p1", normalIce.x - 2.0, normalIce.y + 2.6, normalIce.z)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(30, host:get_ice_blocks()[normalIce.id].hp)

    host:set_player_position("p1", normalIce.x - 2.0, normalIce.y, normalIce.z)
    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(20, host:get_ice_blocks()[normalIce.id].hp)
    assert.are.equal(3, char1.attrs.B_Mask)
    assert.same({ 10, 10 }, rt:get_player_snapshot("p1").blades)

    host:tick_frames(rt, 5, 1 / 30)
    assert.are.equal(20, host:get_ice_blocks()[normalIce.id].hp)

    host:tick_frames(rt, 1, 1 / 30)
    assert.are.equal(10, host:get_ice_blocks()[normalIce.id].hp)
    assert.same({ 10, 10 }, rt:get_player_snapshot("p1").blades)
  end)
end)

describe("blade100 ice break ownership & deterministic tie-break (R-021)", function()
  local function place_for_uhit(host, userId, ice, dist, uWant)
    local alphaMax = math.asin(Config.ICE_BLOCK_RADIUS / dist)
    local dTheta = math.rad(Config.BASE_BLADE_SPEED_DEG) * Config.FIXED_DT
    local anchor = CombatTestHelpers.get_anchor(host, userId)
    local baseNow = Geometry.base_angle(anchor, host.ports.clock.now())
    local phi = baseNow + alphaMax + uWant * dTheta
    local px = ice.x - dist * math.cos(phi)
    local pz = ice.z - dist * math.sin(phi)
    host:set_player_position(userId, px, ice.y, pz)
  end

  it("同帧多人造成致命一击时优先归属扫掠最早命中者（无视 UserId 大小与入场顺序）", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host.ports)

    local ice = CombatTestHelpers.find_or_spawn_ice(host, rt, {
      kind = "normal",
      rewardKind = "upgrade",
      rewardId = "blade_level",
    })

    rt:on_player_join("prep", "Prep")
    host:set_player_position("prep", ice.x - 2.0, ice.y, ice.z)
    host:tick_frames(rt, 1, 1 / 30)
    host:tick_frames(rt, 6, 1 / 30)
    rt:on_player_leave("prep")
    assert.are.equal(10, host:get_ice_blocks()[ice.id].hp)

    rt:on_player_join("p_a_late", "Late")
    rt:on_player_join("p_z_early", "Early")
    place_for_uhit(host, "p_a_late", ice, 2.2, 0.75)
    place_for_uhit(host, "p_z_early", ice, 2.2, 0.25)
    host:tick_frames(rt, 1, 1 / 30)

    assert.is_nil(host:get_ice_blocks()[ice.id])
    assert.are.equal(Config.BASE_LEVEL, host:get_character("p_z_early").attrs.B_Level)
    assert.are.equal(Config.BASE_LEVEL, host:get_character("p_a_late").attrs.B_Level)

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
    local rt = Runtime.new(host.ports)

    local ice = CombatTestHelpers.find_or_spawn_ice(host, rt, {
      kind = "normal",
      rewardKind = "upgrade",
      rewardId = "blade_level",
    })
    rt:on_player_join("prep", "Prep")
    host:set_player_position("prep", ice.x - 2.0, ice.y, ice.z)
    host:tick_frames(rt, 1, 1 / 30)
    host:tick_frames(rt, 6, 1 / 30)
    rt:on_player_leave("prep")

    rt:on_player_join("u_beta", "Beta")
    rt:on_player_join("u_alpha", "Alpha")
    place_for_uhit(host, "u_beta", ice, 3.0, 0.50)
    place_for_uhit(host, "u_alpha", ice, 3.0, 0.50)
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

  local function break_ice_and_pickup(host, rt, userId, iceKind, rewardKind, rewardId)
    local ice = CombatTestHelpers.find_or_spawn_ice(host, rt, {
      kind = iceKind,
      rewardKind = rewardKind,
      rewardId = rewardId,
      gmUserId = userId,
    })
    CombatTestHelpers.park_other_players(host, rt, { [userId] = true })
    host:set_player_position(userId, ice.x - 2.0, ice.y, ice.z)
    local guard = 0
    while host:get_ice_blocks()[ice.id] and guard < 60 do
      guard = guard + 1
      host:tick_frames(rt, 6, 1 / 30)
    end
    assert.is_nil(host:get_ice_blocks()[ice.id])
    local drop = find_drop_for_ice(host, ice.id)
    assert.is_not_nil(drop)
    host:set_player_position(userId, -180.0, ice.y, -180.0)
    host:tick_frames(rt, 15, 1 / 30)
    host:set_player_position(userId, drop.x, drop.y or ice.y, drop.z)
    host:tick_frames(rt, 1, 1 / 30)
    return ice
  end

  local function clash_target_slot(host, rt, targetId, slotIdx, opponentLv)
    local foeId = "__clash_foe_" .. tostring(slotIdx) .. "_" .. tostring(opponentLv) .. "_" .. tostring(rt:get_room_snapshot().tick)
    rt:on_player_join(foeId, foeId)
    CombatTestHelpers.gm_reset_stats(rt, foeId)
    if opponentLv > 1 then
      CombatTestHelpers.gm_upgrade(rt, foeId, "lv", opponentLv - 1)
    end
    local targetSnap = rt:get_player_snapshot(targetId)
    if targetSnap.isProtected then
      CombatTestHelpers.wait_immunity_end(host, rt, { targetId })
      targetSnap = rt:get_player_snapshot(targetId)
    end
    local beforeDur = targetSnap.blades[slotIdx + 1]
    assert.is_true((beforeDur or 0) > 0)

    local guard = 0
    while guard < 120 do
      guard = guard + 1
      local now = host.ports.clock.now()
      local tMid = now + Config.FIXED_DT * 0.5
      local tAnchor = CombatTestHelpers.get_anchor(host, targetId)
      local fAnchor = CombatTestHelpers.get_anchor(host, foeId)
      local fSnap = rt:get_player_snapshot(foeId)
      local tSnapNow = rt:get_player_snapshot(targetId)
      local thetaT = Geometry.slot_angle(Geometry.base_angle(tAnchor, tMid), slotIdx, tSnapNow.bladeCount)
      local rT = tSnapNow.stats.bodyRadius + tSnapNow.stats.bladeLength * 0.65
      local rF = fSnap.stats.bodyRadius + fSnap.stats.bladeLength * 0.65
      local bestSlotF, bestSep = nil, -1
      for sf = 0, fSnap.bladeCount - 1 do
        if (fSnap.blades[sf + 1] or 0) > 0 then
          local thetaF = Geometry.slot_angle(Geometry.base_angle(fAnchor, tMid), sf, fSnap.bladeCount)
          local diff = Geometry.angle_diff(thetaT, thetaF)
          if diff > bestSep then
            bestSep = diff
            bestSlotF = sf
          end
        end
      end
      if bestSlotF ~= nil and bestSep > 1.8 then
        local thetaF = Geometry.slot_angle(Geometry.base_angle(fAnchor, tMid), bestSlotF, fSnap.bladeCount)
        local cx, cy, cz = 120.0, 2.0, -120.0
        local mx = cx + rT * math.cos(thetaT)
        local mz = cz + rT * math.sin(thetaT)
        local fx = mx - rF * math.cos(thetaF)
        local fz = mz - rF * math.sin(thetaF)
        CombatTestHelpers.park_other_players(host, rt, { [targetId] = true, [foeId] = true })
        host:set_player_position(targetId, cx, cy, cz)
        host:set_player_position(foeId, fx, cy, fz)
        host:tick_frames(rt, 1, Config.FIXED_DT)
        if rt:get_player_snapshot(targetId).blades[slotIdx + 1] < beforeDur then
          break
        end
      else
        CombatTestHelpers.park_other_players(host, rt, nil)
        host:tick_frames(rt, 1, Config.FIXED_DT)
      end
    end
    rt:on_player_leave(foeId)
    assert.is_true(rt:get_player_snapshot(targetId).blades[slotIdx + 1] < beforeDur, "expected target blade slot to clash")
  end

  it("纯属性成长：1~6 项升级、硬上限、等额加血、减速状态下移速上限与满上限 20% 溢出补偿", function()
    local player = {
      permStats = { lv = 2, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      runStats = { lv = 0, cnt = 0, spd = 0, len = 0, move = 0, hp = 0 },
      stats = Stats.compute({ lv = 2 }, nil, false),
      health = 70,
      blades = { 5, 0 },
      invulnerableEnd = 0.0,
      stunEnd = 0.0,
      slowEnd = 10.0,
      speedBoostEnd = 0.0,
      heldItem = "",
      reforgeEnd = 5.0,
    }
    for _ = 1, Config.MAX_PERM_STEPS - 2 do
      local out = Stats.apply_upgrade(player, Config.UPGRADE_TYPE.BLADE_LEVEL, 1.0)
      assert.is_false(out.overflow)
    end
    assert.are.equal(Config.MAX_LEVEL, player.stats.bladeLevel)
    assert.are.equal(210, player.stats.bladeMaxDur)
    assert.same({ 210, 210 }, player.blades)
    assert.are.equal(0.0, player.reforgeEnd)

    player.blades[2] = 0
    local overLv = Stats.apply_upgrade(player, Config.UPGRADE_TYPE.BLADE_LEVEL, 1.0)
    assert.is_true(overLv.overflow)
    assert.is_true(overLv.atMax)
    assert.are.equal(100, overLv.healAmount)
    assert.are.equal(170, player.health)
    assert.same({ 210, 210 }, player.blades)

    local hpOut = Stats.apply_upgrade(player, Config.UPGRADE_TYPE.MAX_HEALTH, 1.0)
    assert.is_false(hpOut.overflow)
    assert.are.equal(600, player.stats.maxHealth)
    assert.are.equal(270, player.health)

    for _ = 1, Config.MAX_MOVE_STEPS do
      local mvOut = Stats.apply_upgrade(player, Config.UPGRADE_TYPE.WALK_SPEED, 1.0)
      assert.is_false(mvOut.overflow)
    end
    assert.is_near(9.0, player.stats.walkSpeed, 1e-9)
    player.health = 50
    local overMv = Stats.apply_upgrade(player, Config.UPGRADE_TYPE.WALK_SPEED, 1.0)
    assert.is_true(overMv.overflow)
    assert.is_true(overMv.atMax)
    assert.are.equal(120, overMv.healAmount)
    assert.are.equal(170, player.health)

    local maxed = {
      permStats = { lv = 2, cnt = 2, spd = 2, len = 2, move = 2, hp = 2 },
      runStats = { lv = 18, cnt = 18, spd = 18, len = 18, move = 18, hp = 18 },
      stats = Stats.compute({ lv = 2, cnt = 2, spd = 2, len = 2, move = 2, hp = 2 }, { lv = 18, cnt = 18, spd = 18, len = 18, move = 18, hp = 18 }, false),
      health = 100,
      blades = {},
      invulnerableEnd = 0.0,
      stunEnd = 0.0,
      slowEnd = 0.0,
      speedBoostEnd = 0.0,
      heldItem = "",
      reforgeEnd = 0.0,
    }
    for i = 1, Config.MAX_BLADE_COUNT do
      maxed.blades[i] = 0
    end
    assert.are.equal(Config.MAX_HEALTH_CAP, maxed.stats.maxHealth)
    assert.are.equal(Config.MAX_BLADE_COUNT, maxed.stats.bladeCount)
    assert.are.equal(Config.MAX_BLADE_SPEED_DEG, maxed.stats.bladeSpeedDeg)
    assert.is_near(Config.MAX_BLADE_LENGTH, maxed.stats.bladeLength, 1e-9)
    assert.is_near(18.0, maxed.stats.walkSpeed, 1e-9)

    for uType = 1, 6 do
      maxed.health = 100
      maxed.blades[1] = 0
      local ov = Stats.apply_upgrade(maxed, uType, 1.0)
      assert.is_true(ov.overflow)
      assert.is_true(ov.atMax)
      assert.are.equal(500, ov.healAmount)
      assert.are.equal(600, maxed.health)
      assert.are.equal(210, maxed.blades[1])
    end
  end)

  it("端到端破冰升满属性、变转速零跳变、拾取强化与道具均单把回刀、溢出回血与无敌盾净化", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    local char1 = host:get_character("p1")

    local spdIce = CombatTestHelpers.find_or_spawn_ice(host, rt, {
      kind = "normal",
      rewardKind = "upgrade",
      rewardId = "blade_speed",
      gmUserId = "p1",
    })
    host:set_player_position("p1", spdIce.x - 2.0, spdIce.y, spdIce.z)
    host:tick_frames(rt, 1, 1 / 30)
    local breakGuard = 0
    while host:get_ice_blocks()[spdIce.id] and breakGuard < 120 do
      breakGuard = breakGuard + 1
      local a0 = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), host.ports.clock.now() + Config.FIXED_DT * 0.5)
      host:set_player_position("p1", spdIce.x - 2.0 * math.cos(a0), spdIce.y, spdIce.z - 2.0 * math.sin(a0))
      host:tick_frames(rt, 1, 1 / 30)
    end
    assert.is_nil(host:get_ice_blocks()[spdIce.id])
    local spdDrop = find_drop_for_ice(host, spdIce.id)
    assert.is_not_nil(spdDrop)
    for _ = 1, 30 do
      if rt:get_player_snapshot("p1").stats.bladeSpeedDeg ~= Config.BASE_BLADE_SPEED_DEG then
        break
      end
      host:set_player_position("p1", spdDrop.x, spdDrop.y or spdIce.y, spdDrop.z)
      host:tick_frames(rt, 1, 1 / 30)
    end
    assert.are.equal(75, rt:get_player_snapshot("p1").stats.bladeSpeedDeg)
    host:set_player_position("p1", -150.0, spdDrop.y or spdIce.y, -150.0)
    host:tick_frames(rt, 5, 1 / 30)
    local oldAnchor = CombatTestHelpers.get_anchor(host, "p1")
    local expectedTheta = Geometry.base_angle(oldAnchor, host.ports.clock.now())
    assert.is_true(rt:on_gm_command("p1", { action = "upgrade_stat", stat = "spd" }, true).ok)
    local afterTheta = Geometry.base_angle(CombatTestHelpers.get_anchor(host, "p1"), host.ports.clock.now())
    assert.are.equal(90, rt:get_player_snapshot("p1").stats.bladeSpeedDeg)
    assert.is_true(Geometry.angle_diff(expectedTheta, afterTheta) < 1e-6)
    assert.is_near(math.rad(90), char1.attrs.B_Omega, 1e-9)

    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1")
    break_ice_and_pickup(host, rt, "p1", "normal", "upgrade", "blade_count")
    assert.are.equal(3, char1.attrs.B_Count)
    assert.are.equal(7, char1.attrs.B_Mask)
    assert.same({ 10, 10, 10 }, rt:get_player_snapshot("p1").blades)

    CombatTestHelpers.wait_immunity_end(host, rt, { "p1" })
    CombatTestHelpers.damage_player_to(host, rt, "p1", 60)
    clash_target_slot(host, rt, "p1", 1, 1)
    assert.same({ 10, 0, 10 }, rt:get_player_snapshot("p1").blades)
    break_ice_and_pickup(host, rt, "p1", "normal", "upgrade", "blade_length")
    assert.is_near(Config.BASE_BLADE_LENGTH + Config.STEP_BLADE_LENGTH, char1.attrs.B_Len, 1e-9)
    assert.are.equal(7, char1.attrs.B_Mask)
    assert.same({ 10, 10, 10 }, rt:get_player_snapshot("p1").blades)
    break_ice_and_pickup(host, rt, "p1", "normal", "upgrade", "max_health")
    assert.are.equal(600, char1.controller.maxHealth)
    assert.are.equal(160, char1.controller.health)

    CombatTestHelpers.gm_upgrade(rt, "p1", "lv", 1)
    clash_target_slot(host, rt, "p1", 0, 1)
    clash_target_slot(host, rt, "p1", 2, 2)
    assert.same({ 10, 20, 0 }, rt:get_player_snapshot("p1").blades)
    assert.are.equal(3, char1.attrs.B_Mask)
    local walkIce = break_ice_and_pickup(host, rt, "p1", "normal", "upgrade", "walk_speed")
    assert.is_nil(host:get_ice_blocks()[walkIce.id])
    assert.are.equal(7, char1.attrs.B_Mask)
    assert.same({ 10, 20, 20 }, rt:get_player_snapshot("p1").blades)

    clash_target_slot(host, rt, "p1", 2, 2)
    assert.are.equal(3, char1.attrs.B_Mask)
    break_ice_and_pickup(host, rt, "p1", "normal", "held", Config.HELD_ITEM.TELEPORT)
    assert.are.equal("Teleport", char1.attrs.B_HeldItem)
    assert.are.equal(7, char1.attrs.B_Mask)

    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1")
    assert.are.equal(1, char1.attrs.B_Mask)
    break_ice_and_pickup(host, rt, "p1", "normal", "held", Config.HELD_ITEM.POTION)
    assert.are.equal("Potion", char1.attrs.B_HeldItem)
    assert.are.equal(3, char1.attrs.B_Mask)

    CombatTestHelpers.gm_upgrade(rt, "p1", "lv", Config.MAX_PERM_STEPS)
    assert.are.equal(Config.MAX_LEVEL, rt:get_player_snapshot("p1").stats.bladeLevel)
    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1")
    CombatTestHelpers.damage_player_to(host, rt, "p1", 80)
    break_ice_and_pickup(host, rt, "p1", "normal", "upgrade", "blade_level")
    assert.are.equal(Config.MAX_LEVEL, char1.attrs.B_Level)
    assert.are.equal(80 + Config.OVERFLOW_FLAT_HEAL, char1.controller.health)

    local lastBatch = host:get_fx_batches()[#host:get_fx_batches()]
    local sawOverflow = false
    for _, ev in ipairs(lastBatch) do
      if ev.type == "loot_drop_pickup" and ev.overflow then
        sawOverflow = true
        assert.are.equal(Config.OVERFLOW_FLAT_HEAL, ev.healAmount)
      end
    end
    assert.is_true(sawOverflow)
  end)

  it("稀有冰块道具无敌盾释放累加无敌时间并封顶 15s，减速状态下开盾立即净化减速", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 2026 })
    local rt = Runtime.new(host.ports)

    rt:on_player_join("p1", "Alice")
    rt:on_player_join("caster", "Caster")
    local char1 = host:get_character("p1")

    local rare1 = CombatTestHelpers.find_or_spawn_ice(host, rt, {
      kind = "rare",
      rewardKind = "held",
      rewardId = Config.HELD_ITEM.INVULNERABLE_SHIELD,
      gmUserId = "p1",
    })
    local rare2 = CombatTestHelpers.find_or_spawn_ice(host, rt, {
      kind = "rare",
      rewardKind = "held",
      rewardId = Config.HELD_ITEM.INVULNERABLE_SHIELD,
      excludeIds = { [rare1.id] = true },
      gmUserId = "p1",
    })

    local function break_specific_ice(ice)
      host:set_player_position("p1", ice.x - 2.0, ice.y, ice.z)
      local guard = 0
      while host:get_ice_blocks()[ice.id] and guard < 60 do
        guard = guard + 1
        host:tick_frames(rt, 6, 1 / 30)
      end
      assert.is_nil(host:get_ice_blocks()[ice.id])
      local drop = find_drop_for_ice(host, ice.id)
      assert.is_not_nil(drop)
      host:set_player_position("p1", -180.0, ice.y, -180.0)
      host:tick_frames(rt, 15, 1 / 30)
      host:set_player_position("p1", drop.x, drop.y or ice.y, drop.z)
      host:tick_frames(rt, 1, 1 / 30)
    end

    CombatTestHelpers.gm_reset_stats(rt, "p1")
    CombatTestHelpers.gm_upgrade(rt, "p1", "lv", 3)
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("caster", 6.0, 2.0, 0.0)
    CombatTestHelpers.gm_give_item(rt, "caster", Config.HELD_ITEM.SNOWBALL)
    assert.is_true(rt:on_intent("caster", { kind = Config.INTENT_KIND.USE_HELD_ITEM }).used)
    host:set_player_position("caster", -180.0, 2.0, -180.0)
    assert.is_near(3.0, char1.controller.walkSpeed, 1e-9)
    assert.is_true(char1.controller.states.Jumping)

    break_specific_ice(rare1)
    assert.are.equal(Config.HELD_ITEM.INVULNERABLE_SHIELD, rt:get_player_snapshot("p1").heldItem)
    local cast1 = rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(cast1.used)
    assert.are.equal(0.0, char1.attrs.B_SlowEnd)
    assert.are.equal(0.0, char1.attrs.B_ProtectedEnd)
    assert.is_true(char1.controller.states.Jumping)
    assert.is_near(6.0, char1.controller.walkSpeed, 1e-9)
    local remain1 = char1.attrs.B_InvulnerableEnd - host.ports.clock.now()
    assert.is_near(10.0, remain1, 0.25)
    assert.is_true(remain1 <= 10.0 + 1e-9)

    break_specific_ice(rare2)
    local cast2 = rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(cast2.used)
    local remain2 = char1.attrs.B_InvulnerableEnd - host.ports.clock.now()
    assert.is_near(15.0, remain2, 0.25)
    assert.is_true(remain2 <= 15.0 + 1e-9)
  end)

  it("v1.2 单把回刀规则：多把碎刀拾取强化/道具均仅修 1 把、受损刀修最残 1 把、全碎拾取取消重铸", function()
    local pPure = {
      permStats = Stats.copy_stats(nil),
      runStats = Stats.copy_stats(nil),
      stats = Stats.compute(nil, nil, false),
      health = Config.BASE_MAX_HEALTH,
      blades = { 10, 10 },
      invulnerableEnd = 0.0,
      protectedEnd = 0.0,
      stunEnd = 0.0,
      slowEnd = 0.0,
      speedBoostEnd = 0.0,
      heldItem = "",
      reforgeEnd = 0.0,
    }

    Stats.apply_upgrade(pPure, Config.UPGRADE_TYPE.BLADE_COUNT, 0.0)
    Stats.apply_upgrade(pPure, Config.UPGRADE_TYPE.BLADE_COUNT, 0.0)
    assert.are.equal(4, pPure.stats.bladeCount)
    pPure.blades = { 10, 0, 0, 0 }

    Stats.apply_upgrade(pPure, Config.UPGRADE_TYPE.BLADE_SPEED, 0.0)
    assert.same({ 10, 10, 0, 0 }, pPure.blades)

    Stats.apply_held_item(pPure, Config.HELD_ITEM.SPEED_BOOST, { repairOneBlade = true })
    assert.same({ 10, 10, 10, 0 }, pPure.blades)

    pPure.blades = { 10, 0, 0, 0 }
    Stats.apply_upgrade(pPure, Config.UPGRADE_TYPE.BLADE_LEVEL, 0.0)
    assert.are.equal(20, pPure.stats.bladeMaxDur)
    assert.same({ 20, 20, 0, 0 }, pPure.blades)

    pPure.blades = { 20, 6, 14, 20 }
    Stats.apply_upgrade(pPure, Config.UPGRADE_TYPE.WALK_SPEED, 0.0)
    assert.same({ 20, 20, 14, 20 }, pPure.blades)

    pPure.blades = { 20, 0, 0, 0 }
    Stats.apply_upgrade(pPure, Config.UPGRADE_TYPE.BLADE_COUNT, 0.0)
    assert.are.equal(5, pPure.stats.bladeCount)
    assert.same({ 20, 20, 0, 0, 20 }, pPure.blades)

    pPure.blades = { 0, 0, 0, 0, 0 }
    pPure.reforgeEnd = Config.REFORGE_DURATION
    Stats.apply_upgrade(pPure, Config.UPGRADE_TYPE.BLADE_COUNT, 0.0)
    assert.are.equal(6, pPure.stats.bladeCount)
    assert.same({ 20, 0, 0, 0, 0, 20 }, pPure.blades)
    assert.are.equal(0.0, pPure.reforgeEnd)

    for _ = 1, Config.MAX_BLADE_COUNT do
      Stats.apply_upgrade(pPure, Config.UPGRADE_TYPE.BLADE_COUNT, 0.0)
    end
    assert.are.equal(Config.MAX_BLADE_COUNT, pPure.stats.bladeCount)
    for i = 1, Config.MAX_BLADE_COUNT do
      pPure.blades[i] = (i == 1) and 20 or 0
    end
    local countOverflow = Stats.apply_upgrade(pPure, Config.UPGRADE_TYPE.BLADE_COUNT, 0.0)
    assert.is_true(countOverflow.overflow)
    assert.are.equal(2, Stats.count_alive_blades(pPure))
    assert.are.equal(20, pPure.blades[1])
    assert.are.equal(20, pPure.blades[2])
    assert.are.equal(0, pPure.blades[3])

    local host = FakeHost.new({ start_time = 0.0, seed = 6501 })
    local rt = Runtime.new(host.ports)
    rt:on_player_join("p1", "Alice")
    local char1 = host:get_character("p1")

    host:set_player_position("p1", 0.0, 2.0, 45.0)
    local _, spawnedDrop = CombatTestHelpers.spawn_kill_drop(host, rt, {
      killerId = "drop_killer",
      killerName = "DropKiller",
      victimId = "drop_victim",
      victimName = "DropVictim",
      x = 0.0,
      y = 2.0,
      z = -45.0,
      leaveKiller = true,
      leaveVictim = true,
    })
    assert.is_not_nil(spawnedDrop)
    host:tick_frames(rt, math.ceil(Config.KILL_PICKUP_LOCK_SEC * 30) + 1, 1 / 30)

    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    local p1Broken = rt:get_player_snapshot("p1")
    assert.are.equal(0, p1Broken.aliveBladeCount)
    assert.is_true(p1Broken.reforgeEnd > host.ports.clock.now())

    host:set_player_position("p1", spawnedDrop.x, spawnedDrop.y, spawnedDrop.z)

    host:tick_frames(rt, 1, 1 / 30)
    local p1Picked = rt:get_player_snapshot("p1")
    assert.are.equal(1, p1Picked.aliveBladeCount)
    assert.are.equal(1, char1.attrs.B_Mask)
    assert.are.equal(0.0, p1Picked.reforgeEnd)
    assert.are.equal(0.0, char1.attrs.B_ReforgeEnd)

    local fxBefore = #host:get_fx_batches()
    host:tick_frames(rt, 105, 1 / 30)
    local p1After = rt:get_player_snapshot("p1")
    assert.are.equal(1, p1After.aliveBladeCount)
    assert.are.equal(0.0, p1After.reforgeEnd)
    local batches = host:get_fx_batches()
    for b = fxBefore + 1, #batches do
      for _, ev in ipairs(batches[b]) do
        assert.are_not.equal("blade_reforge", ev.type)
      end
    end
  end)
end)
