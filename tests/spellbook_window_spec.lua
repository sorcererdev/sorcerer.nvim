-- The spellbook window: generators, the form the server describes (`spellbook.form`) and the
-- live plan, in three floats; the prompt chain when the screen is narrow or the window is off.
local sorcerer = require("sorcerer")
local S = dofile("tests/support/spellbook.lua")
local window = require("sorcerer.spellbook_window")

local COMMANDS = "spellbook.generators,spellbook.choices,spellbook.plan,spellbook.apply,spellbook.form"

local function generator(id, name, summary)
  return { id = id, name = name, summary = summary, inputs = {} }
end

local generators = {
  generator("crud", "CRUD", "A table, its model and its pages"),
  generator("command", "Command", "A command of a service"),
  generator("page", "Page", "A page"),
  generator("shape", "Shape", "A table of a feature"),
}

-- the kinds a field can hold, with the labels the table gives them
local KINDS = {
  { value = "bool", label = "bool: yes or no" },
  { value = "int", label = "int: a whole number" },
  { value = "ref", label = "reference: points to a row in another table" },
  { value = "text", label = "text: words" },
}

-- one item of the fields input as the server reads it
local function item(name, kind, target, flags, problem)
  return { parts = { name = name, kind = kind, target = target or "" },
    flags = vim.tbl_extend("force", { unique = false, optional = false }, flags or {}), problem = problem or vim.NIL }
end

-- the form of `shape` as the server describes it (the `spellbook.form` reply of sorcerer 0.10, cut down)
local function shape_form(over)
  local inputs = {
    { name = "feature", label = "Feature", help = "The feature it belongs to", control = "menu",
      choices = { { value = "accounts" }, { value = "billing" } }, allow_new = true, new = false, value = "billing",
      default_uses = {}, optional = false, problem = vim.NIL },
    { name = "model", label = "Model", help = "One thing the table holds", control = "text",
      value = "task", default_uses = {}, optional = false, problem = vim.NIL },
    { name = "plural", label = "Plural", help = "The table's name", control = "text",
      value = "tasks", default_uses = { "model" }, optional = false, problem = vim.NIL },
    { name = "fields", label = "Fields", help = "The fields each model has, one per row.", control = "rows",
      format = "Write each as name:kind[:target][:unique][?], separated by commas.",
      parts = {
        { name = "name", label = "Name", help = "What the field is called, such as title or due_on.", control = "text", required = true },
        { name = "kind", label = "Kind", help = "What the field holds.", control = "menu", choices = KINDS, required = true },
        { name = "target", label = "Points to", help = "The table this field refers to, such as projects.", control = "text",
          suggest = { { value = "people" }, { value = "projects" } }, required = true, applies_when = { kind = { "ref" } } },
      },
      flags = {
        { name = "unique", word = "unique", label = "Unique", help = "No two of your rows may have the same value here.",
          applies_when = { kind = { "text", "int" } } },
        { name = "optional", label = "Optional", help = "The field may be left empty." },
      },
      items = { item("title", "text") },
      value = "title:text", default_uses = {}, optional = false, problem = vim.NIL },
    { name = "page_size", label = "Page size", help = "Rows per page", control = "text",
      value = "50", default_uses = {}, optional = false, problem = vim.NIL },
  }
  for _, input in ipairs(inputs) do
    for key, value in pairs((over or {})[input.name] or {}) do input[key] = value end
  end
  return { inputs = inputs }
end

-- the three rows the spec joins: a unique title, a reference to projects, optional notes
local THREE = "title:text:unique,project:ref:projects,notes:text?"
local function three_rows()
  return { items = { item("title", "text", "", { unique = true }), item("project", "ref", "projects"),
    item("notes", "text", "", { optional = true }) }, value = THREE }
end

local plan = {
  id = "pl42", generator = "shape", inputs = {}, holes = {},
  files = { { path = "src/billing/tasks.py", status = "new", text = "x = 1\n", lines = 1 } },
}

-- the pane buffer of the window named NAME (generators, form, preview), or nil
local function pane(name)
  for _, win in ipairs(S.floats()) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.b[buf].spellbook_pane == name then return buf, win end
  end
end

-- the lines of BUF as seen: each line with its end-of-line virtual text
local function seen(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    for _, chunk in ipairs(mark[4].virt_text or {}) do
      lines[mark[2] + 1] = lines[mark[2] + 1] .. chunk[1]
    end
  end
  return lines
end

-- the first line of BUF (1-based) that holds TEXT
local function line_of(buf, text)
  for i, line in ipairs(seen(buf)) do
    if line:find(text, 1, true) then return i, line end
  end
end

-- the generator ids the list pane shows, in order
local function listed()
  local ids = {}
  for i, line in ipairs(vim.api.nvim_buf_get_lines((pane("generators")), 0, -1, false)) do
    if i > 1 then table.insert(ids, (line:gsub("^▸", ""):match("^%s*(%S+)"))) end
  end
  return ids
end

local function feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
end

describe("sorcerer.spellbook_window", function()
  local root, log, messages, notify, recent

  before_each(function()
    S.stop_all()
    S.close_floats()
    vim.cmd("silent! %bwipeout!")
    vim.o.columns, vim.o.lines = 160, 40
    log = vim.fn.tempname()
    vim.env.FAKE_LSP_LOG = log
    vim.env.FAKE_LSP_NAME = "spellbook"
    vim.env.FAKE_LSP_COMMANDS = COMMANDS
    window.debounce_ms = 20
    recent = vim.fn.tempname()
    require("sorcerer.spellbook_recent").file = recent
    root = S.project()
    messages, notify = {}, vim.notify
    vim.notify = function(msg) table.insert(messages, msg) end
  end)

  after_each(function()
    vim.notify = notify
    vim.env.FAKE_LSP_NAME = nil
    vim.env.FAKE_LSP_REPLIES = nil
    vim.env.FAKE_LSP_COMMANDS = nil
    window.close()
    S.close_floats()
  end)

  local function start(commands, files, setup)
    S.replies(vim.tbl_extend("force", { ["spellbook.generators"] = generators, ["spellbook.plan"] = plan }, commands or {}), files)
    sorcerer.setup({ scry = { enabled = false },
      spellbook = vim.tbl_extend("force", { enabled = true, cmd = { S.fake, "lsp" } }, setup or {}) })
    vim.cmd.edit(root .. "/src/b.py")
    S.wait(function() return #S.clients() == 1 and S.clients()[1].initialized end)
  end

  -- `:Spellbook new ARGS`, then wait until the form shows a line holding TEXT
  local function open_form(args, text)
    vim.cmd("Spellbook new " .. args)
    S.wait(function() local buf = pane("form"); return buf and line_of(buf, text) ~= nil end)
    return pane("form")
  end

  it("window_lists_generators_recent_first", function()
    vim.fn.writefile({ vim.json.encode({ [root] = { "page", "shape" } }) }, recent)
    start({ ["spellbook.form"] = shape_form() })
    vim.cmd("Spellbook new")
    S.wait(function() return pane("generators") ~= nil and #listed() == 4 end)
    assert.same({ "page", "shape", "crud", "command" }, listed())
    assert.equals("> ", vim.api.nvim_buf_get_lines((pane("generators")), 0, 1, false)[1])
    -- typing narrows the list
    local buf = pane("generators")
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "> cr" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    assert.same({ "crud" }, listed())
    -- Enter picks it: the form is asked for, with the current file as here
    S.press(buf, "<CR>")
    S.wait(function() return #S.logged(log, "spellbook.form") == 1 end)
    local asked = S.logged(log, "spellbook.form")[1]
    assert.equals("crud", asked[1])
    assert.is_nil(next(asked[2]))
    assert.equals("src/b.py", asked[3])
  end)

  it("arrows_past_the_last_line_scroll_the_list", function()
    local many = {}
    for i = 1, 30 do table.insert(many, generator(("gen%02d"):format(i), "G", "one of many")) end
    start({ ["spellbook.generators"] = many, ["spellbook.form"] = shape_form() })
    vim.cmd("Spellbook new")
    S.wait(function() return pane("generators") ~= nil and #listed() > 0 end)
    local buf, win = pane("generators")
    local height = vim.api.nvim_win_get_height(win)
    assert.is_true(height < 31, "the list must be shorter than its generators for this spec")
    vim.api.nvim_set_current_win(win)
    feed("A" .. string.rep("<Down>", 20) .. "<Esc>")
    -- the selected one is drawn on a line the pane shows, under the search line
    local row, line = line_of(buf, "▸")
    assert.truthy(line and line:find("gen21", 1, true), vim.inspect(vim.api.nvim_buf_get_lines(buf, 0, -1, false)))
    assert.is_true(row >= 2 and row <= height, ("row %d of %d"):format(row, height))
    -- back up to the top: the first one shows again
    feed("A" .. string.rep("<Up>", 20) .. "<Esc>")
    row, line = line_of(buf, "▸")
    assert.equals(2, row)
    assert.truthy(line:find("gen01", 1, true))
    -- Enter in normal mode on a shown line picks the generator drawn there
    feed("A" .. string.rep("<Down>", 20) .. "<Esc>")
    row = line_of(buf, "▸")
    vim.api.nvim_win_set_cursor(win, { row, 0 })
    S.press(buf, "<CR>")
    S.wait(function() return #S.logged(log, "spellbook.form") == 1 end)
    assert.equals("gen21", S.logged(log, "spellbook.form")[1][1])
  end)

  -- the given of the last `spellbook.form` asked
  local function last_given() local all = S.logged(log, "spellbook.form"); return all[#all] and all[#all][2] or {} end

  -- what the form's cursor is on, as `input/what/item/column`: `fields/item/2/kind`, `model/input`
  local function focused()
    local f = window.focused()
    if not f then return nil end
    return table.concat(vim.tbl_filter(function(x) return x ~= nil end,
      { f.input, f.what, f.item and tostring(f.item) or nil, f.column }), "/")
  end

  -- put the form's cursor on the line holding TEXT, under the header's COLUMN_LABEL when given
  local function cursor_on(form, win, text, column_label)
    vim.api.nvim_set_current_win(win)
    local row = line_of(form, text)
    local col = column_label and (select(2, line_of(form, "Fields")):find(column_label, 1, true) - 1) or 0
    vim.api.nvim_win_set_cursor(win, { row, col })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = form })
  end

  it("window_form_draws_controls_from_reply", function()
    start({ ["spellbook.form"] = shape_form() })
    local form = open_form("shape", "Fields")
    local _, feature = line_of(form, "Feature")
    assert.truthy(feature:find("billing", 1, true))
    local _, plural = line_of(form, "Plural")
    assert.truthy(plural:find("tasks", 1, true))
    assert.truthy(plural:find("follows model", 1, true))
    local _, header = line_of(form, "Fields")
    assert.truthy(header:find("Name%s+Kind%s+Points to%s+Unique%s+Optional"), header)
    local _, row = line_of(form, "title")
    assert.truthy(row:find("text", 1, true))
    assert.truthy(row:find("[ ]", 1, true))
    assert.truthy(line_of(form, "+ add a row (a)"))
    -- the focused input's help under the form
    assert.truthy(line_of(form, "The feature it belongs to"))
    -- the plan gets every value of the form, the ones it made up too
    S.wait(function() return #S.logged(log, "spellbook.plan") == 1 end)
    assert.same({ "shape", { feature = "billing", model = "task", plural = "tasks", fields = "title:text", page_size = "50" } },
      S.logged(log, "spellbook.plan")[1])
    S.wait(function() return line_of((pane("preview")), "+ src/billing/tasks.py (1 lines)") ~= nil end)
  end)

  it("full words: no ? or ! column, a cell that does not apply is blank", function()
    start({ ["spellbook.form"] = shape_form({ fields = vim.tbl_extend("force", three_rows(), {
      problem = 'Choose what "owner" points to.' }) }) })
    local form = open_form("shape", "Fields")
    for _, line in ipairs(seen(form)) do
      assert.falsy(line:find("?", 1, true), line)
      assert.falsy(line:find("!", 1, true), line)
    end
    local _, header = line_of(form, "Fields")
    local unique_col = header:find("Unique", 1, true)
    local points_col = header:find("Points to", 1, true)
    local _, title = line_of(form, "title")
    local _, project = line_of(form, "project ")
    local _, notes = line_of(form, "notes")
    assert.equals("[x]", title:sub(unique_col, unique_col + 2))
    assert.equals("   ", project:sub(unique_col, unique_col + 2)) -- a reference cannot be unique
    assert.equals("projects", project:sub(points_col, points_col + 7))
    assert.equals("[x]", notes:sub(header:find("Optional", 1, true), header:find("Optional", 1, true) + 2))
  end)

  it("moves field to field, and cell to cell in the table, skipping cells that do not apply", function()
    start({ ["spellbook.form"] = shape_form({ fields = three_rows() }) })
    local form, win = open_form("shape", "Fields")
    vim.api.nvim_set_current_win(win)
    assert.equals("feature/input", focused())
    local function press(key, expected)
      S.press(form, key)
      assert.equals(expected, focused(), key)
    end
    press("j", "model/input")
    press("<Down>", "plural/input")
    press("j", "fields/item/1/name")
    press("<Tab>", "fields/item/1/kind")
    press("<Tab>", "fields/item/1/unique") -- Points to is not for text
    press("l", "fields/item/1/optional")
    press("<Right>", "fields/item/2/name")
    press("<Tab>", "fields/item/2/kind")
    press("<Tab>", "fields/item/2/target")
    press("<Tab>", "fields/item/2/optional") -- a reference cannot be unique
    press("h", "fields/item/2/target")
    press("k", "fields/item/1/kind") -- no Points to on row 1: the nearest cell before it
    press("<S-Tab>", "fields/item/1/name")
    press("j", "fields/item/2/name")
    press("j", "fields/item/3/name")
    press("j", "fields/add")
    press("j", "page_size/input")
    press("<S-Tab>", "fields/add")
    press("<S-Tab>", "fields/item/3/optional")
    -- the cursor sits at the start of the cell, under its column's label
    local row, col = unpack(vim.api.nvim_win_get_cursor(win))
    assert.equals(line_of(form, "notes"), row)
    assert.equals(select(2, line_of(form, "Fields")):find("Optional", 1, true) - 1, col)
    -- a motion that lands mid-text is put back on a field
    vim.api.nvim_win_set_cursor(win, { (line_of(form, "Model")), 12 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = form })
    assert.equals("model/input", focused())
    assert.equals(select(2, line_of(form, "Model")):find("task", 1, true) - 1, vim.api.nvim_win_get_cursor(win)[2])
  end)

  it("a printable key does nothing; i and Enter start insert keeping the value; c clears and starts insert", function()
    start({ ["spellbook.form"] = shape_form() })
    local form, win = open_form("shape", "Model")
    cursor_on(form, win, "Model")
    feed("xz")
    assert.is_nil(window.editing())
    assert.is_nil(last_given().model)
    feed("ix<Esc>")
    S.wait(function() return last_given().model == "taskx" end)
    cursor_on(form, win, "Plural")
    feed("<CR>s<CR>")
    S.wait(function() return last_given().plural == "taskss" end)
    S.wait(function() return focused() == "fields/item/1/name" end)
    cursor_on(form, win, "Model")
    feed("cxercise<Esc>")
    S.wait(function() return last_given().model == "xercise" end)
    assert.truthy(select(2, line_of(form, "Model")):find("Model%s+xercise"))
  end)

  it("auto-advance lands on a text cell in normal mode", function()
    start({ ["spellbook.form"] = shape_form() })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "title")
    S.pickers({ 3, 2 }) -- reference, then projects
    feed("aproject<CR>")
    S.wait(function() return focused() == "fields/item/2/optional" end)
    -- a text cell that still wants a value: Kind picked, the next cell is reached in normal mode
    cursor_on(form, win, "project ", "Name")
    assert.is_nil(window.editing())
    feed("xyz")
    assert.is_nil(window.editing())
    assert.equals("n", vim.fn.mode())
  end)

  it("add a row starts insert on Name", function()
    start({ ["spellbook.form"] = shape_form() })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "+ add a row")
    S.press(form, "a")
    assert.equals("name", window.editing())
    feed("<Esc>")
  end)

  it("adding a field flows: Name, Enter opens Kind, reference opens Points to, then the row's tick boxes", function()
    start({ ["spellbook.form"] = shape_form() })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "title")
    local asked = S.pickers({ 3, 2 }) -- reference, then projects
    feed("aproject<CR>")
    S.wait(function() return #asked.select == 2 end)
    assert.equals("Kind", asked.select[1].prompt)
    assert.same({ "bool: yes or no", "int: a whole number", "reference: points to a row in another table", "text: words" },
      asked.select[1].shown)
    -- arriving at Points to opens its picker: the features found, then any other name
    assert.equals("Points to", asked.select[2].prompt)
    assert.same({ "people", "projects", "other…" }, asked.select[2].shown)
    -- the row is finished where it is: Unique does not apply to a reference, Optional does
    S.wait(function() return focused() == "fields/item/2/optional" end)
    S.wait(function() return last_given().fields == "title:text,project:ref:projects" end)
    -- the Kind cell shows the label's word, the text keeps the value
    local _, project = line_of(form, "project ")
    assert.truthy(project:find("project%s+reference%s+projects"), project)
    -- Enter on the add line adds the next row; after a picked text kind, its Unique box
    cursor_on(form, win, "+ add a row")
    asked = S.pickers({ 4 }) -- text
    feed("<CR>notes<CR>")
    S.wait(function() return #asked.select == 1 end)
    S.wait(function() return focused() == "fields/item/3/unique" end)
    S.wait(function() return last_given().fields == "title:text,project:ref:projects,notes:text" end)
  end)

  it("other… on Points to asks for any name", function()
    start({ ["spellbook.form"] = shape_form({ fields = three_rows() }) })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "project ", "Points to")
    assert.equals("fields/item/2/target", focused())
    local asked = S.pickers({ 3, "teams" }) -- other…, then a name
    S.press(form, "<CR>")
    assert.equals(1, #asked.input)
    assert.equals("projects", asked.input[1].default)
    S.wait(function() return last_given().fields == "title:text:unique,project:ref:teams,notes:text?" end)
  end)

  it("a cell takes no comma, colon or question mark, which would split the text", function()
    start({ ["spellbook.form"] = shape_form() })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "title")
    feed("cdue,:?on<Esc>")
    S.wait(function() return last_given().fields == "dueon:text" end)
  end)

  -- Type KEYS one at a time into the focused field, starting it with START_KEY (a form key such
  -- as `c`), as a person types: Neovim draws and runs its autocommands between keys, and each key
  -- waits for the form's reply to the one before (at most 150ms, for a cell that asks nothing).
  -- Insert mode stays on between keys: they are fed from a timer while `feedkeys` with `x!` holds
  -- Neovim in insert mode until the last key, `<Esc>`, ends it. WATCH, when given, is called on
  -- every tick after the first key, while still typing: before a reply comes and after it.
  local function type_slowly(start_key, keys, watch)
    local left = vim.split(keys, "")
    local asked, waited, since_reply = #S.logged(log, "spellbook.form"), 0, nil
    local function feed_key(key) vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(key, true, false, true), "t", false) end
    local timer = vim.uv.new_timer()
    timer:start(10, 10, vim.schedule_wrap(function()
      -- a tick already queued when the last one stopped the timer
      if timer:is_closing() then return end
      waited = waited + 1
      if watch and #left < #keys then watch() end
      if not since_reply and #S.logged(log, "spellbook.form") > asked then since_reply = waited end
      -- a few ticks after the reply, so it has been drawn
      if not ((since_reply and waited - since_reply >= 5) or waited >= 15) then return end
      asked, waited, since_reply = #S.logged(log, "spellbook.form"), 0, nil
      if #left > 0 then return feed_key(table.remove(left, 1)) end
      timer:stop()
      timer:close()
      feed_key("<Esc>")
    end))
    vim.api.nvim_feedkeys(start_key, "mx!", false)
  end

  it("typing a value one key at a time, replies redrawing the form between keys, keeps the cursor after what you typed", function()
    start({ ["spellbook.form"] = shape_form() })
    local form, win = open_form("shape", "Model")
    cursor_on(form, win, "Model")
    type_slowly("c", "workout")
    local _, model = line_of(form, "Model")
    assert.truthy(model:find("Model%s+workout"), model)
    S.wait(function() return last_given().model == "workout" end)
  end)

  -- the same typing with the replies coming between keys, and with none coming before the end
  for when, debounce in pairs({ ["as its replies come"] = 20, ["while its reply is pending"] = 60000 }) do
    it("a value typed into an empty input is not called missing " .. when, function()
      window.debounce_ms = debounce
      local missing = "Model is missing"
      local function reply(model) return shape_form({ model = { value = model, problem = model == "" and missing or vim.NIL } }) end
      local cases = {}
      for _, text in ipairs({ "w", "wo", "wor", "work", "worko", "workou", "workout" }) do table.insert(cases, { given = { model = text }, reply = reply(text) }) end
      start({ ["spellbook.form"] = reply("") }, { ["spellbook_form_by_given.json"] = cases })
      local form, win = open_form("shape", "Model")
      cursor_on(form, win, "Model")
      S.wait(function() return line_of(form, "Problem: " .. missing) ~= nil end)
      -- from the first key on the line to the end of the typing, with a reply pending or drawn
      local seen_missing, ticks_typed = {}, 0
      type_slowly("c", "workout", function()
        if not select(2, line_of(form, "Model")):find("Model%s+%S") then return end
        ticks_typed = ticks_typed + 1
        local _, line = line_of(form, "Problem:")
        if line then table.insert(seen_missing, line) end
      end)
      S.wait(function() return window.editing() == nil end)
      assert.is_true(ticks_typed > 0)
      assert.same({}, seen_missing)
      assert.is_nil(line_of(form, "Problem:"))
    end)
  end

  it("a problem of the value being typed shows under the form once its reply comes, still typing", function()
    local bad = '"workout" is taken'
    local function reply(model, problem) return shape_form({ model = { value = model, problem = problem or vim.NIL } }) end
    local cases = {}
    for _, text in ipairs({ "w", "wo", "wor", "work", "worko", "workou" }) do table.insert(cases, { given = { model = text }, reply = reply(text) }) end
    table.insert(cases, { given = { model = "workout" }, reply = reply("workout", bad) })
    start({ ["spellbook.form"] = reply("") }, { ["spellbook_form_by_given.json"] = cases })
    local form, win = open_form("shape", "Model")
    cursor_on(form, win, "Model")
    local seen_while_typing = false
    type_slowly("c", "workout", function()
      if window.editing() and line_of(form, "Problem: " .. bad) then seen_while_typing = true end
    end)
    assert.is_true(seen_while_typing)
  end)

  it("typing a row's cell one key at a time keeps the cursor after what you typed", function()
    start({ ["spellbook.form"] = shape_form() })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "title", "Name")
    type_slowly("c", "workout")
    S.wait(function() return last_given().fields == "workout:text" end)
  end)

  it("leaving the form while typing keeps the text and ends the typing", function()
    start({ ["spellbook.form"] = shape_form() })
    local form, win = open_form("shape", "Model")
    cursor_on(form, win, "Model")
    S.press(form, "c")
    assert.equals("model", window.editing())
    vim.api.nvim_put({ "x" }, "c", false, true)
    local _, preview = pane("preview")
    vim.api.nvim_set_current_win(preview)
    S.wait(function() return window.editing() == nil end)
    S.wait(function() return last_given().model == "x" end)
    assert.is_false(vim.bo[form].modifiable)
    vim.cmd("stopinsert")
  end)

  it("a picker answered after the window closed changes nothing and raises nothing", function()
    start({ ["spellbook.form"] = shape_form() })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "title", "Kind")
    local answer
    vim.ui.select = function(items, _, cb) answer = function() cb(items[4], 4) end end
    S.press(form, "<CR>")
    window.close()
    assert.has_no.errors(answer)
  end)

  it("dd on the last row leaves the cursor on the row that took its place", function()
    start({ ["spellbook.form"] = shape_form({ fields = three_rows() }) })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "notes")
    S.press(form, "dd")
    assert.equals("fields/add", focused())
  end)

  it("before any edit, a row's problem is its own item's, an empty item counted", function()
    local F = require("sorcerer.spellbook_form")
    local input = shape_form({ fields = { value = "a:text,,b:te",
      items = { item("a", "text"), item("", "", "", {}, "There is an empty item: remove the extra comma."),
        item("b", "te", "", {}, '"te" is not a kind') } } }).inputs[4]
    local f = F.new()
    assert.equals('"te" is not a kind', F.row_problem(f, input, 3))
  end)

  it("an edit clears only the cells it stopped applying to", function()
    local F = require("sorcerer.spellbook_form")
    local input = shape_form({ fields = { value = "title:text:projects",
      items = { item("title", "text", "projects", {}, 'clear "projects"') } } }).inputs[4]
    local f = F.new()
    F.set_part(f, input, 1, "name", "heading")
    assert.equals("heading:text:projects", f.given.fields)
    F.set_part(f, input, 1, "kind", "int")
    assert.equals("heading:int:projects", f.given.fields)
    F.set_part(f, input, 1, "kind", "ref")
    F.set_part(f, input, 1, "kind", "text")
    assert.equals("heading:text", f.given.fields)
  end)

  it("Enter on an empty new Name removes the row and leaves the table", function()
    start({ ["spellbook.form"] = shape_form() })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "+ add a row")
    local asked = S.pickers({})
    feed("<CR><CR>")
    S.wait(function() return focused() == "page_size/input" end)
    assert.equals(0, #asked.select)
    local rows = vim.tbl_filter(function(l) return l:find("text", 1, true) end, seen(form))
    assert.equals(1, #rows)
  end)

  it("Space toggles Unique, dd removes a row, and the table joins to the comma text", function()
    start({ ["spellbook.form"] = shape_form({ fields = three_rows() }) })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "title", "Unique")
    assert.equals("fields/item/1/unique", focused())
    S.press(form, "<Space>")
    S.wait(function() return last_given().fields == "title:text,project:ref:projects,notes:text?" end)
    S.press(form, "<CR>")
    S.wait(function() return last_given().fields == THREE end)
    cursor_on(form, win, "notes")
    S.press(form, "dd")
    assert.is_nil(line_of(form, "notes"))
    S.wait(function() return last_given().fields == "title:text:unique,project:ref:projects" end)
  end)

  it("picking a kind clears a cell that no longer applies", function()
    start({ ["spellbook.form"] = shape_form({ fields = three_rows() }) })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "project ", "Kind")
    S.pickers({ 4 }) -- text
    S.press(form, "<Space>")
    S.wait(function() return last_given().fields == "title:text:unique,project:text,notes:text?" end)
  end)

  it("the Problem line says the focused row's sentence, else the field's help", function()
    local problem = 'Choose what "owner" points to.'
    start({ ["spellbook.form"] = shape_form({ fields = {
      items = { item("title", "text"), item("owner", "ref", "", {}, problem) },
      value = "title:text,owner:ref", problem = problem } }) })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "owner")
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = form })
    S.wait(function() return line_of(form, "Problem: " .. problem) ~= nil end)
    cursor_on(form, win, "Model")
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = form })
    assert.is_nil(line_of(form, "Problem:"))
    assert.truthy(line_of(form, "One thing the table holds"))
  end)

  it("a row edit keeps the items the server did not read", function()
    start({ ["spellbook.form"] = shape_form({ fields = {
      value = "title:text,name:te,notes:text", items = { item("title", "text") } } }) })
    local form, win = open_form("shape", "Fields")
    cursor_on(form, win, "title", "Optional")
    S.press(form, "<Space>")
    S.wait(function() return last_given().fields ~= nil end)
    assert.equals("title:text?,name:te,notes:text", last_given().fields)
  end)

  it("editing_model_updates_untouched_plural_but_not_an_edited_one", function()
    local function reply(model, plural) return shape_form({ model = { value = model }, plural = { value = plural } }) end
    start({ ["spellbook.form"] = reply("", "") }, { ["spellbook_form_by_given.json"] = {
      { given = { model = "task" }, reply = reply("task", "tasks") },
      { given = { model = "task", plural = "jobs" }, reply = reply("task", "jobs") },
      { given = { model = "exercise", plural = "jobs" }, reply = reply("exercise", "jobs") },
      { given = { model = "exercise" }, reply = reply("exercise", "exercises") },
    } })
    local form, win = open_form("shape", "Plural")
    local function retype(label, text)
      cursor_on(form, win, label)
      feed("c" .. text .. "<Esc>")
    end
    retype("Model", "task")
    S.wait(function() return last_given().model == "task" end)
    assert.is_nil(last_given().plural)
    S.wait(function() return select(2, line_of(form, "Plural")):find("tasks", 1, true) ~= nil end)
    retype("Plural", "jobs")
    S.wait(function() return last_given().plural == "jobs" end)
    retype("Model", "exercise")
    S.wait(function() return last_given().model == "exercise" end)
    assert.equals("jobs", last_given().plural)
    vim.wait(100)
    local _, plural = line_of(form, "Plural")
    assert.truthy(plural:find("jobs", 1, true))
    assert.falsy(plural:find("follows", 1, true))
  end)

  it("(none) on an optional input is sent as empty, so its default does not come back", function()
    local optional = { feature = { optional = true } }
    start({ ["spellbook.form"] = shape_form(optional) }, { ["spellbook_form_by_given.json"] = {
      { given = { feature = "" }, reply = shape_form({ feature = { optional = true, value = "" } }) },
    } })
    local form, win = open_form("shape", "Feature")
    S.wait(function() return #S.logged(log, "spellbook.plan") == 1 end)
    cursor_on(form, win, "Feature")
    S.pickers({ 1 }) -- (none)
    S.press(form, "<CR>")
    S.wait(function() return #S.logged(log, "spellbook.plan") == 2 end)
    assert.same({ feature = "" }, last_given())
    assert.equals("", S.logged(log, "spellbook.plan")[2][2].feature)
  end)

  it("a long label (a prompt used as one) is cut, so the value stays in view", function()
    local long = "The model, a singular noun in snake_case (workout, weigh_in)"
    start({ ["spellbook.form"] = shape_form({ model = { label = long } }) })
    local form = open_form("shape", "Fields")
    local _, model = line_of(form, "The model")
    assert.truthy(model:find("^The model, a sing…%s+task"))
    assert.truthy(select(2, line_of(form, "Plural")):find("^Plural%s+tasks"))
  end)

  it("new_feature_shows_will_be_created", function()
    start({ ["spellbook.form"] = shape_form() }, { ["spellbook_form_by_given.json"] = {
      { given = { feature = "projects" }, reply = shape_form({ feature = { value = "projects", new = true } }) },
    } })
    local form, win = open_form("shape", "Feature")
    cursor_on(form, win, "Feature")
    local asked = S.pickers({ 3, "projects" }) -- accounts, billing, new…
    S.press(form, "<Space>")
    assert.same({ "accounts", "billing", "new…" }, asked.select[1].shown)
    S.wait(function() return line_of(form, "new · will be created") ~= nil end)
    assert.truthy(select(2, line_of(form, "Feature")):find("projects", 1, true))
  end)

  -- a generator form with a root menu: the choices as the server labels them, what was read of
  -- the chosen root (or why none was), and a text input after it
  local function root_form(over)
    local root_input = vim.tbl_extend("force", {
      name = "root", label = "Root", help = "The aggregate it works on", control = "menu",
      choices = { { value = "Exercise", label = "exercises · Exercise" }, { value = "Workout", label = "workouts · Workout" } },
      allow_new = false, new = false, value = "Workout", default_uses = {}, optional = false, problem = vim.NIL,
      read = { lines = { "Root        Workout", "Owns        Entry, Set" }, problems = {} },
    }, over or {})
    return { inputs = { root_input,
      { name = "note", label = "Note", help = "A note", control = "text", value = "", default_uses = {}, optional = true, problem = vim.NIL } } }
  end

  it("root_menu_shows_labels_and_what_was_read", function()
    start({ ["spellbook.form"] = root_form() })
    local form = open_form("shape", "Root")
    local _, line = line_of(form, "Root")
    assert.truthy(line:find("workouts · Workout", 1, true), line)
    assert.truthy(line_of(form, "Owns        Entry, Set"))
  end)

  it("root_preselected_from_here_is_sent_to_plan", function()
    start({ ["spellbook.form"] = root_form() })
    open_form("shape", "Root")
    S.wait(function() return #S.logged(log, "spellbook.plan") == 1 end)
    assert.same({ "shape", { root = "Workout" } }, S.logged(log, "spellbook.plan")[1])
  end)

  it("read_block_is_skipped_by_tab", function()
    start({ ["spellbook.form"] = root_form() })
    local form, win = open_form("shape", "Root")
    vim.api.nvim_set_current_win(win)
    assert.equals("root/input", focused())
    S.press(form, "<Tab>")
    assert.equals("note/input", focused())
    S.press(form, "<S-Tab>")
    assert.equals("root/input", focused())
    S.press(form, "j")
    assert.equals("note/input", focused())
  end)


  -- ---- tick boxes (the `picks` control), inputs not asked, `from the record` ----

  -- a root form with a picks input after it: add_entry new, log_set left out, edit_all made
  local function picks_form(over)
    local picks = vim.tbl_extend("force", {
      name = "methods", label = "Methods", help = "The methods to write a command for", control = "picks",
      items = {
        { name = "add_entry", label = "add_entry(exercise)", state = "new" },
        { name = "log_set", label = "log_set(entry, reps, weight)", state = "left out" },
        { name = "drop_set", label = "drop_set(entry)", state = "new" },
        { name = "rename", label = "rename(title)", state = "made" },
      },
      value = "add_entry,drop_set", default_uses = {}, optional = false, problem = vim.NIL,
    }, over or {})
    return { inputs = { root_form().inputs[1], picks } }
  end

  it("picks_draw_states", function()
    start({ ["spellbook.form"] = picks_form() })
    local form = open_form("shape", "Methods")
    local _, first = line_of(form, "add_entry")
    assert.truthy(first:find("Methods%s+%[x%] add_entry%(exercise%)%s+new"), first)
    local _, left = line_of(form, "log_set")
    assert.truthy(left:find("%[ %] log_set%(entry, reps, weight%)%s+left out"), left)
    -- the word is text of the line itself, so a narrow pane cannot cut it off
    local raw = vim.api.nvim_buf_get_lines(form, 0, -1, false)
    assert.truthy(table.concat(raw, "\n"):find("log_set%(entry, reps, weight%)%s+left out"))
    local _, made = line_of(form, "rename")
    assert.truthy(made:find("%[%-%] rename%(title%)%s+made"), made)
  end)

  it("space_toggles_and_sends_the_value", function()
    start({ ["spellbook.form"] = picks_form() })
    local form, win = open_form("shape", "Methods")
    cursor_on(form, win, "log_set")
    assert.equals("methods/pick/2", focused())
    feed("<Space>")
    S.wait(function() return last_given().methods == "add_entry,log_set,drop_set" end)
    assert.truthy(select(2, line_of(form, "log_set")):find("%[x%] log_set"))
    feed("x")
    S.wait(function() return last_given().methods == "add_entry,drop_set" end)
    assert.truthy(select(2, line_of(form, "log_set")):find("%[ %] log_set"))
    feed("<CR>")
    S.wait(function() return last_given().methods == "add_entry,log_set,drop_set" end)
    -- `i` edits nothing, and no key types into a box
    feed("i")
    assert.is_nil(window.editing())
    assert.equals("add_entry,log_set,drop_set", last_given().methods)
    -- unticking every box is sent as empty, which ticks nothing
    cursor_on(form, win, "add_entry")
    feed("<Space>")
    cursor_on(form, win, "log_set")
    feed("<Space>")
    cursor_on(form, win, "drop_set")
    feed("<Space>")
    S.wait(function() return last_given().methods == "" end)
  end)

  it("made_items_are_not_stops", function()
    start({ ["spellbook.form"] = picks_form() })
    local form, win = open_form("shape", "Methods")
    cursor_on(form, win, "drop_set")
    assert.equals("methods/pick/3", focused())
    local before = #S.logged(log, "spellbook.form")
    -- past the last box, the cursor does not rest on the made item
    feed("j")
    assert.is_not.equals("methods/pick/4", focused())
    vim.api.nvim_win_set_cursor(win, { (line_of(form, "rename")), 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = form })
    assert.is_not.equals("methods/pick/4", focused())
    feed("<Space>")
    assert.equals(before, #S.logged(log, "spellbook.form"))
    assert.is_nil(last_given().methods)
  end)

  it("remembered_input_shows_from_the_record", function()
    start({ ["spellbook.form"] = picks_form({ note = "from the record" }) })
    local form, win = open_form("shape", "Methods")
    local _, first = line_of(form, "add_entry")
    assert.truthy(first:find("from the record", 1, true), first)
  end)

  it("a_remembered_menu_says_from_the_record_until_you_give_it_a_value", function()
    local reply = picks_form()
    reply.inputs[2] = { name = "writes", label = "Who may change it", help = "h", control = "menu",
      choices = { { value = "any-signed-in" }, { value = "read-only" } }, allow_new = false, new = false,
      value = "any-signed-in", note = "from the record", default_uses = {}, optional = false, problem = vim.NIL }
    start({ ["spellbook.form"] = reply })
    local form = open_form("shape", "Who may change it")
    assert.truthy(select(2, line_of(form, "Who may change it")):find("from the record", 1, true))
  end)

  it("an_input_the_server_left_out_is_not_drawn_or_sent", function()
    start({ ["spellbook.form"] = picks_form() })
    local form = open_form("shape", "Methods")
    assert.is_nil(line_of(form, "Who may change it"))
    S.wait(function() return #S.logged(log, "spellbook.plan") == 1 end)
    assert.is_nil(S.logged(log, "spellbook.plan")[1][2].writes)
    assert.equals("add_entry,drop_set", S.logged(log, "spellbook.plan")[1][2].methods)
  end)

  it("not_read_root_shows_its_sentence", function()
    local why = "src/features/plans/domain/plan.rs: holds two roots, Plan and Routine: keep one aggregate per file"
    start({ ["spellbook.form"] = root_form({ value = "Plan", read = vim.NIL, not_read = why }) })
    local form = open_form("shape", "Root")
    S.wait(function() return line_of(form, "Problem: " .. why:sub(1, 40)) ~= nil end)
    assert.is_nil(line_of(form, "Owns"))
    S.wait(function() return line_of((pane("preview")), "holds two roots") ~= nil end)
  end)

  it("enter_with_a_problem_does_not_apply", function()
    local problem = '"te" is not a kind: choose bool, int, reference or text.'
    start({ ["spellbook.form"] = shape_form({ fields = { value = "name:te", items = { item("name", "te", "", {}, problem) },
      problem = problem } }) })
    local form = open_form("shape", "Fields")
    S.wait(function() return line_of((pane("preview")), problem) ~= nil end)
    S.press(form, "<C-s>")
    S.wait(function() return #messages > 0 end)
    assert.same({ problem }, messages)
    vim.wait(100)
    assert.equals(0, #S.logged(log, "spellbook.plan"))
    assert.equals(0, #S.logged(log, "spellbook.apply"))
    assert.truthy(pane("form"))
  end)

  it("an edit after an apply that waits for the preview disarms that apply", function()
    start({ ["spellbook.form"] = shape_form(), ["spellbook.apply"] = {
      written = { "src/billing/tasks.py" }, skipped = {}, holes = {}, first = vim.NIL, stops = {} } })
    local form, win = open_form("shape", "Fields")
    S.wait(function() return #S.logged(log, "spellbook.plan") == 1 end)
    cursor_on(form, win, "title", "Optional")
    -- an edit, apply before its preview comes, then another edit before that reply
    S.press(form, "<Space>")
    S.press(form, "<C-s>")
    S.press(form, "<Space>")
    S.wait(function() return #S.logged(log, "spellbook.plan") >= 2 end)
    vim.wait(200)
    assert.equals(0, #S.logged(log, "spellbook.apply"))
    assert.truthy(pane("form"))
  end)

  it("C-s applies the plan, closes the window and remembers the generator", function()
    start({ ["spellbook.form"] = shape_form(), ["spellbook.apply"] = {
      written = { "src/billing/tasks.py" }, skipped = {}, holes = {}, first = vim.NIL, stops = {} } })
    local form = open_form("shape", "Fields")
    S.wait(function() return line_of((pane("preview")), "src/billing/tasks.py") ~= nil end)
    S.press(form, "<C-s>")
    S.wait(function() return #S.logged(log, "spellbook.apply") == 1 end)
    assert.same({ "pl42" }, S.logged(log, "spellbook.apply")[1])
    S.wait(function() return #messages > 0 end)
    assert.equals("spellbook: wrote 1 file", messages[#messages])
    assert.is_nil(pane("form"))
    assert.same({ "shape" }, vim.json.decode(table.concat(vim.fn.readfile(recent), "\n"))[root])
  end)

  it("an apply the server stops does not move the generator up the recent list", function()
    start({ ["spellbook.form"] = shape_form(), ["spellbook.apply"] = { stop = "app.py changed since the plan" } })
    local form = open_form("shape", "Fields")
    S.wait(function() return line_of((pane("preview")), "src/billing/tasks.py") ~= nil end)
    S.press(form, "<C-s>")
    S.wait(function() return #messages > 0 end)
    assert.equals("app.py changed since the plan", messages[#messages])
    assert.equals(0, vim.fn.filereadable(recent))
  end)

  it("the key line lists the keys of the focused thing", function()
    start({ ["spellbook.form"] = shape_form({ fields = three_rows() }) })
    local form, win = open_form("shape", "Fields")
    local keys = function()
      for _, w in ipairs(S.floats()) do
        local buf = vim.api.nvim_win_get_buf(w)
        if not vim.b[buf].spellbook_pane or vim.b[buf].spellbook_pane == "keys" then
          return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
        end
      end
    end
    cursor_on(form, win, "title", "Unique")
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = form })
    assert.truthy(keys():find("Space toggle", 1, true))
    assert.falsy(keys():find("i/Enter edit", 1, true))
    cursor_on(form, win, "Model")
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = form })
    assert.truthy(keys():find("i/Enter edit", 1, true))
    assert.falsy(keys():find("Space toggle", 1, true))
  end)

  it("narrow_screen_falls_back_to_prompts", function()
    start()
    vim.o.columns = 100
    local asked = S.pickers({ false })
    vim.cmd("Spellbook new")
    S.wait(function() return #asked.select == 1 end)
    assert.equals("Generator", asked.select[1].prompt)
    assert.is_nil(pane("generators"))
    -- and so does `spellbook.window = false` on a wide one
    vim.o.columns = 160
    sorcerer.setup({ scry = { enabled = false }, spellbook = { enabled = true, cmd = { S.fake, "lsp" }, window = false } })
    asked = S.pickers({ false })
    vim.cmd("Spellbook new")
    S.wait(function() return #asked.select == 1 end)
    assert.is_nil(pane("generators"))
  end)

  -- ---- the tables control ----

  -- one column of a table as the server describes it (`spellbook.form`, the tables input)
  local function column(address, name, shown, o)
    o = o or {}
    return { address = address, name = name, shown = shown, nullable = o.nullable == true, role = o.role or "field",
      target = o.target or "", status = "rule", note = "rule", proposed = name }
  end

  local WEIGHT = "Workout.entries.sets.weight"

  -- the tables input of `persistence` for Workout. O: `renames` (address → name the person chose),
  -- `picks` (the weight choice), `record`, `problem`, `value`.
  local function tables_input(o)
    o = o or {}
    local function table_row(address, name, columns, judgements)
      return { address = address, name = name, proposed = name, status = "rule", note = "rule", columns = columns, judgements = judgements or {} }
    end
    local picked = (o.picks or {})[WEIGHT]
    local choice = picked or "inline"
    local judgement = { address = WEIGHT, field = "weight", type = "Weight", choice = choice,
      choices = { { value = "inline", label = "inline columns" }, { value = "table", label = "own table" } },
      status = picked and "chosen" or "not reviewed",
      note = picked and "chosen" or "default · not reviewed · alternative: own table" }
    local rows = {
      table_row("Workout", "workouts", {
        column("Workout#id", "id", "TEXT", { role = "id" }),
        column("Workout#owner", "owner_id", "TEXT", { role = "owner", target = "users" }),
        column("Workout.performed_on", "performed_on", "TEXT"),
        column("Workout.notes", "notes", "TEXT", { nullable = true }) }),
      table_row("Workout.entries", "entries", {
        column("Workout.entries#id", "id", "TEXT", { role = "id" }),
        column("Workout.entries#parent", "workout_id", "TEXT", { role = "parent", target = "workouts" }),
        column("Workout.entries#position", "position", "INTEGER", { role = "position" }),
        column("Workout.entries.exercise", "exercise_id", "TEXT", { target = "exercises" }) }),
      table_row("Workout.entries.sets", "sets", {
        column("Workout.entries.sets#id", "id", "TEXT", { role = "id" }),
        column("Workout.entries.sets#parent", "entry_id", "TEXT", { role = "parent", target = "entries" }),
        column("Workout.entries.sets#position", "position", "INTEGER", { role = "position" }),
        column("Workout.entries.sets.reps", "reps", "INTEGER"),
        column(WEIGHT .. ".value", "weight_value", "REAL"),
        column(WEIGHT .. ".unit", "weight_unit", "TEXT") }, { judgement }),
    }
    for _, t in ipairs(rows) do
      for _, row in ipairs(vim.list_extend({ t }, t.columns)) do
        local name = (o.renames or {})[row.address]
        if name then row.name, row.status, row.note = name, "renamed", "renamed" end
      end
    end
    local input = { name = "tables", label = "Tables", help = "The tables written for this aggregate.", control = "tables",
      value = o.value or "", record = o.record or { path = ".sorcerer/spellbook/records/workouts.workout.toml", age = "current" },
      tables = rows, problem = vim.NIL, default_uses = {}, optional = false }
    if o.problem then input.problem, input.tables = o.problem, nil end
    return input
  end

  -- the form of `persistence`
  local function persistence_form(o)
    local root = { name = "root", label = "Root", help = "The aggregate to persist.", control = "text", value = "Workout",
      default_uses = {}, optional = false, problem = vim.NIL }
    return { inputs = { root, tables_input(o) } }
  end

  local with_persistence = vim.list_extend(vim.deepcopy(generators), { generator("persistence", "Persistence", "Tables for an aggregate") })

  -- start the window on `persistence`, its replies by the `given` the form is asked with
  local function open_tables(cases, o, text)
    start({ ["spellbook.generators"] = with_persistence, ["spellbook.form"] = persistence_form(o) },
      cases and { ["spellbook_form_by_given.json"] = cases } or nil)
    return open_form("persistence", text or "Tables")
  end

  -- put the form's cursor on the first line holding TEXT, at the first WORD in it
  local function cursor_at(form, win, text, word)
    vim.api.nvim_set_current_win(win)
    local row, line = line_of(form, text)
    vim.api.nvim_win_set_cursor(win, { row, line:find(word or text, 1, true) - 1 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = form })
  end

  -- what the form's cursor is on in a tables input, as `what:address`
  local function on()
    local f = window.focused()
    return f and (f.what .. ":" .. tostring(f.address)) or nil
  end

  -- the highlight group of the end-of-line text of line ROW (1-based) of BUF
  local function note_group(buf, row)
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { row - 1, 0 }, { row - 1, -1 }, { details = true })) do
      for _, chunk in ipairs(mark[4].virt_text or {}) do return chunk[2] end
    end
  end

  it("tables_input_draws_tables_columns_and_notes", function()
    local form = open_tables()
    local function text() return table.concat(seen(form), "\n") end
    assert.truthy(text():find("Tables%s+workouts%s+id TEXT"), text())
    assert.truthy(text():find("owner_id TEXT → users", 1, true))
    assert.truthy(text():find("notes TEXT optional", 1, true))
    assert.truthy(text():find("entries%s+id TEXT"), text())
    assert.truthy(text():find("workout_id TEXT → workouts", 1, true))
    assert.truthy(text():find("sets%s+id TEXT"), text())
    assert.truthy(text():find("weight_unit TEXT", 1, true))
    -- the judgement: its field, its choice's label and a mark, then its note, dimmed and warned
    local row, weight = line_of(form, "weight  ")
    assert.truthy(weight:find("weight%s+inline columns ▾%s+default · not reviewed · alternative: own table"), weight)
    assert.equals("DiagnosticWarn", note_group(form, row))
    assert.truthy(text():find("record%s+workouts.workout.toml · current"))
    -- the input's help is under the form while the cursor is on the root; the tables' is on a name
    assert.truthy(line_of(form, "The aggregate to persist."))
  end)

  it("typing a column's name one key at a time keeps the cursor after what you typed", function()
    local pair = "Workout.entries.sets.reps=repetitions"
    local form, win = open_tables({ { given = { tables = pair }, reply = persistence_form({ renames = { ["Workout.entries.sets.reps"] = "repetitions" }, value = pair }) } })
    cursor_at(form, win, "reps INTEGER", "reps")
    type_slowly("c", "repetitions")
    S.wait(function() return last_given().tables == pair end)
  end)

  it("renaming_a_column_sends_the_pair", function()
    local pair = "Workout.entries.sets.reps=repetitions"
    local form, win = open_tables({ { given = { tables = pair }, reply = persistence_form({ renames = { ["Workout.entries.sets.reps"] = "repetitions" }, value = pair }) } })
    cursor_at(form, win, "reps INTEGER", "reps")
    feed("crepetitions<Esc>")
    S.wait(function() return last_given().tables == pair end)
    S.wait(function() return line_of(form, "repetitions INTEGER") ~= nil end)
    -- a name takes no comma or equals sign
    cursor_at(form, win, "repetitions INTEGER", "repetitions")
    feed("cre,p=sx<Esc>")
    S.wait(function() return last_given().tables == "Workout.entries.sets.reps=repsx" end)
  end)

  it("renaming_back_removes_the_pair", function()
    local address = "Workout.entries.sets.reps"
    local pair = address .. "=repetitions"
    local renamed = persistence_form({ renames = { [address] = "repetitions" }, value = pair })
    local form, win = open_tables({
      { given = { tables = pair }, reply = renamed },
      { given = { tables = "" }, reply = persistence_form() },
    })
    cursor_at(form, win, "reps INTEGER", "reps")
    feed("crepetitions<Esc>")
    S.wait(function() return line_of(form, "repetitions INTEGER") ~= nil end)
    -- typing the proposed name again
    cursor_at(form, win, "repetitions INTEGER", "repetitions")
    feed("creps<Esc>")
    S.wait(function() return last_given().tables == "" end)
    S.wait(function() return line_of(form, "reps INTEGER") ~= nil and not line_of(form, "repetitions INTEGER") end)
    -- and `u` on a renamed row does the same
    cursor_at(form, win, "reps INTEGER", "reps")
    feed("crepetitions<Esc>")
    S.wait(function() return last_given().tables == pair and line_of(form, "repetitions INTEGER") ~= nil end)
    cursor_at(form, win, "repetitions INTEGER", "repetitions")
    S.press(form, "u")
    S.wait(function() return line_of(form, "repetitions INTEGER") == nil and last_given().tables == "" end)
    -- `u` on a row that was not renamed does nothing
    local before = #S.logged(log, "spellbook.form")
    cursor_at(form, win, "reps INTEGER", "reps")
    S.press(form, "u")
    vim.wait(100)
    assert.same({}, vim.list_slice(S.logged(log, "spellbook.form"), before + 1))
  end)

  it("picking_a_judgement_sends_the_pair_even_for_the_default", function()
    local pair = WEIGHT .. "=inline"
    local form, win = open_tables({ { given = { tables = pair }, reply = persistence_form({ picks = { [WEIGHT] = "inline" }, value = pair }) } })
    cursor_at(form, win, "weight  ", "weight")
    local asked = S.pickers({ 1 }) -- inline columns, the default
    S.press(form, "<CR>")
    S.wait(function() return last_given().tables == pair end)
    assert.same({ "inline columns", "own table" }, asked.select[1].shown)
    S.wait(function() return line_of(form, "chosen") ~= nil end)
    local row = line_of(form, "chosen")
    assert.equals("DiagnosticHint", note_group(form, row))
    assert.is_nil(line_of(form, "not reviewed"))
  end)

  it("tab_visits_names_and_judgements_only", function()
    local form, win = open_tables()
    vim.api.nvim_set_current_win(win)
    assert.equals("input:nil", on())
    local visited = {}
    for _ = 1, 20 do
      S.press(form, "<Tab>")
      table.insert(visited, on())
    end
    local expected = {
      "table:Workout", "column:Workout#id", "column:Workout#owner", "column:Workout.performed_on", "column:Workout.notes",
      "table:Workout.entries", "column:Workout.entries#id", "column:Workout.entries#parent", "column:Workout.entries#position",
      "column:Workout.entries.exercise", "table:Workout.entries.sets", "column:Workout.entries.sets#id",
      "column:Workout.entries.sets#parent", "column:Workout.entries.sets#position", "column:Workout.entries.sets.reps",
      "column:" .. WEIGHT .. ".value", "column:" .. WEIGHT .. ".unit", "judgement:" .. WEIGHT,
    }
    assert.same(expected, vim.list_slice(visited, 1, #expected))
    -- past the last stop it wraps to the first
    assert.equals("input:nil", visited[#expected + 1])
  end)

  it("stale_record_line_shows_why", function()
    local why = "the model has a new field, notes"
    local form = open_tables(nil, { record = { path = ".sorcerer/spellbook/records/workouts.workout.toml", age = "stale", why = why } })
    local row, line = line_of(form, "record")
    assert.truthy(line:find("workouts.workout.toml · stale · " .. why, 1, true), line)
    local groups = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(form, -1, { row - 1, 0 }, { row - 1, -1 }, { details = true })) do
      table.insert(groups, mark[4].line_hl_group)
    end
    assert.truthy(vim.tbl_contains(groups, "DiagnosticWarn"))
  end)

  it("tables_problem_hides_the_tables", function()
    local problem = "Workout has a reference to users and there is no repository for users."
    local form = open_tables(nil, { problem = problem })
    local text = table.concat(seen(form), "\n")
    assert.truthy(text:find("Tables", 1, true))
    assert.falsy(text:find("workouts", 1, true))
    assert.falsy(text:find("record", 1, true))
    -- the problem is the form's, as for any input, and the plan is not asked for
    S.wait(function() return line_of((pane("preview")), "no repository for users") ~= nil end)
    assert.equals(0, #S.logged(log, "spellbook.plan"))
  end)

  it("narrow_window_wraps_columns", function()
    vim.o.columns = 110
    local form, win = open_tables(nil, nil, "Tables")
    local width = vim.api.nvim_win_get_width(win) - 1
    local lines = vim.api.nvim_buf_get_lines(form, 0, -1, false)
    local first = line_of(form, "sets")
    local last = line_of(form, "weight  ")
    assert.truthy(first and last and last - first >= 3, "the sets columns wrap onto several lines")
    for i = first, last do assert.is_true(vim.fn.strdisplaywidth(lines[i]) <= width, lines[i]) end
    assert.falsy(lines[first]:find("weight_unit", 1, true))
    assert.truthy(table.concat(lines, "\n", first, last):find("weight_unit TEXT", 1, true))
    -- a continuation line starts under the first column, and its names are stops
    vim.api.nvim_set_current_win(win)
    cursor_at(form, win, "weight_unit TEXT", "weight_unit")
    assert.equals("column:" .. WEIGHT .. ".unit", on())
  end)

  -- ---- the tables control against what the server really says ----
  -- tests/fixtures/spellbook_tables/*.json are `spellbook.form` replies of the real server (sorcerer
  -- persist-s3 603c843) for `persistence` over the sisyphus-like Workout model.

  local function real(name)
    return vim.json.decode(table.concat(vim.fn.readfile("tests/fixtures/spellbook_tables/" .. name .. ".json"), "\n"))
  end

  -- start the window on `persistence`, answering the form with the real reply named DEFAULT, and
  -- with the one named by each `given` text of CASES (given text → fixture name)
  local function open_real(default, cases)
    local list = {}
    for given, name in pairs(cases or {}) do table.insert(list, { given = { tables = given }, reply = real(name) }) end
    start({ ["spellbook.generators"] = with_persistence, ["spellbook.form"] = real(default) },
      #list > 0 and { ["spellbook_form_by_given.json"] = list } or nil)
    return open_form("persistence", "Tables")
  end

  it("real_reply_is_drawn_with_the_servers_notes", function()
    local form = open_real("plain")
    local text = table.concat(seen(form), "\n")
    assert.truthy(text:find("workouts%s+id ref · owner_id user → users"), text)
    assert.truthy(text:find("notes text optional", 1, true))
    local _, weight = line_of(form, "weight  ")
    assert.truthy(weight:find("weight%s+inline columns ▾%s+default · not reviewed · alternative: own table"), weight)
    assert.truthy(text:find("workouts.workout.toml", 1, true))
  end)

  it("a_rename_from_the_record_is_put_back_by_sending_the_proposed_name", function()
    local reps = "Workout.entries.sets.reps"
    local form, win = open_real("record_plain", { [reps .. "=reps"] = "record_put_back" })
    -- the record's rename, then the record's pick, are drawn with the server's notes
    assert.truthy(line_of(form, "repetitions int"))
    assert.truthy(line_of(form, "from the record"))
    cursor_at(form, win, "repetitions int", "repetitions")
    assert.equals("column:" .. reps, on())
    -- `u` sends the proposed name as a pair: dropping nothing would keep the record's rename
    S.press(form, "u")
    S.wait(function() return last_given().tables == reps .. "=reps" end)
    S.wait(function() return line_of(form, "reps int") ~= nil and not line_of(form, "repetitions int") end)
    -- typing the proposed name over the record's does the same
    S.stop_all()
    S.close_floats()
    -- Neovim 0.10 raises when :edit reattaches a buffer whose client was stopped: start afresh
    vim.cmd("silent! %bwipeout!")
    form, win = open_real("record_plain", { [reps .. "=reps"] = "record_put_back" })
    cursor_at(form, win, "repetitions int", "repetitions")
    feed("creps<Esc>")
    S.wait(function() return last_given().tables == reps .. "=reps" end)
    -- and `u` on a row that has no pair and is not from the record does nothing
    cursor_at(form, win, "id ref", "id")
    local before = #S.logged(log, "spellbook.form")
    S.press(form, "u")
    vim.wait(100)
    assert.same({}, vim.list_slice(S.logged(log, "spellbook.form"), before + 1))
  end)

  it("a_value_in_its_own_table_is_renamed_beside_its_choice", function()
    local pick, own = WEIGHT .. "=table", WEIGHT .. "#table=set_weights"
    local form, win = open_real("plain", {
      [pick] = "pick_table", [pick .. "," .. own] = "pick_table_rename", [WEIGHT .. "=inline"] = "plain" })
    cursor_at(form, win, "weight  ", "weight")
    local asked = S.pickers({ 2 }) -- own table
    S.press(form, "<CR>")
    S.wait(function() return last_given().tables == pick end)
    -- the inlined columns are gone and the table follows, named by the rule
    S.wait(function() return line_of(form, "weights") ~= nil and not line_of(form, "weight_value") end)
    assert.same({ "inline columns", "own table" }, asked.select[1].shown)
    -- its name is its own stop, at `<field path>#table`; the choice's pair stays
    cursor_at(form, win, "weights", "weights")
    assert.equals("table:" .. WEIGHT .. "#table", on())
    feed("cset_weights<Esc>")
    S.wait(function() return last_given().tables == pick .. "," .. own end)
    S.wait(function() return line_of(form, "set_weights") ~= nil end)
    -- going back to inline columns drops the name of the table that is gone
    cursor_at(form, win, "weight  ", "weight")
    S.pickers({ 1 })
    S.press(form, "<CR>")
    S.wait(function() return last_given().tables == WEIGHT .. "=inline" end)
  end)

  -- ---- the next-step code action ----

  -- the code action the server offers in an aggregate's file for a generator with a root input,
  -- as the real server sends it
  local function step_action()
    return { { title = "Spellbook: Persistence for Workout", kind = "",
      command = { title = "Spellbook: Persistence for Workout", command = "spellbook.open",
        arguments = { "persistence", { root = "Workout" }, true } } } }
  end

  -- start on the aggregate's file, the server offering the step action there
  local function start_on_aggregate()
    start({ ["spellbook.generators"] = with_persistence, ["spellbook.form"] = persistence_form({ value = "" }) })
    local file = root .. "/src/features/workouts/domain/workout.rs"
    vim.fn.mkdir(vim.fs.dirname(file), "p")
    vim.fn.writefile({ "pub struct Workout {}" }, file)
    vim.fn.writefile({ vim.json.encode(step_action()) }, vim.env.FAKE_LSP_REPLIES .. "/textDocument_codeAction.json")
    vim.cmd.edit(file)
    S.wait(function() return vim.tbl_contains(vim.lsp.get_clients({ bufnr = 0 }), S.clients()[1]) end)
  end

  it("step_action_opens_the_window_with_the_root", function()
    start_on_aggregate()
    vim.lsp.buf.code_action({ apply = true })
    S.wait(function() local buf = pane("form"); return buf and line_of(buf, "Tables") ~= nil end)
    -- the form is the generator's, asked with the root as given; the server's own command is not sent
    assert.equals("Workout", last_given().root)
    assert.same({}, S.logged(log, "spellbook.open"))
    assert.truthy(line_of((pane("form")), "workouts"))
  end)

  it("step_action_on_a_narrow_screen_asks_the_prompts_with_the_root_filled", function()
    start_on_aggregate()
    vim.o.columns = 100
    vim.lsp.buf.code_action({ apply = true })
    S.wait(function() return #S.logged(log, "spellbook.plan") == 1 end)
    assert.is_nil(pane("form"))
    assert.equals("persistence", S.logged(log, "spellbook.plan")[1][1])
    assert.equals("Workout", S.logged(log, "spellbook.plan")[1][2].root)
  end)end)
