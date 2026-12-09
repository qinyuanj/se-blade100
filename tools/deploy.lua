package.path = "./?.lua;./?/init.lua;" .. package.path

local workspace = require("tools.eggy_workspace")
local plan = require("tools.deploy_plan")
local seam = require("tools.seam")
local finalize = require("tools.editor_finalize")
local host_log = require("tools.host_log")
local exit_code = require("tools.exit_code")

local M = {}

local function fail(msg)
  error("deploy: " .. msg, 0)
end

local function unavailable(msg)
  exit_code.unavailable("deploy: " .. msg)
end

local function require_dir(path, msg)
  if not seam.is_dir(path) then fail(msg .. "（缺 " .. path .. "）") end
end

local function read_file(path)
  local file = io.open(path, "rb")
  if not file then return nil end
  local body = file:read("a")
  file:close()
  return body
end

local function display_path(target)
  return target.rel .. (target.dir and "/" or "")
end

function M.usage()
  return table.concat({
    "用法: lua tools/cli.lua deploy [--clean] [--apply] [--allow-delete]",
    "",
    "把仓库 client/common/server 三端根下的 .lua 文件与目录镜像到编辑器宿主目录（自动排除非 .lua 文件）。",
    "默认只显示新增、修改、删除与未变计划，不写宿主，也不连接编辑器。",
    "--apply 执行镜像与编辑器收尾；计划含删除时必须同时给 --allow-delete，否则预检失败且零写入。",
    "编辑器地图中本地已删除的三端文件也受 --allow-delete 保护。",
    "宿主路径按 EGGY_WORKSPACE 环境变量 > 仓库根 .eggy-workspace 解析，必须为绝对路径，没有隐式默认宿主。",
    "editor-cli 缺失、宿主未绑定或地图未打开时跳过编辑器收尾，并输出 editor_verified=false reason=<原因>。",
    "",
    "选项：",
    "  --apply          应用计划；缺省仅 dry-run。",
    "  --allow-delete   授权删除计划中的宿主文件及编辑器地图中的三端残留。",
    "  --clean          只清理仓库拥有的宿主三端条目，不复制、不做编辑器收尾；同样受上述两项保护。",
    "  --help, -h       显示帮助。",
    "",
  }, "\n") .. "\n"
end

function M.file_set_diff(src, dst)
  local in_src, in_dst = {}, {}
  for _, path in ipairs(src or {}) do in_src[path] = true end
  for _, path in ipairs(dst or {}) do in_dst[path] = true end
  local missing, extra = {}, {}
  for path in pairs(in_src) do
    if not in_dst[path] then missing[#missing + 1] = path end
  end
  for path in pairs(in_dst) do
    if not in_src[path] then extra[#extra + 1] = path end
  end
  table.sort(missing)
  table.sort(extra)
  return missing, extra
end

local function brief(paths)
  local head = {}
  for i = 1, math.min(#paths, 8) do head[i] = paths[i] end
  if #paths > #head then head[#head + 1] = "…" end
  return table.concat(head, ", ")
end

local function add(changes, kind, path)
  changes[kind][#changes[kind] + 1] = path
end

local function compare_target(target, changes)
  local dst_exists = seam.exists(target.dst)
  local dst_dir = seam.is_dir(target.dst)
  if target.dir then
    local raw_src_files = seam.list_files(target.src)
    if not raw_src_files then fail("源目录读不出来: " .. target.src) end
    local src_files = plan.filter_lua_files(raw_src_files)
    if dst_exists and not dst_dir then
      target.replace = true
      add(changes, "delete", target.rel)
    end
    if not dst_dir then
      if #src_files == 0 then add(changes, "add", target.rel .. "/") end
      for _, file in ipairs(src_files) do add(changes, "add", target.rel .. "/" .. file) end
      return
    end
    local dst_files = seam.list_files(target.dst)
    if not dst_files then fail("宿主目录读不出来: " .. target.dst) end
    local missing, extra = M.file_set_diff(src_files, dst_files)
    for _, file in ipairs(missing) do add(changes, "add", target.rel .. "/" .. file) end
    for _, file in ipairs(extra) do add(changes, "delete", target.rel .. "/" .. file) end
    local source_set = {}
    for _, file in ipairs(src_files) do source_set[file] = true end
    for _, file in ipairs(dst_files) do
      if source_set[file] then
        local src_body = read_file(target.src .. "/" .. file)
        local dst_body = read_file(target.dst .. "/" .. file)
        if src_body == nil or dst_body == nil then fail("无法比较文件: " .. target.rel .. "/" .. file) end
        if src_body == dst_body then
          changes.unchanged = changes.unchanged + 1
        else
          add(changes, "change", target.rel .. "/" .. file)
        end
      end
    end
    return
  end

  if dst_dir then
    target.replace = true
    add(changes, "delete", target.rel .. "/")
    add(changes, "add", target.rel)
  elseif not dst_exists then
    add(changes, "add", target.rel)
  else
    local src_body = read_file(target.src)
    local dst_body = read_file(target.dst)
    if src_body == nil or dst_body == nil then fail("无法比较文件: " .. target.rel) end
    if src_body == dst_body then
      changes.unchanged = changes.unchanged + 1
    else
      add(changes, "change", target.rel)
    end
  end
end

local function build_changes(ws, targets, stale, clean_only)
  local changes = { add = {}, change = {}, delete = {}, unchanged = 0 }
  if clean_only then
    for _, target in ipairs(targets) do
      if seam.exists(target.dst) then add(changes, "delete", display_path(target)) end
    end
  else
    for _, target in ipairs(stale) do add(changes, "delete", display_path(target)) end
    for _, target in ipairs(targets) do compare_target(target, changes) end
  end
  table.sort(changes.add)
  table.sort(changes.change)
  table.sort(changes.delete)
  return changes
end

local function report_changes(changes)
  for _, item in ipairs({
    { key = "add", label = "新增" },
    { key = "change", label = "修改" },
    { key = "delete", label = "删除" },
  }) do
    local paths = changes[item.key]
    if #paths > 0 then print(item.label .. " " .. #paths .. " 项: " .. brief(paths)) end
  end
end

local function failure_text(target, command, code, notes, output)
  local lines = { "镜像失败: " .. target.rel, " 命令: " .. tostring(command), " 退出码: " .. tostring(code) }
  for _, note in ipairs(notes or {}) do lines[#lines + 1] = " " .. note end
  if output and output ~= "" then lines[#lines + 1] = " 输出:\n" .. output end
  return table.concat(lines, "\n")
end

local function remove_checked(target, label)
  print(label .. ": " .. display_path(target))
  seam.remove(target)
  if seam.exists(target.dst) then fail("删除失败: " .. target.rel .. "（" .. target.dst .. "）") end
end

local function mirror_and_verify(target)
  local ok, result = seam.mirror(target)
  if not ok then
    local notes = {}
    if not result.executed then notes[#notes + 1] = "命令没有执行过" end
    return nil, failure_text(target, result.cmd, result.code, notes, result.output)
  end

  if target.dir then
    local raw_src = seam.list_files(target.src)
    local dst = seam.list_files(target.dst)
    if not raw_src or not dst then
      return nil, failure_text(target, seam.mirror_cmd(target), result, { "镜像后无法读取源或目标目录" })
    end
    -- robocopy 的 *.lua /MIR 只会清理匹配 *.lua 的多余文件，宿主目录中已有的非 .lua 文件需额外清除。
    local cleaned = false
    for _, file in ipairs(dst) do
      if not plan.is_lua_file(file) then
        seam.remove({ dir = false, dst = target.dst .. "/" .. file })
        cleaned = true
      end
    end
    if cleaned then dst = seam.list_files(target.dst) end
    local src = plan.filter_lua_files(raw_src)
    if not dst then
      return nil, failure_text(target, seam.mirror_cmd(target), result, { "清理非 .lua 文件后无法读取目标目录" })
    end
    local missing, extra = M.file_set_diff(src, dst)
    if #missing > 0 or #extra > 0 then
      local notes = { "镜像结果与源不一致" }
      if #missing > 0 then notes[#notes + 1] = "目标侧缺 " .. #missing .. " 个文件: " .. brief(missing) end
      if #extra > 0 then notes[#notes + 1] = "目标侧多出 " .. #extra .. " 个文件: " .. brief(extra) end
      return nil, failure_text(target, seam.mirror_cmd(target), result, notes)
    end
    return #dst
  end

  local src_body = read_file(target.src)
  local dst_body = read_file(target.dst)
  if src_body == nil or dst_body == nil or src_body ~= dst_body then
    return nil, failure_text(target, seam.mirror_cmd(target), result, { "目标文件缺失或内容与源不一致" })
  end
  return 1
end

local function run_deploy(opts)
  local ws, ws_err = workspace.resolve()
  if not ws then
    io.stderr:write("deploy: " .. tostring(ws_err) .. "\n")
    return exit_code.USAGE
  end
  for _, realm in ipairs(plan.REALMS) do require_dir(realm, "本仓库缺部署根 " .. realm) end
  require_dir(ws, "编辑器宿主目录不存在")

  local targets = plan.targets(ws, seam.list_entries)
  local stale = opts.clean and {} or plan.stale(ws, seam.list_entries)
  local changes = build_changes(ws, targets, stale, opts.clean)
  report_changes(changes)
  print(string.format("%s → %s: %d 新增, %d 修改, %d 删除, %d 未变",
    opts.clean and "deploy --clean" or "deploy", ws,
    #changes.add, #changes.change, #changes.delete, changes.unchanged))

  if not opts.apply then
    if #changes.delete > 0 then print("删除项需要 --apply --allow-delete 才会执行") end
    print("deploy dry-run：未写入；使用 --apply 应用计划")
    return exit_code.OK
  end
  if #changes.delete > 0 and not opts.allow_delete then
    io.stderr:write("deploy: 计划包含 " .. #changes.delete
      .. " 项删除；请复核后同时提供 --allow-delete，当前未写入任何文件\n")
    return exit_code.USAGE
  end

  if not opts.clean then
    local ok, why = seam.preflight()
    if not ok then unavailable("部署工具不可用：" .. tostring(why) .. "，未镜像任何文件") end
    local ready, preflight_err = finalize.preflight(ws, { allow_delete = opts.allow_delete })
    if not ready then fail(preflight_err or "编辑器删除预检失败，未写入任何文件") end
  end

  if opts.clean then
    for _, target in ipairs(targets) do
      if seam.exists(target.dst) then remove_checked(target, "清理宿主条目") end
    end
    print("deploy --clean ok → " .. ws)
    return exit_code.OK
  end

  for _, target in ipairs(stale) do remove_checked(target, "删除宿主残留") end
  for _, target in ipairs(targets) do
    if target.replace then remove_checked(target, "替换类型不符的宿主条目") end
    local count, err = mirror_and_verify(target)
    if not count then fail(err) end
    print(target.rel .. ": " .. count .. " 个文件 (robocopy)")
  end
  print("deploy ok → " .. ws)

  if opts.allow_delete then host_log.maybe_clean(ws) end
  local ok, why = finalize.run(ws, { allow_delete = opts.allow_delete })
  if not ok then fail(why) end
  if why then print("editor_verified=false reason=" .. why) else print("editor_verified=true") end
  return exit_code.OK
end

function M.main(args)
  local opts = { apply = false, allow_delete = false, clean = false }
  for _, arg in ipairs(args or {}) do
    if arg == "--help" or arg == "-h" then
      io.write(M.usage())
      return exit_code.OK
    elseif arg == "--apply" then
      opts.apply = true
    elseif arg == "--allow-delete" then
      opts.allow_delete = true
    elseif arg == "--clean" then
      opts.clean = true
    else
      io.stderr:write("deploy: 未知参数: " .. arg .. "\n")
      return exit_code.USAGE
    end
  end
  return exit_code.protect(run_deploy, opts)
end

if ... == "tools.deploy" then return M end
os.exit(M.main(arg))
