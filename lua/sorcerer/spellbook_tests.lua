-- The test results buffer: `spellbook://tests`, where a run of the project's tests is drawn as
-- it goes. spellbook runs the tests (a key, a code action or `:Spellbook test`) and sends the
-- drawing with the notification `sorcerer/testRun`, which a client receives only when it lists
-- it in `init_options.handles`:
--   * `{ run, started = title, lines }`: a run began; the buffer is replaced with these lines;
--   * `{ run, append = { lines } }`: more lines at the end;
--   * `{ run, ended = title, lines }`: the run is over; the buffer is replaced with these lines.
-- A line is `{ text, spans = { { start, end, role } }, target = { uri, line }, fold = n }`:
-- `start` and `end` count UTF-16 code units from the line's start; `target` is where Enter goes
-- (`line` from 0); `fold = n` folds the next n lines under this one, closed. The role of a span
-- is one of a fixed set (passed failed broken skipped name message location output dim key) and
-- is drawn with the highlight group of that name (`SorcererTestPassed`, …). A notification of
-- a run older than one already seen is dropped: a stopped run ends after the new one starts.
--
-- The buffer is made on the first run of a project root, read-only, and kept when its window is
-- closed, so the results come back with `<leader>mr` instead of a run. Its keys: `<CR>` goes to
-- the line's target, `r` runs the last run again, `f` only what failed, `x` stops the run, `q`
-- closes the window. Failures also arrive as ordinary diagnostics, which this file does not
-- draw.
local M = {}

local spellbook = require("sorcerer.spellbook")

M.ns = vim.api.nvim_create_namespace("sorcerer_spellbook_tests")

-- the notifications spellbook draws here, for the client's `init_options.handles`
M.handled = { "sorcerer/testRun" }

-- the scopes a run can have, as the server names them
M.scopes = { "here", "file", "all", "last", "failed" }

-- the highlight group of each role
local GROUPS = {
  passed = "SorcererTestPassed", failed = "SorcererTestFailed", broken = "SorcererTestBroken",
  skipped = "SorcererTestSkipped", name = "SorcererTestName", message = "SorcererTestMessage",
  location = "SorcererTestLocation", output = "SorcererTestOutput", dim = "SorcererTestDim",
  key = "SorcererTestKey",
}

-- every project root's results: root -> { client, buf, win, work_win, run, run_client, lines, folds }
local states = {}

local function say(text, level)
  vim.notify(text, level or vim.log.levels.INFO)
end

-- ---- the highlights ----

-- Whether highlight group NAME has a definition.
local function defined(name)
  return next(vim.api.nvim_get_hl(0, { name = name })) ~= nil
end

-- The look of the failed message: the error colour of the colourscheme, in bold (a link cannot
-- add the bold).
local function message_look()
  local ok, error_look = pcall(vim.api.nvim_get_hl, 0, { name = "DiagnosticError", link = false })
  error_look = ok and error_look or {}
  return { fg = error_look.fg, ctermfg = error_look.ctermfg, bold = true, default = true }
end

-- Define the groups of the roles; each is linked to a group every colourscheme has, and
-- yields to what a colourscheme or you define.
function M.set_highlights()
  local function link(name, to) vim.api.nvim_set_hl(0, name, { link = to, default = true }) end
  link("SorcererTestPassed", "DiagnosticOk")
  link("SorcererTestFailed", "DiagnosticError")
  link("SorcererTestBroken", "DiagnosticWarn")
  link("SorcererTestSkipped", "Comment")
  link("SorcererTestName", defined("Bold") and "Bold" or "Title")
  vim.api.nvim_set_hl(0, "SorcererTestMessage", message_look())
  link("SorcererTestLocation", "Underlined")
  link("SorcererTestOutput", "Comment")
  link("SorcererTestDim", "Comment")
  link("SorcererTestKey", "Special")
end

-- ---- the settings ----

-- The `spellbook.tests` setting: `{ position = "bottom" | "right" | "tab", size = 15 }`, as the
-- status buffer's.
local function window_setting()
  local sorcerer = require("sorcerer")
  local all = sorcerer.opts or sorcerer.defaults
  return all.spellbook.tests or { position = "bottom", size = 15 }
end

-- Whether a key that runs tests first saves the current buffer (`spellbook.save_before_test`,
-- on unless set to false).
local function saves_before_test()
  local sorcerer = require("sorcerer")
  local all = sorcerer.opts or sorcerer.defaults
  return all.spellbook.save_before_test ~= false
end

-- ---- the spans ----

-- The byte index in TEXT of the UTF-16 offset UNITS, clamped to the text's end.
-- Example: in `✗ a`, `✗` is 3 bytes and 1 unit, so units 2 is byte 4.
local function byte_of(text, units)
  local ok, byte
  if vim.fn.has("nvim-0.11") == 1 then
    ok, byte = pcall(vim.str_byteindex, text, "utf-16", units, false)
  else
    ok, byte = pcall(vim.str_byteindex, text, units, true)
  end
  return ok and byte or #text
end

-- The line TEXT as one row: a newline would be refused by the buffer.
local function one_row(text)
  return (tostring(text or ""):gsub("[\r\n]", " "))
end

-- Colour the spans of LINE, drawn on ROW (0-based) of BUF.
local function add_spans(buf, row, line)
  local text = one_row(line.text)
  for _, span in ipairs(line.spans or {}) do
    local group = GROUPS[span.role]
    if group then
      local from, to = byte_of(text, span.start), byte_of(text, span["end"])
      if to > from then vim.api.nvim_buf_set_extmark(buf, M.ns, row, from, { end_col = to, hl_group = group }) end
    end
  end
end

-- ---- the folds ----

-- The ranges `{ from, to }` (rows from 1) that LINES fold, LINES being drawn from row FIRST
-- of TOTAL rows: a line with `fold = n` folds the n lines after it.
local function fold_ranges(lines, first, total)
  local ranges = {}
  for i, line in ipairs(lines) do
    local row = first + i - 1
    if (line.fold or 0) > 0 and row < total then
      table.insert(ranges, { from = row + 1, to = math.min(row + line.fold, total) })
    end
  end
  return ranges
end

-- Fold RANGES in WIN, each closed. Later ones first, so a fold inside another is made before the
-- fold that holds it (a closed fold takes in the whole of any range that touches it).
local function make_folds(win, ranges)
  vim.api.nvim_win_call(win, function()
    for i = #ranges, 1, -1 do
      pcall(vim.cmd, ("silent %d,%dfold"):format(ranges[i].from, ranges[i].to))
    end
  end)
end

-- Fold every range of STATE in its window again, from none.
local function remake_folds(state)
  if not (state.win and vim.api.nvim_win_is_valid(state.win)) then return end
  vim.api.nvim_win_call(state.win, function() vim.cmd("silent! normal! zE") end)
  make_folds(state.win, state.folds)
end

-- ---- the buffer ----

-- Run FN with STATE's buffer writable.
local function drawing(state, fn)
  vim.bo[state.buf].modifiable = true
  fn()
  vim.bo[state.buf].modifiable = false
end

-- Draw LINES from row FIRST (from 0) of STATE's buffer on: the text, then the spans.
local function put_lines(state, first, lines)
  local texts = vim.tbl_map(function(line) return one_row(line.text) end, lines)
  vim.api.nvim_buf_set_lines(state.buf, first, -1, false, texts)
  for i, line in ipairs(lines) do
    add_spans(state.buf, first + i - 1, line)
    state.lines[first + i] = line
  end
end

-- Replace what STATE shows with LINES.
local function replace(state, lines)
  drawing(state, function()
    vim.api.nvim_buf_clear_namespace(state.buf, M.ns, 0, -1)
    state.lines = {}
    put_lines(state, 0, lines)
  end)
  state.folds = fold_ranges(lines, 1, #lines)
  remake_folds(state)
end

-- Add LINES after what STATE shows. The folds already made stay as the reader left them.
local function append(state, lines)
  local first = #state.lines
  drawing(state, function() put_lines(state, first, lines) end)
  local fresh = fold_ranges(lines, first + 1, #state.lines)
  vim.list_extend(state.folds, fresh)
  if state.win and vim.api.nvim_win_is_valid(state.win) then make_folds(state.win, fresh) end
end

-- ---- the window ----

-- Whether STATE's window is open.
local function window_open(state)
  return state and state.win and vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_win_get_buf(state.win) == state.buf
end

-- A quiet look for the results window: no numbers, no wrapping, manual folds (a fold of one
-- line closes too: `foldminlines = 0`).
local function quiet(win)
  for name, value in pairs({
    wrap = false, number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0",
    cursorline = true, list = false, spell = false, winfixheight = true,
    foldmethod = "manual", foldenable = true, foldminlines = 0,
  }) do
    vim.wo[win][name] = value
  end
end

-- The window that shows STATE's buffer in this tab, else in another, or nil.
local function window_of(state)
  local found = vim.fn.win_findbuf(state.buf)
  for _, win in ipairs(found) do
    if vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage() then return win end
  end
  return found[1]
end

-- Split a window where the setting says; the new window is the current one.
local function split_window()
  local setting = window_setting()
  if setting.position == "tab" then
    vim.cmd("tabnew")
  elseif setting.position == "right" then
    vim.cmd(("botright vertical %dsplit"):format(setting.size))
  else
    vim.cmd(("botright %dsplit"):format(setting.size))
  end
end

-- Show STATE's buffer in a window where the setting says, opening one when none shows it. With
-- ENTER the cursor goes there; without, it stays in the window you were in (a run starting
-- does not take it from your code).
local function show_window(state, enter)
  local shown = window_of(state)
  if shown then
    state.win = shown
    if enter then vim.api.nvim_set_current_win(shown) end
    return
  end
  local here = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_config(here).relative == "" then state.work_win = here end
  split_window()
  state.win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(state.win, state.buf)
  quiet(state.win)
  remake_folds(state)
  if not enter and vim.api.nvim_win_get_tabpage(here) == vim.api.nvim_get_current_tabpage() then
    vim.api.nvim_set_current_win(here)
  end
end

-- Close the results window of STATE, keeping its buffer.
local function close_window(state)
  if not window_open(state) then return end
  if not pcall(vim.api.nvim_win_close, state.win, true) then
    vim.api.nvim_win_set_buf(state.win, vim.api.nvim_create_buf(true, false))
  end
end

-- ---- the keys of the buffer ----

-- The window to show code in: the one the run came from, else any ordinary window but the
-- results'.
local function window_for_code(state)
  local work = state.work_win
  if work and vim.api.nvim_win_is_valid(work) and work ~= state.win then return work end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if win ~= state.win and vim.api.nvim_win_get_config(win).relative == "" then return win end
  end
end

-- `<CR>`: go to the target of the line under the cursor, in the window the run came from.
-- Example: on `✗ add_set_appends   workout_test.rs:41`, the cursor lands on line 41 of that file.
local function go_to_target(state)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local line = state.lines[row]
  local target = line and line.target
  if not target then return end
  local win = window_for_code(state)
  if not win then
    split_window()
    win = vim.api.nvim_get_current_win()
  end
  vim.api.nvim_set_current_win(win)
  local at = { line = target.line, character = 0 }
  vim.lsp.util.show_document({ uri = target.uri, range = { start = at, ["end"] = at } }, "utf-16", { focus = true })
end

-- The buffer's keys.
local function bind_keys(state)
  local function map(lhs, fn) vim.keymap.set("n", lhs, fn, { buffer = state.buf, nowait = true }) end
  map("<CR>", function() go_to_target(state) end)
  map("r", function() M.run("last") end)
  map("f", function() M.run("failed") end)
  map("x", M.stop)
  map("q", function() close_window(state) end)
end

-- ---- the state of a root ----

-- The name of a new results buffer: `spellbook://tests`, and for a second project root the
-- root after it, as a buffer's name is one only.
local function buffer_name(root)
  for _, other in pairs(states) do
    if vim.api.nvim_buf_is_valid(other.buf) and vim.api.nvim_buf_get_name(other.buf):find("spellbook://tests", 1, true) then
      return "spellbook://tests " .. root
    end
  end
  return "spellbook://tests"
end

-- Make the results of CLIENT's root: its buffer, empty.
local function new_state(client)
  local root = client.config.root_dir
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = "nofile", "hide", false
  vim.bo[buf].buflisted, vim.bo[buf].modifiable, vim.bo[buf].filetype = false, false, "sorcerer-tests"
  pcall(vim.api.nvim_buf_set_name, buf, buffer_name(root))
  vim.b[buf].spellbook_pane = "tests"
  local state = { client = client, root = root, buf = buf, run = 0, lines = {}, folds = {} }
  bind_keys(state)
  return state
end

-- The results of CLIENT's root, made on first use and kept after that.
local function state_of(client)
  local root = client.config.root_dir
  local state = states[root]
  if not (state and vim.api.nvim_buf_is_valid(state.buf)) then
    state = new_state(client)
    states[root] = state
  end
  state.client = client
  return state
end

-- The results whose buffer is the current one, or nil.
local function state_in_buffer()
  local buf = vim.api.nvim_get_current_buf()
  for _, state in pairs(states) do
    if state.buf == buf then return state end
  end
end

-- The spellbook client to ask from here: the one of the results buffer you are in, else the one
-- of the current file. Says so when there is none.
local function client_here()
  local in_results = state_in_buffer()
  if in_results then return in_results.client end
  local client = spellbook.client_here()
  if not client then
    say("spellbook: open a file in the project first (and check `spellbook.enabled` and that the spellbook binary is installed)", vim.log.levels.WARN)
  end
  return client
end

-- ---- the notification ----

-- A `sorcerer/testRun` notification from the client of CLIENT_ID.
function M.handle(client_id, params)
  local client = vim.lsp.get_client_by_id(client_id)
  if not client or type(params) ~= "table" or type(params.run) ~= "number" then return end
  local state = state_of(client)
  -- Run numbers start at 1 for each server process, so a restarted server's runs are below the
  -- last one seen; the latest run is only compared with runs of the same client.
  if state.run_client ~= client_id then state.run, state.run_client = 0, client_id end
  if params.run < state.run then return end
  state.run = params.run
  if params.started then
    state.title = params.started
    replace(state, params.lines or {})
    show_window(state, false)
  elseif params.append then
    append(state, params.append)
  elseif params.ended then
    state.title = params.ended
    replace(state, params.lines or {})
  end
end

-- The part of a client's config that makes it draw: the init option that tells the server to
-- send the notification, and its handler.
function M.client_config()
  return {
    init_options = { handles = vim.deepcopy(M.handled) },
    handlers = {
      ["sorcerer/testRun"] = function(_, result, ctx) M.handle(ctx.client_id, result) end,
    },
  }
end

-- ---- running ----

-- The `uri` of the current buffer's file, or nil when it is no file (the results buffer, say).
local function place_here()
  local buf = vim.api.nvim_get_current_buf()
  if vim.bo[buf].buftype ~= "" or vim.api.nvim_buf_get_name(buf) == "" then return nil end
  return vim.uri_from_bufnr(buf)
end

-- The argument of `spellbook.test` for SCOPE from the current buffer: its file when it is one
-- (and for `here` the cursor's place in it), else the scope alone.
-- Example: `{ scope = "here", uri = "file:///p/src/a.py", position = { line = 3, character = 0 } }`.
local function test_arguments(client, scope)
  local asked = { scope = scope }
  local uri = place_here()
  if uri then
    asked.uri = uri
    if scope == "here" then
      asked.position = vim.lsp.util.make_position_params(0, client.offset_encoding).position
    end
  end
  return asked
end

-- Run the tests of SCOPE ("here", "file", "all", "last" or "failed") for the code in the
-- current buffer. The drawing comes in the notification; the window opens with it.
function M.run(scope)
  local client = client_here()
  if not client then return end
  local state = state_of(client)
  local in_results = state_in_buffer()
  if (scope == "here" or scope == "file") and in_results then
    return say("spellbook: go to a file to run its tests (`r` here runs the last run again)", vim.log.levels.WARN)
  end
  if not in_results then state.work_win = vim.api.nvim_get_current_win() end
  spellbook.command(client, "spellbook.test", { test_arguments(client, scope) }, function(reply)
    if reply.stop then say(reply.stop, vim.log.levels.WARN) end
  end)
end

-- Run the tests of SCOPE for a key: the buffer is saved first when `spellbook.save_before_test`
-- is on, so the run is of what you see (the server says when a covered file has unsaved
-- changes). Only the current buffer is saved.
function M.key_run(scope)
  local buf = vim.api.nvim_get_current_buf()
  if saves_before_test() and vim.bo[buf].modified and vim.bo[buf].buftype == "" and vim.api.nvim_buf_get_name(buf) ~= "" then
    vim.cmd("silent update")
  end
  M.run(scope)
end

-- Stop the run going.
function M.stop()
  local client = client_here()
  if not client then return end
  spellbook.command(client, "spellbook.testStop", {}, function(reply)
    if reply.stop then say(reply.stop, vim.log.levels.WARN) end
  end)
end

-- ---- the results ----

-- Ask the server for the last run drawn again and draw it, then DONE(state); a sentence of
-- the server's ("no run yet") is said instead.
local function fetch_results(client, done)
  spellbook.command(client, "spellbook.testResults", {}, function(reply)
    if reply.stop then return say(reply.stop, vim.log.levels.INFO) end
    local state = state_of(client)
    state.title = reply.title
    replace(state, reply.lines or {})
    done(state)
  end)
end

-- Show the results window with the last run drawn, asking the server for it when nothing was
-- drawn yet (a run of an earlier session of the editor).
function M.show(client)
  client = client or client_here()
  if not client then return end
  local state = states[client.config.root_dir]
  if state and #state.lines > 0 and vim.api.nvim_buf_is_valid(state.buf) then
    state.client = client
    return show_window(state, true)
  end
  fetch_results(client, function(fetched) show_window(fetched, true) end)
end

-- Show the results window, or hide it when it is open (the key `<leader>mr`).
function M.toggle()
  local state = state_in_buffer()
  local open = state or states[(spellbook.client_here() or { config = {} }).config.root_dir]
  if window_open(open) then return close_window(open) end
  M.show()
end

-- The lines of the last results that name a failed test with a place, as quickfix items.
-- Example: `✗ add_set_appends   workout_test.rs:41` with that target gives
-- `{ filename = ".../workout_test.rs", lnum = 42, text = "✗ add_set_appends   workout_test.rs:41" }`.
local function failures_as_items(lines)
  local items = {}
  for _, line in ipairs(lines) do
    local failed = vim.iter(line.spans or {}):any(function(span) return span.role == "failed" end)
    if failed and line.target then
      table.insert(items, { filename = vim.uri_to_fname(line.target.uri), lnum = line.target.line + 1, text = vim.trim(one_row(line.text)) })
    end
  end
  return items
end

-- Fill the quickfix list with the failures of the last run drawn and open it.
local function fill_quickfix(state)
  local items = failures_as_items(state.lines)
  if #items == 0 then return say("spellbook: no failed test with a place in the last run") end
  vim.fn.setqflist({}, " ", { title = state.title or "spellbook tests", items = items })
  vim.cmd("copen")
end

-- `:Spellbook test quickfix`: the failures of the last run in the quickfix list, asking the
-- server for the run when nothing was drawn.
function M.quickfix()
  local client = client_here()
  if not client then return end
  local state = states[client.config.root_dir]
  if state and #state.lines > 0 then return fill_quickfix(state) end
  fetch_results(client, fill_quickfix)
end

-- ---- go to the tests, and back ----

-- Jump to PLACE (`{ uri, line }`) of CLIENT.
local function jump_to(client, place)
  local at = { line = place.line, character = 0 }
  vim.lsp.util.show_document({ uri = place.uri, range = { start = at, ["end"] = at } }, client.offset_encoding, { focus = true })
end

-- The server's answer to `testsFor`, drawn: one place is opened by the server, several are
-- listed to pick from, and a file not there yet is opened as a new, unsaved buffer.
local function go_to(client, reply)
  if reply.stop then return say(reply.stop, vim.log.levels.WARN) end
  local places = reply.places or {}
  if #places == 0 and reply.missing then return vim.cmd.edit(vim.fn.fnameescape(vim.uri_to_fname(reply.missing))) end
  if #places < 2 then return end
  vim.ui.select(places, { prompt = "Go to", format_item = function(place) return place.label or place.uri end }, function(place)
    if place then jump_to(client, place) end
  end)
end

-- `<leader>mj`: from code to its tests, from a test to its code.
function M.go_to_tests()
  local client = client_here()
  local uri = place_here()
  if not client or not uri then return end
  local asked = {
    uri = uri,
    position = vim.lsp.util.make_position_params(0, client.offset_encoding).position,
    editorPicks = true,
  }
  spellbook.command(client, "spellbook.testsFor", { asked }, function(reply) go_to(client, reply) end)
end

-- ---- :Spellbook test ----

-- The words `:Spellbook test` takes.
M.subcommands = { "here", "file", "all", "last", "failed", "stop", "results", "quickfix" }

-- `:Spellbook test [here|file|all|last|failed|stop|results|quickfix]`; with none, here.
function M.command(what)
  what = what or "here"
  if what == "stop" then return M.stop() end
  if what == "results" then return M.show() end
  if what == "quickfix" then return M.quickfix() end
  if vim.tbl_contains(M.scopes, what) then return M.run(what) end
  say("spellbook: use `:Spellbook test [" .. table.concat(M.subcommands, "|") .. "]`", vim.log.levels.WARN)
end

-- The results of the root of the current file or buffer, or nil (for a spec).
function M.pane()
  local client = spellbook.client_here()
  local state = state_in_buffer() or (client and states[client.config.root_dir])
  if not (state and vim.api.nvim_buf_is_valid(state.buf)) then return nil end
  return state.buf, window_open(state) and state.win or nil
end

-- The drawn lines' text of the same results, or nil (for a spec).
function M.lines()
  local buf = M.pane()
  return buf and vim.api.nvim_buf_get_lines(buf, 0, -1, false) or nil
end

-- Setup: the highlights, again after a colourscheme.
function M.setup()
  M.set_highlights()
  local group = vim.api.nvim_create_augroup("sorcerer_spellbook_tests", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = M.set_highlights })
end

return M
