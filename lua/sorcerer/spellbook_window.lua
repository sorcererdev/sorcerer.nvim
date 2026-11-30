-- `:Spellbook new` as one window: the generators across the top, the form and the preview side
-- by side under them, and a key line at the bottom.
--
--   ╭ generators ───────────────────────────────────────────────────────────────╮
--   │> cr                                                                       │
--   │▸ crud       A whole resource from its fields: domain type, migration, …   │
--   ╰───────────────────────────────────────────────────────────────────────────╯
--   ╭ CRUD ───────────────────────────────╮╭ preview ───────────────────────────╮
--   │Feature   projects ▾  new …          ││+ src/features/projects/…          │
--   │Model     project                    ││~ src/app.rs (+3 −0)                │
--   │Fields    Name   Kind   ?            ││1 hole to fill                      │
--   ╰─────────────────────────────────────╯╰────────────────────────────────────╯
--    Enter apply · Tab next · S-Tab previous · i edit · … · C-o full review · Esc close
--
-- The top pane lists the project's generators, the ones you applied lately first
-- (spellbook_recent.lua), narrowed as you type on its `>` line. The left one below is the form the
-- server describes for the picked generator (`spellbook.form`, drawn by spellbook_form.lua). The
-- right one is the plan, made again 250 ms after each change: `spellbook.form` with the inputs
-- you edited, then `spellbook.plan` with every value of its reply. While an input has a problem
-- or the plan stops, the preview shows that sentence and Enter says it instead of applying.
-- Enter applies through spellbook.lua's apply, which saves what it landed.
local M = {}

local spellbook = require("sorcerer.spellbook")
local form = require("sorcerer.spellbook_form")
local recent = require("sorcerer.spellbook_recent")

-- how long after a change the form and the plan are asked again (a spec shortens it)
M.debounce_ms = 250

local ns = vim.api.nvim_create_namespace("sorcerer_spellbook_window")

-- the window open now, or nil: only one at a time
local current = nil

local KEYS = {
  generators = " type to search · Enter pick · Tab form · Esc close ",
  form = " Enter apply · Tab next · S-Tab previous · i edit · a add row · dd remove · Space optional · C-o full review · Esc close ",
  preview = " Enter apply · Tab generators · C-o full review · Esc close ",
}

local function say(text, level)
  vim.notify(text, level or vim.log.levels.INFO)
end

-- T, or an empty JSON object when T is empty (an empty Lua table is sent as `[]`).
local function as_object(t)
  return next(t) == nil and vim.empty_dict() or t
end

-- ---- opening and closing ----

-- The current buffer's file as a path from ROOT, or nil when it is not a file under ROOT.
-- Example: root `/p`, buffer `/p/src/billing/models.py` → `src/billing/models.py`.
local function here_in(root)
  local name = vim.api.nvim_buf_get_name(0)
  if name == "" or vim.bo.buftype ~= "" then return nil end
  name, root = vim.fs.normalize(name), vim.fs.normalize(root)
  if name:sub(1, #root + 1) ~= root .. "/" then return nil end
  return name:sub(#root + 2)
end

-- Where each pane goes for COUNT generators: the generators across the top, as tall as the list
-- up to a third of the space; the form and the preview side by side under them, the form a little
-- narrower; the key line at the bottom. With 160 columns, 40 lines and 22 generators: the list is
-- 11 lines (it scrolls), the form 69 columns and the preview 85, both 21 lines.
local function geometry(count)
  local width = math.min(vim.o.columns - 4, 200)
  local height = math.max(14, math.min(vim.o.lines - 6, 40))
  local list_height = math.max(4, math.min(count + 1, math.floor(height / 3)))
  local below = height - list_height - 2
  local form_width = math.max(46, math.floor((width - 2) * 0.45))
  local preview_width = math.max(20, width - form_width - 2)
  local row = math.max(0, math.floor((vim.o.lines - height - 3) / 2))
  local col = math.max(0, math.floor((vim.o.columns - width) / 2))
  local below_row = row + list_height + 2
  return {
    generators = { row = row, col = col, width = width, height = list_height },
    form = { row = below_row, col = col, width = form_width, height = below },
    preview = { row = below_row, col = col + form_width + 2, width = preview_width, height = below },
    keys = { row = below_row + below + 2, col = col, width = width, height = 1 },
  }
end

local TITLES = { generators = " generators ", form = " form ", preview = " preview " }

-- Open the four floats of STATE: a scratch buffer each, marked with its pane's name.
local function open_panes(state)
  for name, place in pairs(geometry(#state.generators)) do
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.b[buf].spellbook_pane = name
    local config = vim.tbl_extend("force", place, { relative = "editor", style = "minimal" })
    if name == "keys" then
      config.focusable = false
    else
      config.border, config.title = "rounded", TITLES[name]
    end
    state.bufs[name] = buf
    state.wins[name] = vim.api.nvim_open_win(buf, false, config)
    vim.wo[state.wins[name]].wrap = false
  end
  vim.api.nvim_buf_set_lines(state.bufs.keys, 0, -1, false, { KEYS.generators })
  vim.wo[state.wins.preview].wrap = true
end

-- Close the window, if one is open.
function M.close()
  local state = current
  if not state then return end
  current = nil
  state.closed = true
  state.timer:stop()
  if not state.timer:is_closing() then state.timer:close() end
  pcall(vim.api.nvim_del_augroup_by_id, state.group)
  if vim.fn.mode():sub(1, 1) == "i" then vim.cmd("stopinsert") end
  for _, win in pairs(state.wins) do
    if vim.api.nvim_win_is_valid(win) then pcall(vim.api.nvim_win_close, win, true) end
  end
end

-- Close the whole window when any of its floats is closed (`:q` in one of them).
local function close_together(state)
  for _, win in pairs(state.wins) do
    vim.api.nvim_create_autocmd("WinClosed", {
      group = state.group, pattern = tostring(win),
      callback = function() vim.schedule(M.close) end,
    })
  end
end

-- Show the key line of the pane NAME while it has the cursor.
local function keys_follow_focus(state)
  for _, name in ipairs({ "generators", "form", "preview" }) do
    vim.api.nvim_create_autocmd("BufEnter", {
      group = state.group, buffer = state.bufs[name],
      callback = function()
        if vim.api.nvim_buf_is_valid(state.bufs.keys) then
          vim.api.nvim_buf_set_lines(state.bufs.keys, 0, -1, false, { KEYS[name] })
        end
      end,
    })
  end
end

local function focus(state, name)
  if vim.api.nvim_win_is_valid(state.wins[name]) then vim.api.nvim_set_current_win(state.wins[name]) end
end

-- defined below, in reading order
local list_keys, form_keys, preview_keys, draw_list, pick

-- Open the window over CLIENT's project: `{ generator = id | nil, given = { name = value } }`.
-- With a generator named, its form has the cursor and GIVEN are its inputs as you typed them;
-- else the generators' search line has it.
function M.open(client, o)
  M.close()
  o = o or {}
  local root = client.config.root_dir
  local here = here_in(root)
  spellbook.command(client, "spellbook.generators", {}, function(generators)
    if generators.stop then return say(generators.stop, vim.log.levels.WARN) end
    if #generators == 0 then return say("spellbook: this project has no generators", vim.log.levels.WARN) end
    local named = o.generator and vim.tbl_filter(function(g) return g.id == o.generator end, generators)[1]
    if o.generator and not named then return say(("spellbook: no generator named %s"):format(o.generator), vim.log.levels.WARN) end
    local state = {
      client = client, root = root, here = here,
      generators = recent.order(root, generators), query = "", selected = 1,
      changes = 0, shown = -1, timer = assert(vim.uv.new_timer()),
      bufs = {}, wins = {}, group = vim.api.nvim_create_augroup("sorcerer_spellbook_window", { clear = true }),
    }
    current = state
    open_panes(state)
    close_together(state)
    keys_follow_focus(state)
    list_keys(state)
    form_keys(state)
    preview_keys(state)
    draw_list(state)
    if named then return pick(state, named, o.given) end
    focus(state, "generators")
    vim.api.nvim_win_set_cursor(state.wins.generators, { 1, 2 })
    vim.cmd("startinsert!")
  end)
end

-- ---- the generators pane ----

-- The generators whose id, name or summary holds QUERY, any case.
local function matching(generators, query)
  local wanted = query:lower()
  return vim.tbl_filter(function(g)
    return (g.id .. " " .. (g.name or "") .. " " .. (g.summary or "")):lower():find(wanted, 1, true) ~= nil
  end, generators)
end

-- The list's lines under the search line: one generator each, `▸` on the selected one.
local function list_lines(state)
  local lines = {}
  local id_width = 0
  for _, generator in ipairs(state.matches) do id_width = math.max(id_width, #generator.id) end
  for i, generator in ipairs(state.matches) do
    local id = generator.id .. string.rep(" ", id_width + 2 - #generator.id)
    table.insert(lines, (i == state.selected and "▸ " or "  ") .. id .. " " .. (generator.summary or ""))
  end
  return lines
end

-- Draw the generators matching the search line under it (the search line is left as typed).
draw_list = function(state)
  state.matches = matching(state.generators, state.query)
  state.selected = math.max(1, math.min(state.selected, #state.matches))
  local buf = state.bufs.generators
  if vim.api.nvim_buf_line_count(buf) == 1 and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "" then
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "> " .. state.query })
  end
  vim.api.nvim_buf_set_lines(buf, 1, -1, false, list_lines(state))
end

-- Read the search line after you typed on it, keeping its `> `.
local function searched(state)
  local buf = state.bufs.generators
  local line = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
  local query = line:gsub("^>%s?", "")
  if query ~= state.query then state.selected = 1 end
  state.query = query
  if line:sub(1, 2) ~= "> " then vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "> " .. query }) end
  draw_list(state)
end

local function move_selection(state, by)
  state.selected = math.max(1, math.min(state.selected + by, #state.matches))
  draw_list(state)
end

-- The generator Enter picks in the list: the one under the cursor, else the selected one.
local function chosen(state)
  local row = vim.api.nvim_win_get_cursor(state.wins.generators)[1]
  if vim.fn.mode():sub(1, 1) ~= "i" and row > 1 then return state.matches[row - 1] end
  return state.matches[state.selected]
end

list_keys = function(state)
  local buf = state.bufs.generators
  local function map(modes, lhs, fn) vim.keymap.set(modes, lhs, fn, { buffer = buf, nowait = true }) end
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = state.group, buffer = buf, callback = function() searched(state) end,
  })
  map({ "n", "i" }, "<CR>", function()
    local generator = chosen(state)
    if generator then pick(state, generator, {}) end
  end)
  map("i", "<Down>", function() move_selection(state, 1) end)
  map("i", "<C-n>", function() move_selection(state, 1) end)
  map("i", "<Up>", function() move_selection(state, -1) end)
  map("i", "<C-p>", function() move_selection(state, -1) end)
  map({ "n", "i" }, "<Tab>", function()
    if state.generator then vim.cmd("stopinsert"); focus(state, "form") end
  end)
  map("n", "<Esc>", M.close)
  map("n", "q", M.close)
end

-- ---- the form pane ----

-- defined below
local draw_form, draw_help, changed

-- Pick GENERATOR: a fresh form with GIVEN as your inputs, the cursor in it, and the form and the
-- plan asked at once.
pick = function(state, generator, given)
  vim.cmd("stopinsert")
  state.generator = generator
  state.form = form.new(given)
  state.reply, state.plan, state.stop = nil, nil, nil
  for i, g in ipairs(state.matches) do
    if g == generator then state.selected = i end
  end
  draw_list(state)
  local config = vim.api.nvim_win_get_config(state.wins.form)
  config.title = " " .. (generator.name or generator.id) .. " "
  vim.api.nvim_win_set_config(state.wins.form, config)
  draw_form(state)
  focus(state, "form")
  changed(state, true)
end

-- What the form's cursor is on: the line's place (spellbook_form.layout), its input in the reply,
-- and the row's part under the cursor (nil on the `?` toggle or off the parts).
local function under_cursor(state)
  if not state.layout or not state.reply then return nil end
  local row, col = unpack(vim.api.nvim_win_get_cursor(state.wins.form))
  local place = state.layout.places[row]
  if not place then return nil end
  local part = nil
  for _, cell in ipairs(place.cells or {}) do
    if col >= cell.from and col < cell.to then part = cell.part end
  end
  return place, form.input(state.reply, place.input), part, row
end

-- Set BUF's lines from FIRST (0-based) on to LINES, keeping it read-only for you.
local function put_lines(buf, first, lines)
  local was = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, first, -1, false, lines)
  vim.bo[buf].modifiable = was
end

-- Draw the form from the latest reply and your edits, then its help lines. While you type a
-- value in place, that line is left as you have it.
draw_form = function(state)
  local buf = state.bufs.form
  if not vim.api.nvim_buf_is_valid(buf) then return end
  if not state.reply then return put_lines(buf, 0, { "asking spellbook for the form…" }) end
  local layout = form.layout(state.form, state.reply)
  local editing = state.editing
  if editing then
    if #layout.lines ~= #state.layout.lines then return end -- drawn when you leave insert mode
    layout.lines[editing.row] = vim.api.nvim_buf_get_lines(buf, editing.row - 1, editing.row, false)[1]
  end
  state.layout = layout
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if editing then
    vim.api.nvim_buf_set_lines(buf, 0, editing.row - 1, false, vim.list_slice(layout.lines, 1, editing.row - 1))
    vim.api.nvim_buf_set_lines(buf, editing.row, #layout.lines, false, vim.list_slice(layout.lines, editing.row + 1))
  else
    put_lines(buf, 0, layout.lines)
  end
  for _, mark in ipairs(layout.marks) do
    if not editing or mark.row ~= editing.row - 1 then
      vim.api.nvim_buf_set_extmark(buf, ns, mark.row, 0, { virt_text = mark.chunks, virt_text_pos = "eol" })
    end
  end
  draw_help(state)
end

-- The help of what the cursor is on, under the form after an empty line.
draw_help = function(state)
  if not state.layout or state.editing then return end
  local place, _, part = under_cursor(state)
  local width = vim.api.nvim_win_get_width(state.wins.form) - 1
  local help = form.help_lines(state.reply, place, part, width)
  put_lines(state.bufs.form, #state.layout.lines, vim.list_extend({ "" }, help))
  for i = 1, #help do
    vim.api.nvim_buf_set_extmark(state.bufs.form, ns, #state.layout.lines + i, 0, { line_hl_group = "Comment" })
  end
end

-- After an edit of yours: the form drawn at once, the form and plan asked again.
local function edited(state)
  draw_form(state)
  changed(state)
end

-- ---- typing a text value in place ----

-- The value typed on the line being edited, after its label.
local function typed(state)
  local editing = state.editing
  local line = vim.api.nvim_buf_get_lines(state.bufs.form, editing.row - 1, editing.row, false)[1] or ""
  return vim.trim(line:sub(editing.value_col + 1))
end

-- Keep what is typed as the input's value. Typing back the text it had before you started is
-- no edit, so an input that was following its default keeps following it.
local function keep_typed(state)
  local editing = state.editing
  local text = typed(state)
  if text == editing.before and not editing.was_given then
    state.form.given[editing.input] = nil
  else
    form.set(state.form, editing.input, text)
  end
  changed(state)
end

-- Start typing INPUT's value on line ROW in place: `i` after the value, `c` over it (HOW).
local function type_in_place(state, row, place, input, how)
  local buf = state.bufs.form
  local before = state.form.given[input.name] or input.value or ""
  local label = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]:sub(1, place.value_col)
  local line = label .. (how == "c" and "" or before)
  state.editing = { row = row, input = input.name, value_col = place.value_col, before = before,
    was_given = state.form.given[input.name] ~= nil }
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_clear_namespace(buf, ns, row - 1, row)
  vim.api.nvim_buf_set_lines(buf, row - 1, row, false, { line })
  vim.api.nvim_win_set_cursor(state.wins.form, { row, #line })
  if how == "c" then keep_typed(state) end
  vim.cmd("startinsert!")
end

-- Leave the value being typed: keep it and draw the form again.
local function done_typing(state)
  if not state.editing then return end
  keep_typed(state)
  state.editing = nil
  vim.bo[state.bufs.form].modifiable = false
  draw_form(state)
end

-- While typing, the cursor stays on the value: off its line ends the edit, into the label is
-- put back after it.
local function keep_cursor_on_value(state)
  local editing = state.editing
  if not editing then return end
  local row, col = unpack(vim.api.nvim_win_get_cursor(state.wins.form))
  if row ~= editing.row then return vim.cmd("stopinsert") end
  if col < editing.value_col then vim.api.nvim_win_set_cursor(state.wins.form, { row, editing.value_col }) end
end

-- ---- the form's keys ----

-- `i` or `c` (HOW) on what the cursor is on: a text value typed in place, a menu picked, a row's
-- part edited (its `?` toggled), a list's header or add line adds a row.
local function edit(state, how)
  local place, input, part, row = under_cursor(state)
  if not input then return end
  local function after() edited(state) end
  if input.control == "rows" then
    if place.what ~= "item" then return M.add_row(state, input) end
    if not part then
      form.toggle_optional(state.form, input, place.item)
      return after()
    end
    return form.edit_part(state.form, input, place.item, part, after)
  end
  if input.control == "menu" then return form.choose(state.form, input, after) end
  type_in_place(state, row, place, input, how)
end

-- The line of row INDEX of the list input NAME in the form as drawn.
local function row_of_item(state, name, index)
  for row, place in pairs(state.layout.places) do
    if place.input == name and place.what == "item" and place.item == index then return row end
  end
end

-- Add a row to the list INPUT, the cursor on it, and ask its first part.
function M.add_row(state, input)
  local index = form.add_row(state.form, input, function() edited(state) end)
  edited(state)
  local row = row_of_item(state, input.name, index)
  if row then vim.api.nvim_win_set_cursor(state.wins.form, { row, 0 }) end
end

-- `dd` and `Space` on a row: remove it, or toggle its `?`.
local function on_row(state, change)
  local place, input = under_cursor(state)
  if not input or not place or place.what ~= "item" then return end
  change(state.form, input, place.item)
  edited(state)
end

-- Move the cursor to the next line of the form that holds something (BY = 1) or the previous
-- (BY = -1); before the first is the generators pane, after the last is the first again.
local function step(state, by)
  local rows = vim.tbl_keys(state.layout and state.layout.places or {})
  table.sort(rows)
  if #rows == 0 then return end
  local at = vim.api.nvim_win_get_cursor(state.wins.form)[1]
  local target = nil
  for i = (by > 0 and 1 or #rows), (by > 0 and #rows or 1), by do
    if (by > 0 and rows[i] > at) or (by < 0 and rows[i] < at) then target = rows[i]; break end
  end
  if not target and by < 0 then return focus(state, "generators") end
  vim.api.nvim_win_set_cursor(state.wins.form, { target or rows[1], 0 })
end

-- defined below
local when_shown, apply, full_review

form_keys = function(state)
  local buf = state.bufs.form
  local function map(modes, lhs, fn) vim.keymap.set(modes, lhs, fn, { buffer = buf, nowait = true }) end
  vim.bo[buf].modifiable = false
  map("n", "i", function() edit(state, "i") end)
  map("n", "c", function() edit(state, "c") end)
  map("n", "a", function()
    local _, input = under_cursor(state)
    if input and input.control == "rows" then M.add_row(state, input) end
  end)
  map("n", "dd", function() on_row(state, form.remove_row) end)
  map("n", "<Space>", function() on_row(state, form.toggle_optional) end)
  map("n", "<Tab>", function() step(state, 1) end)
  map("n", "<S-Tab>", function() step(state, -1) end)
  map("n", "<CR>", function() when_shown(state, apply) end)
  map("n", "<C-o>", function() when_shown(state, full_review) end)
  map("n", "<Esc>", M.close)
  map("n", "q", M.close)
  map("i", "<CR>", function() vim.cmd("stopinsert") end)
  map("i", "<Tab>", function()
    vim.cmd("stopinsert")
    vim.schedule(function() step(state, 1) end)
  end)
  vim.api.nvim_create_autocmd("TextChangedI", {
    group = state.group, buffer = buf, callback = function() if state.editing then keep_typed(state) end end,
  })
  vim.api.nvim_create_autocmd("InsertLeave", {
    group = state.group, buffer = buf, callback = function() done_typing(state) end,
  })
  vim.api.nvim_create_autocmd("CursorMovedI", {
    group = state.group, buffer = buf, callback = function() keep_cursor_on_value(state) end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = state.group, buffer = buf, callback = function() draw_help(state) end,
  })
end

-- ---- the preview pane: the plan, made again after each change ----

-- defined below
local refresh

-- Something changed: ask the form and the plan again after the debounce, or NOW. A reply to an
-- earlier change is thrown away, so the preview is always of the latest form. An Enter still
-- waiting for a preview is dropped: it was pressed for a form you have since changed, and the
-- plan of the new one is yours to see first.
changed = function(state, now)
  state.changes = state.changes + 1
  state.waiting = nil
  state.timer:stop()
  if now then return refresh(state) end
  state.timer:start(M.debounce_ms, 0, vim.schedule_wrap(function() refresh(state) end))
end

-- Show PLAN in the preview, or the sentence STOP: what Enter would apply, or why it would not.
-- What waited for this preview (an Enter pressed before it came) runs now.
local function show(state, asked, plan, stop)
  state.plan, state.stop, state.shown = plan, stop, asked
  local buf = state.bufs.preview
  if not vim.api.nvim_buf_is_valid(buf) then return end
  vim.api.nvim_buf_clear_namespace(buf, -1, 0, -1)
  if plan then
    require("sorcerer.spellbook_plan").draw(buf, plan)
  else
    put_lines(buf, 0, { stop })
    vim.api.nvim_buf_set_extmark(buf, ns, 0, 0, { line_hl_group = "WarningMsg" })
  end
  local waiting = state.waiting
  state.waiting = nil
  if waiting then waiting(state) end
end

-- True while the reply to change ASKED is still wanted: the window is open and nothing changed
-- since.
local function still(state, asked)
  return not state.closed and state.changes == asked
end

-- Ask the form for your edited inputs, draw it, then plan every value it has; an input's
-- problem is shown instead of a plan, with no request for one.
refresh = function(state)
  if state.closed or not state.generator then return end
  local asked, id = state.changes, state.generator.id
  spellbook.command(state.client, "spellbook.form", { id, as_object(state.form.given), state.here }, function(reply)
    if not still(state, asked) then return end
    if reply.stop then return show(state, asked, nil, reply.stop) end
    state.reply = reply
    draw_form(state)
    local problem = form.problem(reply)
    if problem then return show(state, asked, nil, problem) end
    spellbook.command(state.client, "spellbook.plan", { id, as_object(form.plan_inputs(reply, state.form)) }, function(plan)
      if not still(state, asked) then return end
      if plan.stop then return show(state, asked, nil, plan.stop) end
      show(state, asked, plan, nil)
    end)
  end)
end

-- Run ACTION(state) once the preview is of the latest form: now, or when its reply comes.
when_shown = function(state, action)
  if state.shown == state.changes then return action(state) end
  state.waiting = action
  state.timer:stop()
  refresh(state)
end

-- Enter: apply the plan shown, closing the window, or say why there is none.
apply = function(state)
  if state.stop then return say(state.stop, vim.log.levels.WARN) end
  if not state.plan then return end
  M.close()
  spellbook.apply_generation(state.client, state.plan, function() recent.remember(state.root, state.generator.id) end)
end

-- C-o: the plan in the full review float (every new file's text, every hunk), applied from there.
full_review = function(state)
  if state.stop then return say(state.stop, vim.log.levels.WARN) end
  if not state.plan then return end
  M.close()
  require("sorcerer.spellbook_plan").show(state.plan, function()
    spellbook.apply_generation(state.client, state.plan, function() recent.remember(state.root, state.generator.id) end)
  end)
end

preview_keys = function(state)
  local buf = state.bufs.preview
  local function map(lhs, fn) vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true }) end
  map("<CR>", function() when_shown(state, apply) end)
  map("<C-o>", function() when_shown(state, full_review) end)
  map("<Tab>", function() focus(state, "generators") end)
  map("<Esc>", M.close)
  map("q", M.close)
end

return M
