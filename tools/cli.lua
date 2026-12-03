-- 仓库 CLI 的唯一公开入口。必须在仓库根运行：
--   lua tools/cli.lua <子命令> [args...]
-- 退出码：0 成功 / 1 业务失败 / 2 用法错误 / 3 外部工具不可用。

if _VERSION ~= "Lua 5.4" then
  io.stderr:write("tools/cli.lua 需要 Lua 5.4，当前是 " .. tostring(_VERSION)
    .. "；请用 Lua 5.4 运行\n")
  os.exit(1)
end

local M = {}

M.commands = {
  { name = "test", mod = "tools.test", summary = "运行 busted：test [fast|full] [--jobs N] [--compact] [-- <busted 参数>...]，缺省 fast" },
  { name = "deploy", mod = "tools.deploy", summary = "预览或应用仓库三端到编辑器宿主的镜像部署" },
  { name = "sync", mod = "tools.sync", summary = "预览或应用 API 存根与 data/ 从编辑器宿主到仓库的回同步" },
}

-- 被测试 require 时只交出路由表。
local loaded_as = ...
if loaded_as == "tools.cli" then
  return M
end

-- 从入口脚本位置推导模块搜索根；部署与同步的数据路径仍按进程 cwd 解析。
local function repo_root()
  local script = (arg and arg[0] or "tools/cli.lua"):gsub("\\", "/")
  local dir = script:match("^(.*)/[^/]*$") or "."
  local root
  if dir == "." then
    root = ".."
  else
    root = dir:match("^(.*)/[^/]*$") or "."
    if root == "" then root = "/" end
  end
  local absolute = root:match("^%a:/") ~= nil or root:sub(1, 2) == "//" or root:sub(1, 1) == "/"
  if not absolute then
    local cwd = require("lfs").currentdir()
    if cwd then
      cwd = cwd:gsub("\\", "/")
      root = root == "." and cwd or (cwd .. "/" .. root)
    end
  end
  return (root:gsub("\\", "/"))
end

local ROOT = repo_root()
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path

local function usage()
  local lines = {
    "用法: lua tools/cli.lua <子命令> [args...]",
    "",
    "必须在 se-blade100 仓库根运行。子命令：",
  }
  for _, command in ipairs(M.commands) do
    lines[#lines + 1] = string.format("  %-8s %s", command.name, command.summary)
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "退出码：0 成功；1 业务失败；2 用法错误；3 外部工具不可用。"
  lines[#lines + 1] = "使用 lua tools/cli.lua <子命令> --help 查看子命令帮助。"
  return table.concat(lines, "\n") .. "\n"
end

local name = arg[1]
if name == nil or name == "--help" or name == "-h" then
  io.write(usage())
  os.exit(0)
end

local entry
for _, command in ipairs(M.commands) do
  if command.name == name then entry = command end
end
if not entry then
  io.stderr:write("未知子命令: " .. name .. "\n\n" .. usage())
  os.exit(2)
end

local ok, mod = pcall(require, entry.mod)
if not ok or type(mod) ~= "table" or type(mod.main) ~= "function" then
  io.stderr:write("子命令加载失败: " .. name .. " (" .. entry.mod .. ")\n"
    .. (tostring(mod):match("^[^\r\n]*") or "") .. "\n")
  os.exit(2)
end

local rest = {}
for i = 2, #arg do rest[#rest + 1] = arg[i] end
local code = mod.main(rest, { repo_root = ROOT, command = name })
os.exit(type(code) == "number" and code or 0)
