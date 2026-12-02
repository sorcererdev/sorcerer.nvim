-- `:Spellbook new` as one window: the generators across the top, the form and the preview side
-- by side under them, and a key line at the bottom.
--
--   ╭ generators ─────────────────────────────────────────────────────────────────────────────────╮
--   │> cr                                                                                         │
--   │▸ crud       A whole resource from its fields: domain type, migration, …                     │
--   ╰─────────────────────────────────────────────────────────────────────────────────────────────╯
--   ╭ CRUD ──────────────────────────────────────────────────╮╭ preview ───────────────────────────╮
--   │Feature    projects ▾  new · will be created            ││+ src/features/projects/…          │
--   │Model      project                                      ││~ src/app.rs (+3 −0)                │
--   │Fields     Name   Kind       Points to  Unique  Optional││1 hole to fill                      │
--   │           title  text                  [x]     [ ]     ││                                    │
--   │           owner  reference                     [ ]     ││                                    │
--   │           + add a field (a)                            ││                                    │
--   │                                                        ││                                    │
--   │Problem: Choose what "owner" points to.                 ││                                    │
--   ╰────────────────────────────────────────────────────────╯╰────────────────────────────────────╯
--    i/Enter edit · c clear · Tab/h/l next cell · j/k row · … · C-s apply · Esc close
--
-- The top pane lists the project's generators, the ones you applied lately first
-- (spellbook_recent.lua), narrowed as you type on its `>` line. The left one below is the form the
-- server describes for the picked generator (`spellbook.form`, drawn by spellbook_form.lua). The
-- right one is the plan, made again 250 ms after each change: `spellbook.form` with the inputs
-- you edited, then `spellbook.plan` with every value of its reply. While an input has a problem
-- or the plan stops, the preview shows that sentence and C-s says it instead of applying.
-- C-s (or Enter in the preview) applies through spellbook.lua's apply, which saves what it landed.
--
-- The form moves field to field, never a character at a time: the cursor sits at the start of a
-- plain input's value or of a table cell, highlighted (spellbook_form.lua's stops). Tab, j/k and
-- the arrows move; in a table h/l move cell to cell and skip the cells that do not apply. A text
-- field is typed in place only on an explicit key, as in a normal buffer: `i` or Enter (the value
-- kept, the cursor at its end), `A`, or `c`, `cc`, `S` (the value cleared); any other printable
-- key does nothing. Finishing it with Enter moves on, arriving at a menu opens it, and arriving
-- at a text cell that wants a value leaves the cursor on it in normal mode. In a table, `a` adds a row and walks it: Name,
-- Enter opens Kind, a reference opens Points to, then the cursor waits on `+ add a field`.
--
-- A tables input (persistence) is drawn by spellbook_form.lua as the tables the generator will
-- write. Its stops are each table's name, each column's name and each judgement. `i`, Enter or `c`
-- on a name types a new one (no `,` or `=`), `u` puts a renamed one back, Enter on a judgement
-- opens its choices. Each change is a pair `address=value` added to the input's text, which the
-- server answers with the tables again.
local M = {}

local spellbook = require("sorcerer.spellbook")
local form = require("sorcerer.spellbook_form")
local recent = require("sorcerer.spellbook_recent")

-- how long after a change the form and the plan are asked again (a spec shortens it)
M.debounce_ms = 250

local ns = vim.api.nvim_create_namespace("sorcerer_spellbook_window")
-- the highlight of the help or problem line under the form, apart from the form's own marks
local help_ns = vim.api.nvim_create_namespace("sorcerer_spellbook_window_help")

-- the window open now, or nil: only one at a time
local current = nil

local KEYS = {
  generators = " type to search · Enter pick · Tab form · Esc close ",
  preview = " Enter/C-s apply · Tab generators · C-o full review · Esc close ",
  typing = " Enter done, next · Tab done, next cell · Esc done ",
}

-- the form's key line for a field, defined with the form's keys below
local form_keys_text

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

-- Where each pane goes, filling the box every spellbook float takes (spellbook_box.lua): the
-- generators across the top, a third of the height (the list scrolls); the form and the preview
-- side by side under them, the form a little narrower; the key line at the bottom. The sizes come
-- from the editor alone, so the panes stay put whatever they show. In a 160 × 48 editor the box is
-- 150 × 40: the list is 13 lines, the form 66 columns and the preview 82, both 24 lines.
local function geometry()
  local box = require("sorcerer.spellbook_box").now()
  -- The key line sits under the bordered panes, outside any border: one line less for them.
  local width, height = box.width, box.height - 1
  local list_height = math.max(4, math.floor(height / 3))
  local below = height - list_height - 2
  local form_width = math.max(46, math.floor((width - 2) * 0.45))
  local preview_width = math.max(20, width - form_width - 2)
  local row, col = box.row, box.col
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
  for name, place in pairs(geometry()) do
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

-- What the form's cursor is on, `{ input, what, item, column }`, or nil (for a spec).
function M.focused()
  return current and current.focus
end

-- The column or input being typed in place, or nil (for a spec).
function M.editing()
  local e = current and current.editing
  return e and (e.at.column or e.input)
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
        local text = KEYS[name]
        if name == "form" then
          local at = state.layout and state.reply and form.stop_of(state.layout, state.focus)
          text = at and form_keys_text(state, at) or ""
        end
        if vim.api.nvim_buf_is_valid(state.bufs.keys) then
          vim.api.nvim_buf_set_lines(state.bufs.keys, 0, -1, false, { text })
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
      client = client, root = root, here = here, checklist = o.checklist,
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

-- How many generators the pane shows under its search line.
local function shown_count(state)
  return math.max(1, vim.api.nvim_win_get_height(state.wins.generators) - 1)
end

-- The index of the first generator shown, moved as little as it takes to keep the selected one in
-- view. The cursor stays on the search line while you type, so the window itself cannot scroll to
-- the selection: the list scrolls instead. Example: 30 matches, 10 shown, the 21st selected and the
-- first shown at 1 → the first shown becomes 12, and 12–21 are drawn.
local function first_shown(state)
  local count = shown_count(state)
  local first = math.min(state.first or 1, state.selected)
  first = math.max(first, state.selected - count + 1)
  return math.max(1, math.min(first, #state.matches - count + 1))
end

-- The list's lines under the search line: the generators from STATE.first that fit, `▸` on the
-- selected one.
local function list_lines(state)
  local lines = {}
  local id_width = 0
  for _, generator in ipairs(state.matches) do id_width = math.max(id_width, #generator.id) end
  local last = math.min(#state.matches, state.first + shown_count(state) - 1)
  for i = state.first, last do
    local generator = state.matches[i]
    local id = generator.id .. string.rep(" ", id_width + 2 - #generator.id)
    table.insert(lines, (i == state.selected and "▸ " or "  ") .. id .. " " .. (generator.summary or ""))
  end
  return lines
end

-- Draw the generators matching the search line under it (the search line is left as typed).
draw_list = function(state)
  state.matches = matching(state.generators, state.query)
  state.selected = math.max(1, math.min(state.selected, #state.matches))
  state.first = first_shown(state)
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
  if vim.fn.mode():sub(1, 1) ~= "i" and row > 1 then return state.matches[state.first + row - 2] end
  return state.matches[state.selected]
end

-- Enter on a sequence: close the window, open that sequence's checklist (spellbook_steps.lua).
local function open_checklist(state, sequence)
  local client = state.client
  M.close()
  require("sorcerer.spellbook_steps").open(client, { sequence = sequence.id })
end

list_keys = function(state)
  local buf = state.bufs.generators
  local function map(modes, lhs, fn) vim.keymap.set(modes, lhs, fn, { buffer = buf, nowait = true }) end
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = state.group, buffer = buf, callback = function() searched(state) end,
  })
  map({ "n", "i" }, "<CR>", function()
    local generator = chosen(state)
    if generator and generator.kind == "sequence" then return open_checklist(state, generator) end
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
local draw_form, draw_focus, draw_help, changed, finish_input, finish_cell, finish_name, typing_keys, show_keys

-- Pick GENERATOR: a fresh form with GIVEN as your inputs, the cursor in it, and the form and the
-- plan asked at once.
pick = function(state, generator, given)
  vim.cmd("stopinsert")
  state.generator = generator
  state.form = form.new(given)
  state.reply, state.plan, state.stop, state.focus, state.editing = nil, nil, nil, nil, nil
  state.typed_since_reply = {}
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

-- The stop the form's cursor is on (spellbook_form.layout), or nil before the form came. The
-- focus names it, unless the cursor was moved since and the move was not yet seen.
local function current_stop(state)
  if not state.layout or not state.reply then return nil end
  local at = form.stop_of(state.layout, state.focus)
  local row, col = unpack(vim.api.nvim_win_get_cursor(state.wins.form))
  if at and at.row == row and at.from == col then return at end
  at = form.stop_at(state.layout, row, col)
  state.focus = form.focus_of(at)
  return at
end

-- What the stop AT is, to choose what a key does there: `text`, `menu`, `suggested` (a text cell
-- with values to pick from, such as Points to), `checkbox`, `add`, `name` (a table's or a column's
-- name in a tables input), `judgement`, `none` (a tables input that stopped), with its input and
-- (on a row) its column.
local function kind_of(state, at)
  local input = form.input(state.reply, at.input)
  if at.what == "add" then return "add", input end
  if at.what == "pick" then return "pick", input end
  if at.what == "table" or at.what == "column" then return "name", input end
  if at.what == "judgement" then return "judgement", input end
  if at.what == "input" and input.control == "tables" then return "none", input end
  if at.what == "input" then return input.control == "menu" and "menu" or "text", input end
  local column = form.column(input, at.column)
  if column.kind == "flag" then return "checkbox", input, column end
  if column.part.control == "menu" then return "menu", input, column end
  return #form.suggestions(column.part) > 0 and "suggested" or "text", input, column
end

-- Set BUF's lines from FIRST (0-based) on to LINES, keeping it read-only for you.
local function put_lines(buf, first, lines)
  local was = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, first, -1, false, lines)
  vim.bo[buf].modifiable = was
end

-- Draw the form's marks: the grey text after a line, the problem mark on a row's first cell.
local function draw_marks(buf, layout, skip_row)
  for _, mark in ipairs(layout.marks) do
    if mark.row ~= skip_row then
      if mark.line_group then
        vim.api.nvim_buf_set_extmark(buf, ns, mark.row, 0, { line_hl_group = mark.line_group })
      elseif mark.chunks then
        vim.api.nvim_buf_set_extmark(buf, ns, mark.row, 0, { virt_text = mark.chunks, virt_text_pos = "eol" })
      else
        vim.api.nvim_buf_set_extmark(buf, ns, mark.row, mark.from, { end_col = mark.to, hl_group = mark.group })
      end
    end
  end
end

-- Draw the form from the latest reply and your edits, the cursor on the field it was on, then
-- the line under it. While you type in place, that line is left as you have it.
draw_form = function(state)
  local buf = state.bufs.form
  if not vim.api.nvim_buf_is_valid(buf) then return end
  if not state.reply then return put_lines(buf, 0, { "asking spellbook for the form…" }) end
  local layout = form.layout(state.form, state.reply, vim.api.nvim_win_get_width(state.wins.form) - 1)
  local editing = state.editing
  if editing then
    if #layout.lines ~= #state.layout.lines then return end -- drawn when you finish typing
    layout.lines[editing.row] = vim.api.nvim_buf_get_lines(buf, editing.row - 1, editing.row, false)[1]
  end
  state.layout = layout
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if editing then
    vim.api.nvim_buf_set_lines(buf, 0, editing.row - 1, false, vim.list_slice(layout.lines, 1, editing.row - 1))
    vim.api.nvim_buf_set_lines(buf, editing.row, #layout.lines, false, vim.list_slice(layout.lines, editing.row + 1))
    draw_marks(buf, layout, editing.row - 1)
    return draw_help(state, editing.at)
  end
  put_lines(buf, 0, layout.lines)
  draw_marks(buf, layout)
  draw_focus(state, form.stop_of(layout, state.focus))
end

-- the highlights of the focused field, apart from the form's own marks
local focus_ns = vim.api.nvim_create_namespace("sorcerer_spellbook_window_focus")
vim.api.nvim_set_hl(0, "SorcererFormFocus", { link = "Visual", default = true })
vim.api.nvim_set_hl(0, "SorcererFormFocusLine", { link = "CursorLine", default = true })

-- Put the form's cursor on the stop AT (the start of its value or cell) and mark it, then show
-- its help or problem under the form and its keys on the key line.
draw_focus = function(state, at)
  local buf, win = state.bufs.form, state.wins.form
  if not at or not vim.api.nvim_win_is_valid(win) then return end
  state.focus = form.focus_of(at)
  local cursor = vim.api.nvim_win_get_cursor(win)
  if cursor[1] ~= at.row or cursor[2] ~= at.from then vim.api.nvim_win_set_cursor(win, { at.row, at.from }) end
  vim.api.nvim_buf_clear_namespace(buf, focus_ns, 0, -1)
  if at.what == "input" then
    vim.api.nvim_buf_set_extmark(buf, focus_ns, at.row - 1, 0, { line_hl_group = "SorcererFormFocusLine" })
  else
    vim.api.nvim_buf_set_extmark(buf, focus_ns, at.row - 1, at.from, { end_col = at.to, hl_group = "SorcererFormFocus", priority = 200 })
  end
  draw_help(state, at)
  if vim.api.nvim_get_current_win() == win then show_keys(state, form_keys_text(state, at)) end
end

-- The help of the stop AT under the form after an empty line, or `Problem: <sentence>`. The lines
-- are written only when they differ: while you type, a write would count as a key's change
-- (TextChangedI) and ask the form again.
draw_help = function(state, at)
  local buf, first = state.bufs.form, #state.layout.lines
  local width = vim.api.nvim_win_get_width(state.wins.form) - 1
  local help, is_problem = form.help_lines(state.form, state.reply, at, width, state.typed_since_reply)
  local lines = vim.list_extend({ "" }, help)
  if not vim.deep_equal(vim.api.nvim_buf_get_lines(buf, first, -1, false), lines) then put_lines(buf, first, lines) end
  vim.api.nvim_buf_clear_namespace(buf, help_ns, 0, -1)
  for i = 1, #help do
    vim.api.nvim_buf_set_extmark(buf, help_ns, first + i, 0, { line_hl_group = is_problem and "DiagnosticWarn" or "Comment" })
  end
end

-- Move the form's cursor to the stop AT; nothing when there is none.
local function move_to(state, at)
  if at then draw_focus(state, at) end
end

-- After an edit of yours: the form drawn at once, the form and plan asked again.
local function edited(state)
  draw_form(state)
  changed(state)
end

-- ---- typing a value in place ----
--
-- A plain input's value is typed after its label; a row's text cell is typed in its column, the
-- cells after it on that row moving right as it grows and the other rows holding still. While
-- you type, the line is `prefix .. text (padded to the column) .. rest`.

-- The text typed on the line being edited, or nil when the line lost its prefix or rest (a
-- `<C-u>` past the start of the value).
local function typed(state)
  local e = state.editing
  local line = vim.api.nvim_buf_get_lines(state.bufs.form, e.row - 1, e.row, false)[1] or ""
  if line:sub(1, #e.prefix) ~= e.prefix or line:sub(#line - #e.rest + 1) ~= e.rest or #line < #e.prefix + #e.rest then
    return nil
  end
  return vim.trim(line:sub(#e.prefix + 1, #line - #e.rest))
end

-- Draw the line being edited again: the text padded to its column, the cursor kept on the text.
local function redraw_typed_line(state, text)
  local e = state.editing
  local buf, win = state.bufs.form, state.wins.form
  local line = e.prefix .. form.pad(text, e.width) .. e.rest
  if vim.api.nvim_buf_get_lines(buf, e.row - 1, e.row, false)[1] ~= line then
    local col = vim.api.nvim_win_get_cursor(win)[2]
    vim.api.nvim_buf_set_lines(buf, e.row - 1, e.row, false, { line })
    vim.api.nvim_win_set_cursor(win, { e.row, math.min(math.max(col, #e.prefix), #e.prefix + #text) })
  end
end

-- Keep a plain input's typed value as you type it, so a default that reads it follows at once.
-- Typing back the text it had before you started is no edit: an input that was following its
-- default keeps following it. Until the form's reply to it comes, the input's problem is of the
-- value before ("Root is missing" for a Root you are typing), so the line under the form shows
-- its help instead.
local function keep_typed(state, e, text)
  if e.what ~= "input" then return end
  if text == e.before and not e.was_given then
    state.form.given[e.input] = nil
  else
    form.set(state.form, e.input, text)
  end
  if text ~= (form.input(state.reply, e.input) or {}).value then state.typed_since_reply[e.input] = true end
  changed(state)
  if state.editing then draw_help(state, e.at) end
end

-- After each key you type: the line tidied (its column padding, a lost prefix put back) and a
-- plain input's value kept.
local function on_typed(state)
  if not state.editing then return end
  local text = typed(state) or state.editing.last
  state.editing.last = text
  redraw_typed_line(state, text)
  keep_typed(state, state.editing, text)
end

-- Start typing at the stop AT: after its value (HOW `i`), over it (`c`), or over it with FIRST,
-- FIRST as its first character (unused by the keys now). FRESH marks the Name of a row just added.
local function start_typing(state, at, how, first, fresh)
  local buf, win = state.bufs.form, state.wins.form
  -- a picker that answers late may have left another window current
  focus(state, "form")
  local line = vim.api.nvim_buf_get_lines(buf, at.row - 1, at.row, false)[1]
  local input = form.input(state.reply, at.input)
  local e = { row = at.row, at = form.focus_of(at), what = at.what, input = input.name, fresh = fresh }
  if at.what == "table" or at.what == "column" then
    e.what, e.address, e.before = "name", at.address, at.name
    e.prefix, e.rest, e.width = line:sub(1, at.from), line:sub(at.to + 1), at.to - at.from
  elseif at.what == "input" then
    e.prefix, e.rest, e.width = line:sub(1, at.value_col), "", 0
    e.before, e.was_given = state.form.given[input.name] or input.value or "", state.form.given[input.name] ~= nil
  else
    e.prefix, e.rest, e.width = line:sub(1, at.from), line:sub(at.to + 1), at.to - at.from
    e.before = form.items(state.form, input)[at.item].parts[at.column] or ""
  end
  local text = first or (how == "c" and "" or e.before)
  e.last = text
  state.editing = e
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_clear_namespace(buf, ns, at.row - 1, at.row)
  vim.api.nvim_buf_clear_namespace(buf, focus_ns, 0, -1)
  local typed_line = e.prefix .. form.pad(text, e.width) .. e.rest
  vim.api.nvim_buf_set_lines(buf, at.row - 1, at.row, false, { typed_line })
  vim.api.nvim_win_set_cursor(win, { at.row, #e.prefix + #text })
  show_keys(state, KEYS.typing)
  if text ~= e.before then keep_typed(state, state.editing, text) end
  if #e.prefix + #text >= #typed_line then vim.cmd("startinsert!") else vim.cmd("startinsert") end
end

-- defined below
local open_at, arrive, leave_table

-- You left insert mode: keep what was typed, draw the form again, and go where the key that
-- ended it says (`next` for Enter, `tab` for Tab, nil for Esc: stay). The move waits for Neovim
-- to finish leaving insert mode, which moves the cursor itself.
local function done_typing(state)
  local e = state.editing
  if not e then return end
  local text = typed(state) or e.last
  local how = e.then_go
  state.editing = nil
  vim.bo[state.bufs.form].modifiable = false
  vim.schedule(function()
    if state.closed then return end
    if e.what == "input" then return finish_input(state, e, text, how) end
    if e.what == "name" then return finish_name(state, e, text, how) end
    finish_cell(state, e, text, how)
  end)
end

-- Keep TEXT as the plain input E was typing, then move on (HOW `next` or `tab`) or stay.
finish_input = function(state, e, text, how)
  keep_typed(state, e, text)
  draw_form(state)
  local at = form.stop_of(state.layout, e.at)
  if how then arrive(state, form.step(state.layout, at, 1)) end
end

-- Keep TEXT as the cell E was typing. An empty Name on a row just added removes the row and
-- leaves the table (Esc: goes to its add line). Then Enter goes to the next cell of the row that
-- still wants a value (else the add line), Tab to the next cell, Esc stays.
finish_cell = function(state, e, text, how)
  local input = form.input(state.reply, e.input)
  if e.fresh and text == "" then
    form.remove_row(state.form, input, e.at.item)
    edited(state)
    if how then return leave_table(state, input.name) end
    return move_to(state, form.stop_of(state.layout, { input = input.name, what = "add" }))
  end
  if text ~= e.before then form.set_part(state.form, input, e.at.item, e.at.column, text) end
  edited(state)
  local at = form.stop_of(state.layout, e.at)
  if how == "next" then return arrive(state, form.next_needed(state.layout, state.form, input, at)) end
  if how == "tab" then return arrive(state, form.step(state.layout, at, 1)) end
  move_to(state, at)
end

-- Keep TEXT as the name E was typing, of a table or a column: no pair when it is empty or as it
-- was, none either when it is the name the rules proposed (a rename back). Then Enter and Tab go
-- to the next stop, Esc stays.
finish_name = function(state, e, text, how)
  local input = form.input(state.reply, e.input)
  if text ~= "" and text ~= e.before then form.rename(state.form, input, e.address, text) end
  edited(state)
  local at = form.stop_of(state.layout, e.at)
  if how then return arrive(state, form.step(state.layout, at, 1)) end
  move_to(state, at)
end

-- Go to the first stop after the table of the input NAME (the first stop when it is the last).
leave_table = function(state, name)
  local past = false
  for _, s in ipairs(state.layout.stops) do
    if s.input == name then past = true elseif past then return move_to(state, s) end
  end
  move_to(state, state.layout.stops[1])
end

-- Arrive at the stop AT by finishing the field before it: a menu opens; a cell that still wants
-- a value opens its suggestions (Points to after picking `reference`); anything else, a text
-- cell included, just has the cursor in normal mode.
arrive = function(state, at)
  if not at then return end
  move_to(state, at)
  local kind, input, column = kind_of(state, at)
  if kind == "menu" then return open_at(state, at) end
  if not (column and form.needs_value(column, form.items(state.form, input)[at.item])) then return end
  if kind == "suggested" then return open_at(state, at) end
end

-- While typing, the cursor stays on the text: off its line ends the typing, into the prefix or
-- the padding is put back on the text.
local function keep_cursor_on_text(state)
  local e = state.editing
  if not e then return end
  local row, col = unpack(vim.api.nvim_win_get_cursor(state.wins.form))
  if row ~= e.row then return vim.cmd("stopinsert") end
  -- Neovim moves the cursor (CursorMovedI) before it reports the key's text (TextChangedI), so
  -- `e.last` is one key behind here: the end of the text is read from the line itself.
  local last = #e.prefix + #(typed(state) or e.last or "")
  if col < #e.prefix or col > last then
    vim.api.nvim_win_set_cursor(state.wins.form, { row, math.min(math.max(col, #e.prefix), last) })
  end
end

-- ---- what a key does on the focused field ----

-- Open the picker at the stop AT (`vim.ui.select`, the choices' labels shown): a menu's choices,
-- or a suggested cell's values and `other…`. After a choice, move on: from a plain input to the
-- next field, from a row's cell to the next cell that still wants a value, else the add line. A
-- cancel stays; an answer after the window closed is dropped.
open_at = function(state, at)
  local kind, input, column = kind_of(state, at)
  if kind ~= "menu" and kind ~= "suggested" then return end
  local function chosen(next_stop)
    return function()
      if state.closed then return end
      edited(state)
      arrive(state, next_stop(form.stop_of(state.layout, at)))
    end
  end
  if at.what == "input" then
    return form.choose(state.form, input, chosen(function(s) return form.step(state.layout, s, 1) end))
  end
  local choose = kind == "menu" and form.choose_part or form.choose_suggested
  choose(state.form, input, at.item, column.part, chosen(function(s)
    return form.next_needed(state.layout, state.form, input, s)
  end))
end

-- Add a row to the list INPUT and start typing its Name.
local function add_row(state, input)
  local index = form.add_row(state.form, input)
  state.focus = { input = input.name, what = "item", item = index, column = (form.columns(input)[1] or {}).name }
  draw_form(state)
  start_typing(state, current_stop(state), "c", nil, true)
end

-- Open the menu of the judgement at the stop AT of the tables INPUT; its pick is sent as a pair.
local function pick_judgement(state, at, input)
  form.choose_judgement(state.form, input, at.address, function()
    if state.closed then return end
    edited(state)
    move_to(state, form.stop_of(state.layout, at))
  end)
end

-- Tick or untick the item of the picks INPUT at the stop AT.
local function toggle_pick(state, at, input)
  if form.toggle_pick(state.form, input, at.item) then edited(state) end
end

-- Enter, Space or `i` on the focused field (KEY says which): type a text value or cell, open a
-- menu, toggle a checkbox (Space, Enter), add a row on the add line.
local function act(state, key)
  local at = current_stop(state)
  if not at then return end
  local kind, input, column = kind_of(state, at)
  if kind == "add" then return add_row(state, input) end
  if kind == "none" then return end
  if kind == "pick" then return key ~= "i" and toggle_pick(state, at, input) end
  if kind == "judgement" then return pick_judgement(state, at, input) end
  if kind == "menu" or kind == "suggested" then return open_at(state, at) end
  if kind == "checkbox" then
    if key == "i" then return end
    form.toggle_flag(state.form, input, at.item, column.name)
    return edited(state)
  end
  if key ~= "<Space>" then start_typing(state, at, "i") end
end

-- `u`: on a renamed table or column of a tables input, put the proposed name back.
local function undo_rename(state)
  local at = current_stop(state)
  if not at or (at.what ~= "table" and at.what ~= "column") then return end
  local input = form.input(state.reply, at.input)
  if form.undo_rename(state.form, input, at.address) then edited(state) end
end

-- `c`, `cc` or `S`: clear a text field or cell and start typing; on a menu or suggested cell, open it.
local function clear_key(state)
  local at = current_stop(state)
  if not at then return end
  local kind = kind_of(state, at)
  if kind == "text" or kind == "name" then return start_typing(state, at, "c") end
  if kind == "menu" or kind == "suggested" then open_at(state, at) end
end

-- `a`: in a table, add a row; on a plain text input, type after its value. `A`: type after the
-- value of a text field or cell.
local function a_key(state)
  local at = current_stop(state)
  if not at then return end
  local kind, input = kind_of(state, at)
  if at.what == "item" or at.what == "add" then return add_row(state, input) end
  if kind == "text" then start_typing(state, at, "i") end
end

local function append_key(state)
  local at = current_stop(state)
  local kind = at and kind_of(state, at)
  if kind == "text" or kind == "name" then start_typing(state, at, "i") end
end

-- `dd`: remove the row under the cursor, the cursor staying on that line's place: the row that
-- moved up into it, else (the last row gone) the add line.
local function remove_row(state)
  local at = current_stop(state)
  if not at or at.what ~= "item" then return end
  local input = form.input(state.reply, at.input)
  form.remove_row(state.form, input, at.item)
  if at.item > #form.items(state.form, input) then state.focus = { input = at.input, what = "add" } end
  edited(state)
end

-- Tab and S-Tab (BY 1, -1): the next field or cell; past the last, the first; before the first,
-- the generators pane.
local function tab(state, by)
  local at = current_stop(state)
  if not at then return end
  local target = form.step(state.layout, at, by)
  if target then return move_to(state, target) end
  if by < 0 then return focus(state, "generators") end
  move_to(state, state.layout.stops[1])
end

-- the printable keys that keep their meaning; every other printable key does nothing
local KEPT = { x = true, h = true, j = true, k = true, l = true, i = true, c = true, a = true, A = true, S = true, d = true, q = true, u = true, [":"] = true }

-- defined below
local when_shown, apply, full_review

form_keys = function(state)
  local buf = state.bufs.form
  local function map(modes, lhs, fn, o) vim.keymap.set(modes, lhs, fn, vim.tbl_extend("force", { buffer = buf, nowait = true }, o or {})) end
  local function on_stop(fn) return function() local at = current_stop(state); if at then move_to(state, fn(state.layout, at)) end end end
  vim.bo[buf].modifiable = false
  for byte = 33, 126 do
    local key = string.char(byte)
    if not KEPT[key] then map("n", key, "<Nop>") end
  end
  -- not nowait, so `cc` can follow `c`
  map("n", "c", function() clear_key(state) end, { nowait = false })
  map("n", "cc", function() clear_key(state) end, { nowait = false })
  map("n", "S", function() clear_key(state) end)
  map("n", "A", function() append_key(state) end)
  map("n", "i", function() act(state, "i") end)
  map("n", "<CR>", function() act(state, "<CR>") end)
  map("n", "<Space>", function() act(state, "<Space>") end)
  map("n", "x", function()
    local at = current_stop(state)
    if at and at.what == "pick" then act(state, "<Space>") end
  end)
  map("n", "a", function() a_key(state) end)
  map("n", "dd", function() remove_row(state) end)
  map("n", "u", function() undo_rename(state) end)
  map("n", "<Tab>", function() tab(state, 1) end)
  map("n", "<S-Tab>", function() tab(state, -1) end)
  for _, lhs in ipairs({ "j", "<Down>" }) do map("n", lhs, on_stop(function(l, at) return form.step_line(l, at, 1) end)) end
  for _, lhs in ipairs({ "k", "<Up>" }) do map("n", lhs, on_stop(function(l, at) return form.step_line(l, at, -1) end)) end
  for _, lhs in ipairs({ "l", "<Right>" }) do map("n", lhs, on_stop(function(l, at) return form.step_cell(l, at, 1) end)) end
  for _, lhs in ipairs({ "h", "<Left>" }) do map("n", lhs, on_stop(function(l, at) return form.step_cell(l, at, -1) end)) end
  map("n", "<C-s>", function() when_shown(state, apply) end)
  map("n", "<C-o>", function() when_shown(state, full_review) end)
  map("n", "<Esc>", M.close)
  map("n", "q", M.close)
  typing_keys(state, map)
  vim.api.nvim_create_autocmd("TextChangedI", {
    group = state.group, buffer = buf, callback = function() on_typed(state) end,
  })
  vim.api.nvim_create_autocmd("InsertLeave", {
    group = state.group, buffer = buf, callback = function() done_typing(state) end,
  })
  -- A mouse click into another pane keeps Insert mode, so no InsertLeave comes: leaving the form
  -- ends the typing too, keeping the text.
  vim.api.nvim_create_autocmd("BufLeave", {
    group = state.group, buffer = buf, callback = function() done_typing(state) end,
  })
  vim.api.nvim_create_autocmd("CursorMovedI", {
    group = state.group, buffer = buf, callback = function() keep_cursor_on_text(state) end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = state.group, buffer = buf,
    callback = function()
      if state.editing or not state.layout or not state.reply then return end
      local row, col = unpack(vim.api.nvim_win_get_cursor(state.wins.form))
      draw_focus(state, form.stop_at(state.layout, row, col))
    end,
  })
end

-- The insert-mode keys while typing a value: Enter and Tab finish and move on, Backspace and
-- Delete stay inside the value.
typing_keys = function(state, map)
  local function finish(how)
    return function()
      if state.editing then state.editing.then_go = how end
      vim.cmd("stopinsert")
    end
  end
  map("i", "<CR>", finish("next"))
  map("i", "<Tab>", finish("tab"))
  local function inside(lhs, allowed)
    map("i", lhs, function()
      local e = state.editing
      if not e then return lhs end
      local col = vim.api.nvim_win_get_cursor(state.wins.form)[2]
      return allowed(col, e) and lhs or ""
    end, { expr = true, replace_keycodes = true })
  end
  inside("<BS>", function(col, e) return col > #e.prefix end)
  inside("<C-w>", function(col, e) return col > #e.prefix end)
  inside("<C-u>", function(col, e) return col > #e.prefix end)
  inside("<Del>", function(col, e) return col < #e.prefix + #(typed(state) or e.last) end)
  -- a cell's text goes between `:` and `,` in the comma text, and `?` ends an item there
  for _, key in ipairs({ ",", ":", "?" }) do inside(key, function(_, e) return e.what == "input" or (e.what == "name" and key ~= ",") end) end
  -- and a name in a tables input is joined with `address=` and `,`
  inside("=", function(_, e) return e.what ~= "name" end)
end

-- ---- the key line ----

-- the keys the window lists, by what has the cursor; the form's are put together per field
local MOVE_IN_TABLE = "Tab/h/l next cell · j/k row · a add a row · dd remove"
local FORM_KEYS = {
  text = "i/Enter edit · c clear · Tab/j/k move",
  menu = "Enter/Space choose · Tab/j/k move",
  text_cell = "i/Enter edit · c clear · " .. MOVE_IN_TABLE,
  menu_cell = "Enter/Space choose · " .. MOVE_IN_TABLE,
  suggested_cell = "Enter/Space/i pick · " .. MOVE_IN_TABLE,
  pick = "Space/x/Enter tick or untick · Tab/j/k move",
  checkbox = "Space toggle · " .. MOVE_IN_TABLE,
  name = "i/Enter/c edit name · u put back the proposed name · Tab/j/k move",
  judgement = "Enter/Space choose · Tab/j/k move",
  none = "Tab/j/k move",
  add = "Enter/a add a row · Tab/j/k move",
}
local FORM_TAIL = " · C-s apply · C-o full review · Esc close "

-- The key line for the stop AT: only the keys that work there.
form_keys_text = function(state, at)
  local kind = kind_of(state, at)
  local name = (at.what == "item" and kind ~= "checkbox") and (kind .. "_cell") or kind
  return " " .. FORM_KEYS[name] .. FORM_TAIL
end

-- Put TEXT on the key line.
show_keys = function(state, text)
  if vim.api.nvim_buf_is_valid(state.bufs.keys) then
    vim.api.nvim_buf_set_lines(state.bufs.keys, 0, -1, false, { text })
  end
end

-- ---- the preview pane: the plan, made again after each change ----

-- defined below
local refresh

-- Something changed: ask the form and the plan again after the debounce, or NOW. A reply to an
-- earlier change is thrown away, so the preview is always of the latest form. An Enter still
-- waiting for a preview is dropped: it was pressed for a form you have since changed, and the
-- plan of the new one is yours to see first.
changed = function(state, now)
  if state.closed then return end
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
    state.reply, state.typed_since_reply = reply, {}
    form.note_proposed(state.form, reply)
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
  spellbook.apply_generation(state.client, state.plan, function() recent.remember(state.root, state.generator.id) end, state.checklist)
end

-- C-o: the plan in the full review float (every new file's text, every hunk), on top of the
-- window. <CR> there applies and closes both; `q` goes back to where the review was opened from.
full_review = function(state)
  if state.stop then return say(state.stop, vim.log.levels.WARN) end
  if not state.plan then return end
  local plan, opened_from = state.plan, vim.api.nvim_get_current_win()
  require("sorcerer.spellbook_plan").show(plan, function()
    M.close()
    spellbook.apply_generation(state.client, plan, function() recent.remember(state.root, state.generator.id) end, state.checklist)
  end, nil, function()
    if not state.closed and vim.api.nvim_win_is_valid(opened_from) then vim.api.nvim_set_current_win(opened_from) end
  end)
end

preview_keys = function(state)
  local buf = state.bufs.preview
  local function map(lhs, fn) vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true }) end
  map("<CR>", function() when_shown(state, apply) end)
  map("<C-s>", function() when_shown(state, apply) end)
  map("<C-o>", function() when_shown(state, full_review) end)
  map("<Tab>", function() focus(state, "generators") end)
  map("<Esc>", M.close)
  map("q", M.close)
end

return M
