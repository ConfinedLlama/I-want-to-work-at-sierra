-- Loaded over Neovim's local RPC socket. No user configuration changes required.
local M = {}

local max_bytes = 24000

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

function M.capture()
  local buf = vim.api.nvim_get_current_buf()
  if vim.bo[buf].buftype ~= "" then error("Open a normal code buffer first") end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local first, lines = excerpt(buf, cursor[1])
  local code = table.concat(lines, "\n")
  local seen, identifiers, files = {}, {}, {}
  for name in code:gmatch("[%a_][%w_]*") do
    if not seen[name] and #identifiers < 200 then
      identifiers[#identifiers + 1] = name
      seen[name] = true
    end
  end
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].buflisted then
      local name = vim.api.nvim_buf_get_name(b)
      if name ~= "" and #files < 30 then files[#files + 1] = name end
    end
  end
  local mode = vim.api.nvim_get_mode().mode
  local selection, selection_state = "", nil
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
  end
  return {
    file = vim.api.nvim_buf_get_name(buf), filetype = vim.bo[buf].filetype,
    buffer = buf, window = vim.api.nvim_get_current_win(),
    changedtick = vim.api.nvim_buf_get_changedtick(buf),
    row = cursor[1], column = cursor[2], mode = mode,
    startLine = first, code = code, selection = selection, selectionState = selection_state,
    identifiers = identifiers, openFiles = files,
  }
end

function M.apply(path)
  local payload = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  local before, now = payload.context, M.capture()
  -- Renaming a file or changing its language does not increment changedtick.
  for _, key in ipairs({
    "buffer", "window", "file", "filetype", "changedtick", "row", "column", "mode", "selection", "selectionState",
  }) do
    if before[key] ~= now[key] then
      error("Neovim changed while generating. Output is available in VoiceCode; nothing was inserted.")
    end
  end
  if not vim.bo.modifiable or vim.bo.readonly then error("Buffer is read-only") end
  if not (now.mode == "n" or now.mode == "i" or now.mode == "v" or now.mode == "V") then
    error("Use Normal, Insert, or Visual mode before recording")
  end
  -- nvim_paste treats generated text as literal text, never as Normal-mode commands.
  if not vim.api.nvim_paste(payload.text, true, -1) then error("Neovim refused the paste") end
  return "inserted"
end

return M
