local bridge = dofile("Sources/VoiceCode/Resources/neovim.lua")
local checks = 0
local function check(value, message)
  if not value then error(message) end
  checks = checks + 1
end
local function reset(lines)
  vim.cmd("normal! \27")
  vim.cmd("enew!")
  vim.o.selection = "inclusive"
  vim.wo.virtualedit = ""
  vim.bo.filetype = "python"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines or { "user_count = 7", "retry_count = 3", "" })
  vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(0), 0 })
end
local function apply(snapshot, text)
  local path = vim.fn.tempname()
  vim.fn.writefile({ vim.json.encode({ context = snapshot, text = text }) }, path)
  local ok, result = pcall(bridge.apply, path)
  vim.fn.delete(path)
  return ok, result
end

reset()
local snapshot = bridge.capture()
check(snapshot.row == 3 and snapshot.startLine == 1, "Cursor and line origin")
check(vim.tbl_contains(snapshot.identifiers, "user_count"), "Real identifier captured")
check(snapshot.code:find("retry_count = 3", 1, true), "Nearby code captured")
local ok, result = apply(snapshot, "user_count += 1\nprint(user_count)")
check(ok, tostring(result))
check(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("user_count += 1", 1, true), "Literal insertion")

reset()
snapshot = bridge.capture()
vim.api.nvim_buf_set_lines(0, 0, 1, false, { "user_count = 99" })
ok = apply(snapshot, "must_not_appear")
check(not ok, "Reject changed buffer")
check(not table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("must_not_appear", 1, true), "No stale write")

reset()
snapshot = bridge.capture()
vim.api.nvim_win_set_cursor(0, { 1, 0 })
ok = apply(snapshot, "must_not_appear")
check(not ok, "Reject changed cursor")

reset()
snapshot = bridge.capture()
vim.bo.readonly = true
ok = apply(snapshot, "must_not_appear")
check(not ok, "Reject read-only buffer")
vim.bo.readonly = false

reset()
snapshot = bridge.capture()
vim.cmd("enew!")
ok = apply(snapshot, "must_not_appear")
check(not ok, "Reject switched buffer")

for _, change in ipairs({ "rename", "language" }) do
  reset()
  vim.api.nvim_buf_set_name(0, vim.fn.tempname() .. ".py")
  snapshot = bridge.capture()
  if change == "rename" then
    vim.cmd("file " .. vim.fn.fnameescape(vim.fn.tempname() .. ".py"))
  else
    vim.bo.filetype = "lua"
  end
  local revised = bridge.capture()
  check(revised.buffer == snapshot.buffer and revised.changedtick == snapshot.changedtick,
    change .. " leaves the buffer number and text revision unchanged")
  ok, result = apply(snapshot, "must_not_appear")
  check(not ok and tostring(result):find("Neovim changed", 1, true),
    "Reject a stale context after " .. change)
  check(vim.api.nvim_get_current_line() == "", change .. " does not paste into the new context")
end

reset()
snapshot = bridge.capture()
ok, result = apply(snapshot, "print('é 🐍')\n# <Esc>:quit!<CR>")
check(ok, tostring(result))
check(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("<Esc>:quit!<CR>", 1, true), "Treat key notation as literal text")

local selections = {
  { "characterwise", { "user_count = 7" }, "gg0ve", "user_count", { "replacement = 7" } },
  { "reversed", { "user_count = 7" }, "gg0veo", "user_count", { "replacement = 7" } },
  { "Unicode", { "café🐍 = value" }, "gg0v4l", "café🐍", { "replacement = value" } },
  { "combining Unicode", { "é🐍 = value" }, "gg0vl", "é🐍", { "replacement = value" } },
  { "exclusive Unicode", { "café🐍 = value" }, "gg0v5l", "café🐍", { "replacement = value" }, "exclusive" },
  { "reversed exclusive", { "café🐍 = value" }, "gg0v5lo", "café🐍", { "replacement = value" }, "exclusive" },
  { "multiline", { "abcde", "middle", "uvwxyz" }, "gg02lv2j03l", "cde\nmiddle\nuvwx", { "abreplacementyz" } },
  { "reversed multiline", { "abcde", "middle", "uvwxyz" }, "gg02lv2j03lo", "cde\nmiddle\nuvwx", { "abreplacementyz" } },
  { "linewise", { "  first", "  second", "third" }, "gg0Vj", "  first\n  second\n", { "replacement", "third" }, nil, "replacement\n" },
  { "reversed linewise", { "  first", "  second", "third" }, "gg0Vjo", "  first\n  second\n", { "replacement", "third" }, nil, "replacement\n" },
  { "single exclusive character", { "é🐍" }, "gg0v", "é", { "replacement🐍" }, "exclusive" },
}
for _, case in ipairs(selections) do
  reset(case[2])
  vim.o.selection = case[6] or "inclusive"
  vim.cmd("normal! " .. case[3])
  local tick, mode = vim.api.nvim_buf_get_changedtick(0), vim.api.nvim_get_mode().mode
  snapshot = bridge.capture()
  check(snapshot.selection == case[4], case[1] .. " exact selected text: " .. vim.json.encode(snapshot.selection))
  check(type(snapshot.selectionState) == "string", case[1] .. " captures endpoints")
  check(vim.api.nvim_get_mode().mode == mode and vim.api.nvim_buf_get_changedtick(0) == tick,
    case[1] .. " capture preserves editor state")
  ok, result = apply(snapshot, case[7] or "replacement")
  check(ok, case[1] .. " paste: " .. tostring(result))
  check(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), case[5]), case[1] .. " replaces only selected text")
end

reset({ "alpha = beta + gamma" })
vim.cmd("normal! gg0v4l")
snapshot = bridge.capture()
vim.cmd("normal! olo")
local changed = bridge.capture()
check(snapshot.row == changed.row and snapshot.column == changed.column, "Reproduce anchor-only movement")
ok = apply(snapshot, "must_not_appear")
check(not ok and vim.api.nvim_get_current_line() == "alpha = beta + gamma", "Reject changed characterwise anchor")

reset({ "alpha", "beta" })
vim.cmd("normal! gg0Vj")
snapshot = bridge.capture()
vim.cmd("normal! olo")
changed = bridge.capture()
check(snapshot.selection == changed.selection and snapshot.column == changed.column, "Linewise text and cursor remain identical")
check(snapshot.selectionState ~= changed.selectionState, "Linewise anchor changes selection identity")
ok = apply(snapshot, "must_not_appear")
check(not ok and vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "alpha", "beta" }),
  "Reject changed linewise anchor without editing")

reset({ "a" })
vim.wo.virtualedit = "all"
vim.cmd("normal! gg0Vl")
snapshot = bridge.capture()
vim.cmd("normal! l")
changed = bridge.capture()
check(snapshot.selection == changed.selection and snapshot.column == changed.column,
  "Virtual cursor offset changes without changing selected text or byte column")
ok = apply(snapshot, "must_not_appear")
check(not ok and vim.api.nvim_get_current_line() == "a", "Reject changed virtual cursor offset")

reset({ "alpha" })
vim.cmd("normal! gg0v")
snapshot = bridge.capture()
vim.o.selection = "exclusive"
changed = bridge.capture()
check(snapshot.selection == changed.selection, "Selection option can change without changing text")
ok = apply(snapshot, "must_not_appear")
check(not ok and vim.api.nvim_get_current_line() == "alpha", "Reject changed selection option")

reset({ "alpha" })
vim.cmd("normal! gg0v")
snapshot = bridge.capture()
snapshot.selectionState = nil
ok = apply(snapshot, "must_not_appear")
check(not ok and vim.api.nvim_get_current_line() == "alpha", "Reject legacy Visual snapshots without endpoints")

reset()
snapshot = bridge.capture()
check(snapshot.selectionState == nil, "Normal-mode context stays compatible with legacy snapshots")

local many_lines = {}
for i = 1, 201 do many_lines[i] = "line" end
reset(many_lines)
vim.cmd("normal! ggV199j")
check(pcall(bridge.capture), "Accept exactly 200 selected lines")
vim.cmd("normal! j")
ok, result = pcall(bridge.capture)
check(not ok and tostring(result):find("Select at most 200 lines", 1, true), "Reject 201 selected lines")
print("Neovim integration: " .. checks .. " checks passed")
