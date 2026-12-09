local M = {}

M.REALMS = { "client", "common", "server" }

function M.is_lua_file(name)
  if type(name) ~= "string" then return false end
  local base = name:match("([^/\\]+)$") or name
  return #base > 4 and base:lower():sub(-4) == ".lua"
end

function M.filter_lua_files(files)
  local out = {}
  for _, file in ipairs(files or {}) do
    if M.is_lua_file(file) then out[#out + 1] = file end
  end
  return out
end

function M.targets(workspace, list_entries, realms)
  local targets = {}
  for _, realm in ipairs(realms or M.REALMS) do
    for _, child in ipairs(list_entries(realm)) do
      if child.dir == true or M.is_lua_file(child.name) then
        local rel = realm .. "/" .. child.name
        targets[#targets + 1] = {
          rel = rel,
          dir = child.dir == true,
          src = rel,
          dst = workspace .. "/" .. rel,
        }
      end
    end
  end
  return targets
end

function M.stale(workspace, list_entries, realms)
  local stale = {}
  for _, realm in ipairs(realms or M.REALMS) do
    local owned = {}
    for _, child in ipairs(list_entries(realm)) do
      if child.dir == true or M.is_lua_file(child.name) then owned[child.name] = true end
    end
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
