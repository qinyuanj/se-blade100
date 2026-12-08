-- 内存假宿主：实现 Engine Host Seam 契约，供离线 Busted 端到端测试使用
local Config = require("common.kernel.api").Config

local FakeHost = {}
local atan2 = math.atan2 or math.atan

---创建确定性 LCG 伪随机数生成器（[0, 1)）
local function make_lcg(seed)
  local state = seed or 123456789
  return function()
    state = (1103515245 * state + 12345) % 2147483648
    return state / 2147483648
  end
end

---构建实现完整 Engine Host Seam 的内存假宿主实例
function FakeHost.new(opts)
  opts = opts or {}
  local clockNow = opts.start_time or 0.0
  local lcg = make_lcg(opts.seed or 42)
  local seq = opts.rand_seq
  local seqIdx = 0

  local characters = {}
  local botUnits = {}
  local moveCalls = {}
  local jumpCalls = {}
  local moveIntents = {}
  local destroyedHistory = {}
  local permStorage = opts.perm_storage or {}
  local permLoadCalls = {}
  local permSaveCalls = {}
  local loadPermHandler = opts.load_perm_handler
  local savePermHandler = opts.save_perm_handler
  local promptGoodsCalls = {}
  local boardWrites = {}
  local fxBatches = {}
  local uiMessages = {}
  local closeCallbacks = {}
  local iceBlocks = {}
  local soulOrbs = {}
  local worldDrops = {}
  local staticRaycast = opts.raycast_static
  local customSaveBoardScores = opts.save_board_scores
  local boardTops = opts.board_tops or { kill = {}, respawn = {} }
  local boardTopReads = 0

  local host = {}

  function host.now()
    return clockNow
  end

  function host.rand()
    if seq then
      seqIdx = seqIdx + 1
      if seq[seqIdx] ~= nil then
        return seq[seqIdx]
      end
    end
    return lcg()
  end

  function host.configure_character(userId)
    local char = characters[userId]
    if not char then
      char = {
        userId = userId,
        x = 0.0,
        y = 0.0,
        z = 0.0,
        yaw = 0.0,
        attrs = {},
        controller = {},
        visible = true,
        fresnel = { scale = 0, color = nil, intensity = 0 },
      }
      characters[userId] = char
    end
    char.controller.climbEnabled = false
    char.controller.liftedEnabled = false
    char.controller.states = {
      EggyLiftStart = false,
      Climbing = false,
      EggyRush = false,
      EggyRoll = true,
      Jumping = true,
    }
    if char.isBot or Config.is_bot_user_id(userId) then
      char.controller.inertiaEnabled = false
    end
    char.configured = true
  end

  function host.create_bot_unit(botUid, displayName, x, y, z, appearanceSpec)
    local char = characters[botUid]
    if not char then
      char = {
        userId = botUid,
        name = displayName or tostring(botUid),
        isBot = true,
        x = x or 0.0,
        y = y or Config.SPAWN_DEFAULT_Y,
        z = z or 0.0,
        yaw = 0.0,
        attrs = {},
        controller = {},
        visible = true,
        fresnel = { scale = 0, color = nil, intensity = 0 },
        appearanceSpec = appearanceSpec,
      }
      characters[botUid] = char
    else
      char.name = displayName or char.name
      char.isBot = true
      char.x = x or char.x or 0.0
      char.y = y or char.y or Config.SPAWN_DEFAULT_Y
      char.z = z or char.z or 0.0
      char.appearanceSpec = appearanceSpec
    end
    char.attrs[Config.ATTRS.IS_BOT] = true
    char.attrs[Config.ATTRS.DUMMY_ID] = botUid
    char.attrs[Config.ATTRS.UNIT_ID] = botUid
    botUnits[botUid] = char
    return char
  end

  function host.move_player(userId, dirX, dirZ)
    local dx = dirX or 0.0
    local dz = dirZ or 0.0
    moveCalls[#moveCalls + 1] = {
      userId = userId,
      dirX = dx,
      dirZ = dz,
      time = clockNow,
    }
    local lenSq = dx * dx + dz * dz
    if lenSq > 1e-12 then
      local len = math.sqrt(lenSq)
      local nx = dx / len
      local nz = dz / len
      moveIntents[userId] = { x = nx, z = nz }
      local char = characters[userId]
      if char then
        char.forwardX = nx
        char.forwardZ = nz
        char.yaw = atan2(nz, nx)
      end
    else
      moveIntents[userId] = { x = 0.0, z = 0.0 }
    end
  end

  function host.jump_player(userId)
    jumpCalls[#jumpCalls + 1] = {
      userId = userId,
      time = clockNow,
    }
  end

  function host.get_player_position(userId)
    local char = characters[userId]
    if not char then
      return nil
    end
    return char.x, char.y, char.z, char.yaw
  end

  function host.get_player_forward(userId)
    local char = characters[userId]
    if not char then
      return nil
    end
    if char.forwardX ~= nil and char.forwardZ ~= nil then
      return char.forwardX, char.forwardZ
    end
    local yaw = char.yaw or 0.0
    return math.cos(yaw), math.sin(yaw)
  end

  function host.teleport_player(userId, x, y, z)
    local char = characters[userId]
    if not char then
      char = {
        userId = userId,
        attrs = {},
        controller = {},
        visible = true,
        fresnel = { scale = 0, color = nil, intensity = 0 },
      }
      characters[userId] = char
    end
    char.x = x
    char.y = y
    char.z = z
  end

  function host.raycast_static(ox, oy, oz, dx, dy, dz)
    if staticRaycast then
      return staticRaycast(ox, oy, oz, dx, dy, dz)
    end
    return nil
  end

  function host.sync_player(userId, attrs, controllerProps)
    local char = characters[userId]
    if not char then
      return
    end
    if attrs then
      for k, v in pairs(attrs) do
        char.attrs[k] = v
      end
    end
    if controllerProps then
      if controllerProps.maxHealth ~= nil then
        char.controller.maxHealth = controllerProps.maxHealth
      end
      if controllerProps.health ~= nil then
        char.controller.health = controllerProps.health
      end
      if controllerProps.walkSpeed ~= nil then
        char.controller.walkSpeed = controllerProps.walkSpeed
      end
      if controllerProps.jumpingEnabled ~= nil then
        char.controller.states = char.controller.states or {}
        char.controller.states.Jumping = controllerProps.jumpingEnabled
        local rollEnabled = controllerProps.rollEnabled
        if rollEnabled == nil then
          rollEnabled = controllerProps.jumpingEnabled
        end
        char.controller.states.EggyRoll = rollEnabled
      elseif controllerProps.rollEnabled ~= nil then
        char.controller.states = char.controller.states or {}
        char.controller.states.EggyRoll = controllerProps.rollEnabled
      end
      if controllerProps.visible ~= nil then
        char.visible = controllerProps.visible
      end
      if controllerProps.fresnel ~= nil then
        char.fresnel = {
          mode = controllerProps.fresnel.mode,
          scale = controllerProps.fresnel.scale,
          color = controllerProps.fresnel.color,
          intensity = controllerProps.fresnel.intensity,
        }
      end
    end
  end

  function host.destroy_character(userId)
    if characters[userId] then
      characters[userId] = nil
    end
    botUnits[userId] = nil
    moveIntents[userId] = nil
    destroyedHistory[#destroyedHistory + 1] = {
      userId = userId,
      time = clockNow,
    }
  end

  function host.upsert_ice_block(id, kind, x, y, z, hp, maxHp, rewardKind, rewardId)
    iceBlocks[id] = {
      id = id,
      kind = kind,
      x = x,
      y = y,
      z = z,
      hp = hp,
      maxHp = maxHp,
      rewardKind = rewardKind,
      rewardId = rewardId,
    }
  end

  function host.remove_ice_block(id)
    iceBlocks[id] = nil
  end

  function host.upsert_world_drop(drop)
    if not drop then
      return
    end
    worldDrops[drop.id] = {
      id = drop.id,
      source = drop.source,
      rewardKind = drop.rewardKind,
      rewardId = drop.rewardId,
      rewardType = drop.rewardType,
      originX = drop.originX,
      originZ = drop.originZ,
      x = drop.x,
      y = drop.y,
      z = drop.z,
      spawnAt = drop.spawnAt,
      unlockAt = drop.unlockAt,
      expireAt = drop.expireAt,
      blinkAt = drop.blinkAt,
    }
    soulOrbs[drop.id] = worldDrops[drop.id]
  end

  function host.remove_world_drop(id)
    worldDrops[id] = nil
    soulOrbs[id] = nil
  end

  function host.upsert_soul_orb(id, x, y, z, extra)
    soulOrbs[id] = extra or { id = id, x = x, y = y, z = z }
    worldDrops[id] = soulOrbs[id]
  end

  function host.remove_soul_orb(id)
    soulOrbs[id] = nil
    worldDrops[id] = nil
  end

  function host.broadcast_fx(events)
    fxBatches[#fxBatches + 1] = events
  end

  function host.send_ui(userId, payload)
    if Config.is_virtual_user_id(userId) then
      return
    end
    uiMessages[#uiMessages + 1] = { target = userId, payload = payload }
  end

  function host.broadcast_ui(payload)
    uiMessages[#uiMessages + 1] = { target = "all", payload = payload }
  end

  function host.load_perm(userId)
    permLoadCalls[#permLoadCalls + 1] = userId
    if loadPermHandler then
      return loadPermHandler(userId)
    end
    return permStorage[userId], true
  end

  function host.save_perm(userId, data)
    permSaveCalls[#permSaveCalls + 1] = { userId = userId, data = data, time = clockNow }
    if savePermHandler then
      local ok, err = savePermHandler(userId, data)
      if not ok then
        return false, err or "save_failed"
      end
    end
    permStorage[userId] = data
    return true, nil
  end

  function host.save_board_scores(entries)
    boardWrites[#boardWrites + 1] = entries
    if customSaveBoardScores then
      return customSaveBoardScores(entries)
    end
    return true
  end

  function host.load_board_top(boardKind, limit)
    boardTopReads = boardTopReads + 1
    local src = boardTops[boardKind] or {}
    local maxRows = math.min(#src, limit or 10)
    local out = {}
    for i = 1, maxRows do
      out[i] = src[i]
    end
    return out
  end

  function host.bind_to_close(fn)
    closeCallbacks[#closeCallbacks + 1] = fn
  end

  function host.prompt_goods(userId, goodsId)
    if Config.is_virtual_user_id(userId) then
      return
    end
    promptGoodsCalls[#promptGoodsCalls + 1] = { userId = userId, goodsId = goodsId, time = clockNow }
  end

  ---离线物理积分：按 moveIntents 与 walkSpeed 积分位置，处理冰块圆形阻挡与 ±200m 空气墙钳制
  function host.step_physics(arg1, arg2, arg3)
    local stepDt = arg1
    local runtimeOrIce = arg2
    if arg1 == host then
      stepDt = arg2
      runtimeOrIce = arg3
    end
    if not stepDt or stepDt <= 0 then
      return
    end

    local blocks = iceBlocks
    if type(runtimeOrIce) == "table" then
      if type(runtimeOrIce.iceBlocks) == "table" then
        blocks = runtimeOrIce.iceBlocks
      else
        blocks = runtimeOrIce
      end
    end

    local uids = {}
    for uid, intent in pairs(moveIntents) do
      if intent and (intent.x ~= 0.0 or intent.z ~= 0.0) then
        uids[#uids + 1] = uid
      end
    end
    if #uids == 0 then
      return
    end
    if #uids > 1 then
      table.sort(uids, function(a, b)
        return tostring(a) < tostring(b)
      end)
    end

    local minIceDist = Config.BODY_RADIUS + Config.ICE_BLOCK_RADIUS
    local minIceDistSq = minIceDist * minIceDist
    local half = Config.ARENA_HALF_EXTENT

    for i = 1, #uids do
      local uid = uids[i]
      local char = characters[uid]
      local intent = moveIntents[uid]
      if char and char.visible ~= false and intent then
        local walkSpeed = (char.controller and char.controller.walkSpeed)
        if walkSpeed == nil then
          walkSpeed = Config.BASE_WALK_SPEED
        end
        if walkSpeed > 0 then
          local nx = (char.x or 0.0) + intent.x * walkSpeed * stepDt
          local nz = (char.z or 0.0) + intent.z * walkSpeed * stepDt

          if blocks then
            for _, ice in pairs(blocks) do
              if ice and (ice.hp == nil or ice.hp > 0) and ice.x ~= nil and ice.z ~= nil then
                local dx = nx - ice.x
                local dz = nz - ice.z
                local d2 = dx * dx + dz * dz
                if d2 < minIceDistSq then
                  if d2 > 1e-12 then
                    local d = math.sqrt(d2)
                    nx = ice.x + (dx / d) * minIceDist
                    nz = ice.z + (dz / d) * minIceDist
                  else
                    nx = ice.x + minIceDist
                  end
                end
              end
            end
          end

          if nx < -half then
            nx = -half
          elseif nx > half then
            nx = half
          end
          if nz < -half then
            nz = -half
          elseif nz > half then
            nz = half
          end
          char.x = nx
          char.z = nz
        end
      end
    end
  end

  -- 测试驱动辅助接口（控制时钟、读取内部同步结果）
  function host:advance(dt)
    clockNow = clockNow + dt
    return clockNow
  end

  function host:set_time(t)
    clockNow = t
  end

  function host:step(runtime, dt)
    clockNow = clockNow + dt
    runtime:on_step(dt)
  end

  function host:tick_frames(runtime, count, dt)
    local stepDt = dt or (1 / 30)
    local startT = clockNow
    for i = 1, count do
      clockNow = startT + i * stepDt
      runtime:on_step(stepDt)
    end
  end

  function host:trigger_close()
    for _, fn in ipairs(closeCallbacks) do
      fn()
    end
  end

  function host:get_character(userId)
    return characters[userId]
  end

  function host:get_destroyed_history()
    return destroyedHistory
  end

  function host:get_ice_blocks()
    return iceBlocks
  end

  function host:get_soul_orbs()
    return soulOrbs
  end

  function host:get_world_drops()
    return worldDrops
  end

  function host:get_fx_batches()
    return fxBatches
  end

  function host:get_ui_messages()
    return uiMessages
  end

  function host:set_player_position(userId, x, y, z)
    host.teleport_player(userId, x, y, z)
  end

  function host:set_player_forward(userId, fx, fz)
    local char = characters[userId]
    if not char then
      return
    end
    local lenSq = (fx or 0) * (fx or 0) + (fz or 0) * (fz or 0)
    if lenSq > 1e-12 then
      local len = math.sqrt(lenSq)
      char.forwardX = fx / len
      char.forwardZ = fz / len
    end
  end

  function host:set_player_yaw(userId, yaw)
    local char = characters[userId]
    if char then
      char.yaw = yaw
      char.forwardX = nil
      char.forwardZ = nil
    end
  end

  function host:set_raycast_static(fn)
    staticRaycast = fn
  end

  function host:set_rand_seq(newSeq)
    seq = newSeq
    seqIdx = 0
  end

  function host:get_board_writes()
    return boardWrites
  end

  function host:set_board_tops(tops)
    boardTops = tops or { kill = {}, respawn = {} }
  end

  function host:get_board_top_reads()
    return boardTopReads
  end

  function host:set_save_board_scores(fn)
    customSaveBoardScores = fn
  end

  function host:set_load_perm_handler(fn)
    loadPermHandler = fn
  end

  function host:set_save_perm_handler(fn)
    savePermHandler = fn
  end

  function host:get_perm_load_calls()
    return permLoadCalls
  end

  function host:get_perm_save_calls()
    return permSaveCalls
  end

  function host:get_prompt_goods_calls()
    return promptGoodsCalls
  end

  function host:get_bot_units()
    return botUnits
  end

  function host:get_move_calls()
    return moveCalls
  end

  function host:get_jump_calls()
    return jumpCalls
  end

  function host:get_move_intent(userId)
    return moveIntents[userId]
  end

  function host:clear_move_calls()
    moveCalls = {}
  end

  return host
end

return FakeHost
