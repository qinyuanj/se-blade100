local dkjson = require("dkjson")
local seam = require("tools.seam")
local plan = require("tools.deploy_plan")

local M = {}

local function editor_cli(exe, ws, args)
  local argv = { exe }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  argv[#argv + 1] = "--workspace"
  argv[#argv + 1] = ws
  return seam.capture({ argv = argv })
end

local function empty_list(value)
  if value == nil or value == dkjson.null then return true end
  return type(value) == "table" and #value == 0
end

local function validate_verdict(out)
  local body = out and out:match("%b{}")
  if not body then return nil, "输出里没有 JSON 对象" end
  local parsed, _, json_err = dkjson.decode(body, 1, nil)
  if type(parsed) ~= "table" then
    return nil, "JSON 解析失败: " .. tostring(json_err)
  end
  if parsed.ok ~= true then return nil, "ok 不是 true" end
  local data = parsed.data
  if type(data) ~= "table" then return nil, "缺 data 对象" end
  if data.valid ~= true then return nil, "data.valid 不是 true" end
  if not empty_list(data.issues) then
    return nil, "data.issues 非空: " .. dkjson.encode(data.issues)
  end
  local meta = parsed.meta
  if not empty_list(type(meta) == "table" and meta.warnings or nil) then
    return nil, "meta.warnings 非空: " .. dkjson.encode(meta.warnings)
  end
  if not empty_list(data.warnings) then
    return nil, "data.warnings 非空: " .. dkjson.encode(data.warnings)
  end
  return true
end

local function parse_changelist(out)
  local line = out:match("changelist:[^\r\n]*")
  if not line then return nil end
  local cl = {}
  for k, v in line:gmatch("([%w%-]+)=(%d+)") do cl[k] = tonumber(v) end
  return cl
end

local function map_only(out, cl)
  local paths = {}
  for line in out:gmatch("[^\r\n]+") do
    local path = line:match("^%s*only%-on%-map%s+(.-)%s*$")
    if path then paths[#paths + 1] = path end
  end
  local expected = cl["only-on-map"] or 0
  if #paths ~= expected then
    return nil, "code diff 的 only-on-map 计数 " .. expected .. " 与逐行清单 " .. #paths
      .. " 条对不上，分不清删除候选，未推送:\n" .. out
  end
  return paths
end

local function split_map_only(paths)
  local owned, foreign = {}, {}
  for _, path in ipairs(paths) do
    local realm = path:match("^([^/]+)/")
    local mine = false
    for _, r in ipairs(plan.REALMS) do
      if realm == r then mine = true end
    end
    if mine then owned[#owned + 1] = path else foreign[#foreign + 1] = path end
  end
  return owned, foreign
end

local function behind_count(cl, owned_map_only)
  return (cl["only-local"] or 0) + (cl["differs"] or 0) + (owned_map_only or 0)
end

local function read_diff(out)
  local cl = parse_changelist(out)
  if not cl then return nil, "读不到 changelist" end
  local paths, err = map_only(out, cl)
  if not paths then return nil, err end
  local owned, foreign = split_map_only(paths)
  return { cl = cl, owned = owned, foreign = foreign }
end

local function deletion_verdict(diff, allow_delete)
  if #diff.owned > 0 and #diff.foreign > 0 then
    return nil, "地图独有文件里三端内 " .. #diff.owned .. " 个、三端外 " .. #diff.foreign
      .. " 个，code push --delete 会把三端外的一并删掉，未推送。三端外: "
      .. table.concat(diff.foreign, ", ")
  end
  if #diff.owned > 0 and not allow_delete then
    return nil, "编辑器地图有 " .. #diff.owned
      .. " 个本地已删除的三端文件；需要 --allow-delete，未推送: "
      .. table.concat(diff.owned, ", ")
  end
  return true
end

function M.preflight(ws, opts)
  opts = opts or {}
  ws = seam.normalize(ws)
  local exe = seam.editor_cli()
  if not exe or not seam.exists(exe) then return true, "missing-editor-cli" end
  if not seam.exists(ws .. "/eggy.json") then return true, "missing-eggy-json" end

  local _, out = editor_cli(exe, ws, { "code", "diff" })
  if not parse_changelist(out) then return true, "map-not-open" end
  if out:find("channel=offline", 1, true) then return true, "map-offline" end
  local diff, err = read_diff(out)
  if not diff then return nil, err end
  return deletion_verdict(diff, opts.allow_delete == true)
end

local function skipped(reason, message)
  print(message)
  return true, reason
end

function M.run(ws, opts)
  opts = opts or {}
  ws = seam.normalize(ws)
  local exe, err = seam.editor_cli()
  if not exe then
    return skipped("missing-editor-cli", "编辑器收尾跳过: 找不到 editor-cli.exe（" .. tostring(err) .. "）")
  end
  if not seam.exists(exe) then
    return skipped("missing-editor-cli", "编辑器收尾跳过: 未找到 editor-cli.exe（" .. exe .. "）")
  end
  if not seam.exists(ws .. "/eggy.json") then
    return skipped("missing-eggy-json",
      "编辑器收尾跳过: 宿主目录没有 eggy.json（" .. ws .. " 不是编辑器绑定的 Lua 工程）")
  end

  local code, out = editor_cli(exe, ws, { "code", "validate", "--strict", "--json" })
  local verdict, why = validate_verdict(out)
  if not verdict then
    return nil, "code validate --strict 未通过（退出码 " .. tostring(code) .. "）："
      .. tostring(why) .. "\n" .. out
  end
  print("validate: OK")

  code, out = editor_cli(exe, ws, { "code", "diff" })
  if not parse_changelist(out) then
    return skipped("map-not-open", "编辑器未打开该地图（diff 给不出 changelist），未校验编辑器内代码"
      .. "（磁盘已是最新）")
  end
  if out:find("channel=offline", 1, true) then
    return skipped("map-offline", "编辑器没开该地图（diff 走的是离线地图目录），未校验编辑器内代码"
      .. "（磁盘已是最新）")
  end
  local d, derr = read_diff(out)
  if not d then return nil, derr end
  local deletion_ok, deletion_err = deletion_verdict(d, opts.allow_delete == true)
  if not deletion_ok then return nil, deletion_err end

  local dirty = behind_count(d.cl, #d.owned)
  if dirty > 0 then
    local push = #d.owned > 0 and { "code", "push", "--delete", "--yes" } or { "code", "push" }
    local pcode, pout = editor_cli(exe, ws, push)
    if pcode ~= 0 then
      return nil, "code push 失败（退出码 " .. tostring(pcode) .. "）:\n" .. pout
    end
    print("push: 已推送 " .. behind_count(d.cl) .. " 个本地新增或不同文件，删除地图上 "
      .. #d.owned .. " 个本地已删的三端文件")

    local dcode, dout = editor_cli(exe, ws, { "code", "diff" })
    if dcode ~= 0 then
      return nil, "code push 后 code diff 复核失败（退出码 " .. tostring(dcode) .. "）:\n" .. dout
    end
    if dout:find("channel=offline", 1, true) then
      return nil, "code push 后 code diff 走离线地图目录，无法确认编辑器内代码:\n" .. dout
    end
    local after, aerr = read_diff(dout)
    if not after then
      return nil, "code push 后" .. aerr .. "，无法确认编辑器内代码（退出码 "
        .. tostring(dcode) .. "）:\n" .. dout
    end
    local left = behind_count(after.cl, #after.owned)
    if left > 0 then
      return nil, "code push 后编辑器内仍有 " .. left .. " 个未同步文件"
        .. (#after.owned > 0 and ("（地图仍有本地已删的: " .. table.concat(after.owned, ", ") .. "）") or "")
        .. ":\n" .. dout
    end
    d = after
  end

  print("编辑器: 已同步（unchanged=" .. (d.cl["unchanged"] or 0) .. "）")
  if #d.foreign > 0 then
    print("注意: 地图侧多出 " .. #d.foreign .. " 个三端外的文件（编辑器生成物等），deploy 保留。")
  end
  return true
end

return M
