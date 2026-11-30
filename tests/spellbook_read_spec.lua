-- What spellbook read in an aggregate, as a float: the `spellbook.model` command (the code action
-- and `:Spellbook model`), against the fake server.
local sorcerer = require("sorcerer")
local S = dofile("tests/support/spellbook.lua")

local FILE = "src/features/workouts/domain/workout.rs"
local MODEL = "spellbook.model"
local COMMANDS = "spellbook.generators,spellbook.choices,spellbook.plan,spellbook.apply,spellbook.form,spellbook.model"

local screen = {
  "Root        Workout                 " .. FILE,
  "  fields    performed_on: time::Date, notes: Option<String>",
  "  owner     owner → User",
  "  owns      entries: many Entry (ordered)",
  "              refers exercise → Exercise   (exercises · not generated yet)",
  "  methods   add_entry(exercise)   log_set(entry, reps, weight)",
}

local function read_reply(problems)
  return { aggregate = { name = "Workout", feature = "workouts", file = FILE }, lines = screen, problems = problems or {} }
end

-- the code action the server offers in FILE, as the real server sends it
local function action(title)
  return { { title = title, kind = "", command = { title = title, command = MODEL, arguments = { FILE, true } } } }
end

describe("spellbook: what I read", function()
  local root, log, notes, notify

  -- start spellbook on FILE of a fresh project; REPLIES are the canned commands, ACTIONS the code
  -- actions the server offers in the file
  local function start(replies, actions)
    S.replies(replies)
    vim.fn.writefile({ vim.json.encode(actions or action("Spellbook: what I read in Workout")) }, vim.env.FAKE_LSP_REPLIES .. "/textDocument_codeAction.json")
    sorcerer.setup({ scry = { enabled = false }, spellbook = { enabled = true, cmd = { S.fake, "lsp" } } })
    vim.fn.mkdir(root .. "/src/features/workouts/domain", "p")
    vim.fn.writefile({ "pub struct Workout {}" }, root .. "/" .. FILE)
    vim.cmd.edit(root .. "/" .. FILE)
    S.wait(function() return #S.clients() == 1 and S.clients()[1].initialized end)
    S.wait(function() return vim.tbl_contains(vim.lsp.get_clients({ bufnr = 0 }), S.clients()[1]) end)
  end

  -- the read-back float: its buffer and window
  local function the_float()
    local buf, win
    S.wait(function()
      for _, w in ipairs(S.floats()) do
        local b = vim.api.nvim_win_get_buf(w)
        if vim.b[b].spellbook_read then buf, win = b, w end
      end
      return buf ~= nil
    end)
    return buf, win
  end

  local function said(pattern)
    for _, n in ipairs(notes) do
      if n.msg:find(pattern, 1, true) then return n end
    end
  end

  before_each(function()
    S.stop_all()
    vim.cmd("silent! %bwipeout!")
    S.close_floats()
    root = S.project()
    log = vim.fn.tempname()
    vim.env.FAKE_LSP_LOG = log
    vim.env.FAKE_LSP_NAME = "spellbook"
    vim.env.FAKE_LSP_COMMANDS = COMMANDS
    notes = {}
    notify = vim.notify
    vim.notify = function(msg, level) table.insert(notes, { msg = msg, level = level }) end
  end)

  after_each(function()
    vim.notify = notify
    vim.env.FAKE_LSP_NAME, vim.env.FAKE_LSP_COMMANDS, vim.env.FAKE_LSP_REPLIES = nil, nil, nil
    S.close_floats()
  end)

  it("model_action_draws_the_screen", function()
    start({ [MODEL] = read_reply() })
    vim.lsp.buf.code_action({ apply = true })
    local buf, win = the_float()
    assert.same(screen, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    local title = vim.api.nvim_win_get_config(win).title
    assert.equals(" spellbook: what I read in Workout ", type(title) == "table" and title[1][1] or title)
    -- the editor draws the screen itself: asked with show = false, or the server also sends a message
    assert.same({ { FILE, false } }, S.logged(log, MODEL))
    assert.is_false(vim.bo[buf].modifiable)
  end)

  it("model_action_draws_the_problems_below_the_screen", function()
    local problem = "Workout.entries: write Vec<Entry>: an empty list already says there are none"
    start({ [MODEL] = read_reply({ problem }) })
    vim.lsp.buf.code_action({ apply = true })
    local lines = vim.api.nvim_buf_get_lines(the_float(), 0, -1, false)
    assert.same({ "", "problems:", "  " .. problem }, vim.list_slice(lines, #screen + 1))
  end)

  it("model_action_on_a_file_that_is_not_an_aggregate_says_why", function()
    local why = "holds two roots, Workout and Plan: keep one aggregate per file"
    start({ [MODEL] = { not_aggregate = why, path = FILE } }, action("Spellbook: why workout.rs is not read as an aggregate"))
    vim.lsp.buf.code_action({ apply = true })
    S.wait(function() return said(why) end)
    assert.same({}, S.floats())
    assert.equals(vim.log.levels.INFO, said(why).level)
  end)

  it("a_stop_is_said_as_a_warning", function()
    local stop = "this project has no .sorcerer/spellbook/model.toml: the pack declares where aggregates live"
    start({ [MODEL] = { stop = stop } })
    vim.cmd("Spellbook model")
    S.wait(function() return said(stop) end)
    assert.same({}, S.floats())
    assert.equals(vim.log.levels.WARN, said(stop).level)
  end)

  it("spellbook_model_command_reads_the_current_file", function()
    start({ [MODEL] = read_reply() })
    vim.cmd("Spellbook model")
    assert.same(screen, vim.api.nvim_buf_get_lines(the_float(), 0, -1, false))
    -- the project-relative path, with `/`
    assert.same({ { FILE, false } }, S.logged(log, MODEL))
  end)

  it("spellbook_model_command_by_name", function()
    start({ [MODEL] = { stop = "wrong reply" }, [MODEL .. "_Workout"] = read_reply() })
    vim.cmd("Spellbook model Workout")
    local buf = the_float()
    assert.same(screen, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    S.press(buf, "q")
    assert.same({ { "Workout", false } }, S.logged(log, MODEL))
    vim.cmd("Spellbook model workouts::Workout")
    S.wait(function() return #S.logged(log, MODEL) == 2 end)
    assert.same({ "workouts::Workout", false }, S.logged(log, MODEL)[2])
  end)

  it("the_float_closes_on_q_and_on_esc", function()
    start({ [MODEL] = read_reply() })
    vim.cmd("Spellbook model")
    local buf, win = the_float()
    S.press(buf, "q")
    assert.is_false(vim.api.nvim_win_is_valid(win))
    vim.cmd("Spellbook model")
    local again, window = the_float()
    S.press(again, "<Esc>")
    assert.is_false(vim.api.nvim_win_is_valid(window))
  end)
end)
