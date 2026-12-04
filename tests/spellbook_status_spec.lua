-- The status buffer (spellbook_status.lua), drawn from canned `spellbook.status` replies
-- (tests/fixtures/status/*.json, written from the payload contract: the plugin draws what the
-- server sends and knows nothing of languages, generators or steps beyond it).
local sorcerer = require("sorcerer")
local S = dofile("tests/support/spellbook.lua")
local status = require("sorcerer.spellbook_status")
local holes = require("sorcerer.spellbook_holes")

local COMMANDS = "spellbook.generators,spellbook.choices,spellbook.plan,spellbook.apply,spellbook.form,spellbook.status,spellbook.check"

local function fixture(name)
  return vim.json.decode(table.concat(vim.fn.readfile("tests/fixtures/status/" .. name .. ".json"), "\n"), { luanil = { object = true } })
end

local generators = {
  { id = "usecases", name = "Use cases", summary = "The use cases of a root", inputs = {} },
  { id = "aggregate-root", name = "Aggregate root", summary = "A new root", inputs = {} },
  { id = "aggregate-sequence", kind = "sequence", name = "Aggregate", summary = "An aggregate, step by step" },
}

local KEY_LINE = "  ⏎ open   r check   s switch   n new Aggregate root   R refresh   q close"

local function text()
  return table.concat(status.lines() or {}, "\n")
end

-- the row (1-based) of the status that holds TEXT
local function row_of(wanted)
  for i, line in ipairs(status.lines() or {}) do
    if line:find(wanted, 1, true) then return i end
  end
end

-- the step NUMBER of a payload's only flow
local function step_of(payload, number)
  for _, step in ipairs(payload.flows[1].steps) do
    if step.number == number then return step end
  end
end

describe("status buffer", function()
  local root, log, messages, notify, work_win

  before_each(function()
    S.stop_all()
    S.close_floats()
    status.close()
    vim.cmd("silent! %bwipeout!")
    vim.cmd("silent! only")
    vim.o.columns, vim.o.lines = 160, 50
    log = vim.fn.tempname()
    vim.env.FAKE_LSP_LOG = log
    vim.env.FAKE_LSP_NAME = "spellbook"
    vim.env.FAKE_LSP_COMMANDS = COMMANDS
    status.debounce_ms = 20
    require("sorcerer.spellbook_recent").file = vim.fn.tempname()
    root = S.project()
    messages, notify = {}, vim.notify
    vim.notify = function(msg) table.insert(messages, msg) end
  end)

  after_each(function()
    vim.notify = notify
    vim.env.FAKE_LSP_NAME, vim.env.FAKE_LSP_REPLIES, vim.env.FAKE_LSP_COMMANDS = nil, nil, nil
    status.close()
    require("sorcerer.spellbook_window").close()
    S.close_floats()
    S.stop_all()
  end)

  -- Start the server on a project with the canned REPLIES (over a Workout status); FILES are
  -- the fake's case files.
  local function start(replies, files, setup)
    S.replies(vim.tbl_extend("force", {
      ["spellbook.generators"] = generators, ["spellbook.status"] = fixture("workout"),
    }, replies or {}), files)
    sorcerer.setup(vim.tbl_deep_extend("force", { scry = { enabled = false }, spellbook = { enabled = true, cmd = { S.fake, "lsp" } } }, setup or {}))
    vim.cmd.edit(root .. "/src/b.py")
    work_win = vim.api.nvim_get_current_win()
    S.wait(function() return #S.clients() == 1 and S.clients()[1].initialized end)
  end

  local function open_status(o)
    status.open(S.clients()[1], o or {})
    S.wait(function() return status.lines() ~= nil and #status.lines() > 1 end)
  end

  -- the fake reads its canned files afresh: replace the reply of COMMAND
  local function reply(command, value)
    vim.fn.writefile({ vim.json.encode(value) }, vim.env.FAKE_LSP_REPLIES .. "/workspace_executeCommand_" .. command .. ".json")
  end

  local function cursor_on(wanted)
    local _, win = status.pane()
    vim.api.nvim_win_set_cursor(win, { row_of(wanted), 0 })
  end

  -- press KEY in the status window itself (S.press would put the cursor back where it was)
  local function press(key)
    local _, win = status.pane()
    vim.api.nvim_set_current_win(win)
    vim.fn.maparg(key, "n", false, true).callback()
  end

  it("opens a bottom split, 15 lines, named spellbook://status, read-only, unlisted", function()
    start()
    open_status()
    local buf, win = status.pane()
    assert.equals("", vim.api.nvim_win_get_config(win).relative)
    assert.equals(15, vim.api.nvim_win_get_height(win))
    assert.equals(vim.o.columns, vim.api.nvim_win_get_width(win))
    assert.is_true(vim.api.nvim_buf_get_name(buf):find("spellbook://status", 1, true) ~= nil)
    assert.is_false(vim.bo[buf].modifiable)
    assert.is_false(vim.bo[buf].buflisted)
    assert.equals("nofile", vim.bo[buf].buftype)
    assert.equals(win, vim.api.nvim_get_current_win())
    assert.is_true(vim.fn.win_screenpos(win)[1] > vim.fn.win_screenpos(work_win)[1])
  end)

  it("opens where the setting says", function()
    start(nil, nil, { spellbook = { status = { position = "right", size = 60 } } })
    open_status()
    local _, win = status.pane()
    assert.equals(60, vim.api.nvim_win_get_width(win))
    assert.is_true(vim.fn.win_screenpos(win)[2] > vim.fn.win_screenpos(work_win)[2])
    status.close()
    sorcerer.setup({ scry = { enabled = false }, spellbook = { enabled = true, cmd = { S.fake, "lsp" }, status = { position = "tab" } } })
    open_status()
    assert.equals(2, #vim.api.nvim_list_tabpages())
    vim.cmd("tabclose")
  end)

  it("moves to the window that already shows it", function()
    start()
    open_status()
    local _, win = status.pane()
    vim.api.nvim_set_current_win(work_win)
    status.open(S.clients()[1], {})
    S.wait(function() return vim.api.nvim_get_current_win() == win end)
    assert.equals(2, #vim.api.nvim_tabpage_list_wins(0))
  end)

  it("draws the server's lines", function()
    start()
    open_status()
    local lines = status.lines()
    local _, win = status.pane()
    assert.is_true(vim.startswith(lines[1], "workouts · Workout"))
    assert.is_true(vim.endswith(lines[1], "2 of 4 steps done"))
    assert.equals(vim.api.nvim_win_get_width(win), vim.fn.strdisplaywidth(lines[1]))
    assert.truthy(text():find("✔ 1  Domain model", 1, true))
    assert.truthy(text():find("workout.rs · workout_test.rs", 1, true))
    assert.truthy(text():find("◐ 3  Use cases", 1, true))
    assert.truthy(text():find("○ 4  Routes and pages", 1, true))
    -- the notes, then the holes, sit under their step, indented
    assert.equals(row_of("Use cases") + 1, row_of("check not run"))
    assert.equals(row_of("Use cases") + 2, row_of("refuse_log_set  a.py:1"))
    assert.equals(row_of("Use cases") + 3, row_of("refuse_add_entry  b.py:1"))
    assert.is_true(vim.startswith(lines[row_of("refuse_log_set")], "         "))
    assert.equals(row_of("Routes and pages") + 1, row_of("waits for step 3"))
    assert.equals(KEY_LINE, lines[#lines])
  end)

  it("asks the server for the file it is run from", function()
    start()
    open_status({ file = root .. "/src/b.py" })
    local asked = S.logged(log, "spellbook.status")[1]
    assert.equals(vim.NIL, asked[1])
    assert.equals(root .. "/src/b.py", asked[2])
  end)

  it("the key line has no n when the payload has no start", function()
    local payload = fixture("workout")
    payload.start = nil
    start({ ["spellbook.status"] = payload })
    open_status()
    local lines = status.lines()
    assert.equals("  ⏎ open   r check   s switch   R refresh   q close", lines[#lines])
    press("n")
    vim.wait(100)
    assert.equals(0, #S.logged(log, "spellbook.form"))
  end)

  it("Enter on a step does its enter: a form opens the window with the root given", function()
    start({ ["spellbook.form"] = {} })
    open_status()
    cursor_on("Use cases")
    press("<CR>")
    S.wait(function() return #S.logged(log, "spellbook.form") == 1 end)
    local asked = S.logged(log, "spellbook.form")[1]
    assert.equals("usecases", asked[1])
    assert.equals("Workout", asked[2].root)
    assert.is_not_nil(status.lines())
  end)

  it("Enter on a step does its enter: a file opens in the work window, a say is said", function()
    local payload = fixture("workout")
    step_of(payload, 1).enter = { file = { path = "src/a.py", line = 2 } }
    start({ ["spellbook.status"] = payload })
    open_status()
    cursor_on("Domain model")
    press("<CR>")
    S.wait(function() return vim.api.nvim_buf_get_name(0) == root .. "/src/a.py" end)
    assert.equals(work_win, vim.api.nvim_get_current_win())
    assert.equals(2, vim.api.nvim_win_get_cursor(0)[1])
    local _, win = status.pane()
    vim.api.nvim_set_current_win(win)
    cursor_on("Persistence")
    press("<CR>")
    assert.same({ "Persistence is done and checked." }, messages)
  end)

  it("Enter on a hole opens its file at line and column in the work window and starts the hole session", function()
    start()
    open_status()
    cursor_on("refuse_log_set")
    press("<CR>")
    S.wait(function() return vim.api.nvim_buf_get_name(0) == root .. "/src/a.py" end)
    assert.equals(work_win, vim.api.nvim_get_current_win())
    assert.is_true(holes.active(vim.api.nvim_get_current_buf()))
    holes.stop(vim.api.nvim_get_current_buf())
  end)

  it("a hole's placeholder runs to its end_column", function()
    start()
    open_status()
    local buf = vim.fn.bufadd(root .. "/src/a.py")
    vim.fn.bufload(buf)
    cursor_on("refuse_log_set")
    press("<CR>")
    S.wait(function() return holes.active(buf) end)
    local mark = vim.api.nvim_buf_get_extmarks(buf, holes.ns, 0, -1, { details = true })[1]
    assert.same({ 0, 4, 5 }, { mark[2], mark[3], mark[4].end_col })
    holes.stop(buf)
  end)

  it("a hole with no end_column runs to the end of the mark the server drew there", function()
    local payload = fixture("workout")
    step_of(payload, 3).holes[1].end_column = nil
    start({ ["spellbook.status"] = payload })
    open_status()
    local buf = vim.fn.bufadd(root .. "/src/a.py")
    vim.fn.bufload(buf)
    vim.diagnostic.set(vim.api.nvim_create_namespace("status_spec"), buf, {
      { lnum = 0, col = 4, end_lnum = 0, end_col = 5, message = "hole", source = "spellbook" },
    })
    cursor_on("refuse_log_set")
    press("<CR>")
    S.wait(function() return holes.active(buf) end)
    local mark = vim.api.nvim_buf_get_extmarks(buf, holes.ns, 0, -1, { details = true })[1]
    assert.same({ 0, 4, 5 }, { mark[2], mark[3], mark[4].end_col })
    holes.stop(buf)
  end)

  it("r on a hole line checks its step, earlier stale steps first, stops at the first failure", function()
    local stale = fixture("workout")
    step_of(stale, 2).check = { state = "files changed", command = "cargo test persistence" }
    step_of(stale, 2).status, step_of(stale, 2).mark = "partial", "◐"
    start({ ["spellbook.status"] = stale, ["spellbook.check"] = { trusted = true } })
    open_status()
    -- the first check passes, so the second runs too
    cursor_on("refuse_log_set")
    press("r")
    S.wait(function() return #S.logged(log, "spellbook.check") == 2 end)
    assert.same({ "aggregate", "Workout", 2 }, S.logged(log, "spellbook.check")[1])
    assert.same({ "aggregate", "Workout", 3 }, S.logged(log, "spellbook.check")[2])
    S.wait(function() return status.lines() and not text():find("checking…", 1, true) end)
    -- a failure of step 2 ends the run
    local failed = vim.deepcopy(stale)
    step_of(failed, 2).check = { state = "failed", command = "cargo test persistence" }
    reply("spellbook.status", failed)
    reply("spellbook.check", { output_tail = { "running 2 tests", "test rows ... FAILED" } })
    local asked = #S.logged(log, "spellbook.status")
    press("R")
    S.wait(function() return #S.logged(log, "spellbook.status") == asked + 1 end)
    cursor_on("refuse_log_set")
    press("r")
    S.wait(function() return text():find("test rows ... FAILED", 1, true) ~= nil end)
    vim.wait(200)
    assert.equals(3, #S.logged(log, "spellbook.check"))
  end)

  it("a running check says checking… on its step", function()
    start({ ["spellbook.check"] = { trusted = true } })
    open_status()
    cursor_on("Use cases")
    press("r")
    assert.truthy(status.lines()[row_of("Use cases")]:find("checking…", 1, true))
    S.wait(function() return #S.logged(log, "spellbook.check") == 1 end)
    S.wait(function() return not text():find("checking…", 1, true) end)
  end)

  it("a failed check's last lines are drawn dimmed under the step until it is checked again", function()
    local output = {}
    for i = 1, 50 do output[i] = "output line " .. i end
    local failed = fixture("workout")
    step_of(failed, 3).check = { state = "failed", command = "cargo test usecases" }
    start({ ["spellbook.check"] = { output_tail = output } })
    open_status()
    reply("spellbook.status", failed)
    cursor_on("Use cases")
    press("r")
    S.wait(function() return text():find("output line 50", 1, true) ~= nil end)
    -- at most 40 lines, the last ones
    assert.is_nil(text():find("output line 10\n", 1, true))
    assert.truthy(text():find("output line 11", 1, true))
    local buf = status.pane()
    local dim = false
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, status.ns, 0, -1, { details = true })) do
      if mark[2] == row_of("output line 50") - 1 and mark[4].line_hl_group == "Comment" then dim = true end
    end
    assert.is_true(dim)
    -- it stays through a redraw, and goes when the step is checked again
    press("R")
    S.wait(function() return #S.logged(log, "spellbook.status") == 3 end)
    assert.truthy(text():find("output line 50", 1, true))
    reply("spellbook.status", fixture("workout"))
    reply("spellbook.check", { trusted = true })
    cursor_on("Use cases")
    press("r")
    S.wait(function() return #S.logged(log, "spellbook.check") == 2 end)
    S.wait(function() return status.lines() and not text():find("output line 50", 1, true) end)
  end)

  it("a problem or a refusal the check answers is shown under the step", function()
    start({ ["spellbook.check"] = { stop = "this project is not trusted: run `spellbook trust`" } })
    open_status()
    cursor_on("Use cases")
    press("r")
    S.wait(function() return text():find("run `spellbook trust`", 1, true) ~= nil end)
    assert.is_true(row_of("run `spellbook trust`") > row_of("Use cases"))
    assert.is_nil(text():find("checking…", 1, true))
  end)

  it("s offers every root with mark, label and progress", function()
    start(nil, { ["spellbook_status_by_root.json"] = { Routine = fixture("routine") } })
    open_status()
    local asked = S.pickers({ 2 })
    press("s")
    assert.same({
      "◐ workouts · Workout  2 of 4 · step 3: check not run",
      "◐ workouts · Routine  0 of 4 · step 1: check not run",
      "✔ workouts · Exercise  done",
    }, asked.select[1].shown)
    S.wait(function() return text():find("workouts · Routine", 1, true) ~= nil end)
    assert.same("Routine", S.logged(log, "spellbook.status")[2][1])
  end)

  it("two roots of one name are sent with their feature", function()
    local roots = { { name = "Workout", feature = "workouts" }, { name = "Workout", feature = "archive" },
      { name = "Exercise", feature = "exercises" } }
    assert.equals("archive::Workout", status.root_key(roots, roots[2]))
    assert.equals("Exercise", status.root_key(roots, roots[3]))
  end)

  it("redraw keeps the root and the step under the cursor", function()
    local longer = fixture("workout")
    step_of(longer, 1).notes = { "a note that moves the rows down" }
    -- the server's own choice is Routine; asked for Workout it answers `longer`
    start({ ["spellbook.status"] = fixture("routine") }, { ["spellbook_status_by_root.json"] = { Workout = fixture("workout") } })
    open_status({ root = "Workout" })
    vim.fn.writefile({ vim.json.encode({ Workout = longer }) }, vim.env.FAKE_LSP_REPLIES .. "/spellbook_status_by_root.json")
    cursor_on("Use cases")
    local before = row_of("Use cases")
    vim.api.nvim_set_current_win(work_win)
    vim.cmd("normal! Ax")
    vim.cmd("write")
    S.wait(function() return #S.logged(log, "spellbook.status") >= 2 end)
    S.wait(function() return row_of("Use cases") == before + 1 end)
    assert.truthy(text():find("workouts · Workout", 1, true))
    assert.is_nil(text():find("workouts · Routine  ", 1, true))
    assert.same("Workout", S.logged(log, "spellbook.status")[2][1])
    local _, win = status.pane()
    assert.equals(row_of("Use cases"), vim.api.nvim_win_get_cursor(win)[1])
  end)

  it("a redraw keeps the header in view when the buffer fits", function()
    start()
    open_status()
    local _, win = status.pane()
    vim.api.nvim_win_call(win, function() vim.fn.winrestview({ topline = 4 }) end)
    cursor_on("Use cases")
    local asked = #S.logged(log, "spellbook.status")
    press("R")
    S.wait(function() return #S.logged(log, "spellbook.status") == asked + 1 end)
    vim.wait(100)
    assert.equals(1, vim.fn.getwininfo(win)[1].topline)
    assert.equals(row_of("Use cases"), vim.api.nvim_win_get_cursor(win)[1])
  end)

  it("redraws when the cursor enters the status window and on R", function()
    start()
    open_status()
    local _, win = status.pane()
    vim.api.nvim_set_current_win(work_win)
    vim.api.nvim_set_current_win(win)
    S.wait(function() return #S.logged(log, "spellbook.status") == 2 end)
    press("R")
    S.wait(function() return #S.logged(log, "spellbook.status") == 3 end)
  end)

  it("the command from another root's file switches to it", function()
    start(nil, { ["spellbook_status_by_file.json"] = { ["b.py"] = fixture("routine") } })
    vim.cmd("Spellbook status")
    S.wait(function() return status.lines() ~= nil and text():find("workouts · Routine", 1, true) ~= nil end)
    assert.equals(root .. "/src/b.py", S.logged(log, "spellbook.status")[1][2])
    -- from the status buffer itself the root is kept
    vim.cmd("Spellbook status")
    S.wait(function() return #S.logged(log, "spellbook.status") == 2 end)
    assert.equals("Routine", S.logged(log, "spellbook.status")[2][1])
  end)

  it(":Spellbook status Root names the root", function()
    start()
    vim.cmd("Spellbook status Exercise")
    S.wait(function() return #S.logged(log, "spellbook.status") == 1 end)
    assert.equals("Exercise", S.logged(log, "spellbook.status")[1][1])
  end)

  it("q closes the window and keeps the buffer", function()
    start()
    open_status()
    local buf, win = status.pane()
    press("q")
    assert.is_false(vim.api.nvim_win_is_valid(win))
    assert.is_true(vim.api.nvim_buf_is_valid(buf))
    vim.cmd("Spellbook status")
    S.wait(function() return status.lines() ~= nil and select(2, status.pane()) ~= nil end)
    assert.equals(buf, (status.pane()))
  end)

  it("n opens the form of the start generator", function()
    start({ ["spellbook.form"] = {} })
    open_status()
    press("n")
    S.wait(function() return #S.logged(log, "spellbook.form") == 1 end)
    assert.equals("aggregate-root", S.logged(log, "spellbook.form")[1][1])
  end)

  it("after an apply started here focus returns to the status on the applied step's first hole", function()
    start()
    open_status()
    vim.api.nvim_set_current_win(work_win)
    status.after_apply(S.clients()[1], { from = { root = "Workout", flow = "aggregate", step = 3, trusted = true }, holes_left = 2 })
    -- Three asks reach the server (entering the status window redraws it, then the open asks), so a
    -- poll that waits for exactly 2 can miss it; the cursor waits below are the real condition.
    S.wait(function() return #S.logged(log, "spellbook.status") >= 2 end)
    local _, win = status.pane()
    S.wait(function() return vim.api.nvim_get_current_win() == win and row_of("refuse_log_set") ~= nil end)
    S.wait(function() return vim.api.nvim_win_get_cursor(win)[1] == row_of("refuse_log_set") end)
    vim.wait(150)
    assert.equals(row_of("refuse_log_set"), vim.api.nvim_win_get_cursor(win)[1])
    assert.equals(0, #S.logged(log, "spellbook.check"))
  end)

  it("after a clean apply started here, a trusted project is checked at once", function()
    local clean = fixture("workout")
    step_of(clean, 3).holes = {}
    start({ ["spellbook.status"] = clean, ["spellbook.check"] = { trusted = true } })
    open_status()
    status.after_apply(S.clients()[1], { from = { root = "Workout", flow = "aggregate", step = 3, trusted = true }, holes_left = 0 })
    S.wait(function() return #S.logged(log, "spellbook.check") == 1 end)
    assert.same({ "aggregate", "Workout", 3 }, S.logged(log, "spellbook.check")[1])
    local _, win = status.pane()
    S.wait(function() return vim.api.nvim_get_current_win() == win and vim.api.nvim_win_get_cursor(win)[1] == row_of("Use cases") end)
  end)

  it("after an apply that wrote a new root, the status is asked with the first file written", function()
    start()
    status.after_apply(S.clients()[1], { from = { start = true }, wrote = "src/a.py" })
    S.wait(function() return status.lines() ~= nil and #S.logged(log, "spellbook.status") == 1 end)
    assert.same({ vim.NIL, "src/a.py" }, S.logged(log, "spellbook.status")[1])
  end)

  it("an apply started elsewhere only redraws", function()
    start({ ["spellbook.check"] = { trusted = true } })
    open_status()
    vim.api.nvim_set_current_win(work_win)
    status.after_apply(S.clients()[1], { holes_left = 0 })
    S.wait(function() return #S.logged(log, "spellbook.status") == 2 end)
    vim.wait(100)
    assert.equals(work_win, vim.api.nvim_get_current_win())
    assert.equals(0, #S.logged(log, "spellbook.check"))
  end)

  it("an apply started here opens no file and starts no hole session", function()
    local plan = { id = "pl01", generator = "usecases", inputs = {}, holes = {}, files = {} }
    start({
      ["spellbook.plan"] = plan,
      ["spellbook.apply"] = {
        written = { "src/c.py" }, changed = {}, saved_to_disk = {}, skipped = {},
        holes = { { source = "placeholder", name = "refuse_log_set" } },
        first = { file = "src/a.py", line = 1 },
        stops = { { file = "src/a.py", name = "refuse_log_set", kind = "block", instruction = "x",
          range = { start = { line = 0, character = 4 }, ["end"] = { line = 0, character = 5 } } } },
      },
    })
    open_status()
    require("sorcerer.spellbook").apply_generation(S.clients()[1], plan, nil,
      { root = "Workout", flow = "aggregate", step = 3, trusted = true })
    S.wait(function() return #S.logged(log, "spellbook.status") == 2 end)
    assert.same({ "pl01", { open_first_hole = false } }, S.logged(log, "spellbook.apply")[1])
    local _, win = status.pane()
    vim.wait(300)
    assert.equals(win, vim.api.nvim_get_current_win())
    assert.is_false(holes.active(vim.api.nvim_win_get_buf(work_win)))
    assert.not_equals(root .. "/src/a.py", vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(work_win)))
    assert.equals(row_of("refuse_log_set"), vim.api.nvim_win_get_cursor(win)[1])
  end)

  it("draws a done root", function()
    start({ ["spellbook.status"] = fixture("done") })
    open_status()
    local lines = status.lines()
    assert.truthy(lines[1]:find("All 4 steps are done and checked: nothing left to do for Exercise.", 1, true))
    assert.equals("  s switch   n new Aggregate root   R refresh   q close", lines[#lines])
    cursor_on("Persistence")
    press("<CR>")
    assert.same({ "Persistence is done and checked." }, messages)
  end)

  it("draws an empty project", function()
    start({ ["spellbook.status"] = fixture("empty") })
    open_status()
    assert.truthy(text():find("This project has no aggregate root yet", 1, true))
    local lines = status.lines()
    assert.equals("  n new Aggregate root   R refresh   q close", lines[#lines])
    press("<CR>")
    press("r")
    press("s")
    assert.same({}, messages)
  end)

  it("says a problem about the root as a whole", function()
    local broken = fixture("workout")
    broken.problem = "workout.rs does not read as an aggregate: it holds two roots"
    start({ ["spellbook.status"] = broken })
    open_status()
    assert.truthy(text():find("workout.rs does not read as an aggregate: it holds two roots", 1, true))
  end)

  it(":Spellbook new lists no sequence row, even from an older server", function()
    start({ ["spellbook.form"] = {} })
    vim.cmd("Spellbook new")
    local buf
    S.wait(function()
      for _, win in ipairs(S.floats()) do
        if vim.b[vim.api.nvim_win_get_buf(win)].spellbook_pane == "generators" then buf = vim.api.nvim_win_get_buf(win) end
      end
      return buf ~= nil and table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):find("usecases", 1, true) ~= nil
    end)
    local listed = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    assert.truthy(listed:find("usecases", 1, true))
    assert.is_nil(listed:find("aggregate-sequence", 1, true))
    assert.is_nil(listed:find("step by step", 1, true))
    require("sorcerer.spellbook_window").close()
    -- the narrow screen's prompt chain
    vim.o.columns = 80
    local asked = S.pickers({ false })
    vim.cmd("Spellbook new")
    S.wait(function() return #asked.select == 1 end)
    for _, item in ipairs(asked.select[1].items) do assert.not_equals("sequence", item.kind) end
  end)
end)
