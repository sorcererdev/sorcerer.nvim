-- The status buffer: where a root's steps are (an aggregate flow's home). One read-only scratch
-- buffer, `spellbook://status`, drawn from the server's `spellbook.status` reply and nothing
-- else: every sentence in it (the header, a step's files and notes, a hole's text, a root's
-- progress, what Enter does) is the server's, and this file knows no language, generator or step.
--
--   workouts · Workout                                      2 of 4 steps done
--
--     ✔ 1  Domain model       workout.rs · workout_test.rs
--     ◐ 3  Use cases          find_workout.rs · list_workouts.rs
--            check not run
--            refuse_log_set  log_set_workout_test.rs:219
--     ○ 4  Routes and pages
--            waits for step 3
--
--     ⏎ open   r check   s switch   n new Aggregate root   R refresh   q close
--
-- `M.open` shows it (`:Spellbook status [Root]`, the status key). It stays on its root until `s`
-- picks another or the command is run from another root's file; a redraw (a save, an apply, a
-- check's answer, entering the window, `R`) asks again for the same root and keeps the cursor on
-- the same step by number and name.
local M = {}

local spellbook = require("sorcerer.spellbook")

M.ns = vim.api.nvim_create_namespace("sorcerer_spellbook_status")

-- how long a save waits for more saves before the status asks again
M.debounce_ms = 200

-- the most lines of a failed check's output kept under its step
local OUTPUT_LINES = 40

-- how far a step's notes, holes and output sit in from the left
local DETAIL = "         "

-- the status now (`{ client, buf, win, root, payload, checking, stops, outputs, … }`), or nil
-- before the first `open`; it outlives its window, which `q` closes
local current = nil

local function say(text, level)
  vim.notify(text, level or vim.log.levels.INFO)
end

-- ---- the settings ----

-- The `spellbook.status` setting: `{ position = "bottom" | "right" | "tab", size = 15 }`.
local function settings()
  local sorcerer = require("sorcerer")
  local all = sorcerer.opts or sorcerer.defaults
  return all.spellbook.status or { position = "bottom", size = 15 }
end

-- ---- the roots ----

-- What to send the server to name ROOT (`{ name, feature }`) among ROOTS: its name, or
-- `feature::Name` when two features have a root of that name.
-- Example: `Workout`; with two `Workout`s, `workouts::Workout`.
function M.root_key(roots, root)
  for _, other in ipairs(roots) do
    if other ~= root and other.name == root.name then return root.feature .. "::" .. root.name end
  end
  return root.name
end

-- The key of the root PAYLOAD shows, or nil when it shows none.
local function root_shown(payload)
  if not payload.root then return nil end
  for _, root in ipairs(payload.roots or {}) do
    if root.name == payload.root and root.feature == payload.feature then return M.root_key(payload.roots, root) end
  end
  return payload.root
end

-- The arguments of `spellbook.status` for STATE and O (`{ root, file }`): the root named, else
-- the file's root (the server picks it), else the root the buffer is on, else the server's choice.
local function status_request(state, o)
  if o.root then return { o.root, vim.NIL } end
  if o.file then return { vim.NIL, o.file } end
  return { state.root or vim.NIL, vim.NIL }
end

-- Ask `spellbook.status` with REQUEST; HANDLER(payload). Unless ALWAYS, an answer that a later
-- ask has overtaken is dropped.
local function ask_status(state, request, handler, always)
  state.asked = state.asked + 1
  local mine = state.asked
  spellbook.command(state.client, "spellbook.status", request, function(payload)
    if payload.stop then return say(payload.stop, vim.log.levels.WARN) end
    if always or mine == state.asked then handler(payload) end
  end)
end

-- ---- the text ----

local function step_key(root, flow_id, number)
  return ("%s/%s/%d"):format(root or "", flow_id, number)
end

-- The header: the label on the left, the headline on the right edge of a window WIDTH wide.
-- Example: `workouts · Workout` … `2 of 4 steps done`; with no label, the headline alone.
local function header_text(payload, width)
  local label, headline = payload.label or "", payload.headline or ""
  if label == "" then return headline end
  local gap = math.max(2, width - vim.fn.strdisplaywidth(label) - vim.fn.strdisplaywidth(headline))
  return label .. string.rep(" ", gap) .. headline
end

-- The keys that work on PAYLOAD, as the last line.
-- Example: `  ⏎ open   r check   s switch   n new Aggregate root   R refresh   q close`.
local function key_line_text(payload)
  local parts = {}
  local steps = 0
  for _, flow in ipairs(payload.flows or {}) do steps = steps + #flow.steps end
  if steps > 0 and not payload.done then
    table.insert(parts, "⏎ open")
    table.insert(parts, "r check")
  end
  if #(payload.roots or {}) > 0 then table.insert(parts, "s switch") end
  if payload.start then table.insert(parts, "n new " .. payload.start.label) end
  table.insert(parts, "R refresh")
  table.insert(parts, "q close")
  return "  " .. table.concat(parts, "   ")
end

-- The last lines of a check's output TAIL (a list of lines or one text), at most OUTPUT_LINES.
local function tail_lines(tail)
  if tail == nil or tail == "" then return nil end
  local lines = type(tail) == "table" and tail or vim.split(tail, "\n", { plain = true })
  if #lines == 0 then return nil end
  return vim.list_slice(lines, math.max(1, #lines - OUTPUT_LINES + 1), #lines)
end

-- The lines of one step: its line, then its notes, what a check refused it with, its holes and
-- its failed check's output. Adds to LAYOUT (`{ lines, rows, dim }`), where `rows[n]` says what
-- line n is: `{ flow, step }` for the step and what sits under it, with `hole` on a hole's line.
local function add_step(layout, state, payload, flow, step, name_width)
  local key = step_key(payload.root, flow.id, step.number)
  local function add(text, entry, dim)
    table.insert(layout.lines, text)
    layout.rows[#layout.lines] = entry
    if dim then table.insert(layout.dim, #layout.lines) end
  end
  local line = ("  %s %d  %s"):format(step.mark or " ", step.number, step.name)
  line = line .. string.rep(" ", name_width - vim.fn.strdisplaywidth(step.name))
  if step.line and step.line ~= "" then line = line .. "  " .. step.line end
  if state.checking[key] then line = line .. "  checking…" end
  add(line, { flow = flow, step = step })
  local notes = vim.list_extend({}, step.notes or {})
  if state.stops[key] then table.insert(notes, state.stops[key]) end
  for _, note in ipairs(notes) do add(DETAIL .. note, { flow = flow, step = step }, true) end
  for _, hole in ipairs(step.holes or {}) do add(DETAIL .. hole.text, { flow = flow, step = step, hole = hole }) end
  for _, output in ipairs(state.outputs[key] or {}) do add(DETAIL .. output, { flow = flow, step = step }, true) end
end

-- The whole buffer for PAYLOAD in a window WIDTH wide: `{ lines, rows, dim, warn }`, `warn` being
-- the rows of the problem sentence.
local function layout_of(state, payload, width)
  local layout = { lines = { header_text(payload, width) }, rows = {}, dim = {}, warn = {} }
  if payload.problem then
    table.insert(layout.lines, "  " .. payload.problem)
    table.insert(layout.warn, #layout.lines)
  end
  table.insert(layout.lines, "")
  for _, flow in ipairs(payload.flows or {}) do
    if #payload.flows > 1 then table.insert(layout.lines, "  " .. flow.name) end
    local name_width = 0
    for _, step in ipairs(flow.steps) do name_width = math.max(name_width, vim.fn.strdisplaywidth(step.name)) end
    for _, step in ipairs(flow.steps) do add_step(layout, state, payload, flow, step, name_width) end
  end
  table.insert(layout.lines, "")
  table.insert(layout.lines, key_line_text(payload))
  table.insert(layout.dim, #layout.lines)
  return layout
end

-- ---- drawing ----

-- True when STATE's window is open.
local function window_open(state)
  return state and state.win and vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_win_get_buf(state.win) == state.buf
end

-- Where the cursor is, by what it is on and not by its row: `{ root, flow, number, name, hole }`,
-- or nil off a step.
local function whereabouts(state)
  if not (window_open(state) and state.layout) then return nil end
  local entry = state.layout.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
  if not entry then return nil end
  return {
    root = state.payload and state.payload.root, flow = entry.flow.id, number = entry.step.number,
    name = entry.step.name, hole = entry.hole and entry.hole.name,
  }
end

-- The row of the step (and hole) WHERE names in LAYOUT, else of the step of that number, else nil.
local function row_for(layout, where)
  local by_number
  for row = 1, #layout.lines do
    local entry = layout.rows[row]
    if entry and entry.flow.id == where.flow and entry.step.number == where.number then
      if where.hole and entry.hole and entry.hole.name == where.hole then return row end
      if not by_number and not entry.hole and entry.step.name == where.name then by_number = row end
    end
  end
  if by_number then return by_number end
  for row = 1, #layout.lines do
    local entry = layout.rows[row]
    if entry and entry.flow.id == where.flow and entry.step.number == where.number then return row end
  end
end

-- The row of the first step that is not done, else of the first step: where the cursor starts.
local function first_open_row(layout)
  local first
  for row = 1, #layout.lines do
    local entry = layout.rows[row]
    if entry and not entry.hole then
      first = first or row
      if entry.step.status ~= "done" then return row end
    end
  end
  return first or 1
end

-- Draw STATE's payload; the cursor goes to WHERE (see whereabouts) when that is still there.
local function draw(state, where)
  if not vim.api.nvim_buf_is_valid(state.buf) then return end
  local width = window_open(state) and vim.api.nvim_win_get_width(state.win) or vim.o.columns
  local layout = layout_of(state, state.payload, width)
  state.layout = layout
  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, layout.lines)
  vim.bo[state.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(state.buf, M.ns, 0, -1)
  for _, row in ipairs(layout.dim) do
    vim.api.nvim_buf_set_extmark(state.buf, M.ns, row - 1, 0, { line_hl_group = "Comment" })
  end
  for _, row in ipairs(layout.warn) do
    vim.api.nvim_buf_set_extmark(state.buf, M.ns, row - 1, 0, { line_hl_group = "WarningMsg" })
  end
  if window_open(state) then
    local same_root = where and where.root == state.payload.root
    local row = same_root and row_for(layout, where) or first_open_row(layout)
    pcall(vim.api.nvim_win_set_cursor, state.win, { row or 1, 0 })
    -- a buffer that fits shows from its first line, so the header never scrolls off
    if #layout.lines <= vim.api.nvim_win_get_height(state.win) then
      vim.api.nvim_win_call(state.win, function() vim.fn.winrestview({ topline = 1 }) end)
    end
  end
end

-- Take PAYLOAD as the status's answer: remember its root, draw it, keep the cursor.
local function take(state, payload)
  local where = whereabouts(state)
  state.payload = payload
  state.root = root_shown(payload)
  draw(state, where)
end

-- ---- the buffer and its window ----

-- The step and hole under the cursor: `{ flow, step, hole }`, or nil off the steps.
local function entry_here(state)
  if not (window_open(state) and state.layout) then return nil end
  return state.layout.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
end

-- The window that shows code: the last one the cursor was in that is not the status window, else
-- any other window of the tab, else a new split above.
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

-- Open PATH (from the project root, or absolute) at LINE and COLUMN (0-based) in the work
-- window, and go there. Returns the buffer, or nil when it could not be opened.
local function open_file(state, path, line, column)
  local abs = vim.fs.normalize(vim.fn.fnamemodify(path, ":p") == path and path or vim.fs.joinpath(state.client.config.root_dir, path))
  local win = work_window(state)
  vim.api.nvim_set_current_win(win)
  local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(abs))
  if not ok then
    say(("spellbook: could not open %s: %s"):format(abs, err), vim.log.levels.WARN)
    return nil
  end
  pcall(vim.api.nvim_win_set_cursor, win, { math.max(line or 1, 1), math.max(column or 0, 0) })
  return vim.api.nvim_get_current_buf()
end

-- Enter on a hole: its file open at the placeholder, the hole session started on it.
local function open_hole(state, hole)
  local buf = open_file(state, hole.file, hole.line, hole.column - 1)
  if buf then spellbook.hole_session(state.client, buf, hole) end
end

-- Enter on a step: what the server says Enter does there.
local function enter_step(state, flow, step)
  local enter = step.enter or {}
  if enter.form then
    return spellbook.open_step({ enter.form.generator, enter.form.given }, {
      client_id = state.client.id,
      from_status = { root = state.root, flow = flow.id, step = step.number, trusted = state.payload.trusted },
    })
  end
  if enter.file then return open_file(state, enter.file.path, enter.file.line, 0) end
  if enter.say then say(enter.say) end
end

-- Enter.
local function enter_here(state)
  local entry = entry_here(state)
  if not entry then return end
  if entry.hole then return open_hole(state, entry.hole) end
  enter_step(state, entry.flow, entry.step)
end

-- ---- checks ----

-- True when the check just answered (ANSWER, with the status PAYLOAD asked after it) did not
-- pass for step NUMBER of the flow FLOW_ID: a refusal, a problem, or a failed check.
local function did_not_pass(answer, payload, flow_id, number)
  if answer.stop or answer.problem then return true end
  for _, flow in ipairs(payload.flows or {}) do
    for _, step in ipairs(flow.steps) do
      if flow.id == flow_id and step.number == number and step.check and step.check.state == "failed" then return true end
    end
  end
  return false
end

-- Keep what a check's ANSWER says about the step KEY: the sentence it was refused with or the
-- problem, and the last lines of a failed check's output. Both stay until it is checked again.
local function keep_answer(state, key, answer)
  state.stops[key] = answer.stop or answer.problem
  state.outputs[key] = tail_lines(answer.output_tail)
end

-- Run the checks of the steps NUMBERS (step numbers of flow FLOW_ID) one after the other for the
-- root ROOT: after each, the status is asked and drawn, and a check that did not pass ends the run.
local function run_checks(state, flow_id, root, numbers)
  local number = numbers[1]
  if not number then return end
  local rest = vim.list_slice(numbers, 2)
  local key = step_key(state.payload.root, flow_id, number)
  state.checking[key], state.stops[key], state.outputs[key] = true, nil, nil
  draw(state, whereabouts(state))
  spellbook.command(state.client, "spellbook.check", { flow_id, root, number }, function(answer)
    state.checking[key] = nil
    keep_answer(state, key, answer)
    ask_status(state, { root, vim.NIL }, function(payload)
      take(state, payload)
      if #rest == 0 or did_not_pass(answer, payload, flow_id, number) then return end
      run_checks(state, flow_id, root, rest)
    end, true)
  end)
end

-- True when STEP's check is worth running before a later step's: it was not run or its files
-- changed, it does not wait, and no hole holds it back (a check would only fail on the
-- placeholders).
local function is_stale(step)
  local check = step.check
  if not check then return false end
  if check.state ~= "not run" and check.state ~= "files changed" then return false end
  return step.status ~= "waits" and #(step.holes or {}) == 0
end

-- The step numbers to check to check step TARGET of FLOW: each earlier step that is stale, then
-- TARGET. Example: steps 1 (passed), 2 (files changed), 3 (target) give `{ 2, 3 }`.
local function checks_to(flow, target)
  local numbers = {}
  for _, step in ipairs(flow.steps) do
    if step.number >= target then break end
    if is_stale(step) then table.insert(numbers, step.number) end
  end
  table.insert(numbers, target)
  return numbers
end

-- `r`: check the step under the cursor (a hole's line counts as its step). A done step says so.
local function check_here(state)
  local entry = entry_here(state)
  if not entry then return end
  if entry.step.status == "done" then
    return entry.step.enter and entry.step.enter.say and say(entry.step.enter.say)
  end
  for _ in pairs(state.checking) do return end
  run_checks(state, entry.flow.id, state.root, checks_to(entry.flow, entry.step.number))
end

-- ---- keys ----

-- `s`: pick another root from the payload's roots, each with its mark, label and progress.
local function switch_root(state)
  local roots = state.payload.roots or {}
  if #roots == 0 then return end
  vim.ui.select(roots, {
    prompt = "Root",
    format_item = function(root) return ("%s %s  %s"):format(root.mark, root.label, root.progress) end,
  }, function(root)
    if root and current == state then M.open(state.client, { root = M.root_key(roots, root) }) end
  end)
end

-- `n`: the form of the generator that makes a new root.
local function new_root(state)
  local start = state.payload.start
  if not start then return end
  spellbook.open_step({ start.generator, {} }, { client_id = state.client.id, from_status = { start = true } })
end

-- The buffer's keys.
local function bind_keys(state)
  local function map(lhs, fn) vim.keymap.set("n", lhs, fn, { buffer = state.buf, nowait = true }) end
  map("<CR>", function() enter_here(state) end)
  map("r", function() check_here(state) end)
  map("s", function() switch_root(state) end)
  map("n", function() new_root(state) end)
  map("R", function() M.redraw() end)
  map("q", M.close)
end

-- ---- redrawing ----

-- Ask again for the root shown and draw it, when the window is open.
function M.redraw()
  local state = current
  if not window_open(state) then return end
  ask_status(state, status_request(state, {}), function(payload) take(state, payload) end)
end

-- Redraw once the saves of the last moment are over.
local function redraw_soon(state)
  if state.timer then state.timer:stop() else state.timer = assert(vim.uv.new_timer()) end
  state.timer:start(M.debounce_ms, 0, vim.schedule_wrap(M.redraw))
end

-- Remember the last window that shows code; redraw when the status window is entered.
local function entered_a_window()
  local state = current
  if not state then return end
  local win = vim.api.nvim_get_current_win()
  if win == state.win then return M.redraw() end
  if vim.api.nvim_win_get_config(win).relative == "" and vim.api.nvim_win_get_buf(win) ~= state.buf then
    state.work_win = win
  end
end

-- A file of the project was saved: redraw once the saves of the last moment are over.
local function saved_a_file(buf)
  local state = current
  if window_open(state) and spellbook.root(buf) == state.client.config.root_dir then redraw_soon(state) end
end

-- The autocommands that keep the status current, made once.
local function watch_editor()
  local group = vim.api.nvim_create_augroup("sorcerer_spellbook_status", { clear = true })
  vim.api.nvim_create_autocmd("BufWritePost", { group = group, callback = function(a) saved_a_file(a.buf) end })
  vim.api.nvim_create_autocmd("WinEnter", { group = group, callback = entered_a_window })
end

-- ---- opening ----

-- The status's buffer, made on first use and kept after that (the window comes and goes).
local function buffer_of(client)
  local state = current
  if state and vim.api.nvim_buf_is_valid(state.buf) then
    state.client = client
    return state
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = "nofile", "hide", false
  vim.bo[buf].buflisted, vim.bo[buf].modifiable, vim.bo[buf].filetype = false, false, "spellbookstatus"
  pcall(vim.api.nvim_buf_set_name, buf, "spellbook://status")
  vim.b[buf].spellbook_pane = "status"
  local old = current
  current = {
    client = client, buf = buf, root = nil, asked = 0, checking = {}, stops = {}, outputs = {},
    work_win = old and old.work_win,
  }
  bind_keys(current)
  return current
end

-- The window that shows STATE's buffer in this tab or another, or nil.
local function window_of(state)
  local found = vim.fn.win_findbuf(state.buf)
  for _, win in ipairs(found) do
    if vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage() then return win end
  end
  return found[1]
end

-- Make the window's look: a quiet one, no numbers, no wrapping.
local function quiet(win)
  for name, value in pairs({
    wrap = false, number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0",
    cursorline = true, list = false, spell = false, winfixheight = true,
  }) do
    vim.wo[win][name] = value
  end
end

-- Go to the window that shows the status, or open one where the setting says.
local function show_window(state)
  local shown = window_of(state)
  if shown then
    state.win = shown
    return vim.api.nvim_set_current_win(shown)
  end
  local here = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_config(here).relative == "" then state.work_win = here end
  local setting = settings()
  if setting.position == "tab" then
    vim.cmd("tabnew")
  elseif setting.position == "right" then
    vim.cmd(("botright vertical %dsplit"):format(setting.size))
  else
    vim.cmd(("botright %dsplit"):format(setting.size))
  end
  state.win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(state.win, state.buf)
  quiet(state.win)
end

-- After the first draw of an open: the cursor on the step (or first hole) the apply made, and the
-- check of that step when the apply left nothing to fill in a trusted project.
local function settle(state, o)
  if o.focus then
    local layout = state.layout
    local row
    for at = 1, #layout.lines do
      local entry = layout.rows[at]
      if entry and entry.flow.id == o.focus.flow and entry.step.number == o.focus.step then
        row = row or at
        if o.focus.first_hole and entry.hole then
          row = at
          break
        end
      end
    end
    if row and window_open(state) then pcall(vim.api.nvim_win_set_cursor, state.win, { row, 0 }) end
  end
  if o.check then run_checks(state, o.check.flow, state.root, { o.check.step }) end
end

-- Show the status on CLIENT: `o.root` names the root (else `o.file`'s root, else the root already
-- shown, else the server's choice); `o.focus` (`{ flow, step, first_hole }`) and `o.check`
-- (`{ flow, step }`) are what an apply started here asks for (see `after_apply`).
function M.open(client, o)
  o = o or {}
  local state = buffer_of(client)
  watch_editor()
  show_window(state)
  ask_status(state, status_request(state, o), function(payload)
    local where = (not o.focus) and whereabouts(state) or nil
    state.payload = payload
    state.root = root_shown(payload)
    draw(state, where)
    settle(state, o)
  end)
end

-- Close the window, keeping the buffer.
function M.close()
  local state = current
  if not window_open(state) then return end
  if not pcall(vim.api.nvim_win_close, state.win, true) then
    vim.api.nvim_win_set_buf(state.win, vim.api.nvim_create_buf(true, false))
  end
end

-- The file of the current buffer when it is a file, for the server to find its root.
local function file_here()
  local buf = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  if vim.bo[buf].buftype ~= "" or name == "" then return nil end
  return vim.fs.normalize(name)
end

-- `:Spellbook status [Root]` and the key: from a file, its root; from the status buffer, the root
-- it shows.
function M.command(root)
  local in_status = current and vim.api.nvim_get_current_buf() == current.buf
  local client = in_status and current.client or spellbook.client_here()
  if not client then
    return say("spellbook: open a file in the project first (and check `spellbook.enabled` and that the spellbook binary is installed)", vim.log.levels.WARN)
  end
  M.open(client, { root = root, file = not in_status and file_here() or nil })
end

-- After an apply (APPLIED: `{ from, holes_left, wrote }`). Started from the status (`from` is the
-- `from_status` the step's Enter gave: `{ root, flow, step, trusted }`, or `{ start = true }` for
-- `n`): the status takes focus on the step applied, or on its first hole when it left any, and a
-- trusted project's step that left no hole is checked at once. A new root is shown by asking
-- with the first file written (`wrote`). An apply started elsewhere only redraws the status.
function M.after_apply(client, applied)
  local from = applied.from
  if not from then return M.redraw() end
  if from.start then return M.open(client, { file = applied.wrote }) end
  local step = { flow = from.flow, step = from.step }
  M.open(client, {
    root = from.root,
    focus = { flow = from.flow, step = from.step, first_hole = (applied.holes_left or 0) > 0 },
    check = from.trusted and (applied.holes_left or 0) == 0 and step or nil,
  })
end

-- The status's lines, or nil before it was drawn (for a spec).
function M.lines()
  local state = current
  if not (state and state.layout and vim.api.nvim_buf_is_valid(state.buf)) then return nil end
  return vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)
end

-- The status's buffer and window (nil when it has none open), or nil (for a spec).
function M.pane()
  local state = current
  if not (state and vim.api.nvim_buf_is_valid(state.buf)) then return nil end
  return state.buf, window_open(state) and state.win or nil
end

return M
