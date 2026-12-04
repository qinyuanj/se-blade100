-- 确定性伪随机数发生器（Park-Miller 最小标准 LCG）
-- 仓库规则：逻辑随机一律走确定性实现，禁止使用 math.random（§12.2 确定性）。
local Rng = {}

---以稳定种子创建随机源；同种子必得同一序列
---@param seed integer 稳定种子
---@return table rng 含 nextFloat() / nextInt(min, max)
function Rng.new(seed)
  local state = math.floor(seed or 1) % 2147483647
  if state <= 0 then
    state = state + 2147483646
  end

  local rng = {}

  ---返回 [0, 1) 区间的确定性浮点数
  function rng.nextFloat()
    state = (state * 48271) % 2147483647
    return (state - 1) / 2147483646
  end

  ---返回 [min, max] 区间的确定性整数
  function rng.nextInt(min, max)
    state = (state * 48271) % 2147483647
    local span = max - min + 1
    return min + (state - 1) % span
  end

  return rng
end

---Fisher-Yates 确定性洗牌（原地）
function Rng.shuffle(list, rng)
  for i = #list, 2, -1 do
    local j = rng.nextInt(1, i)
    list[i], list[j] = list[j], list[i]
  end
  return list
end

return Rng
