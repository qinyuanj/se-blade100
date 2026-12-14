local Rng = {}

function Rng.new(seed)
  local state = math.floor(seed or 1) % 2147483647
  if state <= 0 then
    state = state + 2147483646
  end

  local rng = {}

  function rng.nextFloat()
    state = (state * 48271) % 2147483647
    return (state - 1) / 2147483646
  end

  function rng.nextInt(min, max)
    state = (state * 48271) % 2147483647
    local span = max - min + 1
    return min + (state - 1) % span
  end

  return rng
end

function Rng.shuffle(list, rng)
  for i = #list, 2, -1 do
    local j = rng.nextInt(1, i)
    list[i], list[j] = list[j], list[i]
  end
  return list
end

return Rng
