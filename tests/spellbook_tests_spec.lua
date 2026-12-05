-- The test results buffer (spellbook_tests.lua), drawn from `sorcerer/testRun` notifications the
-- fake server sends after a `spellbook.test` (tests/fake-lsp), with the keys and the commands
-- that run and show them. No real runner runs: the drawings are written from the protocol.
local sorcerer = require("sorcerer")
local S = dofile("tests/support/spellbook.lua")
local tests = require("sorcerer.spellbook_tests")
local keys = require("sorcerer.keys")

local COMMANDS = "spellbook.test,spellbook.testStop,spellbook.testResults,spellbook.testsFor"

local function line(text, o)
  return vim.tbl_extend("force", { text = text, spans = {} }, o or {})
end

describe("test results buffer", function()
  local root, log, messages, notify, code_win

  before_each(function()
    S.stop_all()
    S.close_floats()
    vim.cmd("silent! %bwipeout!")
    vim.cmd("silent! only")
    vim.o.columns, vim.o.lines = 160, 50
    log = vim.fn.tempname()
    vim.env.FAKE_LSP_LOG = log
    vim.env.FAKE_LSP_NAME = "spellbook"
    vim.env.FAKE_LSP_COMMANDS = COMMANDS
    root = S.project()
    messages, notify = {}, vim.notify
    vim.notify = function(msg) table.insert(messages, msg) end
  end)

  after_each(function()
    vim.notify = notify
    vim.env.FAKE_LSP_NAME, vim.env.FAKE_LSP_REPLIES, vim.env.FAKE_LSP_COMMANDS = nil, nil, nil
    pcall(vim.cmd, "cclose")
    S.close_floats()
    S.stop_all()
  end)

  -- Start the server with the canned REPLIES; NOTIFICATIONS are what a `spellbook.test` makes it
  -- send.
  local function start(replies, notifications, setup)
    local files = notifications and { ["testRun_notifications.json"] = notifications } or nil
    S.replies(replies or {}, files)
    sorcerer.setup(vim.tbl_deep_extend("force", { scry = { enabled = false }, spellbook = { enabled = true, cmd = { S.fake, "lsp" } } }, setup or {}))
    vim.cmd.edit(root .. "/src/b.py")
    code_win = vim.api.nvim_get_current_win()
    S.wait(function() return #S.clients() == 1 and S.clients()[1].initialized end)
  end

  local function client() return S.clients()[1] end

  -- send the notification PARAMS as the server would, through the handler the client was started with
  local function notification(params)
    client().handlers["sorcerer/testRun"](nil, params, { client_id = client().id, method = "sorcerer/testRun" })
  end

  local function drawn() return tests.lines() or {} end

  local function marks_of(buf, row)
    local found = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, tests.ns, { row, 0 }, { row, -1 }, { details = true })) do
      table.insert(found, { from = m[3], to = m[4].end_col, group = m[4].hl_group })
    end
    return found
  end

  it("tells the server it handles sorcerer/testRun", function()
    start()
    assert.same({ "sorcerer/testRun" }, client().config.init_options.handles)
    assert.is_function(client().handlers["sorcerer/testRun"])
  end)

  it("draws started, append and ended, and opens its window without taking the cursor", function()
    start()
    notification({ run = 1, started = "2 tests", lines = { line("2 tests · running") } })
    local buf, win = tests.pane()
    assert.is_true(vim.api.nvim_buf_get_name(buf):find("spellbook://tests", 1, true) ~= nil)
    assert.equals("sorcerer-tests", vim.bo[buf].filetype)
    assert.is_false(vim.bo[buf].modifiable)
    assert.is_false(vim.bo[buf].buflisted)
    assert.equals("hide", vim.bo[buf].bufhidden)
    assert.is_not_nil(win)
    assert.equals(code_win, vim.api.nvim_get_current_win())
    assert.same({ "2 tests · running" }, drawn())
    notification({ run = 1, append = { line("  ✔ one"), line("  ✗ two") } })
    assert.same({ "2 tests · running", "  ✔ one", "  ✗ two" }, drawn())
    notification({ run = 1, ended = "2 tests", lines = { line("2 tests · 1 failed"), line("  ✗ two") } })
    assert.same({ "2 tests · 1 failed", "  ✗ two" }, drawn())
    assert.is_false(vim.bo[buf].modifiable)
  end)

  it("ignores a notification of a run older than one seen", function()
    start()
    notification({ run = 2, started = "new", lines = { line("run two") } })
    notification({ run = 1, ended = "old", lines = { line("run one ended") } })
    notification({ run = 1, append = { line("run one more") } })
    assert.same({ "run two" }, drawn())
    notification({ run = 2, append = { line("two more") } })
    assert.same({ "run two", "two more" }, drawn())
  end)

  it("draws the runs of a restarted server, whose run numbers start again at 1", function()
    start()
    local real = vim.lsp.get_client_by_id
    local restarted = client().id + 100
    -- The restarted server is a second client of the same root; it is stood in for by the one
    -- running, under another id.
    vim.lsp.get_client_by_id = function(id) return real(id == restarted and client().id or id) end
    local function from(id, params) tests.handle(id, params) end
    from(client().id, { run = 5, started = "five", lines = { line("run five") } })
    from(restarted, { run = 1, started = "one again", lines = { line("run one of the new server") } })
    assert.same({ "run one of the new server" }, drawn())
    -- A stale run of the same client is still dropped.
    from(restarted, { run = 0, append = { line("stale") } })
    from(restarted, { run = 2, append = { line("two") } })
    vim.lsp.get_client_by_id = real
    assert.same({ "run one of the new server", "two" }, drawn())
  end)

  it("colours the spans by role, counting UTF-16 units into bytes", function()
    start()
    -- `✗` is one UTF-16 unit and three bytes; `𝔸` is two units and four bytes
    notification({
      run = 1,
      started = "t",
      lines = {
        line("  ✗ add_set  𝔸 x.rs:4", {
          spans = {
            { start = 2, ["end"] = 3, role = "failed" },
            { start = 4, ["end"] = 11, role = "name" },
            { start = 13, ["end"] = 15, role = "dim" },
            { start = 16, ["end"] = 21, role = "location" },
            { start = 3, ["end"] = 4, role = "nonsense" },
          },
        }),
      },
    })
    local buf = tests.pane()
    local text = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
    local function str(m) return text:sub(m.from + 1, m.to) end
    local marks = marks_of(buf, 0)
    table.sort(marks, function(a, b) return a.from < b.from end)
    assert.equals(4, #marks)
    assert.same({ "✗", "SorcererTestFailed" }, { str(marks[1]), marks[1].group })
    assert.same({ "add_set", "SorcererTestName" }, { str(marks[2]), marks[2].group })
    assert.same({ "𝔸", "SorcererTestDim" }, { str(marks[3]), marks[3].group })
    assert.same({ "x.rs:", "SorcererTestLocation" }, { str(marks[4]), marks[4].group })
  end)

  it("folds the lines after a line with fold, closed, and keeps what the reader opened on append", function()
    start()
    notification({
      run = 1,
      started = "t",
      lines = {
        line("header"),
        line("  ✗ test", { fold = 3 }),
        line("      message"),
        line("      ▸ output", { fold = 1 }),
        line("      one output line"),
        line("tail"),
      },
    })
    local _, win = tests.pane()
    local function closed(row) return vim.api.nvim_win_call(win, function() return vim.fn.foldclosed(row) end) end
    assert.equals(-1, closed(1))
    assert.equals(-1, closed(2))
    assert.equals(3, closed(3))
    assert.equals(3, closed(5))
    assert.equals(-1, closed(6))
    assert.equals("manual", vim.wo[win].foldmethod)
    -- open the fold, then append a folded group: the opened one stays open
    vim.api.nvim_win_call(win, function() vim.cmd("3foldopen") end)
    assert.equals(-1, closed(3))
    notification({ run = 1, append = { line("  ✗ more", { fold = 1 }), line("      detail") } })
    assert.equals(-1, closed(3))
    assert.equals(8, closed(8))
  end)

  it("draws the folds again in a new window after the window was closed", function()
    start()
    notification({ run = 1, started = "t", lines = { line("a", { fold = 1 }), line("b") } })
    local _, win = tests.pane()
    vim.api.nvim_win_close(win, true)
    assert.is_nil(select(2, tests.pane()))
    tests.show()
    local _, again = tests.pane()
    assert.equals(2, vim.api.nvim_win_call(again, function() return vim.fn.foldclosed(2) end))
  end)

  it("Enter goes to the target in the window the run came from", function()
    start()
    notification({
      run = 1,
      started = "t",
      lines = { line("  ✗ test  a.py:2", { target = { uri = vim.uri_from_fname(root .. "/src/a.py"), line = 1 } }), line("no target") },
    })
    local _, win = tests.pane()
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_win_set_cursor(win, { 2, 0 })
    vim.fn.maparg("<CR>", "n", false, true).callback()
    assert.equals(win, vim.api.nvim_get_current_win())
    vim.api.nvim_win_set_cursor(win, { 1, 0 })
    vim.fn.maparg("<CR>", "n", false, true).callback()
    assert.equals(code_win, vim.api.nvim_get_current_win())
    assert.equals(root .. "/src/a.py", vim.api.nvim_buf_get_name(0))
    assert.same({ 2, 0 }, vim.api.nvim_win_get_cursor(0))
  end)

  it("q closes the window and keeps the buffer", function()
    start()
    notification({ run = 1, started = "t", lines = { line("a") } })
    local buf, win = tests.pane()
    S.press(buf, "q")
    assert.is_false(vim.api.nvim_win_is_valid(win))
    assert.is_true(vim.api.nvim_buf_is_valid(buf))
    assert.same({ "a" }, drawn())
  end)

  it("r, f and x ask the server for the last run, the failed ones and a stop", function()
    start({ ["spellbook.test"] = { run = 3, title = "again" }, ["spellbook.testStop"] = {} })
    notification({ run = 1, started = "t", lines = { line("a") } })
    local buf = tests.pane()
    S.press(buf, "r")
    S.press(buf, "f")
    S.press(buf, "x")
    S.wait(function() return #S.logged(log, "spellbook.testStop") == 1 and #S.logged(log, "spellbook.test") == 2 end)
    assert.same({ { scope = "last" }, { scope = "failed" } }, {
      S.logged(log, "spellbook.test")[1][1], S.logged(log, "spellbook.test")[2][1],
    })
  end)

  it("runs here with the file and the cursor, and says the server's sentence when it refuses", function()
    start({ ["spellbook.test"] = { stop = "no tests for this file" } })
    vim.api.nvim_win_set_cursor(0, { 1, 2 })
    tests.run("here")
    S.wait(function() return #messages == 1 end)
    assert.equals("no tests for this file", messages[1])
    local asked = S.logged(log, "spellbook.test")[1][1]
    assert.equals("here", asked.scope)
    assert.equals(vim.uri_from_fname(root .. "/src/b.py"), asked.uri)
    assert.same({ line = 0, character = 2 }, asked.position)
  end)

  it("draws what the server sends after a run, with no key on the buffer pressed", function()
    start({ ["spellbook.test"] = { run = 1, title = "t" } }, {
      { run = 1, started = "t", lines = { line("running") } },
      { run = 1, ended = "t", lines = { line("done") } },
    })
    tests.run("file")
    S.wait(function() return drawn()[1] == "done" end)
  end)

  it("the keys save the current buffer first, unless save_before_test is off", function()
    start({ ["spellbook.test"] = { run = 1, title = "t" } })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "x = 2" })
    assert.is_true(vim.bo.modified)
    tests.key_run("file")
    assert.is_false(vim.bo.modified)
    assert.same({ "x = 2" }, vim.fn.readfile(root .. "/src/b.py"))
    sorcerer.setup({ scry = { enabled = false }, spellbook = { enabled = true, cmd = { S.fake, "lsp" }, save_before_test = false } })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "x = 3" })
    tests.key_run("file")
    assert.is_true(vim.bo.modified)
    assert.same({ "x = 2" }, vim.fn.readfile(root .. "/src/b.py"))
    vim.bo.modified = false
  end)

  describe("j", function()
    local function place(file, n, label)
      return { uri = vim.uri_from_fname(root .. "/src/" .. file), line = n, label = label }
    end

    it("with several places asks which and jumps to the pick", function()
      start({ ["spellbook.testsFor"] = { places = { place("a.py", 1, "a_test one"), place("a.py", 0, "a_test two") } } })
      local asked = S.pickers({ 2 })
      tests.go_to_tests()
      S.wait(function() return #asked.select == 1 and vim.api.nvim_buf_get_name(0) == root .. "/src/a.py" end)
      assert.same({ "a_test one", "a_test two" }, asked.select[1].shown)
      assert.equals(1, vim.api.nvim_win_get_cursor(0)[1])
      local sent = S.logged(log, "spellbook.testsFor")[1][1]
      assert.is_true(sent.editorPicks)
      assert.equals(vim.uri_from_fname(root .. "/src/b.py"), sent.uri)
    end)

    it("with one place leaves the jump to the server", function()
      start({ ["spellbook.testsFor"] = { places = { place("a.py", 1, "only") } } })
      local asked = S.pickers({})
      tests.go_to_tests()
      S.wait(function() return #S.logged(log, "spellbook.testsFor") == 1 end)
      vim.wait(100)
      assert.equals(0, #asked.select)
      assert.equals(root .. "/src/b.py", vim.api.nvim_buf_get_name(0))
    end)

    it("with a missing file opens it as a new buffer", function()
      local missing = root .. "/src/b_test.py"
      start({ ["spellbook.testsFor"] = { places = {}, missing = vim.uri_from_fname(missing) } })
      tests.go_to_tests()
      S.wait(function() return vim.api.nvim_buf_get_name(0) == missing end)
      assert.equals(0, vim.fn.filereadable(missing))
    end)

    it("says the server's sentence on a stop", function()
      start({ ["spellbook.testsFor"] = { stop = "this file is outside the project" } })
      tests.go_to_tests()
      S.wait(function() return #messages == 1 end)
      assert.equals("this file is outside the project", messages[1])
    end)
  end)

  describe(":Spellbook test", function()
    it("quickfix lists the failed lines that have a place", function()
      start()
      local uri = vim.uri_from_fname(root .. "/src/a.py")
      notification({
        run = 1,
        ended = "t",
        lines = {
          line("  ✗ test_two   a.py:2", { spans = { { start = 2, ["end"] = 3, role = "failed" } }, target = { uri = uri, line = 1 } }),
          line("  ✔ test_one", { spans = { { start = 2, ["end"] = 3, role = "passed" } }, target = { uri = uri, line = 0 } }),
          line("  ✗ no place", { spans = { { start = 2, ["end"] = 3, role = "failed" } } }),
        },
      })
      vim.cmd("Spellbook test quickfix")
      local list = vim.fn.getqflist()
      assert.equals(1, #list)
      assert.equals(root .. "/src/a.py", vim.api.nvim_buf_get_name(list[1].bufnr))
      assert.equals(2, list[1].lnum)
      assert.equals("✗ test_two   a.py:2", list[1].text)
    end)

    it("quickfix asks the server for the last run when nothing was drawn", function()
      local uri = vim.uri_from_fname(root .. "/src/a.py")
      start({
        ["spellbook.testResults"] = {
          title = "t",
          lines = { line("  ✗ t", { spans = { { start = 2, ["end"] = 3, role = "failed" } }, target = { uri = uri, line = 0 } }) },
        },
      })
      vim.cmd("Spellbook test quickfix")
      S.wait(function() return #vim.fn.getqflist() == 1 end)
    end)

    it("results shows the last run, asking the server for it the first time", function()
      start({ ["spellbook.testResults"] = { title = "t", lines = { line("the last run") } } })
      vim.cmd("Spellbook test results")
      S.wait(function() return drawn()[1] == "the last run" end)
      local _, win = tests.pane()
      assert.equals(win, vim.api.nvim_get_current_win())
    end)

    it("says the server's sentence when there is no run to show", function()
      start({ ["spellbook.testResults"] = { stop = "no run yet" } })
      vim.cmd("Spellbook test results")
      S.wait(function() return #messages == 1 end)
      assert.equals("no run yet", messages[1])
      assert.is_nil(tests.pane())
    end)

    it("runs the scope it is given, here by default, and stops", function()
      start({ ["spellbook.test"] = { run = 1, title = "t" }, ["spellbook.testStop"] = {} })
      vim.cmd("Spellbook test")
      vim.cmd("Spellbook test all")
      vim.cmd("Spellbook test stop")
      S.wait(function() return #S.logged(log, "spellbook.test") == 2 and #S.logged(log, "spellbook.testStop") == 1 end)
      assert.equals("here", S.logged(log, "spellbook.test")[1][1].scope)
      assert.equals("all", S.logged(log, "spellbook.test")[2][1].scope)
    end)
  end)

  describe("the keys", function()
    it("binds t T j r and bt bT bj br under the prefix when spellbook is on", function()
      start()
      for _, key in ipairs({ "t", "T", "j", "r", "bt", "bT", "bj", "br" }) do
        assert.is_true(vim.fn.maparg("<leader>m" .. key, "n") ~= "", key)
      end
      assert.equals("<leader>mt", keys.lhs("test"))
      assert.equals("<leader>mbr", keys.lhs("spellbook_test_results"))
      assert.equals("run the tests for this code", vim.fn.maparg("<leader>mt", "n", false, true).desc)
    end)

    it("r shows the results and hides them again", function()
      start()
      notification({ run = 1, started = "t", lines = { line("a") } })
      local _, win = tests.pane()
      assert.is_not_nil(win)
      vim.fn.maparg("<leader>mr", "n", false, true).callback()
      local _, shown = tests.pane()
      assert.is_nil(shown)
      vim.fn.maparg("<leader>mr", "n", false, true).callback()
      _, shown = tests.pane()
      assert.is_not_nil(shown)
    end)
  end)

  it("defines a highlight group for each role, linked by default, and the message in bold", function()
    start()
    for _, name in ipairs({
      "Passed", "Failed", "Broken", "Skipped", "Name", "Message", "Location", "Output", "Dim", "Key",
    }) do
      assert.is_true(next(vim.api.nvim_get_hl(0, { name = "SorcererTest" .. name })) ~= nil, name)
    end
    assert.equals("DiagnosticOk", vim.api.nvim_get_hl(0, { name = "SorcererTestPassed" }).link)
    assert.equals("Comment", vim.api.nvim_get_hl(0, { name = "SorcererTestSkipped" }).link)
    assert.is_true(vim.api.nvim_get_hl(0, { name = "SorcererTestMessage" }).bold)
    -- again after a colourscheme
    vim.cmd("highlight clear")
    vim.api.nvim_exec_autocmds("ColorScheme", {})
    assert.equals("Underlined", vim.api.nvim_get_hl(0, { name = "SorcererTestLocation" }).link)
  end)
end)
