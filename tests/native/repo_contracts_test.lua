-- 仓库级机械契约测试：将原本散落在文档/规范中的可判定规则转为 CI 可执行门禁。
local lfs = require("lfs")
local json = require("dkjson")
local Config = require("common.blade100.config")
local VisualAssets = require("client.blade100.visual_assets")
local UiStyle = require("client.blade100.ui_style")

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

-- 剥离 Lua 注释（-- 与 --[[...]]）与双/单引号字符串字面量，保留换行便于定位。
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
  local bladeDirs = { "common/blade100", "server/blade100", "server/blade100/domain", "client/blade100" }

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

  it("分层边界：common/blade100 仅保留真双端共享模块，common 与 server/domain 零引擎依赖且禁止反向 require", function()
    -- 1. 校验 common/blade100 仅保留 5 个真双端共享模块，防止服务端独占逻辑回流
    local expectedCommonFiles = {
      "common/blade100/config.lua",
      "common/blade100/geometry.lua",
      "common/blade100/gm_protocol.lua",
      "common/blade100/protocol.lua",
      "common/blade100/stats.lua",
    }
    assert.are.same(expectedCommonFiles, list_lua_files("common/blade100"))

    local engineGlobals = {
      "World", "Game", "game", "RunService", "Players", "PhysicsService",
      "DataStoreService", "CommodityService", "EggyUI", "Vector3", "CFrame",
      "Color3", "Enums", "RemoteEvent", "RaycastParams",
    }
    local violations = {}

    local function check_no_engine_globals(path, code)
      for _, g in ipairs(engineGlobals) do
        -- 仅拦截顶层/独立全局访问，放行形如 obj.players / obj.World 的字段访问。
        for pre in code:gmatch("([^%w_%.])" .. g .. "[^%w_]") do
          if pre ~= ":" then
            violations[#violations + 1] = path .. ": forbidden engine global " .. g
            break
          end
        end
      end
    end

    for _, path in ipairs(list_lua_files("common/blade100")) do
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

    -- 2. server/blade100/domain 必须纯 Lua 零引擎依赖，且严禁反向 require 编排/宿主层
    local domainFiles = list_lua_files("server/blade100/domain")
    assert.is_true(#domainFiles > 0, "server/blade100/domain 不得为空")
    for _, path in ipairs(domainFiles) do
      local raw = read_text(path)
      local noComments = strip_comments_only(raw)
      local code = strip_comments_and_strings(raw)
      for mod in noComments:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
        if mod:match("^client%.") or mod:match("^tools%.") or mod:match("packages%.") then
          violations[#violations + 1] = path .. ": domain forbidden require " .. mod
        elseif mod:match("^server%.") and not mod:match("^server%.blade100%.domain%.") then
          violations[#violations + 1] = path .. ": domain must not reverse-require orchestration/host " .. mod
        end
      end
      check_no_engine_globals(path, code)
    end

    for _, path in ipairs(list_lua_files("client/blade100")) do
      local noComments = strip_comments_only(read_text(path))
      for mod in noComments:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
        if mod:match("^server%.") or mod:match("^tools%.") then
          violations[#violations + 1] = path .. ": client must not require " .. mod
        end
      end
    end

    for _, path in ipairs(list_lua_files("server/blade100")) do
      local noComments = strip_comments_only(read_text(path))
      for mod in noComments:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
        if mod:match("^client%.") or mod:match("^tools%.") then
          violations[#violations + 1] = path .. ": server must not require " .. mod
        end
      end
    end

    assert.are.same({}, violations)
  end)

  it("SE 引擎渲染与资产契约：SkinId 必绑、URI 类型严格、淘汰黑名单封禁、RenderUnit 禁 SetPosition", function()
    -- 1. 动态 RenderMeshId 必须匹配同编号默认 SkinId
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
    assert_mesh_skin(Config.SOUL_ORB_VISUAL.meshId, Config.SOUL_ORB_VISUAL.skinId, "SoulOrb")
    for itemId, spec in pairs(VisualAssets.HELD_ITEM_VISUALS) do
      assert_mesh_skin(spec.meshId, spec.skinId, "HeldItem." .. itemId)
    end

    -- 2. FX_ASSETS 全部 URI 类型严格且瞬时特效 duration > 0（防 EffectUnit 默认 -1 永不销毁）
    local function check_fx_entry(entry, label)
      if entry.effectId then
        assert.is_not_nil(entry.effectId:match("^official://effect/%d+$"), label .. " bad effectId")
      end
      if entry.doubleKillEffectId then
        assert.is_not_nil(entry.doubleKillEffectId:match("^official://effect/%d+$"), label .. " bad doubleKillEffectId")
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

    -- 3. 封禁实机淘汰的黑名单坏资产（截断音频、超标遮挡特效、失效黑底图标、失色/错轴网格）
    local blacklisted = {
      "official://audio/14856", "official://audio/5098", "official://audio/7531", "official://audio/7532",
      "official://effect/2125", "official://effect/2200", "official://effect/2206",
      "official://image/21701", "official://image/20306", "official://image/15313", "official://image/21749",
      "official://mesh/20201038", "official://mesh/54319", "official://mesh/55016", "official://mesh/55015",
      "official://mesh/54559", "official://mesh/400702", "official://mesh/58545", "official://mesh/40611",
      "official://mesh/54102", "official://mesh/54121",
    }
    local cfgText = strip_comments_only(read_text("common/blade100/config.lua"))
    local visualText = strip_comments_only(read_text("client/blade100/visual_assets.lua"))
    local styleText = strip_comments_only(read_text("client/blade100/ui_style.lua"))
    local badHits = {}
    for _, uri in ipairs(blacklisted) do
      if cfgText:find(uri, 1, true) then badHits[#badHits + 1] = "config.lua:" .. uri end
      if visualText:find(uri, 1, true) then badHits[#badHits + 1] = "visual_assets.lua:" .. uri end
      if styleText:find(uri, 1, true) then badHits[#badHits + 1] = "ui_style.lua:" .. uri end
    end
    assert.are.same({}, badHits)

    -- 4. RenderUnit 无 SetPosition 方法：blade_renderer / client init 必须走 PivotTo
    for _, path in ipairs({ "client/blade100/blade_renderer.lua", "client/blade100/init.lua" }) do
      local code = strip_comments_and_strings(read_text(path))
      assert.is_nil(code:find("SetPosition"), path .. " must use PivotTo for RenderUnit, not SetPosition")
    end

    -- 5. HUD 图标 URI 类型严格（全部 official://image/）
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
    }
    -- 仅对历史旧存盘字段/旧 UI 节点名精确放行，禁止扩散到其他文件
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
    assert.is_true(disabled.Climbing)
    assert.is_true(disabled.EggyRush)
    assert.is_nil(disabled.EggyRoll)
    assert.is_nil(disabled.Jumping)

    assert.is_true(Config.SAFE_HALF_EXTENT < Config.ARENA_HALF_EXTENT)
    assert.are.equal(2, Config.MAX_PERM_STEPS)
    assert.are.equal(12, Config.MAX_RESPAWN_CHARMS)
    assert.are.equal(15.0, Config.MAX_SHIELD_DURATION)
    assert.are.equal(10, Config.SKILL_MAX_LEVEL)
    assert.are.equal(10, Config.MAX_LEVEL)
    assert.are.equal(10, Config.MAX_BLADE_COUNT)
    assert.is_true(2.0 * (Config.BODY_RADIUS + Config.MAX_BLADE_LENGTH) < Config.GRID_CELL_SIZE)
    assert.are.equal(160, Config.MAX_WORLD_DROPS)
    assert.are.equal(330, Config.ICE_TARGET_MAX)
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
    local Protocol = require("common.blade100.protocol")
    local GmProtocol = require("common.blade100.gm_protocol")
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

    -- 防止客户端独占资产表回流进 common/blade100/config.lua
    for _, clientOnlyKey in ipairs({
      "CLIENT_VIEW_DISTANCE", "BLADE_BASE_RENDER_LENGTH", "BLADE_RENDER_THICKNESS",
      "BLADE_RENDER_HEIGHT", "BLADE_ROTATION_OFFSET", "BLADE_RENDER_MESH_ID",
      "BLADE_RENDER_SKIN_ID", "HELD_ITEM_OFFSET_Y", "HELD_ITEM_SCALE",
      "HELD_ITEM_VISUALS", "FX_ASSETS", "FX_LIMITS", "FX_IMPORTANCE", "COMBAT_JUICE",
    }) do
      assert.is_nil(Config[clientOnlyKey], "common/config.lua 不得再包含客户端独占键 " .. clientOnlyKey)
      assert.is_not_nil(VisualAssets[clientOnlyKey], "client/visual_assets.lua 缺少客户端独占键 " .. clientOnlyKey)
    end

    -- 防止 ui_gm_panel / client init 再次复制粘贴 GM fallback 表与双份错误表
    local gmPanelCode = strip_comments_only(read_text("client/blade100/ui_gm_panel.lua"))
    assert.is_nil(gmPanelCode:match("FALLBACK_PANEL_ITEMS"), "ui_gm_panel.lua 不得保留 FALLBACK_PANEL_ITEMS 副本")
    assert.is_nil(gmPanelCode:match("local%s+ACK_REASON_LABELS%s*=%s*{"), "ui_gm_panel.lua 必须复用 GmProtocol.ACK_REASON_LABELS")
    local initCode = strip_comments_only(read_text("client/blade100/init.lua"))
    assert.is_nil(initCode:match("local%s+GM_ACK_ERROR_TIPS%s*=%s*{"), "client/init.lua 必须复用 GmProtocol.format_ack_error")

    -- 校验跨端协议构造与解析接口就绪
    assert.is_function(Protocol.build_fx_event)
    assert.is_function(Protocol.pack_fx_batch)
    assert.is_function(Protocol.build_fx_envelope)
    assert.is_function(Protocol.parse_fx_envelope)
    assert.is_function(Protocol.build_room_leaderboards_payload)
    assert.is_function(Protocol.parse_room_leaderboards_payload)
    assert.is_function(GmProtocol.build_ack)
    assert.is_function(GmProtocol.is_ack)
    assert.is_function(GmProtocol.format_ack_error)

    -- 防止 hud_controller 与 ui_hud_view 再次复制粘贴四张文案表
    for _, path in ipairs({ "client/blade100/hud_controller.lua", "client/blade100/ui_hud_view.lua" }) do
      local code = strip_comments_only(read_text(path))
      for _, tbl in ipairs({ "UPGRADE_LABELS", "HELD_ITEM_LABELS", "HELD_CAST_TIPS", "CONTROL_TIPS" }) do
        assert.is_nil(code:match("local%s+" .. tbl .. "%s*=%s*{"), path .. " must import " .. tbl .. " from UiStyle")
      end
    end
  end)

  it("核心运行时公共 API 表面契约：防止测试或调用方误用不存在的周期方法名", function()
    local BladeRenderer = require("client.blade100.blade_renderer")
    local FxPlayer = require("client.blade100.fx_player")
    local HudController = require("client.blade100.hud_controller")
    local Runtime = require("server.blade100.runtime")

    assert.is_function(BladeRenderer.on_frame)
    assert.is_nil(BladeRenderer.step)
    assert.is_function(FxPlayer.handle_event)
    assert.is_function(HudController.on_fx_message)
    assert.is_function(HudController.step)
    assert.is_function(Runtime.on_step)
    assert.is_nil(Runtime.step)
  end)

  it("spoke 供应链与三端依赖边界契约：版本台账、LF 无 BOM、零幽灵文件、仅编排层经 api.lua 引用", function()
    local manifest = assert(json.decode(read_text("docs/spoke_vendor_manifest.json")))
    assert.is_string(manifest.upstream_commit)
    assert.is_not_nil(manifest.upstream_commit:match("^[0-9a-f]+$"))
    assert.are.equal(40, #manifest.upstream_commit)
    assert.are.equal("common/packages/spoke", manifest.package_root)
    assert.are.equal(#manifest.files, manifest.file_count)

    -- 1. 递归扫描 common/packages/spoke 实际文件集合，与台账 1:1 校验（零幽灵、零缺失、禁 init.lua）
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

    -- 2. 每个镜像文件必须 LF 无 BOM 且字节数与台账一致
    for _, rel in ipairs(actualFiles) do
      local raw = read_text(manifest.package_root .. "/" .. rel)
      assert.is_nil(raw:find("\r", 1, true), "spoke 文件禁止 CR/CRLF: " .. rel)
      assert.is_false(raw:sub(1, 3) == "\239\187\191", "spoke 文件禁止 UTF-8 BOM: " .. rel)
      assert.are.equal(expectedByRel[rel].bytes, #raw, "spoke 文件字节数与台账不一致: " .. rel)
    end

    -- 3. 仅允许 client/blade100/init.lua 与 server/blade100/se_host.lua 引用 spoke，且只能经 common.packages.spoke.api
    local allowedSpokeImporters = {
      ["client/blade100/init.lua"] = true,
      ["server/blade100/se_host.lua"] = true,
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

    -- 4. 确认部署根计划不包含 .agents 或 docs，防止文档/台账/skill 被部署进宿主
    local deployPlanSrc = read_text("tools/deploy_plan.lua")
    assert.is_nil(deployPlanSrc:find("%.agents"), "deploy_plan 不得包含 .agents")
    assert.is_nil(deployPlanSrc:find("docs"), "deploy_plan 不得包含 docs")

    -- 5. 验证门面可加载并导出 batch/SpokeTree/Dock/State/Effect
    local spoke = require("common.packages.spoke.api")
    assert.is_function(spoke.batch)
    assert.is_table(spoke.SpokeTree)
    assert.is_table(spoke.Dock)
    assert.is_table(spoke.State)
    assert.is_table(spoke.Effect)

    -- 6. 服务端迁移防回退守卫：se_host.lua 禁止回退旧手工三表协调状态与手工 pendingHeartbeatConn
    local seHostCode = strip_comments_only(read_text("server/blade100/se_host.lua"))
    for _, legacyTbl in ipairs({
      "leftPlayers", "charReadyCallbacks", "pendingRealPlayers",
      "pendingHeartbeatConn", "clear_pending_heartbeat",
    }) do
      assert.is_nil(
        seHostCode:match("%f[%w_]" .. legacyTbl .. "%f[^%w_]"),
        "server/blade100/se_host.lua 不得回退旧手工状态表或连接清理 " .. legacyTbl
      )
    end

    -- 7. 客户端迁移防回退守卫：client/blade100/init.lua 禁止回退旧手工连接表与手工断开函数
    local clientInitCode = strip_comments_only(read_text("client/blade100/init.lua"))
    for _, legacySym in ipairs({
      "hostConns", "containerConns", "botContainerConns",
      "attrConnsByUnit", "dummyIdConnsByUnit",
      "cachedCharConns", "sessionConns",
      "track_conn", "disconnect_all",
    }) do
      assert.is_nil(
        clientInitCode:match("%f[%w_]" .. legacySym .. "%f[^%w_]"),
        "client/blade100/init.lua 不得回退旧手工连接标识 " .. legacySym
      )
    end
  end)

  it("五官方包门面隔离、白名单边界与反向依赖禁令契约", function()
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

    -- 1. 官方包白名单与唯一门面入口：禁止穿透内部模块，禁止未接入包偷跑引入
    local packageRules = {
      spoke = {
        allowedFacade = { ["common.packages.spoke.api"] = true },
        allowedImporters = {
          ["client/blade100/init.lua"] = true,
          ["server/blade100/se_host.lua"] = true,
        },
      },
      attr_rule = {
        allowedFacade = { ["server.packages.attr_rule.api"] = true },
        allowedImporters = {
          ["server/blade100/se_host.lua"] = true,
        },
      },
      official_ai_feature = {
        allowedFacade = { ["server.packages.official_ai_feature.api"] = true },
        allowedImporters = {
          ["server/blade100/se_host.lua"] = true,
        },
      },
      modifier_system = {
        allowedFacade = {},
        allowedImporters = {},
      },
      ability_system = {
        allowedFacade = {},
        allowedImporters = {},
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

    -- 2. 反向依赖禁令：三端 packages/ 下源码不得 require 任何 *.blade100.*
    for _, pkgRoot in ipairs({ "common/packages", "server/packages", "client/packages" }) do
      for _, path in ipairs(list_lua_recursive(pkgRoot)) do
        local code = strip_comments_only(read_text(path))
        for _, mod in ipairs(extract_requires(code)) do
          if mod:match("%.blade100%.") or mod:match("^blade100%.") then
            violations[#violations + 1] = path .. ": package must not reverse-require blade100 (" .. mod .. ")"
          end
        end
      end
    end

    -- 3. 确认 se_host.lua 确实接入了 attr_rule 与 official_ai_feature 门面
    local seHostCode = strip_comments_only(read_text("server/blade100/se_host.lua"))
    local seHostMods = {}
    for _, mod in ipairs(extract_requires(seHostCode)) do
      seHostMods[mod] = true
    end
    assert.is_true(seHostMods["server.packages.attr_rule.api"] == true, "se_host.lua 必须通过门面引入 attr_rule")
    assert.is_true(seHostMods["server.packages.official_ai_feature.api"] == true, "se_host.lua 必须通过门面引入 official_ai_feature")

    assert.are.same({}, violations)
  end)
end)
