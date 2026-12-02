-- A sequence's checklist: the steps of a sequence (the pack's `aggregate`: domain model,
-- persistence, use cases, routes and pages) for one root, each with its mark, what exists and
-- what its check last said. It is one float, drawn from the server's `spellbook.steps` reply.
--
--   ╭ Aggregate ───────────────────────────────────────────────╮
--   │ Root  Workout ▾  (o)                                      │
--   │                                                           │
--   │ ✔ 1  Domain model     workout.rs · Entry, Set · 2 methods │
--   │ ◐ 3  Use cases        log_set new                         │
--   │        check not run                                      │
--   │ ○ 4  Routes and pages                                     │
--   │        waits for step 3                                   │
--   │                                                           │
--   │ Enter step · r check · R refresh · o other aggregate · Esc close │
--   ╰───────────────────────────────────────────────────────────╯
--
-- Enter on a step opens that step's generator window with the root given (the same path as the
-- code action `spellbook.open`); the form is not drawn here. `r` runs the step's check
-- (`spellbook.check`); `R` asks the steps again. All the text (lines, notes, the check's command,
-- the trust sentence) is the server's, shown as it sends it. After an apply made from the
-- checklist (`after_apply`), a trusted project's check runs on its own and the checklist reopens.
local M = {}

local spellbook = require("sorcerer.spellbook")

local ns = vim.api.nvim_create_namespace("sorcerer_spellbook_steps")

local KEYS = " Enter step · r check · R refresh · o other aggregate · Esc close "
-- Once every step is done there is nothing to open or check: only these keys are left.
local KEYS_ALL_DONE = " R refresh · o other aggregate · Esc close "

-- the checklist open now, or nil: only one at a time
local current = nil

local function say(text, level)
  vim.notify(text, level or vim.log.levels.INFO)
end

-- Close the checklist, if one is open.
function M.close()
  local state = current
  if not state then return end
  current = nil
  if vim.api.nvim_win_is_valid(state.win) then pcall(vim.api.nvim_win_close, state.win, true) end
end

-- The checklist's text as lines, and which line holds which step.
-- Returns `lines, step_rows, dim_rows` where `step_rows[row]` is the step on that row (1-based) and
-- `dim_rows` are the rows of notes. STATE.checking is the step number being checked, if any;
-- STATE.stops maps a step number to a sentence the server refused it with.
local function layout(state)
  local reply = state.reply
  local lines, step_rows, dim_rows = {}, {}, {}
  local label = reply.root or "?"
  for _, root in ipairs(reply.roots or {}) do
    if M.root_key(reply.roots, root) == reply.root or root.name == reply.root then
      label = root.feature .. " · " .. root.name
    end
  end
  table.insert(lines, (" Root  %s ▾  (o)"):format(label))
  table.insert(lines, "")
  for _, step in ipairs(reply.steps or {}) do
    local text = (" %s %d  %s"):format(step.mark or " ", step.number, step.name)
    if step.line and step.line ~= "" then text = text .. "  " .. step.line end
    if state.checking == step.number then text = text .. "  checking…" end
    table.insert(lines, text)
    step_rows[#lines] = step
    local notes = vim.list_extend({}, step.notes or {})
    if state.stops[step.number] then table.insert(notes, state.stops[step.number]) end
    for _, note in ipairs(notes) do
      table.insert(lines, "      " .. note)
      table.insert(dim_rows, #lines)
    end
  end
  local finished = M.all_done(reply)
  if finished then
    table.insert(lines, "")
    table.insert(lines, M.all_done_text(reply))
  end
  table.insert(lines, "")
  table.insert(lines, finished and KEYS_ALL_DONE or KEYS)
  table.insert(dim_rows, #lines)
  return lines, step_rows, dim_rows
end

-- True when the reply has steps and every one is done: made, its holes filled, its check passed.
function M.all_done(reply)
  local steps = reply.steps or {}
  if #steps == 0 then return false end
  for _, step in ipairs(steps) do
    if step.status ~= "done" then return false end
  end
  return true
end

-- The line under a finished checklist. Example: ` All 4 steps are done and checked: nothing
-- left to do for Exercise.`
function M.all_done_text(reply)
  return (" All %d steps are done and checked: nothing left to do for %s."):format(#reply.steps, reply.root or "this aggregate")
end

-- What a key on a done step says instead of running it. Example: `spellbook: step 2,
-- Persistence, is done and checked. Edit its files and it opens again.`
local function done_step_text(step)
  return ("spellbook: step %d, %s, is done and checked. Edit its files and it opens again."):format(step.number, step.name)
end

-- What to send the server to name ROOT (`{ name, feature }`) among ROOTS: its name, or
-- `feature::Name` when two features have a root of that name.
-- Example: `Workout`; with two `Workout`s, `workouts::Workout`.
function M.root_key(roots, root)
  for _, other in ipairs(roots) do
    if other ~= root and other.name == root.name then return root.feature .. "::" .. root.name end
  end
  return root.name
end

-- Draw STATE's reply into its buffer and size the float to it.
local function draw(state)
  local lines, step_rows, dim_rows = layout(state)
  state.step_rows = step_rows
  local buf = state.buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, row in ipairs(dim_rows) do
    vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, { line_hl_group = "Comment" })
  end
  local box = require("sorcerer.spellbook_box").now()
  local config = vim.api.nvim_win_get_config(state.win)
  config.width, config.height, config.row, config.col = box.width, box.height, box.row, box.col
  config.title = " " .. (state.reply.name or state.reply.sequence or "Sequence") .. " "
  vim.api.nvim_win_set_config(state.win, config)
end

-- The step under the cursor, or nil off the step lines (a note belongs to the step above it).
local function step_here(state)
  local row = vim.api.nvim_win_get_cursor(state.win)[1]
  while row >= 1 do
    if state.step_rows[row] then return state.step_rows[row] end
    row = row - 1
  end
end

-- The sentence the check run is refused or failed with, shown under the step; the output of a
-- failed check goes to a split.
local function show_output_tail(tail)
  if tail == nil or tail == vim.NIL or tail == "" then return false end
  local lines = type(tail) == "table" and tail or vim.split(tail, "\n", { plain = true })
  if #lines == 0 then return false end
  vim.cmd("botright new")
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].swapfile = "nofile", "wipe", false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_set_name(buf, "spellbook check output")
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, nowait = true })
  return true
end

-- A reply carrying a `stop` (a sentence the server refuses with) names it; the checklist keeps it.
local function stop_of(reply)
  if reply.stop and reply.stop ~= vim.NIL then return reply.stop end
end

-- Draw REPLY (a steps reply) as the checklist, in a new float, or in the open one.
local function show(client, reply, o)
  local state = current
  if state and vim.api.nvim_win_is_valid(state.win) then
    state.reply, state.checking = reply, nil
  else
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.b[buf].spellbook_pane = "steps"
    local win = vim.api.nvim_open_win(buf, true, {
      relative = "editor", style = "minimal", border = "rounded", title = " ", width = 40, height = 3,
      row = 1, col = 1,
    })
    vim.wo[win].wrap = false
    vim.wo[win].cursorline = true
    state = { client = client, buf = buf, win = win, reply = reply, stops = {} }
    current = state
    M.keys(state)
    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(win), once = true,
      callback = function() if current == state then current = nil end end,
    })
  end
  state.stops = (o and o.stops) or {}
  draw(state)
  if o and o.step_number then
    for row, step in pairs(state.step_rows) do
      if step.number == o.step_number then vim.api.nvim_win_set_cursor(state.win, { row, 0 }) end
    end
  else
    local first = 3
    for row = 3, vim.api.nvim_buf_line_count(state.buf) do
      if state.step_rows[row] then first = row break end
    end
    pcall(vim.api.nvim_win_set_cursor, state.win, { first, 0 })
  end
end

-- Ask `spellbook.steps` for SEQUENCE and ROOT (nil: the server picks); HANDLER(reply).
local function ask_steps(client, sequence, root, handler)
  spellbook.command(client, "spellbook.steps", { sequence, root }, handler)
end

-- The root the current buffer is about, guessed from its text: the name under the cursor when it
-- is a struct the buffer declares, else the first `struct Name` in it. Nil when it has none.
local function root_of_buffer()
  local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  local word = vim.fn.expand("<cword>")
  if word ~= "" and text:find("struct%s+" .. vim.pesc(word) .. "%f[%W]") then return word end
  return text:match("struct%s+([%a_][%w_]*)")
end

-- Open the checklist of `o.sequence` on CLIENT for the root `o.root`, else the aggregate the
-- current buffer holds, else the server's first root (it answers `spellbook.steps [sequence]`
-- for that one). A guess the server does not know is dropped, and the server picks. `o.reply` is
-- a steps reply already in hand (after a check), drawn without asking again.
function M.open(client, o)
  o = o or {}
  M.close()
  if o.reply then return show(client, o.reply, o) end
  local guess = o.root or root_of_buffer()
  ask_steps(client, o.sequence, guess, function(reply)
    if stop_of(reply) and guess and not o.root then
      return ask_steps(client, o.sequence, nil, function(again)
        if stop_of(again) then return say(stop_of(again), vim.log.levels.WARN) end
        show(client, again, o)
      end)
    end
    if stop_of(reply) then return say(stop_of(reply), vim.log.levels.WARN) end
    show(client, reply, o)
  end)
end

-- Enter: the step's generator window, root given. A step that waits says what it waits for.
local function open_step_here(state)
  local step = step_here(state)
  if not step then return end
  if step.status == "done" then return say(done_step_text(step)) end
  if step.status == "waits" or not step.generator then
    return say(("spellbook: %s"):format((step.notes or {})[1] or "this step waits"), vim.log.levels.WARN)
  end
  local reply = state.reply
  local given = {}
  if reply.input then given[reply.input] = reply.root end
  local checklist = { sequence = reply.sequence, root = reply.root, step = step.number, trusted = reply.trusted }
  M.close()
  spellbook.open_step({ step.generator, given }, { client_id = state.client.id, checklist = checklist })
end

-- Run the check of STEP (a step number) of the SEQUENCE for ROOT; HANDLER(reply) with the server's
-- answer: a steps reply plus `output_tail` on a failure, or a `stop` sentence.
local function run_check(client, sequence, root, step, handler)
  spellbook.command(client, "spellbook.check", { sequence, root, step }, handler)
end

-- True when STEP's check is worth running before a later step's: it has one, it is not passed (it
-- was not run, or its files changed), and no hole is open in its files (a check would only fail
-- on the placeholders).
local function is_stale(step)
  local check = step.check
  if not check or check == vim.NIL then return false end
  if check.state ~= "not run" and check.state ~= "files changed" then return false end
  for _, note in ipairs(step.notes or {}) do
    if note:find("holes? open") then return false end
  end
  return true
end

-- The first step before TARGET (a step number) in REPLY whose check is stale, or nil.
local function first_stale_before(reply, target)
  for _, step in ipairs(reply.steps or {}) do
    if step.number >= target then return nil end
    if is_stale(step) then return step end
  end
end

-- True when the answer to the check of step NUMBER says it did not pass: a stop, a problem, or the
-- step's check failed.
local function check_did_not_pass(answer, number)
  if stop_of(answer) or (answer.problem and answer.problem ~= vim.NIL) then return true end
  for _, step in ipairs(answer.steps or {}) do
    if step.number == number and step.check and step.check ~= vim.NIL and step.check.state == "failed" then return true end
  end
  return false
end

-- Run the checks that lead to TARGET (a step number) from REPLY, in order: each earlier step whose
-- check is stale, then TARGET itself. Stops at the first that did not pass and shows it. Each
-- answer redraws the checklist, which also frees the steps that waited on the one just checked.
local function run_checks_to(state, reply, target)
  local step = first_stale_before(reply, target)
  local number = step and step.number or target
  state.checking = number
  draw(state)
  run_check(state.client, reply.sequence, reply.root, number, function(answer)
    if current ~= state then return end
    state.checking = nil
    if stop_of(answer) then
      state.stops = { [number] = stop_of(answer) }
      return draw(state)
    end
    local problem = answer.problem
    show(state.client, answer, { step_number = number, stops = problem and { [number] = problem } or nil })
    if show_output_tail(answer.output_tail) or number == target or check_did_not_pass(answer, number) then return end
    run_checks_to(current, answer, target)
  end)
end

-- `r`: check the step under the cursor, after each earlier step whose check is stale (an edit of
-- the root file leaves them all so), in order. The line shows `checking…` until the server answers.
local function recheck(state)
  local step = step_here(state)
  if not step or state.checking then return end
  if step.status == "done" then return say(done_step_text(step)) end
  run_checks_to(state, state.reply, step.number)
end

-- `o`: pick another root from the reply's menu, and ask the steps for it.
local function other_root(state)
  local roots = state.reply.roots or {}
  if #roots == 0 then return end
  vim.ui.select(roots, {
    prompt = "Root",
    format_item = function(root) return root.feature .. " · " .. root.name end,
  }, function(root)
    if not root or current ~= state then return end
    M.open(state.client, { sequence = state.reply.sequence, root = M.root_key(roots, root) })
  end)
end

-- The checklist's keys (set up in `show`).
function M.keys(state)
  local function map(lhs, fn) vim.keymap.set("n", lhs, fn, { buffer = state.buf, nowait = true }) end
  map("<CR>", function() open_step_here(state) end)
  map("r", function() recheck(state) end)
  map("R", function()
    M.open(state.client, { sequence = state.reply.sequence, root = state.reply.root })
  end)
  map("o", function() other_root(state) end)
  map("<Esc>", M.close)
  map("q", M.close)
end

-- The checklist (a steps reply) as lines, for a spec.
function M.lines()
  if not current then return nil end
  return vim.api.nvim_buf_get_lines(current.buf, 0, -1, false)
end

-- The buffer and window of the checklist, or nil (for a spec).
function M.pane()
  if current then return current.buf, current.win end
end

-- After an apply made from the checklist (CHECKLIST, `{ sequence, root, step, trusted }`): when the
-- apply left no hole to fill and the project is trusted, run the step's check; then reopen the
-- checklist with what the server answered. An apply with holes leaves the checklist closed, so the
-- holes are in front of you (reopen it from the picker). An untrusted project reopens it without a
-- check, and the checklist says how to trust it.
function M.after_apply(client, checklist, holes_left)
  if not checklist or holes_left > 0 then return end
  local function reopen(reply)
    local problem = reply.problem
    M.open(client, {
      sequence = checklist.sequence, root = checklist.root, reply = reply, step_number = checklist.step,
      stops = problem and { [checklist.step] = problem } or nil,
    })
    if reply then show_output_tail(reply.output_tail) end
  end
  if not checklist.trusted then
    return M.open(client, { sequence = checklist.sequence, root = checklist.root })
  end
  run_check(client, checklist.sequence, checklist.root, checklist.step, function(answer)
    if stop_of(answer) then
      return M.open(client, { sequence = checklist.sequence, root = checklist.root })
    end
    reopen(answer)
  end)
end

return M
