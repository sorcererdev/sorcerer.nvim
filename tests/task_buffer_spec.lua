-- The task buffer: drawn from lackey's `sorcerer/task` and nothing else, read-only, with its keys
-- (open, diff, save, save all, question, journal, stop, close), redrawn on each message with the
-- cursor kept on the same file, asking the server when opened cold. The fake `lackey lsp` is the
-- fake-lsp; its log shows which commands the keys ran and which saves it saw.
local sorcerer = require("sorcerer")
local corner = require("sorcerer.corner")
local task_buffer = require("sorcerer.task_buffer")
local fake = vim.fn.fnamemodify("tests/fake-lsp", ":p")

local function wait(pred, ms) assert(vim.wait(ms or 5000, pred, 10), "timed out") end
local function clients() return vim.lsp.get_clients({ name = "lackey" }) end

local function stop_all()
  for _, c in ipairs(clients()) do c:stop(true) end
  wait(function() return #clients() == 0 end)
end

local function unmap_all()
  for _, key in ipairs({ "a", "q", "u", "f", "la", "lq", "ld", "lz", "lj", "lo", "lx", "ll", "lt" }) do pcall(vim.keymap.del, "n", "<leader>m" .. key) end
end

-- A lackey client on a project with three files; `root` is where they are.
local root
local function started()
  root = vim.fn.resolve(vim.fn.tempname())
  vim.fn.mkdir(root .. "/.git", "p")
  vim.fn.mkdir(root .. "/models", "p")
  for _, name in ipairs({ "order.py", "refund.py", "invoice.py" }) do
    vim.fn.writefile({ "a = 1", "b = 2", "c = 3", "d = 4", "e = 5" }, root .. "/models/" .. name)
  end
  vim.cmd.edit(root .. "/models/order.py")
  wait(function() return #clients() == 1 and clients()[1].initialized end)
  return clients()[1]
end

local function uri(name) return vim.uri_from_fname(root .. "/models/" .. name) end

local function file(name, saved, line)
  return { uri = uri(name), relative = "models/" .. name, line = line or 2, added = 12, taken = 4, saved = saved, new = false }
end

-- A `sorcerer/task` message with CHANGES.
local function task(changes)
  return vim.tbl_extend("force", {
    task = "t7", title = "rename Order to Purchase", state = "running", standing = "working",
    text = "1 of 3 · writing invoice.py (212 lines) · $0.61",
    startedAt = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() - 252), earlierSeconds = 0,
    spentUsd = 0.61, capUsd = 2, home = { uri = uri("order.py"), line = 0 },
    steps = {
      { text = "models/order.py", state = "done" },
      { text = "models/invoice.py", state = "doing" },
      { text = "models/refund.py", state = "waiting" },
    },
    question = vim.NIL,
    files = { file("order.py", "unsaved"), file("invoice.py", "unsaved", 3), file("refund.py", "saved") },
    journal = {
      { seconds = 242, kind = "said", text = "Now the billing package: four files import Order." },
      { seconds = 245, kind = "step done", text = "models/order.py" },
      { seconds = 248, kind = "tool", text = "writing models/invoice.py" },
    },
  }, changes or {})
end

local function sent(c, view) c.handlers["sorcerer/task"](nil, view, { client_id = c.id }) end

-- What `lackey.taskState` answers, written where the fake reads it.
local function server_holds(view)
  vim.fn.writefile({ vim.json.encode(view) }, vim.env.FAKE_LSP_REPLIES .. "/workspace_executeCommand_lackey.taskState.json")
end

local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
end

local function open_it(view)
  server_holds(view)
  press("<leader>mlt")
  wait(function() return task_buffer.window() ~= nil end)
  return vim.api.nvim_win_get_buf(task_buffer.window())
end

local function lines_of(buf) return vim.api.nvim_buf_get_lines(buf, 0, -1, false) end
local function text_of(buf) return table.concat(lines_of(buf), "\n") end

local function row_of(buf, pattern)
  for row, line in ipairs(lines_of(buf)) do
    if line:find(pattern) then return row end
  end
end

local function cursor_on(buf, pattern)
  vim.api.nvim_set_current_win(task_buffer.window())
  vim.api.nvim_win_set_cursor(0, { assert(row_of(buf, pattern), pattern), 0 })
end

-- Every message the fake got, decoded.
local function log()
  local out = {}
  for _, line in ipairs(vim.fn.readfile(vim.env.FAKE_LSP_LOG)) do table.insert(out, vim.json.decode(line)) end
  return out
end

-- The `workspace/executeCommand` params of command COMMAND the fake got, as a list.
local function commands_run(command)
  return vim.tbl_filter(function(params) return params.command == command end,
    vim.tbl_map(function(m) return m.params end, vim.tbl_filter(function(m) return m.method == "workspace/executeCommand" end, log())))
end

local function saves_seen()
  return #vim.tbl_filter(function(m) return m.method == "textDocument/didSave" end, log())
end

describe("sorcerer.task_buffer", function()
  local said
  local real_notify = vim.notify
  before_each(function()
    stop_all()
    unmap_all()
    task_buffer.reset()
    corner.close()
    vim.cmd("silent! %bwipeout!")
    vim.cmd("silent! only")
    vim.env.FAKE_LSP_LOG = vim.fn.tempname()
    vim.env.FAKE_LSP_REPLIES = vim.fn.tempname()
    vim.fn.mkdir(vim.env.FAKE_LSP_REPLIES, "p")
    vim.env.FAKE_LSP_NAME = "lackey"
    sorcerer.setup({ scry = { enabled = false }, lackey = { enabled = true, cmd = { fake, "lsp" } } })
    said = {}
    vim.notify = function(msg) table.insert(said, msg) end
  end)
  after_each(function()
    vim.notify = real_notify
    task_buffer.reset()
    corner.close()
    vim.env.FAKE_LSP_NAME = nil
    vim.env.FAKE_LSP_REPLIES = nil
    unmap_all()
  end)

  it("<leader>mlt opens a read-only scratch buffer drawn from the message", function()
    started()
    local buf = open_it(task())
    assert.equals("lackey://task", vim.fn.bufname(buf))
    assert.is_false(vim.bo[buf].modifiable)
    assert.equals("nofile", vim.bo[buf].buftype)
    local lines = lines_of(buf)
    assert.matches("^lackey · rename Order to Purchase +running · 4m1[23]s · %$0%.61 of %$2%.00$", lines[1])
    assert.matches("1 of 3 · writing invoice.py %(212 lines%) · %$0%.61", lines[2])
    local text = text_of(buf)
    assert.matches("Steps  1 of 3", text)
    assert.matches("✔ models/order.py", text)
    assert.matches("◐ models/invoice.py", text)
    assert.matches("○ models/refund.py", text)
    assert.matches("Question\n  %(none%)", text)
    assert.matches("Files  3 touched · 2 not saved", text)
    assert.matches("● models/order.py +%+12 −4", text)
    assert.matches("● models/invoice.py +%+12 −4", text)
    assert.matches("  models/refund.py +%+12 −4", text)
    assert.matches("4m02s  said: Now the billing package: four files import Order.", text)
    assert.matches("4m05s  step done: models/order.py", text)
    assert.matches("4m08s  writing models/invoice.py", text)
    assert.matches("⏎ open   d diff   s save   S save all   a question   J whole journal   x stop   q close", text)
  end)

  it("says the question and where it is, and how a step list is missing", function()
    local c = started()
    open_it(task())
    sent(c, task({ question = { text = "Rename the table too?\nIt is used in billing.", uri = uri("order.py"), line = 11, inNote = false } }))
    local buf = task_buffer.buffer()
    assert.matches("Question\n  Rename the table too%?\n  in models/order.py:12\n", text_of(buf))
    assert.is_nil(text_of(buf):find("It is used in billing", 1, true))
    sent(c, task({ question = { text = "Which one?", uri = uri("order.py"), line = 0, inNote = true } }))
    assert.matches("Which one%?\n  in the task's note", text_of(buf))
    sent(c, task({ steps = {} }))
    assert.matches("Steps  no list kept · 3 files", text_of(buf))
  end)

  it("folds the waiting steps after the next one, and the fold opens", function()
    local c = started()
    local steps = { { text = "one", state = "done" }, { text = "two", state = "doing" }, { text = "three", state = "waiting" } }
    for n = 4, 14 do table.insert(steps, { text = "step " .. n, state = "waiting" }) end
    open_it(task({ steps = steps }))
    local buf = task_buffer.buffer()
    local three = row_of(buf, "three")
    local fourth = row_of(buf, "step 4")
    local last = row_of(buf, "step 14")
    local win = task_buffer.window()
    local function closed(row) return vim.api.nvim_win_call(win, function() return vim.fn.foldclosed(row) end) end
    assert.equals(-1, closed(three), "the next step is shown")
    assert.equals(fourth, closed(fourth))
    assert.equals(fourth, closed(last))
    assert.matches("○ …11 more", vim.api.nvim_win_call(win, function() return vim.fn.foldtextresult(fourth) end))
    vim.api.nvim_win_call(win, function() vim.cmd(fourth .. "foldopen") end)
    assert.equals(-1, closed(last))
    sent(c, task({ steps = steps }))
    assert.equals(-1, closed(last), "a redraw leaves open what the person opened")
  end)

  it("shows the whole journal: no entry is cut, older ones fold when they do not fit", function()
    local c = started()
    local journal = {}
    for n = 1, 300 do table.insert(journal, { seconds = n, kind = "said", text = "sentence " .. n }) end
    open_it(task({ journal = journal }))
    local buf = task_buffer.buffer()
    local win = task_buffer.window()
    for n = 1, 300 do assert.truthy(row_of(buf, "sentence " .. n .. "$"), "entry " .. n) end
    local function closed(row) return vim.api.nvim_win_call(win, function() return vim.fn.foldclosed(row) end) end
    assert.not_equals(-1, closed(row_of(buf, "sentence 1$")))
    assert.equals(-1, closed(row_of(buf, "sentence 300$")), "the newest is shown")
    local folded = vim.api.nvim_win_call(win, function() return vim.fn.foldtextresult(row_of(buf, "sentence 1$")) end)
    assert.matches("… %d+ earlier entries", folded)
    vim.api.nvim_win_call(win, function() vim.cmd("normal! zR") end)
    assert.equals(-1, closed(row_of(buf, "sentence 1$")))
    -- a journal that fits is not folded
    sent(c, task())
    assert.equals(-1, closed(row_of(buf, "said: Now the billing")))
  end)

  it("<CR> opens the file under the cursor at its first changed line", function()
    started()
    local buf = open_it(task())
    cursor_on(buf, "● models/invoice.py")
    press("<CR>")
    assert.equals(root .. "/models/invoice.py", vim.api.nvim_buf_get_name(0))
    assert.equals(4, vim.api.nvim_win_get_cursor(0)[1])
  end)

  it("d runs Show diff with the task and the file", function()
    started()
    local buf = open_it(task())
    cursor_on(buf, "● models/invoice.py")
    press("d")
    wait(function() return #commands_run("lackey.showDiff") == 1 end)
    assert.same({ "t7", root .. "/models/invoice.py" }, commands_run("lackey.showDiff")[1].arguments)
  end)

  it("s writes that buffer, S every unsaved one, and neither writes a saved file", function()
    local c = started()
    for _, name in ipairs({ "invoice.py", "refund.py" }) do vim.cmd.edit(root .. "/models/" .. name) end
    for _, name in ipairs({ "order.py", "invoice.py", "refund.py" }) do
      local b = vim.fn.bufnr(root .. "/models/" .. name)
      if b < 1 then vim.cmd.badd(root .. "/models/" .. name); b = vim.fn.bufnr(root .. "/models/" .. name) end
      vim.fn.bufload(b)
      vim.api.nvim_buf_set_lines(b, 0, 1, false, { "a = 99" })
    end
    local buf = open_it(task())
    assert.equals(0, saves_seen())
    cursor_on(buf, "● models/invoice.py")
    press("s")
    wait(function() return saves_seen() == 1 end)
    assert.is_false(vim.bo[vim.fn.bufnr(root .. "/models/invoice.py")].modified)
    assert.is_true(vim.bo[vim.fn.bufnr(root .. "/models/order.py")].modified)
    cursor_on(buf, "  models/refund.py")
    press("s")
    assert.matches("refund.py is saved", said[#said])
    assert.equals(1, #vim.tbl_filter(function(m) return m.method == "textDocument/didSave" end, log()))
    -- every one of the task's files not saved: order.py (invoice.py now is)
    sent(c, task({ files = { file("order.py", "unsaved"), file("invoice.py", "saved"), file("refund.py", "saved") } }))
    press("S")
    wait(function() return saves_seen() == 2 end)
    assert.is_false(vim.bo[vim.fn.bufnr(root .. "/models/order.py")].modified)
    assert.is_true(vim.bo[vim.fn.bufnr(root .. "/models/refund.py")].modified, "a saved file is not written again")
  end)

  it("S writes what Keep this task's sorcerer/save writes: the unsaved files with unsaved text", function()
    local c = started()
    for _, name in ipairs({ "invoice.py", "refund.py" }) do vim.cmd.edit(root .. "/models/" .. name) end
    local function change_all()
      for _, name in ipairs({ "order.py", "invoice.py", "refund.py" }) do
        vim.api.nvim_buf_set_lines(vim.fn.bufnr(root .. "/models/" .. name), 0, 1, false, { "a = " .. math.random(1000) })
      end
    end
    local function modified()
      return vim.tbl_map(function(name) return vim.bo[vim.fn.bufnr(root .. "/models/" .. name)].modified end, { "order.py", "invoice.py", "refund.py" })
    end
    open_it(task({ files = { file("order.py", "unsaved"), file("invoice.py", "unsaved"), file("refund.py", "saved"), file("lost.py", "closedUnsaved") } }))
    -- what Keep this task asks for: the files not saved, the lost one left out
    change_all()
    c.handlers["sorcerer/save"](nil, { uris = { uri("order.py"), uri("invoice.py") } }, { client_id = c.id })
    local by_keep = modified()
    change_all()
    vim.api.nvim_set_current_win(task_buffer.window())
    press("S")
    assert.same(by_keep, modified())
    assert.same({ false, false, true }, modified())
  end)

  it("says a file closed unsaved has nothing to save, and s writes nothing there", function()
    local c = started()
    vim.api.nvim_buf_set_lines(vim.fn.bufnr(root .. "/models/order.py"), 0, 1, false, { "a = 99" })
    local buf = open_it(task({ files = { file("order.py", "unsaved"), file("invoice.py", "closedUnsaved") } }))
    assert.matches("✗ models/invoice.py +%+12 −4 +closed unsaved: the task's change is lost", text_of(buf))
    assert.matches("Files  2 touched · 1 not saved", text_of(buf), "a lost write is not counted as not saved")
    cursor_on(buf, "✗ models/invoice.py")
    press("s")
    assert.matches("invoice.py was closed without saving: the task's change is lost, there is nothing to save", said[#said])
    vim.wait(200)
    assert.equals(0, saves_seen())
    -- S writes the one file that can be saved: order.py, and nothing for the lost one
    press("S")
    wait(function() return saves_seen() == 1 end)
    vim.wait(200)
    assert.equals(1, saves_seen())
    assert.is_not_nil(c)
  end)

  for _, where in ipairs({ "inline", "in the task's note" }) do
    it("a runs the command <leader>mlr runs, from the window that shows code, for a question " .. where, function()
      started()
      local in_note = where ~= "inline"
      open_it(task({ question = { text = "Rename the table too?", uri = uri("refund.py"), line = 3, inNote = in_note } }))
      -- the answer line the real server puts the cursor on (0-based line 4, column 0)
      local at = { line = 4, character = 0 }
      vim.fn.writefile({ vim.json.encode({ uri = uri("refund.py"), takeFocus = true, selection = { start = at, ["end"] = at } }) },
        vim.env.FAKE_LSP_REPLIES .. "/window_showDocument.json")
      local code_window = vim.fn.win_getid(vim.fn.winnr("#"))
      vim.api.nvim_set_current_win(task_buffer.window())
      press("a")
      wait(function() return #commands_run("lackey.goToQuestion") == 1 end)
      wait(function() return vim.api.nvim_buf_get_name(0) == root .. "/models/refund.py" end)
      assert.equals(5, vim.api.nvim_win_get_cursor(0)[1], "the cursor is on the answer line")
      assert.equals(code_window, vim.api.nvim_get_current_win(), "the jump is made in the code window")
    end)
  end

  it("a with no open question says so and runs nothing", function()
    started()
    open_it(task())
    vim.api.nvim_set_current_win(task_buffer.window())
    press("a")
    assert.matches("no open question", said[#said])
    assert.equals(0, #commands_run("lackey.goToQuestion"))
  end)

  it("J runs Show journal and x runs Stop this task, for the task shown", function()
    started()
    open_it(task())
    vim.api.nvim_set_current_win(task_buffer.window())
    press("J")
    wait(function() return #commands_run("lackey.journal") == 1 end)
    assert.same({ "t7" }, commands_run("lackey.journal")[1].arguments)
    press("x")
    wait(function() return #commands_run("lackey.stop") == 1 end)
    assert.same({ "t7" }, commands_run("lackey.stop")[1].arguments)
  end)

  it("x says so when the task is not running", function()
    started()
    open_it(task({ state = "done", standing = "ended" }))
    vim.api.nvim_set_current_win(task_buffer.window())
    press("x")
    assert.matches("not running", said[#said])
    assert.equals(0, #commands_run("lackey.stop"))
  end)

  it("q closes the window", function()
    started()
    open_it(task())
    vim.api.nvim_set_current_win(task_buffer.window())
    press("q")
    assert.is_nil(task_buffer.window())
  end)

  it("redraws on a new message and keeps the cursor on the same file", function()
    local c = started()
    local buf = open_it(task())
    cursor_on(buf, "models/refund.py  ")
    local before = vim.api.nvim_win_get_cursor(0)[1]
    -- a new file written above it moves its row down
    sent(c, task({ files = { file("order.py", "unsaved"), file("invoice.py", "saved"), file("refund.py", "saved"), vim.tbl_extend("force", file("order.py", "saved"), { uri = uri("extra.py"), relative = "models/extra.py" }) } }))
    local after = vim.api.nvim_win_get_cursor(task_buffer.window())[1]
    assert.equals(before, after)
    assert.matches("refund.py", lines_of(buf)[after])
    sent(c, task({ files = { file("refund.py", "saved"), file("order.py", "unsaved"), file("invoice.py", "saved") } }))
    assert.matches("refund.py", lines_of(buf)[vim.api.nvim_win_get_cursor(task_buffer.window())[1]])
    sent(c, task({ state = "done", standing = "ended", earlierSeconds = 252, text = "lackey: done · rename Order to Purchase" }))
    assert.matches("done · 4m12s · %$0%.61 of %$2%.00$", lines_of(buf)[1])
    assert.matches("lackey: done · rename Order to Purchase", lines_of(buf)[2])
  end)

  it("a view of an older finished task does not take the place of the task going", function()
    local c = started()
    local buf = open_it(task())
    sent(c, task({ task = "t3", title = "an older task", state = "kept", standing = "ended", text = "lackey: kept" }))
    assert.matches("rename Order to Purchase", lines_of(buf)[1])
    sent(c, task({ task = "t8", title = "a newer task" }))
    assert.matches("a newer task", lines_of(buf)[1])
  end)

  it("waiting for an answer says so in the header, with the clock standing still", function()
    local c = started()
    local buf = open_it(task())
    sent(c, task({ state = "waiting", standing = "waitingForAnswer", earlierSeconds = 720, text = "lackey: waiting for your answer" }))
    assert.matches("waiting for your answer · 12m00s · %$0%.61 of %$2%.00$", lines_of(buf)[1])
  end)

  it("a spend counted high says so in the header, running and once ended", function()
    local c = started()
    local buf = open_it(task({ pricing = "unknownCountedHigh" }))
    assert.matches("%$0%.61 of %$2%.00 %(price unknown, counted high%)$", lines_of(buf)[1])
    sent(c, task({ state = "stopped", standing = "ended", pricing = "unknownCountedHigh", spentUsd = 2.1,
      text = "lackey: stopped" }))
    assert.matches("stopped .*%$2%.10 of %$2%.00 %(price unknown, counted high%)$", lines_of(buf)[1])
  end)

  it("ticks its clock once a second while the agent runs", function()
    started()
    local buf = open_it(task({ startedAt = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() - 5) }))
    local first = lines_of(buf)[1]
    wait(function() return lines_of(buf)[1] ~= first end, 2500)
    assert.matches("running · [67]s · ", lines_of(buf)[1])
  end)

  it("opened cold it asks lackey.taskState, and null says lackey: no task", function()
    started()
    press("<leader>mlt")
    wait(function() return #said > 0 end)
    assert.equals("lackey: no task", said[1])
    assert.equals(1, #commands_run("lackey.taskState"))
    assert.is_nil(task_buffer.window())
    open_it(task())
    assert.equals(2, #commands_run("lackey.taskState"))
  end)

  it("a message while the buffer is not shown opens nothing", function()
    local c = started()
    sent(c, task())
    assert.is_nil(task_buffer.window())
  end)

  it("a task parked on its question with every file saved shows waiting, its question, and S saves nothing", function()
    started()
    local buf = open_it(task({
      state = "waiting", standing = "waitingForAnswer", earlierSeconds = 720, text = "lackey: waiting for your answer",
      question = { text = "Refuse at two hours, or at one?", uri = uri("order.py"), line = 4, inNote = false },
      files = { file("order.py", "saved"), file("invoice.py", "saved") },
    }))
    assert.matches("waiting for your answer · 12m00s", lines_of(buf)[1])
    assert.truthy(row_of(buf, "^  Refuse at two hours, or at one%?$"))
    assert.truthy(row_of(buf, "in models/order.py:5"))
    assert.truthy(row_of(buf, "0 not saved"))
    vim.api.nvim_set_current_win(task_buffer.window())
    press("S")
    vim.wait(200)
    assert.equals("lackey: no file to save", said[#said])
    assert.equals(0, saves_seen())
    assert.equals(0, #commands_run("lackey.stop"))
    assert.matches("waiting for your answer", lines_of(buf)[1])
  end)

  it("the corner line takes a click to open the buffer", function()
    local c = started()
    vim.o.mouse = "a"
    sent(c, task())
    server_holds(task())
    vim.cmd.redraw()
    local win = corner.window()
    local at = vim.api.nvim_win_get_position(win)
    -- a real click, as the terminal sends it, on the line's last cell (getchar takes it from the
    -- input, as Neovim's own loop would, and the spec goes on)
    vim.api.nvim_input_mouse("left", "press", "", 0, at[1], at[2] + vim.api.nvim_win_get_width(win) - 1)
    vim.fn.getchar()
    wait(function() return task_buffer.window() ~= nil end)
    assert.equals(1, #commands_run("lackey.taskState"))
    -- a click anywhere else opens nothing more
    task_buffer.close()
    vim.cmd.redraw()
    vim.api.nvim_input_mouse("left", "press", "", 0, 0, 0)
    vim.fn.getchar()
    vim.wait(300)
    assert.is_nil(task_buffer.window())
    assert.equals(1, #commands_run("lackey.taskState"))
  end)

  it("closed and opened again, it keeps its folds closed and is drawn afresh", function()
    local c = started()
    local journal = {}
    for n = 1, 300 do table.insert(journal, { seconds = n, kind = "said", text = "sentence " .. n }) end
    local buf = open_it(task({ journal = journal }))
    vim.api.nvim_set_current_win(task_buffer.window())
    press("q")
    assert.is_nil(task_buffer.window())
    -- a message while it is closed is not drawn; the reopening asks the server
    sent(c, task({ journal = journal, title = "while closed" }))
    open_it(task({ journal = journal, title = "asked again" }))
    assert.equals(buf, task_buffer.buffer())
    assert.matches("asked again", lines_of(buf)[1])
    local closed = vim.api.nvim_win_call(task_buffer.window(), function() return vim.fn.foldclosed(row_of(buf, "sentence 1$")) end)
    assert.not_equals(-1, closed, "the older entries are folded again")
  end)

  it("another task's view, ended or waiting, does not take the place of the task whose agent runs", function()
    local c = started()
    local buf = open_it(task())
    sent(c, task({ task = "t3", title = "a parked task", state = "waiting", standing = "waitingForAnswer", text = "lackey: waiting" }))
    assert.matches("rename Order to Purchase", lines_of(buf)[1])
    -- once the running task has ended, the next task's view is drawn
    sent(c, task({ state = "done", standing = "ended", text = "lackey: done" }))
    sent(c, task({ task = "t3", title = "a parked task", state = "waiting", standing = "waitingForAnswer", text = "lackey: waiting" }))
    assert.matches("a parked task", lines_of(buf)[1])
  end)

  it("a redraw keeps the lines in view where the person scrolled them", function()
    local c = started()
    local journal = {}
    for n = 1, 300 do table.insert(journal, { seconds = n, kind = "said", text = "sentence " .. n }) end
    local buf = open_it(task({ journal = journal }))
    local win = task_buffer.window()
    vim.api.nvim_set_current_win(win)
    vim.cmd("normal! zR")
    cursor_on(buf, "sentence 150$")
    vim.cmd("normal! zt")
    local top = vim.fn.line("w0")
    table.insert(journal, { seconds = 301, kind = "said", text = "sentence 301" })
    sent(c, task({ journal = journal }))
    assert.matches("sentence 150$", lines_of(buf)[vim.api.nvim_win_get_cursor(win)[1]])
    assert.equals(top, vim.api.nvim_win_call(win, function() return vim.fn.line("w0") end))
  end)
end)
