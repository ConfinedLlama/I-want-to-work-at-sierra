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
  return ok and result == "inserted", result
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
ok, result = apply(snapshot, "must_not_appear")
check(not ok and result == "stale", "Reject changed buffer")
check(not table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("must_not_appear", 1, true), "No stale write")

reset()
snapshot = bridge.capture()
vim.api.nvim_win_set_cursor(0, { 1, 0 })
ok = apply(snapshot, "must_not_appear")
check(not ok, "Reject changed cursor")

reset()
snapshot = bridge.capture()
vim.bo.readonly = true
ok, result = apply(snapshot, "must_not_appear")
check(not ok and result == "readOnly", "Reject read-only buffer")
vim.bo.readonly = false

reset()
snapshot = bridge.capture()
local code_buffer = vim.api.nvim_get_current_buf()
vim.cmd("enew!")
vim.bo.buftype = "nofile"
ok, result = apply(snapshot, "must_not_appear")
check(not ok and result == "stale", "A special buffer reports a stale target instead of raising")
check(vim.api.nvim_get_current_line() == "", "No write into the special buffer")
check(not table.concat(vim.api.nvim_buf_get_lines(code_buffer, 0, -1, false), "\n"):find("must_not_appear", 1, true),
  "No write into the original buffer")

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
  check(not ok and result == "stale",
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
  { "line without terminator", { "def f():", "    x = 1", "    return x" }, "2G0V", "    x = 1\n", { "def f():", "    x = 2", "    return x" }, nil, "    x = 2" },
  { "final line", { "a", "b" }, "G0V", "b\n", { "a", "猫" }, nil, "猫\n" },
  { "last blank line", { "a", "b", "" }, "2G0V", "b\n", { "a", "cat", "dog", "" }, nil, "cat\r\ndog" },
  { "whole file reversed", { "a", "b" }, "G0Vk", "a\nb\n", { "one", "" }, nil, "one\n\n" },
  { "single exclusive character", { "é🐍" }, "gg0v", "é", { "replacement🐍" }, "exclusive" },
  { "end of line", { "  def price(): return 1", "# notes" }, "gg^v$", "def price(): return 1", { "  replacement", "# notes" } },
  { "reversed end", { "  café🐍", "# notes" }, "gg^v$o", "café🐍", { "  replacement", "# notes" } },
  { "exclusive end", { "café🐍", "next" }, "gg^vj0", "café🐍", { "replacement", "next" }, "exclusive" },
  { "multiline end", { "a", "猫", "next" }, "gg0vj$", "a\n猫", { "α", "β🐍", "next" }, nil, "α\r\nβ🐍", { 2, #"β" } },
}
for _, case in ipairs(selections) do
  reset(case[2])
  vim.o.selection = case[6] or "inclusive"
  vim.cmd("normal! " .. case[3])
  local tick, mode = vim.api.nvim_buf_get_changedtick(0), vim.api.nvim_get_mode().mode
  snapshot = bridge.capture()
  check(snapshot.selection == case[4], case[1] .. " exact selected text: " .. vim.json.encode(snapshot.selection))
  check(type(snapshot.selectionState) == "string", case[1] .. " captures endpoints")
  if mode == "v" then
    local offset = snapshot.selectionOffset
    check(offset and snapshot.code:sub(offset + 1, offset + #case[4]) == case[4],
      case[1] .. " maps to the selected bytes in the excerpt")
  elseif mode == "V" then
    local offset = snapshot.selectionOffset
    check(offset and snapshot.code:sub(offset + 1, offset + #case[4] - 1) == case[4]:sub(1, -2),
      case[1] .. " maps to whole rows even at end of file")
  end
  check(vim.api.nvim_get_mode().mode == mode and vim.api.nvim_buf_get_changedtick(0) == tick,
    case[1] .. " capture preserves editor state")
  ok, result = apply(snapshot, case[7] or "replacement")
  check(ok, case[1] .. " paste: " .. tostring(result))
  check(vim.api.nvim_get_mode().mode == "n", case[1] .. " leaves Visual mode")
  check(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), case[5]), case[1] .. " replaces only selected text")
  if case[8] then
    check(vim.deep_equal(vim.api.nvim_win_get_cursor(0), case[8]), "Cursor rests on the last pasted character")
  end
end

reset({ "a", "preserve" })
vim.wo.virtualedit = "all"
vim.cmd("normal! gg0v3l")
snapshot = bridge.capture()
ok, result = apply(snapshot, "invalid")
check(not ok and result == "virtualSelection"
  and vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "a", "preserve" }),
  "Reject character ranges in virtual space without changing the buffer")

reset({ "label = '🐍'", "data = {'猫': 1, '猫': 1,}" })
vim.cmd("normal! G0f,f'vf,o")
snapshot = bridge.capture()
check(snapshot.selection == "'猫': 1," and snapshot.selectionOffset == #"label = '🐍'\ndata = {'猫': 1, ",
  "Reversed selection identifies the second identical dictionary entry by byte offset")
snapshot.selectionOffset = 0
ok = apply(snapshot, "invalid")
check(not ok, "Never replace text after the byte offset changes")

reset(vim.fn["repeat"]({ "a" }, 125))
vim.cmd("normal! ggvG")
snapshot = bridge.capture()
check(snapshot.startLine > 1 and snapshot.selectionOffset == nil,
  "Do not guess the selection start outside the excerpt")
ok = apply(snapshot, "literal <Esc>")
check(ok and vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { "literal <Esc>" }),
  "Literal dictation can still replace a verified range outside the excerpt")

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

local crowded = {}
for i = 1, 250 do crowded[i] = "value_" .. i .. " = '" .. string.rep("猫", 100) .. "'" end
crowded[125] = "    account_total += 1"
reset(crowded)
vim.api.nvim_win_set_cursor(0, { 125, 6 })
snapshot = bridge.capture()
local excerpt = vim.split(snapshot.code, "\n", { plain = true })
local last = snapshot.startLine + #excerpt - 1
check(#snapshot.code <= 24000 and snapshot.startLine < 125 and last > 125,
  "Fit complete code lines on both sides of the cursor into the byte budget")
check(snapshot.code == table.concat(crowded, "\n", snapshot.startLine, last),
  "The excerpt is contiguous and keeps Unicode intact")
check(snapshot.column == 6 and excerpt[126 - snapshot.startLine] == crowded[125],
  "The original byte column still points into the correct source line")
check(vim.tbl_contains(snapshot.identifiers, "account_total"), "Keep nearby identifiers in large files")
ok, result = apply(snapshot, "example")
check(ok and vim.api.nvim_get_current_line():find("example", 1, true),
  "Allow insertion into a bounded large-file snapshot")

local oversized = string.rep("🐍", 6001)
reset({ "before", oversized, "left", "cursor", "right", oversized, "after" })
vim.api.nvim_win_set_cursor(0, { 4, 0 })
snapshot = bridge.capture()
check(snapshot.startLine == 3 and snapshot.code == "left\ncursor\nright",
  "Stop each side at the first line that cannot fit")
vim.cmd("normal! ggV3j")
ok, result = pcall(bridge.capture)
check(not ok and tostring(result):find("Selection is too large", 1, true),
  "Never silently crop a Visual selection to the smaller excerpt")
vim.cmd("normal! \27")
vim.api.nvim_win_set_cursor(0, { 2, 4 })
ok, result = pcall(bridge.capture)
check(not ok and tostring(result):find("cursor line", 1, true),
  "Refuse a cursor line that would require truncating byte columns")
reset({ string.rep("猫", 8000) })
check(#bridge.capture().code == 24000, "Accept exactly 24,000 UTF-8 bytes")
reset({ "first", string.rep("x", 23994) })
check(bridge.capture().startLine == 1, "Count the newline between two lines exactly once")
reset({ "first", string.rep("x", 23995) })
check(bridge.capture().startLine == 2, "A newline that would overflow the budget excludes its line")

local distant = {}
for i = 1, 96 do
  distant[i] = ("far_%d, other_%d, old_%d = (1, 2, 3)"):format(i, i, i)
end
vim.list_extend(distant, {
  "def track(user_count):", "    retry_count = 1",
  "    total = user_count + retry_count", "    return total",
})
reset(distant)
vim.api.nvim_win_set_cursor(0, { 99, 14 })
snapshot = bridge.capture()
check(snapshot.identifiers[1] == "user_count", "Hint the symbol under the cursor first")
check(#snapshot.identifiers == 200 and not vim.tbl_contains(snapshot.identifiers, "far_1"),
  "Apply the token limit after prioritizing names near the cursor")
local hints = vim.list_slice(snapshot.identifiers, 1, 60)
check(vim.tbl_contains(hints, "retry_count") and vim.tbl_contains(hints, "total"),
  "Keep the active function's locals within Whisper's initial hints")

reset({
  "global_count = 0",
  "async def add(", "    user_count: int,", "    用户数: int,", "):",
  "    café = user_count",
  "    def unrelated(private_count):",
  "        sibling_only = private_count",
  "    # retry_count should not be a hint",
  "    text = 'word_count # ignored'  # another_comment",
  '    message = """doc_count', "    def fake(ghost_name):", '    """',
  "    return café + 用户数",
})
vim.api.nvim_win_set_cursor(0, { 14, 12 })
snapshot = bridge.capture()
local prioritized = snapshot.identifiers
check(prioritized[1] == "café" and vim.tbl_contains(prioritized, "用户数"),
  "Capture complete Unicode identifiers without ASCII fragments")
check(vim.tbl_contains(prioritized, "user_count") and vim.tbl_contains(prioritized, "unrelated"),
  "Preserve parameters and the callable name of a nested function")
check(prioritized[#prioritized] == "global_count", "Local names precede more distant module names")
for _, excluded in ipairs({
  "private_count", "sibling_only", "retry_count", "word_count", "another_comment",
  "doc_count", "ghost_name", "caf", "async", "def", "return",
}) do
  check(not vim.tbl_contains(prioritized, excluded), "Exclude unrelated Python hint " .. excluded)
end
check(snapshot.code:find("sibling_only", 1, true), "Hint filtering does not rewrite the source excerpt")

reset({ "def related(parent_count):", "    def nested(local_count):", "        return local_count",
  "def unrelated(private_count):", "    return private_count" })
vim.api.nvim_win_set_cursor(0, { 3, 17 })
snapshot = bridge.capture()
check(snapshot.identifiers[1] == "local_count" and vim.tbl_contains(snapshot.identifiers, "parent_count"),
  "Capture nested function parameters and enclosing variables")
check(not vim.tbl_contains(snapshot.identifiers, "private_count"), "Do not leak parameters from a later function")

for _, continuation in ipairs({
  { "    local_count = subtotal + \\", "discount" },
  { "    local_count = subtotal + \\", "discount + \\", "fees" },
  { "    label = 'first\\", "hidden_text' + suffix" },
  { '    label = """first', 'hidden_text""" + suffix' },
}) do
  local source = { "def report(user_count):" }
  vim.list_extend(source, continuation)
  vim.list_extend(source, { "    return user_count", "order_count = 2" })
  reset(source)
  local outside = bridge.capture().identifiers
  check(vim.tbl_contains(outside, "report") and not vim.tbl_contains(outside, "user_count")
      and not vim.tbl_contains(outside, "discount") and not vim.tbl_contains(outside, "suffix"),
    "A column-zero continuation cannot leak a function's names into module hints")
  vim.api.nvim_win_set_cursor(0, { #source - 1, 4 })
  local inside = bridge.capture().identifiers
  check(vim.tbl_contains(inside, continuation[1]:find("label") and "suffix" or "subtotal")
      and not vim.tbl_contains(inside, "hidden_text"),
    "Keep the continued expression in scope and exclude string content")
end

reset({ "def report(user_count):", "    return user_count  # ignored \\", "order_count = 2" })
check(not vim.tbl_contains(bridge.capture().identifiers, "user_count"),
  "A trailing backslash in a comment cannot continue the function body")

reset({ "class Ledger:", "    def update(self, user_count):", "        def unrelated(private_count):",
  "            return private_count", "        ", "        match_count = user_count" })
vim.api.nvim_win_set_cursor(0, { 5, 7 })
snapshot = bridge.capture()
check(vim.tbl_contains(snapshot.identifiers, "user_count") and not vim.tbl_contains(snapshot.identifiers, "private_count"),
  "On an indented blank line, use the parent scope after a nested function")
check(vim.tbl_contains(snapshot.identifiers, "match_count"), "A blank cursor row preserves later local bindings")

reset({
  "def make_ledger(outer):",
  "    class Ledger:",
  "        retry_count = 10",
  "        def update(self, user_count):",
  "            return user_count",
  "        def reset(self):",
  "            return self.retry_count",
  "    return Ledger",
})
vim.api.nvim_win_set_cursor(0, { 5, 19 })
local method = bridge.capture().identifiers
check(method[1] == "user_count" and not vim.tbl_contains(method, "retry_count"),
  "A class attribute is not a second bare counter in a method")
check(not vim.tbl_contains(method, "reset") and vim.tbl_contains(method, "Ledger"),
  "A sibling method needs a receiver, while the class name is available from its enclosing scope")
check(vim.tbl_contains(method, "outer"), "A method can still see an enclosing function's variables")
vim.api.nvim_win_set_cursor(0, { 3, 8 })
check(bridge.capture().identifiers[1] == "retry_count", "Inside a class body its names remain available")
vim.api.nvim_win_set_cursor(0, { 7, 27 })
check(bridge.capture().identifiers[1] == "retry_count", "Preserve explicit attribute references in methods")

reset({ "result = f'status {value}' + r'raw_text'", "tail = " .. string.rep("x", 129), "ok = result" })
snapshot = bridge.capture()
check(not vim.tbl_contains(snapshot.identifiers, "f") and not vim.tbl_contains(snapshot.identifiers, "r"),
  "String prefixes do not become variable hints")
check(not vim.tbl_contains(snapshot.identifiers, string.rep("x", 129)), "Skip long opaque tokens")
check(#vim.tbl_filter(function(name) return name == "result" end, snapshot.identifiers) == 1, "Deduplicate names")

reset({
  "def build_report(user_count, order_count):",
  "    sent_count = order_count-user_count",
  "    notes = 'ignored_count'; 汇总数 = sent_count",
  "    return sent_count",
  "def after_report():",
  "    return 1",
})
-- Many editing configurations split snake case for word motions or join hyphenated words.
local custom_words = "@,48-57,192-255,-,."
vim.bo.iskeyword = custom_words
vim.api.nvim_win_set_cursor(0, { 2, #"    sent_count = order_count-user" })
local names = bridge.capture().identifiers
check(names[1] == "user_count" and vim.tbl_contains(names, "order_count")
    and vim.tbl_contains(names, "sent_count"), "Python identifiers follow syntax regardless of word motions")
check(vim.tbl_contains(names, "after_report") and not vim.tbl_contains(names, "count")
    and not vim.tbl_contains(names, "count-user"), "Retain whole declarations and exclude name fragments")
vim.api.nvim_win_set_cursor(0, { 3, #"    notes = 'ignored_count'; 汇" })
names = bridge.capture().identifiers
check(names[1] == "汇总数" and not vim.tbl_contains(names, "ignored_count"),
  "Rank Unicode names after a quoted literal by their actual cursor position")
check(vim.bo.iskeyword == custom_words, "Capturing identifiers leaves the user's word settings untouched")

reset({
  "from records import count as total",
  "import analytics.private_count as stats, storage.backup",
  "user_count = 2", "order_count = 3", "",
})
snapshot = bridge.capture()
names = snapshot.identifiers
check(not vim.tbl_contains(names, "count") and vim.tbl_contains(names, "total"),
  "An alias must not suggest a bare count that hides ambiguity between two real counters")
check(vim.tbl_contains(names, "stats") and vim.tbl_contains(names, "storage"),
  "A dotted import binds the alias or its first component")
for _, hidden in ipairs({ "analytics", "private_count", "backup", "records" }) do
  check(not vim.tbl_contains(names, hidden), "Exclude unbound import component " .. hidden)
end
check(snapshot.code:find("from records import count as total", 1, true), "Keep the exact import in the source")

reset({ "total = 1; from .records import count as counter, as数", "count = total + 1", "" })
names = bridge.capture().identifiers
check(vim.tbl_contains(names, "count") and vim.tbl_contains(names, "as数")
    and vim.tbl_contains(names, "counter") and not vim.tbl_contains(names, "records"),
  "Only filter import paths inside the import, preserving unrelated bindings and Unicode names")

reset({
  "def tally():", "    from .counters import (", "        failed_count as failures,  # comment_count",
  "        用户数, success_count,", "    )", "    import auth.token as \\", "        auth_token",
  "    from . import config; enabled = True", "    return failures",
})
vim.api.nvim_win_set_cursor(0, { 4, #"        用户数, suc" })
names = bridge.capture().identifiers
check(names[1] == "success_count" and vim.tbl_contains(names, "用户数"), "Rank the imported name at the cursor")
for _, visible in ipairs({ "failures", "auth_token", "config", "enabled" }) do
  check(vim.tbl_contains(names, visible), "Keep the binding across wrapped imports " .. visible)
end
for _, hidden in ipairs({ "failed_count", "counters", "comment_count", "auth", "token" }) do
  check(not vim.tbl_contains(names, hidden), "Hide wrapped import detail " .. hidden)
end

for _, example in ipairs({
  "samples = [count + 1 for count in records if count > minimum]",
  "samples = {count: len(count) for count in records}",
  "samples = {count for count in records}",
  "samples = sum(count for count in records)",
  "samples = [[value for value in count] for count in records]",
  "samples = [value for count in records for value in count.items()]",
  "samples = {count: value for count, value in records.items()}",
}) do
  reset({ "user_count = 2", "order_count = 3", example, "" })
  names = bridge.capture().identifiers
  check(not vim.tbl_contains(names, "count") and not vim.tbl_contains(names, "value"),
    "Exclude temporary iterator names outside " .. example)
  check(vim.tbl_contains(names, "samples") and vim.tbl_contains(names, "records"),
    "Keep the outer assignment and iterable in " .. example)
end

reset({ "def tally(records):", "    result = [", "        count + offset",
  "        for count in records", "        if valid(count)", "    ]", "    return result" })
names = bridge.capture().identifiers
check(not vim.tbl_contains(names, "count") and vim.tbl_contains(names, "valid")
    and vim.tbl_contains(names, "offset"), "Hide only the iterator after a multiline comprehension")
vim.api.nvim_win_set_cursor(0, { 3, 9 })
check(bridge.capture().identifiers[1] == "count", "Rank the current comprehension's iterator inside the expression")

reset({ "for count in records:", "    pass", "" })
check(vim.tbl_contains(bridge.capture().identifiers, "count"), "A normal for loop keeps its target outside the loop")
reset({ "samples = [record.count for record.count in records]", "" })
check(vim.tbl_contains(bridge.capture().identifiers, "record"), "An attribute target does not bind its receiver")
reset({ "samples = [count for count in count.values()]", "" })
check(vim.tbl_contains(bridge.capture().identifiers, "count"), "The first iterable can reference an outer name")
reset({ "samples = outer_count + sum(outer_count for outer_count in records)", "" })
check(vim.tbl_contains(bridge.capture().identifiers, "outer_count"), "Leave names outside the comprehension intact")
reset({ "samples = [数量 for 数量 in rows if 数量 > minimum]", "" })
names = bridge.capture().identifiers
check(not vim.tbl_contains(names, "数量") and vim.tbl_contains(names, "minimum"),
  "Keep external names in a Unicode iterator's filter")

for _, target in ipairs({
  "(count, tag)", "count, *tag", "[tag, count]", "(tag, (count, *tokens))", "count,",
}) do
  local source = "totals = [count + offset for " .. target .. " in records if count > minimum]"
  reset({ source, "user_count = 2", "order_count = 3", "" })
  names = bridge.capture().identifiers
  check(not vim.tbl_contains(names, "count") and not vim.tbl_contains(names, "tag")
      and not vim.tbl_contains(names, "tokens"), "Hide unpacked iterator names outside " .. target)
  check(vim.tbl_contains(names, "records") and vim.tbl_contains(names, "offset")
      and vim.tbl_contains(names, "minimum"), "Keep outer references around " .. target)
  vim.api.nvim_win_set_cursor(0, { 1, #"totals = [" })
  check(bridge.capture().identifiers[1] == "count", "Use the unpacked iterator at the cursor")
end
reset({ "pairs = [count for (", "    count, tag,", ") in count.items()]", "" })
names = bridge.capture().identifiers
check(vim.tbl_contains(names, "count") and not vim.tbl_contains(names, "tag"),
  "A multiline tuple target does not shadow its iterable")
reset({ "items = [row for row[key] in records]", "" })
names = bridge.capture().identifiers
check(vim.tbl_contains(names, "row") and vim.tbl_contains(names, "key"),
  "A subscript target does not bind the container or index")

for _, expression in ipairs({
  "sorted(records, key=lambda count: count + offset)",
  "(lambda count: count + offset)(seed)",
  "lambda count, /, *, step=default(1, 2): count * step + offset",
  "lambda *counts, **options: count_items(counts, options) + offset",
  "lambda count: lambda factor: count * factor + offset",
  "lambda count=lambda step: step + offset: count(1)",
}) do
  local source = "transform = " .. expression
  reset({ source, "user_count = 1", "order_count = 2", "" })
  snapshot = bridge.capture()
  for _, hidden in ipairs({ "count", "counts", "options", "step", "factor" }) do
    check(not vim.tbl_contains(snapshot.identifiers, hidden), "Hide " .. hidden .. " outside " .. expression)
  end
  check(vim.tbl_contains(snapshot.identifiers, "offset") and vim.tbl_contains(snapshot.identifiers, "transform"),
    "Keep free names and assignment in " .. expression)
  check(snapshot.code:find(source, 1, true), "Hint filtering leaves lambda source unchanged")
end
for _, expression in ipairs({
  "f = lambda count=count: count", "f = (lambda count: count)(count)",
  "f = lambda count: count; count = 1", "f = (lambda count: count, count)",
  "f = [lambda count: count for item in count]",
}) do
  reset({ expression, "" })
  check(vim.tbl_contains(bridge.capture().identifiers, "count"), "Preserve outer count in " .. expression)
end
reset({ "transform = (", "    lambda 数量, step=rate:", "        数量 * step", ")", "" })
names = bridge.capture().identifiers
check(vim.tbl_contains(names, "rate") and not vim.tbl_contains(names, "数量")
    and not vim.tbl_contains(names, "step"), "Keep multiline lambda defaults in the enclosing scope")
vim.api.nvim_win_set_cursor(0, { 3, 8 })
check(bridge.capture().identifiers[1] == "数量", "Rank a lambda parameter in its own expression")
reset({ "scale = lambda \\", "    count, step=base: count * step", "" })
names = bridge.capture().identifiers
check(not vim.tbl_contains(names, "count") and vim.tbl_contains(names, "base"),
  "An explicit line continuation can precede a lambda parameter")

reset({ "let stale = 0", "let current = 1" })
vim.bo.filetype = "javascript"
vim.api.nvim_win_set_cursor(0, { 2, 4 })
snapshot = bridge.capture()
check(snapshot.identifiers[1] == "current" and vim.tbl_contains(snapshot.identifiers, "stale"),
  "Other languages retain cursor-first nearby tokens without Python scoping")

local many_lines = {}
for i = 1, 301 do many_lines[i] = "line" .. i end
reset(many_lines)
vim.api.nvim_win_set_cursor(0, { 151, 0 })
snapshot = bridge.capture()
check(snapshot.startLine == 51 and snapshot.code == table.concat(many_lines, "\n", 51, 251),
  "Preserve the 100-line radius in each direction for short lines")
vim.cmd("normal! ggV199j")
check(pcall(bridge.capture), "Accept exactly 200 selected lines")
vim.cmd("normal! j")
ok, result = pcall(bridge.capture)
check(not ok and tostring(result):find("Select at most 200 lines", 1, true), "Reject 201 selected lines")
print("Neovim integration: " .. checks .. " checks passed")
