-- After a generation's apply: the open buffers the server's edit landed in are saved when they
-- had no unsaved edits before, so the project builds; a buffer with edits of yours stays as it
-- is, and the end line names it (friction #7).
local sorcerer = require("sorcerer")
local S = dofile("tests/support/spellbook.lua")

local generators = {
  { id = "command", name = "Command", summary = "A command", inputs = {
    { name = "command", type = "ident", prompt = "The command", optional = false },
  } },
}

-- src/a.py changes in its buffer, src/c.py on disk (the server wrote it)
local plan = {
  id = "pl01", generator = "command", inputs = {}, holes = {},
  files = {
    { path = "src/a.py", status = "changed", text = "", lines = 3, added = 1, removed = 1, hunks = {} },
    { path = "src/c.py", status = "changed", text = "", lines = 1, added = 1, removed = 0, hunks = {} },
  },
}

local applied = {
  written = {}, changed = { "src/a.py", "src/c.py" }, saved_to_disk = { "src/c.py" },
  skipped = {}, refused = vim.NIL, holes = {}, first = vim.NIL, stops = {},
}

describe("sorcerer.spellbook apply", function()
  local root, log, messages, notify

  before_each(function()
    S.stop_all()
    S.close_floats()
    vim.cmd("silent! %bwipeout!")
    vim.o.columns = 80 -- the prompt chain
    log = vim.fn.tempname()
    vim.env.FAKE_LSP_LOG = log
    vim.env.FAKE_LSP_NAME = "spellbook"
    root = S.project()
    messages, notify = {}, vim.notify
    vim.notify = function(msg) table.insert(messages, msg) end
  end)

  after_each(function()
    vim.notify = notify
    vim.env.FAKE_LSP_NAME = nil
    vim.env.FAKE_LSP_REPLIES = nil
    S.close_floats()
  end)

  -- src/a.py open (hidden behind src/b.py); the apply's edit replaces its second line
  local function start()
    S.replies({
      ["spellbook.generators"] = generators,
      ["spellbook.plan"] = plan,
      ["spellbook.apply"] = applied,
    }, {
      ["workspace_applyEdit.json"] = {
        label = "spellbook: command",
        edit = { documentChanges = { {
          textDocument = { uri = vim.uri_from_fname(root .. "/src/a.py"), version = vim.NIL },
          edits = { { range = { start = { line = 1, character = 0 }, ["end"] = { line = 1, character = 8 } }, newText = "    landed" } },
        } } },
      },
    })
    sorcerer.setup({ scry = { enabled = false }, spellbook = { enabled = true, cmd = { S.fake, "lsp" } } })
    vim.cmd.edit(root .. "/src/a.py")
    vim.cmd.edit(root .. "/src/b.py")
    S.wait(function() return #S.clients() == 1 and S.clients()[1].initialized end)
  end

  local function apply_from_the_plan()
    vim.cmd("Spellbook new command command=x")
    S.wait(function() return #S.floats() == 1 end)
    S.press(vim.api.nvim_win_get_buf(S.floats()[1]), "<CR>")
    S.wait(function() return #messages > 0 end)
  end

  it("apply_saves_buffers_it_landed", function()
    start()
    local a = vim.fn.bufnr(root .. "/src/a.py")
    apply_from_the_plan()
    assert.same({ "def f(x):", "    landed", "" }, vim.api.nvim_buf_get_lines(a, 0, -1, false))
    assert.is_false(vim.bo[a].modified)
    assert.same({ "def f(x):", "    landed", "" }, vim.fn.readfile(root .. "/src/a.py"))
    assert.equals("spellbook: changed 2 files", messages[#messages])
  end)

  it("apply_leaves_a_dirty_buffer_dirty_and_names_it", function()
    start()
    local a = vim.fn.bufnr(root .. "/src/a.py")
    vim.api.nvim_buf_set_lines(a, 0, 1, false, { "def g(x):" })
    apply_from_the_plan()
    assert.same({ "def g(x):", "    landed", "" }, vim.api.nvim_buf_get_lines(a, 0, -1, false))
    assert.is_true(vim.bo[a].modified)
    assert.same({ "def f(x):", "    pass", "" }, vim.fn.readfile(root .. "/src/a.py"))
    assert.equals("spellbook: changed 2 files · a.py has unsaved edits: save it to build", messages[#messages])
  end)

  it("an edit whose second document moved on is refused, and no buffer is touched", function()
    start()
    local a = vim.fn.bufnr(root .. "/src/a.py")
    local b = vim.fn.bufnr(root .. "/src/b.py")
    local client = S.clients()[1]
    vim.api.nvim_buf_set_lines(b, 0, -1, false, { "x = 2" }) -- b.py moves on from the version planned
    local versions = vim.lsp.util.buf_versions
    local line = { range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } }, newText = "# x\n" }
    local edit = { documentChanges = {
      { textDocument = { uri = vim.uri_from_bufnr(a), version = versions[a] }, edits = { line } },
      { textDocument = { uri = vim.uri_from_bufnr(b), version = versions[b] - 1 }, edits = { line } },
    } }
    local reply = vim.lsp.handlers["workspace/applyEdit"](nil, { label = "spellbook: command", edit = edit },
      { client_id = client.id, method = "workspace/applyEdit" })
    assert.is_false(reply.applied)
    assert.same({ "def f(x):", "    pass", "" }, vim.api.nvim_buf_get_lines(a, 0, -1, false))
    assert.same({ "x = 2" }, vim.api.nvim_buf_get_lines(b, 0, -1, false))
  end)

  it("a changed path read as a pattern does not find another file's buffer", function()
    local bracket = { id = "pl02", generator = "command", inputs = {}, holes = {},
      files = { { path = "src/[ax].py", status = "changed", text = "", lines = 1, added = 1, removed = 0, hunks = {} } } }
    S.replies({
      ["spellbook.generators"] = generators,
      ["spellbook.plan"] = bracket,
      ["spellbook.apply"] = { written = {}, changed = { "src/[ax].py" }, saved_to_disk = {}, skipped = {},
        refused = vim.NIL, holes = {}, first = vim.NIL, stops = {} },
    })
    sorcerer.setup({ scry = { enabled = false }, spellbook = { enabled = true, cmd = { S.fake, "lsp" } } })
    vim.cmd.edit(root .. "/src/a.py")
    local a = vim.fn.bufnr(root .. "/src/a.py")
    vim.api.nvim_buf_set_lines(a, 0, 1, false, { "def g(x):" })
    vim.cmd.edit(root .. "/src/b.py")
    S.wait(function() return #S.clients() == 1 and S.clients()[1].initialized end)
    apply_from_the_plan()
    assert.equals("spellbook: changed 1 file", messages[#messages])
    assert.is_true(vim.bo[a].modified)
  end)
end)
