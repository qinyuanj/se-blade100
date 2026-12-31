local lfs = require("lfs")
local json = require("dkjson")
local Config = require("common.kernel.api").Config
local Protocol = require("common.protocol.api").Protocol
local VisualAssets = require("client.ui_kit.api").VisualAssets
local EuiPrimitives = require("client.ui_kit.api").EuiPrimitives
local UiStyle = require("client.ui_kit.api").UiStyle
local AdapterMigration = require("tests.support.adapter_migration_fixture")

local textCache = {}
local luaFileListCache = {}
local legacyScanFilesCache = nil
local BYTE_DASH = string.byte("-")
local BYTE_DQUOTE = string.byte('"')
local BYTE_SQUOTE = string.byte("'")
local BYTE_BACKSLASH = string.byte("\\")
local BYTE_LBRACKET = string.byte("[")

local function read_text(path)
  local cached = textCache[path]
  if cached ~= nil then
    return cached
  end
  local f, err = io.open(path, "rb")
  assert(f, "无法读取文件 " .. path .. ": " .. tostring(err))
  local content = f:read("*a")
  f:close()
  textCache[path] = content
  return content
end

local function list_lua_files(dir)
  local cached = luaFileListCache[dir]
  if cached ~= nil then
    return cached
  end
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
  luaFileListCache[dir] = files
  return files
end

local luaScanCache = {}

local function count_newlines(src, a, b)
  if b < a then
    return 0
  end
  local _, count = src:sub(a, b):gsub("\n", "")
  return count
end

local function scan_lua(src)
  local cached = luaScanCache[src]
  if cached ~= nil then
    return cached
  end
  local both = {}
  local noComments = {}
  local literals = {}
  local comments = {}
  local i, n = 1, #src
  local plain = 1
  local line = 1

  local function flush(upto)
    if upto >= plain then
      local text = src:sub(plain, upto)
      both[#both + 1] = text
      noComments[#noComments + 1] = text
      line = line + count_newlines(src, plain, upto)
    end
  end

  while i <= n do
    local b = src:byte(i)
    if b == BYTE_DASH and i < n and src:byte(i + 1) == BYTE_DASH then
      flush(i - 1)
      local eq = src:match("^%-%-%[(=*)%[", i)
      local e
      local isBlock = eq ~= nil
      if isBlock then
        local close = "]" .. eq .. "]"
        local _, found = src:find(close, i + 4 + #eq, true)
        e = found or n
      else
        local nl = src:find("\n", i, true)
        e = nl and (nl - 1) or n
      end
      local raw = src:sub(i, e)
      local startLine = line
      local endLine = line + count_newlines(src, i, e)
      local body = isBlock and raw:gsub("^%-%-%[=*%[", ""):gsub("%]=*%]$", "") or raw
      comments[#comments + 1] = {
        line = startLine,
        endLine = endLine,
        block = isBlock,
        raw = raw,
        text = body,
      }
      line = endLine
      local masked = raw:gsub("[^\n]", " ")
      both[#both + 1] = masked
      noComments[#noComments + 1] = masked
      i = e + 1
      plain = i
    elseif b == BYTE_DQUOTE or b == BYTE_SQUOTE then
      flush(i - 1)
      local j = i + 1
      local closed = false
      while j <= n do
        local sb = src:byte(j)
        if sb == BYTE_BACKSLASH then
          j = j + 2
        elseif sb == b then
          closed = true
          break
        else
          j = j + 1
        end
      end
      if closed then
        literals[#literals + 1] = src:sub(i + 1, j - 1)
      end
      local stop = closed and j or n
      line = line + count_newlines(src, i, stop)
      both[#both + 1] = src:sub(i, stop):gsub("[^\n]", " ")
      noComments[#noComments + 1] = src:sub(i, stop)
      i = stop + 1
      plain = i
    elseif b == BYTE_LBRACKET then
      local eq = src:match("^%[(=*)%[", i)
      if eq ~= nil then
        flush(i - 1)
        local close = "]" .. eq .. "]"
        local s, e = src:find(close, i + 2 + #eq, true)
        if e ~= nil then
          literals[#literals + 1] = src:sub(i + 2 + #eq, s - 1)
        end
        local stop = e or n
        line = line + count_newlines(src, i, stop)
        both[#both + 1] = src:sub(i, stop):gsub("[^\n]", " ")
        noComments[#noComments + 1] = src:sub(i, stop)
        i = stop + 1
        plain = i
      else
        i = i + 1
      end
    else
      i = i + 1
    end
  end
  flush(n)

  local res = {
    code = table.concat(both),
    noComments = table.concat(noComments),
    literals = literals,
    comments = comments,
  }
  luaScanCache[src] = res
  return res
end

local function strip_comments_and_strings(src)
  return scan_lua(src).code
end

local function extract_string_literals(src)
  return scan_lua(src).literals
end

local function strip_comments_only(src)
  return scan_lua(src).noComments
end

local function walk_files_recursive(root, opts)
  opts = opts or {}
  local out = {}
  local function visit(path)
    local attr = lfs.attributes(path)
    if not attr then
      return
    end
    if attr.mode == "file" then
      local name = path:match("[^/]+$")
      if not opts.extension or name:match(opts.extension) then
        if opts.relative_to then
          out[#out + 1] = path:sub(#opts.relative_to + 2)
        else
          out[#out + 1] = path
        end
      end
      return
    end
    if attr.mode ~= "directory" then
      return
    end
    for entry in lfs.dir(path) do
      if entry ~= "." and entry ~= ".." then
        visit(path .. "/" .. entry)
      end
    end
  end
  visit(root)
  table.sort(out)
  return out
end

local function list_lua_files_recursive(root)
  return walk_files_recursive(root, { extension = "%.lua$" })
end

local SANDBOX_LIBRARIES = { "os", "io", "package", "debug" }
local UTF8_BOM = string.char(239, 187, 191)

local function find_sandbox_library_violations(path, src)
  local scanned = scan_lua(src)
  local violations = {}
  for _, lib in ipairs(SANDBOX_LIBRARIES) do
    if scanned.code:find("%f[%w_]" .. lib .. "%s*%.") then
      violations[#violations + 1] = path .. ": 禁止调用沙箱裁剪库 " .. lib
    end
    if scanned.noComments:find('require%s*%(?%s*["\']' .. lib .. '["\']') then
      violations[#violations + 1] = path .. ": 禁止 require 沙箱裁剪库 " .. lib
    end
  end
  return violations
end

local function find_text_format_violations(path, content)
  local violations = {}
  if content:sub(1, 3) == UTF8_BOM then
    violations[#violations + 1] = path .. ": 不得包含 UTF-8 BOM"
  end
  if content:find(string.char(13), 1, true) then
    violations[#violations + 1] = path .. ": 必须使用 LF，不得包含 CR 或 CRLF"
  end
  return violations
end

local LEGACY_LEADERBOARD_STORAGE_SYMBOLS = {
  "OrderedDataStore",
  "GetOrderedDataStore",
  "BOARD_STORE_NAMES",
  "BOARD_FLUSH_INTERVAL",
  "BOARD_FLUSH_TICKS",
  "BOARD_FLUSH_BACKOFF_SECONDS",
  "BOARD_FLUSH_BATCH_SIZE",
  "BOT_KILLS_COUNT_GLOBAL",
  "get_ordered_store",
  "save_board_scores",
  "load_board_top",
  "enableOrderedDataStore",
  "orderedStores",
  "board_tops",
  "board_writes",
  "get_board_writes",
  "set_board_tops",
  "get_board_top_reads",
  "set_save_board_scores",
}

local function find_legacy_leaderboard_storage_violations(path, src)
  local scanned = scan_lua(src)
  local violations = {}
  for _, symbol in ipairs(LEGACY_LEADERBOARD_STORAGE_SYMBOLS) do
    local pattern = "%f[%w_]" .. symbol .. "%f[^%w_]"
    if scanned.code:find(pattern) then
      violations[#violations + 1] = path .. ": 禁止旧 OrderedDataStore 全服榜符号回流: " .. symbol
    end
  end
  return violations
end

local function is_text_format_path(path)
  return path == ".busted"
    or path == ".luacheckrc"
    or path:match("%.lua$") ~= nil
    or path:match("%.md$") ~= nil
    or path:match("%.json$") ~= nil
end

local function should_scan_text_format(path)
  return is_text_format_path(path)
    and not path:match("^server/_trigger/")
    and not path:match("/packages/")
end

local function collect_text_format_files()
  local files = {}
  for _, root in ipairs({ "common", "server", "client", "tests", "tools", "docs", "data" }) do
    for _, path in ipairs(walk_files_recursive(root)) do
      if should_scan_text_format(path) then
        files[#files + 1] = path
      end
    end
  end
  for entry in lfs.dir(".") do
    if entry ~= "." and entry ~= ".." then
      local attr = lfs.attributes(entry)
      if attr and attr.mode == "file" and should_scan_text_format(entry) then
        files[#files + 1] = entry
      end
    end
  end
  table.sort(files)
  return files
end

local function collect_first_party_lua_files()
  local files = {}
  for _, root in ipairs({ "common", "server", "client", "tests", "tools" }) do
    for _, path in ipairs(list_lua_files_recursive(root)) do
      if not path:match("/packages/") and not path:match("^server/_trigger/") then
        files[#files + 1] = path
      end
    end
  end
  table.sort(files)
  return files
end

local function parse_glossary_terms(glossaryText)
  local approved = {}
  local approvedSeen = {}
  local avoid = {}
  local avoidSeen = {}
  for line in (glossaryText or ""):gmatch("[^\n]+") do
    for term in line:gmatch("%*%*(.-)%*%*") do
      local cleaned = term:gsub("（.-）", ""):gsub("^%s+", ""):gsub("%s+$", "")
      if #cleaned > 0 and not approvedSeen[cleaned] then
        approvedSeen[cleaned] = true
        approved[#approved + 1] = cleaned
      end
    end
    local rest = line:match("_Avoid_%s*[:：](.*)$")
    if rest then
      rest = rest:gsub("（.-）", "")
      rest = rest:gsub("、", "\1"):gsub("，", "\1"):gsub(",", "\1"):gsub("/", "\1")
      for term in rest:gmatch("[^\1]+") do
        local cleaned = term:gsub("^%s+", ""):gsub("%s+$", "")
        if #cleaned > 0 and not avoidSeen[cleaned] then
          avoidSeen[cleaned] = true
          avoid[#avoid + 1] = cleaned
        end
      end
    end
  end
  table.sort(approved, function(a, b)
    if #a == #b then
      return a < b
    end
    return #a > #b
  end)
  table.sort(avoid)
  return approved, avoid
end

local function find_glossary_avoid_hits(text, approved, avoid)
  local approvedRanges = {}
  for _, term in ipairs(approved) do
    local init = 1
    while true do
      local s, e = text:find(term, init, true)
      if not s then
        break
      end
      approvedRanges[#approvedRanges + 1] = { s, e }
      init = s + 1
    end
  end

  local hits = {}
  for _, term in ipairs(avoid) do
    local init = 1
    while true do
      local s, e = text:find(term, init, true)
      if not s then
        break
      end
      local nestedInApproved = false
      for _, range in ipairs(approvedRanges) do
        if range[1] <= s and range[2] >= e then
          nestedInApproved = true
          break
        end
      end
      if not nestedInApproved then
        hits[#hits + 1] = term
        break
      end
      init = s + 1
    end
  end
  return hits
end

local function extract_test_titles(src)
  local code = strip_comments_and_strings(src)
  local titles = {}
  for _, kw in ipairs({ "describe", "it" }) do
    local init = 1
    while true do
      local s, parenPos = code:find("%f[%w_]" .. kw .. "%s*%(", init)
      if not s then
        break
      end
      local _, wsEnd = src:find("^%s*", parenPos + 1)
      local pos = (wsEnd or parenPos) + 1
      local ch = src:byte(pos)
      if ch == BYTE_DQUOTE or ch == BYTE_SQUOTE then
        local j = pos + 1
        local closed = false
        while j <= #src do
          local sb = src:byte(j)
          if sb == BYTE_BACKSLASH then
            j = j + 2
          elseif sb == ch then
            closed = true
            break
          else
            j = j + 1
          end
        end
        if closed then
          titles[#titles + 1] = {
            line = 1 + count_newlines(src, 1, pos),
            title = src:sub(pos + 1, j - 1),
          }
          init = j + 1
        else
          init = pos + 1
        end
      else
        local eq = src:match("^%[(=*)%[", pos)
        if eq ~= nil then
          local close = "]" .. eq .. "]"
          local cs, ce = src:find(close, pos + 2 + #eq, true)
          if ce then
            titles[#titles + 1] = {
              line = 1 + count_newlines(src, 1, pos),
              title = src:sub(pos + 2 + #eq, cs - 1),
            }
            init = ce + 1
          else
            init = pos + 1
          end
        else
          init = pos
        end
      end
    end
  end
  table.sort(titles, function(a, b)
    return a.line < b.line
  end)
  return titles
end

local function find_glossary_comment_violations(path, src, approved, avoid)
  local violations = {}
  for _, c in ipairs(scan_lua(src).comments) do
    local hits = find_glossary_avoid_hits(c.text, approved, avoid)
    if #hits > 0 then
      violations[#violations + 1] = string.format(
        "%s:%d: 注释包含 GLOSSARY 禁用词 [%s]",
        path,
        c.line,
        table.concat(hits, ", ")
      )
    end
  end
  return violations
end

local function find_glossary_title_violations(path, src, approved, avoid)
  local violations = {}
  for _, item in ipairs(extract_test_titles(src)) do
    local hits = find_glossary_avoid_hits(item.title, approved, avoid)
    if #hits > 0 then
      violations[#violations + 1] = string.format(
        "%s:%d: 测试标题包含 GLOSSARY 禁用词 [%s]",
        path,
        item.line,
        table.concat(hits, ", ")
      )
    end
  end
  return violations
end

local function is_comment_directive(raw)
  local trimmed = raw:gsub("^%s+", "")
  return trimmed:match("^%-%-%-+%s*@") ~= nil
    or trimmed:match("^%-%-%s*luacheck:") ~= nil
end

local function has_cjk_utf8(text)
  return text:find("[\228-\233][\128-\191][\128-\191]") ~= nil
end

local function find_comment_language_violations(path, src)
  local comments = scan_lua(src).comments
  local blocks = {}
  for _, c in ipairs(comments) do
    if not is_comment_directive(c.raw) then
      local prev = blocks[#blocks]
      if prev and (not prev.block) and (not c.block) and c.line == prev.endLine + 1 then
        prev.endLine = c.endLine
        prev.texts[#prev.texts + 1] = c.text
      else
        blocks[#blocks + 1] = {
          line = c.line,
          endLine = c.endLine,
          block = c.block,
          texts = { c.text },
        }
      end
    end
  end

  local violations = {}
  for _, blk in ipairs(blocks) do
    local combined = table.concat(blk.texts, "\n"):gsub("^%s+", ""):gsub("%s+$", "")
    if #combined > 0 and (not has_cjk_utf8(combined)) and combined:match("%a%a%a") then
      violations[#violations + 1] = string.format("%s:%d: 注释须使用中文", path, blk.line)
    end
  end
  return violations
end

local function is_legacy_scan_text(path)
  return path:match("%.lua$") or path:match("%.md$") or path:match("%.json$") or path:match("%.txt$")
end

local LEGACY_SCAN_EXCLUDED = {
  ["tests/native/repo_contracts_test.lua"] = true,
  ["tests/support/adapter_migration_fixture.lua"] = true,
}
local LEGACY_SCAN_ROOTS = { "common", "server", "client", "tests", "tools", "docs" }

local function collect_legacy_scan_files()
  if legacyScanFilesCache ~= nil then
    return legacyScanFilesCache
  end
  local files = {}
  for _, root in ipairs(LEGACY_SCAN_ROOTS) do
    for _, path in ipairs(walk_files_recursive(root)) do
      if not LEGACY_SCAN_EXCLUDED[path] and is_legacy_scan_text(path) then
        files[#files + 1] = path
      end
    end
  end
  for entry in lfs.dir(".") do
    if entry ~= "." and entry ~= ".." and entry:match("%.md$") then
      files[#files + 1] = entry
    end
  end
  table.sort(files)
  legacyScanFilesCache = files
  return files
end

local function assert_legacy_adapter_absent(label, legacyPaths, legacyNames)
  for _, path in ipairs(legacyPaths) do
    assert.is_nil(lfs.attributes(path), label .. " 文件不得残留: " .. path)
  end
  local hits = {}
  for _, path in ipairs(collect_legacy_scan_files()) do
    local content = read_text(path)
    for _, legacy in ipairs(legacyNames) do
      if content:find(legacy, 1, true) then
        hits[#hits + 1] = path .. ": " .. legacy
      end
    end
  end
  assert.are.same({}, hits, label .. "旧命名不得残留于源码、测试或文档")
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
    local engineGlobals = {
      "World", "Game", "game", "RunService", "Players", "PhysicsService",
      "DataStoreService", "CommodityService", "EggyUI", "Vector3", "CFrame",
      "Color3", "Enums", "RemoteEvent", "RaycastParams",
    }
    local violations = {}

    local function check_no_engine_globals(path, code)
      for _, g in ipairs(engineGlobals) do
        if code:find(g, 1, true) then
          for pre in code:gmatch("([^%w_%.])" .. g .. "[^%w_]") do
            if pre ~= ":" then
              violations[#violations + 1] = path .. ": forbidden engine global " .. g
              break
            end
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
      if path ~= "server/app/host.lua" then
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
    local is_finite_num = EuiPrimitives.is_finite_number
    for rewardId, spec in pairs(Config.LOOT_DROP_VISUALS) do
      assert_mesh_skin(spec.meshId, spec.skinId, "LootDrop." .. rewardId)
      if spec.offsetY ~= nil then
        assert.is_true(is_finite_num(spec.offsetY) and spec.offsetY >= 0.0, "LootDrop." .. rewardId .. " invalid offsetY")
      end
      if spec.rotationOffset ~= nil then
        assert.is_table(spec.rotationOffset, "LootDrop." .. rewardId .. " rotationOffset must be table")
        assert.is_true(is_finite_num(spec.rotationOffset.x) and is_finite_num(spec.rotationOffset.y) and is_finite_num(spec.rotationOffset.z),
          "LootDrop." .. rewardId .. " rotationOffset must have finite x/y/z")
      end
      if spec.pivotOffset ~= nil then
        assert.is_table(spec.pivotOffset, "LootDrop." .. rewardId .. " pivotOffset must be table")
        assert.is_true(is_finite_num(spec.pivotOffset.x) and is_finite_num(spec.pivotOffset.y) and is_finite_num(spec.pivotOffset.z),
          "LootDrop." .. rewardId .. " pivotOffset must have finite x/y/z")
      end
    end
    local mhCfg = Config.LOOT_DROP_VISUALS.max_health
    assert.is_true(Protocol.is_nonzero_vec3(mhCfg.rotationOffset), "max_health must define non-zero rotationOffset to stand upright")
    assert.is_true(type(mhCfg.offsetY) == "number" and mhCfg.offsetY > 0.0, "max_health must define positive offsetY")
    assert.is_true(type(Config.LOOT_DROP_VISUALS.Snowball.offsetY) == "number" and Config.LOOT_DROP_VISUALS.Snowball.offsetY > 0.0,
      "Snowball must define positive offsetY to avoid ground penetration")
    for itemId, spec in pairs(VisualAssets.HELD_ITEM_VISUALS) do
      assert_mesh_skin(spec.meshId, spec.skinId, "HeldItem." .. itemId)
    end

    local function check_fx_entry(entry, label)
      if entry.effectId then
        assert.is_not_nil(entry.effectId:match("^official://effect/%d+$"), label .. " bad effectId")
      end
      if entry.victimEffectId then
        assert.is_not_nil(entry.victimEffectId:match("^official://effect/%d+$"), label .. " bad victimEffectId")
      end
      if entry.trailEffectId then
        assert.is_not_nil(entry.trailEffectId:match("^official://effect/%d+$"), label .. " bad trailEffectId")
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
      "official://effect/2276", "official://effect/2311",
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

    for _, path in ipairs({
      "client/world_fx/blade_renderer.lua",
      "client/world_fx/visuals_port.lua",
      "client/app/bootstrap.lua",
    }) do
      local code = strip_comments_and_strings(read_text(path))
      assert.is_nil(code:find("SetPosition"), path .. " must use PivotTo for RenderUnit, not SetPosition")
    end

    local visualsRaw = read_text("client/world_fx/visuals_port.lua")
    local visualsStripped = strip_comments_only(visualsRaw)
    local visualsCode = strip_comments_and_strings(visualsRaw)
    assert.is_not_nil(
      visualsStripped:find('CreateUnit%s*%(%s*["\']RenderUnit["\']'),
      "visuals_port.lua must own RenderUnit creation for contract guard"
    )
    assert.is_not_nil(
      visualsCode:find(":PivotTo%s*%("),
      "visuals_port.lua must position RenderUnit via PivotTo"
    )

    local adapterRaw = read_text("client/world_fx/world_adapter.lua")
    local adapterStripped = strip_comments_only(adapterRaw)
    local adapterCode = strip_comments_and_strings(adapterRaw)
    local localPlayerHits = 0
    for _ in adapterCode:gmatch("%.LocalPlayer") do
      localPlayerHits = localPlayerHits + 1
    end
    assert.are.equal(2, localPlayerHits, "world_adapter.lua 仅允许 read_local_player_prop 与 resolve_local_player 读取 .LocalPlayer")
    assert.is_nil(
      adapterStripped:find('safe_get%s*%(%s*Players%s*,%s*["\']LocalPlayer["\']', 1, false)
        and adapterStripped:find('safe_get%s*%(%s*Players%s*,%s*["\']LocalPlayer["\']', (adapterStripped:find('safe_get%s*%(%s*Players%s*,%s*["\']LocalPlayer["\']') or 0) + 1),
      "world_adapter.lua 不得在初始化缓存之外再调用 safe_get(Players, 'LocalPlayer')"
    )

    for _, subPath in ipairs({
      "client/world_fx/adapter_common.lua",
      "client/world_fx/world_port.lua",
      "client/world_fx/visuals_port.lua",
      "client/world_fx/fx_port.lua",
    }) do
      local subRaw = read_text(subPath)
      local subStripped = strip_comments_only(subRaw)
      local subCode = strip_comments_and_strings(subRaw)
      assert.is_nil(subCode:find("%.LocalPlayer"), subPath .. " 不得直接读取 .LocalPlayer")
      assert.is_nil(
        subStripped:find('safe_get%s*%(%s*Players%s*,%s*["\']LocalPlayer["\']'),
        subPath .. " 不得绕过 world_adapter 读取 LocalPlayer"
      )
      if subPath ~= "client/world_fx/visuals_port.lua" then
        assert.is_nil(
          subStripped:find('CreateUnit%s*%(%s*["\']RenderUnit["\']'),
          subPath .. " 不得创建 RenderUnit，RenderUnit 归属 visuals_port.lua"
        )
      end
    end
    assert.is_nil(
      adapterStripped:find('CreateUnit%s*%(%s*["\']RenderUnit["\']'),
      "world_adapter.lua 拆分后不得直接创建 RenderUnit，RenderUnit 归属 visuals_port.lua"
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
    assert.is_nil(disabled.EggyRush)
    assert.is_true(disabled.Dead)
    assert.is_nil(disabled.EggyRoll)
    assert.is_nil(disabled.Jumping)

    assert.is_true(Config.SAFE_HALF_EXTENT < Config.ARENA_HALF_EXTENT)
    assert.is_true(2.0 * (Config.BODY_RADIUS * Config.RED_NAME_SCALE + Config.MAX_BLADE_LENGTH) < Config.GRID_CELL_SIZE)
  end)

  it("工程配置契约：eggy.json / policy.edn / uml-quality.json / .busted / .gitignore / .emmyrc.json 保持自洽", function()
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

    local luacheckrc = read_text(".luacheckrc")
    assert.is_not_nil(luacheckrc:find('std = "lua54"', 1, true), ".luacheckrc 必须固定 std = lua54")
    assert.is_not_nil(luacheckrc:find('"**/packages/**"', 1, true), ".luacheckrc 必须排除第三方 packages")
    assert.is_not_nil(luacheckrc:find('"server/_trigger/**"', 1, true), ".luacheckrc 必须排除编辑器 _trigger")

    local emmy = assert(json.decode(read_text(".emmyrc.json")))
    assert.are.equal("Lua5.4", emmy.runtime.version)
    assert.is_table(emmy.workspace.library)
    for key in pairs(emmy.workspace.library) do
      assert.is_number(key, ".emmyrc.json workspace.library 必须是数组")
    end
    for _, item in ipairs(emmy.workspace.library) do
      assert.is_not_nil(lfs.attributes(item), ".emmyrc.json workspace.library 指向不存在的路径: " .. item)
    end
    local ignoreDir = {}
    for _, item in ipairs(emmy.workspace.ignoreDir) do ignoreDir[item] = true end
    for _, item in ipairs({ "tests", "data", "docs", "tools", "common/packages", "server/_trigger", ".toolcache", "tmp" }) do
      assert.is_true(ignoreDir[item] == true, ".emmyrc.json ignoreDir 缺 " .. item)
    end
    assert.is_nil(ignoreDir["common/test"], ".emmyrc.json ignoreDir 不得引用不存在的 common/test")
    local ignoreGlobs = {}
    for _, item in ipairs(emmy.workspace.ignoreGlobs) do ignoreGlobs[item] = true end
    for _, item in ipairs({ "EggyEditorAPI.lua", "tests/**", "common/packages/**", "**/_trigger/**", "tools/**", "data/**", "docs/**" }) do
      assert.is_true(ignoreGlobs[item] == true, ".emmyrc.json ignoreGlobs 缺 " .. item)
    end
    assert.is_nil(ignoreGlobs["common/test/**"], ".emmyrc.json ignoreGlobs 不得引用不存在的 common/test")

    local emmyBaseline = read_text("tools/emmylua_baseline.txt")
    assert.are.equal("--", emmyBaseline:sub(1, 2), "emmylua_baseline.txt 应以说明注释开头")
    assert.is_nil(emmyBaseline:find("ADR%-0038"), "emmylua_baseline.txt 不得残留跨仓决策编号")
  end)

  it("道具跨端对齐、客户端独占资产剥离与协议 Seam 单一真源契约", function()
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
    assert.is_nil(Protocol.compose_fresnel_mode, "禁止在菲涅尔级联层之外保留 compose_fresnel_mode 无条件覆盖")
    local PresentationRules = require("common.protocol.api").PresentationRules
    assert.is_table(PresentationRules)
    assert.is_table(PresentationRules.CHANNELS)
    assert.is_table(PresentationRules.FRESNEL_CASCADE_LAYERS)
    assert.is_table(PresentationRules.CUE_RULES)
    assert.is_table(PresentationRules.FOLLOWED_FX_RULES)
    assert.is_table(PresentationRules.CONFLICT_MATRIX)
    for _, chName in ipairs({
      "fresnel", "blade_visual", "followed_particles", "burst_particles",
      "overhead_badges", "hud_capsules", "audio", "trauma_hitstop",
    }) do
      assert.is_table(PresentationRules.CHANNELS[chName], "PresentationRules.CHANNELS 缺少通道: " .. chName)
    end
    assert.is_nil(Protocol.build_respawn_hud_memo, "复活商城 UI 投影指纹不属双端协议，须归 client.ui_kit")
    local RespawnHudMemo = require("client.ui_kit.api").RespawnHudMemo
    assert.is_table(RespawnHudMemo)
    assert.is_function(RespawnHudMemo.build)
    for _, memoPath in ipairs({ "client/hud/hud_controller.lua", "client/menus/ui_respawn_shop_view.lua" }) do
      local memoCode = strip_comments_only(read_text(memoPath))
      assert.is_nil(memoCode:match("local%s+function%s+build_respawn_hud_memo"), "复活商城投影指纹禁止客户端局部副本回流: " .. memoPath)
      assert.is_nil(memoCode:match("local%s+function%s+default_respawn_hud_memo"), "复活商城投影指纹禁止客户端局部副本回流: " .. memoPath)
      assert.is_nil(memoCode:match("respawn_hud_memo"), "复活商城投影指纹禁止残留转发或注入钩子: " .. memoPath)
    end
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
      "client/hud/hud_tutorial_section.lua",
      "client/hud/hud_skill_section.lua",
    }) do
      local code = strip_comments_only(read_text(path))
      for _, tbl in ipairs({ "UPGRADE_LABELS", "HELD_ITEM_LABELS", "HELD_CAST_TIPS", "CONTROL_TIPS" }) do
        assert.is_nil(code:match("local%s+" .. tbl .. "%s*=%s*{"), path .. " must import " .. tbl .. " from UiStyle")
      end
    end
  end)

  it("信息隐藏契约：深模块 api.lua 严格表面白名单与同层单向依赖禁令", function()
    local function sorted_keys(tbl)
      local keys = {}
      for k in pairs(tbl) do
        keys[#keys + 1] = k
      end
      table.sort(keys)
      return keys
    end

    local AiBotsApi = require("server.ai_bots.api")
    assert.is_table(AiBotsApi.BotManager)
    assert.is_function(AiBotsApi.new)
    assert.are.same({ "BotManager", "new" }, sorted_keys(AiBotsApi))

    local aiStageFiles = {
      "server/ai_bots/ai_perception.lua",
      "server/ai_bots/ai_intent_scorer.lua",
      "server/ai_bots/ai_steering.lua",
      "server/ai_bots/ai_item_policy.lua",
      "server/ai_bots/ai_skill_policy.lua",
    }
    local forbiddenStageDeps = {
      ["server.ai_bots.arena_bot_brain"] = true,
      ["server.ai_bots.bot_manager"] = true,
      ["server.ai_bots.ai_perception"] = true,
      ["server.ai_bots.ai_intent_scorer"] = true,
      ["server.ai_bots.ai_steering"] = true,
      ["server.ai_bots.ai_item_policy"] = true,
      ["server.ai_bots.ai_skill_policy"] = true,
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
    assert.are.same({ "Arena", "new" }, sorted_keys(CombatArenaApi))
    assert.is_function(Stats.count_alive_blades)
    assert.is_function(Stats.has_temp_speed_mod)

    local arenaPublicMethods = {}
    for k, v in pairs(CombatArenaApi.Arena) do
      if k ~= "__index" and type(v) == "function" then
        arenaPublicMethods[#arenaPublicMethods + 1] = k
      end
    end
    table.sort(arenaPublicMethods)
    assert.are.same({
      "clear_gm_ice",
      "clear_pending_kill_drops",
      "clear_player",
      "clear_players",
      "collect_drop_ids",
      "expire_drops",
      "get_drop_count",
      "get_drop_view",
      "get_ice_count",
      "get_ice_view",
      "has_drops",
      "has_ice_blocks",
      "new",
      "pick_spawn_position",
      "remove_drop",
      "remove_tutorial_targets",
      "spawn_drop",
      "spawn_gm_ice",
      "spawn_ice_drop",
      "spawn_kill_drops",
      "spawn_tutorial_drop",
      "spawn_tutorial_ice",
      "step_ice_combat",
      "step_ice_refill",
      "step_pending_kill_drops",
      "step_pickups",
      "step_pvp",
    }, arenaPublicMethods, "Arena 公开方法表面须收敛为高阶战场步进、高阶掉落生成、受控 GM 操作与只读视图查询")
    for _, forbiddenMethod in ipairs({
      "tick_ice_refill",
      "target_ice_count",
      "recycle_idle_ice",
      "refill_ice",
      "roll_ice_drop",
      "build_ice_drop_spec",
      "build_kill_drop_specs",
    }) do
      assert.is_nil(
        CombatArenaApi.Arena[forbiddenMethod],
        "Arena 禁止重新暴露已收敛的低阶过程方法: " .. forbiddenMethod
      )
    end

    local ServerAppApi = require("server.app.api")
    assert.is_table(ServerAppApi.Runtime)
    assert.is_table(ServerAppApi.Host)
    assert.is_function(ServerAppApi.start)
    assert.are.same({ "Host", "Runtime", "start" }, sorted_keys(ServerAppApi))
    assert.is_nil(ServerAppApi.SeHost, "服务端门面不得保留旧宿主别名")
    assert.are.same({ "create", "start" }, sorted_keys(ServerAppApi.Host))

    local HostTestEnv = require("tests.support.host_test_env")
    local FakeHost = require("tests.support.fake_host")
    local hostEnv = HostTestEnv.create()
    local serverHost = ServerAppApi.Host.create(hostEnv)
    local expectedServerPorts = { "clock", "net", "platform", "storage", "world" }
    assert.is_nil(getmetatable(serverHost), "Host 返回的宿主端口表不得挂载隐式 metatable")
    assert.are.same(
      expectedServerPorts,
      sorted_keys(serverHost),
      "Host.create 返回的服务端宿主实例顶层仅允许暴露 clock/world/net/storage/platform 五个领域子端口"
    )
    assert.is_nil(serverHost._trackedPlayers, "Host 返回宿主表不得泄露内部跟踪表 _trackedPlayers")
    assert.is_nil(serverHost._trackedChars, "Host 返回宿主表不得泄露内部跟踪表 _trackedChars")
    assert.is_function(serverHost.world.set_climb_enabled, "ADR-0003: world 子端口须保留按单位动态开关攀爬 set_climb_enabled")
    assert.is_function(serverHost.world.roll_player, "ADR-0003: world 子端口须保留触发翻滚 roll_player")

    local fakeCtrl = FakeHost.new()
    local fakePorts = fakeCtrl.ports
    assert.is_table(fakePorts, "FakeHost 须通过 .ports 显式暴露传入 Runtime 的纯宿主端口对象")
    assert.is_nil(getmetatable(fakePorts), "FakeHost.ports 不得挂载 metatable 或隐藏扁平别名")
    assert.is_nil(getmetatable(fakeCtrl), "FakeHost 测试控制句柄不得保留过渡期扁平别名 metatable")
    assert.are.same(
      expectedServerPorts,
      sorted_keys(fakePorts),
      "FakeHost.ports 顶层仅允许暴露 clock/world/net/storage/platform 五个领域子端口，不得混入任何测试辅助方法"
    )
    assert.is_nil(fakePorts.step_physics, "测试仿真步进 step_physics 不得混入纯宿主端口对象 FakeHost.ports")
    assert.is_function(fakeCtrl.step_physics, "测试仿真步进 step_physics 须归属 FakeHost 测试控制句柄")
    assert.has_error(function()
      ServerAppApi.Runtime.new(fakeCtrl)
    end, "Runtime.new 需要按 clock/world/net/storage/platform 分组的服务端宿主")
    assert.is_table(ServerAppApi.Runtime.new(fakePorts))

    for _, subPort in ipairs(expectedServerPorts) do
      assert.is_nil(
        fakeCtrl[subPort],
        "FakeHost 测试控制句柄顶层不得重复挂载子端口 " .. subPort .. "（防止误将控制句柄当作宿主端口传入 Runtime）"
      )
      assert.is_table(serverHost[subPort], "Host 缺失领域子端口: " .. subPort)
      assert.is_table(fakePorts[subPort], "FakeHost.ports 缺失领域子端口: " .. subPort)
      local hostMethods = sorted_keys(serverHost[subPort])
      local fakeMethods = sorted_keys(fakePorts[subPort])
      assert.are.same(
        hostMethods,
        fakeMethods,
        "Host 与 FakeHost.ports 的 " .. subPort .. " 端口方法集合须 100% 同构"
      )
      for _, methodName in ipairs(hostMethods) do
        assert.is_function(serverHost[subPort][methodName], "Host." .. subPort .. "." .. methodName .. " 须为函数")
        assert.is_function(fakePorts[subPort][methodName], "FakeHost.ports." .. subPort .. "." .. methodName .. " 须为函数")
        assert.is_nil(fakePorts[methodName], "FakeHost.ports 禁止暴露旧扁平宿主方法别名: " .. methodName)
        assert.is_nil(fakeCtrl[methodName], "FakeHost 测试控制句柄禁止暴露旧扁平宿主方法别名: " .. methodName)
      end
    end
    local expectedStorageMethods = {
      "fetch_embed_rank",
      "fetch_embed_rank_async",
      "load_perm",
      "load_player_archives",
      "resolve_archive_id",
      "resolve_display_name",
      "resolve_display_name_async",
      "save_perm",
      "save_player_archives",
      "save_player_archives_async",
    }
    assert.are.same(
      expectedStorageMethods,
      sorted_keys(serverHost.storage),
      "Host.storage 仅允许暴露宿主自定义存档、内嵌榜与永久存档窄端口，旧 OrderedDataStore 全服榜端口须已移除"
    )
    assert.are.same(
      expectedStorageMethods,
      sorted_keys(fakePorts.storage),
      "FakeHost.ports.storage 须与 Host.storage 端口 100% 同构且不含旧 OrderedDataStore 全服榜残留"
    )

    local runtimePublicMethods = {}
    for k, v in pairs(ServerAppApi.Runtime) do
      if k ~= "__index" and type(v) == "function" then
        runtimePublicMethods[#runtimePublicMethods + 1] = k
      end
    end
    table.sort(runtimePublicMethods)
    assert.are.same({
      "get_player_snapshot",
      "get_room_snapshot",
      "new",
      "on_close",
      "on_gm_command",
      "on_intent",
      "on_player_join",
      "on_player_leave",
      "on_purchase_completed",
      "on_step",
      "spawn_bot",
    }, runtimePublicMethods, "Runtime 公开方法表面须严格收敛为 8 房间生命周期/事件入口 + 2 只读快照 + spawn_bot")
    assert.are.same(
      {
        "__index",
        "get_player_snapshot",
        "get_room_snapshot",
        "new",
        "on_close",
        "on_gm_command",
        "on_intent",
        "on_player_join",
        "on_player_leave",
        "on_purchase_completed",
        "on_step",
        "spawn_bot",
      },
      sorted_keys(ServerAppApi.Runtime),
      "Runtime 表不得挂出除 __index 与 11 个白名单方法外的任何公开字段"
    )
    for _, removedMethod in ipairs({
      "get_real_player_count",
      "set_ai_enabled",
      "clear_all_bots",
      "get_server_time",
      "get_drop_grid",
      "get_room_leaderboard",
      "spawn_bot_entity",
      "despawn_bot_entity",
      "remove_bot",
      "flush_leaderboards",
      "get_tick",
      "get_player",
      "get_player_count",
      "get_bot_count",
      "get_dummy_count",
      "get_ice_blocks",
      "get_ice_block_count",
      "get_world_drops",
      "get_world_drop_count",
      "get_leader_user_id",
      "sync_player",
      "respawn_player",
      "set_ai_target_population",
      "_step_tick",
    }) do
      assert.is_nil(
        ServerAppApi.Runtime[removedMethod],
        "Runtime 禁止重新暴露已移除的僵尸方法、细粒度探针、多余转发或内部函数: " .. removedMethod
      )
    end
    local serverAppApiSrc = strip_comments_only(read_text("server/app/api.lua"))
    for _, privateMod in ipairs({
      "server.app.room_snapshot",
      "server.app.subsystem_ports",
      "server.app.session_lifecycle",
      "server.app.combat_settlement",
      "server.app.sync_broadcast",
    }) do
      assert.is_nil(
        serverAppApiSrc:match('require%s*%(?%s*["\']' .. privateMod:gsub("%.", "%%.") .. '["\']'),
        "server/app/api.lua 不得直接引用或导出内部协作单元: " .. privateMod
      )
    end

    local WorldFxApi = require("client.world_fx.api")
    assert.are.same({ "BladeRenderer", "FxPlayer", "LeaderTracker", "WorldAdapter" }, sorted_keys(WorldFxApi))
    assert.is_nil(WorldFxApi.SeWorldAdapter)

    local WorldAdapter = WorldFxApi.WorldAdapter
    assert.are.same(
      { "ATTR_KEYS", "new" },
      sorted_keys(WorldAdapter),
      "WorldAdapter 模块静态表面仅允许导出 ATTR_KEYS 与 new，UI/商城/Studio/环境辅助须归属 client/app/platform_host.lua"
    )

    local ClientAppApi = require("client.app.api")
    assert.are.same(
      { "Bootstrap", "start" },
      sorted_keys(ClientAppApi),
      "client.app.api 模块门面仅允许导出 Bootstrap 与 start，PlatformHost 须下沉为模块内部私有单元"
    )
    assert.is_table(ClientAppApi.Bootstrap)
    assert.is_function(ClientAppApi.start)
    assert.is_nil(ClientAppApi.PlatformHost)
    assert.is_nil(ClientAppApi.SePlatformHost)

    assert_legacy_adapter_absent(
      "旧客户端适配器",
      AdapterMigration.legacy_paths("client"),
      AdapterMigration.legacy_names("client")
    )

    local clientAppApiSrc = strip_comments_only(read_text("client/app/api.lua"))
    assert.is_nil(
      clientAppApiSrc:match('require%s*%(?%s*["\']client%.app%.platform_host["\']'),
      "client/app/api.lua 不得引用或导出内部私有单元 client.app.platform_host"
    )

    local probeAdapter = WorldAdapter.new({ env = {}, isStudio = false })
    assert.are.same(
      { "destroy", "fx", "visuals", "world" },
      sorted_keys(probeAdapter),
      "WorldAdapter 实例顶层仅允许暴露 world/visuals/fx/destroy 收窄端口，禁止平铺低阶原语、_tree 或 prompt_goods"
    )
    assert.is_table(probeAdapter.world)
    assert.is_table(probeAdapter.visuals)
    assert.is_table(probeAdapter.fx)

    local MemoryWorldFxAdapter = require("tests.support.memory_world_fx_adapter")
    local memAdapter = MemoryWorldFxAdapter.new()
    for _, subPort in ipairs({ "world", "visuals", "fx" }) do
      assert.are.same(
        sorted_keys(probeAdapter[subPort]),
        sorted_keys(memAdapter[subPort]),
        "WorldAdapter 与 MemoryWorldFxAdapter 的 " .. subPort .. " 端口方法集合须严格一致"
      )
    end
    memAdapter.destroy()
    probeAdapter.destroy()

    local platformHostSrc = strip_comments_only(read_text("client/app/platform_host.lua"))
    assert.is_nil(
      platformHostSrc:match('require%s*%(?%s*["\']client%.app%.bootstrap["\']'),
      "client/app/platform_host.lua 不得反向 require client.app.bootstrap"
    )
    assert.is_nil(
      platformHostSrc:match('require%s*%(?%s*["\']client%.world_fx'),
      "client/app/platform_host.lua 不得耦合 client.world_fx"
    )
    assert.is_nil(
      platformHostSrc:match('require%s*%(?%s*["\']common%.packages%.spoke'),
      "client/app/platform_host.lua 不得引入 common.packages.spoke"
    )

    local PlatformHostInternal = require("client.app.platform_host")
    for _, forbiddenHelper in ipairs({ "safe_get", "safe_set", "get_service_safe", "is_object_like" }) do
      assert.is_nil(
        PlatformHostInternal[forbiddenHelper],
        "client/app/platform_host.lua 不得对外暴露底层防御辅助函数: " .. forbiddenHelper
      )
    end
    for _, unitTestPath in ipairs(list_lua_files("tests/unit/blade100")) do
      local unitSrc = strip_comments_only(read_text(unitTestPath))
      assert.is_nil(
        unitSrc:match('require%s*%(?%s*["\']client%.app%.platform_host["\']'),
        unitTestPath .. " 不得绕过 client.app.api 直接测试内部私有单元 client.app.platform_host，须经 Bootstrap Seam 验证"
      )
    end

    local HudApi = require("client.hud.api")
    assert.are.same({ "HudController", "SessionUiTips", "UiHudView" }, sorted_keys(HudApi))

    assert.are.same(
      {
        "__index",
        "cancel_paid_respawn",
        "destroy",
        "is_combat_hud_suppressed",
        "new",
        "on_detail_goods_changed",
        "on_fx_message",
        "on_state_message",
        "request_buy_shop_item",
        "request_paid_respawn",
        "request_relearn_tutorial",
        "request_skip_tutorial",
        "request_use_blade_defense",
        "request_use_blade_expand",
        "request_use_held_item",
        "set_leaderboard_open",
        "set_local_user_id",
        "step",
        "step_frame",
        "step_time",
      },
      sorted_keys(HudApi.HudController),
      "HudController 公开表面仅允许窄命令/事件入口、生命周期 destroy、同步压制态查询与只读 hud.signals，禁止宽快照或碎片 getter 回流"
    )
    for _, removedGetter in ipairs({
      "get_snapshot",
      "get_signals",
      "get_last_now",
      "get_hud_state",
      "get_blade_mask",
      "get_respawn_state",
      "get_leader_state",
      "get_leaderboards",
      "get_local_user_id",
      "is_leaderboard_open",
      "get_control_status",
      "get_shop_items",
      "get_shop_item",
      "is_shop_item_disabled",
    }) do
      assert.is_nil(
        HudApi.HudController[removedGetter],
        "HudController 禁止回流已移除的宽快照或碎片读模型 getter: " .. removedGetter
      )
    end
    local probeHud = HudApi.HudController.new({ localUserId = "contract_probe" })
    probeHud:on_state_message({
      kind = "hud_stats",
      state = Config.PLAYER_STATE.ALIVE,
      health = 100,
      maxHealth = 100,
      caps = {},
    }, { [Config.ATTRS.MASK] = 1 }, 1.0)
    probeHud:set_leaderboard_open(true)
    probeHud:step(0.1)
    assert.are.same(
      { "signals" },
      sorted_keys(probeHud),
      "HudController 实例仅允许公开只读 signals，不得平铺内部可变状态/State/派生表字段"
    )
    for _, forbiddenField in ipairs({
      "host",
      "hudStats",
      "bladeMask",
      "respawnState",
      "leaderState",
      "leaderboards",
      "localUserId",
      "leaderboardOpen",
      "_leaderboardOpen",
      "_states",
      "_memos",
    }) do
      assert.is_nil(
        probeHud[forbiddenField],
        "HudController 不得在公开实例上暴露内部可变状态字段: " .. forbiddenField
      )
    end
    assert.are.same(
      {
        "bladeMask",
        "combatHudSuppressed",
        "hudStats",
        "hudTimersTick",
        "leaderState",
        "leaderboardOpen",
        "leaderboards",
        "localUserId",
        "respawnHudMemo",
        "respawnState",
        "respawnTick",
        "tutorial",
      },
      sorted_keys(probeHud.signals),
      "HudController.signals 仅允许暴露本局只读信号集合"
    )
    for signalName, signal in pairs(probeHud.signals) do
      assert.are.same(
        { "now", "subscribe", "unsubscribe" },
        sorted_keys(signal),
        "HudController.signals." .. signalName .. " 须为只读信号包装（无 set/update）"
      )
    end
    probeHud:destroy()
    local hudControllerSrc = strip_comments_only(read_text("client/hud/hud_controller.lua"))
    for _, forbidden in ipairs({ "get_snapshot", "on_state_change", "build_snapshot", "emit_state_change" }) do
      assert.is_nil(
        hudControllerSrc:find(forbidden, 1, true),
        "client/hud/hud_controller.lua 不得保留宽快照/宽回调实现: " .. forbidden
      )
    end
    local bootstrapLifecycleSrc = strip_comments_only(read_text("client/app/bootstrap.lua"))
    for _, forbidden in ipairs({
      "HudRev",
      "RespawnRev",
      "LeaderboardsRev",
      "latestLeaderState",
      "on_state_change",
      "get_snapshot",
    }) do
      assert.is_nil(
        bootstrapLifecycleSrc:find(forbidden, 1, true),
        "client/app/bootstrap.lua 不得保留伪响应式计数器、榜首缓存或宽快照协议: " .. forbidden
      )
    end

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
      "client/hud/hud_tutorial_section.lua",
      "client/hud/hud_skill_section.lua",
    }
    local forbiddenHudSectionDeps = {
      ["client.hud.ui_hud_view"] = true,
      ["client.hud.hud_controller"] = true,
      ["client.hud.hud_survival_section"] = true,
      ["client.hud.hud_stats_section"] = true,
      ["client.hud.hud_item_miniboard_section"] = true,
      ["client.hud.hud_feedback_arrow_section"] = true,
      ["client.hud.hud_tutorial_section"] = true,
      ["client.hud.hud_skill_section"] = true,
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

    local UiKitApi = require("client.ui_kit.api")
    assert.are.equal(EuiPrimitives, UiKitApi.EuiPrimitives)
    assert.is_function(EuiPrimitives.compact_font)
    assert.is_function(EuiPrimitives.fit_font)
    assert.is_function(EuiPrimitives.set_rect)
    assert.is_function(EuiPrimitives.relayout_label)
    assert.is_function(EuiPrimitives.relayout_color_btn)
    assert.is_function(EuiPrimitives.relayout_wood_slot)
    assert.is_nil(EuiPrimitives.set_scale, "ADR-0001：EuiPrimitives 不得暴露声明式或容器级 set_scale 快捷入口")

    for _, panelPath in ipairs({
      "client/hud/ui_hud_view.lua",
      "client/hud/hud_survival_section.lua",
      "client/hud/hud_stats_section.lua",
      "client/hud/hud_item_miniboard_section.lua",
      "client/hud/hud_feedback_arrow_section.lua",
      "client/hud/hud_tutorial_section.lua",
      "client/hud/hud_skill_section.lua",
      "client/ui_kit/price_display.lua",
      "client/menus/ui_respawn_shop_view.lua",
      "client/menus/ui_leaderboard_view.lua",
      "client/devtools/gm/ui_gm_panel.lua",
    }) do
      local panelSrc = strip_comments_only(read_text(panelPath))
      assert.is_nil(
        panelSrc:match("AdaptMode"),
        panelPath .. " 违反 ADR-0001：动态节点不得启用声明式 AdaptMode"
      )
    end

    local bootstrapSrc = strip_comments_only(read_text("client/app/bootstrap.lua"))
    assert.is_not_nil(
      bootstrapSrc:match("UiLayout%.Compute"),
      "client/app/bootstrap.lua 须经 client.ui_kit.api 的 UiLayout.Compute 执行全屏布局计算"
    )

    local leaderTrackerSrc = strip_comments_only(read_text("client/world_fx/leader_tracker.lua"))
    for _, forbiddenDep in ipairs({
      'require%s*%(?%s*["\']client%.world_fx%.blade_renderer["\']',
      'require%s*%(?%s*["\']client%.world_fx%.fx_player["\']',
      'require%s*%(?%s*["\']client%.world_fx%.world_adapter["\']',
      'require%s*%(?%s*["\']client%.world_fx%.adapter_common["\']',
      'require%s*%(?%s*["\']client%.world_fx%.world_port["\']',
      'require%s*%(?%s*["\']client%.world_fx%.visuals_port["\']',
      'require%s*%(?%s*["\']client%.world_fx%.fx_port["\']',
    }) do
      assert.is_nil(
        leaderTrackerSrc:match(forbiddenDep),
        "client/world_fx/leader_tracker.lua 不得反向耦合同目录渲染器或 SE 适配器"
      )
    end

    local worldFxApiSrc = strip_comments_only(read_text("client/world_fx/api.lua"))
    for _, privateMod in ipairs({
      "client.world_fx.adapter_common",
      "client.world_fx.world_port",
      "client.world_fx.visuals_port",
      "client.world_fx.fx_port",
    }) do
      assert.is_nil(
        worldFxApiSrc:match('require%s*%(?%s*["\']' .. privateMod:gsub("%.", "%%.") .. '["\']'),
        "client/world_fx/api.lua 不得直接引用 WorldAdapter 内部私有子模块: " .. privateMod
      )
    end

    local adapterCommonSrc = strip_comments_only(read_text("client/world_fx/adapter_common.lua"))
    assert.is_nil(
      adapterCommonSrc:match('require%s*%(?%s*["\']client%.world_fx%.'),
      "client/world_fx/adapter_common.lua 不得依赖任何同目录文件"
    )

    local adapterPortFiles = {
      "client/world_fx/world_port.lua",
      "client/world_fx/visuals_port.lua",
      "client/world_fx/fx_port.lua",
    }
    for _, portPath in ipairs(adapterPortFiles) do
      local portSrc = strip_comments_only(read_text(portPath))
      for mod in portSrc:gmatch('require%s*%(?%s*["\']([^"\']+)["\']%s*%)?') do
        if mod:match("^client%.world_fx%.") then
          assert.are.equal(
            "client.world_fx.adapter_common",
            mod,
            portPath .. " 仅允许依赖 client.world_fx.adapter_common，不得反向或横向依赖 " .. mod
          )
        end
      end
    end

    for _, path in ipairs(list_lua_files("server/app")) do
      if path ~= "server/app/api.lua" and path ~= "server/app/host.lua" and path ~= "server/app/runtime.lua" then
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

  it("全服历史排行旧 OrderedDataStore 端口与配置彻底移除，永久存档 DataStoreService 路径保留", function()
    for _, configKey in ipairs({
      "BOARD_STORE_NAMES",
      "BOARD_FLUSH_INTERVAL",
      "BOARD_FLUSH_TICKS",
      "BOARD_FLUSH_BACKOFF_SECONDS",
      "BOARD_FLUSH_BATCH_SIZE",
      "BOT_KILLS_COUNT_GLOBAL",
    }) do
      assert.is_nil(Config[configKey], "旧 OrderedDataStore 全服榜配置不得回流: " .. configKey)
    end
    assert.are.equal("Blade100_Perm_v2", Config.PERM_STORE_NAME, "永久存档 DataStore 名须保留")
    assert.are.equal("全服击杀数", Config.GLOBAL_ARCHIVE_NAMES.KILL)
    assert.are.equal("全服复活数", Config.GLOBAL_ARCHIVE_NAMES.RESPAWN)
    assert.are.equal(60, Config.GLOBAL_LEADERBOARD_REFRESH_SECONDS)
    assert.is_nil(Config.GLOBAL_LEADERBOARD_REFRESH_TICKS)
    assert.is_nil(Config.GLOBAL_ARCHIVE_FLUSH_MAX_PER_TICK)
    assert.is_number(Config.GLOBAL_ARCHIVE_FLUSH_MAX_PLAYERS_PER_FRAME)
    local storeSrc = strip_comments_only(read_text("server/shop_rank/leaderboard_store.lua"))
    assert.is_not_nil(storeSrc:find("GLOBAL_LEADERBOARD_REFRESH_SECONDS", 1, true))
    assert.is_nil(storeSrc:find("GLOBAL_LEADERBOARD_REFRESH_TICKS", 1, true))

    local HostTestEnv = require("tests.support.host_test_env")
    local FakeHost = require("tests.support.fake_host")
    local ServerAppApi = require("server.app.api")
    local started = ServerAppApi.Host.create(HostTestEnv.create())
    local fakePorts = FakeHost.new().ports
    for _, port in ipairs({
      { name = "Host.storage", storage = started.storage },
      { name = "FakeHost.ports.storage", storage = fakePorts.storage },
    }) do
      for _, legacyMethod in ipairs({
        "load_board_top",
        "save_board_scores",
        "get_ordered_store",
        "get_board_writes",
        "set_board_tops",
        "get_board_top_reads",
        "set_save_board_scores",
      }) do
        assert.is_nil(
          port.storage[legacyMethod],
          port.name .. " 不得重新暴露旧 OrderedDataStore 全服榜端口: " .. legacyMethod
        )
      end
      assert.is_function(port.storage.load_perm, port.name .. " 须保留永久存档读取端口 load_perm")
      assert.is_function(port.storage.save_perm, port.name .. " 须保留永久存档写入端口 save_perm")
    end

    local hostSrc = strip_comments_only(read_text("server/app/host.lua"))
    assert.is_not_nil(hostSrc:find("GetDataStore", 1, true), "永久存档 DataStoreService 路径须保留 GetDataStore")
    assert.is_nil(hostSrc:find("GetOrderedDataStore", 1, true), "真实宿主不得再调用 GetOrderedDataStore")
    assert.is_nil(hostSrc:find("BOARD_STORE_NAMES", 1, true), "真实宿主不得再引用 BOARD_STORE_NAMES")

    local violations = {}
    for _, path in ipairs(collect_first_party_lua_files()) do
      if path ~= "tests/native/repo_contracts_test.lua" then
        for _, message in ipairs(find_legacy_leaderboard_storage_violations(path, read_text(path))) do
          violations[#violations + 1] = message
        end
      end
    end
    table.sort(violations)
    assert.are.same({}, violations, table.concat(violations, "\n"))

    local commentOnly = table.concat({
      "-- OrderedDataStore 仅出现在注释中时不得误报",
      "-- local store = ds:GetOrderedDataStore(Config.BOARD_STORE_NAMES.KILL)",
      "-- local rows = storage.load_board_top('kill', 10)",
    }, string.char(10))
    assert.are.same({}, find_legacy_leaderboard_storage_violations("fixture.lua", commentOnly))

    local realCall = table.concat({
      "local store = ds:GetOrderedDataStore(Config.BOARD_STORE_NAMES.KILL)",
      "local rows = storage.load_board_top('kill', 10)",
    }, string.char(10))
    local realHits = find_legacy_leaderboard_storage_violations("fixture.lua", realCall)
    assert.are.equal(3, #realHits)
    local hitText = table.concat(realHits, "\n")
    assert.is_truthy(hitText:find("GetOrderedDataStore", 1, true))
    assert.is_truthy(hitText:find("BOARD_STORE_NAMES", 1, true))
    assert.is_truthy(hitText:find("load_board_top", 1, true))

    local similarName = table.concat({
      "local MyOrderedDataStoreX = 1",
      "local BoardStoreNamesHelper = 2",
      "return MyOrderedDataStoreX + BoardStoreNamesHelper",
    }, string.char(10))
    assert.are.same({}, find_legacy_leaderboard_storage_violations("fixture.lua", similarName))

    local cleanSample = table.concat({
      "local ds = g:GetService('DataStoreService')",
      "local store = ds:GetDataStore('Blade100_Perm_v2')",
      "return store",
    }, string.char(10))
    assert.are.same({}, find_legacy_leaderboard_storage_violations("fixture.lua", cleanSample))
  end)

  it("adapter 命名契约：旧服务端宿主符号、模块路径与测试替身路径不再存在", function()
    local legacyPaths = AdapterMigration.legacy_paths("server")
    for _, legacyTestPath in ipairs({
      "tests/support/se_host_test_env.lua",
      "tests/unit/blade100/se_host_wiring_test.lua",
      "tests/unit/blade100/se_host_spoke_lifecycle_test.lua",
    }) do
      legacyPaths[#legacyPaths + 1] = legacyTestPath
    end
    assert_legacy_adapter_absent(
      "旧服务端宿主 adapter",
      legacyPaths,
      AdapterMigration.legacy_names("server")
    )
  end)

  it("spoke 供应链与三端依赖边界契约：版本台账、LF 无 BOM、零幽灵文件、仅编排层经 api.lua 引用", function()
    local manifest = assert(json.decode(read_text("docs/spoke_vendor_manifest.json")))
    assert.is_string(manifest.upstream_commit)
    assert.is_not_nil(manifest.upstream_commit:match("^[0-9a-f]+$"))
    assert.are.equal(40, #manifest.upstream_commit)
    assert.are.equal("common/packages/spoke", manifest.package_root)
    assert.are.equal(#manifest.files, manifest.file_count)

    local actualFiles = walk_files_recursive(manifest.package_root, { relative_to = manifest.package_root })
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

    local deployCoreSrc = read_text("tools/deploy_core.lua")
    assert.is_nil(deployCoreSrc:find("%.agents"), "deploy_core 不得包含 .agents")
    assert.is_nil(deployCoreSrc:find("docs"), "deploy_core 不得包含 docs")

    local spoke = require("common.packages.spoke.api")
    assert.is_function(spoke.batch)
    assert.is_table(spoke.SpokeTree)
    assert.is_table(spoke.Dock)
    assert.is_table(spoke.State)
    assert.is_table(spoke.Effect)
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


    local packageRules = {
      spoke = {
        allowedFacade = { ["common.packages.spoke.api"] = true },
        allowedImporters = {
          ["client/app/bootstrap.lua"] = true,
          ["client/hud/hud_controller.lua"] = true,
          ["client/world_fx/world_adapter.lua"] = true,
          ["server/app/host.lua"] = true,
        },
      },
    }
    local importerCount = 0
    for _ in pairs(packageRules.spoke.allowedImporters) do
      importerCount = importerCount + 1
    end
    assert.are.equal(4, importerCount, "spoke 允许导入名单须精确为 4 个模块（仅新增客户端唯一本局响应式状态仓 HudController）")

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
      for _, path in ipairs(list_lua_files_recursive(pkgRoot)) do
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
      "乐园币复活",
      "金豆保级复活",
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

  it("协议到 HudController 字段保真契约：build_respawn_payload 全部核心字段经 on_state_message 不被静默丢弃", function()
    local HudController = require("client.hud.api").HudController
    local Stats = require("common.kernel.api").Stats
    local perm = { lv = 1, cnt = 1, spd = 1, len = 1, move = 1, hp = 1 }
    local run = { lv = 2, cnt = 3, spd = 1, len = 1, move = 2, hp = 1 }
    local payload = Protocol.build_respawn_payload({
      userId = "p1",
      state = Config.PLAYER_STATE.DEAD,
      respawnRemain = 12.0,
      respawnTotal = 20.0,
      respawnCount = 3,
      permRespawnCharmCount = 2,
      permStats = perm,
      runStats = run,
      stats = Stats.compute(perm, run, false, false),
      isPaused = true,
      respawnPaused = true,
      respawnPauseEnd = 50.0,
      deathSnapshot = {
        deathId = "p1#3",
        permStats = perm,
        runStats = run,
        heldItem = "Teleport",
      },
    }, 35.0, { lastMode = Config.RESPAWN_MODE.AUTO })

    local hud = HudController.new({ localUserId = "p1" })
    hud:on_state_message(payload)
    local stored = hud.signals.respawnState:now()
    hud:destroy()

    local missing = {}
    for k, v in pairs(payload) do
      if v ~= nil and stored[k] == nil then
        missing[#missing + 1] = k
      end
    end
    table.sort(missing)
    assert.are.same({}, missing, "HudController:on_state_message 静默丢弃了 respawn_state 字段")
  end)

  it("仓库级旧命名扫描豁免白名单精确锁定 2 项且词法扫描正确屏蔽未闭合块注释", function()
    local excluded = {}
    for path in pairs(LEGACY_SCAN_EXCLUDED) do
      excluded[#excluded + 1] = path
    end
    table.sort(excluded)
    assert.are.same(
      { "tests/native/repo_contracts_test.lua", "tests/support/adapter_migration_fixture.lua" },
      excluded,
      "LEGACY_SCAN_EXCLUDED 必须精确为 2 项：新增整文件豁免须显式审查并锁定"
    )

    local sample = "local a = 1\n--[[ math.random()\nstill comment"
    local scanned = scan_lua(sample)
    assert.are.equal(#sample, #scanned.code)
    assert.are.equal(#sample, #scanned.noComments)
    assert.is_nil(scanned.code:find("math.random", 1, true))
    assert.is_nil(scanned.noComments:find("still comment", 1, true))
  end)

  it("SE 沙箱契约：三端运行时禁止调用被裁剪的标准库", function()
    local files = { "server/main.lua", "client/main.lua" }
    for _, dir in ipairs(moduleDirs) do
      for _, path in ipairs(list_lua_files(dir)) do
        files[#files + 1] = path
      end
    end
    local violations = {}
    for _, path in ipairs(files) do
      for _, message in ipairs(find_sandbox_library_violations(path, read_text(path))) do
        violations[#violations + 1] = message
      end
    end
    table.sort(violations)
    assert.are.same({}, violations)
  end)

  it("文本格式契约：一方 Lua、Markdown 与 JSON 使用 LF 且不含 UTF-8 BOM", function()
    local violations = {}
    for _, path in ipairs(collect_text_format_files()) do
      for _, message in ipairs(find_text_format_violations(path, read_text(path))) do
        violations[#violations + 1] = message
      end
    end
    assert.are.same({}, violations)
  end)

  it("沙箱库与文本格式契约负例自测：屏蔽注释字符串并拦截注入违规", function()
    local sample = table.concat({
      "-- os.time()",
      "local note = 'debug.traceback()'",
      "local a = os.time()",
      "local b = io.open('x')",
      "local c = package.path",
      "local d = debug.traceback()",
      [[local e = require("os")]],
      "local f = require 'io'",
      "return note, a, b, c, d, e, f",
    }, string.char(10))
    local sandboxHits = find_sandbox_library_violations("fixture.lua", sample)
    assert.are.equal(6, #sandboxHits)
    local cleanSample = table.concat({
      "-- os.time()",
      "local note = 'debug.traceback()'",
      "return note",
    }, string.char(10))
    assert.are.same({}, find_sandbox_library_violations("fixture.lua", cleanSample))

    assert.are.same(
      { "fixture.lua: 不得包含 UTF-8 BOM", "fixture.lua: 必须使用 LF，不得包含 CR 或 CRLF" },
      find_text_format_violations("fixture.lua", UTF8_BOM .. "local value = 1" .. string.char(13, 10))
    )
    assert.are.same({}, find_text_format_violations("fixture.lua", "local value = 1" .. string.char(10)))
    assert.is_false(should_scan_text_format("server/_trigger/GlobalVars.lua"))
    assert.is_false(should_scan_text_format("common/packages/spoke/init.lua"))
    assert.is_true(should_scan_text_format("data/OfficialAsset.lua"))
    assert.is_true(should_scan_text_format(".luacheckrc"))
  end)

  it("术语表注释与测试标题契约：一方 Lua 注释及 describe/it 用例名不得包含 GLOSSARY 禁用词", function()
    local approved, avoid = parse_glossary_terms(read_text("GLOSSARY.md"))
    assert.is_true(#approved >= 60, "GLOSSARY 推荐术语解析数量异常: " .. tostring(#approved))
    assert.is_true(#avoid >= 150, "GLOSSARY 禁用术语解析数量异常: " .. tostring(#avoid))

    local violations = {}
    local titleCount = 0
    for _, path in ipairs(collect_first_party_lua_files()) do
      local src = read_text(path)
      for _, msg in ipairs(find_glossary_comment_violations(path, src, approved, avoid)) do
        violations[#violations + 1] = msg
      end
      if path:match("^tests/") then
        titleCount = titleCount + #extract_test_titles(src)
        for _, msg in ipairs(find_glossary_title_violations(path, src, approved, avoid)) do
          violations[#violations + 1] = msg
        end
      end
    end
    assert.is_true(titleCount >= 600, "测试标题提取数量异常偏少: " .. tostring(titleCount))
    assert.are.same({}, violations, table.concat(violations, "\n"))
  end)

  it("一方 Lua 注释语言契约：非指令类注释块须使用中文", function()
    local violations = {}
    for _, path in ipairs(collect_first_party_lua_files()) do
      for _, msg in ipairs(find_comment_language_violations(path, read_text(path))) do
        violations[#violations + 1] = msg
      end
    end
    assert.are.same({}, violations, table.concat(violations, "\n"))
  end)

  it("术语表注释/标题与中文注释契约负例自测：豁免推荐词内部子串并拦截禁用长短语与纯英文注释", function()
    local approved, avoid = parse_glossary_terms(read_text("GLOSSARY.md"))

    local cleanLua = table.concat({
      "-- 传送符落地保护与全碎后重铸倒计时，修复 1 把刀耐久并拾取强化：",
      "--   lua tools/cli.lua test fast -> exit 0",
      "---@param x number",
      "-- luacheck: ignore",
      "describe('免费复活与阵亡快照恢复', function()",
      "  it([[传送符跨断隙与重铸计时]], function() end)",
      "end)",
    }, "\n")
    assert.are.same({}, find_glossary_comment_violations("fixture_test.lua", cleanLua, approved, avoid))
    assert.are.same({}, find_glossary_title_violations("fixture_test.lua", cleanLua, approved, avoid))
    assert.are.same({}, find_comment_language_violations("fixture_test.lua", cleanLua))

    local badGlossaryLua = table.concat({
      "-- 触发" .. "保底" .. "重铸与" .. "灵魂" .. "强化球掉落",
      "describe('测试" .. "死亡" .. "快照', function()",
      "  it('" .. "自动" .. "复活与" .. "传送" .. "冷却', function() end)",
      "end)",
    }, "\n")
    local commentHits = find_glossary_comment_violations("fixture_test.lua", badGlossaryLua, approved, avoid)
    local titleHits = find_glossary_title_violations("fixture_test.lua", badGlossaryLua, approved, avoid)
    assert.are.equal(1, #commentHits)
    assert.are.equal(2, #titleHits)

    local badEnglishCommentLua = table.concat({
      "-- initialize player state before tick",
      "local x = 1",
      "--[[ fallback branch when target is missing ]]",
      "return x",
    }, "\n")
    local langHits = find_comment_language_violations("fixture.lua", badEnglishCommentLua)
    assert.are.equal(2, #langHits)
  end)

end)
