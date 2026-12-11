local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local LootDrop = require("server.combat_arena.loot_drop")
local Stats = require("common.kernel.api").Stats
local FakeHost = require("tests.support.fake_host")
local Runtime = require("server.app.api").Runtime

local function count_map(tbl)
  local n = 0
  for _ in pairs(tbl) do
    n = n + 1
  end
  return n
end

local function kill_by_pvp_clean(host, rt, killerId, victimId, fightX, fightZ)
  local killer = rt:get_player(killerId)
  local victim = rt:get_player(victimId)
  local guard = 0
  while victim.state == Config.PLAYER_STATE.ALIVE and guard < 600 do
    guard = guard + 1
    local now = host.now()
    if math.max(killer.invulnerableEnd or 0.0, victim.invulnerableEnd or 0.0) > now then
      host:set_player_position(killerId, -165.0, 2.0, 165.0)
      host:set_player_position(victimId, 165.0, 2.0, -165.0)
      host:tick_frames(rt, 1, 1 / 30)
    else
      local aliveSlot = 0
      for s = 0, killer.stats.bladeCount - 1 do
        if (killer.blades[s + 1] or 0) > 0 then
          aliveSlot = s
          break
        end
      end
      local ang = Geometry.slot_angle(Geometry.base_angle(killer.anchor, now + 1 / 60), aliveSlot, killer.stats.bladeCount)
      host:set_player_position(killerId, fightX, 2.0, fightZ)
      host:set_player_position(victimId, fightX + 2.0 * math.cos(ang), 2.0, fightZ + 2.0 * math.sin(ang))
      host:tick_frames(rt, 1, 1 / 30)
      if victim.state == Config.PLAYER_STATE.ALIVE then
        host:set_player_position(victimId, 165.0, 2.0, -165.0)
        host:tick_frames(rt, 8, 1 / 30)
      end
    end
  end
  assert.are.equal(Config.PLAYER_STATE.DEAD, victim.state)
end

describe("blade100 unified LootDrop & dropGrid (M1)", function()
  it("支持 20m dropGrid 增量检索、硬上限 160 FIFO 优先淘汰普通升级球并保留主动道具、25s TTL 过期清理", function()
    local world = LootDrop.new_world()
    assert.are.equal(160, Config.MAX_WORLD_DROPS)

    local heldDrop = LootDrop.spawn(world, {
      source = "ice",
      rewardKind = "held",
      rewardId = "Snowball",
      x = 10.0,
      z = 10.0,
      originX = 10.0,
      originZ = 10.0,
    }, 0.0)
    local firstUpgrade = nil
    for i = 1, 159 do
      local d = LootDrop.spawn(world, {
        source = "ice",
        rewardKind = "upgrade",
        rewardId = "blade_level",
        rewardType = Config.UPGRADE_TYPE.BLADE_LEVEL,
        x = -120.0 + (i % 15) * 15.0,
        z = -120.0 + math.floor(i / 15) * 15.0,
      }, i * 0.05)
      if i == 1 then
        firstUpgrade = d
      end
    end
    assert.are.equal(160, world.count)

    local extra, evicted = LootDrop.spawn(world, {
      source = "kill",
      rewardKind = "upgrade",
      rewardId = "blade_count",
      rewardType = Config.UPGRADE_TYPE.BLADE_COUNT,
      x = 11.0,
      z = 10.5,
    }, 10.0)
    assert.is_not_nil(extra)
    assert.is_not_nil(evicted)
    assert.are.equal(firstUpgrade.id, evicted.id)
    assert.is_not_nil(world.drops[heldDrop.id])
    assert.are.equal(160, world.count)

    local nearby = LootDrop.query_nearby(world.grid, 10.5, 10.2, 2.0)
    local sawHeld, sawExtra = false, false
    for _, d in ipairs(nearby) do
      if d.id == heldDrop.id then sawHeld = true end
      if d.id == extra.id then sawExtra = true end
    end
    assert.is_true(sawHeld)
    assert.is_true(sawExtra)

    local expired = {}
    LootDrop.step_expire(world, 25.1, function(d)
      expired[#expired + 1] = d
    end)
    assert.is_true(#expired >= 1)
    assert.is_nil(world.drops[heldDrop.id])
  end)

  it("击杀掉落严格按受害者本局升级次数掉落 0/1/2/3/3 件（不计永久属性、不篡改 deathSnapshot）", function()
    local cases = {
      { run = {}, perm = { lv = 2, cnt = 2 }, expectDrops = 0 },
      { run = { lv = 1 }, perm = { lv = 2 }, expectDrops = 1 },
      { run = { lv = 1, cnt = 1 }, perm = { hp = 2 }, expectDrops = 2 },
      { run = { lv = 2, spd = 1 }, perm = {}, expectDrops = 3 },
      { run = { lv = 2, cnt = 2, spd = 1, len = 1 }, perm = { lv = 2 }, expectDrops = 3 },
    }

    for idx, tc in ipairs(cases) do
      local host = FakeHost.new({
        start_time = 0.0,
        seed = 900 + idx,
        perm_storage = {
          victim = {
            permStats = {
              lv = tc.perm.lv or 0,
              cnt = tc.perm.cnt or 0,
              spd = tc.perm.spd or 0,
              len = tc.perm.len or 0,
              move = tc.perm.move or 0,
              hp = tc.perm.hp or 0,
            },
            permRespawnCharmCount = 0,
          },
        },
      })
      local rt = Runtime.new(host)
      rt:on_player_join("killer", "K")
      rt:on_player_join("victim", "V")
      local killer = rt:get_player("killer")
      local victim = rt:get_player("victim")
      for _ = 1, 9 do
        Stats.apply_upgrade(killer, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now())
      end

      for _ = 1, (tc.run.lv or 0) do Stats.apply_upgrade(victim, Config.UPGRADE_TYPE.BLADE_LEVEL, host.now()) end
      for _ = 1, (tc.run.cnt or 0) do Stats.apply_upgrade(victim, Config.UPGRADE_TYPE.BLADE_COUNT, host.now()) end
      for _ = 1, (tc.run.spd or 0) do Stats.apply_upgrade(victim, Config.UPGRADE_TYPE.BLADE_SPEED, host.now()) end
      for _ = 1, (tc.run.len or 0) do Stats.apply_upgrade(victim, Config.UPGRADE_TYPE.BLADE_LENGTH, host.now()) end

      local beforeRunLv = victim.runStats.lv
      local beforeRunCnt = victim.runStats.cnt

      kill_by_pvp_clean(host, rt, "killer", "victim", -60.0 + idx * 20.0, 30.0)

      local killDrops = 0
      for _, d in pairs(host:get_world_drops()) do
        if d.source == "kill" then
          killDrops = killDrops + 1
        end
      end
      assert.are.equal(tc.expectDrops, killDrops)

      assert.is_not_nil(victim.deathSnapshot)
      assert.are.equal(beforeRunLv, victim.deathSnapshot.runStats.lv)
      assert.are.equal(beforeRunCnt, victim.deathSnapshot.runStats.cnt)
    end
  end)

  it("破冰掉落防瞬吸期内不可拾取，解锁后任意路人玩家均可自由本体触碰拾取（D3=A）", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 950 })
    local rt = Runtime.new(host)
    rt:on_player_join("seed_bot", "Seed")
    host:tick_frames(rt, 60, 1 / 30)
    rt:on_player_leave("seed_bot")

    local ice = nil
    for _, b in pairs(host:get_ice_blocks()) do
      if b.kind == "normal" then
        ice = b
        break
      end
    end
    assert.is_not_nil(ice)
    local rtIce = rt:get_ice_blocks()[ice.id]
    rtIce.rewardKind = "upgrade"
    rtIce.rewardId = "blade_count"
    rtIce.rewardType = Config.UPGRADE_TYPE.BLADE_COUNT

    rt:on_player_join("breaker", "B")
    rt:on_player_join("looter", "L")
    host:set_player_position("looter", -170.0, 2.0, -170.0)
    host:set_player_position("breaker", ice.x - 2.0, ice.y, ice.z)

    while host:get_ice_blocks()[ice.id] do
      host:tick_frames(rt, 6, 1 / 30)
    end

    local drop = nil
    for _, d in pairs(host:get_world_drops()) do
      if d.source == "ice" then
        drop = d
        break
      end
    end
    assert.is_not_nil(drop)
    assert.are.equal("blade_count", drop.rewardId)

    host:set_player_position("breaker", 170.0, 2.0, 170.0)
    host:set_player_position("looter", drop.x, drop.y or 2.0, drop.z)
    host:tick_frames(rt, 5, 1 / 30)
    assert.are.equal(2, rt:get_player("looter").stats.bladeCount)
    assert.is_not_nil(host:get_world_drops()[drop.id])

    host:tick_frames(rt, 12, 1 / 30)
    assert.are.equal(3, rt:get_player("looter").stats.bladeCount)
    assert.is_nil(host:get_world_drops()[drop.id])
    assert.are.equal(0, count_map(host:get_world_drops()))
  end)

  it("动态生成的世界掉落向下射线贴地，未命中时回落到地面兜底高度", function()
    local host = FakeHost.new({ start_time = 0.0, seed = 951 })
    local rt = Runtime.new(host)
    rt:on_player_join("killer", "Killer")
    rt:on_player_join("vic1", "Vic1")
    local killer = rt:get_player("killer")
    local vic1 = rt:get_player("vic1")
    killer.invulnerableEnd = 0.0
    vic1.invulnerableEnd = 0.0
    vic1.runStats.lv = 1
    for i = 1, vic1.stats.bladeCount do
      vic1.blades[i] = 0
    end
    vic1.health = 1

    local rays = {}
    host:set_raycast_static(function(ox, oy, oz, dx, dy, dz)
      rays[#rays + 1] = { ox = ox, oy = oy, oz = oz, dx = dx, dy = dy, dz = dz }
      return { hit = true, x = ox, y = 0.4, z = oz }
    end)

    local ang1 = Geometry.base_angle(killer.anchor, host.now() + Config.FIXED_DT * 0.5)
    host:set_player_position("killer", 10.0, 2.0, 10.0)
    host:set_player_position("vic1", 10.0 + 2.0 * math.cos(ang1), 2.0, 10.0 + 2.0 * math.sin(ang1))
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.are.equal(Config.PLAYER_STATE.DEAD, vic1.state)

    local dropId1, drop1 = next(host:get_world_drops())
    assert.is_not_nil(drop1)
    assert.are.equal(1, #rays)
    assert.is_true(rays[1].dy < 0)
    assert.are.equal(0, rays[1].dx)
    assert.are.equal(0, rays[1].dz)
    assert.is_true(rays[1].oy > 2.0)
    assert.is_near(0.4, drop1.y, 1e-9)

    host:set_raycast_static(nil)
    rt:on_player_join("vic2", "Vic2")
    local vic2 = rt:get_player("vic2")
    vic2.invulnerableEnd = 0.0
    vic2.runStats.lv = 1
    for i = 1, vic2.stats.bladeCount do
      vic2.blades[i] = 0
    end
    vic2.health = 1

    local ang2 = Geometry.base_angle(killer.anchor, host.now() + Config.FIXED_DT * 0.5)
    host:set_player_position("killer", -10.0, 2.0, -10.0)
    host:set_player_position("vic2", -10.0 + 2.0 * math.cos(ang2), 2.0, -10.0 + 2.0 * math.sin(ang2))
    host:tick_frames(rt, 1, Config.FIXED_DT)
    assert.are.equal(Config.PLAYER_STATE.DEAD, vic2.state)

    local drop2 = nil
    for id, d in pairs(host:get_world_drops()) do
      if id ~= dropId1 then
        drop2 = d
        break
      end
    end
    assert.is_not_nil(drop2)
    assert.is_near(Config.DROP_GROUND_FALLBACK_Y, drop2.y, 1e-9)
  end)
end)
