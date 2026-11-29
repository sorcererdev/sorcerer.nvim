-- A generator's form as the server describes it (`spellbook.form`), drawn as lines and edited.
-- The control of each input comes from the reply (`text`, `menu`, `rows`), never from here.
-- Nothing here talks to a server or owns a window: spellbook_window.lua sends what this keeps and
-- puts the lines in its buffer.
--
-- A form being filled is `{ given, rows }`:
-- - `given`: the inputs you edited, name → text. Only these are sent to `spellbook.form` as
--   given, so an input you have not touched keeps following its default (a plural that follows
--   the model) and one you typed over keeps your text.
-- - `rows`: a list input's rows once you edited them here, `{ { parts = { name = "title", kind =
--   "text" }, optional = false }, … }`, which are joined into that input's text.
-- - `unread`: a list input's items the server did not read into rows (a half-typed item and
--   the ones after it), as typed, kept after the rows' text so a row edit does not drop them.
local M = {}

function M.new(given)
  return { given = vim.deepcopy(given or {}), rows = {}, unread = {} }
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

-- The first input's problem in REPLY, the sentence the plan would stop with, or nil.
function M.problem(reply)
  for _, input in ipairs(reply.inputs or {}) do
    if input.problem then return input.problem end
  end
end

function M.input(reply, name)
  for _, input in ipairs(reply.inputs or {}) do
    if input.name == name then return input end
  end
end

-- What INPUT shows: the text you gave it, else the server's value (given or default).
local function value_of(form, input)
  return form.given[input.name] or input.value or ""
end

-- Set the input NAME to TEXT, as you edited it. An input edited to empty is sent as empty: an
-- optional one stays empty over its default or its only choice, a required one is missing.
function M.set(form, name, text)
  form.given[name] = vim.trim(text or "")
end

-- The rows of the list INPUT: yours once you edited them, else the items the server read from
-- its value (only those before a half-typed one: that one is the input's problem).
function M.items(form, input)
  if form.rows[input.name] then return form.rows[input.name] end
  return vim.tbl_map(function(item)
    return { parts = vim.deepcopy(item.parts or {}), optional = item.optional == true }
  end, input.items or {})
end

-- The comma text of ITEMS, each item its PARTS' texts joined by `:` (trailing empty parts left
-- out), with `?` when it is optional; an item with nothing typed is left out.
-- Example: rows `title text` and `notes text [x]` → `title:text,notes:text?`.
function M.joined(parts, items)
  local texts = {}
  for _, item in ipairs(items) do
    local values = vim.tbl_map(function(part) return item.parts[part.name] or "" end, parts)
    while #values > 0 and values[#values] == "" do table.remove(values) end
    if #values > 0 then table.insert(texts, table.concat(values, ":") .. (item.optional and "?" or "")) end
  end
  return table.concat(texts, ",")
end

-- The items of the list INPUT's text the server did not read into rows: the server stops at a
-- half-typed item, so it and every item after it, as typed. Items are separated by `,`.
-- Example: `title:text,name:te,notes:text` with one item read → `{ "name:te", "notes:text" }`.
local function unread_items(form, input)
  local text = vim.trim(form.given[input.name] or input.value or "")
  if text == "" then return {} end
  local typed = vim.tbl_map(vim.trim, vim.split(text, ",", { plain = true }))
  return vim.list_slice(typed, #(input.items or {}) + 1)
end

-- Keep ITEMS as the list INPUT's rows; its text is their join, then the items the server had
-- not read when the rows were first edited.
function M.set_items(form, input, items)
  if not form.rows[input.name] then form.unread[input.name] = unread_items(form, input) end
  form.rows[input.name] = items
  local texts = vim.list_extend({ M.joined(input.parts, items) }, form.unread[input.name])
  M.set(form, input.name, table.concat(vim.tbl_filter(function(t) return t ~= "" end, texts), ","))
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

-- The grey text after INPUT's line: its menu mark, `new · will be created`, `follows model` for
-- a default you have not typed over, `(empty)`, and `!` when it has a problem.
local function decoration(form, input)
  local chunks = {}
  local function add(text, group) table.insert(chunks, { (#chunks == 0 and "" or "  ") .. text, group }) end
  if input.control == "rows" then
    if input.problem then add("!", "DiagnosticWarn") end
    if #chunks > 0 then chunks[1][1] = " " .. chunks[1][1] end
    return chunks
  end
  if value_of(form, input) == "" then add("(empty)", "Comment") end
  if input.control == "menu" then add("▾", "Comment") end
  if input.new then add("new · will be created", "DiagnosticInfo") end
  local uses = input.default_uses or {}
  if not form.given[input.name] and #uses > 0 then add("follows " .. table.concat(uses, ", "), "Comment") end
  if input.problem then add("!", "DiagnosticWarn") end
  if #chunks > 0 then chunks[1][1] = " " .. chunks[1][1] end
  return chunks
end

-- The width of each of a list input's columns: its label or its longest text, plus a space.
local function column_widths(input, items)
  local widths = {}
  for i, part in ipairs(input.parts or {}) do
    local width = vim.fn.strdisplaywidth(part.label or part.name)
    for _, item in ipairs(items) do width = math.max(width, vim.fn.strdisplaywidth(item.parts[part.name] or "")) end
    widths[i] = math.max(width, 4) + 2
  end
  return widths
end

-- One row of a list input: the parts in their columns and the `?` toggle, with where each cell
-- lies on the line (0-based byte columns) so the cursor names the part it is on.
local function row_line(indent, input, widths, item)
  local line, cells = indent, {}
  for i, part in ipairs(input.parts or {}) do
    local text = item.parts[part.name] or ""
    table.insert(cells, { part = part, from = #line, to = #line + #pad(text, widths[i]) })
    line = line .. pad(text, widths[i])
  end
  return line .. (item.optional and "[x]" or "[ ]"), cells
end

-- The lines of FORM over the server's REPLY: one line per input, its label left (cut at 18
-- columns) and its value right; a list input is a header of its parts' labels, a line per row and an add line. Returns
-- `{ lines, marks, places }`: `marks` the grey text after a line, `{ row = 0-based, chunks }`;
-- `places[row]` (1-based) what a line is, `{ input, what = "input" | "item" | "add", item =
-- index, cells, value_col }` (`value_col`: the byte where a text value starts).
-- Example:
--   Feature   projects ▾  new · will be created
--   Plural    tasks  follows model
--   Fields    Name    Kind    ?
--             title   text    [ ]
--             + add row (a)
function M.layout(form, reply)
  local labels = 0
  for _, input in ipairs(reply.inputs or {}) do labels = math.max(labels, vim.fn.strdisplaywidth(label_of(input))) end
  local lines, marks, places = {}, {}, {}
  local function put(line, place, chunks)
    table.insert(lines, line)
    places[#lines] = place
    if chunks and #chunks > 0 then table.insert(marks, { row = #lines - 1, chunks = chunks }) end
  end
  for _, input in ipairs(reply.inputs or {}) do
    local label = pad(label_of(input), labels + 2)
    if input.control == "rows" then
      local items = M.items(form, input)
      local widths = column_widths(input, items)
      local header = label
      for i, part in ipairs(input.parts or {}) do header = header .. pad((part.label or part.name), widths[i]) end
      put(header .. "?", { input = input.name, what = "input" }, decoration(form, input))
      local indent = string.rep(" ", #label)
      for i, item in ipairs(items) do
        local line, cells = row_line(indent, input, widths, item)
        put(line, { input = input.name, what = "item", item = i, cells = cells })
      end
      put(indent .. "+ add row (a)", { input = input.name, what = "add" }, nil)
    else
      put(label .. value_of(form, input), { input = input.name, what = "input", value_col = #label }, decoration(form, input))
    end
  end
  return { lines = lines, marks = marks, places = places }
end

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

-- The lines under the form for the input at PLACE (and the PART the cursor is on): its help,
-- and its problem when it has one, wrapped to WIDTH.
function M.help_lines(reply, place, part, width)
  local input = place and M.input(reply, place.input)
  if not input then return {} end
  local lines = wrapped((part and part.help) or input.help or "", width)
  if input.problem then vim.list_extend(lines, wrapped("! " .. input.problem, width)) end
  return lines
end

-- ---- editing, with Neovim's pickers ----

-- Pick the value of the menu INPUT with `vim.ui.select`: its choices, `(none)` first when it is
-- optional, and `new…` last when it takes a new name, which is then asked. DONE() after a choice;
-- a cancel changes nothing.
function M.choose(form, input, done)
  local items = vim.list_extend(input.optional and { "(none)" } or {}, input.choices or {})
  if input.allow_new then table.insert(items, "new…") end
  vim.ui.select(items, { prompt = input.label or input.name }, function(item)
    if item == nil then return end
    if item ~= "new…" then
      M.set(form, input.name, item == "(none)" and "" or item)
      return done()
    end
    vim.ui.input({ prompt = (input.label or input.name) .. " (a new name): " }, function(text)
      if text == nil or vim.trim(text) == "" then return end
      M.set(form, input.name, text)
      done()
    end)
  end)
end

-- Ask the text of PART: its suggestions to pick from, then free text (`other…`); a part with no
-- suggestions is typed. DONE(text), not called on a cancel.
local function ask_part_text(part, current, done)
  local prompt = part.label or part.name
  local function typed()
    vim.ui.input({ prompt = prompt .. ": ", default = current }, function(text)
      if text ~= nil then done(vim.trim(text)) end
    end)
  end
  if not part.suggest or #part.suggest == 0 then return typed() end
  local items = vim.list_extend(vim.list_extend({}, part.suggest), { "other…" })
  if not part.required then table.insert(items, 1, "(none)") end
  vim.ui.select(items, { prompt = prompt }, function(item)
    if item == nil then return end
    if item == "other…" then return typed() end
    done(item == "(none)" and "" or item)
  end)
end

-- Edit PART of row INDEX of the list INPUT: a menu part picks one of its choices, a text part is
-- typed (offered its suggestions first). DONE() after the edit.
function M.edit_part(form, input, index, part, done)
  local items = vim.deepcopy(M.items(form, input))
  local item = items[index]
  if not item then return end
  local function take(text)
    item.parts[part.name] = text
    M.set_items(form, input, items)
    done()
  end
  if part.control == "menu" then
    return vim.ui.select(part.choices or {}, { prompt = part.label or part.name }, function(choice)
      if choice then take(choice) end
    end)
  end
  ask_part_text(part, item.parts[part.name] or "", take)
end

-- Add an empty row to the list INPUT and ask its first part; DONE() after that answer. Returns
-- the new row's index at once, so the row can be shown while it is asked. A cancelled question
-- leaves the row empty, and an empty row is left out of the text.
function M.add_row(form, input, done)
  local items = vim.deepcopy(M.items(form, input))
  table.insert(items, { parts = {}, optional = false })
  M.set_items(form, input, items)
  local first = (input.parts or {})[1]
  if first then M.edit_part(form, input, #items, first, done) end
  return #items
end

-- Remove row INDEX of the list INPUT.
function M.remove_row(form, input, index)
  local items = vim.deepcopy(M.items(form, input))
  table.remove(items, index)
  M.set_items(form, input, items)
end

-- Turn row INDEX of the list INPUT optional, or back.
function M.toggle_optional(form, input, index)
  local items = vim.deepcopy(M.items(form, input))
  if not items[index] then return end
  items[index].optional = not items[index].optional
  M.set_items(form, input, items)
end

return M
