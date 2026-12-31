local Config = require("common.kernel.api").Config
local Geometry = require("common.kernel.api").Geometry
local Protocol = require("common.protocol.api").Protocol
local VisualAssets = require("client.ui_kit.api").VisualAssets
local ClientInit = require("client.app.api").Bootstrap
local Runtime = require("server.app.api").Runtime
local FakeHost = require("tests.support.fake_host")
local CombatTestHelpers = require("tests.support.combat_test_helpers")

local DT = Config.FIXED_DT
local ATTRS = Config.ATTRS

local function make_signal()
  local cbs = {}
  return {
    Connect = function(_, fn)
      cbs[#cbs + 1] = fn
      return {
        Disconnect = function()
          for i, cb in ipairs(cbs) do
            if cb == fn then
              cbs[i] = nil
              break
            end
          end
        end,
      }
    end,
    Fire = function(_, ...)
      local snap = {}
      for _, cb in ipairs(cbs) do
        if cb ~= nil then
          snap[#snap + 1] = cb
        end
      end
      for _, cb in ipairs(snap) do
        cb(...)
      end
    end,
  }
end

local function make_node(className, name, props)
  local raw = {
    ClassName = className,
    Name = name or className,
    Visible = true,
    Opacity = 1,
    TouchEnabled = false,
    children = {},
    removed = false,
    destroyed = false,
    released = false,
  }
  for k, v in pairs(props or {}) do
    raw[k] = v
  end
  local node = {}
  function node:FindFirstChild(targetName, recursive)
    for _, ch in ipairs(raw.children) do
      if ch ~= nil and ch.Name == targetName then
        return ch
      end
      if recursive and ch ~= nil then
        local found = ch:FindFirstChild(targetName, true)
        if found then
          return found
        end
      end
    end
    return nil
  end
  function node:RemoveFromParent()
    raw.removed = true
  end
  function node:Release()
    raw.released = true
  end
  function node:Destroy()
    raw.destroyed = true
  end
  return setmetatable(node, {
    __index = function(_, k)
      return raw[k]
    end,
    __newindex = function(_, k, v)
      raw[k] = v
    end,
  })
end

local function make_harness(opts)
  opts = opts or {}
  local host = FakeHost.new({ start_time = opts.startTime or 100.0, seed = opts.seed or 23901 })
  local rt = Runtime.new(host.ports, { aiEnabled = false, targetPopulation = 0, maxBots = 0 })

  local stateSignal = make_signal()
  local fxSignal = make_signal()
  local frameSignal = make_signal()
  local inputSignal = make_signal()
  local playerRemovingSignal = make_signal()
  local sceneNodes = {}
  local allNodes = {}
  local activePlayers = {}
  local entryByUid = {}
  local rootNode = make_node("EUILayout", "Root", { Size = { x = 1920, y = 1080 } })

  local function make_client_char(uid)
    local attrs = {}
    local signals = {}
    local char = {
      Name = "Char_" .. uid,
      Parent = true,
      pos = { x = 0, y = 2, z = 0 },
      Controller = {
        DisplayDistanceType = 1,
        HPBarShowMode = 2,
        Health = 1,
        MaxHealth = 1,
      },
    }
    function char:GetPosition()
      return self.pos
    end
    function char:GetAttribute(key)
      return attrs[key]
    end
    function char:SetAttribute(key, value)
      attrs[key] = value
      local sig = signals[key]
      if sig then
        sig:Fire(value)
      end
    end
    function char:GetAttributeChangedSignal(key)
      local sig = signals[key]
      if not sig then
        sig = make_signal()
        signals[key] = sig
      end
      return sig
    end
    function char:EnableFresnelEffect()
    end
    return char, attrs
  end

  local services = {
    World = {
      ChildAdded = make_signal(),
      ChildRemoved = make_signal(),
      GetServerTime = function()
        return host.ports.clock.now()
      end,
      FindFirstChild = function()
        return nil
      end,
      GetChildren = function()
        return {}
      end,
      CreateUnit = function(_, className, desc)
        if className == "RenderUnit" or className == "EffectUnit" then
          return {
            ModelVisible = false,
            PivotTo = function() end,
            Destroy = function() end,
          }
        elseif className == "SoundUnit" then
          local su = make_node(className, desc and desc.Name, desc)
          su.Ended = make_signal()
          su.Stopped = make_signal()
          su.Play = function() end
          su.Stop = function() end
          su.SetVolume = function() end
          return su
        end
        local n = make_node(className, desc and desc.Name, desc)
        if desc and desc.Parent and desc.Parent.children then
          desc.Parent.children[#desc.Parent.children + 1] = n
        end
        allNodes[#allNodes + 1] = n
        return n
      end,
    },
    Players = {
      LocalPlayer = nil,
      PlayerRemoving = playerRemovingSignal,
      GetPlayers = function()
        return activePlayers
      end,
      GetPlayerByUserId = function(_, uid)
        for _, p in ipairs(activePlayers) do
          if p.UserId == uid then
            return p
          end
        end
        return nil
      end,
    },
    SceneGui = {
      CreateSceneNodeAttachUnit = function(_, unit, socket, offset, inheritVisible, nodeInfo)
        local node = make_node("EUISceneNode", (nodeInfo and nodeInfo.Name) or "SceneNode", nodeInfo)
        node.Position = offset
        local rec = {
          node = node,
          unit = unit,
          socket = socket,
          offset = offset,
          inheritVisible = inheritVisible,
          nodeInfo = nodeInfo,
        }
        sceneNodes[#sceneNodes + 1] = rec
        return node
      end,
    },
    CameraService = {
      ViewportSize = { x = 1920, y = 1080 },
      LiveCamera = { ViewportSize = { x = 1920, y = 1080 } },
      WorldToScreenPoint = function()
        return { x = 960, y = 540, z = 10 }, true
      end,
    },
    StarterGui = { SetCoreGuiEnabled = function() end },
    UserInputService = {
      InputBegan = inputSignal,
      ConvertScreenToUIPosition = function(_, sp)
        return { x = sp.x, y = 1080 - sp.y }
      end,
    },
    RunService = {
      FrameUpdate = frameSignal,
      IsStudio = function()
        return false
      end,
    },
    SoundService = {
      PlayLocalSound = function() end,
    },
  }

  local env = {
    Enums = {
      CoreGuiType = { RollButton = 1, RushButton = 2, LiftButton = 3, BattleButton = 4 },
      KeyCode = { E = "E", G = "G", H = "H" },
      TextFontType = { YUANTI_BOLD = "YUANTI_BOLD", HKXZYT_W9_GB = "HKXZYT_W9_GB" },
      EUITextHorizontalAlignment = { Left = "Left", Center = "Center", Right = "Right" },
      EUITextVerticalAlignment = { Top = "Top", Center = "Center", Bottom = "Bottom" },
      EUIProgressDirection = { Normal = "Normal", Reverse = "Reverse" },
      DisplayDistanceType = { None = 0, Viewer = 1, Subject = 2 },
      HpBarShowMode = { None = 0, Persistent = 1, NotFull = 2 },
    },
    Vector2 = { New = function(x, y) return { x = x, y = y } end },
    Vector4 = { New = function(t, b, l, r) return { x = t, y = b, z = l, w = r } end },
    Vector3 = { New = function(x, y, z) return { x = x, y = y, z = z } end },
    CFrame = {
      New = function(...) return { args = { ... } } end,
      LookAlong = function(pos, dir) return { pos = pos, dir = dir } end,
    },
    Color = { New = function(r, g, b, a) return { r = r, g = g, b = b, a = a } end },
    Color3 = { FromRGB = function(r, g, b) return { r = r, g = g, b = b } end },
    RemoteEvent = {
      New = function(name)
        if name == Config.EVENTS.STATE then
          return { OnClientEvent = stateSignal }
        elseif name == Config.EVENTS.FX then
          return { OnClientEvent = fxSignal }
        end
        return { OnClientEvent = make_signal(), FireServer = function() end }
      end,
    },
    game = {
      GetService = function(_, name)
        return services[name]
      end,
    },
  }

  local function sync_char_from_host(uid, char, attrs)
    local src = host:get_character(uid)
    if not src then
      return
    end
    char.pos = { x = src.x or 0, y = src.y or 2, z = src.z or 0 }
    local healthVerKey = ATTRS.HEALTH_VER
    for k, v in pairs(src.attrs or {}) do
      if k ~= healthVerKey and k ~= ATTRS.HEALTH and k ~= ATTRS.MAX_HEALTH and attrs[k] ~= v then
        char:SetAttribute(k, v)
      end
    end
    local healthVer = src.attrs and src.attrs[healthVerKey]
    if healthVer ~= nil and attrs[healthVerKey] ~= healthVer then
      char:SetAttribute(ATTRS.HEALTH, src.attrs[ATTRS.HEALTH])
      char:SetAttribute(ATTRS.MAX_HEALTH, src.attrs[ATTRS.MAX_HEALTH])
      char:SetAttribute(healthVerKey, healthVer)
    end
    char.Controller.MaxHealth = (src.controller and src.controller.maxHealth) or char.Controller.MaxHealth
    -- 模拟真实引擎的 >=1 保底血量，血条不得读取这个值。
    local businessHealth = (src.controller and src.controller.health) or 0
    char.Controller.Health = char.nativeHealthOverride or math.max(1, businessHealth)
  end

  local function sync_all_chars()
    for uid, entry in pairs(entryByUid) do
      if entry.active then
        sync_char_from_host(uid, entry.char, entry.attrs)
      end
    end
  end

  local origBroadcastFx = host.ports.net.broadcast_fx
  local broadcastFxEnabled = true
  host.ports.net.broadcast_fx = function(events)
    origBroadcastFx(events)
    if broadcastFxEnabled then
      sync_all_chars()
      fxSignal:Fire(Protocol.build_fx_envelope(events))
    end
  end

  local origSendUi = host.ports.net.send_ui
  host.ports.net.send_ui = function(uid, payload)
    origSendUi(uid, payload)
    if payload and payload.kind == "hud_stats" and uid == (opts.localUserId or "p1") then
      stateSignal:Fire(payload)
    end
  end

  local client = nil
  local harness = {}

  function harness.join(uid, name)
    rt:on_player_join(uid, name or uid)
    local char, attrs = make_client_char(uid)
    local player = {
      UserId = uid,
      Name = name or uid,
      Character = char,
      PlayerGui = {
        ScreenGui = { ShowTips = function() end },
        EuiManager = {
          GetRootNode = function()
            return rootNode
          end,
          GetDeviceResolution = function()
            return { x = 1920, y = 1080 }
          end,
        },
      },
    }
    local entry = { char = char, attrs = attrs, player = player, active = true }
    entryByUid[uid] = entry
    activePlayers[#activePlayers + 1] = player
    if services.Players.LocalPlayer == nil then
      services.Players.LocalPlayer = player
    end
    sync_char_from_host(uid, char, attrs)
    return char, player
  end

  function harness.leave(uid)
    local entry = entryByUid[uid]
    rt:on_player_leave(uid)
    if entry then
      entry.active = false
      for i, p in ipairs(activePlayers) do
        if p == entry.player then
          table.remove(activePlayers, i)
          break
        end
      end
      playerRemovingSignal:Fire(entry.player)
    end
  end

  function harness.start()
    client = ClientInit.Init({ env = env, isStudio = false })
    frameSignal:Fire(DT)
    return client
  end

  function harness.frame(dt)
    sync_all_chars()
    frameSignal:Fire(dt or DT)
  end

  function harness.frame_after_sync(inject, dt)
    sync_all_chars()
    if inject then
      inject()
    end
    frameSignal:Fire(dt or DT)
  end

  function harness.tick(count, dt)
    host:tick_frames(rt, count or 1, dt or DT)
    sync_all_chars()
    frameSignal:Fire(dt or DT)
  end

  function harness.advance(seconds, dt)
    local step = dt or DT
    local frames = math.max(1, math.floor(seconds / step + 0.5))
    for _ = 1, frames do
      host:tick_frames(rt, 1, step)
      sync_all_chars()
      frameSignal:Fire(step)
    end
  end

  function harness.find_node(unit, childName)
    for i = #sceneNodes, 1, -1 do
      local rec = sceneNodes[i]
      if rec.unit == unit and not rec.node.destroyed and not rec.node.removed then
        if rec.node:FindFirstChild(childName, true) ~= nil then
          return rec
        end
      end
    end
    return nil
  end

  function harness.count_bars()
    local n = 0
    for _, rec in ipairs(sceneNodes) do
      if not rec.node.destroyed and not rec.node.removed and rec.node:FindFirstChild("DamagedBarFill", true) then
        n = n + 1
      end
    end
    return n
  end

  function harness.bar_ratio(rec)
    local fill = rec and rec.node:FindFirstChild("DamagedBarFill", true)
    return fill and (fill.Size.x / VisualAssets.DAMAGED_BAR.width) or nil
  end

  function harness.host()
    return host
  end

  function harness.get_char(uid)
    local entry = entryByUid[uid]
    return entry and entry.char or nil
  end

  function harness.rt()
    return rt
  end

  function harness.fx_signal()
    return fxSignal
  end

  harness.set_broadcast_enabled = function(enabled)
    broadcastFxEnabled = enabled
  end

  harness.close = function()
    ClientInit.Destroy()
    rt:on_close()
  end

  return harness
end

local function drive_one_hit(host, rt, attackerId, targetId)
  local before = rt:get_player_snapshot(targetId)
  assert(before and before.state == Config.PLAYER_STATE.ALIVE, "目标须存活")
  local startHp = before.health
  CombatTestHelpers.gm_apply_shield(rt, attackerId)
  local fightX, fightZ = 120.0, 120.0
  local guard = 0
  while guard < 200 do
    guard = guard + 1
    local attackerSnap = rt:get_player_snapshot(attackerId)
    local slot = CombatTestHelpers.find_alive_blade_slot(attackerSnap)
    if slot ~= nil then
      local now = host.ports.clock.now()
      local anchor = CombatTestHelpers.get_anchor(host, attackerId)
      local ang = Geometry.slot_angle(Geometry.base_angle(anchor, now + DT * 0.5), slot, attackerSnap.bladeCount)
      local dist = attackerSnap.stats.bodyRadius + attackerSnap.stats.bladeLength * 0.7
      CombatTestHelpers.park_other_players(host, rt, { [attackerId] = true, [targetId] = true })
      host:set_player_position(targetId, fightX, 2.0, fightZ)
      host:set_player_position(attackerId, fightX - dist * math.cos(ang), 2.0, fightZ - dist * math.sin(ang))
      host:tick_frames(rt, 1, DT)
      local after = rt:get_player_snapshot(targetId)
      if after and after.health < startHp then
        host:set_player_position(attackerId, -180.0, 2.0, -180.0)
        return after
      end
    else
      host:tick_frames(rt, 1, DT)
    end
  end
  error("未能驱动攻击者 " .. tostring(attackerId) .. " 命中目标 " .. tostring(targetId))
end

describe("Issue #239 对手受击血条与真实战斗生命", function()
  local harness = nil

  after_each(function()
    if harness then
      harness.close()
      harness = nil
    end
    ClientInit.Destroy()
  end)

  it("本人命中对手后，在唯一自定义名牌附近显示真实战斗生命比例并保持原生头顶关闭", function()
    harness = make_harness({ localUserId = "p1", startTime = 100.0 })
    local meChar = harness.join("p1", "追击者")
    local targetChar = harness.join("t1", "冰糖")
    CombatTestHelpers.wait_immunity_end(harness.host(), harness.rt(), { "p1", "t1" })
    harness.host():set_player_position("p1", 0.0, 2.0, 0.0)
    harness.host():set_player_position("t1", 5.0, 2.0, 0.0)

    harness.start()
    local hpBefore = harness.rt():get_player_snapshot("t1").health
    local targetSnap = drive_one_hit(harness.host(), harness.rt(), "p1", "t1")
    assert.is_true(targetSnap.health < hpBefore, "测试须产生真实生命伤害")
    harness.host():set_player_position("p1", 0.0, 2.0, 0.0)
    harness.host():set_player_position("t1", 5.0, 2.0, 0.0)
    harness.frame()

    assert.are.equal(0, meChar.Controller.DisplayDistanceType)
    assert.are.equal(0, targetChar.Controller.DisplayDistanceType)
    assert.are.equal(0, targetChar.Controller.HPBarShowMode)

    local nameplate = harness.find_node(targetChar, "RedNameBadgeText")
    assert.is_not_nil(nameplate, "对手仍保留唯一自定义名牌")
    assert.are.equal("冰糖", nameplate.node:FindFirstChild("RedNameBadgeText").Text)

    local bar = harness.find_node(targetChar, "DamagedBarFill")
    assert.is_not_nil(bar, "受击后名牌附近须出现血条")
    assert.is_true(bar.node.Visible)
    assert.is_near(
      VisualAssets.DAMAGED_BAR.offsetY,
      bar.node.Position.y,
      1e-6
    )
    assert.is_true(math.abs(bar.node.Position.y - nameplate.node.Position.y) < 1.5, "血条须贴近名牌")
    assert.are.equal(
      targetSnap.health / targetSnap.stats.maxHealth,
      harness.bar_ratio(bar),
      1e-6
    )
  end)

  it("七个受伤目标按本人击中优先、其余限15米且最多同时显示六条", function()
    harness = make_harness({ localUserId = "p1", startTime = 100.0, seed = 23902 })
    local host, rt = harness.host(), harness.rt()
    harness.join("p1", "本人")
    local attackerChar = harness.join("e_att", "其他攻击者")
    local uids = { "u1", "u2", "u3", "u4", "u5", "u6", "u7" }
    for _, uid in ipairs(uids) do
      harness.join(uid, "目标" .. uid)
    end
    local allIds = { "p1", "e_att" }
    for _, uid in ipairs(uids) do allIds[#allIds + 1] = uid end
    CombatTestHelpers.wait_immunity_end(host, rt, allIds)
    harness.start()

    -- 七个目标全部由他人 e_att 击伤，先测 15m 距离边界（只有 <=15m 的三人显示）。
    for _, uid in ipairs(uids) do
      drive_one_hit(host, rt, "e_att", uid)
    end
    local distByUid = { u1 = 8.0, u2 = 14.5, u3 = 15.0, u4 = 15.05, u5 = 16.0, u6 = 20.0, u7 = 25.0 }
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("e_att", -100.0, 2.0, -100.0)
    for _, uid in ipairs(uids) do
      host:set_player_position(uid, distByUid[uid], 2.0, 0.0)
    end
    harness.frame()

    assert.are.equal(3, harness.count_bars(), "仅 15m 内的 3 个非本人击中目标显示，15m 整含边界")
    for _, uid in ipairs({ "u1", "u2", "u3" }) do
      assert.is_not_nil(harness.find_node(harness.get_char(uid), "DamagedBarFill"), uid .. " 应显示")
    end
    for _, uid in ipairs({ "u4", "u5", "u6", "u7" }) do
      assert.is_nil(harness.find_node(harness.get_char(uid), "DamagedBarFill"), uid .. " 超 15m 不应显示")
    end
    assert.is_nil(harness.find_node(attackerChar, "DamagedBarFill"))

    -- 再由本人 p1 击中 u4..u7 四个超 15m 目标：本人击中优先且不受 15m 限制，总数封顶 6 条。
    for _, uid in ipairs({ "u4", "u5", "u6", "u7" }) do
      drive_one_hit(host, rt, "p1", uid)
    end
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("e_att", -100.0, 2.0, -100.0)
    for _, uid in ipairs(uids) do
      host:set_player_position(uid, distByUid[uid], 2.0, 0.0)
    end
    harness.frame()

    assert.are.equal(6, harness.count_bars(), "同时最多显示六条血条")
    for _, uid in ipairs({ "u4", "u5", "u6", "u7" }) do
      assert.is_not_nil(harness.find_node(harness.get_char(uid), "DamagedBarFill"), "本人击中的 " .. uid .. " 须优先显示")
    end
  end)

  it("末次受伤三秒后渐隐、再受伤刷新，并在可见期间立即同步治疗与生命上限变化", function()
    harness = make_harness({ localUserId = "p1", startTime = 200.0, seed = 23903 })
    local host, rt = harness.host(), harness.rt()
    harness.join("p1", "本人")
    harness.join("t1", "冰糖")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "t1" })
    harness.start()

    local tSnap = drive_one_hit(host, rt, "p1", "t1")
    local tChar = harness.get_char("t1")
    tChar.nativeHealthOverride = 10
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("t1", 12.0, 2.0, 0.0)
    harness.frame()

    local bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar)
    assert.are.equal(tSnap.health / tSnap.stats.maxHealth, harness.bar_ratio(bar), 1e-6)
    assert.is_near(1.0, bar.node:FindFirstChild("DamagedBarFill", true).Opacity, 1e-6)

    -- 保持 12m 间距纯推进时间，避免再次受击刷新计时。
    harness.advance(2.9)
    bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar, "末次受伤 3 秒内保持显示")
    assert.is_near(1.0, bar.node:FindFirstChild("DamagedBarFill", true).Opacity, 1e-6)

    harness.advance(0.2)
    bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar, "3 秒后进入渐隐而非立即消失")
    local fadeOpacity = bar.node:FindFirstChild("DamagedBarFill", true).Opacity
    assert.is_true(fadeOpacity < 1.0 and fadeOpacity > 0.0, "渐隐期 Opacity 应介于 0 与 1，实际 " .. tostring(fadeOpacity))

    -- 渐隐中再次受伤：恢复不透明并重置三秒计时。
    drive_one_hit(host, rt, "p1", "t1")
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("t1", 12.0, 2.0, 0.0)
    harness.frame()
    bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar)
    assert.is_near(1.0, bar.node:FindFirstChild("DamagedBarFill", true).Opacity, 1e-6)
    harness.advance(2.9)
    bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar)
    assert.is_near(1.0, bar.node:FindFirstChild("DamagedBarFill", true).Opacity, 1e-6)

    -- 可见期间治疗（恢复药回满）立即更新比例。
    CombatTestHelpers.gm_give_item(rt, "t1", Config.HELD_ITEM.POTION)
    rt:on_intent("t1", { kind = "UseHeldItem" })
    harness.tick(1)
    local healedSnap = rt:get_player_snapshot("t1")
    assert.are.equal(healedSnap.stats.maxHealth, healedSnap.health, "恢复药须回满生命")
    bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar)
    assert.is_near(1.0, harness.bar_ratio(bar), 1e-6)

    -- 可见期间生命上限变化立即同步分母：先打到 400/500，再升上限到 600 血量变 500。
    local hp500 = rt:get_player_snapshot("t1")
    assert.are.equal(500, hp500.stats.maxHealth)
    local targetHp = hp500.stats.maxHealth - 100
    CombatTestHelpers.damage_player_to(host, rt, "t1", targetHp)
    tChar.nativeHealthOverride = 10
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("t1", 12.0, 2.0, 0.0)
    harness.frame()
    bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar)
    assert.is_near(targetHp / hp500.stats.maxHealth, harness.bar_ratio(bar), 1e-6)

    CombatTestHelpers.gm_upgrade(rt, "t1", "hp", 1)
    harness.tick(1)
    local upSnap = rt:get_player_snapshot("t1")
    assert.is_true(upSnap.stats.maxHealth > hp500.stats.maxHealth)
    bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar)
    assert.is_near(upSnap.health / upSnap.stats.maxHealth, harness.bar_ratio(bar), 1e-6)

    -- 渐隐完成后彻底清理血条节点。
    harness.advance(5.0)
    assert.is_nil(harness.find_node(tChar, "DamagedBarFill"))
    assert.are.equal(0, harness.count_bars())
  end)

  it("目标阵亡与离场时在零渲染帧内立即销毁血条，即使引擎保底血量为 1", function()
    harness = make_harness({ localUserId = "p1", startTime = 300.0, seed = 23904 })
    local host, rt = harness.host(), harness.rt()
    harness.join("p1", "本人")
    local tChar = harness.join("t1", "目标一")
    local u2Char = harness.join("u2", "目标二")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "t1", "u2" })
    harness.start()

    drive_one_hit(host, rt, "p1", "t1")
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("t1", 6.0, 2.0, 0.0)
    harness.frame()
    local barRec = harness.find_node(tChar, "DamagedBarBg")
    assert.is_not_nil(barRec)
    local fillRaw = barRec.node:FindFirstChild("DamagedBarFill", true)
    assert.is_not_nil(fillRaw)

    -- 从击杀到血条销毁之间不手动驱动任何客户端渲染帧。
    CombatTestHelpers.gm_kill_self(rt, "t1")
    assert.are.equal(Config.PLAYER_STATE.DEAD, rt:get_player_snapshot("t1").state)
    assert.are.equal(1, tChar.Controller.Health, "引擎保底 Controller.Health 仍为 1")
    assert.is_true(barRec.node.Visible == false, "阵亡立即隐藏血条")
    assert.is_true(barRec.node.removed and barRec.node.destroyed, "阵亡立即按契约移除并销毁根节点")
    assert.is_true(fillRaw.removed and fillRaw.destroyed, "阵亡立即销毁子节点")
    assert.is_nil(harness.find_node(tChar, "DamagedBarFill"))
    assert.are.equal(0, harness.count_bars())

    -- 离场同样立即销毁。
    drive_one_hit(host, rt, "p1", "u2")
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("u2", 6.0, 2.0, 0.0)
    harness.frame()
    local bar2Rec = harness.find_node(u2Char, "DamagedBarBg")
    assert.is_not_nil(bar2Rec)
    harness.leave("u2")
    assert.is_true(bar2Rec.node.Visible == false)
    assert.is_true(bar2Rec.node.removed and bar2Rec.node.destroyed)
    assert.is_nil(harness.find_node(u2Char, "DamagedBarFill"))
    harness.close()
    harness = nil
  end)

  it("复活后重放上一命受击与生命更新不重显旧血条，当前命受击后旧重放也不覆盖比例", function()
    harness = make_harness({ localUserId = "p1", startTime = 400.0, seed = 23905 })
    local host, rt = harness.host(), harness.rt()
    harness.join("p1", "本人")
    local tChar = harness.join("t1", "目标一")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "t1" })
    harness.start()

    local life1Snap = drive_one_hit(host, rt, "p1", "t1")
    local life1 = life1Snap.lifeId
    local life1MaxHealth = life1Snap.stats.maxHealth
    local target20 = life1Snap.health - math.floor(life1Snap.health * 0.8 / 10) * 10
    life1Snap = CombatTestHelpers.damage_player_to(host, rt, "t1", target20)
    local life1Health = life1Snap.health
    local life1Ratio = life1Health / life1MaxHealth
    assert.is_near(0.2, life1Ratio, 0.02, "旧命生命比例须强制构造为约 20%")
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("t1", 6.0, 2.0, 0.0)
    harness.frame_after_sync(nil)
    local life1Bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(life1Bar)
    assert.are.equal(life1Ratio, harness.bar_ratio(life1Bar), 1e-6)
    local life1HealthVer = tChar:GetAttribute(ATTRS.HEALTH_VER)
    assert.is_not_nil(life1HealthVer, "服务端生命属性同步须携带 B_HealthVer 版本键")
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("t1", 6.0, 2.0, 0.0)
    harness.frame()
    assert.is_not_nil(harness.find_node(tChar, "DamagedBarFill"))

    local function life1_hit_envelopes()
      local events = {}
      for _, batch in ipairs(host:get_fx_batches()) do
        for _, ev in ipairs(batch) do
          if ev.type == "player_hit" and ev.victimId == "t1" and ev.lifeId == life1 then
            local copy = {}
            for k, v in pairs(ev) do copy[k] = v end
            events[#events + 1] = copy
          end
        end
      end
      assert.is_true(#events > 0, "须捕获到上一命 player_hit 广播")
      return Protocol.build_fx_envelope(events)
    end
    local oldHitEnvelope = life1_hit_envelopes()

    CombatTestHelpers.gm_kill_self(rt, "t1")
    host:set_player_position("p1", -180.0, 2.0, -180.0)
    local life2 = life1
    for _ = 1, 80 do
      harness.advance(0.2)
      local s = rt:get_player_snapshot("t1")
      if s and s.state == Config.PLAYER_STATE.ALIVE and (s.lifeId or 0) > life1 then
        life2 = s.lifeId
        break
      end
    end
    assert.is_true(life2 > life1, "目标须完成免费复活并进入新命")
    assert.are.equal(life2, tChar:GetAttribute(ATTRS.LIFE_ID))
    harness.frame()
    assert.are.equal(0, harness.count_bars(), "复活后旧血条不得残留")

    -- 新命先由他人（真实辅助攻击者）打到约 80%，显示当前命血条。
    local p2Start = rt:get_player_snapshot("t1")
    local target80 = p2Start.health - math.floor(p2Start.health * 0.2 / 10) * 10
    local life2Snap = CombatTestHelpers.damage_player_to(host, rt, "t1", target80)
    assert.are.equal(life2, life2Snap.lifeId)
    local ratio2 = life2Snap.health / life2Snap.stats.maxHealth
    assert.is_near(0.8, ratio2, 0.02, "新命生命比例须强制构造为约 80%，与旧命 20% 显著不同")
    assert.is_true(math.abs(ratio2 - life1Ratio) > 0.5, "两命生命比例必须显著不同")
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("t1", 8.0, 2.0, 0.0)
    harness.frame_after_sync(nil)
    local bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar)
    assert.are.equal(ratio2, harness.bar_ratio(bar), 1e-6)

    -- 重放上一命受击广播与旧命 20% 属性（含旧版本号），当前命 80% 比例不得改变。
    harness.fx_signal():Fire(oldHitEnvelope)
    harness.frame_after_sync(function()
      tChar:SetAttribute(ATTRS.HEALTH, life1Health)
      tChar:SetAttribute(ATTRS.MAX_HEALTH, life1MaxHealth)
      tChar:SetAttribute(ATTRS.HEALTH_VER, life1HealthVer)
      assert.are.equal(life1Health, tChar:GetAttribute(ATTRS.HEALTH))
    end)
    bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar)
    assert.are.equal(ratio2, harness.bar_ratio(bar), 1e-6, "当前命血条比例不得被旧命重放覆盖")
    harness.close()
    harness = nil
  end)

  it("新命他人命中先到时重建记录清掉旧 lastSelfHitAt，当前命上限无效仅隐藏并保留计时", function()
    local BladeRenderer = require("client.world_fx.blade_renderer")
    local nowClock = 100.0
    local attrs = {
      [ATTRS.STATE] = Config.PLAYER_STATE.ALIVE,
      [ATTRS.LIFE_ID] = 1,
      [ATTRS.HEALTH] = 400,
      [ATTRS.MAX_HEALTH] = 500,
    }
    local snap = { userId = "t1", x = 25.0, y = 2.0, z = 0.0, attrs = attrs }
    local syncCalls = {}
    local removeCount = 0
    local renderer = BladeRenderer.new({
      world = {
        get_local_user_id = function() return "p1" end,
        get_server_time = function() return nowClock end,
        get_local_position = function() return 0.0, 2.0, 0.0 end,
        get_player_render_inputs = function() return { snap } end,
        get_player_attrs = function(uid) return uid == "t1" and attrs or nil end,
      },
      visuals = {
        sync_damaged_bar = function(uid, ratio, opacity)
          syncCalls[#syncCalls + 1] = { uid = uid, ratio = ratio, opacity = opacity }
        end,
        remove_damaged_bar = function()
          removeCount = removeCount + 1
        end,
      },
    })

    renderer:on_combat_fx({ type = "player_hit", victimId = "t1", attackerId = "p1", lifeId = 1, damage = 10 }, 100.0, true, false, 0.033)
    attrs[ATTRS.LIFE_ID] = 2
    snap.x = 25.0
    nowClock = 100.5
    renderer:on_combat_fx({ type = "player_hit", victimId = "t1", attackerId = "u2", lifeId = 2, damage = 10 }, 100.5, true, false, 0.033)
    renderer:on_frame()
    assert.are.equal(0, #syncCalls, "新命他人命中不得继承旧命本人命中 lastSelfHitAt 远距离优先级")

    snap.x = 5.0
    nowClock = 100.6
    renderer:on_frame()
    assert.are.equal(1, #syncCalls, "进入 15m 内正常显示新命血条")
    assert.are.equal(0.8, syncCalls[1].ratio, 1e-6)

    attrs[ATTRS.MAX_HEALTH] = 0
    nowClock = 100.7
    renderer:on_frame()
    assert.is_true(removeCount >= 1, "当前命上限无效时应移除血条显示")

    attrs[ATTRS.MAX_HEALTH] = 500
    nowClock = 100.8
    renderer:on_frame()
    assert.are.equal(2, #syncCalls, "属性恢复后应基于原受击计时直接恢复血条而不需再次受击")
    assert.are.equal(0.8, syncCalls[2].ratio, 1e-6)
  end)

  it("血条显示期间保留对手显示名、连杀与红名表现", function()
    harness = make_harness({ localUserId = "p1", startTime = 500.0, seed = 23906 })
    local host, rt = harness.host(), harness.rt()
    harness.join("p1", "本人")
    local tChar = harness.join("t1", "冰糖")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "t1" })
    harness.start()

    local streakSnap = CombatTestHelpers.grant_kill_streak(host, rt, "t1", Config.RED_NAME_KILL_STREAK_THRESHOLD)
    assert.is_true((streakSnap.killStreak or 0) >= Config.RED_NAME_KILL_STREAK_THRESHOLD)

    drive_one_hit(host, rt, "p1", "t1")
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("t1", 6.0, 2.0, 0.0)
    harness.frame()

    assert.is_not_nil(harness.find_node(tChar, "DamagedBarFill"))
    local badge = harness.find_node(tChar, "RedNameBadgeText")
    assert.is_not_nil(badge)
    local label = badge.node:FindFirstChild("RedNameBadgeText", true)
    assert.are.equal(string.format("冰糖 [%d]", streakSnap.killStreak), label.Text)
    assert.are.equal(VisualAssets.RED_NAME_BADGE.fontSize, label.TextFontSize or label.FontSize or label.TextSize)
    assert.are.equal(0, tChar.Controller.DisplayDistanceType)
    assert.are.equal(0, tChar.Controller.HPBarShowMode)
    harness.close()
    harness = nil
  end)

  it("硬2 血条比例只读当前命 B_Health/B_MaxHealth，缺失时隐藏保留计时且不兜底旧值", function()
    harness = make_harness({ localUserId = "p1", startTime = 600.0, seed = 23920 })
    local host, rt = harness.host(), harness.rt()
    harness.join("p1", "本人")
    local tChar = harness.join("t1", "属性源")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "t1" })
    harness.start()
    drive_one_hit(host, rt, "p1", "t1")
    host:set_player_position("p1", 0.0, 2.0, 0.0)
    host:set_player_position("t1", 8.0, 2.0, 0.0)
    harness.frame()
    assert.are.equal(1, harness.count_bars())

    -- 当前命属性缺失/恢复作为新的原子批次（同时递增 B_HealthVer）下发；区别于无版本的旧命迟到注入。
    local nextBatchVer = tonumber(tChar:GetAttribute(ATTRS.HEALTH_VER)) or 0
    local function push_health_batch(hp, maxHp)
      nextBatchVer = nextBatchVer + 1
      tChar:SetAttribute(ATTRS.HEALTH, hp)
      tChar:SetAttribute(ATTRS.MAX_HEALTH, maxHp)
      tChar:SetAttribute(ATTRS.HEALTH_VER, nextBatchVer)
    end
    harness.frame_after_sync(function()
      push_health_batch(nil, nil)
    end)
    assert.are.equal(0, harness.count_bars(), "两项生命属性缺失时血条暂时隐藏")
    harness.advance(0.5)
    harness.frame_after_sync(function()
      push_health_batch(nil, nil)
    end)
    assert.are.equal(0, harness.count_bars(), "属性仍缺失时即使事件 hp/maxHp 仍在也不绘制")

    harness.frame_after_sync(function()
      push_health_batch(250, nil)
    end)
    assert.are.equal(0, harness.count_bars(), "仅生命存在、上限缺失时仍隐藏")

    harness.frame_after_sync(function()
      push_health_batch(250, 1000)
    end)
    local bar = harness.find_node(tChar, "DamagedBarFill")
    assert.is_not_nil(bar, "3 秒保持窗口内属性恢复后血条应重新显示")
    assert.are.equal(0.25, harness.bar_ratio(bar), 1e-6)
    harness.close()
    harness = nil
  end)

  it("L-1 本人击中优先仅在有效窗口内免 15 米，他人持续攻击刷新不延长本人优先", function()
    harness = make_harness({ localUserId = "p1", startTime = 700.0, seed = 23921 })
    local host, rt = harness.host(), harness.rt()
    harness.join("p1", "本人")
    harness.join("t1", "远目标")
    harness.join("p2", "第三者")
    CombatTestHelpers.wait_immunity_end(host, rt, { "p1", "t1", "p2" })
    harness.start()
    local function place_outside_near_range()
      host:set_player_position("p1", 0.0, 2.0, 0.0)
      host:set_player_position("t1", 25.0, 2.0, 0.0)
      harness.frame()
    end

    drive_one_hit(host, rt, "p1", "t1")
    place_outside_near_range()
    assert.are.equal(1, harness.count_bars(), "本人刚击中的目标不受 15 米限制")

    harness.advance(2.0)
    drive_one_hit(host, rt, "p2", "t1")
    place_outside_near_range()
    assert.are.equal(1, harness.count_bars(), "本人命中后 3.5 秒窗口内仍优先")

    harness.advance(1.6)
    harness.frame()
    assert.are.equal(0, harness.count_bars(), "本人窗口过期后即使他人刚刷新受击也应退出 15 米外血条")
    harness.close()
    harness = nil
  end)
end)
