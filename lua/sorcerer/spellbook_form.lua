-- A generator's form as the server describes it (`spellbook.form`), drawn as lines and edited.
-- The control of each input comes from the reply (`text`, `menu`, `rows`), never from here.
-- Nothing here talks to a server or owns a window: spellbook_window.lua sends what this keeps and
-- puts the lines in its buffer.
--
-- A form being filled is `{ given, rows, unread, proposed }`:
-- - `given`: the inputs you edited, name → text. Only these are sent to `spellbook.form` as
--   given, so an input you have not touched keeps following its default (a plural that follows
--   the model) and one you typed over keeps your text.
-- - `rows`: a list input's rows once you edited them here, `{ { parts = { name = "title", kind =
--   "text" }, flags = { unique = true, optional = false } }, … }`, which are joined into that
--   input's text.
-- - `unread`: a list input's items the server did not read into rows, as typed, kept after the
--   rows' text so a row edit does not drop them.
-- - `proposed`: a tables input's names as the rules proposed them, address → name, kept from the
--   replies so that typing a proposed name back is no rename.
--
-- A list input is a table. Its columns are the reply's `parts`, then its `flags` (`optional`
-- last): `Name  Kind  Points to  Unique  Optional`. A cell whose `applies_when` does not match its
-- row (Points to on a text field) is blank and skipped. The places the cursor can be are the
-- form's stops, in the order Tab walks them: each plain input's value, each shown cell of each
-- row, the table's `+ add a field` line, each box of a picks input that is not made yet.
local M = {}

function M.new(given)
  return { given = vim.deepcopy(given or {}), rows = {}, unread = {}, proposed = {} }
end

-- The inputs of REPLY to plan with: every value that is not empty, the ones the server filled
-- itself too (a feature preselected from the current file, a default that reads another input),
-- which the plan would not otherwise know; and every input FORM holds as edited to empty, so the
-- plan does not fill its default again.
-- Example: feature `billing` (preselected), model `task`, plural `tasks` (its default), an
-- optional notes you set to (none) → `{ feature = "billing", model = "task", plural = "tasks",
-- notes = "" }`.
function M.plan_inputs(reply, form)
  local inputs = {}
  for _, input in ipairs(reply.inputs or {}) do
    if (input.value or "") ~= "" then
      inputs[input.name] = input.value
    elseif form and form.given[input.name] == "" then
      inputs[input.name] = ""
    end
  end
  return inputs
end

-- The first input's problem in REPLY, the sentence the plan would stop with, or nil. A root that
-- was not read counts, by its reason.
function M.problem(reply)
  for _, input in ipairs(reply.inputs or {}) do
    if M.present(input.problem) then return input.problem end
    if M.present(input.not_read) then return input.not_read end
  end
end

function M.input(reply, name)
  for _, input in ipairs(reply.inputs or {}) do
    if input.name == name then return input end
  end
end

-- True when the reply's VALUE is there: not nil and not JSON null.
function M.present(value)
  return value ~= nil and value ~= vim.NIL
end

-- What INPUT shows: the text you gave it, else the server's value (given or default).
local function value_of(form, input)
  return form.given[input.name] or input.value or ""
end

-- What INPUT shows as its value: for a menu whose choice has a label, that label (a root `Workout`
-- is drawn `workouts · Workout`); the value itself otherwise. The value is what is sent.
local function shown_value(form, input)
  local value = value_of(form, input)
  for _, choice in ipairs(input.control == "menu" and input.choices or {}) do
    if type(choice) == "table" and choice.value == value and M.present(choice.label) then return choice.label end
  end
  return value
end

-- Set the input NAME to TEXT, as you edited it. An input edited to empty is sent as empty: an
-- optional one stays empty over its default or its only choice, a required one is missing.
function M.set(form, name, text)
  form.given[name] = vim.trim(text or "")
end

-- ---- a list input's table ----

-- The flags of the list INPUT. A 0.9 server sends `flag = "optional"` in their place.
local function flags_of(input)
  if input.flags then return input.flags end
  if input.flag == "optional" then return { { name = "optional", label = "Optional" } } end
  return {}
end

-- The columns of the list INPUT: its parts, then its flags, each `{ name, label, help, kind =
-- "part" | "flag", part | flag }` (the reply's own description).
-- Example: `{ Name, Kind, Points to, Unique, Optional }`.
function M.columns(input)
  local columns = {}
  for _, part in ipairs(input.parts or {}) do
    table.insert(columns, { name = part.name, label = part.label or part.name, help = part.help, kind = "part", part = part })
  end
  for _, flag in ipairs(flags_of(input)) do
    table.insert(columns, { name = flag.name, label = flag.label or flag.name, help = flag.help, kind = "flag", flag = flag })
  end
  return columns
end

-- True when the part or flag described by WHAT is for ROW: it has no `applies_when`, or each part
-- it names holds one of the listed values.
-- Example: Points to (`{ kind = { "ref" } }`) is for `project ref` and not for `title text`.
local function applies(what, row)
  if not M.present(what.applies_when) then return true end
  for part, wanted in pairs(what.applies_when) do
    local values = type(wanted) == "table" and wanted or { wanted }
    if not vim.tbl_contains(values, row.parts[part] or "") then return false end
  end
  return true
end

-- True when COLUMN is drawn on ROW: it applies, or it holds a value that should be cleared.
local function shown(column, row)
  if applies(column.part or column.flag, row) then return true end
  if column.kind == "part" then return (row.parts[column.name] or "") ~= "" end
  return row.flags[column.name] == true
end

-- defined below, in reading order
local menu_word

-- The text of COLUMN on ROW as drawn: a part's value (a menu's as its label's word), a flag's
-- `[x]` or `[ ]`, nothing when the column is not for this row.
local function cell_text(column, row)
  if not shown(column, row) then return "" end
  if column.kind == "part" then return menu_word(column.part, row.parts[column.name] or "") end
  return row.flags[column.name] and "[x]" or "[ ]"
end

-- VALUE of the menu PART as the table shows it: its choice's label up to the `: `, else the
-- value itself (a value that is no choice, a choice with no label, a part with no menu).
-- Example: `ref`, labelled `reference: points to a row in another table` → `reference`.
menu_word = function(part, value)
  for _, choice in ipairs(part.choices or {}) do
    if type(choice) == "table" and choice.value == value and M.present(choice.label) then
      return (choice.label:match("^(.-): ") or choice.label)
    end
  end
  return value
end

-- True when COLUMN on ROW still wants a value: a required part that applies and is empty.
function M.needs_value(column, row)
  return column.kind == "part" and column.part.required == true and applies(column.part, row)
    and (row.parts[column.name] or "") == ""
end

-- The rows of the list INPUT: yours once you edited them, else the items the server read from
-- its value.
function M.items(form, input)
  if form.rows[input.name] then return form.rows[input.name] end
  return vim.tbl_map(function(item)
    return { parts = vim.deepcopy(item.parts or {}), flags = vim.deepcopy(item.flags or { optional = item.optional == true }) }
  end, input.items or {})
end

-- defined below, in reading order
local flag_text

-- The comma text of ROWS of the list INPUT. Each row is its parts joined by `:` (trailing empty
-- ones left out), then `:<word>` for each word flag it has, then `?` when it is optional; a row
-- with no part typed is left out.
-- Example: `title text [x]Unique`, `project ref projects`, `notes text [x]Optional` →
-- `title:text:unique,project:ref:projects,notes:text?`.
function M.joined(input, rows)
  local texts = {}
  for _, row in ipairs(rows) do
    local values = vim.tbl_map(function(part) return row.parts[part.name] or "" end, input.parts or {})
    while #values > 0 and values[#values] == "" do table.remove(values) end
    if #values > 0 then table.insert(texts, table.concat(values, ":") .. flag_text(input, row)) end
  end
  return table.concat(texts, ",")
end

-- How ROW's flags are written after its parts: `:unique` for a set word flag, `?` last for
-- optional (the one flag with no word).
flag_text = function(input, row)
  local words, optional = "", ""
  for _, flag in ipairs(flags_of(input)) do
    if row.flags[flag.name] then
      if M.present(flag.word) then words = words .. ":" .. flag.word else optional = "?" end
    end
  end
  return words .. optional
end

-- The items of the list INPUT's text the server did not read into rows: every item past the ones
-- it read, as typed. Items are separated by `,`.
-- Example: `title:text,name:te,notes:text` with one item read → `{ "name:te", "notes:text" }`.
local function unread_items(form, input)
  local text = vim.trim(form.given[input.name] or input.value or "")
  if text == "" then return {} end
  local typed = vim.tbl_map(vim.trim, vim.split(text, ",", { plain = true }))
  return vim.list_slice(typed, #(input.items or {}) + 1)
end

-- Keep ROWS as the list INPUT's rows; its text is their join, then the items the server had
-- not read when the rows were first edited.
function M.set_items(form, input, rows)
  if not form.rows[input.name] then form.unread[input.name] = unread_items(form, input) end
  form.rows[input.name] = rows
  local texts = vim.list_extend({ M.joined(input, rows) }, form.unread[input.name])
  M.set(form, input.name, table.concat(vim.tbl_filter(function(t) return t ~= "" end, texts), ","))
end

-- The problem of row INDEX of the list INPUT in the latest reply, or nil. Before you edit the
-- table its rows are the reply's items, one each, an empty item too (`a:text,,b:te`). Once you
-- edit it, the reply's items are the rows that have text, in order, so an empty row in between
-- is not counted.
function M.row_problem(form, input, index)
  local item_index = index
  if form.rows[input.name] then
    local rows = form.rows[input.name]
    if M.is_empty(rows[index]) then return nil end
    item_index = 0
    for i = 1, index do
      if not M.is_empty(rows[i]) then item_index = item_index + 1 end
    end
  end
  local item = (input.items or {})[item_index]
  return item and M.present(item.problem) and item.problem or nil
end

-- True when ROW has no part typed.
function M.is_empty(row)
  if not row then return true end
  for _, value in pairs(row.parts) do
    if value ~= "" then return false end
  end
  return true
end

-- ---- drawing ----

-- the widest a label is drawn; a longer one (an older pack's prompt, used as the label) is cut
local LABEL_WIDTH = 18

-- INPUT's label as drawn: at most 18 columns, a cut one ending in `…`.
-- Example: `The model, a singular noun in snake_case` → `The model, a sing…`.
local function label_of(input)
  local label = input.label or input.name
  if vim.fn.strdisplaywidth(label) <= LABEL_WIDTH then return label end
  return vim.fn.strcharpart(label, 0, LABEL_WIDTH - 1) .. "…"
end

local function pad(text, width)
  return text .. string.rep(" ", math.max(0, width - vim.fn.strdisplaywidth(text)))
end

M.pad = pad

-- the space between two columns of a table
local GAP = "  "

-- The grey text after a plain INPUT's line: its menu mark, `new · will be created`, `follows
-- model` for a default you have not typed over, `(empty)`.
local function decoration(form, input)
  local chunks = {}
  local function add(text, group) table.insert(chunks, { (#chunks == 0 and " " or "  ") .. text, group }) end
  if value_of(form, input) == "" then add("(empty)", "Comment") end
  if input.control == "menu" then add("▾", "Comment") end
  if input.new then add("new · will be created", "DiagnosticInfo") end
  if M.present(input.note) and input.note ~= "" and not form.given[input.name] then add(input.note, "Comment") end
  local uses = input.default_uses or {}
  if not form.given[input.name] and #uses > 0 then add("follows " .. table.concat(uses, ", "), "Comment") end
  return chunks
end

-- The width of each column of ROWS: the widest of its label and its cells. The width is fixed
-- while a cell is typed (the rows hold the text from before), so other rows do not shift.
local function column_widths(columns, rows)
  return vim.tbl_map(function(column)
    local width = vim.fn.strdisplaywidth(column.label)
    for _, row in ipairs(rows) do width = math.max(width, vim.fn.strdisplaywidth(cell_text(column, row))) end
    return width
  end, columns)
end

-- One ROW of a table: its cells in their columns, and where each shown cell lies on the line
-- (0-based byte columns, `to` past the column's width).
local function row_line(indent, columns, widths, row)
  local line, cells = indent, {}
  for i, column in ipairs(columns) do
    local text = pad(cell_text(column, row), widths[i])
    if shown(column, row) then table.insert(cells, { column = column, from = #line, to = #line + #text }) end
    line = line .. text .. GAP
  end
  return line, cells
end

-- defined below, in reading order
local draw_table, draw_tables, put, stop, draw_read, draw_picks

-- The lines of FORM over the server's REPLY, the tables of a tables input wrapped to WIDTH display
-- columns (no wrapping when WIDTH is nil). Returns `{ lines, marks, places, stops }`:
-- - `marks`: the grey text after a line, `{ row = 0-based, chunks }`, and the problem mark on a
--   row's first cell, `{ row, from, to, group }`;
-- - `places[row]` (1-based): what a line is, `{ input, what = "input" | "header" | "item" |
--   "add", item = index, cells }`;
-- - `stops`: where the cursor can be, in Tab order, `{ row, from, to, input, what, item, column,
--   value_col }` (`column` the column's name, `value_col` where a plain value starts).
-- Example:
--   Feature   projects ▾  new · will be created
--   Plural    tasks  follows model
--   Fields    Name     Kind  Points to  Unique  Optional
--             title    text             [x]     [ ]
--             project  ref   projects           [ ]
--             + add a field (a)
function M.layout(form, reply, width)
  local labels = 0
  for _, input in ipairs(reply.inputs or {}) do labels = math.max(labels, vim.fn.strdisplaywidth(label_of(input))) end
  local drawn = { lines = {}, marks = {}, places = {}, stops = {} }
  for _, input in ipairs(reply.inputs or {}) do
    local label = pad(label_of(input), labels + 2)
    if input.control == "rows" then
      draw_table(drawn, form, input, label)
    elseif input.control == "tables" then
      draw_tables(drawn, form, input, label, width or math.huge)
    elseif input.control == "picks" then
      draw_picks(drawn, form, input, label)
    else
      local line = label .. shown_value(form, input)
      put(drawn, line, { input = input.name, what = "input" }, decoration(form, input))
      stop(drawn, { from = #label, to = math.max(#line, #label + 1), input = input.name, what = "input", value_col = #label })
      draw_read(drawn, input, label)
    end
  end
  return drawn
end

-- Add LINE to DRAWN, with what it is (PLACE) and its grey text (CHUNKS).
put = function(drawn, line, place, chunks)
  table.insert(drawn.lines, line)
  drawn.places[#drawn.lines] = place
  if chunks and #chunks > 0 then table.insert(drawn.marks, { row = #drawn.lines - 1, chunks = chunks }) end
end

-- Under a root INPUT, what spellbook read of the chosen aggregate (the reply's `read.lines`), dimmed.
-- These lines are no stop: Tab and the arrows pass over them. A root that is not read shows nothing
-- here; its reason is the form's Problem line.
draw_read = function(drawn, input, label)
  local read = M.present(input.read) and input.read or nil
  for _, text in ipairs(read and read.lines or {}) do
    put(drawn, string.rep(" ", #label) .. text, { input = input.name, what = "read" })
    table.insert(drawn.marks, { row = #drawn.lines - 1, line_group = "Comment" })
  end
end

-- Add a stop on DRAWN's last line.
stop = function(drawn, where)
  where.row = #drawn.lines
  table.insert(drawn.stops, where)
end

-- Draw the list INPUT as a table after LABEL: the header of its columns, a line per row (its
-- first cell marked when the row has a problem), the add line.
draw_table = function(drawn, form, input, label)
  local rows = M.items(form, input)
  local columns = M.columns(input)
  local widths = column_widths(columns, rows)
  local header = label
  for i, column in ipairs(columns) do header = header .. pad(column.label, widths[i]) .. GAP end
  put(drawn, (header:gsub("%s+$", "")), { input = input.name, what = "header" })
  local indent = string.rep(" ", #label)
  for index, row in ipairs(rows) do
    local line, cells = row_line(indent, columns, widths, row)
    put(drawn, line, { input = input.name, what = "item", item = index, cells = cells })
    if M.row_problem(form, input, index) and cells[1] then
      table.insert(drawn.marks, { row = #drawn.lines - 1, from = cells[1].from, to = cells[1].to, group = "DiagnosticUnderlineWarn" })
    end
    for _, cell in ipairs(cells) do
      stop(drawn, { from = cell.from, to = cell.to, input = input.name, what = "item", item = index, column = cell.column.name })
    end
  end
  local add = indent .. "+ add a row (a)"
  put(drawn, add, { input = input.name, what = "add" })
  stop(drawn, { from = #indent, to = #add, input = input.name, what = "add" })
end

-- ---- a picks input ----
--
-- The reply's `items` are `{ name, label, state }`, `state` one of `new`, `left out` (unticked
-- because the record says so) and `made` (its file is there already). The value is the comma list
-- of the ticked names. A made item is drawn dimmed and is no stop; the others are stops, and a
-- toggle rewrites the value from the boxes as they now are.

-- a name with its case form and spaces taken away, as the server compares names
-- Example: `Log_Set` and `log set` are both `logset`.
local function same_name_key(name)
  return (name:lower():gsub("[%s_%-]", ""))
end

-- True when the item NAME is ticked in the picks INPUT's text. An input never edited is ticked as
-- the server's value says.
local function is_ticked(form, input, name)
  for _, ticked in ipairs(vim.split(value_of(form, input), ",", { plain = true })) do
    if same_name_key(vim.trim(ticked)) == same_name_key(name) then return true end
  end
  return false
end

-- The items of the picks INPUT, each `{ name, label, state, ticked }`.
function M.pick_items(form, input)
  return vim.tbl_map(function(item)
    return vim.tbl_extend("force", item, { ticked = item.state ~= "made" and is_ticked(form, input, item.name) })
  end, input.items or {})
end

-- Tick the item INDEX of the picks INPUT if it is unticked, untick it if ticked. The value becomes
-- the ticked names in the model's order. Nothing happens to a made item.
-- Example: `add_entry` ticked, `log_set` not; toggling `log_set` gives `add_entry,log_set`.
function M.toggle_pick(form, input, index)
  local items = M.pick_items(form, input)
  if not items[index] or items[index].state == "made" then return false end
  items[index].ticked = not items[index].ticked
  local names = {}
  for _, item in ipairs(items) do
    if item.ticked then table.insert(names, item.name) end
  end
  M.set(form, input.name, table.concat(names, ","))
  return true
end

local PICK_STATE_GROUP = { new = "DiagnosticInfo", ["left out"] = "Comment", made = "Comment" }

-- Draw the picks INPUT after LABEL: a line per item, `[x] log_set(entry, reps)  new`, the first
-- on the label's line. A made item is dimmed and has no stop. The input's note (`from the record`)
-- ends its first line.
draw_picks = function(drawn, form, input, label)
  local items = M.pick_items(form, input)
  local indent = string.rep(" ", #label)
  if #items == 0 then
    return put(drawn, label .. "(nothing to pick)", { input = input.name, what = "read" })
  end
  for index, item in ipairs(items) do
    local box = item.state == "made" and "[-]" or (item.ticked and "[x]" or "[ ]")
    local lead = index == 1 and label or indent
    local line = lead .. box .. " " .. item.label
    -- the state word is text of the line, not virtual text, so a narrow pane cannot cut it off
    local chunks = {}
    if index == 1 and M.present(input.note) and input.note ~= "" and not form.given[input.name] then
      table.insert(chunks, { "  " .. input.note, "Comment" })
    end
    put(drawn, line .. "  " .. item.state, { input = input.name, what = "pick", item = index }, chunks)
    table.insert(drawn.marks, {
      row = #drawn.lines - 1, from = #line + 2, to = #line + 2 + #item.state, group = PICK_STATE_GROUP[item.state] or "Comment",
    })
    if item.state == "made" then
      table.insert(drawn.marks, { row = #drawn.lines - 1, line_group = "Comment" })
    else
      stop(drawn, { from = #lead, to = #line, input = input.name, what = "pick", item = index })
    end
  end
end

-- ---- a tables input ----
--
-- The reply's `tables` are `{ address, name, proposed, status, note, columns, judgements }`; a
-- column is `{ address, name, proposed, shown, nullable, role, target, status, note }`, a judgement
-- `{ address, field, type, choice, choices, status, note }`. `status` is `rule`, `not reviewed`,
-- `chosen`, `renamed` or `from the record`. A value given its own table is a table row at
-- `<field path>#table`, renamed apart from its judgement at `<field path>`. What you changed is the input's text, a comma list of
-- `address=value` pairs (`Workout.entries=workout_entries`), kept in `form.given`.

-- The pairs of the tables input's TEXT: `{ { address, value } … }`, in order; an item that is no
-- pair is kept as `{ raw = item }` so a rewrite does not lose it.
-- Example: `Workout.entries=steps,Workout.entries.sets.weight=table` → two pairs.
local function table_pairs(text)
  local found = {}
  for _, item in ipairs(vim.split(text or "", ",", { plain = true })) do
    item = vim.trim(item)
    local address, value = item:match("^([^=]+)=(.*)$")
    if address then
      table.insert(found, { address = address, value = value })
    elseif item ~= "" then
      table.insert(found, { raw = item })
    end
  end
  return found
end

-- The comma text of PAIRS.
local function pairs_text(list)
  return table.concat(vim.tbl_map(function(pair) return pair.raw or (pair.address .. "=" .. pair.value) end, list), ",")
end

-- The value you gave ADDRESS of the tables INPUT (`steps` for a rename, `table` for a pick), or nil.
function M.table_value(form, input, address)
  for _, pair in ipairs(table_pairs(value_of(form, input))) do
    if pair.address == address then return pair.value end
  end
end

-- Set ADDRESS of the tables INPUT to VALUE in its text: a pair already there is replaced, else
-- the pair is added last; a nil VALUE removes it.
-- Example: `a=1` and (`b`, `2`) → `a=1,b=2`; then (`a`, nil) → `b=2`.
function M.set_table_change(form, input, address, value)
  local list = table_pairs(value_of(form, input))
  local kept, replaced = {}, false
  for _, pair in ipairs(list) do
    if pair.address ~= address then
      table.insert(kept, pair)
    elseif value ~= nil then
      table.insert(kept, { address = address, value = value })
      replaced = true
    end
  end
  if value ~= nil and not replaced then table.insert(kept, { address = address, value = value }) end
  M.set(form, input.name, pairs_text(kept))
end

-- The row (a table, a column or a judgement) of the tables INPUT at ADDRESS, and which it is
-- (`table`, `column`, `judgement`); nil when none has the address.
function M.table_row(input, address)
  for _, table_row in ipairs(input.tables or {}) do
    if table_row.address == address then return table_row, "table" end
    for _, column in ipairs(table_row.columns or {}) do
      if column.address == address then return column, "column" end
    end
    for _, judgement in ipairs(table_row.judgements or {}) do
      if judgement.address == address then return judgement, "judgement" end
    end
  end
end

-- Remember the names the rules proposed in REPLY's tables: every table and column that is not
-- renamed or from the record shows the proposed name. A name the reply gives as `proposed` is
-- kept as it is.
function M.note_proposed(form, reply)
  for _, input in ipairs(reply.inputs or {}) do
    for _, table_row in ipairs(input.control == "tables" and input.tables or {}) do
      for _, row in ipairs(vim.list_extend({ table_row }, table_row.columns or {})) do
        if M.present(row.proposed) then
          form.proposed[row.address] = row.proposed
        elseif row.status ~= "renamed" and row.status ~= "from the record" then
          form.proposed[row.address] = row.name
        end
      end
    end
  end
end

-- The name the rules proposed for the table or column at ADDRESS of the tables INPUT, or nil
-- when it was never seen unrenamed.
function M.proposed_name(form, input, address)
  local row = M.table_row(input, address)
  return row and M.present(row.proposed) and row.proposed or form.proposed[address]
end

-- Set the name of the table or column at ADDRESS of the tables INPUT to TEXT: no pair when TEXT is
-- the proposed name (a rename back), the pair otherwise. A row that is `from the record` is the
-- exception: its rename is in the record, not in what you gave, so putting the proposed name back
-- sends it as a pair (`Workout.entries.sets.reps=reps`) and the server shows the row as a rule.
function M.rename(form, input, address, text)
  local proposed = M.proposed_name(form, input, address)
  local row = M.table_row(input, address)
  local from_record = row and row.status == "from the record" and M.table_value(form, input, address) == nil
  M.set_table_change(form, input, address, (text ~= proposed or from_record) and text or nil)
end

-- Put the proposed name back on the table or column at ADDRESS of the tables INPUT, as `u` does:
-- drop the pair you gave, or for a row `from the record` send the proposed name as a pair. Returns
-- false when there is nothing to put back.
function M.undo_rename(form, input, address)
  local row = M.table_row(input, address)
  if not row then return false end
  if M.table_value(form, input, address) ~= nil then
    M.set_table_change(form, input, address, nil)
    return true
  end
  local proposed = M.proposed_name(form, input, address)
  if row.status == "from the record" and proposed then
    M.set_table_change(form, input, address, proposed)
    return true
  end
  return false
end

-- The words after ROW in its line: its `note`, else its status when it is not a plain rule.
local function note_of(row)
  if M.present(row.note) and row.note ~= "" then return row.note end
  if M.present(row.status) and row.status ~= "rule" then return row.status end
end

-- the highlight of a status's note: `not reviewed` warns, a choice or a rename is a hint
local STATUS_GROUP = { ["not reviewed"] = "DiagnosticWarn", renamed = "DiagnosticHint", chosen = "DiagnosticHint" }

local function status_group(row)
  return STATUS_GROUP[row.status] or "Comment"
end

-- the name of the table or column ROW as drawn: the one you gave it, else (renamed in the last
-- reply and since put back) the proposed one, else the reply's
local function name_shown(form, input, row)
  local given = M.table_value(form, input, row.address)
  if given and given ~= "" then return given end
  if row.status == "renamed" and form.proposed[row.address] then return form.proposed[row.address] end
  return row.name
end

-- COLUMN as drawn after its name: its kind, `optional` when it may be empty, `→ table` for a reference.
-- Example: `owner_id TEXT → users`, `notes TEXT optional`.
local function column_text(name, column)
  return name .. " " .. column.shown .. (column.nullable and " optional" or "")
    .. ((M.present(column.target) and column.target ~= "") and (" → " .. column.target) or "")
end

local COLUMN_SEPARATOR = " · "

-- The cells of the columns of TABLE_ROW: `{ text, name, column }` each.
local function column_cells(form, input, table_row)
  return vim.tbl_map(function(column)
    local name = name_shown(form, input, column)
    return { text = column_text(name, column), name = name, column = column }
  end, table_row.columns or {})
end

-- Add the lines of one table to DRAWN: PREFIX (the label and the table's name) then as many
-- columns as fit in WIDTH, the rest on lines under, INDENT wide. Each name is a stop; the table's
-- own status note follows its first line.
local function draw_table_row(drawn, form, input, table_row, o)
  local name = name_shown(form, input, table_row)
  local line, placed, first = o.prefix, {}, true
  local function emit()
    local note = note_of(table_row)
    local chunks = (first and note) and { { "  " .. note, status_group(table_row) } } or nil
    put(drawn, line, { input = input.name, what = "tables" }, chunks)
    if first then
      stop(drawn, { from = #o.lead, to = #o.lead + #name, input = input.name, what = "table", address = table_row.address, name = name })
    end
    for _, cell in ipairs(placed) do
      stop(drawn, { from = cell.from, to = cell.from + #cell.name, input = input.name, what = "column", address = cell.column.address, name = cell.name })
      if cell.column.status ~= "rule" and STATUS_GROUP[cell.column.status] then
        table.insert(drawn.marks, { row = #drawn.lines - 1, from = cell.from, to = cell.from + #cell.name, group = STATUS_GROUP[cell.column.status] })
      end
    end
    first, placed = false, {}
  end
  for _, cell in ipairs(column_cells(form, input, table_row)) do
    local separator = #placed == 0 and "" or COLUMN_SEPARATOR
    if #placed > 0 and vim.fn.strdisplaywidth(line .. separator .. cell.text) > o.width then
      emit()
      line, separator = o.indent, ""
    end
    cell.from = #line + #separator
    table.insert(placed, cell)
    line = line .. separator .. cell.text
  end
  emit()
end

-- The label of JUDGEMENT's current choice: the pick you made, else the reply's.
local function choice_label(form, input, judgement)
  local value = M.table_value(form, input, judgement.address) or judgement.choice
  for _, choice in ipairs(judgement.choices or {}) do
    if choice.value == value then return M.present(choice.label) and choice.label or choice.value end
  end
  return value
end

-- Add one line per judgement of TABLE_ROW under its columns: `weight  inline columns ▾` then its
-- note, one stop each.
local function draw_judgements(drawn, form, input, table_row, indent)
  local fields = 0
  for _, judgement in ipairs(table_row.judgements or {}) do fields = math.max(fields, vim.fn.strdisplaywidth(judgement.field)) end
  for _, judgement in ipairs(table_row.judgements or {}) do
    local line = indent .. pad(judgement.field, fields + #GAP) .. choice_label(form, input, judgement) .. " ▾"
    local note = note_of(judgement)
    put(drawn, line, { input = input.name, what = "tables" }, note and { { "  " .. note, status_group(judgement) } } or nil)
    stop(drawn, { from = #indent, to = #line, input = input.name, what = "judgement", address = judgement.address, name = judgement.field })
  end
end

-- the highlight of the record line by the record's age
local RECORD_GROUP = { stale = "DiagnosticWarn", broken = "DiagnosticError" }

-- The record line of the tables INPUT: `record  workouts.workout.toml · current`, or its `why`
-- when it is stale or broken. Nothing when the reply has no record.
local function draw_record(drawn, input, lead, names)
  local record = input.record
  if not M.present(record) then return end
  local file = M.present(record.path) and vim.fs.basename(record.path) or ""
  local parts = { file ~= "" and file or "no record yet" }
  if record.age ~= "none" then table.insert(parts, record.age) end
  if M.present(record.why) then table.insert(parts, record.why) end
  put(drawn, lead .. pad("record", names) .. GAP .. table.concat(parts, " · "), { input = input.name, what = "record" })
  table.insert(drawn.marks, { row = #drawn.lines - 1, line_group = RECORD_GROUP[record.age] or "Comment" })
end

-- Draw the tables INPUT after LABEL, wrapped to WIDTH; a problem takes its place, as for any input.
-- Example, with width 90:
--   Tables    workouts  id TEXT · owner_id TEXT → users · performed_on TEXT · notes TEXT NULL
--             sets      id TEXT · entry_id TEXT → entries · position INTEGER · reps INTEGER
--                       weight_value REAL · weight_unit TEXT
--                       weight  inline columns ▾  default · not reviewed · alternative: own table
--             record    workouts.workout.toml · current
draw_tables = function(drawn, form, input, label, width)
  if M.present(input.problem) or not input.tables then
    put(drawn, label, { input = input.name, what = "input" })
    return stop(drawn, { from = #label, to = #label + 1, input = input.name, what = "input", value_col = #label })
  end
  local names = vim.fn.strdisplaywidth("record")
  for _, table_row in ipairs(input.tables) do
    names = math.max(names, vim.fn.strdisplaywidth(name_shown(form, input, table_row)))
  end
  local blank = string.rep(" ", vim.fn.strdisplaywidth(label))
  for index, table_row in ipairs(input.tables) do
    local lead = index == 1 and label or blank
    local prefix = lead .. pad(name_shown(form, input, table_row), names) .. GAP
    local indent = string.rep(" ", vim.fn.strdisplaywidth(prefix))
    draw_table_row(drawn, form, input, table_row, { lead = lead, prefix = prefix, indent = indent, width = width })
    draw_judgements(drawn, form, input, table_row, indent)
  end
  draw_record(drawn, input, blank, names)
end

-- ---- moving between stops ----

-- The stop of LAYOUT that FOCUS names (`{ input, what, item, column }`), else the nearest one: the
-- same row's first cell, the input's first stop, the first stop.
function M.stop_of(layout, focus)
  local stops = layout.stops
  if not focus then return stops[1] end
  local function find(match)
    for _, s in ipairs(stops) do
      if match(s) then return s end
    end
  end
  return find(function(s)
    return s.input == focus.input and s.what == focus.what and s.item == focus.item and s.column == focus.column
      and s.address == focus.address
  end)
    or find(function(s) return s.input == focus.input and s.what == focus.what and s.item == focus.item end)
    or find(function(s) return s.input == focus.input end)
    or stops[1]
end

local function index_of(layout, at)
  for i, s in ipairs(layout.stops) do
    if s == at then return i end
  end
end

-- The stop BY places from AT in Tab order (1 next, -1 previous), or nil past either end.
function M.step(layout, at, by)
  return layout.stops[(index_of(layout, at) or 0) + by]
end

-- The stop one cell BY (1 right, -1 left) from AT inside its table, wrapping to the next row's
-- first cell and ending at the add line; nil outside a table or past its ends.
function M.step_cell(layout, at, by)
  if at.what == "input" then return nil end
  local next_stop = M.step(layout, at, by)
  if next_stop and next_stop.input == at.input then return next_stop end
end

-- The stop on the next line BY (1 down, -1 up) from AT: the cell of the same column there, else
-- the nearest one before it on that line, else that line's first stop.
-- Example: down from row 1's Kind is row 2's Kind; up from row 2's Points to, on a row 1 with no
-- Points to, is row 1's Kind.
function M.step_line(layout, at, by)
  local stops, row = layout.stops, nil
  for i = (by > 0 and 1 or #stops), (by > 0 and #stops or 1), by do
    if (by > 0 and stops[i].row > at.row) or (by < 0 and stops[i].row < at.row) then row = stops[i].row; break end
  end
  if not row then return nil end
  local on_line = vim.tbl_filter(function(s) return s.row == row end, stops)
  local best = on_line[1]
  for _, s in ipairs(on_line) do
    if s.column == at.column and at.column then return s end
    if s.from <= at.from then best = s end
  end
  return best
end

-- The stop under the cursor at ROW and byte COL: the one on that line whose cell holds COL (else
-- the last before it); on a line with no stop, the first stop after it, else the last one.
function M.stop_at(layout, row, col)
  local found = nil
  for _, s in ipairs(layout.stops) do
    if s.row == row and (not found or s.from <= col) then found = s end
  end
  if found then return found end
  for _, s in ipairs(layout.stops) do
    if s.row > row then return s end
  end
  return layout.stops[#layout.stops]
end

-- What a stop names, kept across redraws: `{ input, what, item, column, address }` (`address` for a
-- stop of a tables input).
function M.focus_of(at)
  return at and { input = at.input, what = at.what, item = at.item, column = at.column, address = at.address }
end

-- The column named NAME of the list INPUT.
function M.column(input, name)
  for _, column in ipairs(M.columns(input)) do
    if column.name == name then return column end
  end
end

-- The stop after AT in its row that still wants a value (Points to on a reference with none) or
-- is a tick box that applies to the row (Unique after picking the kind `text`), else the table's
-- add line. A tick box is a stop so the row is finished where it is, not from the line below.
function M.next_needed(layout, form, input, at)
  local row = M.items(form, input)[at.item]
  local s = M.step(layout, at, 1)
  while s and s.input == at.input and s.what == "item" and s.item == at.item do
    local column = M.column(input, s.column)
    if row and (M.needs_value(column, row) or (column.kind == "flag" and applies(column.flag, row))) then return s end
    s = M.step(layout, s, 1)
  end
  for _, add in ipairs(layout.stops) do
    if add.input == at.input and add.what == "add" then return add end
  end
end

-- ---- the line under the form ----

-- TEXT broken into lines of at most WIDTH display columns, at spaces.
local function wrapped(text, width)
  local lines, line = {}, ""
  for word in text:gmatch("%S+") do
    if line ~= "" and vim.fn.strdisplaywidth(line .. " " .. word) > width then
      table.insert(lines, line)
      line = word
    else
      line = line == "" and word or (line .. " " .. word)
    end
  end
  if line ~= "" then table.insert(lines, line) end
  return lines
end

-- The lines under the form for the stop AT, wrapped to WIDTH, and whether they are a problem:
-- `Problem: <sentence>` for the focused row's problem, else the input's problem, else the help of
-- the focused cell or input; on a tables row, its address and note come first.
-- TYPED_SINCE_REPLY names the inputs you typed into after REPLY was made: their problems are of
-- an older value, so their help is shown until the next reply. Example: Root was empty, the
-- reply said "Root is missing", you type `Workout`: the line shows Root's help, not that.
function M.help_lines(form, reply, at, width, typed_since_reply)
  local input = at and M.input(reply, at.input)
  if not input then return {}, false end
  local problem = (at.what == "item" and M.row_problem(form, input, at.item))
    or (not (typed_since_reply or {})[input.name] and M.input_problem(input)) or nil
  if problem then return wrapped("Problem: " .. problem, width), true end
  local column = at.column and M.column(input, at.column)
  local help = (column and M.present(column.help) and column.help) or (M.present(input.help) and input.help) or ""
  local row = at.address and M.table_row(input, at.address)
  local lines = wrapped(help, width)
  if row then lines = vim.list_extend(wrapped(at.address .. (note_of(row) and (" · " .. note_of(row)) or ""), width), lines) end
  return lines, false
end

-- The problem of INPUT itself, or of the root it names when that was not read; nil when none.
function M.input_problem(input)
  return (M.present(input.problem) and input.problem) or (M.present(input.not_read) and input.not_read) or nil
end

-- ---- editing, with Neovim's pickers ----

-- A choice of the reply (`{ value, label? }`, or a plain string from an older server) as shown:
-- its label when it has one.
local function choice_text(choice)
  if type(choice) ~= "table" then return tostring(choice) end
  return M.present(choice.label) and choice.label or choice.value
end

local function choice_value(choice)
  return type(choice) == "table" and choice.value or choice
end

local NONE, NEW = { value = "", label = "(none)" }, { value = nil, label = "new…" }

-- Pick the value of the menu INPUT with `vim.ui.select`: its choices (their labels shown),
-- `(none)` first when it is optional, and `new…` last when it takes a new name, which is then
-- asked. DONE() after a choice; a cancel changes nothing.
function M.choose(form, input, done)
  local items = vim.list_extend(input.optional and { NONE } or {}, input.choices or {})
  if input.allow_new then table.insert(items, NEW) end
  vim.ui.select(items, { prompt = input.label or input.name, format_item = choice_text }, function(item)
    if item == nil then return end
    if item ~= NEW then
      M.set(form, input.name, choice_value(item))
      return done()
    end
    vim.ui.input({ prompt = (input.label or input.name) .. " (a new name): " }, function(text)
      if text == nil or vim.trim(text) == "" then return end
      M.set(form, input.name, text)
      done()
    end)
  end)
end

-- Pick the value of the menu PART for row INDEX of the list INPUT. DONE() after a choice; a cancel
-- changes nothing.
function M.choose_part(form, input, index, part, done)
  vim.ui.select(part.choices or {}, { prompt = part.label or part.name, format_item = choice_text }, function(choice)
    if choice == nil then return end
    M.set_part(form, input, index, part.name, choice_value(choice))
    done()
  end)
end

-- Pick the choice of the judgement at ADDRESS of the tables INPUT with `vim.ui.select`, the
-- labels shown. The pick is kept even when it is the default, which marks the row reviewed.
-- DONE() after a choice; a cancel changes nothing.
function M.choose_judgement(form, input, address, done)
  local judgement = M.table_row(input, address)
  if not judgement then return end
  vim.ui.select(judgement.choices or {}, { prompt = judgement.field, format_item = choice_text }, function(choice)
    if choice == nil then return end
    local value = choice_value(choice)
    -- the name given to the value's own table only means something while the choice is `table`
    if value ~= "table" then M.set_table_change(form, input, address .. "#table", nil) end
    M.set_table_change(form, input, address, value)
    done()
  end)
end

-- The values the text PART suggests (`suggest`, the features the project has for Points to), as
-- choices; empty when it suggests none.
function M.suggestions(part)
  return (part and part.control ~= "menu" and part.suggest) or {}
end

local OTHER = { value = nil, label = "other…" }

-- Pick the value of the text PART for row INDEX of the list INPUT from its suggestions, or
-- `other…`, which asks for any text (the value now its default). DONE() after a value; a cancel
-- changes nothing.
function M.choose_suggested(form, input, index, part, done)
  local items = vim.list_extend(vim.deepcopy(M.suggestions(part)), { OTHER })
  local label = part.label or part.name
  vim.ui.select(items, { prompt = label, format_item = choice_text }, function(choice)
    if choice == nil then return end
    if choice ~= items[#items] then
      M.set_part(form, input, index, part.name, choice_value(choice))
      return done()
    end
    local now = (M.items(form, input)[index] or { parts = {} }).parts[part.name] or ""
    vim.ui.input({ prompt = label .. ": ", default = now }, function(text)
      if text == nil or vim.trim(text) == "" then return end
      M.set_part(form, input, index, part.name, text)
      done()
    end)
  end)
end

-- Set part NAME of row INDEX of the list INPUT to TEXT. A part or flag the change stops applying
-- to (Points to when the kind becomes text) is cleared, since its cell is gone. One that did not
-- apply before either is kept: it is drawn, with its problem, for you to clear.
function M.set_part(form, input, index, name, text)
  local rows = vim.deepcopy(M.items(form, input))
  local row = rows[index]
  if not row then return end
  local before = vim.deepcopy(row)
  row.parts[name] = vim.trim(text)
  for _, column in ipairs(M.columns(input)) do
    local what = column.part or column.flag
    if applies(what, before) and not applies(what, row) then
      if column.kind == "part" then row.parts[column.name] = "" else row.flags[column.name] = false end
    end
  end
  M.set_items(form, input, rows)
end

-- Add an empty row to the list INPUT; returns its index.
function M.add_row(form, input)
  local rows = vim.deepcopy(M.items(form, input))
  local flags = {}
  for _, flag in ipairs(flags_of(input)) do flags[flag.name] = false end
  table.insert(rows, { parts = {}, flags = flags })
  M.set_items(form, input, rows)
  return #rows
end

-- Remove row INDEX of the list INPUT.
function M.remove_row(form, input, index)
  local rows = vim.deepcopy(M.items(form, input))
  table.remove(rows, index)
  M.set_items(form, input, rows)
end

-- Turn flag NAME of row INDEX of the list INPUT on, or off.
function M.toggle_flag(form, input, index, name)
  local rows = vim.deepcopy(M.items(form, input))
  if not rows[index] then return end
  rows[index].flags[name] = not rows[index].flags[name]
  M.set_items(form, input, rows)
end

return M
