local lfs = require("lfs")

local root = arg[1] or "."
local function read_text(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

local function walk(dir, ext, out)
  out = out or {}
  local attr = lfs.attributes(dir)
  if not attr then return out end
  if attr.mode == "file" then
    if not ext or dir:match(ext) then out[#out+1] = dir end
    return out
  end
  if attr.mode ~= "directory" then return out end
  for entry in lfs.dir(dir) do
    if entry ~= "." and entry ~= ".." then
      walk(dir .. "/" .. entry, ext, out)
    end
  end
  return out
end

-- returns code (comments+strings masked), noComments (strings kept), comments list {line,text}
local function scan_lua(src)
  local code, noComments, comments = {}, {}, {}
  local i, n = 1, #src
  local plain = 1
  local line = 1
  local function count_lines(a, b)
    local _, c = src:sub(a, b):gsub("\n", "")
    return c
  end
  local function flush(upto)
    if upto >= plain then
      local text = src:sub(plain, upto)
      code[#code+1] = text
      noComments[#noComments+1] = text
    end
  end
  while i <= n do
    local b = src:byte(i)
    if b == 45 and i < n and src:byte(i+1) == 45 then
      flush(i-1)
      local eq = src:match("^%-%-%[(=*)%[", i)
      local e
      local is_block = eq ~= nil
      if eq ~= nil then
        local close = "]" .. eq .. "]"
        local _, found = src:find(close, i + 4 + #eq, true)
        e = found or n
      else
        local nl = src:find("\n", i, true)
        e = nl and (nl - 1) or n
      end
      local raw = src:sub(i, e)
      local startline = line
      local text = raw:gsub("^%-%-%[=*%[", ""):gsub("%]=*%]$", "")
      comments[#comments+1] = { line = startline, text = text, block = is_block }
      line = line + count_lines(i, e)
      local masked = raw:gsub("[^\n]", " ")
      code[#code+1] = masked
      noComments[#noComments+1] = masked
      i = e + 1
      plain = i
    elseif b == 34 or b == 39 then
      flush(i-1)
      local j = i + 1
      local closed = false
      while j <= n do
        local sb = src:byte(j)
        if sb == 92 then j = j + 2
        elseif sb == b then closed = true; break
        else j = j + 1 end
      end
      local stop = closed and j or n
      line = line + count_lines(i, stop)
      code[#code+1] = src:sub(i, stop):gsub("[^\n]", " ")
      noComments[#noComments+1] = src:sub(i, stop)
      i = stop + 1
      plain = i
    elseif b == 91 then
      local eq = src:match("^%[(=*)%[", i)
      if eq ~= nil then
        flush(i-1)
        local close = "]" .. eq .. "]"
        local s, e = src:find(close, i + 2 + #eq, true)
        local stop = e or n
        line = line + count_lines(i, stop)
        code[#code+1] = src:sub(i, stop):gsub("[^\n]", " ")
        noComments[#noComments+1] = src:sub(i, stop)
        i = stop + 1
        plain = i
      else
        i = i + 1
      end
    else
      if b == 10 then line = line + 1 end
      i = i + 1
    end
  end
  flush(n)
  return table.concat(code), table.concat(noComments), comments
end

local function load_avoid_terms(root)
  local txt = read_text(root .. "/GLOSSARY.md") or ""
  local terms = {}
  for line in txt:gmatch("[^\n]+") do
    local rest = line:match("_Avoid_%s*[:：](.*)$")
    if rest then
      rest = rest:gsub("（.-）", "")
      rest = rest:gsub("、", "\1"):gsub("，", "\1"):gsub(",", "\1"):gsub("/", "\1")
      for term in rest:gmatch("[^\1]+") do
        term = term:gsub("^%s+", ""):gsub("%s+$", "")
        if #term > 0 then terms[term] = true end
      end
    end
  end
  return terms
end

local mode = arg[2] or "all"
local function rel(p) return p:gsub("^" .. root:gsub("([^%w])", "%%%1") .. "/", "") end

local out = {}

if mode == "osio" or mode == "all" then
  local hits = {}
  for _, dir in ipairs({"common","server","client"}) do
    for _, path in ipairs(walk(root .. "/" .. dir, "%.lua$")) do
      if not path:match("/packages/") then
        local src = read_text(path)
        local code, noComments = scan_lua(src)
        local noCommentLines = {}
        for line in noComments:gmatch("[^\n]*") do
          noCommentLines[#noCommentLines + 1] = line
        end
        local ln = 1
        for line in code:gmatch("[^\n]*") do
          local requireLine = noCommentLines[ln] or ""
          if line:match("%f[%w_]os%s*%.") or line:match("%f[%w_]io%s*%.") or line:match("%f[%w_]package%s*%.") or line:match("%f[%w_]debug%s*%.") or requireLine:match("require%s*%(?%s*[\"']os[\"']") or requireLine:match("require%s*%(?%s*[\"']io[\"']") or requireLine:match("require%s*%(?%s*[\"']package[\"']") or requireLine:match("require%s*%(?%s*[\"']debug[\"']") then
            hits[#hits+1] = rel(path) .. ":" .. ln .. ": " .. line:gsub("^%s+",""):gsub("%s+$","")
          end
          ln = ln + 1
        end
      end
    end
  end
  out[#out+1] = "RULE osio hits=" .. #hits
  for _, h in ipairs(hits) do out[#out+1] = "  " .. h end
end

if mode == "glossary" or mode == "all" then
  local terms = load_avoid_terms(root)
  local term_list = {}
  for t in pairs(terms) do term_list[#term_list+1] = t end
  table.sort(term_list)
  out[#out+1] = "avoid_terms=" .. #term_list .. " [" .. table.concat(term_list, "|") .. "]"
  local counts = {}
  local samples = {}
  local files = {}
  for _, dir in ipairs({"common","server","client","tests","tools","docs"}) do
    for _, path in ipairs(walk(root .. "/" .. dir, nil)) do
      if path:match("%.lua$") or path:match("%.md$") then
        files[#files+1] = path
      end
    end
  end
  for _, f in ipairs(walk(root, "%.md$")) do
    if not f:match("/") then files[#files+1] = f end
  end
  for _, path in ipairs(files) do
    local src = read_text(path)
    if src then
      local r = rel(path)
      local texts = {}
      if path:match("%.lua$") then
        local _, _, comments = scan_lua(src)
        for _, c in ipairs(comments) do
          texts[#texts+1] = { c.line, c.text }
        end
      else
        local ln = 1
        for line in (src .. "\n"):gmatch("([^\n]*)\n") do
          texts[#texts+1] = { ln, line }
          ln = ln + 1
        end
      end
      for _, item in ipairs(texts) do
        local text = item[2]
        for _, term in ipairs(term_list) do
          if text:find(term, 1, true) then
            counts[term] = (counts[term] or 0) + 1
            samples[term] = samples[term] or {}
            if #samples[term] < 4 then
              samples[term][#samples[term]+1] = r .. ":" .. item[1] .. ": " .. text:gsub("^%s+",""):gsub("%s+$","")
            end
          end
        end
      end
    end
  end
  local sorted = {}
  for t, c in pairs(counts) do sorted[#sorted+1] = {t, c} end
  table.sort(sorted, function(a,b) return a[2] > b[2] end)
  out[#out+1] = "GLOSSARY_AVOID_HITS terms_hit=" .. #sorted
  for _, item in ipairs(sorted) do
    out[#out+1] = "  " .. item[1] .. " x" .. item[2]
    for _, s in ipairs(samples[item[1]] or {}) do out[#out+1] = "      " .. s end
  end
end

if mode == "commentlang" or mode == "all" then
  local total, english_only = 0, {}
  for _, dir in ipairs({"common","server","client","tests","tools"}) do
    for _, path in ipairs(walk(root .. "/" .. dir, "%.lua$")) do
      if not path:match("/packages/") then
        local src = read_text(path)
        local _, _, comments = scan_lua(src)
        for _, c in ipairs(comments) do
          local t = c.text:gsub("^%s+", ""):gsub("%s+$", "")
          if #t > 0 then
            total = total + 1
            local has_cjk = t:find("[\228-\233]") ~= nil
            if not has_cjk and t:match("%a%a%a") then
              english_only[#english_only+1] = rel(path) .. ":" .. c.line .. ": " .. t
            end
          end
        end
      end
    end
  end
  out[#out+1] = "COMMENTLANG total=" .. total .. " english_only=" .. #english_only
  for _, s in ipairs(english_only) do out[#out+1] = "  " .. s end
end

if mode == "crlf" or mode == "all" then
  local hits = {}
  for _, dir in ipairs({"common","server","client","tests","tools","docs"}) do
    for _, path in ipairs(walk(root .. "/" .. dir, nil)) do
      if path:match("%.lua$") or path:match("%.md$") or path:match("%.json$") then
        if not path:match("/_trigger/") and not path:match("/packages/") then
          local raw = read_text(path)
          if raw and (raw:find("\r", 1, true) or raw:sub(1,3) == "\239\187\191") then
            hits[#hits+1] = rel(path)
          end
        end
      end
    end
  end
  out[#out+1] = "CRLF_OR_BOM hits=" .. #hits
  for _, h in ipairs(hits) do out[#out+1] = "  " .. h end
end


local function find_avoid_terms(text, approved, avoid)
  local approvedRanges = {}
  for _, term in ipairs(approved) do
    local init = 1
    while true do
      local s, e = text:find(term, init, true)
      if not s then break end
      approvedRanges[#approvedRanges + 1] = { s, e }
      init = s + 1
    end
  end
  local found = {}
  for _, term in ipairs(avoid) do
    local init = 1
    while true do
      local s, e = text:find(term, init, true)
      if not s then break end
      local nested = false
      for _, range in ipairs(approvedRanges) do
        if range[1] <= s and range[2] >= e then
          nested = true
          break
        end
      end
      if not nested then
        found[term] = true
        break
      end
      init = s + 1
    end
  end
  return found
end

if mode == "glossary2" then
  local txt = read_text(root .. "/GLOSSARY.md") or ""
  local approved = {}
  local avoid = {}
  for line in txt:gmatch("[^\n]+") do
    for term in line:gmatch("%*%*(.-)%*%*") do
      local t = term:gsub("（.-）", ""):gsub("^%s+", ""):gsub("%s+$", "")
      if #t > 0 then approved[#approved+1] = t end
    end
    local rest = line:match("_Avoid_%s*[:：](.*)$")
    if rest then
      rest = rest:gsub("（.-）", "")
      rest = rest:gsub("、", "\1"):gsub("，", "\1"):gsub(",", "\1"):gsub("/", "\1")
      for term in rest:gmatch("[^\1]+") do
        term = term:gsub("^%s+", ""):gsub("%s+$", "")
        if #term > 0 then avoid[#avoid+1] = term end
      end
    end
  end
  table.sort(approved, function(a,b) return #a > #b end)
  local hits = {}
  local files = {}
  for _, dir in ipairs({"common","server","client","tests","tools"}) do
    for _, path in ipairs(walk(root .. "/" .. dir, "%.lua$")) do
      if not path:match("/packages/") and not path:match("/EggyAPI") then files[#files+1] = path end
    end
  end
  for _, path in ipairs(files) do
    local src = read_text(path)
    local _, _, comments = scan_lua(src)
    for _, c in ipairs(comments) do
      for term in pairs(find_avoid_terms(c.text, approved, avoid)) do
        hits[#hits+1] = rel(path) .. ":" .. c.line .. " [" .. term .. "] " .. c.text:gsub("^%s+",""):gsub("%s+$","")
      end
    end
  end
  out[#out+1] = "GLOSSARY2 hits=" .. #hits .. " approved=" .. #approved .. " avoid=" .. #avoid
  for _, h in ipairs(hits) do out[#out+1] = "  " .. h end
end


if mode == "titles" then
  local txt = read_text(root .. "/GLOSSARY.md") or ""
  local approved, avoid = {}, {}
  for line in txt:gmatch("[^\n]+") do
    for term in line:gmatch("%*%*(.-)%*%*") do
      local t = term:gsub("（.-）", ""):gsub("^%s+", ""):gsub("%s+$", "")
      if #t > 0 then approved[#approved+1] = t end
    end
    local rest = line:match("_Avoid_%s*[:：](.*)$")
    if rest then
      rest = rest:gsub("（.-）", "")
      rest = rest:gsub("、", "\1"):gsub("，", "\1"):gsub(",", "\1"):gsub("/", "\1")
      for term in rest:gmatch("[^\1]+") do
        term = term:gsub("^%s+", ""):gsub("%s+$", "")
        if #term > 0 then avoid[#avoid+1] = term end
      end
    end
  end
  table.sort(approved, function(a,b) return #a > #b end)
  local hits = {}
  for _, path in ipairs(walk(root .. "/tests", "%.lua$")) do
    local src = read_text(path)
    local _, noComments = scan_lua(src)
    local function check_kw(kw)
      local init = 1
      while true do
        local s, e, q = noComments:find("%f[%w_]" .. kw .. "%s*%(%s*([\"'])", init)
        if not s then break end
        local j = e + 1
        local closed = false
        while j <= #noComments do
          local b = noComments:byte(j)
          if b == 92 then j = j + 2
          elseif b == q:byte(1) then closed = true; break
          else j = j + 1 end
        end
        if closed then
          local title = noComments:sub(e + 1, j - 1)
          local _, nl = noComments:sub(1, e):gsub("\n", "")
          local ln = nl + 1
          for term in pairs(find_avoid_terms(title, approved, avoid)) do
            hits[#hits+1] = rel(path) .. ":" .. ln .. " [" .. term .. "] " .. (title:gsub("[\r\n]+", " "))
          end
        end
        init = j + 1
      end
    end
    check_kw("it")
    check_kw("describe")
  end
  out[#out+1] = "TITLES hits=" .. #hits
  for _, h in ipairs(hits) do out[#out+1] = "  " .. h end
end


local diffBase = arg[3]
if diffBase then
  local added, changed = {}, {}
  local p = io.popen('git -C "' .. root .. '" diff -U0 --no-color --merge-base ' .. diffBase)
  local cur
  for line in p:lines() do
    local f = line:match("^%+%+%+ b/(.+)$")
    if f then cur = f; changed[f] = true
    else
      local s, n = line:match("^@@ %-%S+ %+(%d+),?(%d*) @@")
      if s and cur then
        s = tonumber(s); n = (n == "" and 1) or tonumber(n)
        for k = s, s + n - 1 do added[cur .. ":" .. k] = true end
      end
    end
  end
  p:close()
  local kept = {}
  for _, l in ipairs(out) do
    local body = l:match("^%s+(.+)$")
    if not body then kept[#kept+1] = l
    else
      local key = body:match("^([^%s%[]+:%d+)")
      if key then key = key:gsub(":%s*$", "") end
      local pathOnly = body:match("^(%S+)$")
      if (key and added[key]) or (pathOnly and changed[pathOnly]) then kept[#kept+1] = l end
    end
  end
  local diffHits = 0
  for _, kl in ipairs(kept) do if kl:match("^%s+%S") then diffHits = diffHits + 1 end end
  kept[#kept+1] = "(diff-only vs " .. diffBase .. ": diff_hits=" .. diffHits .. ")"
  out = kept
end

print(table.concat(out, "\n"))
