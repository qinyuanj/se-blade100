local KernelApi = require("common.kernel.api")
local Config = KernelApi.Config
local SpatialTopology = KernelApi.SpatialTopology

local FakeHost = {}
local atan2 = math.atan2 or math.atan
local PHYS_GRAVITY = 28.0
local PHYS_JUMP_VY = 7.6
local PHYS_ROLL_DURATION = 0.48
local PHYS_ROLL_SPEED = 11.5
local ICE_GRID_SIZE = Config.GRID_SIZE
local ICE_GRID_MAX_IDX = ICE_GRID_SIZE - 1
local ICE_GRID_HALF = Config.ARENA_HALF_EXTENT
local ICE_GRID_INV_CELL = 1.0 / Config.GRID_CELL_SIZE
local floor = math.floor
local function cmp_uid(a, b)
  return tostring(a) < tostring(b)
end
-- 虚拟单位起跳触发翻越衔接的时间窗（覆盖距墙 0.95m 起跳飞抵墙面约 0.16s 加接管余量）与贴地高度容差
local BOT_CLIMB_JUMP_WINDOW_SEC = 0.50
local BOT_CLIMB_JUMP_BASE_TOL = 0.35

local function can_bot_lift_wall(isBotUnit, char, curY, segBaseY, clockNow)
  if not isBotUnit then
    return true
  end
  -- 已由本段 Jump() 离地进入空中翻越接管（落上 stepY 后 curY==segBaseY，对段 2 自动失效，仍须重新起跳）
  if curY > segBaseY + 0.05 then
    return true
  end
  return char._lastJumpAt ~= nil
    and (clockNow - char._lastJumpAt) <= BOT_CLIMB_JUMP_WINDOW_SEC
    and char._lastJumpY ~= nil
    and math.abs(char._lastJumpY - segBaseY) <= BOT_CLIMB_JUMP_BASE_TOL
end

local function make_lcg(seed)
  local state = seed or 123456789
  return function()
    state = (1103515245 * state + 12345) % 2147483648
    return state / 2147483648
  end
end

function FakeHost.new(opts)
  opts = opts or {}
  local clockNow = opts.start_time or 0.0
  local lcg = make_lcg(opts.seed or 42)
  local seq = opts.rand_seq
  local seqIdx = 0

  local characters = {}
  local botUnits = {}
  local dummyUnits = {}
  local moveCalls = {}
  local jumpCalls = {}
  local rollCalls = {}
  local setClimbCalls = {}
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
  local worldDrops = {}
  local staticRaycast = opts.raycast_static
  local customSaveBoardScores = opts.save_board_scores
  local boardTops = opts.board_tops or { kill = {}, respawn = {} }
  local boardTopReads = 0

  local clock = {}
  local world = {}
  local net = {}
  local storage = {}
  local platform = {}

  local ports = {
    clock = clock,
    world = world,
    net = net,
    storage = storage,
    platform = platform,
  }

  local ctrl = {
    ports = ports,
  }

  function clock.now()
    return clockNow
  end

  function clock.rand()
    if seq then
      seqIdx = seqIdx + 1
      if seq[seqIdx] ~= nil then
        return seq[seqIdx]
      end
    end
    return lcg()
  end

  local function apply_fake_climb_gate(char, enabled)
    char._cachedClimbEnabled = enabled
    char.controller.climbEnabled = enabled
    char.controller.states = char.controller.states or {}
    char.controller.states.Climbing = enabled
    char.controller.climbWriteCount = (char.controller.climbWriteCount or 0) + 1
  end

  function world.configure_character(userId)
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
    local isBot = (char.isBot == true) or Config.is_bot_user_id(userId)
    local isDummy = (char.isDummy == true) or Config.is_dummy_user_id(userId)
    local climbEnabled = not (isBot or isDummy)
    char.controller.climbSpeed = Config.CLIMB_SPEED
    char.controller.liftedEnabled = false
    char.controller.states = {
      EggyLiftStart = false,
      Climbing = climbEnabled,
      EggyRush = false,
      EggyRoll = true,
      Jumping = true,
    }
    apply_fake_climb_gate(char, climbEnabled)
    if isBot then
      char.controller.inertiaEnabled = false
    end
    char.vy = 0.0
    char._rollBoostUntil = 0.0
    char._lastJumpAt = nil
    char._lastJumpY = nil
    char.configured = true
  end

  function world.create_dummy_unit(dummyUid, displayName, x, y, z)
    local char = characters[dummyUid]
    if not char then
      char = {
        userId = dummyUid,
        name = displayName or tostring(dummyUid),
        isDummy = true,
        x = x or 0.0,
        y = y or Config.SPAWN_DEFAULT_Y,
        z = z or 0.0,
        yaw = 0.0,
        attrs = {},
        controller = {},
        visible = true,
        fresnel = { scale = 0, color = nil, intensity = 0 },
      }
      characters[dummyUid] = char
    else
      char.name = displayName or char.name
      char.isDummy = true
      char.x = x or char.x or 0.0
      char.y = y or char.y or Config.SPAWN_DEFAULT_Y
      char.z = z or char.z or 0.0
    end
    char.attrs[Config.ATTRS.IS_DUMMY] = true
    char.attrs[Config.ATTRS.DUMMY_ID] = dummyUid
    dummyUnits[dummyUid] = char
    return char
  end

  function world.create_bot_unit(botUid, displayName, x, y, z, appearanceSpec)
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

  function world.move_player(userId, dirX, dirZ)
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
        char._physicsActive = true
      end
    else
      moveIntents[userId] = { x = 0.0, z = 0.0 }
    end
  end

  function world.jump_player(userId)
    jumpCalls[#jumpCalls + 1] = {
      userId = userId,
      time = clockNow,
    }
    local char = characters[userId]
    if char and char.visible ~= false then
      local states = char.controller and char.controller.states
      if not states or states.Jumping ~= false then
        char._wantJump = true
        char._lastJumpAt = clockNow
        char._physicsActive = true
      end
    end
  end

  function world.set_climb_enabled(userId, enabled)
    local char = characters[userId]
    if not char or not char.controller then
      return false
    end
    local isDummy = (char.isDummy == true) or Config.is_dummy_user_id(userId)
    if isDummy then
      if char._cachedClimbEnabled ~= false then
        apply_fake_climb_gate(char, false)
      end
      return false
    end
    local isBot = (char.isBot == true) or Config.is_bot_user_id(userId)
    if not isBot then
      return char._cachedClimbEnabled ~= false
    end
    local wantEnabled = (enabled == true)
    local states = char.controller.states
    if wantEnabled and (
      char.visible == false
      or (states and (states.Jumping == false or states.EggyRoll == false))
    ) then
      wantEnabled = false
    end
    if char._cachedClimbEnabled == wantEnabled then
      return wantEnabled
    end
    apply_fake_climb_gate(char, wantEnabled)
    setClimbCalls[#setClimbCalls + 1] = {
      userId = userId,
      enabled = wantEnabled,
      time = clockNow,
    }
    return wantEnabled
  end

  function world.roll_player(userId)
    local char = characters[userId]
    if not char or char.visible == false then
      return false
    end
    if (char.isDummy == true) or Config.is_dummy_user_id(userId) then
      return false
    end
    local states = char.controller and char.controller.states
    if states and (states.EggyRoll == false or states.Jumping == false) then
      return false
    end
    rollCalls[#rollCalls + 1] = {
      userId = userId,
      time = clockNow,
    }
    char._wantRoll = true
    char._lastRollAt = clockNow
    char._physicsActive = true
    return true
  end

  function world.get_player_xyz(userId)
    local char = characters[userId]
    if not char then
      return nil
    end
    return char.x, char.y, char.z
  end

  function world.get_player_position(userId)
    local char = characters[userId]
    if not char then
      return nil
    end
    return char.x, char.y, char.z, char.yaw
  end

  function world.get_player_forward(userId)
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

  function world.teleport_player(userId, x, y, z)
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
    char.vy = 0.0
    char._rollRemain = 0.0
    char._wantJump = false
    char._wantRoll = false
    char._lastJumpAt = nil
    char._lastJumpY = nil
  end

  function world.raycast_static(ox, oy, oz, dx, dy, dz)
    if staticRaycast then
      return staticRaycast(ox, oy, oz, dx, dy, dz)
    end
    return nil
  end

  function world.sync_player(userId, attrs, controllerProps)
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
      local isVirtual = (char.isBot == true) or (char.isDummy == true) or Config.is_virtual_user_id(userId)
      if isVirtual and char._cachedClimbEnabled == true then
        local st = char.controller.states
        if char.visible == false or (st and (st.Jumping == false or st.EggyRoll == false)) then
          apply_fake_climb_gate(char, false)
        end
      end
      if controllerProps.scale ~= nil and char.scale ~= controllerProps.scale then
        char.scale = controllerProps.scale
        char.scaleWriteCount = (char.scaleWriteCount or 0) + 1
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

  function world.destroy_character(userId)
    local char = characters[userId]
    local climbBefore = char and char.controller and char.controller.climbEnabled or false
    if char then
      characters[userId] = nil
    end
    botUnits[userId] = nil
    dummyUnits[userId] = nil
    moveIntents[userId] = nil
    destroyedHistory[#destroyedHistory + 1] = {
      userId = userId,
      time = clockNow,
      climbEnabledBeforeDestroy = climbBefore,
    }
  end

  function world.upsert_ice_block(id, kind, x, y, z, hp, maxHp, rewardKind, rewardId)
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

  function world.remove_ice_block(id)
    iceBlocks[id] = nil
  end

  function world.upsert_world_drop(drop)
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
  end

  function world.remove_world_drop(id)
    worldDrops[id] = nil
  end

  function net.broadcast_fx(events)
    fxBatches[#fxBatches + 1] = events
  end

  function net.send_ui(userId, payload)
    if Config.is_virtual_user_id(userId) then
      return
    end
    uiMessages[#uiMessages + 1] = { target = userId, payload = payload }
  end

  function net.broadcast_ui(payload)
    uiMessages[#uiMessages + 1] = { target = "all", payload = payload }
  end

  function storage.load_perm(userId)
    permLoadCalls[#permLoadCalls + 1] = userId
    if loadPermHandler then
      return loadPermHandler(userId)
    end
    return permStorage[userId], true
  end

  function storage.save_perm(userId, data)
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

  function storage.save_board_scores(entries)
    boardWrites[#boardWrites + 1] = entries
    if customSaveBoardScores then
      return customSaveBoardScores(entries)
    end
    return true
  end

  function storage.load_board_top(boardKind, limit)
    boardTopReads = boardTopReads + 1
    local src = boardTops[boardKind] or {}
    local maxRows = math.min(#src, limit or 10)
    local out = {}
    for i = 1, maxRows do
      out[i] = src[i]
    end
    return out
  end

  function platform.bind_to_close(fn)
    closeCallbacks[#closeCallbacks + 1] = fn
  end

  function platform.prompt_goods(userId, goodsId)
    if Config.is_virtual_user_id(userId) then
      return
    end
    promptGoodsCalls[#promptGoodsCalls + 1] = { userId = userId, goodsId = goodsId, time = clockNow }
  end

  function ctrl:step_physics(stepDt, runtimeOrIce)
    if not stepDt or stepDt <= 0 then
      return
    end

    local blocks = iceBlocks
    local iceGrid = nil
    if type(runtimeOrIce) == "table" then
      if type(runtimeOrIce.arena) == "table" and type(runtimeOrIce.arena.get_ice_view) == "function" then
        blocks, iceGrid = runtimeOrIce.arena:get_ice_view()
      elseif type(runtimeOrIce.get_room_snapshot) == "function" then
        blocks = runtimeOrIce:get_room_snapshot().iceBlocks
      else
        blocks = runtimeOrIce
      end
    end

    local uidSet = {}
    local uids = {}
    for uid, intent in pairs(moveIntents) do
      if intent and (intent.x ~= 0.0 or intent.z ~= 0.0) then
        uidSet[uid] = true
        uids[#uids + 1] = uid
      end
    end
    for uid, char in pairs(characters) do
      if not uidSet[uid] and char and char.visible ~= false then
        local vy = char.vy or 0.0
        local rollRem = char._rollRemain or 0.0
        if char._wantJump or char._wantRoll or vy ~= 0.0 or rollRem > 0.0 then
          uidSet[uid] = true
          uids[#uids + 1] = uid
        elseif char._physicsActive then
          local curY = char.y or 0.0
          local supY = SpatialTopology.resolve_support_y(char.x or 0.0, curY, char.z or 0.0)
          if math.abs(curY - supY) > 1e-4 then
            uidSet[uid] = true
            uids[#uids + 1] = uid
          end
        end
      end
    end
    if #uids == 0 then
      return
    end
    if #uids > 1 then
      table.sort(uids, cmp_uid)
    end

    local minIceDist = Config.BODY_RADIUS + Config.ICE_BLOCK_RADIUS
    local minIceDistSq = minIceDist * minIceDist
    local half = Config.ARENA_HALF_EXTENT
    local climbPortals = SpatialTopology.CLIMB_PORTALS

    for i = 1, #uids do
      local uid = uids[i]
      local char = characters[uid]
      if char and char.visible ~= false then
        local intent = moveIntents[uid]
        local dirX = intent and intent.x or 0.0
        local dirZ = intent and intent.z or 0.0
        local oldX = char.x or 0.0
        local curY = char.y or 0.0
        local oldZ = char.z or 0.0
        local vy = char.vy or 0.0
        local rollRem = char._rollRemain or 0.0

        local states = char.controller and char.controller.states
        local canMove = not (states and states.Jumping == false)
        if not canMove then
          dirX = 0.0
          dirZ = 0.0
          char._wantJump = false
          char._wantRoll = false
          rollRem = 0.0
        end

        local curSupportY = SpatialTopology.resolve_support_y(oldX, curY, oldZ)
        local onGround = (curY <= curSupportY + 0.08) and (vy <= 0.0)

        if char._wantJump then
          char._wantJump = false
          if onGround then
            vy = PHYS_JUMP_VY
            onGround = false
            char._lastJumpY = curY
            char._lastJumpAt = clockNow
          end
        end

        if char._wantRoll then
          char._wantRoll = false
          if canMove then
            rollRem = PHYS_ROLL_DURATION
          end
        end

        local walkSpeed = (char.controller and char.controller.walkSpeed)
        if walkSpeed == nil then
          walkSpeed = Config.BASE_WALK_SPEED
        end
        local moveSpeed = walkSpeed
        local moveDirX = dirX
        local moveDirZ = dirZ
        if rollRem > 0.0 and canMove then
          if moveSpeed < PHYS_ROLL_SPEED then
            moveSpeed = PHYS_ROLL_SPEED
          end
          if moveDirX == 0.0 and moveDirZ == 0.0 then
            moveDirX = char.forwardX or math.cos(char.yaw or 0.0)
            moveDirZ = char.forwardZ or math.sin(char.yaw or 0.0)
          end
          rollRem = rollRem - stepDt
          if rollRem < 0.0 then
            rollRem = 0.0
          end
        end

        local nx = oldX
        local nz = oldZ
        if moveSpeed > 0.0 and (moveDirX ~= 0.0 or moveDirZ ~= 0.0) then
          nx = oldX + moveDirX * moveSpeed * stepDt
          nz = oldZ + moveDirZ * moveSpeed * stepDt
        end

        local isClimbingWall = false
        local isBotUnit = (char.isBot == true) or Config.is_bot_user_id(uid)
        local climbEnabled = (char.controller and char.controller.climbEnabled == true) and canMove
        local climbSpeed = (char.controller and char.controller.climbSpeed) or Config.CLIMB_SPEED
        for cIdx = 1, #climbPortals do
          local cp = climbPortals[cIdx]
          local lat = (cp.widthAxis == "x") and nx or nz
          if lat >= cp.minLateral and lat <= cp.maxLateral then
            local usableMin = cp.usableMinLateral or cp.minLateral
            local usableMax = cp.usableMaxLateral or cp.maxLateral
            local inUsableWidth = (lat >= usableMin and lat <= usableMax)
            local inward = (cp.widthAxis == "x") and cp.normalZ or cp.normalX
            local oldAlong = (cp.widthAxis == "x") and oldZ or oldX
            local newAlong = (cp.widthAxis == "x") and nz or nx
            local oldDepth = (oldAlong - cp.outerCoord) * inward
            local newDepth = (newAlong - cp.outerCoord) * inward
            local pushDot = moveDirX * cp.normalX + moveDirZ * cp.normalZ

            if curY >= (cp.baseY - 0.25) and curY < (cp.stepY - 1e-4)
              and oldDepth <= 0.08 and newDepth >= -0.05
            then
              if climbEnabled and inUsableWidth and pushDot > 0.2 then
                isClimbingWall = true
                vy = 0.0
                -- 真实 SE 引擎约束：服务端虚拟 EggyUnit 仅贴墙 Move 进入 Climbing 但零垂直抬升，
                -- 必须由本段 Jump() 触发起跳翻越才能越上 1.8m 墙体；真人玩家保持原生连续攀爬。
                local clampedAlong = cp.outerCoord - 0.01 * inward
                if can_bot_lift_wall(isBotUnit, char, curY, cp.baseY, clockNow) then
                  curY = math.min(cp.stepY, curY + climbSpeed * stepDt)
                  if curY >= cp.stepY - 1e-4 then
                    curY = cp.stepY
                    clampedAlong = cp.outerCoord + 0.08 * inward
                  end
                end
                if cp.widthAxis == "x" then
                  nz = clampedAlong
                else
                  nx = clampedAlong
                end
              elseif newDepth > -0.01 then
                local clampedAlong = cp.outerCoord - 0.01 * inward
                if cp.widthAxis == "x" then
                  nz = clampedAlong
                else
                  nx = clampedAlong
                end
              end
              break
            end

            if curY >= (cp.stepY - 0.25) and curY < (cp.topY - 1e-4)
              and oldDepth >= -0.05 and oldDepth <= (cp.stepDepth + 0.08)
              and newDepth >= (cp.stepDepth - 0.05)
            then
              if climbEnabled and pushDot > 0.2 then
                isClimbingWall = true
                vy = 0.0
                local clampedAlong = cp.wall2Coord - 0.01 * inward
                if can_bot_lift_wall(isBotUnit, char, curY, cp.stepY, clockNow) then
                  curY = math.min(cp.topY, curY + climbSpeed * stepDt)
                  if curY >= cp.topY - 1e-4 then
                    curY = cp.topY
                    clampedAlong = cp.wall2Coord + 0.12 * inward
                  end
                end
                if cp.widthAxis == "x" then
                  nz = clampedAlong
                else
                  nx = clampedAlong
                end
              elseif newDepth > (cp.stepDepth - 0.01) then
                local clampedAlong = cp.wall2Coord - 0.01 * inward
                if cp.widthAxis == "x" then
                  nz = clampedAlong
                else
                  nx = clampedAlong
                end
              end
              break
            end
          end
        end

        if blocks and (nx ~= oldX or nz ~= oldZ) then
          local maxHeightDiff = Config.MAX_HEIGHT_DIFF
          if iceGrid and iceGrid.cells and iceGrid.lens then
            local cells = iceGrid.cells
            local lens = iceGrid.lens
            local queryPad = minIceDist * 2.0
            local xMin = floor((nx - queryPad + ICE_GRID_HALF) * ICE_GRID_INV_CELL)
            local xMax = floor((nx + queryPad + ICE_GRID_HALF) * ICE_GRID_INV_CELL)
            local zMin = floor((nz - queryPad + ICE_GRID_HALF) * ICE_GRID_INV_CELL)
            local zMax = floor((nz + queryPad + ICE_GRID_HALF) * ICE_GRID_INV_CELL)
            if xMin < 0 then xMin = 0 elseif xMin > ICE_GRID_MAX_IDX then xMin = ICE_GRID_MAX_IDX end
            if xMax < 0 then xMax = 0 elseif xMax > ICE_GRID_MAX_IDX then xMax = ICE_GRID_MAX_IDX end
            if zMin < 0 then zMin = 0 elseif zMin > ICE_GRID_MAX_IDX then zMin = ICE_GRID_MAX_IDX end
            if zMax < 0 then zMax = 0 elseif zMax > ICE_GRID_MAX_IDX then zMax = ICE_GRID_MAX_IDX end
            for gx = xMin, xMax do
              local rowOff = gx * ICE_GRID_SIZE
              for gz = zMin, zMax do
                local key = rowOff + gz
                local len = lens[key]
                if len and len > 0 then
                  local bucket = cells[key]
                  for bi = 1, len do
                    local ice = bucket[bi]
                    if ice and (ice.hp == nil or ice.hp > 0) and ice.x ~= nil and ice.z ~= nil then
                      local iceY = ice.y or 0.0
                      if math.abs(curY - iceY) <= maxHeightDiff then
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
                end
              end
            end
          else
            for _, ice in pairs(blocks) do
              if ice and (ice.hp == nil or ice.hp > 0) and ice.x ~= nil and ice.z ~= nil then
                local iceY = ice.y or 0.0
                if math.abs(curY - iceY) <= maxHeightDiff then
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

        if not isClimbingWall then
          local snappedRamp = false
          if vy <= 0.0 then
            local rampY = SpatialTopology.sample_ramp_y(nx, curY, nz, 1.2)
            if rampY ~= nil and math.abs(curY - rampY) <= 0.95 then
              curY = rampY
              vy = 0.0
              snappedRamp = true
            end
          end

          if not snappedRamp then
            local supportY = SpatialTopology.resolve_support_y(nx, curY, nz)
            if vy > 0.0 or curY > supportY + 1e-4 then
              vy = vy - PHYS_GRAVITY * stepDt
              curY = curY + vy * stepDt
              local postSupportY = SpatialTopology.resolve_support_y(nx, curY, nz)
              if vy <= 0.0 and curY <= postSupportY then
                curY = postSupportY
                vy = 0.0
              end
            elseif supportY > curY then
              curY = supportY
              vy = 0.0
            end
          end
        end

        char.x = nx
        char.y = curY
        char.z = nz
        char.vy = vy
        char._rollRemain = rollRem
      end
    end
  end

  function ctrl:advance(dt)
    clockNow = clockNow + dt
    return clockNow
  end

  function ctrl:set_time(t)
    clockNow = t
  end

  function ctrl:step(runtime, dt)
    clockNow = clockNow + dt
    runtime:on_step(dt)
  end

  function ctrl:tick_frames(runtime, count, dt)
    local stepDt = dt or (1 / 30)
    local startT = clockNow
    for i = 1, count do
      clockNow = startT + i * stepDt
      runtime:on_step(stepDt)
    end
  end

  function ctrl:trigger_close()
    for _, fn in ipairs(closeCallbacks) do
      fn()
    end
  end

  function ctrl:get_character(userId)
    return characters[userId]
  end

  function ctrl:get_destroyed_history()
    return destroyedHistory
  end

  function ctrl:get_ice_blocks()
    return iceBlocks
  end

  function ctrl:get_world_drops()
    return worldDrops
  end

  function ctrl:get_fx_batches()
    return fxBatches
  end

  function ctrl:get_ui_messages()
    return uiMessages
  end

  function ctrl:set_player_position(userId, x, y, z)
    world.teleport_player(userId, x, y, z)
  end

  function ctrl:set_player_forward(userId, fx, fz)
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

  function ctrl:set_player_yaw(userId, yaw)
    local char = characters[userId]
    if char then
      char.yaw = yaw
      char.forwardX = nil
      char.forwardZ = nil
    end
  end

  function ctrl:set_raycast_static(fn)
    staticRaycast = fn
  end

  function ctrl:set_rand_seq(newSeq)
    seq = newSeq
    seqIdx = 0
  end

  function ctrl:get_board_writes()
    return boardWrites
  end

  function ctrl:set_board_tops(tops)
    boardTops = tops or { kill = {}, respawn = {} }
  end

  function ctrl:get_board_top_reads()
    return boardTopReads
  end

  function ctrl:set_save_board_scores(fn)
    customSaveBoardScores = fn
  end

  function ctrl:set_load_perm_handler(fn)
    loadPermHandler = fn
  end

  function ctrl:set_save_perm_handler(fn)
    savePermHandler = fn
  end

  function ctrl:get_perm_load_calls()
    return permLoadCalls
  end

  function ctrl:get_perm_save_calls()
    return permSaveCalls
  end

  function ctrl:get_prompt_goods_calls()
    return promptGoodsCalls
  end

  function ctrl:get_bot_units()
    return botUnits
  end

  function ctrl:get_move_calls()
    return moveCalls
  end

  function ctrl:get_jump_calls()
    return jumpCalls
  end

  function ctrl:get_roll_calls()
    return rollCalls
  end

  function ctrl:get_set_climb_calls()
    return setClimbCalls
  end

  function ctrl:get_move_intent(userId)
    return moveIntents[userId]
  end

  function ctrl:clear_move_calls()
    moveCalls = {}
  end

  return ctrl
end

return FakeHost
