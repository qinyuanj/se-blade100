local abs = math.abs
local tostring = tostring
local TIME_EPS = 1e-9

local KillBoardSort = {}

function KillBoardSort.is_better_kill(aCount, aAt, aSeq, aUid, bCount, bAt, bSeq, bUid)
  aCount = aCount or 0
  bCount = bCount or 0
  if aCount ~= bCount then
    return aCount > bCount
  end
  aAt = aAt or 0.0
  bAt = bAt or 0.0
  if abs(aAt - bAt) > TIME_EPS then
    return aAt < bAt
  end
  aSeq = aSeq or 0
  bSeq = bSeq or 0
  if aSeq ~= bSeq then
    return aSeq < bSeq
  end
  return tostring(aUid) < tostring(bUid)
end

function KillBoardSort.is_better_kill_entry(a, b)
  return KillBoardSort.is_better_kill(
    a.killCount, a.killAchievedAt, a.killAchievedSeq, a.userId,
    b.killCount, b.killAchievedAt, b.killAchievedSeq, b.userId
  )
end

return KillBoardSort
