-- The next step from code: the handler of `spellbook.next` (the lens, the first code action and
-- `<leader>mbn`), what each kind of `next.do` does, the check after an apply that left holes,
-- the lens switched on, and the plan's notes. Replies are canned (tests/fake-lsp); nothing here
-- calls a model.
local sorcerer = require("sorcerer")
local S = dofile("tests/support/spellbook.lua")
local keys = require("sorcerer.keys")
local next_step = require("sorcerer.spellbook_next")

local COMMANDS = "spellbook.generators,spellbook.choices,spellbook.plan,spellbook.apply,spellbook.form,spellbook.status,spellbook.check,spellbook.next,spellbook.open"

-- a status whose next step is DO, with one flow of three steps (the second is the one asked)
local function status(next_do, over)
  return vim.tbl_extend("force", {
    root = "Workout", feature = "workouts", label = "workouts · Workout", headline = "1 of 3 steps done",
    done = false, trusted = true, roots = {},
    flows = { {
      id = "aggregate", name = "Aggregate", input = "root",
      steps = {
        { number = 1, name = "Domain model", status = "done", mark = "✔", line = "workout.rs", notes = {}, holes = {},
          enter = { say = "Domain model is done and checked." } },
        { number = 2, name = "Persistence", status = "partial", mark = "◐", line = "workout_repo.rs", notes = {}, holes = {},
          enter = { form = { generator = "persistence", given = { root = "Workout" } } } },
        { number = 3, name = "Routes", status = "waits", mark = "○", line = "", notes = {}, holes = {},
          enter = { say = "Routes waits for step 2." } },
      },
    } },
    next = { text = "Aggregate: step 2 of 3 · next: Persistence", ["do"] = next_do },
  }, over or {})
end

-- the status the fake answers from now on, written into the directory it reads
local function now_says(payload)
  vim.fn.writefile({ vim.json.encode(payload) }, vim.env.FAKE_LSP_REPLIES .. "/workspace_executeCommand_spellbook.status.json")
end

-- PAYLOAD with HOLES (`{ file, line, column }`) listed under its step NUMBER
local function with_holes(payload, number, holes)
  payload.flows[1].steps[number].holes = holes
  return payload
end

local function checks(log) return S.logged(log, "spellbook.check") end

describe("sorcerer.spellbook_next", function()
  local root, log, messages, notify

  -- the project with a spellbook client up, a.py open; REPLIES are the canned commands
  local function start(replies, files)
    S.replies(vim.tbl_extend("force", { ["spellbook.status"] = status({ say = "x" }), ["spellbook.check"] = { passed = true } }, replies or {}), files)
    sorcerer.setup({ scry = { enabled = false }, spellbook = { enabled = true, cmd = { S.fake, "lsp" } }, keys = { prefix = "<leader>m" } })
    vim.cmd.edit(root .. "/src/a.py")
    S.wait(function() return #S.clients() == 1 and S.clients()[1].initialized end)
    return S.clients()[1]
  end

  before_each(function()
    S.stop_all()
    S.close_floats()
    vim.cmd("silent! %bwipeout!")
    vim.cmd("silent! only")
    vim.o.columns, vim.o.lines = 160, 40
    log = vim.fn.tempname()
    vim.env.FAKE_LSP_LOG = log
    vim.env.FAKE_LSP_NAME = "spellbook"
    vim.env.FAKE_LSP_COMMANDS = COMMANDS
    require("sorcerer.spellbook_recent").file = vim.fn.tempname()
    root = S.project()
    messages, notify = {}, vim.notify
    vim.notify = function(msg) table.insert(messages, msg) end
  end)

  after_each(function()
    next_step.forget()
    vim.notify = notify
    vim.env.FAKE_LSP_NAME, vim.env.FAKE_LSP_COMMANDS, vim.env.FAKE_LSP_REPLIES = nil, nil, nil
    S.close_floats()
  end)

  it("registers spellbook.next beside spellbook.open", function()
    local client = start()
    assert.is_function(client.config.commands["spellbook.next"])
    assert.is_function(client.config.commands["spellbook.open"])
  end)

  it("next on a form step opens the window with only the root given", function()
    local client = start({
      ["spellbook.status"] = status({ form = { generator = "persistence", given = { root = "Workout" } } }),
      ["spellbook.generators"] = { { id = "persistence", name = "Persistence", summary = "Rows", inputs = {} } },
      ["spellbook.form"] = { inputs = {} },
      ["spellbook.plan"] = { stop = "nothing to plan" },
    })
    client.config.commands["spellbook.next"]({ command = "spellbook.next", arguments = { "Workout" } }, { client_id = client.id })
    S.wait(function() return #S.logged(log, "spellbook.form") > 0 end)
    local asked = S.logged(log, "spellbook.form")[1]
    assert.equals("persistence", asked[1])
    assert.same({ root = "Workout" }, asked[2])
    -- the status was asked again at the click
    assert.equals("Workout", S.logged(log, "spellbook.status")[1][1])
  end)

  it("the lightbulb's form action still opens through spellbook.open", function()
    local client = start({
      ["spellbook.generators"] = { { id = "persistence", name = "Persistence", summary = "Rows", inputs = {} } },
      ["spellbook.form"] = { inputs = {} },
      ["spellbook.plan"] = { stop = "nothing to plan" },
    })
    client.config.commands["spellbook.open"]({ command = "spellbook.open", arguments = { "persistence", { root = "Workout" }, true } }, { client_id = client.id })
    S.wait(function() return #S.logged(log, "spellbook.form") > 0 end)
    assert.same({ root = "Workout" }, S.logged(log, "spellbook.form")[1][2])
    assert.equals(0, #S.logged(log, "spellbook.next"))
  end)

  it("next on a hole step opens the file at the hole", function()
    local client = start({ ["spellbook.status"] = status({ hole = { path = "src/b.py", line = 1, column = 5 } }) })
    next_step.run(client, "Workout")
    S.wait(function() return vim.api.nvim_buf_get_name(0):find("b.py", 1, true) ~= nil end)
    assert.same({ 1, 4 }, vim.api.nvim_win_get_cursor(0))
  end)

  it("a hole's column counts characters, so a multibyte line puts the cursor on the right byte", function()
    vim.fn.writefile({ "é = 日本 + hole" }, root .. "/src/b.py")
    local client = start({ ["spellbook.status"] = status({ hole = { path = "src/b.py", line = 1, column = 10 } }) })
    next_step.run(client, "Workout")
    S.wait(function() return vim.api.nvim_buf_get_name(0):find("b.py", 1, true) ~= nil end)
    -- characters from 1: é(1) space(2) =(3) space(4) 日(5) 本(6) space(7) +(8) space(9) h(10)
    local line = vim.api.nvim_get_current_line()
    local cursor = vim.api.nvim_win_get_cursor(0)
    assert.equals("h", line:sub(cursor[2] + 1, cursor[2] + 1))
    assert.equals(#"é = 日本 + ", cursor[2])
  end)

  it("a column past the end of the line is the end of the line", function()
    assert.equals(3, next_step.byte_column("abc", 40))
    assert.equals(2, next_step.byte_column("éa", 2))
  end)

  it("next on a file step opens it at the line", function()
    vim.fn.writefile({ "1", "2", "3" }, root .. "/src/b.py")
    local client = start({ ["spellbook.status"] = status({ file = { path = "src/b.py", line = 3 } }) })
    next_step.run(client, "Workout")
    S.wait(function() return vim.api.nvim_buf_get_name(0):find("b.py", 1, true) ~= nil end)
    assert.equals(3, vim.api.nvim_win_get_cursor(0)[1])
  end)

  it("next on a say step says it", function()
    local client = start({ ["spellbook.status"] = status({ say = "Routes waits for step 2." }) })
    next_step.run(client, "Workout")
    S.wait(function() return vim.tbl_contains(messages, "Routes waits for step 2.") end)
  end)

  it("next with `status` (the steps lens) opens the status buffer", function()
    local client = start({ ["spellbook.status"] = status({ say = "x" }) })
    client.config.commands["spellbook.next"]({ command = "spellbook.next", arguments = { "Workout", "status" } }, { client_id = client.id })
    S.wait(function() return require("sorcerer.spellbook_status").lines() ~= nil end)
    assert.is_truthy(table.concat(require("sorcerer.spellbook_status").lines(), "\n"):find("Persistence", 1, true))
  end)

  it("next on a check step runs it and redraws the lens", function()
    local client = start({ ["spellbook.status"] = status({ check = { sequence = "aggregate", root = "Workout", step = 2 } }) })
    local redrawn = 0
    -- Neovim 0.12 redraws a lens when the server asks (workspace/codeLens/refresh), so the plugin
    -- asks only where `codelens.enable` does not exist: that redraw is the part tested here
    local refresh = vim.lsp.codelens.refresh
    vim.lsp.codelens.refresh = function() redrawn = redrawn + 1 end
    local ok, err = pcall(function()
      next_step.run(client, "Workout")
      S.wait(function() return #checks(log) == 1 and (vim.lsp.codelens.enable ~= nil or redrawn > 0) end)
    end)
    vim.lsp.codelens.refresh = refresh
    assert.is_true(ok, err)
    assert.same({ "aggregate", "Workout", 2 }, checks(log)[1])
    S.wait(function() return vim.tbl_contains(messages, "◐ Persistence  workout_repo.rs") end)
  end)

  describe("an apply started from code", function()
    local generators = { { id = "persistence", name = "Persistence", summary = "Rows", inputs = {} } }
    local plan = { id = "pl01", generator = "persistence", inputs = {}, holes = {}, files = { { path = "src/c.py", status = "new", text = "x = 1\n", lines = 1 } } }
    local function applied(holes)
      return { written = { "src/c.py" }, changed = {}, saved_to_disk = {}, skipped = {}, refused = vim.NIL, holes = holes, first = vim.NIL, stops = {} }
    end
    local hole = { { name = "refuse", kind = "block", source = "placeholder", places = {} } }

    -- start from the form step, answer the plan's float with Enter (the prompt chain)
    local function apply_from_code(holes)
      vim.o.columns = 80
      local client = start({
        ["spellbook.status"] = status({ form = { generator = "persistence", given = { root = "Workout" } } }),
        ["spellbook.generators"] = generators, ["spellbook.plan"] = plan, ["spellbook.apply"] = applied(holes),
      })
      next_step.run(client, "Workout")
      S.wait(function() return #S.floats() == 1 end)
      S.press(vim.api.nvim_win_get_buf(S.floats()[1]), "<CR>")
      S.wait(function() return #S.logged(log, "spellbook.apply") == 1 end)
      return client
    end

    local function save_a_file()
      vim.cmd.edit(root .. "/src/b.py")
      vim.cmd("silent write")
    end

    it("that left a hole checks once the hole is gone", function()
      apply_from_code(hole)
      S.wait(function() return next_step.remembered() ~= nil end)
      assert.same({ root = "Workout", flow = "aggregate", step = 2 }, { root = next_step.remembered().root, flow = next_step.remembered().flow, step = next_step.remembered().step })
      assert.equals(0, #checks(log))
      -- a save while a hole is left: nothing, and it is still remembered
      now_says(with_holes(status({ hole = { path = "src/c.py", line = 1, column = 1 } }), 2, { { file = "src/c.py", line = 1, column = 1 } }))
      save_a_file()
      S.wait(function() return #S.logged(log, "spellbook.status") >= 2 end)
      assert.equals(0, #checks(log))
      assert.is_not_nil(next_step.remembered())
      -- the hole is filled: the next save checks, once
      now_says(status({ check = { sequence = "aggregate", root = "Workout", step = 2 } }))
      vim.cmd("silent write")
      S.wait(function() return #checks(log) == 1 end)
      assert.is_nil(next_step.remembered())
      vim.cmd("silent write")
      vim.wait(300)
      assert.equals(1, #checks(log))
    end)

    it("a save after next moved on checks nothing", function()
      apply_from_code(hole)
      S.wait(function() return next_step.remembered() ~= nil end)
      now_says(status({ form = { generator = "usecases", given = { root = "Workout" } } }))
      save_a_file()
      S.wait(function() return next_step.remembered() == nil end)
      vim.wait(300)
      assert.equals(0, #checks(log))
    end)

    it("a save after next moved on to a later step's hole forgets, and a later check runs nothing", function()
      apply_from_code(hole)
      S.wait(function() return next_step.remembered() ~= nil end)
      -- step 2 is done by hand; next is step 3's hole (listed under step 3)
      now_says(with_holes(status({ hole = { path = "src/d.py", line = 2, column = 1 } }), 3, { { file = "src/d.py", line = 2, column = 1 } }))
      save_a_file()
      S.wait(function() return next_step.remembered() == nil end)
      -- a later save whose next is step 2's check (as if it were run again) runs nothing
      now_says(status({ check = { sequence = "aggregate", root = "Workout", step = 2 } }))
      vim.cmd("silent write")
      vim.wait(300)
      assert.equals(0, #checks(log))
    end)

    it("a stop from the status on a save forgets the step and says nothing", function()
      apply_from_code(hole)
      S.wait(function() return next_step.remembered() ~= nil end)
      local said = #messages
      now_says({ stop = "no root here" })
      save_a_file()
      S.wait(function() return next_step.remembered() == nil end)
      assert.equals(said, #messages)
    end)

    it("an apply on another root leaves the first root's step remembered", function()
      local client = apply_from_code(hole)
      S.wait(function() return next_step.remembered("Workout") ~= nil end)
      next_step.after_apply(client, { root = "Other", flow = "aggregate", step = 1, trusted = true }, 1)
      assert.is_not_nil(next_step.remembered("Workout"))
      assert.is_not_nil(next_step.remembered("Other"))
    end)

    it("a form's step is the step next points at when two steps share a generator", function()
      local payload = status({ form = { generator = "persistence", given = { root = "Workout" } } })
      local steps = payload.flows[1].steps
      steps[1].status, steps[1].enter = "partial", { form = { generator = "persistence", given = { root = "Workout" } } }
      steps[2].status = "waits"
      steps[2].enter = { form = { generator = "persistence", given = { root = "Workout" } } }
      vim.o.columns = 80
      local client = start({
        ["spellbook.status"] = payload,
        ["spellbook.generators"] = generators, ["spellbook.plan"] = plan, ["spellbook.apply"] = applied(hole),
      })
      next_step.run(client, "Workout")
      S.wait(function() return #S.floats() == 1 end)
      S.press(vim.api.nvim_win_get_buf(S.floats()[1]), "<CR>")
      S.wait(function() return next_step.remembered() ~= nil end)
      assert.equals(1, next_step.remembered().step)
    end)

    it("a save with nothing remembered asks nothing", function()
      start()
      local asked = #S.logged(log, "spellbook.status")
      save_a_file()
      vim.wait(300)
      assert.equals(asked, #S.logged(log, "spellbook.status"))
      assert.equals(0, #checks(log))
    end)

    it("that left no hole checks at once in a trusted project", function()
      apply_from_code({})
      S.wait(function() return #checks(log) == 1 end)
      assert.is_nil(next_step.remembered())
    end)
  end)

  describe("the lens", function()
    it("is enabled for spellbook buffers", function()
      if not vim.lsp.codelens.enable then return pending("Neovim 0.12 switches lenses on with codelens.enable") end
      start()
      local buf = vim.api.nvim_get_current_buf()
      S.wait(function() return vim.lsp.codelens.is_enabled({ bufnr = buf }) end)
    end)

    it("is refreshed by autocommands on Neovim before 0.12", function()
      if vim.lsp.codelens.enable then return pending("only Neovim 0.10 and 0.11 refresh lenses by autocommand") end
      start()
      local buf = vim.api.nvim_get_current_buf()
      assert.equals(3, #vim.api.nvim_get_autocmds({ group = "sorcerer_spellbook_lens_" .. buf }))
    end)

    it("is not turned on for an old server, and bn says so", function()
      vim.env.FAKE_LSP_COMMANDS = "spellbook.generators,spellbook.status,spellbook.open"
      start()
      local buf = vim.api.nvim_get_current_buf()
      if vim.lsp.codelens.enable then assert.is_false(vim.lsp.codelens.is_enabled({ bufnr = buf })) end
      assert.is_false(pcall(vim.api.nvim_get_autocmds, { group = "sorcerer_spellbook_lens_" .. buf }))
    end)
  end)

  describe("bn", function()
    it("is bound and listed", function()
      start()
      assert.equals("<leader>mbn", keys.lhs("spellbook_next"))
      local map = vim.fn.maparg("<leader>mbn", "n", false, true)
      assert.equals("next step of this aggregate", map.desc)
      assert.is_true(vim.tbl_contains(vim.tbl_map(function(one) return one.name end, keys.table_of_keys), "spellbook_next"))
    end)

    it("does the next step of this file's aggregate through the status", function()
      start({ ["spellbook.status"] = status({ say = "Persistence is next." }) })
      vim.fn.maparg("<leader>mbn", "n", false, true).callback()
      S.wait(function() return vim.tbl_contains(messages, "Persistence is next.") end)
      local asked = S.logged(log, "spellbook.status")[1]
      assert.is_true(asked[2]:find("a.py", 1, true) ~= nil)
    end)

    it("says it needs spellbook 0.17 when the server has no spellbook.next", function()
      vim.env.FAKE_LSP_COMMANDS = "spellbook.generators,spellbook.status,spellbook.open"
      start()
      vim.fn.maparg("<leader>mbn", "n", false, true).callback()
      assert.is_true(vim.tbl_contains(messages, "spellbook: this needs spellbook 0.17"))
      assert.equals(0, #S.logged(log, "spellbook.status"))
    end)
  end)

  it("the plan window shows the plan's notes", function()
    local lines = require("sorcerer.spellbook_plan").lines({
      id = "p", generator = "aggregate-root", holes = {}, notes = { "This starts Aggregate: 3 steps." },
      files = { { path = "src/w.rs", status = "new", text = "x\n", lines = 1 } },
    })
    assert.equals("This starts Aggregate: 3 steps.", lines[1])
    assert.equals("+ src/w.rs (1 lines)", lines[2])
  end)

  it("the generator list names where each generator stands in a sequence", function()
    vim.o.columns = 80
    local client = start({
      ["spellbook.generators"] = { { id = "persistence", name = "Persistence", summary = "Rows", in_sequence = "Aggregate step 2", inputs = {} } },
    })
    local asked = S.pickers({ false })
    vim.cmd("Spellbook new")
    S.wait(function() return #asked.select == 1 end)
    assert.same({ "Persistence — Rows · Aggregate step 2" }, asked.select[1].shown)
    assert.is_not_nil(client)
  end)
end)
