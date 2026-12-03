-- 部署计划：只管理 client/common/server 三端根下的一级条目。
-- 纯模块，不碰文件系统；目录清单由调用方注入。
local M = {}

M.REALMS = { "client", "common", "server" }

-- 返回 { { rel, dir, src, dst }, ... }，顺序与目录枚举一致。
function M.targets(workspace, list_entries, realms)
  local targets = {}
  for _, realm in ipairs(realms or M.REALMS) do
    for _, child in ipairs(list_entries(realm)) do
      local rel = realm .. "/" .. child.name
      targets[#targets + 1] = {
        rel = rel,
        dir = child.dir == true,
        src = rel,
        dst = workspace .. "/" .. rel,
      }
    end
  end
  return targets
end

-- 宿主三端根有而仓库没有的一级条目，是本地已经删除的部署内容。
function M.stale(workspace, list_entries, realms)
  local stale = {}
  for _, realm in ipairs(realms or M.REALMS) do
    local owned = {}
    for _, child in ipairs(list_entries(realm)) do owned[child.name] = true end
    for _, child in ipairs(list_entries(workspace .. "/" .. realm)) do
      if not owned[child.name] then
        local rel = realm .. "/" .. child.name
        stale[#stale + 1] = { rel = rel, dir = child.dir == true, dst = workspace .. "/" .. rel }
      end
    end
  end
  return stale
end

return M
