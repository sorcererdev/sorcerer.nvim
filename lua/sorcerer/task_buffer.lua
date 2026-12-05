-- The task buffer: lackey's task, in one read-only scratch buffer, `lackey://task`, opened with
-- `<leader>mlt` (or a click on the corner line). It is drawn from the server's `sorcerer/task`
-- message and nothing else: the title, the state, the steps, the question, the files and the
-- journal are the server's. This file adds the headings, the clock and the key line.
--
--   lackey · rename Order to Purchase                    running · 4m12s · $0.61 of $2.00
--   5 of 16 · writing billing/invoice.py (212 lines) · $0.61
--
--   Steps  5 of 16
--     ✔ models/order.py
--     ◐ billing/invoice.py
--     ○ billing/refund.py
--     ○ …11 more
--
--   Question
--     (none)
--
--   Files  6 touched · 5 not saved
--     ● models/order.py      +12 −12
--     ✗ billing/invoice.py   +8 −8   closed unsaved: the task's change is lost
--
--   Journal
--     4m02s  said: Now the billing package: four files import Order.
--     4m08s  writing billing/invoice.py
--
--     ⏎ open   d diff   s save   S save all   a question   J whole journal   x stop   q close
--
-- Nothing is cut off. What the buffer would not show on one screen is folded, and a fold opens
-- with `zo`: the waiting steps after the next one (`○ …11 more`), and the journal's older
-- entries when they do not fit the window beside the rest (`… 47 earlier entries`). `J` opens
-- the whole journal file, which also holds what the view does not (tool inputs, the question and
-- its answer).
--
-- A file closed without saving has lost the task's write: its row says so, and `s` has nothing
-- to save there.
--
-- The buffer is redrawn on each `sorcerer/task` and keeps the cursor on the same file or step by
-- its text. Opened cold it asks the server (`lackey.taskState`); `null` says `lackey: no task`.
local M = {}

M.ns = vim.api.nvim_create_namespace("sorcerer_task_buffer")

-- the buffer, its window, the view drawn, its layout and the clock's timer; nil before the first
-- open. It outlives its window, which `q` closes.
local current = nil

local function say(text, level)
  vim.notify(text, level or vim.log.levels.INFO)
end

function M.set_highlights()
  vim.api.nvim_set_hl(0, "SorcererTaskHeading", { link = "Title", default = true })
  vim.api.nvim_set_hl(0, "SorcererTaskDim", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "SorcererTaskUnsaved", { link = "WarningMsg", default = true })
end

-- ---- what the view says ----

-- Whether the agent runs, so the clock ticks.
local function agent_runs(view)
  return view.state == "running" or view.state == "asking"
end

-- The state's words in the header: `running`, `done`, `kept`, … and, when the task waits on the
-- person, what for.
local function state_text(view)
  if view.standing == "waitingForAnswer" then return "waiting for your answer" end
  if view.standing == "waitingForPermission" then return "waiting for you" end
  return view.state or ""
end

-- The spend against the cap, and how it was counted: `$0.61 of $2.00`, or
-- `$0.61 of $2.00 (price unknown, counted high)` when a model the task used has no known price,
-- so lackey counts its calls at the dearest known one (running or ended: the server says which).
local function spend_text(view)
  local spend = ("$%.2f of $%.2f"):format(view.spentUsd, view.capUsd)
  if view.pricing == "unknownCountedHigh" then return spend .. " (price unknown, counted high)" end
  return spend
end

-- The right of the header at the time NOW (seconds since the epoch).
-- Example: `running · 4m12s · $0.61 of $2.00`.
local function header_right(view, now)
  local parts = { state_text(view), require("sorcerer.corner").clock(view, now) }
  if view.spentUsd and view.capUsd then table.insert(parts, spend_text(view)) end
  return table.concat(parts, " · ")
end

-- The header line in a window WIDTH wide: the title on the left, the right part on the right edge.
local function header_text(view, width, now)
  local left = "lackey · " .. (view.title or "")
  local right = header_right(view, now)
  local gap = math.max(2, width - vim.fn.strdisplaywidth(left) - vim.fn.strdisplaywidth(right))
  return left .. string.rep(" ", gap) .. right
end

local step_marks = { done = "✔", doing = "◐", waiting = "○" }

-- How many steps are done.
local function steps_done(steps)
  local done = 0
  for _, step in ipairs(steps) do
    if step.state == "done" then done = done + 1 end
  end
  return done
end

-- A path relative to the project root, as far as the server named it.
local function relative_of(view, uri)
  for _, file in ipairs(view.files or {}) do
    if file.uri == uri then return file.relative end
  end
  return vim.fn.fnamemodify(vim.uri_to_fname(uri), ":.")
end

-- Where the open question is: `in models/order.py:12`, or `in the task's note`.
local function question_place(view, question)
  if question.inNote then return "in the task's note" end
  return ("in %s:%d"):format(relative_of(view, question.uri), (question.line or 0) + 1)
end

-- One journal entry: its time, then what it says. A tool's text stands alone.
-- Example: `4m02s  said: Now the billing package.`
local function journal_text(entry)
  local text = tostring(entry.text or ""):gsub("%s*\n%s*", " ")
  if entry.kind ~= "tool" and entry.kind and entry.kind ~= "" then text = entry.kind .. ": " .. text end
  return ("  %s  %s"):format(require("sorcerer.corner").clock_text(entry.seconds or 0), text)
end

-- The row of a file: its mark, its path, the lines added and taken, and what is the matter.
local function file_text(file, width)
  local mark = file.saved == "unsaved" and "●" or file.saved == "closedUnsaved" and "✗" or " "
  local text = ("  %s %s%s  +%d −%d"):format(
    mark, file.relative, string.rep(" ", width - vim.fn.strdisplaywidth(file.relative)), file.added or 0, file.taken or 0)
  if file.new then text = text .. "  new" end
  if file.saved == "closedUnsaved" then text = text .. "  closed unsaved: the task's change is lost, there is nothing to save" end
  return text, mark
end

local KEY_LINE = "  ⏎ open   d diff   s save   S save all   a question   J whole journal   x stop   q close"

-- ---- the layout ----

-- A growing layout: `lines`, `rows` (what each line is, by line number), `marks` (highlights as
-- { row, group, from, to }) and `folds` (closed by default, by kind).
local function new_layout()
  return { lines = {}, rows = {}, marks = {}, folds = {} }
end

-- Adds a line to LAYOUT, saying what it is (ENTRY) and how it looks (GROUP, for the whole line).
local function add(layout, text, entry, group)
  table.insert(layout.lines, text)
  local row = #layout.lines
  layout.rows[row] = entry
  if group then table.insert(layout.marks, { row, group }) end
  return row
end

local function add_heading(layout, text)
  add(layout, text, nil, "SorcererTaskHeading")
end

-- The steps: done, doing and the next waiting one are drawn; the waiting ones after it fold into
-- `…N more`.
local function add_steps(layout, view)
  local steps = view.steps or {}
  if #steps == 0 then
    add_heading(layout, ("Steps  no list kept · %d files"):format(#(view.files or {})))
    return
  end
  add_heading(layout, ("Steps  %d of %d"):format(steps_done(steps), #steps))
  local waiting_seen, first_folded, rows = false, nil, {}
  for index, step in ipairs(steps) do
    local folded = step.state == "waiting" and waiting_seen
    waiting_seen = waiting_seen or step.state == "waiting"
    local row = add(layout, ("  %s %s"):format(step_marks[step.state] or "○", step.text), { key = "step:" .. step.text .. index })
    if folded then
      first_folded = first_folded or row
      table.insert(rows, row)
    end
  end
  if #rows > 1 then
    layout.folds.steps = { first = first_folded, last = rows[#rows], text = ("  ○ …%d more"):format(#rows) }
  end
end

local function add_question(layout, view)
  add_heading(layout, "Question")
  local question = view.question
  if type(question) ~= "table" then return add(layout, "  (none)", nil, "SorcererTaskDim") end
  local first = vim.split(tostring(question.text or ""), "\n", { plain = true })[1]
  add(layout, "  " .. first, { key = "question", question = true })
  add(layout, "  " .. question_place(view, question), { key = "question", question = true }, "SorcererTaskDim")
end

local function add_files(layout, view)
  local files = view.files or {}
  local not_saved, width = 0, 0
  for _, file in ipairs(files) do
    if file.saved == "unsaved" then not_saved = not_saved + 1 end
    width = math.max(width, vim.fn.strdisplaywidth(file.relative))
  end
  add_heading(layout, ("Files  %d touched · %d not saved"):format(#files, not_saved))
  for _, file in ipairs(files) do
    local text, mark = file_text(file, width)
    local row = add(layout, text, { key = "file:" .. file.uri, file = file })
    if mark ~= " " then table.insert(layout.marks, { row, "SorcererTaskUnsaved", 2, 2 + #mark }) end
  end
end

-- The journal, oldest first: the newest entries that fit in ROOM lines go unfolded (at least the
-- newest one), the older ones fold into one line.
local function add_journal(layout, view, room)
  add_heading(layout, "Journal")
  local entries = view.journal or {}
  if #entries == 0 then return add(layout, "  (nothing yet)", nil, "SorcererTaskDim") end
  local after = 2 -- the blank line and the key line below
  local fits = math.max(1, room - #layout.lines - after)
  local folded = math.max(0, #entries - fits)
  local first_row
  for index, entry in ipairs(entries) do
    local row = add(layout, journal_text(entry), { key = "journal:" .. index })
    if index == 1 then first_row = row end
  end
  if folded > 0 then
    layout.folds.journal = {
      first = first_row,
      last = first_row + folded - 1,
      text = ("  … %d earlier entries"):format(folded),
    }
  end
end

-- The whole buffer for VIEW at the time NOW, in a window WIDTH wide and ROOM lines high.
local function layout_of(view, width, room, now)
  local layout = new_layout()
  add(layout, header_text(view, width, now), nil, "SorcererTaskHeading")
  add(layout, "  " .. (view.text or ""), nil, "SorcererTaskDim")
  add(layout, "")
  add_steps(layout, view)
  add(layout, "")
  add_question(layout, view)
  add(layout, "")
  add_files(layout, view)
  add(layout, "")
  add_journal(layout, view, room)
  add(layout, "")
  add(layout, KEY_LINE, nil, "SorcererTaskDim")
  return layout
end

-- ---- drawing ----

local function window_open(state)
  return state and state.win and vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_win_get_buf(state.win) == state.buf
end

-- The lines a window may use: its own height, or half the editor before there is one.
local function room_of(state)
  if window_open(state) then return vim.api.nvim_win_get_height(state.win) end
  return math.floor(vim.o.lines / 2)
end

local function width_of(state)
  if window_open(state) then return vim.api.nvim_win_get_width(state.win) end
  return vim.o.columns
end

-- What the cursor is on, by its key, or nil.
local function whereabouts(state)
  if not (window_open(state) and state.layout) then return nil end
  local row = vim.api.nvim_win_get_cursor(state.win)[1]
  local entry = state.layout.rows[row]
  return { key = entry and entry.key, row = row }
end

-- The row of the entry with KEY in LAYOUT.
local function row_of_key(layout, key)
  for row = 1, #layout.lines do
    local entry = layout.rows[row]
    if entry and entry.key == key then return row end
  end
end

-- The row the cursor starts on: the first file not saved, else the first file, else the top.
local function first_row_of_interest(layout)
  local first_file
  for row = 1, #layout.lines do
    local entry = layout.rows[row]
    if entry and entry.file then
      if entry.file.saved == "unsaved" then return row end
      first_file = first_file or row
    end
  end
  return first_file or 1
end

-- The text of a closed fold: the one the layout made for the fold that starts at the line.
function M.foldtext()
  local state = current
  local layout = state and state.layout
  if not layout then return "…" end
  for _, fold in pairs(layout.folds) do
    if fold.first == vim.v.foldstart then return fold.text end
  end
  return "…"
end

-- Makes the layout's folds in the window, closed, except those the person opened before.
local function fold_in_window(state)
  if not window_open(state) then return end
  vim.api.nvim_win_call(state.win, function()
    vim.wo.foldmethod = "manual"
    vim.wo.foldenable = true
    vim.cmd("silent! normal! zE")
    for kind, fold in pairs(state.layout.folds) do
      vim.cmd(("%d,%dfold"):format(fold.first, fold.last))
      if state.opened[kind] then vim.cmd(("%dfoldopen"):format(fold.first)) end
    end
  end)
end

-- Remembers which folds are open now, so a redraw does not close what the person opened.
local function remember_open_folds(state)
  if not (window_open(state) and state.layout) then return end
  vim.api.nvim_win_call(state.win, function()
    for kind, fold in pairs(state.layout.folds) do
      state.opened[kind] = vim.fn.foldclosed(fold.first) == -1
    end
  end)
end

local function put_marks(state)
  vim.api.nvim_buf_clear_namespace(state.buf, M.ns, 0, -1)
  for _, mark in ipairs(state.layout.marks) do
    local row, group, from, to = mark[1], mark[2], mark[3], mark[4]
    if from then
      vim.api.nvim_buf_set_extmark(state.buf, M.ns, row - 1, from, { end_col = to, hl_group = group })
    else
      vim.api.nvim_buf_set_extmark(state.buf, M.ns, row - 1, 0, { line_hl_group = group })
    end
  end
end

-- Draws STATE's view; the cursor goes to WHERE (see whereabouts) when it is still there, else
-- stays on its row. FIRST puts it on the first file not saved instead.
local function draw(state, first)
  if not vim.api.nvim_buf_is_valid(state.buf) then return end
  local where = not first and whereabouts(state) or nil
  remember_open_folds(state)
  state.layout = layout_of(state.view, width_of(state), room_of(state), os.time())
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, state.layout.lines)
  vim.bo[state.buf].modifiable = false
  put_marks(state)
  fold_in_window(state)
  if not window_open(state) then return end
  local row = first and first_row_of_interest(state.layout) or 1
  if where then row = (where.key and row_of_key(state.layout, where.key)) or math.min(where.row, #state.layout.lines) end
  pcall(vim.api.nvim_win_set_cursor, state.win, { row, 0 })
  if #state.layout.lines <= vim.api.nvim_win_get_height(state.win) then
    vim.api.nvim_win_call(state.win, function() vim.fn.winrestview({ topline = 1 }) end)
  end
end

-- Once a second, while the agent runs: the clock in the header.
local function tick(state)
  if not (window_open(state) and agent_runs(state.view)) then return end
  local line = header_text(state.view, width_of(state), os.time())
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, 1, false, { line })
  vim.bo[state.buf].modifiable = false
end

local function stop_clock(state)
  if state.clock then
    state.clock:stop()
    state.clock:close()
    state.clock = nil
  end
end

local function keep_clock(state)
  if state.clock then return end
  state.clock = vim.uv.new_timer()
  state.clock:start(1000, 1000, vim.schedule_wrap(function()
    if state.clock then tick(state) end
  end))
end

-- ---- what the keys do ----

-- The window that shows code: the last one the cursor was in, else any other, else a new split.
local function work_window(state)
  local function usable(win)
    return win and vim.api.nvim_win_is_valid(win) and win ~= state.win
      and vim.api.nvim_win_get_config(win).relative == "" and vim.api.nvim_win_get_buf(win) ~= state.buf
  end
  if usable(state.work_win) then return state.work_win end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if usable(win) then return win end
  end
  vim.api.nvim_set_current_win(state.win)
  vim.cmd("aboveleft split")
  return vim.api.nvim_get_current_win()
end

-- Opens the file URI at LINE (from 0) in the work window and goes there.
local function open_at(state, uri, line)
  local win = work_window(state)
  vim.api.nvim_set_current_win(win)
  local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(vim.uri_to_fname(uri)))
  if not ok then return say("lackey: could not open the file: " .. tostring(err), vim.log.levels.WARN) end
  pcall(vim.api.nvim_win_set_cursor, win, { math.max((line or 0) + 1, 1), 0 })
end

-- The file the cursor is on, or nil.
local function file_here(state)
  local entry = window_open(state) and state.layout.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
  return entry and entry.file
end

local function lackey_client()
  return vim.lsp.get_clients({ bufnr = 0, name = "lackey" })[1] or vim.lsp.get_clients({ name = "lackey" })[1]
end

-- Runs the server's COMMAND with ARGUMENTS, as the code action of that name would.
local function run(command, arguments)
  local client = lackey_client()
  if not client then return say("lackey: the server is not running", vim.log.levels.WARN) end
  require("sorcerer.keys").run_command(client, { command = command, arguments = arguments }, 0)
end

-- `<CR>`: the file under the cursor at its first changed line; on the question, where it is.
local function open_here(state)
  local row = vim.api.nvim_win_get_cursor(state.win)[1]
  local entry = state.layout.rows[row]
  if entry and entry.file then return open_at(state, entry.file.uri, entry.file.line) end
  if entry and entry.question then return M.go_to_question() end
end

-- `d`: the file's diff against before the task.
local function diff_here(state)
  local file = file_here(state)
  if not file then return say("lackey: put the cursor on a file") end
  run("lackey.showDiff", { state.view.task, vim.uri_to_fname(file.uri) })
end

-- `s`: saves the file under the cursor, an ordinary save. A file closed unsaved has no buffer.
local function save_here(state)
  local file = file_here(state)
  if not file then return say("lackey: put the cursor on a file") end
  if file.saved == "closedUnsaved" then
    return say("lackey: " .. file.relative .. " was closed without saving: the task's change is lost, there is nothing to save")
  end
  if file.saved == "saved" then return say("lackey: " .. file.relative .. " is saved") end
  if require("sorcerer.lackey").save({ uris = { file.uri } }) == 0 then
    say("lackey: " .. file.relative .. " has no unsaved text open in the editor", vim.log.levels.WARN)
  end
end

-- `S`: saves every file of the task that is not saved, as *Keep this task* does (a file closed
-- unsaved has nothing to save; a task waiting on its question keeps waiting).
local function save_all(state)
  local unsaved = vim.tbl_filter(function(file) return file.saved == "unsaved" end, state.view.files or {})
  local uris = vim.tbl_map(function(file) return file.uri end, unsaved)
  if require("sorcerer.lackey").save({ uris = uris }) == 0 then say("lackey: no file to save") end
end

-- `J`: the whole journal file.
local function journal_here(state)
  run("lackey.journal", { state.view.task })
end

-- `x`: stops the task.
local function stop_here(state)
  if agent_runs(state.view) then return run("lackey.stop", { state.view.task }) end
  say("lackey: this task is not running")
end

-- `a`: the open question, where you type the answer. It runs the server's `lackey.goToQuestion`,
-- the command `<leader>mlr` runs, so both land on the same line (the empty answer line under an
-- inline question, or in the task's note), in the window that shows code.
function M.go_to_question()
  local state = current
  local question = state and state.view and state.view.question
  if type(question) ~= "table" then return say("lackey: no open question") end
  vim.api.nvim_set_current_win(work_window(state))
  run("lackey.goToQuestion", {})
end

local function bind_keys(state)
  local function map(lhs, fn)
    vim.keymap.set("n", lhs, function() fn(state) end, { buffer = state.buf, nowait = true })
  end
  map("<CR>", open_here)
  map("d", diff_here)
  map("s", save_here)
  map("S", save_all)
  map("a", function() M.go_to_question() end)
  map("J", journal_here)
  map("x", stop_here)
  map("q", function() M.close() end)
end

-- ---- the buffer and its window ----

local function buffer_of()
  if current and vim.api.nvim_buf_is_valid(current.buf) then return current end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = "nofile", "hide", false
  vim.bo[buf].buflisted, vim.bo[buf].modifiable, vim.bo[buf].filetype = false, false, "lackeytask"
  pcall(vim.api.nvim_buf_set_name, buf, "lackey://task")
  local old = current
  current = { buf = buf, opened = {}, work_win = old and old.work_win }
  bind_keys(current)
  return current
end

local function quiet(win)
  for name, value in pairs({
    wrap = true, linebreak = true, number = false, relativenumber = false, signcolumn = "no",
    foldcolumn = "0", cursorline = true, list = false, spell = false, winfixheight = true,
    foldtext = "v:lua.require'sorcerer.task_buffer'.foldtext()", fillchars = "fold: ",
  }) do
    vim.wo[win][name] = value
  end
end

-- The window that shows the buffer in this tab, or nil.
local function window_in_tab(state)
  for _, win in ipairs(vim.fn.win_findbuf(state.buf)) do
    if vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage() then return win end
  end
end

-- Opens a split at the bottom as high as its text, or half the editor at most, and goes there.
local function open_window(state)
  local shown = window_in_tab(state)
  if shown then
    state.win = shown
    return vim.api.nvim_set_current_win(shown)
  end
  local here = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_config(here).relative == "" then state.work_win = here end
  local whole = layout_of(state.view, vim.o.columns, math.huge, os.time())
  local height = math.max(3, math.min(#whole.lines, math.floor(vim.o.lines / 2)))
  vim.cmd(("botright %dsplit"):format(height))
  state.win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(state.win, state.buf)
  quiet(state.win)
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(state.win),
    once = true,
    callback = function() stop_clock(state) end,
  })
  keep_clock(state)
end

-- ---- opening and updating ----

-- Shows VIEW in the window, which is opened when there is none.
local function show(view)
  local state = buffer_of()
  state.view = view
  local fresh = not window_open(state)
  open_window(state)
  draw(state, fresh)
end

-- Whether the server's message VIEW should replace the one drawn: another task's view (an older
-- task ended, or parked on its question, sent again when its file is saved) does not take the
-- place of the task whose agent runs, nor of one still going when it has ended itself.
-- Example: `t7` runs; a view of `t3`, waiting for its answer, leaves `t7` drawn.
local function takes_the_place(shown, view)
  if not shown or view.task == shown.task then return true end
  if agent_runs(shown) then return agent_runs(view) end
  return not (view.standing == "ended" and shown.standing ~= "ended")
end

-- A `sorcerer/task` message: drawn when the buffer is on show, else forgotten.
function M.update(view)
  local state = current
  if type(view) ~= "table" or not window_open(state) or not state.view then return end
  if not takes_the_place(state.view, view) then return end
  state.view = view
  draw(state, false)
end

-- Opens the task buffer on the task the server holds: the running one, else the last still
-- marked. `lackey: no task` when there is none.
function M.open()
  local client = lackey_client()
  if not client then return say("lackey: no task") end
  local params = { command = "lackey.taskState", arguments = {} }
  local function answered(_, view)
    vim.schedule(function()
      if type(view) ~= "table" then return say("lackey: no task") end
      show(view)
    end)
  end
  if vim.fn.has("nvim-0.11") == 1 then return client:request("workspace/executeCommand", params, answered, 0) end
  return client.request("workspace/executeCommand", params, answered, 0)
end

-- Closes the window (the buffer stays).
function M.close()
  local state = current
  if not state then return end
  stop_clock(state)
  if window_open(state) then pcall(vim.api.nvim_win_close, state.win, true) end
  state.win = nil
end

-- The buffer and its window, while the task is on show (for the specs).
function M.buffer()
  return current and vim.api.nvim_buf_is_valid(current.buf) and current.buf or nil
end

function M.window()
  return window_open(current) and current.win or nil
end

-- Forgets everything (for the specs).
function M.reset()
  if current then
    stop_clock(current)
    if window_open(current) then pcall(vim.api.nvim_win_close, current.win, true) end
    if vim.api.nvim_buf_is_valid(current.buf) then pcall(vim.api.nvim_buf_delete, current.buf, { force = true }) end
  end
  current = nil
end

function M.setup()
  M.set_highlights()
  local group = vim.api.nvim_create_augroup("sorcerer_task_buffer", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = M.set_highlights })
  vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
    group = group,
    callback = function()
      if window_open(current) and current.view then draw(current, false) end
    end,
  })
end

return M
