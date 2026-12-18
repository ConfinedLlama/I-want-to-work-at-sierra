-- Loaded over Neovim's local RPC socket. No user configuration changes required.
local M = {}

local max_bytes = 24000

-- A replacement server can reuse the socket, buffer numbers and changedtick.
-- Hash the private runtime directory with the PID so reuse of a PID alone cannot match.
local function session_id()
  local ok, directory = pcall(vim.fn.stdpath, "run")
  return vim.fn.sha256(vim.fn.getpid() .. ":" .. (ok and directory or ""))
end

-- Only fetch whole lines, so startLine and the cursor's byte column stay exact.
-- col(..., "$") counts UTF-8 bytes plus one for the separator between lines.
local function excerpt(buf, row)
  local first, last = row, row
  local top = math.max(1, row - 100)
  local bottom = math.min(vim.api.nvim_buf_line_count(buf), row + 100)
  local remaining = max_bytes - (vim.fn.col({ row, "$" }) - 1)
  if remaining < 0 then error("The cursor line exceeds 24,000 bytes. Move to a shorter line.") end
  while first > top or last < bottom do
    if first > top then
      local cost = vim.fn.col({ first - 1, "$" })
      if cost <= remaining then
        first, remaining = first - 1, remaining - cost
      else
        top = first
      end
    end
    if last < bottom then
      local cost = vim.fn.col({ last + 1, "$" })
      if cost <= remaining then
        last, remaining = last + 1, remaining - cost
      else
        bottom = last
      end
    end
  end
  return first, vim.api.nvim_buf_get_lines(buf, first - 1, last, true)
end

local reserved = {}
for word in ([[
  False None True and as assert async await break class continue def del elif else except
  finally for from global if import in is lambda nonlocal not or pass raise return try while with yield
]]):gmatch("%a+") do reserved[word] = true end

-- This is a hinting heuristic for the bounded excerpt, not a Python parser.
-- Skip comments and quoted text. Triple quotes and escaped newlines can span lines.
local function python_code(line, quote)
  local parts, pos = {}, 1
  line = line:gsub("\\[\\'\"]", "  ")
  while pos <= #line do
    if quote then
      local closing = line:find(quote, pos, true)
      if not closing then break end
      pos, quote = closing + #quote, nil
    else
      local mark = line:find("[#'\"]", pos)
      parts[#parts + 1] = line:sub(pos, mark and mark - 1 or -1)
      if not mark or line:sub(mark, mark) == "#" then break end
      parts[#parts] = parts[#parts]:gsub("%f[%w_][rRuUbBfFtT][rRuUbBfFtT]?$", "")
      quote = line:sub(mark, mark)
      if line:sub(mark, mark + 2) == quote:rep(3) then quote = quote:rep(3) end
      pos = mark + #quote
    end
  end
  local spanning = quote and (#quote == 3 or line:sub(-1) == "\\")
  return table.concat(parts, " "), spanning and quote or nil
end

local function enclosing(scope, indent)
  while scope.parent and indent <= scope.indent do scope = scope.parent end
  return scope
end

local opening = { ["("] = true, ["{"] = true, ["["] = true }

-- Python names do not depend on the buffer's 'iskeyword' word-motion settings.
-- Keep non-ASCII UTF-8 bytes together for names such as café and 用户数.
local name_chars = "a-zA-Z0-9_\128-\255"
local python_word = "[" .. name_chars .. "]+"

-- Leave newlines in place so a multiline import keeps its cursor ranking.
local function mask(text)
  return (text:gsub("[^\n]", " "))
end

local function import_hints(statement)
  if statement:match("^%s*from[%s%.]") then
    statement = statement:gsub("^.-[%s%.]import[%s%(\\]", mask)
  elseif not statement:match("^%s*import%s") then
    return statement
  end
  -- Only the alias is bound after "as". Otherwise importing a.b binds a.
  return (statement:gsub("[^,]+", function(item)
    item = item:gsub("^.-%sas[%s\\]", mask)
    return (item:gsub("%..*$", mask))
  end))
end

local word_start, word_end = "^%f[" .. name_chars .. "]", "%f[^" .. name_chars .. "]"

-- Follow tuple/list unpacking without treating the receiver of obj.name or
-- obj[index] as a new binding. Abandon the target on an unfamiliar pattern.
local function iterator_targets(text, pos)
  pos = text:match(word_start .. "for" .. word_end .. "()", pos)
  if not pos then return end
  local targets, closing, expect_name = {}, {}, true
  while pos <= #text do
    pos = text:find("%S", pos)
    if not pos then return end
    local mark = text:sub(pos, pos)
    if #closing == 0 and #targets > 0 and text:match("^in" .. word_end, pos) then
      return targets, pos + 2
    elseif expect_name and (mark == "(" or mark == "[") then
      closing[#closing + 1] = mark == "(" and ")" or "]"
    elseif mark == closing[#closing] then
      closing[#closing], expect_name = nil, false
    elseif not expect_name and mark == "," then
      expect_name = true
    elseif expect_name then
      local name, after = text:match("^%*?%s*(" .. python_word .. ")()", pos)
      if not name or reserved[name] then return end
      targets[#targets + 1], expect_name, pos = name, false, after - 1
    else
      return
    end
    pos = pos + 1
  end
end

-- Targets in comprehensions are local to the expression. In [x for x in f(x)]
-- the x passed to f still refers to the enclosing scope. Leave that iterable
-- visible until an "if" or a subsequent "for" at the same nesting depth.
local function comprehension_hints(text)
  local stack, hidden = {}, {}
  for pos, mark in text:gmatch("()([(){}%[%]fi])") do
    local expr = stack[#stack]
    if opening[mark] then
      stack[#stack + 1] = { first = pos }
    elseif expr and (mark == "f" or mark == "i") then
      local targets, source
      if mark == "f" then targets, source = iterator_targets(text, pos) end
      if expr.iterable and (targets or text:match(word_start .. "if" .. word_end, pos)) then
        expr.iterable.resume = pos
        expr.iterable = nil
      end
      if targets then
        expr.iterable = { expr = expr, source = source }
        for _, target in ipairs(targets) do
          hidden[target] = hidden[target] or {}
          table.insert(hidden[target], expr.iterable)
        end
      end
    elseif expr then
      expr.last = pos
      expr.iterable = nil
      stack[#stack] = nil
    end
  end
  if not next(hidden) then return text end
  return (text:gsub("()(" .. python_word .. ")", function(pos, name)
    if not hidden[name] then return end
    for _, span in ipairs(hidden[name]) do
      if span.expr.last and pos > span.expr.first and pos < span.expr.last
        and (pos < span.source or (span.resume and pos > span.resume)) then return mask(name) end
    end
  end))
end

-- Lambda defaults use the enclosing scope. Hide just the parameter declarations
-- and references within the body, up to the next delimiter at the same depth.
local function lambda_hints(text)
  local stack, hidden, depth = {}, {}, 0
  local function parameter(fn, pos)
    local at, name = text:match("^[%s\\*]*()(" .. python_word .. ")", pos)
    if not name or reserved[name] then return end
    hidden[name] = hidden[name] or {}
    table.insert(hidden[name], { at = at, fn = fn })
  end
  for pos, mark in text:gmatch("()([(){}%[%],:;lf])") do
    if opening[mark] then
      depth = depth + 1
    elseif mark == "l" then
      if text:match(word_start .. "lambda" .. word_end, pos) then
        local fn = { depth = depth, last = #text + 1 }
        stack[#stack + 1] = fn
        parameter(fn, pos + #"lambda")
      end
    elseif mark ~= "f" or text:match(word_start .. "for" .. word_end, pos) then
      local fn = stack[#stack]
      while fn and fn.depth == depth and fn.body do
        fn.last = pos
        table.remove(stack)
        fn = stack[#stack]
      end
      if fn and fn.depth == depth then
        if mark == ":" then fn.body = pos end
        if mark == "," then parameter(fn, pos + 1) end
      end
      if mark == ")" or mark == "]" or mark == "}" then depth = depth - 1 end
    end
  end
  return (text:gsub("()(" .. python_word .. ")", function(pos, name)
    if not hidden[name] then return end
    for _, span in ipairs(hidden[name]) do
      local fn = span.fn
      if fn.body and (pos == span.at or (pos > fn.body and pos < fn.last)) then return mask(name) end
    end
  end))
end

local function statement_hints(rows, first, last, index)
  local original = rows[first].text
  if last > first then
    local parts = {}
    for i = first, last do parts[#parts + 1] = rows[i].text end
    original = table.concat(parts, "\n")
  end
  local hints = original
  if hints:find("import", 1, true) then hints = hints:gsub("[^;]+", import_hints) end
  -- Keep the targets available when dictating inside the active expression.
  if index < first or index > last then
    if hints:find("for", 1, true) then hints = comprehension_hints(hints) end
    if hints:find("lambda", 1, true) then hints = lambda_hints(hints) end
  end
  if hints == original then return end
  for i, part in ipairs(vim.split(hints, "\n", { plain = true })) do
    rows[first + i - 1].text = part
  end
end

local function scopes(lines, python, index)
  local rows, scope = {}, {}
  local quote, depth, continued = nil, 0, false
  local first = 1
  for i, text in ipairs(lines) do
    local declaration, blank_scope
    if python then
      -- Indentation only changes scope at the beginning of a logical line.
      local starts_line = depth == 0 and not quote and not continued
      text, quote = python_code(text, quote)
      continued = text:sub(-1) == "\\"
      if starts_line and text:find("%S") then
        local indent = vim.fn.strdisplaywidth(text:match("^%s*"))
        scope = enclosing(scope, indent)
        local header = text:gsub("^%s*async%s+", "")
        local class = header:match("^%s*class%s+(.+)")
        local signature = class or header:match("^%s*def%s+(.+)")
        if signature then
          declaration = signature:match("^" .. python_word)
          scope = { parent = scope, indent = indent, is_class = class ~= nil }
        end
      elseif i == index and starts_line then
        -- Dedenting a blank insertion line should not suggest a closed function's locals.
        -- Blank lines cannot change the real scope of subsequent Python statements.
        blank_scope = enclosing(scope, vim.fn.strdisplaywidth(lines[i]:match("^%s*")))
      end
      -- A multi-line signature or call can have its closing bracket at column zero.
      for bracket in text:gmatch("[(){}%[%]]") do
        depth = math.max(0, depth + (opening[bracket] and 1 or -1))
      end
    end
    rows[i] = { scope = blank_scope or scope, declaration = declaration, text = text }
    if python and depth == 0 and not continued and not quote then
      statement_hints(rows, first, i, index)
      first = i + 1
    end
  end
  return rows
end

local function line_names(text, cursor_line, python)
  if not python then
    local current
    if cursor_line and vim.fn.match(cursor_line:sub(vim.fn.col(".")), [[^\k]]) == 0 then
      current = vim.fn.expand("<cword>")
    end
    return vim.fn.split(text, [[\%(\k\@!.\)\+]]), current
  end
  local tokens = {}
  for token in text:gmatch(python_word) do tokens[#tokens + 1] = token end
  if cursor_line then
    -- The comment and string filter changes byte positions, so locate the cursor
    -- in the unmodified line before checking its name against the filtered tokens.
    local col = vim.fn.col(".")
    for first, token, last in cursor_line:gmatch("()(" .. python_word .. ")()") do
      if first <= col and col < last then return tokens, token end
    end
  end
  return tokens
end

local function nearby_names(lines, index, python)
  local rows = scopes(lines, python, index)
  local names, seen = {}, {}
  local function add(name)
    if #names >= 200 or name == "" or #name > 128 or seen[name] or name:match("^%d")
      or (python and reserved[name]) then return end
    names[#names + 1], seen[name] = name, true
  end
  local scope = rows[index].scope
  local function visit(i)
    local row = rows[i]
    if not row then return end
    if row.scope == scope then
      local tokens, current = line_names(row.text, i == index and lines[i], python)
      if current and vim.tbl_contains(tokens, current) then add(current) end
      for _, token in ipairs(tokens) do add(token) end
    elseif row.declaration and row.scope.parent == scope then
      -- A sibling function is visible, but its parameters and body are not.
      add(row.declaration)
    end
  end
  while scope and #names < 200 do
    visit(index)
    for distance = 1, math.max(index - 1, #rows - index) do
      visit(index - distance)
      visit(index + distance)
      if #names >= 200 then break end
    end
    scope = scope.parent
    -- Python class bodies do not enclose methods lexically. An explicit
    -- self.name still contributes its tokens when scanning the method itself.
    while scope and scope.is_class do scope = scope.parent end
  end
  return names
end

function M.capture()
  local buf = vim.api.nvim_get_current_buf()
  if vim.bo[buf].buftype ~= "" then error("Open a normal code buffer first") end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local first, lines = excerpt(buf, cursor[1])
  local code = table.concat(lines, "\n")
  local identifiers = nearby_names(lines, cursor[1] - first + 1, vim.bo[buf].filetype == "python")
  local files = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].buflisted then
      local name = vim.api.nvim_buf_get_name(b)
      if name ~= "" and #files < 30 then files[#files + 1] = name end
    end
  end
  local mode = vim.api.nvim_get_mode().mode
  local selection, selection_state, selection_offset = "", nil, nil
  if mode == "v" or mode == "V" then
    local anchor = vim.fn.getpos("v")
    local endpoint = vim.fn.getpos(".")
    local a, b = anchor[2], cursor[1]
    if a > b then a, b = b, a end
    if b - a + 1 > 200 then error("Select at most 200 lines") end
    if vim.fn.exists("*getregion") ~= 1 then
      error("Update Neovim to capture Visual selections, or use Normal or Insert mode")
    end
    -- Let Neovim resolve byte columns, Unicode, reversed and exclusive selections.
    selection = table.concat(vim.fn.getregion(anchor, endpoint, { type = mode }), "\n")
    if mode == "V" then selection = selection .. "\n" end
    if #selection > max_bytes then error("Selection is too large") end
    -- Text alone cannot identify an anchor change, especially in linewise mode.
    -- Encode a stable array as a string so the app can round-trip it unchanged.
    selection_state = vim.json.encode({ anchor, endpoint, vim.o.selection, vim.wo.virtualedit })
    -- Keep the exact occurrence even when the selection is reversed or its text repeats.
    -- getpos columns are one-based bytes. Virtual positions need not map to source bytes.
    if a >= first and b < first + #lines then
      local offset = 0
      for i = 1, a - first do offset = offset + #lines[i] + 1 end
      if mode == "V" then
        selection_offset = offset
      elseif anchor[4] == 0 and endpoint[4] == 0 then
        local col = anchor[2] == a and anchor[3] or endpoint[3]
        if a == b then col = math.min(anchor[3], endpoint[3]) end
        offset = offset + col - 1
        if #selection > 0 and code:sub(offset + 1, offset + #selection) == selection then
          selection_offset = offset
        end
      end
    end
  end
  return {
    sessionID = session_id(),
    file = vim.api.nvim_buf_get_name(buf), filetype = vim.bo[buf].filetype,
    buffer = buf, window = vim.api.nvim_get_current_win(),
    changedtick = vim.api.nvim_buf_get_changedtick(buf),
    row = cursor[1], column = cursor[2], mode = mode,
    startLine = first, code = code, selection = selection, selectionState = selection_state,
    selectionOffset = selection_offset, identifiers = identifiers, openFiles = files,
  }
end

-- A Visual $ motion can include the line break in nvim_paste even though
-- getregion (and the syntax check) only sees text up to the end of the line.
-- Replace precisely those bytes, including when the selection spans the excerpt.
local function replace_characters(selection, text)
  local start, finish = vim.fn.getpos("v"), vim.fn.getpos(".")
  if start[2] > finish[2] or (start[2] == finish[2] and start[3] > finish[3]) then
    start, finish = finish, start
  end
  if start[4] ~= 0 or finish[4] ~= 0 then
    error("Select text without virtual columns before recording")
  end
  local row, col = start[2] - 1, start[3] - 1
  local selected = vim.split(selection, "\n", { plain = true })
  local last_row = row + #selected - 1
  local last_col = (#selected == 1 and col or 0) + #selected[#selected]
  local actual = vim.api.nvim_buf_get_text(0, row, col, last_row, last_col, {})
  if not vim.deep_equal(actual, selected) then error("Cannot locate the Visual selection") end

  -- Match nvim_paste's handling of CR, LF and CRLF. Place the cursor on
  -- the last complete character, even for multibyte and combining characters.
  local replacement = vim.split(text:gsub("\r\n?", "\n"), "\n", { plain = true })
  local tail = math.max(0, vim.fn.match(replacement[#replacement], ".$"))
  vim.api.nvim_buf_set_text(0, row, col, last_row, last_col, replacement)
  vim.api.nvim_win_set_cursor(0, { row + #replacement, (#replacement == 1 and col or 0) + tail })
  vim.cmd("normal! \27")
end

-- A linewise edit replaces rows. The final newline terminates the last
-- replacement row and must neither join the next row nor add one at EOF.
local function replace_lines(selection, text)
  local first = math.min(vim.fn.line("v"), vim.fn.line(".")) - 1
  local selected = vim.split(selection:sub(1, -2), "\n", { plain = true })
  local stop = first + #selected
  local actual = vim.api.nvim_buf_get_lines(0, first, stop, true)
  if not vim.deep_equal(actual, selected) then error("Cannot locate the selected lines") end
  local normalized = text:gsub("\r\n?", "\n"):gsub("\n$", "")
  local replacement = vim.split(normalized, "\n", { plain = true })
  vim.api.nvim_buf_set_lines(0, first, stop, true, replacement)
  vim.api.nvim_win_set_cursor(0, { first + 1, 0 })
  vim.cmd("normal! \27")
end

function M.apply(path)
  local payload = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  local before, now = payload.context, M.capture()
  -- Renaming a file or changing its language does not increment changedtick.
  for _, key in ipairs({
    "sessionID",
    "buffer", "window", "file", "filetype", "changedtick", "row", "column", "mode", "selection", "selectionState", "selectionOffset",
  }) do
    if before[key] ~= now[key] then
      error("Neovim changed while generating. Output is available in VoiceCode; nothing was inserted.")
    end
  end
  if not vim.bo.modifiable or vim.bo.readonly then error("Buffer is read-only") end
  if not (now.mode == "n" or now.mode == "i" or now.mode == "v" or now.mode == "V") then
    error("Use Normal, Insert, or Visual mode before recording")
  end
  if now.mode == "v" then
    replace_characters(now.selection, payload.text)
  elseif now.mode == "V" then
    replace_lines(now.selection, payload.text)
  elseif not vim.api.nvim_paste(payload.text, true, -1) then
    error("Neovim refused the paste")
  end
  return "inserted"
end

return M
