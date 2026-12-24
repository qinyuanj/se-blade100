local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local UiStyle = require("client.ui_kit.api").UiStyle
local ClientInit = require("client.app.api").Bootstrap
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local RelayoutEnv = require("tests.support.relayout_test_env")

local DT = Config.FIXED_DT
local PARTIAL_RATIO = 0.2

local function make_client_hud()
  local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, syncCameraOnResize = true })
  local rtClient = ClientInit.Init({ env = fx.env })
  return fx, rtClient.views.hud
end

local function assert_color_eq(actual, expected, label)
  assert.is_not_nil(actual, label)
  assert.is_near(expected.r, actual.r, 1e-6, label)
  assert.is_near(expected.g, actual.g, 1e-6, label)
  assert.is_near(expected.b, actual.b, 1e-6, label)
end

local function last_hud_for(host, userId)
  local msgs = host:get_ui_messages()
  for i = #msgs, 1, -1 do
    local m = msgs[i]
    if m.target == userId and type(m.payload) == "table" and m.payload.kind == "hud_stats" then
      return m.payload
    end
  end
  return nil
end

local function push_hud_to_client(host, fx, userId)
  local payload = last_hud_for(host, userId)
  assert.is_not_nil(payload, "expected hud_stats payload for " .. userId)
  local charAttrs = host:get_character(userId).attrs
  local mask = charAttrs[Config.ATTRS.MASK]
  fx.env.game.GetService(nil, "Players").LocalPlayer.Character.attrs[Config.ATTRS.MASK] = mask
  fx.set_time(host.ports.clock.now())
  fx.stateSignal:Fire(payload)
  return payload
end

local function drive_clash_until(host, rt, uid, opponentId, predicate, label)
  local fightZ = 38.0
  local spawnY = Config.SPAWN_DEFAULT_Y
  for _ = 1, 900 do
    host:set_player_position(uid, 0.0, spawnY, fightZ)
    host:set_player_position(opponentId, 2.6, spawnY, fightZ)
    host:tick_frames(rt, 1, DT)
    local snap = rt:get_player_snapshot(uid)
    for i = 1, snap.bladeCount do
      if predicate(snap, i) then
        return i
      end
    end
  end
  error("timed out waiting for clash condition: " .. label)
end

local function assert_fills_match_payload(fx, payload)
  local minPx = UiStyle.BLADE_DUR_MIN_FILL_PX
  for i = 1, payload.bladeCount do
    local slotNode = fx.byName["img_bladeSlot_" .. i]
    local fillNode = fx.byName["img_bladeSlotFill_" .. i]
    local dur = payload.blades[i]
    if dur > 0 then
      local expectedH = math.min(slotNode.Size.y, math.max(minPx, (dur / payload.bladeMaxDur) * slotNode.Size.y))
      assert.is_true(fillNode.Visible, "fill visible for slot " .. i)
      assert.is_near(expectedH, fillNode.Size.y, 0.51, "fill height for slot " .. i)
    else
      assert.is_false(fillNode.Visible, "fill hidden for broken slot " .. i)
      assert.is_true(fillNode.Size.y > 0, "hidden broken fill keeps positive geometry size")
    end
  end
  for i = payload.bladeCount + 1, 21 do
    assert.is_false(fx.byName["img_bladeSlot_" .. i].Visible, "unused slot hidden: " .. i)
    assert.is_false(fx.byName["img_bladeSlotFill_" .. i].Visible, "unused fill hidden: " .. i)
  end
end

describe("hud blade durability sync (#216)", function()
  local rt = nil

  after_each(function()
    if rt then
      rt:on_close()
      rt = nil
    end
    ClientInit.Destroy()
  end)

  it("真实拼刀部分扣耐仅向本人下发刀耐久且客户端按 20% 比例填充", function()
    local host = FakeHost.new({ start_time = 50.0, seed = 23 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
    rt:on_player_join("p1", "Alpha")
    rt:on_player_join("p2", "Beta")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "p2" })

    CombatTestHelpers.gm_upgrade(rt, "p1", "lv", 4)
    CombatTestHelpers.gm_upgrade(rt, "p2", "cnt", 6)

    local foundSlot = nil
    local fightZ = 38.0
    local spawnY = Config.SPAWN_DEFAULT_Y
    for _ = 1, 900 do
      host:set_player_position("p1", 0.0, spawnY, fightZ)
      host:set_player_position("p2", 2.6, spawnY, fightZ)
      host:tick_frames(rt, 1, DT)
      local snap = rt:get_player_snapshot("p1")
      for i = 1, snap.bladeCount do
        if snap.blades[i] == snap.stats.bladeMaxDur * PARTIAL_RATIO then
          foundSlot = i
          break
        end
      end
      if foundSlot ~= nil then
        break
      end
    end

    assert.is_not_nil(foundSlot, "expected partial clash to leave a blade at 20% durability")
    local p1Snap = rt:get_player_snapshot("p1")
    local payload = last_hud_for(host, "p1")
    assert.is_not_nil(payload, "expected hud_stats sent to p1")
    assert.are.equal(p1Snap.bladeCount, #payload.blades)
    for i = 1, p1Snap.bladeCount do
      assert.are.equal(p1Snap.blades[i], payload.blades[i])
      assert.is_true(payload.blades[i] >= 0)
    end

    local msgs = host:get_ui_messages()
    for i = 1, #msgs do
      local m = msgs[i]
      if type(m.payload) == "table" and m.payload.kind == "hud_stats" then
        assert.is_true(m.target == "p1" or m.target == "p2", "hud_stats must only target individual players")
      end
    end

    local fx = make_client_hud()
    local mask = Geometry.mask_from_durabilities(p1Snap.blades, p1Snap.bladeCount)
    fx.env.game.GetService(nil, "Players").LocalPlayer.Character.attrs[Config.ATTRS.MASK] = mask
    fx.set_time(host.ports.clock.now())
    fx.stateSignal:Fire(payload)

    local slotNode = fx.byName["img_bladeSlot_" .. foundSlot]
    local fillNode = fx.byName["img_bladeSlotFill_" .. foundSlot]
    assert.is_not_nil(fillNode, "expected prebuilt blade durability fill node")
    assert.are.equal("EUIImage", fillNode.ClassName)
    assert.is_true(fillNode.Visible)
    assert.is_near(0.5, fillNode.Anchor.x, 1e-6)
    assert.is_near(0.0, fillNode.Anchor.y, 1e-6)
    assert.is_near(slotNode.Size.x * 0.5, fillNode.Position.x, 1e-6)
    assert.is_near(0.0, fillNode.Position.y, 1e-6)
    assert.is_true(slotNode.Size.y > 0)
    assert.is_near(PARTIAL_RATIO, fillNode.Size.y / slotNode.Size.y, 1e-6)
    assert.is_true(UiStyle.BLADE_DUR_LOW_RATIO >= PARTIAL_RATIO)
  end)

  it("位掩码与刀耐久按四条规则合并并区分低耐久、残刀与碎刀", function()
    local fx, view = make_client_hud()
    local S = UiStyle.STYLE
    local base = {
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 9,
      bladeMaxDur = 100,
      bladeCount = 5,
      health = 500,
      maxHealth = 500,
      reforgeRemain = 0,
      caps = {},
    }

    local merged = {}
    for k, v in pairs(base) do merged[k] = v end
    merged.blades = { 90, 50, 25, 3, 0 }
    local maskAlive245 = 2 + 4 + 16
    view:UpdateHud(merged, maskAlive245, 10.0)

    local slot1Fill = fx.byName.img_bladeSlotFill_1
    assert.is_false(slot1Fill.Visible, "rule 1: mask broken overrides positive stale blades")
    assert.is_true(slot1Fill.Size.y > 0)
    assert_color_eq(fx.byName.img_bladeSlot_1.Color, S.BLADE_DUR_BROKEN_COLOR, "broken slot color")

    local slot2 = fx.byName.img_bladeSlot_2
    local fill2 = fx.byName.img_bladeSlotFill_2
    assert.is_true(fill2.Visible)
    assert.is_near(0.5, fill2.Size.y / slot2.Size.y, 1e-6)
    assert_color_eq(fill2.Color, S.BLADE_DUR_FILL_COLOR, "normal fill color")

    local slot3 = fx.byName.img_bladeSlot_3
    local fill3 = fx.byName.img_bladeSlotFill_3
    assert.is_near(0.25, fill3.Size.y / slot3.Size.y, 1e-6, "0.25 ratio boundary height")
    assert_color_eq(fill3.Color, S.BLADE_DUR_LOW_COLOR, "0.25 ratio boundary low color")

    assert.is_false(fx.byName.img_bladeSlotFill_4.Visible, "slot 4 broken by mask")

    local slot5 = fx.byName.img_bladeSlot_5
    local fill5 = fx.byName.img_bladeSlotFill_5
    assert.is_true(fill5.Visible, "rule 3: alive mask with non-positive blades falls back to full")
    assert.is_near(1.0, fill5.Size.y / slot5.Size.y, 1e-6)
    assert_color_eq(fill5.Color, S.BLADE_DUR_FILL_COLOR, "fallback full uses normal color")

    local tiny = { bladeCount = 4, bladeMaxDur = 210, blades = { 4, 0, 42, 210 } }
    local tinyStats = {}
    for k, v in pairs(base) do tinyStats[k] = v end
    for k, v in pairs(tiny) do tinyStats[k] = v end
    view:UpdateHud(tinyStats, nil, 11.0)

    local fillTiny = fx.byName.img_bladeSlotFill_1
    local slotTiny = fx.byName.img_bladeSlot_1
    assert.is_true(fillTiny.Visible, "rule 4: tiny positive dur is still alive")
    assert.are.equal(UiStyle.BLADE_DUR_MIN_FILL_PX, fillTiny.Size.y, "tiny durability keeps min visible pixel height")
    assert_color_eq(fillTiny.Color, S.BLADE_DUR_LOW_COLOR, "tiny durability uses low color")
    assert.is_false(fx.byName.img_bladeSlotFill_2.Visible, "rule 4: zero dur in blades is broken without mask")
    assert.is_true(fx.byName.img_bladeSlotFill_2.Size.y > 0)
    assert.is_true(fx.byName.img_bladeSlotFill_3.Visible)
    assert.is_near(0.2, fx.byName.img_bladeSlotFill_3.Size.y / fx.byName.img_bladeSlot_3.Size.y, 1e-6)
    assert_color_eq(fx.byName.img_bladeSlotFill_3.Color, S.BLADE_DUR_LOW_COLOR, "20% durability uses low color")
    assert.is_near(1.0, fx.byName.img_bladeSlotFill_4.Size.y / fx.byName.img_bladeSlot_4.Size.y, 1e-6)
    assert.are.equal("刀数 3/4", fx.byName.label_bladeAlive.Text, "rule 4 derives alive blade count from positive blades")
    assert.is_not_nil(slotTiny)

    local legacy = { bladeCount = 4, bladeMaxDur = 210 }
    local legacyStats = {}
    for k, v in pairs(base) do legacyStats[k] = v end
    for k, v in pairs(legacy) do legacyStats[k] = v end
    view:UpdateHud(legacyStats, 1, 12.0)
    assert.is_true(fx.byName.img_bladeSlotFill_1.Visible, "slot 1 alive under mask=1")
    assert.is_near(1.0, fx.byName.img_bladeSlotFill_1.Size.y / fx.byName.img_bladeSlot_1.Size.y, 1e-6)
    assert.is_false(fx.byName.img_bladeSlotFill_2.Visible, "legacy payload without blades still honors mask broken")
  end)

  it("修刀扩容、恢复药、全碎重铸、提前拾取、无敌免损与三种复活均同步真实刀耐久", function()
    local host = FakeHost.new({ start_time = 200.0, seed = 31 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
    rt:on_player_join("p1", "Alpha")
    rt:on_player_join("p2", "Beta")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "p2" })

    local fx = make_client_hud()

    CombatTestHelpers.gm_upgrade(rt, "p1", "cnt", 2)
    local pExpand = push_hud_to_client(host, fx, "p1")
    assert.are.equal(pExpand.bladeCount, #pExpand.blades)
    assert_fills_match_payload(fx, pExpand)

    CombatTestHelpers.gm_upgrade(rt, "p1", "lv", 4)
    CombatTestHelpers.gm_upgrade(rt, "p2", "cnt", 6)
    local partialSlot = drive_clash_until(host, rt, "p1", "p2", function(snap, i)
      local d = snap.blades[i] or 0
      return d > 0 and d < snap.stats.bladeMaxDur
    end, "partial durability loss")
    local pPartial = push_hud_to_client(host, fx, "p1")
    assert.is_true(pPartial.blades[partialSlot] < pPartial.bladeMaxDur and pPartial.blades[partialSlot] > 0)
    assert_fills_match_payload(fx, pPartial)

    CombatTestHelpers.gm_apply_shield(rt, "p1")
    local beforeShield = rt:get_player_snapshot("p1").blades
    for _ = 1, 90 do
      host:set_player_position("p1", 0.0, Config.SPAWN_DEFAULT_Y, 38.0)
      host:set_player_position("p2", 2.6, Config.SPAWN_DEFAULT_Y, 38.0)
      host:tick_frames(rt, 1, DT)
    end
    local afterShieldSnap = rt:get_player_snapshot("p1")
    assert.same(beforeShield, afterShieldSnap.blades, "invulnerable blades do not lose durability")
    local pInv = push_hud_to_client(host, fx, "p1")
    assert_fills_match_payload(fx, pInv)

    CombatTestHelpers.gm_give_item(rt, "p1", Config.HELD_ITEM.POTION)
    local potionRes = rt:on_intent("p1", { kind = Config.INTENT_KIND.USE_HELD_ITEM })
    assert.is_true(potionRes.used)
    local pPotion = push_hud_to_client(host, fx, "p1")
    assert_fills_match_payload(fx, pPotion)
    for i = 1, pPotion.bladeCount do
      assert.are.equal(pPotion.bladeMaxDur, pPotion.blades[i], "potion refills all blades")
    end

    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    host:tick_frames(rt, 1, DT)
    local pBroken = push_hud_to_client(host, fx, "p1")
    assert.are.equal(0, pBroken.aliveBladeCount)
    assert_fills_match_payload(fx, pBroken)
    assert.is_true(fx.byName.panel_reforge.Visible, "all blades broken shows reforge")

    local bx, by, bz = host.ports.world.get_player_position("p1")
    rt.arena:spawn_drop({
      source = "gm",
      rewardKind = "upgrade",
      rewardType = Config.UPGRADE_TYPE.BLADE_SPEED,
      originX = bx,
      originZ = bz,
      x = bx,
      y = by,
      z = bz,
      pickupLockSec = 0.0,
      ttlSec = 30.0,
    }, host.ports.clock.now())
    host:set_player_position("p2", 80.0, Config.SPAWN_DEFAULT_Y, 80.0)
    host:tick_frames(rt, 2, DT)
    local pPickup = push_hud_to_client(host, fx, "p1")
    assert.are.equal(1, pPickup.aliveBladeCount, "pickup during reforge repairs one blade and cancels reforge")
    assert.is_false(fx.byName.panel_reforge.Visible)
    assert_fills_match_payload(fx, pPickup)

    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1", DT)
    local pReforged = push_hud_to_client(host, fx, "p1")
    assert.are.equal(1, pReforged.aliveBladeCount)
    assert.is_false(fx.byName.panel_reforge.Visible)
    assert_fills_match_payload(fx, pReforged)

    for modeIdx, goodsId in ipairs({ Config.GOODS_ID.COIN_RESPAWN, Config.GOODS_ID.KEEP_RESPAWN }) do
      CombatTestHelpers.gm_kill_self(rt, "p1")
      host:tick_frames(rt, 2, DT)
      local pDead = push_hud_to_client(host, fx, "p1")
      for i = 1, pDead.bladeCount do
        assert.are.equal(0, pDead.blades[i], "dead payload blades all zero")
      end
      local okRes = rt:on_purchase_completed("p1", goodsId, 1, "tx_hud_" .. modeIdx)
      assert.is_true(okRes.ok, "paid respawn succeeds")
      host:tick_frames(rt, 1, DT)
      local pBack = push_hud_to_client(host, fx, "p1")
      assert.are.equal(Config.PLAYER_STATE.ALIVE, pBack.state)
      assert_fills_match_payload(fx, pBack)
      for i = 1, pBack.bladeCount do
        assert.are.equal(pBack.bladeMaxDur, pBack.blades[i], "respawn restores full blade durability")
      end
    end

    CombatTestHelpers.gm_kill_self(rt, "p1")
    host:tick_frames(rt, 2, DT)
    for _ = 1, 6000 do
      host:tick_frames(rt, 1, DT)
      if rt:get_player_snapshot("p1").state == Config.PLAYER_STATE.ALIVE then
        break
      end
    end
    assert.are.equal(Config.PLAYER_STATE.ALIVE, rt:get_player_snapshot("p1").state)
    local pFree = push_hud_to_client(host, fx, "p1")
    assert_fills_match_payload(fx, pFree)
    for i = 1, pFree.bladeCount do
      assert.are.equal(pFree.bladeMaxDur, pFree.blades[i], "free respawn restores full durability")
    end

    CombatTestHelpers.gm_upgrade(rt, "p1", "cnt", 3)
    CombatTestHelpers.gm_reset_stats(rt, "p1")
    local pShrink = push_hud_to_client(host, fx, "p1")
    assert.are.equal(#pShrink.blades, pShrink.bladeCount, "shrunk bladeCount clears stale buffer tail")
    assert_fills_match_payload(fx, pShrink)
  end)

  it("21 槽位与填充全部预创建且同状态零冗余写入、重排后比例保持", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, syncCameraOnResize = true })
    local rtClient = ClientInit.Init({ env = fx.env })
    local view = rtClient.views.hud
    for i = 1, 21 do
      local slot = fx.byName["img_bladeSlot_" .. i]
      local fill = fx.byName["img_bladeSlotFill_" .. i]
      assert.is_not_nil(slot)
      assert.are.equal("EUIImage", slot.ClassName)
      assert.are.equal("EUIImage", fill.ClassName)
      assert.is_true(fill.Parent == slot, "fill is child of slot " .. i)
      assert.is_near(0.5, fill.Anchor.x, 1e-6)
      assert.is_near(0.0, fill.Anchor.y, 1e-6)
    end

    local stats = {
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 20,
      bladeMaxDur = 210,
      bladeCount = 21,
      health = 2100,
      maxHealth = 2100,
      blades = { 42, 210, 168, 105, 63 },
      reforgeRemain = 0,
      caps = {},
    }
    local mask21 = Geometry.full_mask(21)
    view:UpdateHud(stats, mask21, 10.0)

    local tracked = {}
    local writes = {}
    for i = 1, 21 do
      for _, node in ipairs({ fx.byName["img_bladeSlot_" .. i], fx.byName["img_bladeSlotFill_" .. i] }) do
        local counts = {}
        tracked[#tracked + 1] = { node = node, counts = counts }
        local mt = getmetatable(node)
        local rawNewIndex = mt.__newindex
        mt.__newindex = function(t, k, v)
          if k == "Size" or k == "Color" or k == "Visible" or k == "Opacity" or k == "Position" then
            counts[k] = (counts[k] or 0) + 1
          end
          rawNewIndex(t, k, v)
        end
      end
    end

    view:UpdateHud(stats, mask21, 10.0)
    view:UpdateHud(stats, mask21, 10.0)
    for _, entry in ipairs(tracked) do
      for k, c in pairs(entry.counts) do
        writes[k] = (writes[k] or 0) + c
      end
    end
    assert.are.same({}, writes, "repeated identical UpdateHud must not write node properties")

    local ratios = { 42 / 210, 1.0, 168 / 210, 105 / 210, 63 / 210 }
    for _, res in ipairs({ { 1440, 1080 }, { 2402, 1080 }, { 1024, 768 }, { 1920, 1080 } }) do
      fx.reset_create_count()
      fx.reset_find_count()
      assert.is_true(view:Relayout(res[1], res[2]))
      assert.are.equal(0, fx.get_create_count(), "Relayout creates no nodes")
      assert.are.equal(0, fx.get_find_count(), "Relayout performs no FindFirstChild")
      for i = 1, 5 do
        local slot = fx.byName["img_bladeSlot_" .. i]
        local fill = fx.byName["img_bladeSlotFill_" .. i]
        assert.is_near(ratios[i], fill.Size.y / slot.Size.y, 0.03, "ratio preserved after relayout slot " .. i)
        assert.is_near(0.5, fill.Anchor.x, 1e-6)
        assert.is_near(0.0, fill.Anchor.y, 1e-6)
        assert.is_near(slot.Size.x * 0.5, fill.Position.x, 0.01)
        assert.is_near(0.0, fill.Position.y, 0.01)
      end
    end
  end)
end)
