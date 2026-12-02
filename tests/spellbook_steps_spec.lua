-- A sequence's checklist (spellbook_steps.lua), drawn from canned `spellbook.steps` and
-- `spellbook.check` replies (tests/fixtures/spellbook_steps/*.json, the shapes of sorcerer's
-- slice 4a server).
local sorcerer = require("sorcerer")
local S = dofile("tests/support/spellbook.lua")
local steps = require("sorcerer.spellbook_steps")
local window = require("sorcerer.spellbook_window")

local COMMANDS = "spellbook.generators,spellbook.choices,spellbook.plan,spellbook.apply,spellbook.form,spellbook.steps,spellbook.check"

local function fixture(name)
  return vim.json.decode(table.concat(vim.fn.readfile("tests/fixtures/spellbook_steps/" .. name .. ".json"), "\n"))
end

local generators = {
  { id = "aggregate", name = "Aggregate", summary = "A domain type", inputs = {} },
  { id = "usecases", name = "Use cases", summary = "The use cases of a root", inputs = {} },
  { id = "aggregate-sequence", kind = "sequence", name = "Aggregate", summary = "An aggregate, step by step" },
}

local function text()
  return table.concat(steps.lines() or {}, "\n")
end

-- the row (1-based) of the checklist that holds TEXT
local function row_of(wanted)
  for i, line in ipairs(steps.lines() or {}) do
    if line:find(wanted, 1, true) then return i end
  end
end

describe("sorcerer.spellbook_steps", function()
  local root, log, messages, notify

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
    require("sorcerer.spellbook_recent").file = vim.fn.tempname()
    root = S.project()
    messages, notify = {}, vim.notify
    vim.notify = function(msg) table.insert(messages, msg) end
  end)

  after_each(function()
    vim.notify = notify
    vim.env.FAKE_LSP_NAME, vim.env.FAKE_LSP_REPLIES, vim.env.FAKE_LSP_COMMANDS = nil, nil, nil
    steps.close()
    window.close()
    S.close_floats()
    S.stop_all()
  end)

  local function start(commands)
    S.replies(vim.tbl_extend("force", {
      ["spellbook.generators"] = generators, ["spellbook.steps"] = fixture("steps"),
    }, commands or {}))
    sorcerer.setup({ scry = { enabled = false }, spellbook = { enabled = true, cmd = { S.fake, "lsp" } } })
    vim.cmd.edit(root .. "/src/b.py")
    S.wait(function() return #S.clients() == 1 and S.clients()[1].initialized end)
  end

  local function open_checklist()
    steps.open(S.clients()[1], { sequence = "aggregate", root = "Workout" })
    S.wait(function() return steps.lines() ~= nil end)
  end

  it("two_roots_of_one_name_are_sent_with_their_feature", function()
    local roots = { { name = "Workout", feature = "workouts" }, { name = "Workout", feature = "archive" },
      { name = "Exercise", feature = "exercises" } }
    assert.equals("archive::Workout", steps.root_key(roots, roots[2]))
    assert.equals("Exercise", steps.root_key(roots, roots[3]))
  end)

  it("a_check_already_running_is_shown_as_sent", function()
    start({ ["spellbook.check"] = fixture("check_running") })
    open_checklist()
    local buf, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("Use cases"), 0 })
    S.press(buf, "r")
    local sentence = fixture("check_running").stop
    S.wait(function() return text():find(sentence, 1, true) ~= nil end)
  end)

  it("a_problem_is_shown_as_sent", function()
    start({ ["spellbook.check"] = fixture("check_problem") })
    open_checklist()
    local buf, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("Use cases"), 0 })
    S.press(buf, "r")
    S.wait(function() return text():find("files changed while the check ran (stow/workout.txt): run it again", 1, true) ~= nil end)
  end)

  it("picker_lists_sequences", function()
    start({ ["spellbook.form"] = {} })
    vim.cmd("Spellbook new")
    S.wait(function()
      for _, win in ipairs(S.floats()) do
        if vim.b[vim.api.nvim_win_get_buf(win)].spellbook_pane == "generators" then
          return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), "\n"):find("aggregate-sequence", 1, true) ~= nil
        end
      end
    end)
    local buf
    for _, win in ipairs(S.floats()) do
      if vim.b[vim.api.nvim_win_get_buf(win)].spellbook_pane == "generators" then buf = vim.api.nvim_win_get_buf(win) end
    end
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "> sequence" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    -- the buffer holds no aggregate, so the server picks the root
    S.press(buf, "<CR>")
    S.wait(function() return steps.lines() ~= nil end)
    assert.same({ "aggregate-sequence" }, S.logged(log, "spellbook.steps")[1])
    assert.truthy(text():find("Domain model", 1, true))
    assert.equals(0, #S.logged(log, "spellbook.form"))
  end)

  it("checklist_draws_marks_lines_and_notes", function()
    start()
    open_checklist()
    local asked = S.logged(log, "spellbook.steps")[1]
    assert.equals("aggregate", asked[1])
    assert.truthy(text():find("Root  workouts · Workout", 1, true))
    assert.truthy(text():find("✔ 1  Domain model  workout.rs · Entry, Set · 2 methods", 1, true))
    assert.truthy(text():find("◐ 3  Use cases", 1, true))
    assert.truthy(text():find("○ 4  Routes and pages", 1, true))
    -- the notes sit under their step
    assert.is_true(row_of("log_set new") == row_of("Use cases") + 1)
    assert.is_true(row_of("check not run") == row_of("Use cases") + 2)
    assert.is_true(row_of("waits for step 3") == row_of("Routes and pages") + 1)
    assert.truthy(text():find("Enter step", 1, true))
  end)

  it("enter_opens_the_step_generator_with_the_root", function()
    start({ ["spellbook.form"] = {} })
    open_checklist()
    local _, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("Use cases"), 0 })
    S.press((steps.pane()), "<CR>")
    S.wait(function() return #S.logged(log, "spellbook.form") == 1 end)
    local asked = S.logged(log, "spellbook.form")[1]
    assert.equals("usecases", asked[1])
    assert.equals("Workout", asked[2].root)
    assert.is_nil(steps.lines())
  end)

  it("enter_on_a_note_opens_the_step_above", function()
    start({ ["spellbook.form"] = {} })
    open_checklist()
    local _, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("log_set new"), 0 })
    S.press((steps.pane()), "<CR>")
    S.wait(function() return #S.logged(log, "spellbook.form") == 1 end)
    assert.equals("usecases", S.logged(log, "spellbook.form")[1][1])
  end)

  it("waiting_step_cannot_be_opened", function()
    start({ ["spellbook.form"] = {} })
    open_checklist()
    local _, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("Routes and pages"), 0 })
    S.press((steps.pane()), "<CR>")
    assert.same({ "spellbook: waits for step 3" }, messages)
    assert.equals(0, #S.logged(log, "spellbook.form"))
    assert.truthy(steps.lines())
  end)

  it("a_done_step_is_neither_opened_nor_checked_and_says_so", function()
    start({ ["spellbook.form"] = {}, ["spellbook.check"] = fixture("check_passed") })
    open_checklist()
    local _, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("Domain model"), 0 })
    S.press((steps.pane()), "<CR>")
    S.press((steps.pane()), "r")
    local said = "spellbook: step 1, Domain model, is done and checked. Edit its files and it opens again."
    assert.same({ said, said }, messages)
    assert.equals(0, #S.logged(log, "spellbook.form"))
    assert.equals(0, #S.logged(log, "spellbook.check"))
    assert.truthy(steps.lines())
  end)

  it("a_checklist_with_every_step_done_says_so_and_offers_no_step_keys", function()
    local finished = fixture("steps")
    for _, step in ipairs(finished.steps) do step.status, step.mark, step.notes = "done", "✔", {} end
    start({ ["spellbook.steps"] = finished })
    open_checklist()
    assert.truthy(text():find("All 3 steps are done and checked: nothing left to do for Workout.", 1, true))
    assert.truthy(text():find(" R refresh · o other aggregate · Esc close ", 1, true))
    assert.is_nil(text():find("Enter step", 1, true))
  end)

  it("r_runs_the_check_and_redraws", function()
    start({ ["spellbook.check"] = fixture("check_passed") })
    open_checklist()
    local buf, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("Use cases"), 0 })
    S.press(buf, "r")
    -- until the server answers, the step's line says so
    assert.truthy(table.concat(steps.lines(), "\n"):find("Use cases  checking…", 1, true))
    S.wait(function() return #S.logged(log, "spellbook.check") == 1 end)
    assert.same({ "aggregate", "Workout", 3 }, S.logged(log, "spellbook.check")[1])
    S.wait(function() return steps.lines() and not text():find("checking…", 1, true) end)
    assert.truthy(text():find("check passed", 1, true))
    assert.is_nil(text():find("check not run", 1, true))
    assert.truthy(text():find("✔ 3  Use cases", 1, true))
  end)

  it("the_root_comes_from_the_aggregate_in_the_buffer", function()
    start()
    vim.fn.writefile({ "pub struct Exercise {", "}", "pub struct Workout {", "}" }, root .. "/src/b.py")
    vim.cmd("edit! " .. vim.fn.fnameescape(root .. "/src/b.py"))
    vim.api.nvim_win_set_cursor(0, { 3, 12 })
    steps.open(S.clients()[1], { sequence = "aggregate" })
    S.wait(function() return steps.lines() ~= nil end)
    assert.same({ "aggregate", "Workout" }, S.logged(log, "spellbook.steps")[1])
  end)

  it("r_checks_the_stale_earlier_steps_first", function()
    start({ ["spellbook.steps"] = fixture("steps_stale"), ["spellbook.check"] = fixture("check_passed") })
    open_checklist()
    local buf, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("Use cases"), 0 })
    S.press(buf, "r")
    S.wait(function() return #S.logged(log, "spellbook.check") == 2 end)
    assert.same({ "aggregate", "Workout", 1 }, S.logged(log, "spellbook.check")[1])
    assert.same({ "aggregate", "Workout", 3 }, S.logged(log, "spellbook.check")[2])
  end)

  it("r_stops_at_the_first_failure", function()
    start({ ["spellbook.steps"] = fixture("steps_stale"), ["spellbook.check"] = fixture("check_failed") })
    open_checklist()
    local buf, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("Use cases"), 0 })
    S.press(buf, "r")
    S.wait(function() return text():find("check failed: 1 test failed", 1, true) ~= nil end)
    vim.wait(300)
    assert.equals(1, #S.logged(log, "spellbook.check"))
  end)

  it("R_asks_the_steps_again", function()
    start()
    open_checklist()
    S.press((steps.pane()), "R")
    S.wait(function() return #S.logged(log, "spellbook.steps") == 2 and steps.lines() ~= nil end)
    assert.same({ "aggregate", "Workout" }, S.logged(log, "spellbook.steps")[2])
  end)

  it("failed_check_shows_the_output_tail", function()
    start({ ["spellbook.check"] = fixture("check_failed") })
    open_checklist()
    local buf, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("Use cases"), 0 })
    S.press(buf, "r")
    S.wait(function() return text():find("check failed: 1 test failed", 1, true) ~= nil end)
    local shown
    S.wait(function()
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        local b = vim.api.nvim_win_get_buf(w)
        local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
        if lines[2] == "test log_set ... FAILED" then shown = lines end
      end
      return shown ~= nil
    end)
    assert.same({ "running 2 tests", "test log_set ... FAILED", "test result: FAILED. 1 passed; 1 failed" }, shown)
  end)

  it("untrusted_check_line_says_how_to_trust", function()
    start({ ["spellbook.steps"] = fixture("steps_untrusted"), ["spellbook.check"] = fixture("check_untrusted") })
    open_checklist()
    local buf, win = steps.pane()
    vim.api.nvim_win_set_cursor(win, { row_of("Use cases"), 0 })
    S.press(buf, "r")
    local sentence = fixture("check_untrusted").stop
    S.wait(function() return text():find(sentence, 1, true) ~= nil end)
    assert.is_true(row_of(sentence) > row_of("Use cases"))
    assert.is_nil(text():find("checking…", 1, true))
  end)

  it("o_picks_another_root", function()
    start()
    open_checklist()
    -- the running fake reads its canned files afresh
    vim.fn.writefile({ vim.json.encode(fixture("steps_exercise")) },
      vim.env.FAKE_LSP_REPLIES .. "/workspace_executeCommand_spellbook.steps.json")
    local asked = S.pickers({ 2 })
    S.press((steps.pane()), "o")
    assert.equals("exercises · Exercise", asked.select[1].shown[2])
    S.wait(function() return #S.logged(log, "spellbook.steps") == 2 end)
    assert.same({ "aggregate", "Exercise" }, S.logged(log, "spellbook.steps")[2])
    S.wait(function() return steps.lines() ~= nil and text():find("Root  exercises · Exercise", 1, true) ~= nil end)
  end)

  it("a_clean_apply_from_the_checklist_checks_and_reopens", function()
    start({ ["spellbook.check"] = fixture("check_passed") })
    steps.after_apply(S.clients()[1], { sequence = "aggregate", root = "Workout", step = 3, trusted = true }, 0)
    S.wait(function() return steps.lines() ~= nil end)
    assert.same({ "aggregate", "Workout", 3 }, S.logged(log, "spellbook.check")[1])
    assert.truthy(text():find("check passed", 1, true))
  end)

  it("an_apply_with_holes_leaves_the_checklist_closed", function()
    start({ ["spellbook.check"] = fixture("check_passed") })
    steps.after_apply(S.clients()[1], { sequence = "aggregate", root = "Workout", step = 3, trusted = true }, 2)
    vim.wait(200)
    assert.is_nil(steps.lines())
    assert.equals(0, #S.logged(log, "spellbook.check"))
  end)

  it("an_untrusted_apply_reopens_without_a_check", function()
    start({ ["spellbook.steps"] = fixture("steps_untrusted") })
    steps.after_apply(S.clients()[1], { sequence = "aggregate", root = "Workout", step = 3, trusted = false }, 0)
    S.wait(function() return steps.lines() ~= nil end)
    assert.equals(0, #S.logged(log, "spellbook.check"))
  end)
end)
