local bridge = dofile("Sources/VoiceCode/Resources/neovim.lua")
local function check(value, message) if not value then error(message) end end
local function reset()
  vim.cmd("enew!")
  vim.bo.filetype = "python"
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "user_count = 7", "retry_count = 3", "" })
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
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

reset()
snapshot = bridge.capture()
ok, result = apply(snapshot, "print('é 🐍')\n# <Esc>:quit!<CR>")
check(ok, tostring(result))
check(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("<Esc>:quit!<CR>", 1, true), "Treat key notation as literal text")
print("Neovim integration: 11 checks passed")
