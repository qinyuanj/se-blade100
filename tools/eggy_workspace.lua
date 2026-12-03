-- deploy 与 sync 共用的编辑器宿主定位。目标项目不提供隐式默认目录，
-- 必须显式设置 EGGY_WORKSPACE，避免误写其他地图的 LuaSource 工程。
local seam = require("tools.seam")

local M = {}

-- 返回正斜杠绝对路径；未设置或不是绝对路径时返回 nil, 原因。
function M.resolve()
  local override = seam.windows_env("EGGY_WORKSPACE")
  if override == nil or override == "" then
    return nil, "必须显式设置 EGGY_WORKSPACE 为当前地图 LuaSource 工程的绝对路径"
  end
  if not (override:match("^%a:/") or override:sub(1, 2) == "//") then
    return nil, "EGGY_WORKSPACE 必须是绝对路径: " .. tostring(override)
  end
  return override
end

return M
