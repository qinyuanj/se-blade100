-- SE 引擎服务端真实宿主适配器（实现 Engine Host Seam）
local Config = require("common.blade100.config")
local Protocol = require("common.blade100.protocol")
local Rng = require("server.blade100.domain.rng")
local Runtime = require("server.blade100.runtime")
local spoke = require("common.packages.spoke.api")

local SeHost = {}

local function player_session_key(userId)
  return type(userId) .. ":" .. tostring(userId)
end

local function connect_signal(s, signal, fn)
  if not signal or type(signal.Connect) ~= "function" then
    return nil
  end
  local conn = signal:Connect(fn)
  local disconnected = false
  s:on_cleanup(function()
    if not disconnected and conn ~= nil and type(conn.Disconnect) == "function" then
      disconnected = true
      conn:Disconnect()
    end
  end)
  return conn
end

local function get_env(env)
  if env then
    return env
  end
  return {
    game = game,
    Vector3 = Vector3,
    CFrame = CFrame,
    Color = Color,
    Color3 = Color3,
    Enums = Enums,
    RaycastParams = RaycastParams,
    RemoteEvent = RemoteEvent,
  }
end

local function log_diag(e, msg)
  if e and type(e.logger) == "function" then
    e.logger(msg)
  elseif print then
    print(msg)
  end
end

local function resolve_attr_rule_api(rawEnv, e)
  if rawEnv and rawEnv.attrRuleApi ~= nil then
    return rawEnv.attrRuleApi or nil
  end
  if rawEnv == nil then
    local ok, api = pcall(require, "server.packages.attr_rule.api")
    if ok and type(api) == "table" and api.Funcs and api.Enums then
      return api
    end
    log_diag(e, "[Blade100][attr_rule] load failed: " .. tostring(api))
  end
  return nil
end

local function resolve_official_ai_api(rawEnv, e)
  if rawEnv and rawEnv.officialAiApi ~= nil then
    return rawEnv.officialAiApi or nil
  end
  if rawEnv == nil then
    local ok, api = pcall(require, "server.packages.official_ai_feature.api")
    if ok and type(api) == "table" and api.Funcs then
      return api
    end
    log_diag(e, "[Blade100][official_ai_feature] load failed: " .. tostring(api))
  end
  return nil
end

local function find_character(Players, trackedPlayers, userId)
  local player = trackedPlayers[userId] or (Players and Players:GetPlayerByUserId(userId))
  if not player then
    return nil, nil
  end
  return player, player.Character
end

local function is_object_like(v)
  local t = type(v)
  return t == "table" or (t ~= "nil" and t ~= "boolean" and t ~= "number" and t ~= "string" and t ~= "function" and t ~= "thread")
end

local function extract_player_user_id(player)
  if player == nil then
    return nil
  end
  local pt = type(player)
  if pt == "number" or pt == "string" then
    return player
  end
  if is_object_like(player) then
    local ok, uid = pcall(function()
      return player.UserId
    end)
    if ok and uid ~= nil then
      return uid
    end
    local okLower, uidLower = pcall(function()
      return player.userId
    end)
    if okLower and uidLower ~= nil then
      return uidLower
    end
  end
  return nil
end

local function read_field_safe(obj, key)
  if not is_object_like(obj) then
    return nil
  end
  local ok, val = pcall(function()
    return obj[key]
  end)
  if ok then
    return val
  end
  return nil
end

local function pick_tx_id_from_obj(obj)
  if obj == nil then
    return nil
  end
  local ot = type(obj)
  if ot == "string" or ot == "number" then
    return tostring(obj)
  end
  if is_object_like(obj) then
    for _, field in ipairs({ "txId", "transactionId", "orderId", "TxId", "TransactionId", "OrderId" }) do
      local v = read_field_safe(obj, field)
      if v ~= nil and v ~= "" then
        return tostring(v)
      end
    end
  end
  return nil
end

local function extract_purchase_args(goodsArg, txArg)
  local goodsId = goodsArg
  local txId = pick_tx_id_from_obj(txArg)
  if is_object_like(goodsArg) then
    local resolvedId = read_field_safe(goodsArg, "goodsId") or read_field_safe(goodsArg, "id")
    if resolvedId ~= nil then
      goodsId = resolvedId
    end
    if not txId then
      txId = pick_tx_id_from_obj(goodsArg)
    end
  end
  return goodsId, txId
end

---创建实现 Engine Host Seam 契约的 SE 服务端适配器
function SeHost.create(rawEnv)
  local e = get_env(rawEnv)
  local g = e.game
  local World = g:GetService("World")
  local Players = g:GetService("Players")
  local PhysicsService = g:GetService("PhysicsService")

  local trackedPlayers = {}
  local trackedChars = {}
  local trackedIceUnits = {}
  local trackedSoulOrbs = {}
  local trackedWorldDrops = {}
  local charSyncCache = setmetatable({}, { __mode = "k" })
  local attrProjDiag = setmetatable({}, { __mode = "k" })
  local attrRuleApi = resolve_attr_rule_api(rawEnv, e)
  local officialAiApi = resolve_official_ai_api(rawEnv, e)
  local dummyContainer = nil
  local botContainer = nil
  local permStore = nil
  local orderedStores = {}
  local fxEvent = nil
  local uiEvent = nil

  local host = {
    _trackedPlayers = trackedPlayers,
    _trackedChars = trackedChars,
    _trackedIceUnits = trackedIceUnits,
    _trackedSoulOrbs = trackedSoulOrbs,
    _trackedWorldDrops = trackedWorldDrops,
  }

  local initSeed = tonumber(e.rngSeed)
  if not initSeed then
    local okTime, serverNow = pcall(function()
      return World and World.GetServerTime and World:GetServerTime() or nil
    end)
    if okTime and type(serverNow) == "number" then
      initSeed = math.floor(serverNow * 1000) + 1
    elseif os and os.time then
      initSeed = os.time()
    else
      initSeed = 1
    end
  end
  local hostRng = Rng.new(initSeed)

  function host.now()
    return World:GetServerTime()
  end

  function host.rand()
    return hostRng.nextFloat()
  end

  function host.configure_character(userId)
    local _, char = find_character(Players, trackedPlayers, userId)
    if not char then
      return
    end
    local ctrl = char.Controller
    if not ctrl then
      return
    end
    ctrl.ClimbEnabled = false
    ctrl.LiftedEnabled = false
    local tp = trackedPlayers[userId]
    if Config.is_bot_user_id(userId) or (type(tp) == "table" and tp.isBot == true) then
      pcall(function()
        ctrl.InertiaEnabled = false
      end)
    end
    local stateType = e.Enums and e.Enums.ControllerStateType
    if stateType and ctrl.SetStateEnabled then
      for _, stateName in ipairs(Config.DISABLED_CONTROLLER_STATES) do
        local st = stateType[stateName]
        if st ~= nil then
          ctrl:SetStateEnabled(st, false)
        end
      end
      if stateType.Jumping ~= nil then
        ctrl:SetStateEnabled(stateType.Jumping, true)
      end
      if stateType.EggyRoll ~= nil then
        ctrl:SetStateEnabled(stateType.EggyRoll, true)
      end
    end
    if officialAiApi and officialAiApi.Funcs and officialAiApi.Funcs.StopMove then
      officialAiApi.Funcs.StopMove(char, 0)
    end
  end

  local cachedUserdataGetPos = nil
  local userdataYawProbed = false
  local userdataGetYaw = nil

  local function resolve_char_fast(userId)
    local tp = trackedPlayers[userId]
    if tp then
      local c = tp.Character
      if c then
        return c
      end
    end
    if Players and Players.GetPlayerByUserId then
      local p = Players:GetPlayerByUserId(userId)
      if p then
        return p.Character
      end
    end
    return nil
  end

  function host.get_player_xyz(userId)
    local char = resolve_char_fast(userId)
    if not char then
      return nil
    end
    local pos
    if type(char) == "table" then
      pos = char:GetPosition()
    else
      if not cachedUserdataGetPos then
        cachedUserdataGetPos = char.GetPosition
      end
      pos = cachedUserdataGetPos(char)
    end
    return pos.x, pos.y, pos.z
  end

  function host.get_player_position(userId)
    local char = resolve_char_fast(userId)
    if not char then
      return nil
    end
    local pos, yaw
    if type(char) == "table" then
      pos = char:GetPosition()
      yaw = char.GetYaw and char:GetYaw() or 0.0
    else
      if not cachedUserdataGetPos then
        cachedUserdataGetPos = char.GetPosition
      end
      pos = cachedUserdataGetPos(char)
      if not userdataYawProbed then
        userdataYawProbed = true
        local okYaw, fn = pcall(function() return char.GetYaw end)
        if okYaw and type(fn) == "function" then
          userdataGetYaw = fn
        end
      end
      yaw = userdataGetYaw and userdataGetYaw(char) or 0.0
    end
    return pos.x, pos.y, pos.z, yaw
  end

  function host.get_player_forward(userId)
    local _, char = find_character(Players, trackedPlayers, userId)
    if not char then
      return nil
    end
    if char.GetPivot then
      local pivot = char:GetPivot()
      local look = pivot and pivot.LookVector
      if look and (look.x * look.x + look.z * look.z) > 1e-8 then
        local len = math.sqrt(look.x * look.x + look.z * look.z)
        return look.x / len, look.z / len
      end
    end
    if char.GetRotation then
      local rot = char:GetRotation()
      local fwd = rot and rot.GetForward and rot:GetForward()
      if fwd and (fwd.x * fwd.x + fwd.z * fwd.z) > 1e-8 then
        local len = math.sqrt(fwd.x * fwd.x + fwd.z * fwd.z)
        return fwd.x / len, fwd.z / len
      end
    end
    local yaw = char.GetYaw and char:GetYaw() or 0.0
    return math.cos(yaw), math.sin(yaw)
  end

  function host.teleport_player(userId, x, y, z)
    local _, char = find_character(Players, trackedPlayers, userId)
    if not char then
      return
    end
    char:SetPosition(e.Vector3.New(x, y, z))
  end

  function host.move_player(userId, dirX, dirZ)
    local char = resolve_char_fast(userId)
    if not char then
      return
    end
    local dx = dirX or 0.0
    local dz = dirZ or 0.0
    if dx == 0.0 and dz == 0.0 and officialAiApi and officialAiApi.Funcs and officialAiApi.Funcs.StopMove then
      officialAiApi.Funcs.StopMove(char, 0)
      return
    end
    local ctrl = char.Controller
    if ctrl and ctrl.Move then
      ctrl:Move(e.Vector3.New(dx, 0.0, dz), false)
    end
  end

  function host.jump_player(userId)
    local char = resolve_char_fast(userId)
    if not char then
      return
    end
    if officialAiApi and officialAiApi.Funcs and officialAiApi.Funcs.Jump then
      officialAiApi.Funcs.Jump(char)
      return
    end
    local ctrl = char.Controller
    if ctrl and ctrl.Jump then
      ctrl:Jump()
    end
  end

  function host.raycast_static(ox, oy, oz, dx, dy, dz)
    if not PhysicsService or not e.RaycastParams then
      return nil
    end
    local params = e.RaycastParams.New()
    if e.Enums and e.Enums.RaycastFilterType then
      params.FilterType = e.Enums.RaycastFilterType.Exclude
    end
    local excludes = {}
    local seen = {}
    for _, player in pairs(Players:GetPlayers()) do
      if player.Character and not seen[player.Character] then
        seen[player.Character] = true
        excludes[#excludes + 1] = player.Character
      end
    end
    for _, charUnit in pairs(trackedChars) do
      if charUnit and not seen[charUnit] then
        seen[charUnit] = true
        excludes[#excludes + 1] = charUnit
      end
    end
    for _, iceUnit in pairs(trackedIceUnits) do
      if iceUnit and not seen[iceUnit] then
        seen[iceUnit] = true
        excludes[#excludes + 1] = iceUnit
      end
    end
    params.FilterDescendantsInstances = excludes
    local res = PhysicsService:Raycast(
      e.Vector3.New(ox, oy, oz),
      e.Vector3.New(dx, dy, dz),
      params
    )
    if not res then
      return nil
    end
    return {
      hit = true,
      x = res.Position.x,
      y = res.Position.y,
      z = res.Position.z,
      distance = res.Distance,
    }
  end

  local function project_real_player_attr(userId, char, cache, cacheKey, attrKey, value)
    local baseType = attrRuleApi.Enums.AttrComponentType.Base
    local ok, err = attrRuleApi.Funcs.SetAttrComponent(char, attrKey, baseType, value)
    if ok then
      cache[cacheKey] = value
      local diag = attrProjDiag[char]
      if diag and diag[attrKey] ~= nil then
        diag[attrKey] = nil
      end
      return true
    end
    local errText = tostring(err or "unknown")
    local diag = attrProjDiag[char]
    if not diag then
      diag = {}
      attrProjDiag[char] = diag
    end
    if diag[attrKey] ~= errText then
      diag[attrKey] = errText
      log_diag(e, string.format(
        "[Blade100][attr_rule] SetAttrComponent failed: uid=%s attr=%s val=%s err=%s",
        tostring(userId), tostring(attrKey), tostring(value), errText
      ))
    end
    return false
  end

  function host.sync_player(userId, attrs, controllerProps)
    local _, char = find_character(Players, trackedPlayers, userId)
    if not char then
      return
    end
    local cache = charSyncCache[char]
    if not cache then
      cache = { attrs = {} }
      charSyncCache[char] = cache
    end
    if attrs and char.SetAttribute then
      local cachedAttrs = cache.attrs
      for k, v in pairs(attrs) do
        if cachedAttrs[k] ~= v then
          cachedAttrs[k] = v
          char:SetAttribute(k, v)
        end
      end
    end
    if controllerProps then
      local ctrl = char.Controller
      local useAttrRule = (attrRuleApi ~= nil) and (not Config.is_virtual_user_id(userId))
      if ctrl then
        if controllerProps.maxHealth ~= nil and cache.maxHealth ~= controllerProps.maxHealth then
          if useAttrRule then
            project_real_player_attr(userId, char, cache, "maxHealth", "MaxHealth", controllerProps.maxHealth)
          else
            cache.maxHealth = controllerProps.maxHealth
            ctrl.MaxHealth = controllerProps.maxHealth
          end
        end
        if controllerProps.health ~= nil and cache.health ~= controllerProps.health then
          if useAttrRule then
            project_real_player_attr(userId, char, cache, "health", "Health", controllerProps.health)
          else
            cache.health = controllerProps.health
            ctrl.Health = controllerProps.health
          end
        end
        if controllerProps.walkSpeed ~= nil and cache.walkSpeed ~= controllerProps.walkSpeed then
          if useAttrRule then
            project_real_player_attr(userId, char, cache, "walkSpeed", "WalkSpeed", controllerProps.walkSpeed)
          else
            cache.walkSpeed = controllerProps.walkSpeed
            ctrl.WalkSpeed = controllerProps.walkSpeed
          end
        end
        if controllerProps.jumpingEnabled ~= nil and cache.jumpingEnabled ~= controllerProps.jumpingEnabled and ctrl.SetStateEnabled and e.Enums then
          local jumping = e.Enums.ControllerStateType and e.Enums.ControllerStateType.Jumping
          if jumping ~= nil then
            cache.jumpingEnabled = controllerProps.jumpingEnabled
            ctrl:SetStateEnabled(jumping, controllerProps.jumpingEnabled)
          end
        end
        local rollEnabled = controllerProps.rollEnabled
        if rollEnabled == nil then
          rollEnabled = controllerProps.jumpingEnabled
        end
        if rollEnabled ~= nil and cache.rollEnabled ~= rollEnabled and ctrl.SetStateEnabled and e.Enums then
          local eggyRoll = e.Enums.ControllerStateType and e.Enums.ControllerStateType.EggyRoll
          if eggyRoll ~= nil then
            cache.rollEnabled = rollEnabled
            ctrl:SetStateEnabled(eggyRoll, rollEnabled)
          end
        end
      end
      if controllerProps.visible ~= nil and cache.visible ~= controllerProps.visible then
        local wasHidden = (cache.visible == false)
        cache.visible = controllerProps.visible
        char.Visible = controllerProps.visible
        if wasHidden and controllerProps.visible == true and officialAiApi and officialAiApi.Funcs and officialAiApi.Funcs.StopMove then
          officialAiApi.Funcs.StopMove(char, 0)
        end
      end
      if controllerProps.fresnel and char.EnableFresnelEffect then
        local f = controllerProps.fresnel
        local col = f.color or {}
        local rgb = (col.r or 255) * 65536 + (col.g or 255) * 256 + (col.b or 255)
        if cache.fresnelScale ~= f.scale or cache.fresnelRgb ~= rgb or cache.fresnelIntensity ~= f.intensity then
          cache.fresnelScale = f.scale
          cache.fresnelRgb = rgb
          cache.fresnelIntensity = f.intensity
          pcall(char.EnableFresnelEffect, char, f.scale, rgb, f.intensity)
        end
      end
    end
  end

  local function ensure_dummy_container()
    if not World then
      return nil
    end
    if World.FindFirstChild then
      local ok, found = pcall(World.FindFirstChild, World, Config.GM_DUMMY_CONTAINER_NAME)
      if ok and found then
        dummyContainer = found
        return found
      end
    elseif dummyContainer then
      return dummyContainer
    end
    if World.CreateUnit then
      local ok, created = pcall(World.CreateUnit, World, "Folder", {
        Name = Config.GM_DUMMY_CONTAINER_NAME,
      })
      if ok and created then
        dummyContainer = created
        return created
      end
    end
    return nil
  end

  function host.create_dummy_unit(dummyUid, name, x, y, z)
    if not World or not World.CreateUnit then
      return nil
    end
    local container = ensure_dummy_container()
    local props = {
      Name = "Dummy_" .. tostring(dummyUid),
      Position = e.Vector3.New(x, y, z),
      EnableController = true,
      EnableAppearance = true,
    }
    if container then
      props.Parent = container
    end
    local unit = World:CreateUnit("EggyUnit", props)
    if unit then
      if container then
        pcall(function()
          unit.Parent = container
        end)
      end
      if unit.SetAttribute then
        unit:SetAttribute(Config.ATTRS.IS_DUMMY, true)
        unit:SetAttribute(Config.ATTRS.DUMMY_ID, dummyUid)
      end
      local dummyLabel = name or tostring(dummyUid)
      trackedPlayers[dummyUid] = {
        UserId = dummyUid,
        Character = unit,
        isDummy = true,
        GetName = function()
          return dummyLabel
        end,
      }
      trackedChars[dummyUid] = unit
    end
    return unit
  end

  local function ensure_bot_container()
    if not World then
      return nil
    end
    if World.FindFirstChild then
      local ok, found = pcall(World.FindFirstChild, World, Config.BOT_CONTAINER_NAME)
      if ok and found then
        botContainer = found
        return found
      end
    elseif botContainer then
      return botContainer
    end
    if World.CreateUnit then
      local ok, created = pcall(World.CreateUnit, World, "Folder", {
        Name = Config.BOT_CONTAINER_NAME,
      })
      if ok and created then
        botContainer = created
        return created
      end
    end
    return nil
  end

  function host.create_bot_unit(botUid, displayName, x, y, z, appearanceSpec)
    if not World or not World.CreateUnit then
      return nil
    end
    local container = ensure_bot_container()
    local props = {
      Name = "Bot_" .. tostring(botUid),
      Position = e.Vector3.New(x, y, z),
      EnableController = true,
      EnableAppearance = true,
    }
    if container then
      props.Parent = container
    end
    if type(appearanceSpec) == "table" and appearanceSpec.skinId and appearanceSpec.skinId ~= "" then
      props.SkinId = appearanceSpec.skinId
    end
    local unit = World:CreateUnit("EggyUnit", props)
    if unit then
      if container then
        pcall(function()
          unit.Parent = container
        end)
      end
      if unit.SetAttribute then
        unit:SetAttribute(Config.ATTRS.IS_BOT, true)
        unit:SetAttribute(Config.ATTRS.DUMMY_ID, botUid)
        unit:SetAttribute(Config.ATTRS.UNIT_ID, botUid)
      end
      local botLabel = displayName or tostring(botUid)
      trackedPlayers[botUid] = {
        UserId = botUid,
        Character = unit,
        isBot = true,
        GetName = function()
          return botLabel
        end,
      }
      trackedChars[botUid] = unit
    end
    return unit
  end

  function host.destroy_character(userId)
    local player, char = find_character(Players, trackedPlayers, userId)
    local targetChar = char or trackedChars[userId]
    trackedChars[userId] = nil
    trackedPlayers[userId] = nil
    if targetChar and targetChar.Destroy then
      targetChar:Destroy()
    end
    if player then
      player.Character = nil
    end
  end

  local function apply_unit_colors(unit, visual)
    if e.Color3 then
      unit.ModelColor1 = e.Color3.FromRGB(visual.color.r, visual.color.g, visual.color.b)
      unit.ModelColor2 = e.Color3.FromRGB(visual.accentColor.r, visual.accentColor.g, visual.accentColor.b)
    end
    unit.ModelAlpha = visual.alpha
  end

  local function apply_ice_visual(unit, visual, hp, maxHp, rewardKind, rewardId)
    apply_unit_colors(unit, visual)
    if unit.SetAttribute then
      unit:SetAttribute("B_IceKind", visual.kind)
      unit:SetAttribute("B_IceHp", hp)
      unit:SetAttribute("B_IceMaxHp", maxHp)
      if rewardKind ~= nil then
        unit:SetAttribute(Config.ATTRS.ICE_REWARD_KIND, rewardKind)
      end
      if rewardId ~= nil then
        unit:SetAttribute(Config.ATTRS.ICE_REWARD_ID, rewardId)
      end
    end
  end

  function host.upsert_ice_block(id, kind, x, y, z, hp, maxHp, rewardKind, rewardId)
    if not World or not World.CreateUnit then
      return
    end
    local visual = Protocol.ice_visual_spec(kind, hp, maxHp, rewardKind, rewardId)
    local unit = trackedIceUnits[id]
    if not unit then
      local renderY = (y or 0.0) + (visual.offsetY or 0.0)
      local props = {
        Name = "IceBlock_" .. tostring(id),
        Position = e.Vector3.New(x, renderY, z),
        Scale = e.Vector3.New(visual.scale, visual.scale, visual.scale),
        CastShadow = visual.glow,
        -- 冰封需要实体碰撞阻挡角色：WorldUnit + 静态刚体，生成后永不移动
        CanCollide = true,
        CanQuery = true,
        Climbable = false,
        PhysicsActive = true,
      }
      if e.Enums and e.Enums.BodyType then
        props.BodyType = e.Enums.BodyType.Static
      end
      if visual.meshId and visual.meshId ~= "" then
        props.RenderMeshId = visual.meshId
      end
      if visual.skinId and visual.skinId ~= "" then
        props.SkinId = visual.skinId
      end
      unit = World:CreateUnit("WorldUnit", props)
      trackedIceUnits[id] = unit
      if visual.glow and Config.ICE_RARE_EFFECT_ID and Config.ICE_RARE_EFFECT_ID ~= "" then
        local effectY = renderY + (visual.effectOffsetY or 0.0)
        World:CreateUnit("EffectUnit", {
          EffectId = Config.ICE_RARE_EFFECT_ID,
          Parent = unit,
          Position = e.Vector3.New(x, effectY, z),
          Visible = true,
          ForceLoop = true,
          IsMute = true,
        })
      end
    end
    if unit then
      apply_ice_visual(unit, visual, hp, maxHp, rewardKind, rewardId)
    end
  end

  function host.remove_ice_block(id)
    local unit = trackedIceUnits[id]
    trackedIceUnits[id] = nil
    if unit and unit.Destroy then
      unit:Destroy()
    end
  end

  function host.upsert_soul_orb(id, x, y, z)
    if not World or not World.CreateUnit then
      return
    end
    local visual = Protocol.soul_orb_visual_spec()
    local renderY = (y or 0.0) + (visual.offsetY or 0.0)
    local unit = trackedSoulOrbs[id]
    if not unit then
      local props = {
        Name = "SoulOrb_" .. tostring(id),
        Position = e.Vector3.New(x, renderY, z),
        Scale = e.Vector3.New(visual.scale, visual.scale, visual.scale),
        CastShadow = visual.glow,
      }
      if visual.meshId and visual.meshId ~= "" then
        props.RenderMeshId = visual.meshId
      end
      if visual.skinId and visual.skinId ~= "" then
        props.SkinId = visual.skinId
      end
      unit = World:CreateUnit("RenderUnit", props)
      trackedSoulOrbs[id] = unit
    elseif unit.PivotTo and e.CFrame then
      unit:PivotTo(e.CFrame.New(x, renderY, z))
    end
    if unit then
      apply_unit_colors(unit, visual)
      if unit.SetAttribute then
        unit:SetAttribute("B_SoulOrb", true)
        unit:SetAttribute("B_SoulOrbId", id)
      end
    end
  end

  function host.remove_soul_orb(id)
    local unit = trackedSoulOrbs[id]
    trackedSoulOrbs[id] = nil
    if unit and unit.Destroy then
      unit:Destroy()
    end
  end

  function host.upsert_world_drop(drop)
    if not World or not World.CreateUnit or not drop then
      return
    end
    local id = drop.id
    local visual = Protocol.loot_drop_visual_spec(drop.rewardKind, drop.rewardId)
    local renderY = (drop.y or 0.0) + (visual.offsetY or 0.0)
    local unit = trackedWorldDrops[id]
    if not unit then
      local props = {
        Name = "LootDrop_" .. tostring(id),
        Position = e.Vector3.New(drop.x, renderY, drop.z),
        Scale = e.Vector3.New(visual.scale, visual.scale, visual.scale),
        CastShadow = visual.glow == true,
      }
      if visual.meshId and visual.meshId ~= "" then
        props.RenderMeshId = visual.meshId
      end
      if visual.skinId and visual.skinId ~= "" then
        props.SkinId = visual.skinId
      end
      unit = World:CreateUnit("RenderUnit", props)
      trackedWorldDrops[id] = unit
    elseif unit.PivotTo and e.CFrame then
      unit:PivotTo(e.CFrame.New(drop.x, renderY, drop.z))
    end
    if unit then
      apply_unit_colors(unit, visual)
      if unit.SetAttribute then
        local A = Config.ATTRS
        unit:SetAttribute(A.DROP_ID, id)
        unit:SetAttribute(A.DROP_KIND, drop.rewardKind)
        unit:SetAttribute(A.DROP_REWARD_ID, drop.rewardId)
        unit:SetAttribute(A.DROP_SOURCE, drop.source or "ice")
        unit:SetAttribute(A.DROP_UNLOCK_AT, drop.unlockAt or 0.0)
        unit:SetAttribute(A.DROP_EXPIRE_AT, drop.expireAt or 0.0)
        unit:SetAttribute(A.DROP_SPAWN_AT, drop.spawnAt or 0.0)
        unit:SetAttribute(A.DROP_ORIGIN_X, drop.originX or drop.x or 0.0)
        unit:SetAttribute(A.DROP_ORIGIN_Z, drop.originZ or drop.z or 0.0)
      end
    end
  end

  function host.remove_world_drop(id)
    local unit = trackedWorldDrops[id]
    trackedWorldDrops[id] = nil
    if unit and unit.Destroy then
      unit:Destroy()
    end
  end

  function host.broadcast_fx(events)
    if not fxEvent and e.RemoteEvent then
      fxEvent = e.RemoteEvent.New(Config.EVENTS.FX)
    end
    if fxEvent then
      fxEvent:FireAllClients({ events = events })
    end
  end

  function host.send_ui(userId, payload)
    if Config.is_virtual_user_id(userId) then
      return
    end
    local tp = trackedPlayers[userId]
    if type(tp) == "table" then
      if tp.isDummy == true or tp.isBot == true then
        return
      end
    elseif read_field_safe(tp, "isDummy") == true or read_field_safe(tp, "isBot") == true then
      return
    end
    if not uiEvent and e.RemoteEvent then
      uiEvent = e.RemoteEvent.New(Config.EVENTS.STATE)
    end
    local player = tp or Players:GetPlayerByUserId(userId)
    if uiEvent and player then
      uiEvent:FireClient(player, payload)
    end
  end

  function host.broadcast_ui(payload)
    if not uiEvent and e.RemoteEvent then
      uiEvent = e.RemoteEvent.New(Config.EVENTS.STATE)
    end
    if uiEvent then
      uiEvent:FireAllClients(payload)
    end
  end

  local function get_perm_store()
    local ds = g:GetService("DataStoreService")
    if not ds then
      return nil, false
    end
    if not permStore then
      local ok, store = pcall(function()
        return ds:GetDataStore("Blade100_Perm_v1")
      end)
      if not ok or not store then
        return nil, true
      end
      permStore = store
    end
    return permStore, true
  end

  function host.load_perm(userId)
    local store, hasService = get_perm_store()
    if not store then
      if hasService then
        return nil, false, "Blade100_Perm_v1 unavailable"
      end
      return nil, true
    end
    local ok, data = pcall(function()
      return store:GetAsync(tostring(userId))
    end)
    if ok then
      return data, true
    end
    return nil, false, data
  end

  function host.save_perm(userId, data)
    local store = get_perm_store()
    if not store then
      return false, "DataStoreService unavailable"
    end
    local ok, err = pcall(function()
      store:SetAsync(tostring(userId), data)
    end)
    return ok, err
  end

  local function get_ordered_store(boardKind)
    local storeName = (boardKind == "respawn") and Config.BOARD_STORE_NAMES.RESPAWN or Config.BOARD_STORE_NAMES.KILL
    if not orderedStores[storeName] then
      local ds = g:GetService("DataStoreService")
      if ds and ds.GetOrderedDataStore then
        orderedStores[storeName] = ds:GetOrderedDataStore(storeName)
      end
    end
    return orderedStores[storeName]
  end

  function host.save_board_scores(entries)
    if type(entries) ~= "table" or #entries == 0 then
      return true
    end
    local failed = {}
    for _, entry in ipairs(entries) do
      local delta = math.floor(entry.delta or 0)
      if delta > 0 then
        local store = get_ordered_store(entry.board)
        if store then
          local key = tostring(entry.userId)
          local ok, err = pcall(function()
            if store.IncrementAsync then
              return store:IncrementAsync(key, delta)
            elseif store.SetAsync then
              return store:SetAsync(key, math.floor(entry.total or delta))
            end
          end)
          if not ok then
            failed[#failed + 1] = {
              key = entry.key,
              userId = entry.userId,
              board = entry.board,
              delta = delta,
              err = err,
            }
          end
        end
      end
    end
    if #failed > 0 then
      return false, failed
    end
    return true
  end

  function host.load_board_top(boardKind, limit)
    local store = get_ordered_store(boardKind)
    if not store or not store.GetSortedAsync then
      return {}
    end
    local topN = limit or Config.LEADERBOARD_TOP_LIMIT
    local ok, pages = pcall(function()
      return store:GetSortedAsync(false, topN)
    end)
    if not ok or not pages or not pages.GetCurrentPage then
      return {}
    end
    local okPage, rows = pcall(function()
      return pages:GetCurrentPage()
    end)
    if not okPage or type(rows) ~= "table" then
      return {}
    end
    local out = {}
    for i, item in ipairs(rows) do
      out[i] = {
        rank = i,
        userId = item.Key,
        score = item.Value or 0,
      }
    end
    return out
  end

  function host.bind_to_close(fn)
    if g.BindToClose then
      g:BindToClose(fn)
    end
  end

  function host.prompt_goods(userId, goodsId)
    if Config.is_virtual_user_id(userId) then
      return
    end
    local tp = trackedPlayers[userId]
    if type(tp) == "table" then
      if tp.isDummy == true or tp.isBot == true then
        return
      end
    elseif read_field_safe(tp, "isDummy") == true or read_field_safe(tp, "isBot") == true then
      return
    end
    local cs = g:GetService("CommodityService")
    local player = tp or Players:GetPlayerByUserId(userId)
    if cs and player then
      if cs.ShowGoodsDetailPanel then
        local ok = pcall(cs.ShowGoodsDetailPanel, cs, player, goodsId)
        if ok then
          return
        end
      end
      if cs.ShowGoodsPurchasePanel then
        pcall(cs.ShowGoodsPurchasePanel, cs, player, goodsId, Config.RESPAWN_PAUSE_MAX_SECONDS or 15)
      end
    end
  end

  return host, e
end

---绑定全部 SE 服务端事件并启动 30Hz 权威主循环
function SeHost.start(rawEnv, opts)
  local host, e = SeHost.create(rawEnv)
  local aiEnabled
  if opts and opts.aiEnabled ~= nil then
    aiEnabled = opts.aiEnabled == true
  elseif rawEnv and rawEnv.aiEnabled ~= nil then
    aiEnabled = rawEnv.aiEnabled == true
  else
    -- 线上无参启动默认开启竞技场 AI 填房；单测注入 mock env 未显式开启时保持关闭以兼容既有契约
    aiEnabled = (rawEnv == nil)
  end
  local runtime = Runtime.new(host, {
    aiEnabled = aiEnabled,
    targetPopulation = (opts and opts.targetPopulation) or (rawEnv and rawEnv.targetPopulation),
    maxBots = (opts and opts.maxBots) or (rawEnv and rawEnv.maxBots),
    aiSeed = (opts and opts.aiSeed) or (rawEnv and rawEnv.aiSeed),
  })
  local g = e.game
  local Players = g:GetService("Players")
  local RunService = g:GetService("RunService")
  local isStudio = (RunService ~= nil and RunService.IsStudio ~= nil and RunService:IsStudio() == true)

  local sessionDock = nil
  local activeSessionPlayer = {}
  local stopped = false

  local function make_player_session_epoch(player, userId, key)
    return spoke.Effect.new("PlayerSession:" .. key, function(s)
      local name = player.GetName and player:GetName() or tostring(userId)
      local pendingDock = s:dock("PendingCharReady")
      local sessionAlive = true

      activeSessionPlayer[key] = player
      host._trackedPlayers[userId] = player

      local function on_char_ready(char)
        if not sessionAlive or char == nil then
          return
        end
        pendingDock:drop("poll")
        host._trackedChars[userId] = char
        if runtime:get_player(userId) then
          host.configure_character(userId)
        else
          runtime:on_player_join(userId, name)
        end
      end

      s:on_cleanup(function()
        sessionAlive = false
        local ownsSession = (activeSessionPlayer[key] == player)
        if ownsSession then
          activeSessionPlayer[key] = nil
          runtime:on_player_leave(userId)
        end
        if host._trackedPlayers[userId] == player then
          host._trackedPlayers[userId] = nil
          host._trackedChars[userId] = nil
        end
      end)

      connect_signal(s, player.CharacterAdded, on_char_ready)
      connect_signal(s, player.LoseClient, function()
        if not stopped and activeSessionPlayer[key] == player and sessionDock ~= nil then
          sessionDock:drop(key)
        end
      end)

      local existingChar = read_field_safe(player, "Character")
      if existingChar ~= nil then
        on_char_ready(existingChar)
      elseif not Config.is_dummy_user_id(userId) and read_field_safe(player, "isDummy") ~= true then
        if RunService and RunService.Heartbeat and type(RunService.Heartbeat.Connect) == "function" then
          pendingDock:call("poll", spoke.Effect.new("PendingCharPoll:" .. key, function(ps)
            connect_signal(ps, RunService.Heartbeat, function()
              local liveChar = read_field_safe(player, "Character")
              if host._trackedChars[userId] == nil and liveChar ~= nil then
                on_char_ready(liveChar)
              end
            end)
          end))
        end
      end
    end)
  end

  local function attach_player(player)
    if stopped or sessionDock == nil then
      return
    end
    local userId = extract_player_user_id(player)
    if not userId then
      return
    end
    local key = player_session_key(userId)
    -- 幂等守卫：Players:GetPlayers() 与 PlayerAdded 竞态对同一 player 对象重复触发时不得踢掉在线会话
    if activeSessionPlayer[key] == player then
      return
    end
    sessionDock:call(key, make_player_session_epoch(player, userId, key))
  end

  local function detach_player(player)
    if stopped or sessionDock == nil then
      return
    end
    local uid = extract_player_user_id(player)
    if not uid then
      return
    end
    local key = player_session_key(uid)
    local current = activeSessionPlayer[key]
    if current == nil then
      return
    end
    -- 仅当传入的是当前活跃 player 对象（或非对象直接传 uid）时才移除，防止快速重进时旧 PlayerRemoving 误踢新会话
    if is_object_like(player) and current ~= player then
      return
    end
    sessionDock:drop(key)
  end

  local treeServices = nil
  if opts and opts.logger then
    treeServices = { logger = opts.logger }
  end

  local hostTree = spoke.SpokeTree.spawn("SeHostTree", spoke.Effect.new("SeHostRoot", function(s)
    sessionDock = s:dock("PlayerSessions")

    if Players then
      if Players.GetPlayers then
        for _, player in pairs(Players:GetPlayers()) do
          attach_player(player)
        end
      end
      connect_signal(s, Players.PlayerAdded, attach_player)
      connect_signal(s, Players.PlayerRemoving, detach_player)
    end

    if RunService then
      connect_signal(s, RunService.Heartbeat, function(dt)
        runtime:on_step(dt)
      end)
    end

    if e.RemoteEvent then
      local intentEvent = e.RemoteEvent.New(Config.EVENTS.INTENT)
      if intentEvent and intentEvent.OnServerEvent then
        connect_signal(s, intentEvent.OnServerEvent, function(player, payload)
          local uid = extract_player_user_id(player)
          if uid then
            runtime:on_intent(uid, payload)
          end
        end)
      end

      if isStudio then
        local gmEvent = e.RemoteEvent.New(Config.EVENTS.GM)
        if gmEvent and gmEvent.OnServerEvent then
          connect_signal(s, gmEvent.OnServerEvent, function(player, payload)
            local uid = extract_player_user_id(player)
            if uid then
              runtime:on_gm_command(uid, payload, isStudio)
            end
          end)
        end
      end
    end

    local CommodityService = g:GetService("CommodityService")
    if CommodityService and CommodityService.GoodsPurchaseCompleted then
      -- SE 引擎标准签名为 (goodsId, goodsNum, player)，Player 为 userdata；支持透传可选第 4 参数或商品对象内交易流水号
      connect_signal(s, CommodityService.GoodsPurchaseCompleted, function(goodsId, goodsNum, player, txInfo)
        local uid = extract_player_user_id(player)
        local resolvedGoodsId, txId = extract_purchase_args(goodsId, txInfo)
        if uid and resolvedGoodsId then
          runtime:on_purchase_completed(uid, resolvedGoodsId, goodsNum, txId)
        end
      end)
    end
  end), treeServices)

  local function stop()
    if stopped then
      return
    end
    stopped = true
    hostTree:dispose()
    sessionDock = nil
  end

  host.bind_to_close(function()
    runtime:on_close()
  end)

  return {
    host = host,
    runtime = runtime,
    tree = hostTree,
    stop = stop,
  }
end

return SeHost
