-- deploy 与 sync 共用的编辑器宿主定位。仓库不提供隐式默认目录，
-- 按优先级解析：EGGY_WORKSPACE 环境变量（非空）> 仓库根 .eggy-workspace（gitignored）> 报错，
-- 避免把本机个人路径提交进仓库或误写其他地图的 LuaSource 工程。
local seam = require("tools.seam")

local M = {}

M.CONFIG_FILE = ".eggy-workspace"

local function is_absolute(path)
  return path:match("^%a:/") ~= nil or path:sub(1, 2) == "//"
end

local function default_read_file(path)
  local file = io.open(path, "rb")
  if not file then return nil end
  local body = file:read("a")
  file:close()
  return body
end

local function parse_config(body)
  if body == nil or body == "" then return nil end
  -- 兼容 Windows 编辑器可能写入的 UTF-8 BOM。
  body = body:gsub("^\239\187\191", "")
  for line in (body .. "\n"):gmatch("(.-)\n") do
    local trimmed = line:gsub("^%s+", ""):gsub("%s+$", "")
    if trimmed ~= "" and trimmed:sub(1, 1) ~= "#" then
      return trimmed
    end
  end
  return nil
end

-- 返回正斜杠绝对路径；未设置或不是绝对路径时返回 nil, 原因。
-- deps = { env = function(name), read_file = function(path), config_path = string } 供测试注入。
function M.resolve(deps)
  deps = deps or {}
  local get_env = deps.env or seam.windows_env
  local read_file = deps.read_file or default_read_file
  local config_path = deps.config_path or M.CONFIG_FILE

  local override = get_env("EGGY_WORKSPACE")
  if override ~= nil and override ~= "" then
    override = seam.normalize(override)
    if not is_absolute(override) then
      return nil, "EGGY_WORKSPACE 必须是绝对路径: " .. tostring(override)
    end
    return override
  end

  local configured = parse_config(read_file(config_path))
  if configured ~= nil and configured ~= "" then
    configured = seam.normalize(configured)
    if not is_absolute(configured) then
      return nil, config_path .. " 必须是绝对路径: " .. tostring(configured)
    end
    return configured
  end

  return nil, "必须显式设置 EGGY_WORKSPACE 或在仓库根配置 " .. config_path .. " 为当前地图 LuaSource 工程的绝对路径"
end

return M
