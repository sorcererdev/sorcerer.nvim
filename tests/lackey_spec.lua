-- lackey in Neovim: opt-in, one client a root named `lackey`, attached to every buffer
-- under the root with `debounce_text_changes = 0`, announcing the notifications it draws, and
-- drawing them: ghost lines, a note beside the code, a diff against the text before; the keys;
-- the status line. The fake `lackey lsp` is the fake-lsp.
local sorcerer = require("sorcerer")
local lackey = require("sorcerer.lackey")
local keys = require("sorcerer.keys")
local fake = vim.fn.fnamemodify("tests/fake-lsp", ":p")

local function wait(pred, ms) assert(vim.wait(ms or 5000, pred, 10), "timed out") end
local function clients() return vim.lsp.get_clients({ name = "lackey" }) end

local function project()
  local root = vim.fn.resolve(vim.fn.tempname())
  vim.fn.mkdir(root .. "/.git", "p")
  vim.fn.mkdir(root .. "/src", "p")
  vim.fn.writefile({ "def f(x):", "    pass", "" }, root .. "/src/a.py")
  vim.fn.writefile({ "x = 1" }, root .. "/src/b.py")
  return root
end

local function stop_all()
  for _, c in ipairs(clients()) do c:stop(true) end
  wait(function() return #clients() == 0 end)
end

local function unmap_all()
  for _, key in ipairs({ "a", "q", "u", "f", "la", "lr", "lq", "ld", "lz", "lj", "lo", "lx", "ll", "lt" }) do pcall(vim.keymap.del, "n", "<leader>m" .. key) end
end

local function started()
  local root = project()
  vim.cmd.edit(root .. "/src/a.py")
  wait(function() return #clients() == 1 and clients()[1].initialized end)
  return root, clients()[1]
end

describe("sorcerer.lackey", function()
  before_each(function()
    stop_all()
    unmap_all()
    vim.cmd("silent! %bwipeout!")
    vim.cmd("silent! only")
    vim.env.FAKE_LSP_LOG = vim.fn.tempname()
    vim.env.FAKE_LSP_NAME = "lackey"
    sorcerer.setup({ scry = { enabled = false }, lackey = { enabled = true, cmd = { fake, "lsp" } } })
  end)
  after_each(function()
    vim.env.FAKE_LSP_NAME = nil
    unmap_all()
  end)

  it("stays off by default", function()
    stop_all()
    sorcerer.setup({ scry = { enabled = false } })
    local root = project()
    vim.cmd.edit(root .. "/src/a.py")
    vim.wait(300)
    assert.equals(0, #clients())
    assert.is_false(sorcerer.defaults.lackey.enabled)
  end)

  -- what is drawn for a lackey mark and a mark of another source on the first line of a buffer
  local function marked_buffer()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "x = 1", "y = 2" })
    vim.api.nvim_set_current_buf(buf)
    local ns = vim.api.nvim_create_namespace("lackey_spec_marks")
    vim.diagnostic.set(ns, buf, {
      { lnum = 0, col = 0, message = "I can do this · ~$0.50 · sonnet", source = "lackey", severity = 3 },
      { lnum = 1, col = 0, message = "unused", source = "other", severity = 3 },
    })
    return buf, ns
  end

  local function inline_text(buf, ns)
    local texts = {}
    local shown = vim.api.nvim_get_namespaces()
    for name, id in pairs(shown) do
      if name:find("diagnostic/virtual_text", 1, true) or name:find("virtual_text", 1, true) then
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, id, 0, -1, { details = true })) do
          for _, chunk in ipairs(mark[4].virt_text or {}) do table.insert(texts, chunk[1]) end
        end
      end
    end
    return table.concat(texts, "|")
  end

  it("labels lackey's inline text with its source, whenever inline text is turned on", function()
    local buf, ns = marked_buffer()
    vim.diagnostic.config({ virtual_text = false })
    vim.diagnostic.show(ns, buf)
    assert.equals("", inline_text(buf, ns))
    -- turned on after lackey started
    vim.diagnostic.config({ virtual_text = true })
    vim.diagnostic.show(ns, buf)
    local drawn = inline_text(buf, ns)
    assert.is_truthy(drawn:find("lackey: I can do this", 1, true), drawn)
    assert.is_nil(drawn:find("lackey: unused", 1, true), drawn)
    vim.diagnostic.config({ virtual_text = false })
  end)

  it("does not label inline text twice when the person asks Neovim for the source", function()
    local buf, ns = marked_buffer()
    vim.diagnostic.config({ virtual_text = { source = true } })
    vim.diagnostic.show(ns, buf)
    local drawn = inline_text(buf, ns)
    assert.is_nil(drawn:find("lackey: lackey:", 1, true), drawn)
    assert.is_truthy(drawn:find("lackey: I can do this", 1, true), drawn)
    vim.diagnostic.config({ virtual_text = false })
  end)

  it("labels once after the module is loaded again", function()
    package.loaded["sorcerer.lackey"] = nil
    require("sorcerer.lackey").label_marks()
    require("sorcerer.lackey").label_marks()
    local buf, ns = marked_buffer()
    vim.diagnostic.config({ virtual_text = true })
    vim.diagnostic.show(ns, buf)
    local drawn = inline_text(buf, ns)
    assert.is_truthy(drawn:find("lackey: I can do this", 1, true), drawn)
    assert.is_nil(drawn:find("lackey: lackey:", 1, true), drawn)
    vim.diagnostic.config({ virtual_text = false })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local _, win = vim.diagnostic.open_float({ scope = "line" })
    local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), "\n")
    assert.is_truthy(text:find("lackey: I can do this", 1, true), text)
    assert.is_nil(text:find("lackey: lackey:", 1, true), text)
    vim.api.nvim_win_close(win, true)
  end)

  it("labels lackey's mark in the float", function()
    local buf = marked_buffer()
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local _, win = vim.diagnostic.open_float({ scope = "line" })
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
    local text = table.concat(lines, "\n")
    assert.is_truthy(text:find("lackey: I can do this", 1, true), text)
    assert.is_nil(text:find("lackey: lackey:", 1, true), text)
    vim.api.nvim_win_close(win, true)
    assert.is_truthy(buf)
  end)

  it("starts on a root with debounce 0 and says what it draws", function()
    local root, c = started()
    assert.equals(root, c.config.root_dir)
    assert.equals(0, c.config.flags.debounce_text_changes)
    assert.equals(true, c.config.init_options.drawsWorking)
    assert.same({ "sorcerer/ghost", "sorcerer/note", "sorcerer/showDiff", "sorcerer/task", "sorcerer/save" }, c.config.init_options.handles)
    -- the open-answer key, so a long answer's mark names it
    -- and the keys a question names: go to it, send the answer
    assert.same({ openAnswer = "<leader>mlo", goToQuestion = "<leader>mlr", sendAnswer = "<leader>ma" }, c.config.init_options.keys)
  end)

  it("attaches to every buffer under the root", function()
    local root, c = started()
    local hidden = vim.fn.bufadd(root .. "/src/b.py")
    vim.fn.bufload(hidden)
    wait(function() return c.attached_buffers[hidden] end)
  end)

  it("attaches to a file its edit creates before it is on disk", function()
    local root, c = started()
    local new = root .. "/src/late/lateness.py"
    local uri = vim.uri_from_fname(new)
    vim.lsp.util.apply_workspace_edit({
      documentChanges = {
        { kind = "create", uri = uri, options = { ignoreIfExists = true } },
        {
          textDocument = { uri = uri, version = vim.NIL },
          edits = { { range = { start = { line = 0, character = 0 }, ["end"] = { line = 1, character = 0 } }, newText = "x = 1\n" } },
        },
      },
    }, "utf-16")
    assert.is_nil(vim.uv.fs_stat(new))
    local buf = vim.fn.bufnr(new)
    wait(function() return c.attached_buffers[buf] end)
  end)

  it("draws ghost lines under a line and takes them away", function()
    local root, c = started()
    local uri = vim.uri_from_fname(root .. "/src/a.py")
    c.handlers["sorcerer/ghost"](nil, { uri = uri, line = 0, lines = { "    return x", "# done" } }, { client_id = c.id })
    local marks = vim.api.nvim_buf_get_extmarks(0, lackey.ghost_ns, 0, -1, { details = true })
    assert.equals(1, #marks)
    assert.equals("    return x", marks[1][4].virt_lines[1][1][1])
    assert.equals("# done", marks[1][4].virt_lines[2][1][1])
    c.handlers["sorcerer/ghost"](nil, { uri = uri, line = 0, lines = {} }, { client_id = c.id })
    assert.same({}, vim.api.nvim_buf_get_extmarks(0, lackey.ghost_ns, 0, -1, {}))
  end)

  it("an edit of the line takes its ghost away", function()
    local root, c = started()
    local uri = vim.uri_from_fname(root .. "/src/a.py")
    c.handlers["sorcerer/ghost"](nil, { uri = uri, line = 0, lines = { "hint" } }, { client_id = c.id })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.api.nvim_buf_set_lines(0, 0, 1, false, { "def g(x):" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = 0 })
    assert.same({}, vim.api.nvim_buf_get_extmarks(0, lackey.ghost_ns, 0, -1, {}))
  end)

  it("an edit in a window that is not the current one takes that line's ghost away", function()
    local root, c = started()
    local buf = vim.api.nvim_get_current_buf()
    local uri = vim.uri_from_fname(root .. "/src/a.py")
    c.handlers["sorcerer/ghost"](nil, { uri = uri, line = 0, lines = { "hint" } }, { client_id = c.id })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    -- another window, on a scratch buffer of three lines, with its cursor on the last
    vim.cmd("split")
    vim.cmd("enew")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three" })
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "def g(x):" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    assert.same({}, vim.api.nvim_buf_get_extmarks(buf, lackey.ghost_ns, 0, -1, {}))
  end)

  it("opens a note beside the code and keeps the cursor", function()
    local root, c = started()
    local note = root .. "/note.md"
    vim.fn.writefile({ "# Research" }, note)
    local here = vim.api.nvim_get_current_win()
    c.handlers["sorcerer/note"](nil, { uri = vim.uri_from_fname(note) }, { client_id = c.id })
    assert.equals(2, #vim.api.nvim_tabpage_list_wins(0))
    assert.equals(here, vim.api.nvim_get_current_win())
    assert.truthy(vim.fn.bufnr(note) > 0)
  end)

  it("reads a note it already shows again, without a second split", function()
    local root, c = started()
    local note = root .. "/note.md"
    vim.fn.writefile({ "# Research" }, note)
    local open = function() c.handlers["sorcerer/note"](nil, { uri = vim.uri_from_fname(note) }, { client_id = c.id }) end
    open()
    vim.fn.writefile({ "# Research", "", "A second reply." }, note)
    open()
    assert.equals(2, #vim.api.nvim_tabpage_list_wins(0))
    assert.same({ "# Research", "", "A second reply." }, vim.api.nvim_buf_get_lines(vim.fn.bufnr(note), 0, -1, false))
  end)

  it("leaves a note with changes not saved as it is", function()
    local root, c = started()
    local note = root .. "/note.md"
    vim.fn.writefile({ "# Research" }, note)
    local open = function() c.handlers["sorcerer/note"](nil, { uri = vim.uri_from_fname(note) }, { client_id = c.id }) end
    open()
    local buf = vim.fn.bufnr(note)
    vim.api.nvim_buf_set_lines(buf, 1, 1, false, { "mine" })
    open()
    assert.equals(2, #vim.api.nvim_tabpage_list_wins(0))
    assert.same({ "# Research", "mine" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  end)

  it("shows the text before against the live buffer in diff mode", function()
    local root, c = started()
    local uri = vim.uri_from_fname(root .. "/src/a.py")
    c.handlers["sorcerer/showDiff"](nil, { uri = uri, before = "def f(y):\n    pass\n", title = "lackey: before" }, { client_id = c.id })
    local wins = vim.api.nvim_tabpage_list_wins(0)
    assert.equals(2, #wins)
    for _, win in ipairs(wins) do assert.is_true(vim.wo[win].diff) end
    local scratch = vim.tbl_filter(function(win) return vim.bo[vim.api.nvim_win_get_buf(win)].buftype == "nofile" end, wins)[1]
    assert.same({ "def f(y):", "    pass" }, vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(scratch), 0, -1, false))
    assert.equals(vim.fn.bufnr(root .. "/src/a.py"), vim.api.nvim_get_current_buf())
  end)

  it("shows the diff while another buffer has unsaved changes", function()
    local root, c = started()
    vim.o.hidden = false
    vim.cmd.edit(root .. "/src/b.py")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "x = 2" })
    local uri = vim.uri_from_fname(root .. "/src/a.py")
    c.handlers["sorcerer/showDiff"](nil, { uri = uri, before = "", title = "lackey: before" }, { client_id = c.id })
    vim.o.hidden = true
    assert.equals(vim.fn.bufnr(root .. "/src/a.py"), vim.api.nvim_get_current_buf())
    assert.is_true(vim.wo.diff)
  end)

  it("writes each buffer sorcerer/save lists and nothing else", function()
    local root, c = started()
    local a, b, other = root .. "/src/a.py", root .. "/src/b.py", root .. "/src/other.py"
    vim.fn.writefile({ "y = 1" }, other)
    vim.cmd.edit(b)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "x = 2" })
    vim.cmd.edit(other)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "y = 2" })
    vim.cmd.edit(a)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "def f(x):", "    return 1", "" })
    -- a.py and b.py are listed; other.py is open and unsaved but not listed; closed.py is not open
    c.handlers["sorcerer/save"](nil, { uris = { vim.uri_from_fname(a), vim.uri_from_fname(b), vim.uri_from_fname(root .. "/src/closed.py") } }, { client_id = c.id })
    assert.same({ "def f(x):", "    return 1", "" }, vim.fn.readfile(a))
    assert.same({ "x = 2" }, vim.fn.readfile(b))
    assert.same({ "y = 1" }, vim.fn.readfile(other), "a buffer that was not listed is not written")
    assert.is_false(vim.bo[vim.fn.bufnr(a)].modified)
    assert.is_true(vim.bo[vim.fn.bufnr(other)].modified)
    assert.is_nil(vim.uv.fs_stat(root .. "/src/closed.py"))
  end)

  it("does nothing for a save that lists no file", function()
    local _, c = started()
    c.handlers["sorcerer/save"](nil, nil, { client_id = c.id })
    c.handlers["sorcerer/save"](nil, { uris = {} }, { client_id = c.id })
  end)

  it("binds its keys under <leader>ml, and do this and stop under <leader>m, when it is on", function()
    for _, key in ipairs({ "a", "q", "u", "la", "lq", "ld", "lz", "lj", "lo", "lx", "ll", "lt" }) do assert.truthy(vim.fn.maparg("<leader>m" .. key, "n") ~= "", key) end
    assert.equals("<leader>ma", keys.lhs("do"))
    assert.equals("<leader>mla", keys.lhs("lackey_do"))
    assert.equals("<leader>mll", keys.lhs("lackey_label"))
    assert.equals("<leader>mq", keys.lhs("stop"))
    assert.equals("label what you wrote", vim.fn.maparg("<leader>mll", "n", false, true).desc)
  end)

  it("the do key runs the offer whatever its price, and only it", function()
    local applied
    local real = vim.lsp.buf.code_action
    vim.lsp.buf.code_action = function(o) applied = o end
    vim.fn.maparg("<leader>ma", "n", false, true).callback()
    vim.lsp.buf.code_action = real
    assert.is_true(applied.apply)
    assert.is_true(applied.filter({ title = "lackey: do this · ~$0.50 · sonnet" }))
    assert.is_false(applied.filter({ title = "lackey: Dismiss" }))
  end)

  it("the do key on a line with no offer says so, not 'No code actions available'", function()
    stop_all()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ vim.json.encode({
      { title = "lackey: this was an instruction", command = { title = "lackey: this was an instruction", command = "lackey.label", arguments = {} } },
    }) }, dir .. "/textDocument_codeAction.json")
    vim.env.FAKE_LSP_REPLIES = dir
    started()
    local said
    local real_notify, real_action = vim.notify, vim.lsp.buf.code_action
    local applied = false
    vim.notify = function(msg) said = msg end
    vim.lsp.buf.code_action = function() applied = true end
    vim.fn.maparg("<leader>ma", "n", false, true).callback()
    local ok = vim.wait(3000, function() return said ~= nil end, 10)
    vim.notify, vim.lsp.buf.code_action = real_notify, real_action
    vim.env.FAKE_LSP_REPLIES = nil
    assert.is_true(ok, "nothing was said")
    assert.truthy(said:find("lackey: no offer on this line", 1, true), said)
    assert.is_false(applied)
  end)

  it("the do key on a line with an offer runs it", function()
    stop_all()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ vim.json.encode({
      { title = "lackey: do this · ~$0.50 · sonnet", command = { title = "lackey: do this · ~$0.50 · sonnet", command = "lackey.do", arguments = {} } },
    }) }, dir .. "/textDocument_codeAction.json")
    vim.env.FAKE_LSP_REPLIES = dir
    started()
    local real = vim.lsp.buf.code_action
    local applied
    vim.lsp.buf.code_action = function(o) applied = o end
    vim.fn.maparg("<leader>ma", "n", false, true).callback()
    local ok = vim.wait(3000, function() return applied ~= nil end, 10)
    vim.lsp.buf.code_action = real
    vim.env.FAKE_LSP_REPLIES = nil
    assert.is_true(ok, "the offer was not run")
    assert.is_true(applied.filter({ title = "lackey: do this · ~$0.50 · sonnet" }))
  end)

  it("the do key on an answer line runs 'send this answer'", function()
    stop_all()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ vim.json.encode({
      { title = "lackey: send this answer", command = { title = "lackey: send this answer", command = "lackey.sendAnswer", arguments = { "q1" } } },
    }) }, dir .. "/textDocument_codeAction.json")
    vim.env.FAKE_LSP_REPLIES = dir
    started()
    local real = vim.lsp.buf.code_action
    local applied
    vim.lsp.buf.code_action = function(o) applied = o end
    vim.fn.maparg("<leader>ma", "n", false, true).callback()
    local ok = vim.wait(3000, function() return applied ~= nil end, 10)
    vim.lsp.buf.code_action = real
    vim.env.FAKE_LSP_REPLIES = nil
    assert.is_true(ok, "the answer was not sent")
    assert.is_true(applied.filter({ title = "lackey: send this answer" }))
    assert.is_false(applied.filter({ title = "lackey: Dismiss" }))
  end)

  it("the do key on text Jev took for the answer runs 'send this as your answer'", function()
    stop_all()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    local title = "lackey: send this as your answer to \u{201c}Rename the table too?\u{201d}"
    vim.fn.writefile({ vim.json.encode({
      { title = title, command = { title = title, command = "lackey.sendAsAnswer", arguments = { "r1", "q1" } } },
    }) }, dir .. "/textDocument_codeAction.json")
    vim.env.FAKE_LSP_REPLIES = dir
    started()
    local real = vim.lsp.buf.code_action
    local applied
    vim.lsp.buf.code_action = function(o) applied = o end
    vim.fn.maparg("<leader>ma", "n", false, true).callback()
    local ok = vim.wait(3000, function() return applied ~= nil end, 10)
    vim.lsp.buf.code_action = real
    vim.env.FAKE_LSP_REPLIES = nil
    assert.is_true(ok, "the answer was not offered to the key")
    assert.is_true(applied.filter({ title = title }))
    assert.is_true(applied.filter({ title = "lackey: send this answer" }))
    assert.is_false(applied.filter({ title = "lackey: Dismiss" }))
  end)

  it("<leader>mlr runs only 'Go to lackey's question'", function()
    local applied
    local real = vim.lsp.buf.code_action
    vim.lsp.buf.code_action = function(o) applied = o end
    vim.fn.maparg("<leader>mlr", "n", false, true).callback()
    vim.lsp.buf.code_action = real
    assert.equals("go to lackey's question", vim.fn.maparg("<leader>mlr", "n", false, true).desc)
    assert.is_true(applied.apply)
    assert.is_true(applied.filter({ title = "lackey: Go to lackey's question" }))
    assert.is_false(applied.filter({ title = "lackey: send this answer" }))
  end)

  it("the label key lists the four labels to pick from", function()
    local applied
    local real = vim.lsp.buf.code_action
    vim.lsp.buf.code_action = function(o) applied = o end
    vim.fn.maparg("<leader>mll", "n", false, true).callback()
    vim.lsp.buf.code_action = real
    assert.is_false(applied.apply)
    assert.is_true(applied.filter({ title = "lackey: this was a claim" }))
    assert.is_false(applied.filter({ title = "lackey: do this · ~$0.50 · sonnet" }))
  end)

  it(":checkhealth with scry off and lackey on reports no scry error", function()
    local said = { error = {}, info = {} }
    local real = vim.health
    vim.health = setmetatable({
      error = function(msg) table.insert(said.error, msg) end,
      info = function(msg) table.insert(said.info, msg) end,
    }, { __index = function() return function() end end })
    local ok, err = pcall(require("sorcerer.health").check)
    vim.health = real
    assert.is_true(ok, err)
    for _, msg in ipairs(said.error) do assert.is_nil(msg:find("scry", 1, true), msg) end
    assert.truthy(vim.tbl_contains(said.info, "scry is off (scry = { enabled = false })"))
  end)

  it("status follows the task's progress", function()
    local _, c = started()
    assert.equals("", sorcerer.status())
    vim.api.nvim_exec_autocmds("LspProgress", {
      data = { client_id = c.id, params = { token = "t", value = { kind = "begin", message = "refuse late cancellations · reading a.py · $0.00" } } },
    })
    assert.equals("lackey: refuse late cancellations · reading a.py · $0.00", sorcerer.status())
    vim.api.nvim_exec_autocmds("LspProgress", { data = { client_id = c.id, params = { token = "t", value = { kind = "end" } } } })
    assert.equals("", sorcerer.status())
  end)
  it("<leader>mlt opens the task buffer on the task the server holds, or says there is none", function()
    vim.env.FAKE_LSP_REPLIES = vim.fn.tempname()
    vim.fn.mkdir(vim.env.FAKE_LSP_REPLIES, "p")
    started()
    local said
    local real = vim.notify
    vim.notify = function(msg) said = msg end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<leader>mlt", true, false, true), "x", false)
    wait(function() return said ~= nil end)
    vim.notify = real
    assert.equals("lackey: no task", said)
    vim.fn.writefile({ vim.json.encode({
      task = "t7", title = "rename Order", state = "running", standing = "working", text = "5 of 16 · $0.61",
      startedAt = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() - 3), earlierSeconds = 0, spentUsd = 0.61, capUsd = 2,
      steps = {}, files = {}, journal = {},
    }) }, vim.env.FAKE_LSP_REPLIES .. "/workspace_executeCommand_lackey.taskState.json")
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<leader>mlt", true, false, true), "x", false)
    local task_buffer = require("sorcerer.task_buffer")
    wait(function() return task_buffer.window() ~= nil end)
    local lines = vim.api.nvim_buf_get_lines(task_buffer.buffer(), 0, 1, false)
    task_buffer.reset()
    vim.env.FAKE_LSP_REPLIES = nil
    assert.matches("^lackey · rename Order +running · [34]s · %$0%.61 of %$2%.00$", lines[1])
  end)
end)
