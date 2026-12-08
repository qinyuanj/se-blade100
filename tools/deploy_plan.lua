local M = {}

M.REALMS = { "client", "common", "server" }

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
