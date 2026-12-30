local LeaderboardRows = {}

local function normalize_nonempty_key(value)
  if value == nil then
    return nil
  end
  local key = tostring(value)
  if key == "" then
    return nil
  end
  return key
end

function LeaderboardRows.valid_rank_key(item)
  if type(item) ~= "table" then
    return nil
  end
  return normalize_nonempty_key(item.rank_key)
end

function LeaderboardRows.normalize_fetched(rows, limit)
  local out = {}
  if type(rows) ~= "table" then
    return out
  end
  local maxRows = limit or 0
  if maxRows <= 0 then
    return out
  end
  for i = 1, #rows do
    if #out >= maxRows then
      break
    end
    local item = rows[i]
    if type(item) == "table" then
      local rankKey = LeaderboardRows.valid_rank_key(item)
      if rankKey ~= nil then
        local nextRank = #out + 1
        local ranking = tonumber(item.ranking)
        local score = tonumber(item.score)
        if score == nil or score ~= score or score == math.huge or score == -math.huge then
          score = 0
        end
        out[nextRank] = {
          rank_key = rankKey,
          score = score,
          ranking = ranking or nextRank,
        }
      end
    end
  end
  return out
end

function LeaderboardRows.normalize(rows, limit, resolve_name)
  local fetched = LeaderboardRows.normalize_fetched(rows, limit)
  local out = {}
  for i = 1, #fetched do
    local item = fetched[i]
    local resolvedName = nil
    if type(resolve_name) == "function" then
      local ok, value = pcall(resolve_name, item.rank_key)
      if ok and type(value) == "string" and value ~= "" then
        resolvedName = value
      end
    end
    out[i] = {
      rank = item.ranking,
      rank_key = item.rank_key,
      userId = item.rank_key,
      score = item.score,
      name = resolvedName,
    }
  end
  return out
end

return LeaderboardRows
