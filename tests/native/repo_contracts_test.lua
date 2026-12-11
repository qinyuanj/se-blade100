local lfs = require("lfs")
local json = require("dkjson")
local Config = require("common.kernel.api").Config
local VisualAssets = require("client.ui_kit.api").VisualAssets
local UiStyle = require("client.ui_kit.api").UiStyle

local function read_text(path)
  local f, err = io.open(path, "rb")
  assert(f, "无法读取文件 " .. path .. ": " .. tostring(err))
  local content = f:read("*a")
  f:close()
  return content
end

local function list_lua_files(dir)
  local files = {}
  for entry in lfs.dir(dir) do
    if entry ~= "." and entry ~= ".." and entry:match("%.lua$") then
      local full = dir .. "/" .. entry
      local attr = lfs.attributes(full)
      if attr and attr.mode == "file" then
        files[#files + 1] = full
      end
    end
  end
  table.sort(files)
  return files
end

local function strip_comments_and_strings(src)
  local out = {}
  local i, n = 1, #src
  while i <= n do
    local c = src:sub(i, i)
    local two = src:sub(i, i + 1)
    if two == "--" then
      local eq = src:match("^%-%-%[(=*)%[", i)
      if eq then
        local close = "]" .. eq .. "]"
        local _, e = src:find(close, i + 4 + #eq, true)
        if e then
          local chunk = src:sub(i, e)
          out[#out + 1] = chunk:gsub("[^\n]", " ")
          i = e + 1
        else
          break
        end
      else
        local nl = src:find("\n", i, true)
        if nl then
          out[#out + 1] = "\n"
          i = nl + 1
        else
          break
        end
      end
    elseif c == '"' or c == "'" then
      local q = c
      i = i + 1
      while i <= n do
        local ch = src:sub(i, i)
        if ch == "\\" then
          i = i + 2
        elseif ch == q then
          i = i + 1
          break
        else
          if ch == "\n" then out[#out + 1] = "\n" end
          i = i + 1
        end
      end
      out[#out + 1] = " "
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
  return table.concat(out)
end

local function extract_string_literals(src)
  local literals = {}
  local i, n = 1, #src
  while i <= n do
    local c = src:sub(i, i)
    local two = src:sub(i, i + 1)
    if two == "--" then
      local eq = src:match("^%-%-%[(=*)%[", i)
      if eq then
        local close = "]" .. eq .. "]"
        local _, e = src:find(close, i + 4 + #eq, true)
        i = e and (e + 1) or (n + 1)
      else
        local nl = src:find("\n", i, true)
        i = nl and (nl + 1) or (n + 1)
      end
    elseif c == '"' or c == "'" then
      local q = c
      local startPos = i + 1
      i = i + 1
      while i <= n do
        local ch = src:sub(i, i)
        if ch == "\\" then
          i = i + 2
        elseif ch == q then
          literals[#literals + 1] = src:sub(startPos, i - 1)
          i = i + 1
          break
        else
          i = i + 1
        end
      end
    elseif c == "[" then
      local eq = src:match("^%[(=*)%[", i)
      if eq then
        local startPos = i + 2 + #eq
        local close = "]" .. eq .. "]"
        local s, e = src:find(close, startPos, true)
        if e then
          literals[#literals + 1] = src:sub(startPos, s - 1)
          i = e + 1
        else
          i = n + 1
        end
      else
        i = i + 1
      end
    else
      i = i + 1
    end
  end
  return literals
end

local function list_lua_files_recursive(root, out)
  out = out or {}
  local attr = lfs.attributes(root)
  if not attr or attr.mode ~= "directory" then
    return out
  end
  for entry in lfs.dir(root) do
    if entry ~= "." and entry ~= ".." then
      local full = root .. "/" .. entry
      local eattr = lfs.attributes(full)
      if eattr and eattr.mode == "directory" then
        list_lua_files_recursive(full, out)
      elseif eattr and eattr.mode == "file" and entry:match("%.lua$") then
        out[#out + 1] = full
      end
    end
  end
  table.sort(out)
  return out
end

local function strip_comments_only(src)
  local out = {}
  local i, n = 1, #src
  while i <= n do
    local two = src:sub(i, i + 1)
    if two == "--" then
      local eq = src:match("^%-%-%[(=*)%[", i)
      if eq then
        local close = "]" .. eq .. "]"
        local _, e = src:find(close, i + 4 + #eq, true)
        if e then
          out[#out + 1] = src:sub(i, e):gsub("[^\n]", " ")
          i = e + 1
        else
          break
        end
      else
        local nl = src:find("\n", i, true)
        if nl then
          out[#out + 1] = "\n"
          i = nl + 1
        else
          break
        end
      end
    else
      out[#out + 1] = src:sub(i, i)
      i = i + 1
    end
  end
  return table.concat(out)
end

describe("repo mechanical contracts", function()
  local moduleDirs = {
    "common/kernel",
    "common/protocol",
    "server/core",
    "server/combat_arena",
    "server/ai_bots",
    "server/shop_rank",
    "server/devtools/gm",
    "server/app",
    "client/ui_kit",
    "client/world_fx",
    "client/hud",
    "client/menus",
    "client/devtools/gm",
    "client/app",
  }
  local bladeDirs = moduleDirs

  it("确定性契约：blade100 三端源码禁止调用 math.random / math.randomseed", function()
    local violations = {}
    for _, dir in ipairs(bladeDirs) do
      for _, path in ipairs(list_lua_files(dir)) do
        local code = strip_comments_and_strings(read_text(path))
        if code:find("math%s*%.%s*random") then
          violations[#violations + 1] = path
        end
      end
    end
    assert.are.same({}, violations)
  end)

  it("分层边界：common 仅保留双端共享模块，common 与服务端非宿主模块零引擎依赖且禁止跨端反向 require", function()
    local expectedKernelFiles = {
      "common/kernel/api.lua",
      "common/kernel/config.lua",
      "common/kernel/geometry.lua",
      "common/kernel/spatial_topology.lua",
      "common/kernel/stats.lua",
    }
    local expectedProtocolFiles = {
      "common/protocol/api.lua",
      "common/protocol/gm_protocol.lua",
      "common/protocol/protocol.lua",
    }
    assert.are.same(expectedKernelFiles, list_lua_files("common/kernel"))
    assert.are.same(expectedProtocolFiles, list_lua_files("common/protocol"))

    local engineGlobals = {
      "World", "Game", "game", "RunService", "Players", "PhysicsService",
      "DataStoreService", "CommodityService", "EggyUI", "Vector3", "CFrame",
      "Color3", "Enums", "RemoteEvent", "RaycastParams",
    }
    local violations = {}

    local function check_no_engine_globals(path, code)
      for _, g in ipairs(engineGlobals) do
        for pre in code:gmatch("([^%w_%.])" .. g .. "[^%w_]") do
          if pre ~= ":" then
            violations[#violations + 1] = path .. ": forbidden engine global " .. g
            break
          end
        end
      end
    end

    for _, dir in ipairs({ "common/kernel", "common/protocol" }) do
      for _, path in ipairs(list_lua_files(dir)) do
        local raw = read_text(path)
        local noComments = strip_comments_only(raw)
        local code = strip_comments_and_strings(raw)
        for mod in noComments:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
          if mod:match("^server%.") or mod:match("^client%.") or mod:match("^tools%.") or mod:match("packages%.") then
            violations[#violations + 1] = path .. ": forbidden require " .. mod
          end
        end
        check_no_engine_globals(path, code)
      end
    end

    local pureServerDirs = {
      "server/core",
      "server/combat_arena",
      "server/ai_bots",
      "server/shop_rank",
      "server/devtools/gm",
    }
    for _, dir in ipairs(pureServerDirs) do
      local files = list_lua_files(dir)
      assert.is_true(#files > 0, dir .. " 不得为空")
      for _, path in ipairs(files) do
        local raw = read_text(path)
        local noComments = strip_comments_only(raw)
        local code = strip_comments_and_strings(raw)
        for mod in noComments:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
          if mod:match("^client%.") or mod:match("^tools%.") or mod:match("packages%.") or mod:match("^server%.app%.") then
            violations[#violations + 1] = path .. ": pure server module forbidden require " .. mod
          end
        end
        check_no_engine_globals(path, code)
      end
    end
    for _, path in ipairs(list_lua_files("server/app")) do
      if path ~= "server/app/se_host.lua" then
        check_no_engine_globals(path, strip_comments_and_strings(read_text(path)))
      end
    end

    local pureClientFiles = {
      "client/world_fx/fx_player.lua",
      "client/world_fx/blade_renderer.lua",
      "client/world_fx/leader_tracker.lua",
    }
    for _, path in ipairs(list_lua_files("client/hud")) do
      if path ~= "client/hud/ui_hud_view.lua" then
        pureClientFiles[#pureClientFiles + 1] = path
      end
    end
    for _, path in ipairs(pureClientFiles) do
      local code = strip_comments_and_strings(read_text(path))
      check_no_engine_globals(path, code)
      if code:match("[^%w_%.]_G[^%w_]") or code:match("^_G[^%w_]") then
        violations[#violations + 1] = path .. ": forbidden global _G"
      end
    end

    for _, dir in ipairs({ "client/ui_kit", "client/world_fx", "client/hud", "client/menus", "client/devtools/gm", "client/app" }) do
      for _, path in ipairs(list_lua_files(dir)) do
        local noComments = strip_comments_only(read_text(path))
        for mod in noComments:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
          if mod:match("^server%.") or mod:match("^tools%.") then
            violations[#violations + 1] = path .. ": client must not require " .. mod
          end
        end
      end
    end

    for _, dir in ipairs({ "server/core", "server/combat_arena", "server/ai_bots", "server/shop_rank", "server/devtools/gm", "server/app" }) do
      for _, path in ipairs(list_lua_files(dir)) do
        local noComments = strip_comments_only(read_text(path))
        for mod in noComments:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
          if mod:match("^client%.") or mod:match("^tools%.") then
            violations[#violations + 1] = path .. ": server must not require " .. mod
          end
        end
      end
    end

    assert.are.same({}, violations)
  end)

  it("SE 引擎渲染与资产契约：SkinId 必绑、URI 类型严格、淘汰黑名单封禁、RenderUnit 禁 SetPosition", function()
    local function assert_mesh_skin(meshId, skinId, label)
      assert.is_string(meshId, label .. " missing meshId")
      assert.is_string(skinId, label .. " missing skinId")
      local id = meshId:match("^official://mesh/(%d+)$")
      assert.is_not_nil(id, label .. " invalid mesh URI: " .. tostring(meshId))
      assert.are.equal("official://skin/" .. id .. "_0", skinId, label .. " skinId mismatch")
    end

    assert_mesh_skin(VisualAssets.BLADE_RENDER_MESH_ID, VisualAssets.BLADE_RENDER_SKIN_ID, "Blade")
    for kind, spec in pairs(Config.ICE_VISUALS) do
      assert_mesh_skin(spec.meshId, spec.skinId, "IceBlock." .. kind)
    end
    assert_mesh_skin(Config.LOOT_DROP_VISUAL.meshId, Config.LOOT_DROP_VISUAL.skinId, "LootDrop.fallback")
    for rewardId, spec in pairs(Config.LOOT_DROP_VISUALS) do
      assert_mesh_skin(spec.meshId, spec.skinId, "LootDrop." .. rewardId)
    end
    for itemId, spec in pairs(VisualAssets.HELD_ITEM_VISUALS) do
      assert_mesh_skin(spec.meshId, spec.skinId, "HeldItem." .. itemId)
    end

    local function check_fx_entry(entry, label)
      if entry.effectId then
        assert.is_not_nil(entry.effectId:match("^official://effect/%d+$"), label .. " bad effectId")
      end
      if entry.mutualKillEffectId then
        assert.is_not_nil(entry.mutualKillEffectId:match("^official://effect/%d+$"), label .. " bad mutualKillEffectId")
      end
      if entry.departEffectId then
        assert.is_not_nil(entry.departEffectId:match("^official://effect/%d+$"), label .. " bad departEffectId")
      end
      if entry.arriveEffectId then
        assert.is_not_nil(entry.arriveEffectId:match("^official://effect/%d+$"), label .. " bad arriveEffectId")
      end
      if entry.audioId then
        assert.is_not_nil(entry.audioId:match("^official://audio/%d+$"), label .. " bad audioId")
      end
      assert.is_true(type(entry.duration) == "number" and entry.duration > 0, label .. " duration must be > 0")
    end

    for key, val in pairs(VisualAssets.FX_ASSETS) do
      if key == "held_item_used" then
        for subKey, subVal in pairs(val) do
          check_fx_entry(subVal, "FX_ASSETS.held_item_used." .. subKey)
        end
      else
        check_fx_entry(val, "FX_ASSETS." .. key)
      end
    end

    local blacklisted = {
      "official://audio/14856", "official://audio/5098",
      "official://effect/2125", "official://effect/2200", "official://effect/2206",
      "official://image/21701", "official://image/20306", "official://image/15313", "official://image/21749",
      "official://mesh/20201038", "official://mesh/54319", "official://mesh/55016", "official://mesh/55015",
      "official://mesh/54559", "official://mesh/400702", "official://mesh/58545", "official://mesh/40611",
      "official://mesh/54102", "official://mesh/54121",
    }
    local cfgText = strip_comments_only(read_text("common/kernel/config.lua"))
    local visualText = strip_comments_only(read_text("client/ui_kit/visual_assets.lua"))
    local styleText = strip_comments_only(read_text("client/ui_kit/ui_style.lua"))
    local badHits = {}
    for _, uri in ipairs(blacklisted) do
      if cfgText:find(uri, 1, true) then badHits[#badHits + 1] = "config.lua:" .. uri end
      if visualText:find(uri, 1, true) then badHits[#badHits + 1] = "visual_assets.lua:" .. uri end
      if styleText:find(uri, 1, true) then badHits[#badHits + 1] = "ui_style.lua:" .. uri end
    end
    assert.are.same({}, badHits)

    for _, path in ipairs({ "client/world_fx/blade_renderer.lua", "client/app/bootstrap.lua" }) do
      local code = strip_comments_and_strings(read_text(path))
      assert.is_nil(code:find("SetPosition"), path .. " must use PivotTo for RenderUnit, not SetPosition")
    end

    local adapterRaw = read_text("client/world_fx/se_world_adapter.lua")
    local adapterStripped = strip_comments_only(adapterRaw)
    assert.is_not_nil(
      adapterStripped:find('CreateUnit%s*%(%s*["\']RenderUnit["\']'),
      "se_world_adapter.lua must own RenderUnit creation for contract guard"
    )
    local adapterCode = strip_comments_and_strings(adapterRaw)
    -- SoundUnit 3D 音频定位（fx.play_sound_3d）合法使用 SetPosition；其余区域（含全部 RenderUnit 路径）严禁 SetPosition
    local sound3dStart = adapterCode:find("function%s+fx%.play_sound_3d%s*%(")
    local sound2dStart = adapterCode:find("function%s+fx%.spawn_sound_2d%s*%(")
    assert.is_not_nil(sound3dStart, "se_world_adapter.lua must define fx.play_sound_3d")
    assert.is_not_nil(sound2dStart, "se_world_adapter.lua must define fx.spawn_sound_2d")
    assert.is_true(sound3dStart < sound2dStart)
    local adapterNonSound3d = adapterCode:sub(1, sound3dStart - 1) .. "\n" .. adapterCode:sub(sound2dStart)
    assert.is_nil(
      adapterNonSound3d:find("SetPosition"),
      "client/world_fx/se_world_adapter.lua must use PivotTo for RenderUnit, not SetPosition"
    )
    for _, fnName in ipairs({ "update_blade_unit", "update_held_unit", "update_debug_marker_unit" }) do
      local sIdx = adapterCode:find("local%s+function%s+" .. fnName .. "%s*%(")
      local eIdx = adapterCode:find("local%s+function%s+hide_" .. fnName:sub(8) .. "%s*%(")
      assert.is_not_nil(sIdx, "missing " .. fnName)
      assert.is_not_nil(eIdx, "missing hide companion for " .. fnName)
      local body = adapterCode:sub(sIdx, eIdx - 1)
      assert.is_not_nil(body:find(":PivotTo%s*%("), fnName .. " must position RenderUnit via PivotTo")
      assert.is_nil(body:find("SetPosition"), fnName .. " must not call SetPosition on RenderUnit")
    end
    -- 本地玩家查找须统一收敛至 resolve_local_player，禁止外部路径散落直读 Players.LocalPlayer
    local localPlayerHits = 0
    for _ in adapterCode:gmatch("%.LocalPlayer") do
      localPlayerHits = localPlayerHits + 1
    end
    assert.are.equal(2, localPlayerHits, "se_world_adapter.lua 仅允许 read_local_player_prop 与 resolve_local_player 读取 .LocalPlayer")
    assert.is_nil(
      adapterStripped:find('safe_get%s*%(%s*Players%s*,%s*["\']LocalPlayer["\']', 1, false)
        and adapterStripped:find('safe_get%s*%(%s*Players%s*,%s*["\']LocalPlayer["\']', (adapterStripped:find('safe_get%s*%(%s*Players%s*,%s*["\']LocalPlayer["\']') or 0) + 1),
      "se_world_adapter.lua 不得在初始化缓存之外再调用 safe_get(Players, 'LocalPlayer')"
    )

    for itemId, meta in pairs(UiStyle.HELD_ITEM_META) do
      assert.is_not_nil(meta.icon:match("^official://image/%d+$"), "UiStyle.HELD_ITEM_META." .. itemId)
    end
  end)

  it("领域词汇契约：blade100 代码标识符不得引入 GLOSSARY 禁用的同义漂移词", function()
    local forbidden = {
      "KnifeCircle", "OrbitBlades", "KnifeIndex", "BladeHP", "AutoRestore",
      "SpawnProtection", "DamageShield", "FrozenBox", "PassiveItem", "BuffOrb",
      "ActiveSkill", "HeadItem", "DeathDrop", "LootBall", "TempStats",
      "SessionBuff", "PaidStats", "MetaStats", "CapFallback", "TopPlayer",
      "ShutdownReward", "FreeRespawn", "FastRespawn", "BeanRespawn",
      "SlayerRank", "DeathRank", "MassSpawn", "NoSpawnZone",
      "BotUnit", "AiDummy", "BotCap", "RoomFillCount", "AiStyle", "BotPersona",
      "SoulOrb", "soul_orb", "DoubleKill", "double_kill",
    }
    local violations = {}
    for _, dir in ipairs(bladeDirs) do
      for _, path in ipairs(list_lua_files(dir)) do
        local code = strip_comments_and_strings(read_text(path))
        local lower = code:lower()
        for _, term in ipairs(forbidden) do
          if lower:find(term:lower(), 1, true) then
            violations[#violations + 1] = path .. ": forbidden term " .. term
          end
        end
      end
    end
    assert.are.same({}, violations)
  end)

  it("核心数值与控制器不变式：原生动作禁用表、安全区与上限常量自洽", function()
    local disabled = {}
    for _, st in ipairs(Config.DISABLED_CONTROLLER_STATES) do
      disabled[st] = true
    end
    assert.is_true(disabled.EggyLiftStart)
    assert.is_nil(disabled.Climbing)
    assert.is_true(disabled.EggyRush)
    assert.is_nil(disabled.EggyRoll)
    assert.is_nil(disabled.Jumping)

    assert.is_true(Config.SAFE_HALF_EXTENT < Config.ARENA_HALF_EXTENT)
    assert.are.equal(2, Config.MAX_PERM_STEPS)
    assert.are.equal(12, Config.MAX_RESPAWN_CHARMS)
    assert.are.equal(15.0, Config.MAX_INVULNERABLE_DURATION)
    assert.are.equal(11, Config.SKILL_MAX_LEVEL)
    assert.are.equal(11, Config.MAX_LEVEL)
    assert.are.equal(11, Config.MAX_BLADE_COUNT)
    assert.is_true(2.0 * (Config.BODY_RADIUS * Config.RED_NAME_SCALE + Config.MAX_BLADE_LENGTH) < Config.GRID_CELL_SIZE)
    assert.are.equal(160, Config.MAX_WORLD_DROPS)
    assert.are.equal(180, Config.ICE_TARGET_MAX)
  end)

  it("工程配置契约：eggy.json / policy.edn / uml-quality.json / .busted / .gitignore 保持自洽", function()
    local eggy = assert(json.decode(read_text("eggy.json")))
    assert.is_true(eggy.isSEMap)

    local policy = read_text("policy.edn")
    assert.is_not_nil(policy:find(':root "client"', 1, true))
    assert.is_not_nil(policy:find(':root "common"', 1, true))
    assert.is_not_nil(policy:find(':root "server"', 1, true))
    assert.is_not_nil(policy:find(':out "docs/uml/se-blade100.edn"', 1, true))

    local uq = assert(json.decode(read_text("uml-quality.json")))
    assert.are.same({ "client", "common", "server" }, uq.standardTools.sourceRoots)
    local ex = {}
    for _, item in ipairs(uq.standardTools.exclude) do ex[item] = true end
    assert.is_true(ex["server/_trigger"])
    assert.is_true(ex["client/packages"])
    assert.is_true(ex["common/packages"])
    assert.is_true(ex["server/packages"])

    local bustedCfg = dofile(".busted")
    assert.is_false(bustedCfg._all.recursive)
    for _, lane in ipairs({ "fast", "mutate" }) do
      for _, r in ipairs(bustedCfg[lane].ROOT) do
        assert.is_nil(r:find("slow", 1, true), lane .. " lane must not include slow tests")
      end
    end

    local gitignore = read_text(".gitignore")
    for _, entry in ipairs({ "/.eggy-workspace", "/EggyEditorAPI.lua", "/docs/uml/", "/.metrics/", "/target/", "/.toolcache/" }) do
      assert.is_not_nil(gitignore:find(entry, 1, true), ".gitignore must exclude " .. entry)
    end
  end)

  it("持有道具跨端对齐、客户端独占资产剥离与协议 Seam 单一真源契约", function()
    local Protocol = require("common.protocol.api").Protocol
    local GmProtocol = require("common.protocol.api").GmProtocol
    for _, itemId in pairs(Config.HELD_ITEM) do
      if type(itemId) == "string" and itemId ~= "" then
        assert.is_not_nil(VisualAssets.HELD_ITEM_VISUALS[itemId], "VisualAssets.HELD_ITEM_VISUALS missing " .. itemId)
        assert.is_not_nil(VisualAssets.FX_ASSETS.held_item_used[itemId], "VisualAssets.FX_ASSETS.held_item_used missing " .. itemId)
        assert.is_not_nil(UiStyle.HELD_ITEM_META[itemId], "UiStyle.HELD_ITEM_META missing " .. itemId)
        assert.is_string(UiStyle.HELD_ITEM_LABELS[itemId], "UiStyle.HELD_ITEM_LABELS missing " .. itemId)
        assert.is_string(UiStyle.HELD_CAST_TIPS[itemId], "UiStyle.HELD_CAST_TIPS missing " .. itemId)
        local ok = GmProtocol.validate_command({ action = "give_held_item", itemId = itemId })
        assert.is_true(ok, "GmProtocol.validate_command rejected held item " .. itemId)
      end
    end

    for _, clientOnlyKey in ipairs({
      "CLIENT_VIEW_DISTANCE", "BLADE_BASE_RENDER_LENGTH", "BLADE_RENDER_THICKNESS",
      "BLADE_RENDER_HEIGHT", "BLADE_ROTATION_OFFSET", "BLADE_RENDER_MESH_ID",
      "BLADE_RENDER_SKIN_ID", "HELD_ITEM_OFFSET_Y", "HELD_ITEM_SCALE",
      "HELD_ITEM_VISUALS", "FX_ASSETS", "FX_LIMITS", "FX_IMPORTANCE", "COMBAT_JUICE",
    }) do
      assert.is_nil(Config[clientOnlyKey], "common/config.lua 不得再包含客户端独占键 " .. clientOnlyKey)
      assert.is_not_nil(VisualAssets[clientOnlyKey], "client/visual_assets.lua 缺少客户端独占键 " .. clientOnlyKey)
    end

    local gmPanelCode = strip_comments_only(read_text("client/devtools/gm/ui_gm_panel.lua"))
    assert.is_nil(gmPanelCode:match("FALLBACK_PANEL_ITEMS"), "ui_gm_panel.lua 不得保留 FALLBACK_PANEL_ITEMS 副本")
    assert.is_nil(gmPanelCode:match("local%s+ACK_REASON_LABELS%s*=%s*{"), "ui_gm_panel.lua 必须复用 GmProtocol.ACK_REASON_LABELS")
    local initCode = strip_comments_only(read_text("client/app/bootstrap.lua"))
    assert.is_nil(initCode:match("local%s+GM_ACK_ERROR_TIPS%s*=%s*{"), "client/app/bootstrap.lua 必须复用 GmProtocol.format_ack_error")

    assert.is_function(Protocol.build_fx_event)
    assert.is_function(Protocol.pack_fx_batch)
    assert.is_function(Protocol.build_fx_envelope)
    assert.is_function(Protocol.parse_fx_envelope)
    assert.is_function(Protocol.build_room_leaderboards_payload)
    assert.is_function(Protocol.parse_room_leaderboards_payload)
    assert.is_function(GmProtocol.build_ack)
    assert.is_function(GmProtocol.is_ack)
    assert.is_function(GmProtocol.format_ack_error)

    for _, path in ipairs({
      "client/hud/hud_controller.lua",
      "client/hud/session_ui_tips.lua",
      "client/hud/ui_hud_view.lua",
      "client/hud/hud_survival_section.lua",
      "client/hud/hud_stats_section.lua",
      "client/hud/hud_item_miniboard_section.lua",
      "client/hud/hud_feedback_arrow_section.lua",
    }) do
      local code = strip_comments_only(read_text(path))
      for _, tbl in ipairs({ "UPGRADE_LABELS", "HELD_ITEM_LABELS", "HELD_CAST_TIPS", "CONTROL_TIPS" }) do
        assert.is_nil(code:match("local%s+" .. tbl .. "%s*=%s*{"), path .. " must import " .. tbl .. " from UiStyle")
      end
    end
  end)

  it("核心运行时公共 API 表面契约：防止测试或调用方误用不存在的周期方法名", function()
    local BladeRenderer = require("client.world_fx.api").BladeRenderer
    local FxPlayer = require("client.world_fx.api").FxPlayer
    local LeaderTracker = require("client.world_fx.api").LeaderTracker
    local HudApi = require("client.hud.api")
    local HudController = HudApi.HudController
    local SessionUiTips = HudApi.SessionUiTips
    local UiHudView = HudApi.UiHudView
    local Runtime = require("server.app.api").Runtime

    assert.is_function(BladeRenderer.on_frame)
    assert.is_nil(BladeRenderer.step)
    assert.is_function(FxPlayer.handle_event)
    assert.is_nil(FxPlayer.create_se_host, "FxPlayer 不得再暴露 create_se_host，SE 引擎宿主能力应归属统一 SeWorldAdapter")
    assert.is_function(LeaderTracker.new)
    assert.is_function(LeaderTracker.compute)
    assert.is_function(HudController.on_fx_message)
    assert.is_function(HudController.step)
    assert.is_function(HudController.step_frame)
    assert.is_function(HudController.step_time)
    assert.is_function(HudController.get_snapshot)
    assert.is_function(HudController.set_leaderboard_open)
    assert.is_function(HudController.set_local_user_id)
    assert.is_function(HudController.clear_respawn_state)
    assert.is_function(HudController.is_combat_hud_suppressed)
    assert.is_nil(HudController.sync_live_timers, "sync_live_timers 须收拢进 HudController:step_frame，不再暴露拆分原语")
    assert.is_nil(HudController.open_platform_board, "HudController 不得暴露平台原生榜单入口")
    assert.is_nil(HudController.set_leader_arrow, "HudController 不得再保留 set_leader_arrow 纯透传方法")
    assert.is_nil(HudController.get_leader_arrow, "HudController 不得再保留 get_leader_arrow 纯透传方法")
    assert.is_table(SessionUiTips)
    assert.is_function(SessionUiTips.format_fx_tip)
    assert.is_function(SessionUiTips.format_loot_pickup_tip)
    assert.is_function(SessionUiTips.format_ice_break_tip)
    assert.is_function(SessionUiTips.format_disabled_action_tip)
    assert.is_function(SessionUiTips.resolve_reward_label)
    assert.is_nil(UiHudView.FormatFxTip, "UiHudView 不得再暴露 FormatFxTip，提示格式化须归属 SessionUiTips 单一真源")
    assert.is_nil(UiStyle.FormatLootPickupTip, "UiStyle 不得再暴露 FormatLootPickupTip 业务提示格式化函数")
    assert.is_nil(UiStyle.FormatIceBreakTip, "UiStyle 不得再暴露 FormatIceBreakTip 业务提示格式化函数")
    assert.is_nil(UiStyle.ResolveRewardLabel, "UiStyle 不得再暴露 ResolveRewardLabel 业务提示格式化函数")
    assert.is_function(Runtime.on_step)
    assert.is_nil(Runtime.step)
    assert.is_nil(Runtime._step_status_timers)
    assert.is_nil(Runtime._enter_dead_state)
    assert.is_nil(Runtime._spawn_world_drop)
  end)

  it("信息隐藏契约：深模块 api.lua 禁止泄露内部实现子模块，runtime 禁止回流子系统内部状态", function()
    local AiBotsApi = require("server.ai_bots.api")
    assert.is_table(AiBotsApi.BotManager)
    assert.is_function(AiBotsApi.new)
    assert.is_nil(AiBotsApi.AiConfig, "server.ai_bots.api 不得暴露内部配置 AiConfig")
    assert.is_nil(AiBotsApi.ArenaBotBrain, "server.ai_bots.api 不得暴露内部决策实现 ArenaBotBrain")
    assert.is_nil(AiBotsApi.AiPerception, "server.ai_bots.api 不得暴露内部感知模块 AiPerception")
    assert.is_nil(AiBotsApi.AiIntentScorer, "server.ai_bots.api 不得暴露内部意图打分模块 AiIntentScorer")
    assert.is_nil(AiBotsApi.AiSteering, "server.ai_bots.api 不得暴露内部转向模块 AiSteering")
    assert.is_nil(AiBotsApi.AiItemPolicy, "server.ai_bots.api 不得暴露内部道具策略模块 AiItemPolicy")
    local aiBotsExported = {}
    for k in pairs(AiBotsApi) do
      aiBotsExported[#aiBotsExported + 1] = k
    end
    table.sort(aiBotsExported)
    assert.are.same({ "BotManager", "new" }, aiBotsExported)

    -- AI 蛋仔四段内部管线单向无环约束：不得反向依赖协调入口或管理器，且四阶段之间彼此隔离
    local aiStageFiles = {
      "server/ai_bots/ai_perception.lua",
      "server/ai_bots/ai_intent_scorer.lua",
      "server/ai_bots/ai_steering.lua",
      "server/ai_bots/ai_item_policy.lua",
    }
    local forbiddenStageDeps = {
      ["server.ai_bots.arena_bot_brain"] = true,
      ["server.ai_bots.bot_manager"] = true,
      ["server.ai_bots.ai_perception"] = true,
      ["server.ai_bots.ai_intent_scorer"] = true,
      ["server.ai_bots.ai_steering"] = true,
      ["server.ai_bots.ai_item_policy"] = true,
    }
    for _, path in ipairs(aiStageFiles) do
      local stageCode = strip_comments_only(read_text(path))
      for mod in stageCode:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
        assert.is_nil(
          forbiddenStageDeps[mod],
          path .. " 不得反向或横向依赖 " .. mod
        )
      end
    end

    local CombatArenaApi = require("server.combat_arena.api")
    local Stats = require("common.kernel.api").Stats
    assert.is_table(CombatArenaApi.Arena)
    assert.is_function(CombatArenaApi.new)
    assert.is_nil(CombatArenaApi.count_alive_blades, "count_alive_blades 应归属 common.kernel.stats，不得经 combat_arena.api 透传")
    assert.is_function(Stats.count_alive_blades)
    assert.is_nil(CombatArenaApi.Combat, "server.combat_arena.api 不得透传内部模块 Combat")
    assert.is_nil(CombatArenaApi.BladeClash, "server.combat_arena.api 不得透传内部模块 BladeClash")
    assert.is_nil(CombatArenaApi.BodyCombat, "server.combat_arena.api 不得透传内部模块 BodyCombat")
    assert.is_nil(CombatArenaApi.ClashSolver, "server.combat_arena.api 不得透传内部模块 ClashSolver")
    assert.is_nil(CombatArenaApi.LootDrop, "server.combat_arena.api 不得透传内部模块 LootDrop")
    assert.is_nil(CombatArenaApi.Spawner, "server.combat_arena.api 不得透传内部模块 Spawner")
    assert.is_nil(CombatArenaApi.IceField, "server.combat_arena.api 不得透传内部模块 IceField")

    local ServerAppApi = require("server.app.api")
    assert.is_table(ServerAppApi.Runtime)
    assert.is_table(ServerAppApi.SeHost)
    assert.is_function(ServerAppApi.start)
    assert.is_nil(ServerAppApi.SyncBroadcast, "server.app.api 不得透传内部协作者 SyncBroadcast")
    assert.is_nil(ServerAppApi.SessionLifecycle, "server.app.api 不得透传内部协作者 SessionLifecycle")
    assert.is_nil(ServerAppApi.CombatSettlement, "server.app.api 不得透传内部协作者 CombatSettlement")
    assert.is_nil(ServerAppApi.SubsystemPorts, "server.app.api 不得透传内部协作者 SubsystemPorts")

    local fxPlayerCode = strip_comments_only(read_text("client/world_fx/fx_player.lua"))
    assert.is_nil(
      fxPlayerCode:match("create_se_host"),
      "client/world_fx/fx_player.lua 源码不得回流 create_se_host"
    )

    -- WorldFx 端口收窄与客户端通用 SE 平台辅助解耦契约（#85）及 LeaderTracker 独立归属（#86）
    local WorldFxApi = require("client.world_fx.api")
    local worldFxExported = {}
    for k in pairs(WorldFxApi) do
      worldFxExported[#worldFxExported + 1] = k
    end
    table.sort(worldFxExported)
    assert.are.same({ "BladeRenderer", "FxPlayer", "LeaderTracker", "SeWorldAdapter" }, worldFxExported)

    local SeWorldAdapter = WorldFxApi.SeWorldAdapter
    local adapterStaticKeys = {}
    for k in pairs(SeWorldAdapter) do
      adapterStaticKeys[#adapterStaticKeys + 1] = k
    end
    table.sort(adapterStaticKeys)
    assert.are.same(
      { "ATTR_KEYS", "new" },
      adapterStaticKeys,
      "SeWorldAdapter 模块静态表面仅允许导出 ATTR_KEYS 与 new，UI/商城/Studio/环境辅助须归属 client/app/se_platform_host.lua"
    )

    local ClientAppApi = require("client.app.api")
    local clientAppExported = {}
    for k in pairs(ClientAppApi) do
      clientAppExported[#clientAppExported + 1] = k
    end
    table.sort(clientAppExported)
    assert.are.same({ "Bootstrap", "SePlatformHost", "start" }, clientAppExported)
    assert.is_function(ClientAppApi.SePlatformHost.get_env)
    assert.is_function(ClientAppApi.SePlatformHost.poll_viewport_size)
    assert.is_function(ClientAppApi.SePlatformHost.get_viewport_size)
    assert.is_function(ClientAppApi.SePlatformHost.get_eui_manager)
    assert.is_function(ClientAppApi.SePlatformHost.get_eui_root)
    assert.is_function(ClientAppApi.SePlatformHost.make_show_tips_fn)
    assert.is_function(ClientAppApi.SePlatformHost.prompt_goods)
    assert.is_function(ClientAppApi.SePlatformHost.resolve_is_studio)
    assert.is_function(ClientAppApi.SePlatformHost.disconnect_handle)

    local probeAdapter = SeWorldAdapter.new({ env = {}, isStudio = false })
    local adapterInstanceKeys = {}
    for k in pairs(probeAdapter) do
      adapterInstanceKeys[#adapterInstanceKeys + 1] = k
    end
    table.sort(adapterInstanceKeys)
    assert.are.same(
      { "_tree", "destroy", "fx", "visuals", "world" },
      adapterInstanceKeys,
      "SeWorldAdapter 实例顶层仅允许暴露 world/visuals/fx/destroy/_tree 收窄端口，禁止平铺低阶原语或 prompt_goods"
    )
    assert.is_nil(probeAdapter.prompt_goods)
    assert.is_nil(probeAdapter.create_blade_unit)
    assert.is_nil(probeAdapter.update_blade_unit_fast)
    assert.is_nil(probeAdapter.create_held_unit)
    assert.is_nil(probeAdapter.create_debug_marker_unit)
    assert.is_nil(probeAdapter.create_effect_unit)
    assert.is_nil(probeAdapter.create_sound_unit)
    assert.is_table(probeAdapter.world)
    assert.is_table(probeAdapter.visuals)
    assert.is_table(probeAdapter.fx)

    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local memAdapter = MemoryWorldFxAdapter.new()
    local function sorted_keys(tbl)
      local keys = {}
      for k in pairs(tbl) do
        keys[#keys + 1] = k
      end
      table.sort(keys)
      return keys
    end
    for _, subPort in ipairs({ "world", "visuals", "fx" }) do
      assert.are.same(
        sorted_keys(probeAdapter[subPort]),
        sorted_keys(memAdapter[subPort]),
        "SeWorldAdapter 与 MemoryWorldFxAdapter 的 " .. subPort .. " 端口方法集合须严格一致"
      )
    end
    memAdapter.destroy()
    probeAdapter.destroy()

    local platformHostSrc = strip_comments_only(read_text("client/app/se_platform_host.lua"))
    assert.is_nil(
      platformHostSrc:match('require%s*%(?%s*["\']client%.app%.bootstrap["\']'),
      "client/app/se_platform_host.lua 不得反向 require client.app.bootstrap"
    )
    assert.is_nil(
      platformHostSrc:match('require%s*%(?%s*["\']client%.world_fx'),
      "client/app/se_platform_host.lua 不得耦合 client.world_fx"
    )

    for _, pureWorldFxPath in ipairs({
      "client/world_fx/blade_renderer.lua",
      "client/world_fx/fx_player.lua",
      "client/world_fx/leader_tracker.lua",
    }) do
      local src = strip_comments_only(read_text(pureWorldFxPath))
      for _, forbidden in ipairs({
        "SePlatformHost",
        "prompt_goods",
        "make_show_tips_fn",
        "get_eui_root",
        "poll_viewport_size",
      }) do
        assert.is_nil(
          src:match(forbidden),
          pureWorldFxPath .. " 不得耦合 UI/商城/平台宿主辅助: " .. forbidden
        )
      end
    end

    -- 榜首追踪链路解耦防回流契约（#86）
    local bladeRendererSrc = strip_comments_only(read_text("client/world_fx/blade_renderer.lua"))
    for _, forbiddenHook in ipairs({
      "getLeaderState",
      "onLeaderArrow",
      "_resolve_leader_info",
      "_update_leader_arrow",
      "compute_leader_arrow",
    }) do
      assert.is_nil(
        bladeRendererSrc:match(forbiddenHook),
        "client/world_fx/blade_renderer.lua 不得回流榜首追踪钩子或箭头逻辑: " .. forbiddenHook
      )
    end

    local hudControllerSrc = strip_comments_only(read_text("client/hud/hud_controller.lua"))
    for _, forbiddenMember in ipairs({
      "set_leader_arrow",
      "get_leader_arrow",
      "leaderArrow",
    }) do
      assert.is_nil(
        hudControllerSrc:match(forbiddenMember),
        "client/hud/hud_controller.lua 不得回流榜首箭头纯透传成员: " .. forbiddenMember
      )
    end

    -- Session UI 提示单一真源与防回流契约（#88）及 HUD 四功能区块信息隐藏守卫（#91）
    local HudApi = require("client.hud.api")
    local hudExported = {}
    for k in pairs(HudApi) do
      hudExported[#hudExported + 1] = k
    end
    table.sort(hudExported)
    assert.are.same({ "HudController", "SessionUiTips", "UiHudView" }, hudExported)
    assert.is_nil(HudApi.HudSurvivalSection, "client.hud.api 不得泄露内部区块 HudSurvivalSection")
    assert.is_nil(HudApi.HudStatsSection, "client.hud.api 不得泄露内部区块 HudStatsSection")
    assert.is_nil(HudApi.HudItemMiniboardSection, "client.hud.api 不得泄露内部区块 HudItemMiniboardSection")
    assert.is_nil(HudApi.HudFeedbackArrowSection, "client.hud.api 不得泄露内部区块 HudFeedbackArrowSection")

    local hudApiSrc = strip_comments_only(read_text("client/hud/api.lua"))
    assert.is_nil(
      hudApiSrc:match('require%s*%(?%s*["\']client%.hud%.hud_[%w_]+_section["\']'),
      "client/hud/api.lua 不得直接引用任何内部区块子模块"
    )

    local hudSectionFiles = {
      "client/hud/hud_survival_section.lua",
      "client/hud/hud_stats_section.lua",
      "client/hud/hud_item_miniboard_section.lua",
      "client/hud/hud_feedback_arrow_section.lua",
    }
    local forbiddenHudSectionDeps = {
      ["client.hud.ui_hud_view"] = true,
      ["client.hud.hud_controller"] = true,
      ["client.hud.hud_survival_section"] = true,
      ["client.hud.hud_stats_section"] = true,
      ["client.hud.hud_item_miniboard_section"] = true,
      ["client.hud.hud_feedback_arrow_section"] = true,
    }
    for _, sectionPath in ipairs(hudSectionFiles) do
      local sectionSrc = strip_comments_only(read_text(sectionPath))
      for mod in sectionSrc:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
        assert.is_nil(
          forbiddenHudSectionDeps[mod],
          sectionPath .. " 不得反向或横向依赖 " .. mod
        )
      end
    end

    assert.is_nil(
      hudControllerSrc:match('require%s*%(?%s*["\']client%.hud%.ui_hud_view["\']'),
      "client/hud/hud_controller.lua 不得反向依赖 client.hud.ui_hud_view"
    )
    assert.is_nil(
      hudControllerSrc:match("FormatFxTip"),
      "client/hud/hud_controller.lua 不得调用 FormatFxTip"
    )

    local uiHudViewSrc = strip_comments_only(read_text("client/hud/ui_hud_view.lua"))
    assert.is_nil(
      uiHudViewSrc:match("FormatFxTip"),
      "client/hud/ui_hud_view.lua 不得保留 FormatFxTip 独立实现"
    )
    assert.is_nil(
      uiHudViewSrc:match("FX_FORMATTERS"),
      "client/hud/ui_hud_view.lua 不得保留 FX_FORMATTERS 独立实现"
    )

    local sessionUiTipsSrc = strip_comments_only(read_text("client/hud/session_ui_tips.lua"))
    for _, forbiddenTipDep in ipairs({
      'require%s*%(?%s*["\']client%.hud%.hud_controller["\']',
      'require%s*%(?%s*["\']client%.hud%.ui_hud_view["\']',
      'require%s*%(?%s*["\']client%.hud%.hud_[%w_]+_section["\']',
    }) do
      assert.is_nil(
        sessionUiTipsSrc:match(forbiddenTipDep),
        "client/hud/session_ui_tips.lua 不得反向依赖同目录控制器、视图或内部区块"
      )
    end

    local uiStyleSrc = strip_comments_only(read_text("client/ui_kit/ui_style.lua"))
    for _, forbiddenStyleFn in ipairs({
      "FormatLootPickupTip",
      "FormatIceBreakTip",
      "ResolveRewardLabel",
      "RelayoutLabel",
      "RelayoutColorBtn",
      "apply_node_rect_cached",
      "apply_font_size_cached",
    }) do
      assert.is_nil(
        uiStyleSrc:match(forbiddenStyleFn),
        "client/ui_kit/ui_style.lua 不得回流业务提示格式化或重复原地重排脏写函数: " .. forbiddenStyleFn
      )
    end

    -- 共享纯 Lua 原地重排原语与四面板防回流契约（#90）
    local UiKitApi = require("client.ui_kit.api")
    local EuiPrimitives = UiKitApi.EuiPrimitives
    assert.is_function(EuiPrimitives.compact_font)
    assert.is_function(EuiPrimitives.fit_font)
    assert.is_function(EuiPrimitives.set_rect)
    assert.is_function(EuiPrimitives.relayout_label)
    assert.is_function(EuiPrimitives.relayout_color_btn)
    assert.is_function(EuiPrimitives.relayout_wood_slot)
    assert.is_nil(EuiPrimitives.set_scale, "ADR-0001：EuiPrimitives 不得暴露声明式或容器级 set_scale 快捷入口")
    assert.is_nil(UiStyle.RelayoutLabel, "UiStyle 不得再暴露重复的 RelayoutLabel 入口")
    assert.is_nil(UiStyle.RelayoutColorBtn, "UiStyle 不得再暴露重复的 RelayoutColorBtn 入口")

    for _, panelPath in ipairs({
      "client/hud/ui_hud_view.lua",
      "client/hud/hud_survival_section.lua",
      "client/hud/hud_stats_section.lua",
      "client/hud/hud_item_miniboard_section.lua",
      "client/hud/hud_feedback_arrow_section.lua",
      "client/menus/ui_respawn_shop_view.lua",
      "client/menus/ui_leaderboard_view.lua",
      "client/devtools/gm/ui_gm_panel.lua",
    }) do
      local panelSrc = strip_comments_only(read_text(panelPath))
      for _, forbiddenLocal in ipairs({
        "local%s+function%s+fit_font%s*%(",
        "local%s+function%s+compact_font%s*%(",
        "local%s+function%s+set_node_rect%s*%(",
        "local%s+function%s+update_wood_slot_rect%s*%(",
      }) do
        assert.is_nil(
          panelSrc:match(forbiddenLocal),
          panelPath .. " 不得重新手写局部原地重排或字号适配样板: " .. forbiddenLocal
        )
      end
      assert.is_nil(
        panelSrc:match("AdaptMode"),
        panelPath .. " 违反 ADR-0001：动态节点不得启用声明式 AdaptMode"
      )
    end

    local bootstrapSrc = strip_comments_only(read_text("client/app/bootstrap.lua"))
    local disabledTipTexts = {
      "阵亡状态无法使用道具",
      "眩晕中无法释放道具",
      "已达购买上限，无法重复购买",
      "当前状态不可购买",
    }
    for _, tipText in ipairs(disabledTipTexts) do
      assert.is_nil(
        bootstrapSrc:find(tipText, 1, true),
        "client/app/bootstrap.lua 不得回流重复禁用提示文案: " .. tipText
      )
      assert.is_nil(
        hudControllerSrc:find(tipText, 1, true),
        "client/hud/hud_controller.lua 不得重复硬编码禁用提示文案（须走 SessionUiTips）: " .. tipText
      )
    end

    -- 深 Session UI 状态真源与启动装配层瘦身防回流契约（#89）
    for _, forbiddenBootstrapSym in ipairs({
      "stateBox",
      "timer_tenths",
      "externalHudTimers",
      "has_live_hud_timers",
      "sync_live_timers",
      "sync_hud_display_if_dirty",
      "record_hud_snapshot",
      "sync_combat_hud_suppressed",
      "_bind_controller",
    }) do
      assert.is_nil(
        bootstrapSrc:match("%f[%w_]" .. forbiddenBootstrapSym .. "%f[^%w_]"),
        "client/app/bootstrap.lua 不得回流镜像状态盒或松散桥接胶水: " .. forbiddenBootstrapSym
      )
    end
    assert.is_nil(
      bootstrapSrc:match("UiHudView%.ComputeLayout"),
      "client/app/bootstrap.lua 不得借道 UiHudView.ComputeLayout，全屏重排须直连 UiLayout.Compute"
    )
    assert.is_not_nil(
      bootstrapSrc:match("UiLayout%.Compute"),
      "client/app/bootstrap.lua 须经 client.ui_kit.api 的 UiLayout.Compute 执行全屏布局计算"
    )

    for _, forbiddenHudSym in ipairs({
      "externalHudTimers",
      "has_live_hud_timers",
    }) do
      assert.is_nil(
        hudControllerSrc:match("%f[%w_]" .. forbiddenHudSym .. "%f[^%w_]"),
        "client/hud/hud_controller.lua 不得回流外部计时器松散桥接标志: " .. forbiddenHudSym
      )
    end

    local leaderTrackerSrc = strip_comments_only(read_text("client/world_fx/leader_tracker.lua"))
    for _, forbiddenDep in ipairs({
      'require%s*%(?%s*["\']client%.world_fx%.blade_renderer["\']',
      'require%s*%(?%s*["\']client%.world_fx%.fx_player["\']',
      'require%s*%(?%s*["\']client%.world_fx%.se_world_adapter["\']',
    }) do
      assert.is_nil(
        leaderTrackerSrc:match(forbiddenDep),
        "client/world_fx/leader_tracker.lua 不得反向耦合同目录渲染器或 SE 适配器"
      )
    end

    local runtimeCode = strip_comments_only(read_text("server/app/runtime.lua"))
    for _, leakedField in ipairs({
      "self%.combatState",
      "self%.lootWorld",
      "self%.populationStepTicks",
      "self%.iceBlocks",
      "self%.iceBlockCount",
      "self%.iceGrid",
      "self%.nextIceId",
      "self%.iceRefillTicks",
      "self%.iceHitCooldowns",
    }) do
      assert.is_nil(
        runtimeCode:match(leakedField),
        "server/app/runtime.lua 不得回流子系统内部状态: " .. leakedField
      )
    end

    -- 应用层内部协作者不得反向依赖 server.app.runtime
    for _, path in ipairs(list_lua_files("server/app")) do
      if path ~= "server/app/api.lua" and path ~= "server/app/se_host.lua" and path ~= "server/app/runtime.lua" then
        local collabCode = strip_comments_only(read_text(path))
        for mod in collabCode:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
          assert.are_not.equal(
            "server.app.runtime",
            mod,
            path .. " 不得反向依赖 server.app.runtime"
          )
        end
      end
    end
  end)

  it("spoke 供应链与三端依赖边界契约：版本台账、LF 无 BOM、零幽灵文件、仅编排层经 api.lua 引用", function()
    local manifest = assert(json.decode(read_text("docs/spoke_vendor_manifest.json")))
    assert.is_string(manifest.upstream_commit)
    assert.is_not_nil(manifest.upstream_commit:match("^[0-9a-f]+$"))
    assert.are.equal(40, #manifest.upstream_commit)
    assert.are.equal("common/packages/spoke", manifest.package_root)
    assert.are.equal(#manifest.files, manifest.file_count)

    local function list_all_files_recursive(root, prefix, out)
      out = out or {}
      for entry in lfs.dir(root) do
        if entry ~= "." and entry ~= ".." then
          local full = root .. "/" .. entry
          local rel = prefix ~= "" and (prefix .. "/" .. entry) or entry
          local attr = lfs.attributes(full)
          if attr and attr.mode == "directory" then
            list_all_files_recursive(full, rel, out)
          elseif attr and attr.mode == "file" then
            out[#out + 1] = rel
          end
        end
      end
      table.sort(out)
      return out
    end

    local actualFiles = list_all_files_recursive(manifest.package_root, "")
    local expectedFiles = {}
    local expectedByRel = {}
    for _, item in ipairs(manifest.files) do
      expectedFiles[#expectedFiles + 1] = item.path
      expectedByRel[item.path] = item
      assert.is_false(item.path == "init.lua" or item.path:match("/init%.lua$") ~= nil, "spoke 包内禁止 init.lua: " .. item.path)
    end
    table.sort(expectedFiles)
    assert.are.same(expectedFiles, actualFiles)

    for _, rel in ipairs(actualFiles) do
      local raw = read_text(manifest.package_root .. "/" .. rel)
      assert.is_nil(raw:find("\r", 1, true), "spoke 文件禁止 CR/CRLF: " .. rel)
      assert.is_false(raw:sub(1, 3) == "\239\187\191", "spoke 文件禁止 UTF-8 BOM: " .. rel)
      assert.are.equal(expectedByRel[rel].bytes, #raw, "spoke 文件字节数与台账不一致: " .. rel)
    end

    local allowedSpokeImporters = {
      ["client/app/bootstrap.lua"] = true,
      ["client/world_fx/se_world_adapter.lua"] = true,
      ["server/app/se_host.lua"] = true,
    }
    for _, dir in ipairs(bladeDirs) do
      for _, path in ipairs(list_lua_files(dir)) do
        local code = strip_comments_only(read_text(path))
        for mod in code:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
          if mod:match("^common%.packages%.spoke") then
            assert.is_true(
              allowedSpokeImporters[path] == true,
              path .. " 不在 spoke 编排白名单中，禁止直接依赖 " .. mod
            )
            assert.are.equal(
              "common.packages.spoke.api",
              mod,
              path .. " 必须仅经门面 common.packages.spoke.api 引入 spoke，禁止穿透 " .. mod
            )
          end
        end
      end
    end

    local deployPlanSrc = read_text("tools/deploy_plan.lua")
    assert.is_nil(deployPlanSrc:find("%.agents"), "deploy_plan 不得包含 .agents")
    assert.is_nil(deployPlanSrc:find("docs"), "deploy_plan 不得包含 docs")

    local spoke = require("common.packages.spoke.api")
    assert.is_function(spoke.batch)
    assert.is_table(spoke.SpokeTree)
    assert.is_table(spoke.Dock)
    assert.is_table(spoke.State)
    assert.is_table(spoke.Effect)

    local seHostCode = strip_comments_only(read_text("server/app/se_host.lua"))
    for _, legacyTbl in ipairs({
      "leftPlayers", "charReadyCallbacks", "pendingRealPlayers",
      "pendingHeartbeatConn", "clear_pending_heartbeat",
    }) do
      assert.is_nil(
        seHostCode:match("%f[%w_]" .. legacyTbl .. "%f[^%w_]"),
        "server/app/se_host.lua 不得回退旧手工状态表或连接清理 " .. legacyTbl
      )
    end

    local clientInitCode = strip_comments_only(read_text("client/app/bootstrap.lua"))
    for _, legacySym in ipairs({
      "hostConns", "containerConns", "botContainerConns",
      "attrConnsByUnit", "dummyIdConnsByUnit",
      "cachedCharConns", "sessionConns",
      "track_conn", "disconnect_all",
    }) do
      assert.is_nil(
        clientInitCode:match("%f[%w_]" .. legacySym .. "%f[^%w_]"),
        "client/app/bootstrap.lua 不得回退旧手工连接标识 " .. legacySym
      )
    end
  end)

  it("packages 门面隔离、白名单边界与反向依赖禁令契约（仅保留 spoke）", function()
    local function extract_requires(code)
      local mods = {}
      for mod in code:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
        mods[#mods + 1] = mod
      end
      for mod in code:gmatch('pcall%s*%(%s*require%s*,%s*["\']([^"\']+)["\']') do
        mods[#mods + 1] = mod
      end
      return mods
    end

    local function list_lua_recursive(root, out)
      out = out or {}
      local attr = lfs.attributes(root)
      if not attr or attr.mode ~= "directory" then
        return out
      end
      for entry in lfs.dir(root) do
        if entry ~= "." and entry ~= ".." then
          local full = root .. "/" .. entry
          local eattr = lfs.attributes(full)
          if eattr and eattr.mode == "directory" then
            list_lua_recursive(full, out)
          elseif eattr and eattr.mode == "file" and entry:match("%.lua$") then
            out[#out + 1] = full
          end
        end
      end
      table.sort(out)
      return out
    end

    local packageRules = {
      spoke = {
        allowedFacade = { ["common.packages.spoke.api"] = true },
        allowedImporters = {
          ["client/app/bootstrap.lua"] = true,
          ["client/world_fx/se_world_adapter.lua"] = true,
          ["server/app/se_host.lua"] = true,
        },
      },
    }

    local violations = {}
    for _, dir in ipairs(bladeDirs) do
      for _, path in ipairs(list_lua_files(dir)) do
        local code = strip_comments_only(read_text(path))
        for _, mod in ipairs(extract_requires(code)) do
          local side, pkg = mod:match("^(%w+)%.packages%.([%w_]+)")
          if side and pkg then
            local rule = packageRules[pkg]
            if not rule then
              violations[#violations + 1] = path .. ": unknown package " .. mod
            else
              if not rule.allowedImporters[path] then
                violations[#violations + 1] = path .. ": not in allowlist for package " .. pkg .. " (" .. mod .. ")"
              end
              if not rule.allowedFacade[mod] then
                violations[#violations + 1] = path .. ": must import " .. pkg .. " only via api facade, got " .. mod
              end
            end
          end
        end
      end
    end

    for _, pkgRoot in ipairs({ "common/packages", "server/packages", "client/packages" }) do
      for _, path in ipairs(list_lua_recursive(pkgRoot)) do
        local code = strip_comments_only(read_text(path))
        for _, mod in ipairs(extract_requires(code)) do
          local isRealmMod = mod:match("^common%.") or mod:match("^server%.") or mod:match("^client%.")
          local isPkgMod = mod:match("^common%.packages%.") or mod:match("^server%.packages%.") or mod:match("^client%.packages%.")
          if isRealmMod and not isPkgMod then
            violations[#violations + 1] = path .. ": package must not reverse-require business module (" .. mod .. ")"
          end
        end
      end
    end

    for _, removedDir in ipairs({
      "common/packages/attr_rule",
      "common/packages/modifier_system",
      "common/packages/ability_system",
      "common/packages/official_ai_feature",
      "server/packages",
      "client/packages",
    }) do
      assert.is_nil(lfs.attributes(removedDir), "已移除的官方包目录不得回流: " .. removedDir)
    end

    assert.are.same({}, violations)
  end)

  local ALLOWED_MODULE_DEPS = {
    ["common.kernel"]      = {},
    ["common.protocol"]    = { ["common.kernel"] = true },

    ["server.core"]        = { ["common.kernel"] = true },
    ["server.combat_arena"]= { ["common.kernel"] = true, ["common.protocol"] = true, ["server.core"] = true },
    ["server.ai_bots"]     = { ["common.kernel"] = true, ["server.core"] = true },
    ["server.shop_rank"]   = { ["common.kernel"] = true, ["common.protocol"] = true },
    ["server.devtools.gm"] = { ["common.kernel"] = true, ["common.protocol"] = true, ["server.core"] = true, ["server.combat_arena"] = true },
    ["server.app"]         = {
      ["common.kernel"] = true, ["common.protocol"] = true,
      ["server.core"] = true, ["server.combat_arena"] = true,
      ["server.ai_bots"] = true, ["server.shop_rank"] = true,
      ["server.devtools.gm"] = true,
    },
    ["server.entry"]       = { ["server.app"] = true },

    ["client.ui_kit"]      = { ["common.kernel"] = true },
    ["client.world_fx"]    = { ["common.kernel"] = true, ["common.protocol"] = true, ["client.ui_kit"] = true },
    ["client.hud"]         = { ["common.kernel"] = true, ["common.protocol"] = true, ["client.ui_kit"] = true },
    ["client.menus"]       = { ["common.kernel"] = true, ["common.protocol"] = true, ["client.ui_kit"] = true },
    ["client.devtools.gm"] = { ["common.kernel"] = true, ["common.protocol"] = true, ["client.ui_kit"] = true },
    ["client.app"]         = {
      ["common.kernel"] = true, ["common.protocol"] = true,
      ["client.ui_kit"] = true,
      ["client.world_fx"] = true, ["client.hud"] = true,
      ["client.menus"] = true, ["client.devtools.gm"] = true,
    },
    ["client.entry"]       = { ["client.app"] = true },
  }

  local function tarjan_cycles(nodes, adj)
    local index, stack, onStack, indices, lowlink, cycles = 0, {}, {}, {}, {}, {}
    local function strongconnect(v)
      index = index + 1
      indices[v] = index
      lowlink[v] = index
      stack[#stack + 1] = v
      onStack[v] = true
      for _, w in ipairs(adj[v] or {}) do
        if not indices[w] then
          strongconnect(w)
          if lowlink[w] < lowlink[v] then lowlink[v] = lowlink[w] end
        elseif onStack[w] then
          if indices[w] < lowlink[v] then lowlink[v] = indices[w] end
        end
      end
      if lowlink[v] == indices[v] then
        local comp = {}
        while true do
          local w = table.remove(stack)
          onStack[w] = false
          comp[#comp + 1] = w
          if w == v then break end
        end
        if #comp > 1 then
          table.sort(comp)
          cycles[#cycles + 1] = comp
        else
          local only = comp[1]
          for _, w in ipairs(adj[only] or {}) do
            if w == only then cycles[#cycles + 1] = comp end
          end
        end
      end
    end
    table.sort(nodes)
    for _, v in ipairs(nodes) do
      if not indices[v] then strongconnect(v) end
    end
    return cycles
  end

  local function check_module_boundaries(edges, module_of, allowed_deps)
    local violations = {}
    local fileNodesSet, modNodesSet = {}, {}
    local fileAdj, modAdj, modEdgeSeen = {}, {}, {}

    local function ensure_node(set, adj, n)
      if not set[n] then set[n] = true; adj[n] = {} end
    end

    for _, e in ipairs(edges) do
      local src, dst = e.src, e.dst
      local sm = module_of[src]
      local dm = module_of[dst]
      if sm and dm then
        ensure_node(fileNodesSet, fileAdj, src)
        ensure_node(fileNodesSet, fileAdj, dst)
        fileAdj[src][#fileAdj[src] + 1] = dst

        ensure_node(modNodesSet, modAdj, sm)
        ensure_node(modNodesSet, modAdj, dm)

        if sm ~= dm then
          local expectedFacade = dm .. ".api"
          if dst ~= expectedFacade then
            violations[#violations + 1] = string.format(
              "facade_bypass: %s -> %s (must require %s)", src, dst, expectedFacade
            )
          end
          local allowed = allowed_deps[sm]
          if not allowed or not allowed[dm] then
            violations[#violations + 1] = string.format(
              "forbidden_direction: %s (%s) -> %s (%s)", src, sm, dst, dm
            )
          end
          local mkey = sm .. "->" .. dm
          if not modEdgeSeen[mkey] then
            modEdgeSeen[mkey] = true
            modAdj[sm][#modAdj[sm] + 1] = dm
          end
        end
      end
    end

    local fileNodes, modNodes = {}, {}
    for n in pairs(fileNodesSet) do fileNodes[#fileNodes + 1] = n end
    for n in pairs(modNodesSet) do modNodes[#modNodes + 1] = n end

    for _, c in ipairs(tarjan_cycles(fileNodes, fileAdj)) do
      violations[#violations + 1] = "file_cycle: " .. table.concat(c, " <-> ")
    end
    for _, c in ipairs(tarjan_cycles(modNodes, modAdj)) do
      violations[#violations + 1] = "module_cycle: " .. table.concat(c, " <-> ")
    end
    table.sort(violations)
    return violations
  end

  it("目录作为模块边界机械契约：零循环依赖、禁绕过 api.lua 门面穿透、严格分层方向且禁 init.lua", function()
    local moduleOf = {
      ["server.main"] = "server.entry",
      ["client.main"] = "client.entry",
    }
    local allFiles = { "server/main.lua", "client/main.lua" }
    local initViolations = {}

    for _, dir in ipairs(moduleDirs) do
      local modName = dir:gsub("/", ".")
      local files = list_lua_files(dir)
      assert.is_true(#files > 0, dir .. " 不得为空")
      local hasApi = false
      for _, path in ipairs(files) do
        local node = path:gsub("%.lua$", ""):gsub("/", ".")
        moduleOf[node] = modName
        allFiles[#allFiles + 1] = path
        if path == dir .. "/api.lua" then hasApi = true end
        if path:match("/init%.lua$") then
          initViolations[#initViolations + 1] = path .. ": 业务模块禁止使用 init.lua，请使用 api.lua"
        end
      end
      assert.is_true(hasApi, dir .. " 缺少模块门面 api.lua")
    end
    assert.are.same({}, initViolations)

    local edges = {}
    for _, path in ipairs(allFiles) do
      local src = path:gsub("%.lua$", ""):gsub("/", ".")
      local code = strip_comments_only(read_text(path))
      for dst in code:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
        if moduleOf[dst] then
          edges[#edges + 1] = { src = src, dst = dst }
        end
      end
    end

    local violations = check_module_boundaries(edges, moduleOf, ALLOWED_MODULE_DEPS)
    assert.are.same({}, violations)
  end)

  it("模块边界机械契约负例自测：精准拦截循环依赖、绕过门面穿透与违规依赖方向", function()
    local fakeModOf = {
      ["server.combat_arena.api"] = "server.combat_arena",
      ["server.combat_arena.combat"] = "server.combat_arena",
      ["server.ai_bots.api"] = "server.ai_bots",
      ["server.ai_bots.bot_manager"] = "server.ai_bots",
      ["server.core.api"] = "server.core",
      ["server.core.rng"] = "server.core",
      ["server.devtools.gm.api"] = "server.devtools.gm",
    }

    local vBypass = check_module_boundaries({
      { src = "server.combat_arena.combat", dst = "server.core.rng" },
    }, fakeModOf, ALLOWED_MODULE_DEPS)
    assert.is_true(#vBypass == 1 and vBypass[1]:find("facade_bypass:", 1, true) ~= nil)

    local vDir = check_module_boundaries({
      { src = "server.combat_arena.combat", dst = "server.ai_bots.api" },
      { src = "server.combat_arena.combat", dst = "server.devtools.gm.api" },
    }, fakeModOf, ALLOWED_MODULE_DEPS)
    assert.are.equal(2, #vDir)
    assert.is_true(vDir[1]:find("forbidden_direction:", 1, true) ~= nil)
    assert.is_true(vDir[2]:find("forbidden_direction:", 1, true) ~= nil)

    local vCycle = check_module_boundaries({
      { src = "server.combat_arena.combat", dst = "server.ai_bots.api" },
      { src = "server.ai_bots.api", dst = "server.ai_bots.bot_manager" },
      { src = "server.ai_bots.bot_manager", dst = "server.combat_arena.api" },
      { src = "server.combat_arena.api", dst = "server.combat_arena.combat" },
    }, fakeModOf, ALLOWED_MODULE_DEPS)
    local hasFileCycle, hasModCycle = false, false
    for _, msg in ipairs(vCycle) do
      if msg:find("file_cycle:", 1, true) then hasFileCycle = true end
      if msg:find("module_cycle:", 1, true) then hasModCycle = true end
    end
    assert.is_true(hasFileCycle, "应拦截文件级循环依赖")
    assert.is_true(hasModCycle, "应拦截模块级循环依赖")
  end)

  it("术语表玩家可见文案契约：client/ 与 common/ 的 Lua 字符串禁止出现精选禁用词", function()
    local forbiddenWords = {
      "双杀",
      "灵魂强化球",
      "灵魂球",
      "已被击败",
      "本局领主",
      "保底重铸",
      "断刀",
      "无敌保护罩",
      "减复活道具",
      "复活商店",
    }

    local violations = {}
    for _, root in ipairs({ "client", "common" }) do
      for _, path in ipairs(list_lua_files_recursive(root)) do
        local literals = extract_string_literals(read_text(path))
        local seen = {}
        for _, lit in ipairs(literals) do
          for _, word in ipairs(forbiddenWords) do
            if not seen[word] and lit:find(word, 1, true) then
              seen[word] = true
              violations[#violations + 1] = path .. ": forbidden glossary copy \"" .. word .. "\""
            end
          end
        end
      end
    end
    assert.are.same({}, violations)
  end)
end)
