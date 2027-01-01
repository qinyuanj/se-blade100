local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local UiStyle = require("client.ui_kit.api").UiStyle
local ClientInit = require("client.app.api").Bootstrap
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")
local RelayoutEnv = require("tests.support.relayout_test_env")

local DT = Config.FIXED_DT
local PARTIAL_RATIO = 0.2
local MAX_BLADE_SLOTS = Config.MAX_BLADE_COUNT
local CLASH_FIGHT_Z = 38.0
local CLASH_OPPONENT_X = 2.6
local CLASH_MAX_FRAMES = 900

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
  local localAttrs = fx.env.game.GetService(nil, "Players").LocalPlayer.Character.attrs
  localAttrs[Config.ATTRS.MASK] = mask
  localAttrs[Config.ATTRS.LIFE_ID] = charAttrs[Config.ATTRS.LIFE_ID]
  fx.set_time(host.ports.clock.now())
  fx.stateSignal:Fire(payload)
  return payload
end

local function step_clash_frames(host, rt, uid, opponentId, frames)
  local spawnY = Config.SPAWN_DEFAULT_Y
  for _ = 1, frames do
    host:set_player_position(uid, 0.0, spawnY, CLASH_FIGHT_Z)
    host:set_player_position(opponentId, CLASH_OPPONENT_X, spawnY, CLASH_FIGHT_Z)
    host:tick_frames(rt, 1, DT)
  end
end

local function drive_clash_until(host, rt, uid, opponentId, predicate, label)
  local spawnY = Config.SPAWN_DEFAULT_Y
  for _ = 1, CLASH_MAX_FRAMES do
    host:set_player_position(uid, 0.0, spawnY, CLASH_FIGHT_Z)
    host:set_player_position(opponentId, CLASH_OPPONENT_X, spawnY, CLASH_FIGHT_Z)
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
  for i = payload.bladeCount + 1, MAX_BLADE_SLOTS do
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
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.skip_tutorial(rt, "p2")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "p2" })

    CombatTestHelpers.gm_upgrade(rt, "p1", "lv", 4)
    CombatTestHelpers.gm_upgrade(rt, "p2", "cnt", 6)
    local msgStartIdx = #host:get_ui_messages() + 1

    local foundSlot = drive_clash_until(host, rt, "p1", "p2", function(snap, i)
      return snap.blades[i] == snap.stats.bladeMaxDur * PARTIAL_RATIO
    end, "partial clash 20% durability")

    assert.is_not_nil(foundSlot, "expected partial clash to leave a blade at 20% durability")
    local p1Snap = rt:get_player_snapshot("p1")
    local p2Snap = rt:get_player_snapshot("p2")
    local payload = last_hud_for(host, "p1")
    assert.is_not_nil(payload, "expected hud_stats sent to p1")
    assert.are.equal(p1Snap.bladeCount, #payload.blades)
    for i = 1, p1Snap.bladeCount do
      assert.are.equal(p1Snap.blades[i], payload.blades[i])
      assert.is_true(payload.blades[i] >= 0)
    end

    local msgs = host:get_ui_messages()
    local p1Count, p2Count = 0, 0
    for i = msgStartIdx, #msgs do
      local m = msgs[i]
      if type(m.payload) == "table" and m.payload.kind == "hud_stats" then
        assert.is_true(m.target == "p1" or m.target == "p2", "hud_stats 仅允许单播给目标玩家")
        if m.target == "p1" then
          p1Count = p1Count + 1
          assert.are.equal(p1Snap.stats.bladeMaxDur, m.payload.bladeMaxDur)
          assert.are.equal(p1Snap.bladeCount, #m.payload.blades)
        else
          p2Count = p2Count + 1
          assert.are.equal(p2Snap.stats.bladeMaxDur, m.payload.bladeMaxDur, "p2 不得收到 p1 的刀耐久上限")
          assert.are.equal(p2Snap.bladeCount, #m.payload.blades, "p2 不得收到 p1 的刀阵长度")
          for _, dur in ipairs(m.payload.blades) do
            assert.is_true(dur <= p2Snap.stats.bladeMaxDur, "p2 blades 不得包含只属于 p1 的高耐久样本")
          end
        end
      end
    end
    assert.is_true(p1Count > 0 and p2Count > 0, "双方各自收到独立单播 hud_stats")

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

  it("hud_stats 每条消息拥有独立 blades 快照且历史捕获消息不被后续同步改写", function()
    local playerState = {
      stats = {
        bladeCount = 2, bladeMaxDur = 50, bladeLevel = 2,
        bladeSpeedDeg = 120, bladeLength = 4, walkSpeed = 10, maxHealth = 500,
      },
      blades = { 50, 25 },
      permStats = {}, runStats = {}, health = 500,
    }
    local first = Protocol.build_hud_payload(playerState, 100)
    local firstBlades = first.blades
    playerState.stats.bladeCount = 5
    playerState.blades = { 10, 0, 40, 20, 0 }
    local second = Protocol.build_hud_payload(playerState, 101)
    assert.are_not.equal(firstBlades, second.blades)
    assert.are.equal(2, first.bladeCount)
    assert.are.equal(2, #firstBlades)
    assert.are.same({ 50, 25 }, firstBlades)
    assert.are.same({ 10, 0, 40, 20, 0 }, second.blades)

    local host = FakeHost.new({ start_time = 300.0, seed = 41 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
    rt:on_player_join("p1", "Alpha")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    local initialPayload = last_hud_for(host, "p1")
    local initialSnapshot = { initialPayload.blades[1], initialPayload.blades[2] }
    assert.are.equal(2, #initialPayload.blades)
    CombatTestHelpers.gm_upgrade(rt, "p1", "cnt", 3)
    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    assert.are.equal(2, initialPayload.bladeCount)
    assert.are.equal(2, #initialPayload.blades)
    assert.are.same(initialSnapshot, initialPayload.blades)
    local latest = last_hud_for(host, "p1")
    assert.is_true(#latest.blades == Config.BASE_BLADE_COUNT + 3)
  end)

  it("24.5% 到 25% 再回 24.5% 精确穿透填充高度且相同比例零冗余写入", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, syncCameraOnResize = true })
    local rtClient = ClientInit.Init({ env = fx.env })
    local view = rtClient.views.hud
    local base = {
      kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 20, bladeMaxDur = 200, bladeCount = 1,
      health = 500, maxHealth = 500, caps = {},
    }
    local function statsWithDur(d)
      local s = {}
      for k, v in pairs(base) do s[k] = v end
      s.blades = { d }
      return s
    end
    view:UpdateHud(statsWithDur(49), 1, 10)
    local slot = fx.byName.img_bladeSlot_1
    local fill = fx.byName.img_bladeSlotFill_1
    assert.is_near(0.245, fill.Size.y / slot.Size.y, 1e-6)
    view:UpdateHud(statsWithDur(50), 1, 10)
    assert.is_near(0.25, fill.Size.y / slot.Size.y, 1e-6)
    view:UpdateHud(statsWithDur(49), 1, 10)
    assert.is_near(0.245, fill.Size.y / slot.Size.y, 1e-6)

    fx.reset_write_counts()
    fx.set_write_tracking(true)
    view:UpdateHud(statsWithDur(49), 1, 10)
    fx.set_write_tracking(false)
    assert.are.equal(0, fx.get_node_write_count(fill, "Size"), "相同比例不得重复写 Size")
  end)

  it("Lv 标签与击杀摘要按各自依赖字段独立格式化与写入", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, syncCameraOnResize = true })
    local rtClient = ClientInit.Init({ env = fx.env })
    local view = rtClient.views.hud
    local s = {
      kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 4, bladeMaxDur = 50, bladeCount = 2,
      health = 500, maxHealth = 500, killCount = 1, blades = { 50, 50 }, caps = {},
    }
    view:UpdateHud(s, 3, 10)
    fx.reset_write_counts()
    fx.set_write_tracking(true)
    local updated = {}
    for k, v in pairs(s) do updated[k] = v end
    updated.killCount = 2
    view:UpdateHud(updated, 3, 10)
    fx.set_write_tracking(false)
    assert.are.equal(0, fx.get_node_write_count(fx.byName.label_topSummary, "Text"), "击杀变化不重写 Lv 文本")
    assert.are.equal(1, fx.get_node_write_count(fx.byName.label_hudMeta, "Text"))
  end)

  it("修刀扩容、恢复药、全碎重铸、提前拾取、无敌免损与三种复活均同步真实刀耐久", function()
    local host = FakeHost.new({ start_time = 200.0, seed = 31 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
    rt:on_player_join("p1", "Alpha")
    rt:on_player_join("p2", "Beta")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.skip_tutorial(rt, "p2")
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
    step_clash_frames(host, rt, "p1", "p2", 90)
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

    local _, upgradeDrop = CombatTestHelpers.spawn_ice_drop(host, rt, {
      rewardKind = "upgrade",
      rewardId = "blade_speed",
      gmUserId = "p1",
    })
    CombatTestHelpers.gm_break_all_blades(rt, "p1")
    host:tick_frames(rt, 1, DT)
    local pBroken = push_hud_to_client(host, fx, "p1")
    assert.are.equal(0, pBroken.aliveBladeCount)
    assert_fills_match_payload(fx, pBroken)
    assert.is_true(fx.byName.panel_reforge.Visible, "all blades broken shows reforge")

    host:set_player_position("p2", 80.0, Config.SPAWN_DEFAULT_Y, 80.0)
    host:set_player_position("p1", upgradeDrop.x, upgradeDrop.y, upgradeDrop.z)
    host:tick_frames(rt, 2, DT)
    local pPickup = push_hud_to_client(host, fx, "p1")
    assert.are.equal(1, pPickup.aliveBladeCount, "pickup during reforge repairs one blade and cancels reforge")
    assert.is_false(fx.byName.panel_reforge.Visible)
    assert_fills_match_payload(fx, pPickup)

    CombatTestHelpers.reforge_to_single_blade(host, rt, "p1", DT)
    local pReforged = push_hud_to_client(host, fx, "p1")
    assert.are.equal(1, pReforged.aliveBladeCount)
    local intactSlots = 0
    local reforgedSlotIdx = nil
    for i = 1, pReforged.bladeCount do
      if (pReforged.blades[i] or 0) > 0 then
        intactSlots = intactSlots + 1
        reforgedSlotIdx = i
        assert.are.equal(pReforged.bladeMaxDur, pReforged.blades[i], "重铸交付的唯一完好刀须满耐久")
      end
    end
    assert.are.equal(1, intactSlots, "重铸完成后恰好只有 1 把完好刀")
    local refSlot = fx.byName["img_bladeSlot_" .. reforgedSlotIdx]
    local refFill = fx.byName["img_bladeSlotFill_" .. reforgedSlotIdx]
    assert.is_true(refFill.Visible)
    assert.is_near(refSlot.Size.y, refFill.Size.y, 0.51, "重铸完成对应 UI 槽须满填")
    assert.is_false(fx.byName.panel_reforge.Visible)
    assert_fills_match_payload(fx, pReforged)

    for modeIdx, goodsId in ipairs({ Config.GOODS_ID.COIN_RESPAWN, Config.GOODS_ID.KEEP_RESPAWN }) do
      CombatTestHelpers.gm_kill_self(rt, "p1")
      host:tick_frames(rt, 2, DT)
      local pDead = push_hud_to_client(host, fx, "p1")
      for i = 1, pDead.bladeCount do
        assert.are.equal(0, pDead.blades[i], "dead payload blades all zero")
      end
      local okRes = CombatTestHelpers.purchase_respawn(rt, "p1", goodsId, 1, "tx_hud_" .. modeIdx)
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
    local pBeforeShrink = push_hud_to_client(host, fx, "p1")
    local expectedExpandedCount = Config.BASE_BLADE_COUNT + 3
    assert.are.equal(expectedExpandedCount, pBeforeShrink.bladeCount, "扩容后刀数上限须等于已知扩容值")
    assert.are.equal(expectedExpandedCount, #pBeforeShrink.blades)
    CombatTestHelpers.gm_reset_stats(rt, "p1")
    local pShrink = push_hud_to_client(host, fx, "p1")
    assert.are.equal(Config.BASE_BLADE_COUNT, pShrink.bladeCount, "缩容后刀数上限须回到独立基准值")
    assert.are.equal(Config.BASE_BLADE_COUNT, #pShrink.blades, "缩容后 blades 长度回到独立基准值")
    assert_fills_match_payload(fx, pShrink)
  end)

  it("主接缝端到端：真实拼刀全碎、拾取道具修刀、拾取扩容强化、击败榜首悬赏与 B_Mask 瞬态收敛", function()
    local host = FakeHost.new({ start_time = 400.0, seed = 59 })
    rt = Runtime.new(host.ports, { targetPopulation = 0, maxBots = 0 })
    rt:on_player_join("p1", "Alpha")
    rt:on_player_join("p2", "Beta")
    rt:on_player_join("p3", "Gamma")
    CombatTestHelpers.skip_tutorial(rt, "p1")
    CombatTestHelpers.skip_tutorial(rt, "p2")
    CombatTestHelpers.skip_tutorial(rt, "p3")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "p2", "p3" })

    local fx = make_client_hud()
    local _, heldDrop = CombatTestHelpers.spawn_ice_drop(host, rt, {
      rewardKind = "held",
      gmUserId = "p2",
    })
    local _, expandDrop = CombatTestHelpers.spawn_ice_drop(host, rt, {
      rewardKind = "upgrade",
      rewardId = "blade_count",
      gmUserId = "p2",
    })
    CombatTestHelpers.park_other_players(host, rt, { p1 = true, p2 = true })

    -- 1. 真实拼刀将 p1 刀阵打到全碎（不走 GM 全碎）
    CombatTestHelpers.gm_upgrade(rt, "p2", "lv", 5)
    CombatTestHelpers.gm_upgrade(rt, "p2", "cnt", 4)
    drive_clash_until(host, rt, "p1", "p2", function(snap)
      return snap.aliveBladeCount == 0
    end, "real clash breaks all blades")
    local pAllBroken = push_hud_to_client(host, fx, "p1")
    assert.are.equal(0, pAllBroken.aliveBladeCount)
    assert.is_true(fx.byName.panel_reforge.Visible, "真实拼刀全碎应显示重铸倒计时")
    assert_fills_match_payload(fx, pAllBroken)

    -- 2. 拾取道具掉落修补 1 把刀并取消重铸
    CombatTestHelpers.park_other_players(host, rt, { p1 = true })
    host:set_player_position("p1", heldDrop.x, heldDrop.y, heldDrop.z)
    host:tick_frames(rt, 2, DT)
    local pItemRepair = push_hud_to_client(host, fx, "p1")
    assert.are.equal(1, pItemRepair.aliveBladeCount, "拾取道具掉落修补 1 把刀")
    assert.is_false(fx.byName.panel_reforge.Visible)
    assert_fills_match_payload(fx, pItemRepair)

    -- 3. 拾取刀数上限强化掉落扩容（不走 GM 扩容）
    local beforeCount = pItemRepair.bladeCount
    host:set_player_position("p1", expandDrop.x, expandDrop.y, expandDrop.z)
    host:tick_frames(rt, 2, DT)
    local pDropExpand = push_hud_to_client(host, fx, "p1")
    assert.are.equal(beforeCount + 1, pDropExpand.bladeCount, "拾取 blade_count 掉落扩容")
    assert.are.equal(beforeCount + 1, #pDropExpand.blades)
    assert_fills_match_payload(fx, pDropExpand)

    -- 4. 击败榜首获得悬赏：回满生命、全部刀满耐久并点亮榜首徽章
    CombatTestHelpers.kill_by_pvp(host, rt, "p2", "p3", { breakVictimBlades = true })
    assert.are.equal("p2", rt:get_room_snapshot().leaderUserId)
    CombatTestHelpers.grant_kill_streak(host, rt, "p1", 1)
    assert.are.equal("p2", rt:get_room_snapshot().leaderUserId)
    CombatTestHelpers.damage_player_to(host, rt, "p1", math.max(50, rt:get_player_snapshot("p1").health - 100))
    CombatTestHelpers.damage_player_to(host, rt, "p2", math.min(rt:get_player_snapshot("p2").health, pDropExpand.bladeMaxDur))
    CombatTestHelpers.kill_by_pvp(host, rt, "p1", "p2", { breakVictimBlades = true })
    assert.are.equal("p1", rt:get_room_snapshot().leaderUserId)
    local pBounty = push_hud_to_client(host, fx, "p1")
    assert.is_true(pBounty.isLeader)
    assert.are.equal(pBounty.maxHealth, pBounty.health)
    assert.are.equal(pBounty.bladeCount, pBounty.aliveBladeCount)
    for i = 1, pBounty.bladeCount do
      assert.are.equal(pBounty.bladeMaxDur, pBounty.blades[i], "榜首悬赏修满第 " .. i .. " 把刀")
    end
    assert.is_true(fx.byName.badge_leaderTop.Visible)
    assert_fills_match_payload(fx, pBounty)

    -- 5. 仅 B_Mask 同步属性先变化（修好碎刀而 hud_stats 未到）按 1.0 兜底，随后 hud_stats 到达收敛真实比例
    local localAttrs = fx.env.game.GetService(nil, "Players").LocalPlayer.Character.attrs
    local lifeId = pBounty.lifeId or 1
    localAttrs[Config.ATTRS.LIFE_ID] = lifeId
    localAttrs[Config.ATTRS.MASK] = 1
    local basePayload = {
      kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = lifeId,
      bladeLevel = 4, bladeMaxDur = 50, bladeCount = 2, aliveBladeCount = 1,
      blades = { 50, 0 }, health = 500, maxHealth = 500, caps = {},
    }
    fx.set_time(host.ports.clock.now() + 1.0)
    fx.stateSignal:Fire(basePayload)
    assert.is_false(fx.byName.img_bladeSlotFill_2.Visible)
    assert.are.equal("刀数 1/2", fx.byName.label_bladeAlive.Text)

    localAttrs[Config.ATTRS.MASK] = 3
    fx.set_time(host.ports.clock.now() + 1.05)
    fx.frameSignal:Fire()
    assert.is_true(fx.byName.img_bladeSlotFill_2.Visible, "仅 B_Mask 变完好时立刻点亮槽位")
    assert.is_near(1.0, fx.byName.img_bladeSlotFill_2.Size.y / fx.byName.img_bladeSlot_2.Size.y, 1e-6, "瞬态兜底 1.0 满填")
    assert.are.equal("刀数 2/2", fx.byName.label_bladeAlive.Text)

    local convergedPayload = {
      kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE, lifeId = lifeId,
      bladeLevel = 4, bladeMaxDur = 50, bladeCount = 2, aliveBladeCount = 2,
      blades = { 50, 20 }, health = 500, maxHealth = 500, caps = {},
    }
    fx.set_time(host.ports.clock.now() + 1.10)
    fx.stateSignal:Fire(convergedPayload)
    assert.is_near(0.4, fx.byName.img_bladeSlotFill_2.Size.y / fx.byName.img_bladeSlot_2.Size.y, 1e-6, "hud_stats 到达后收敛到真实比例 40%")
  end)

  it("全部配置上限槽位预创建、同状态全节点零冗余写入且重排后比例与倒计时保持", function()
    local fx = RelayoutEnv.make_relayout_env({ sw = 1920, sh = 1080, syncCameraOnResize = true })
    local rtClient = ClientInit.Init({ env = fx.env })
    local view = rtClient.views.hud
    -- 兼容 Config 上限 22，同时显式覆盖 21 与 MAX_BLADE_SLOTS
    for i = 1, MAX_BLADE_SLOTS do
      local slot = fx.byName["img_bladeSlot_" .. i]
      local fill = fx.byName["img_bladeSlotFill_" .. i]
      assert.is_not_nil(slot)
      assert.are.equal("EUIImage", slot.ClassName)
      assert.are.equal("EUIImage", fill.ClassName)
      assert.is_true(fill.Parent == slot, "fill is child of slot " .. i)
      assert.is_near(0.5, fill.Anchor.x, 1e-6)
      assert.is_near(0.0, fill.Anchor.y, 1e-6)
    end

    local blades = { 42, 132.3, 210, 0, 63 }
    for i = 6, MAX_BLADE_SLOTS do
      blades[i] = 210
    end
    local stats = {
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 20,
      bladeMaxDur = 210,
      bladeCount = MAX_BLADE_SLOTS,
      health = 2100,
      maxHealth = 2100,
      blades = blades,
      invulnerableRemain = 6.5,
      speedBoostRemain = 4.2,
      reforgeRemain = 0,
      caps = {},
    }
    local maskWithBroken4 = Geometry.mask_from_durabilities(blades, MAX_BLADE_SLOTS)
    view:UpdateHud(stats, maskWithBroken4, 10.0)

    fx.reset_write_counts()
    fx.set_write_tracking(true)
    view:UpdateHud(stats, maskWithBroken4, 10.0)
    view:UpdateHud(stats, maskWithBroken4, 10.0)
    fx.set_write_tracking(false)

    local checkedProps = { "Visible", "Color", "Size", "Position", "Rotation", "Opacity", "Percent", "Text", "TextColor", "FontSize" }
    for i = 1, MAX_BLADE_SLOTS do
      for _, node in ipairs({ fx.byName["img_bladeSlot_" .. i], fx.byName["img_bladeSlotFill_" .. i] }) do
        for _, prop in ipairs(checkedProps) do
          assert.are.equal(0, fx.get_node_write_count(node, prop), node.Name .. "." .. prop .. " 零冗余写入")
        end
      end
    end
    for _, nodeName in ipairs({
      "label_topSummary", "label_bladeAlive", "label_hp", "label_hudMeta",
      "img_hpBg", "bar_hpGhost", "bar_hp", "bar_shieldOverlay", "bar_hpFlash",
      "panel_ctrlShield", "panel_ctrlProtected", "panel_ctrlStun", "panel_ctrlSlow", "panel_ctrlSpeedBoost",
      "panel_ctrlShield_label", "panel_ctrlSpeedBoost_label",
    }) do
      local node = fx.byName[nodeName]
      assert.are.equal(0, fx.get_node_write_count(node), nodeName .. " 静态重复更新零写入")
    end

    local expectedShieldPct = fx.byName.bar_shieldOverlay.Percent
    local expectedShieldText = fx.byName.panel_ctrlShield_label.Text
    local expectedSpeedText = fx.byName.panel_ctrlSpeedBoost_label.Text
    local expectedRatios = { [1] = 42 / 210, [2] = 132.3 / 210, [3] = 1.0, [5] = 63 / 210, [21] = 1.0, [MAX_BLADE_SLOTS] = 1.0 }
    local presets5 = {
      { 1920, 1441 }, { 1920, 1199 }, { 1922, 1080 }, { 2280, 1080 }, { 2402, 1080 },
    }
    for _, res in ipairs(presets5) do
      fx.reset_create_count()
      fx.reset_find_count()
      assert.is_true(view:Relayout(res[1], res[2]))
      assert.are.equal(0, fx.get_create_count(), "Relayout creates no nodes")
      assert.are.equal(0, fx.get_find_count(), "Relayout performs no FindFirstChild")
      for i, ratio in pairs(expectedRatios) do
        local slot = fx.byName["img_bladeSlot_" .. i]
        local fill = fx.byName["img_bladeSlotFill_" .. i]
        assert.is_true(fill.Visible)
        assert.is_near(ratio, fill.Size.y / slot.Size.y, 0.03, "ratio preserved after relayout slot " .. i)
        assert.is_near(0.5, fill.Anchor.x, 1e-6)
        assert.is_near(0.0, fill.Anchor.y, 1e-6)
        assert.is_near(slot.Size.x * 0.5, fill.Position.x, 0.01)
        assert.is_near(0.0, fill.Position.y, 0.01)
      end
      assert.is_false(fx.byName.img_bladeSlotFill_4.Visible, "broken slot stays broken after relayout")
      assert.is_true(fx.byName.bar_shieldOverlay.Visible)
      assert.is_near(expectedShieldPct, fx.byName.bar_shieldOverlay.Percent, 1e-6)
      assert.is_true(fx.byName.panel_ctrlShield.Visible)
      assert.are.equal(expectedShieldText, fx.byName.panel_ctrlShield_label.Text)
      assert.is_true(fx.byName.panel_ctrlSpeedBoost.Visible)
      assert.are.equal(expectedSpeedText, fx.byName.panel_ctrlSpeedBoost_label.Text)
    end

    -- 重铸态推进时间仅更新预期警示脉动 Opacity，不重写槽位几何与显隐
    local reforgeStats = {
      kind = "hud_stats", state = Config.PLAYER_STATE.ALIVE,
      bladeLevel = 20, bladeMaxDur = 210, bladeCount = MAX_BLADE_SLOTS,
      blades = {}, health = 2100, maxHealth = 2100, reforgeRemain = 1.5, caps = {},
    }
    for i = 1, MAX_BLADE_SLOTS do reforgeStats.blades[i] = 0 end
    view:UpdateHud(reforgeStats, 0, 20.0)
    fx.reset_write_counts()
    fx.set_write_tracking(true)
    view:UpdateHud(reforgeStats, 0, 20.25)
    fx.set_write_tracking(false)
    assert.is_true(fx.get_node_write_count(fx.byName.ring_reforge, "Opacity") > 0, "重铸脉动动画按时间推进写 Opacity")
    for i = 1, MAX_BLADE_SLOTS do
      assert.are.equal(0, fx.get_node_write_count(fx.byName["img_bladeSlot_" .. i]), "重铸脉动不重写槽位 " .. i)
    end
  end)
end)
