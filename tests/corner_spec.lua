-- The corner line: drawn from lackey's `sorcerer/task` in a float at the bottom right that never
-- takes the cursor, its clock ticked here from the task's start, ending with the key that shows
-- the task; the warning colour while it waits for an answer; gone when the task ends, and never
-- drawn with `working = { corner = false }`. The fake `lackey lsp` is the fake-lsp.
local sorcerer = require("sorcerer")
local corner = require("sorcerer.corner")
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

-- A lackey client on a file of a new project.
local function started()
  local root = vim.fn.resolve(vim.fn.tempname())
  vim.fn.mkdir(root .. "/.git", "p")
  vim.fn.writefile({ "x = 1" }, root .. "/a.py")
  vim.cmd.edit(root .. "/a.py")
  wait(function() return #clients() == 1 and clients()[1].initialized end)
  return clients()[1]
end

-- A `sorcerer/task` message for a task that started SECONDS_AGO, with CHANGES.
local function task(seconds_ago, changes)
  return vim.tbl_extend("force", {
    task = "t7", title = "rename Order to Purchase", state = "running", standing = "working",
    text = "5 of 16 · writing invoice.py (212 lines) · $0.61",
    startedAt = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() - seconds_ago), earlierSeconds = 0,
    spentUsd = 0.61, capUsd = 2, home = { uri = "file:///p/a.py", line = 0 },
    steps = {}, question = vim.NIL, files = {}, journal = {},
  }, changes or {})
end

local function sent(c, view) c.handlers["sorcerer/task"](nil, view, { client_id = c.id }) end

local function line_drawn()
  local win = corner.window()
  return win and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)[1]
end

describe("sorcerer.corner", function()
  before_each(function()
    stop_all()
    unmap_all()
    corner.close()
    vim.cmd("silent! %bwipeout!")
    vim.env.FAKE_LSP_LOG = vim.fn.tempname()
    vim.env.FAKE_LSP_NAME = "lackey"
    sorcerer.setup({ scry = { enabled = false }, lackey = { enabled = true, cmd = { fake, "lsp" } } })
  end)
  after_each(function()
    corner.close()
    vim.env.FAKE_LSP_NAME = nil
    unmap_all()
  end)

  it("appears on the first sorcerer/task, at the bottom right, and never takes focus", function()
    local c = started()
    local before = vim.api.nvim_get_current_win()
    local columns = vim.o.columns
    vim.o.columns = 200
    assert.is_nil(corner.window())
    sent(c, task(252))
    local win = corner.window()
    assert.truthy(win)
    assert.equals(before, vim.api.nvim_get_current_win())
    local config = vim.api.nvim_win_get_config(win)
    assert.equals("editor", config.relative)
    assert.is_false(config.focusable)
    assert.equals(1, config.height)
    local drawn = line_drawn()
    vim.o.columns = columns
    assert.matches("^⟳ lackey: rename Order to Purchase · 5 of 16 · writing invoice.py %(212 lines%) · %$0.61 · 4m1[23]s · <leader>mlt$", drawn)
    assert.equals(200, config.col)
  end)

  it("ticks its clock from startedAt, with a resumed task's earlier seconds", function()
    local view = task(0, { startedAt = "2026-12-03T22:14:05Z" })
    local started_at = 1796336045 -- 2026-12-03T22:14:05Z
    assert.matches(" · 0s · ", corner.text(view, started_at))
    assert.matches(" · 4m12s · ", corner.text(view, started_at + 252))
    assert.matches(" · 10m05s · ", corner.text(vim.tbl_extend("force", view, { earlierSeconds = 600 }), started_at + 5))
    -- waiting on its question: every run's seconds, standing still
    local waiting = vim.tbl_extend("force", view, { state = "waiting", standing = "waitingForAnswer", earlierSeconds = 720 })
    assert.matches(" · 12m00s · ", corner.text(waiting, started_at + 3600))
    local c = started()
    sent(c, task(5))
    local first = line_drawn()
    wait(function() return line_drawn() ~= first end, 2500)
    assert.matches(" · [67]s · ", line_drawn())
  end)

  it("ends with the task key, and with none when it is not bound", function()
    local c = started()
    sent(c, task(1))
    assert.matches(" · <leader>mlt$", line_drawn())
    corner.close()
    sorcerer.setup({ scry = { enabled = false }, lackey = { enabled = true, cmd = { fake, "lsp" } }, keys = { lackey_task = false } })
    sent(c, task(1))
    assert.matches(" · %ds$", line_drawn())
  end)

  it("turns to the warning colour while the task waits for your answer", function()
    local c = started()
    sent(c, task(1))
    assert.matches("SorcererCorner$", vim.wo[corner.window()].winhighlight)
    sent(c, task(1, { standing = "waitingForAnswer", text = "waiting for your answer · $0.61" }))
    assert.matches("SorcererCornerWaiting", vim.wo[corner.window()].winhighlight)
    assert.equals("WarningMsg", vim.api.nvim_get_hl(0, { name = "SorcererCornerWaiting", link = true }).link)
  end)

  it("closes when the task ends", function()
    local c = started()
    sent(c, task(1))
    assert.truthy(corner.window())
    sent(c, task(1, { standing = "ended", state = "done", text = "lackey: done · rename Order to Purchase" }))
    assert.is_nil(corner.window())
  end)

  it("comes back for the next task once the last one ended", function()
    local c = started()
    sent(c, task(1))
    sent(c, task(1, { standing = "ended", state = "done", text = "lackey: done · rename Order to Purchase" }))
    assert.is_nil(corner.window())
    sent(c, task(0, { task = "t8", title = "add a test" }))
    assert.matches("a test · 5 of 16 · ", line_drawn())
    wait(function() return line_drawn():match(" · [12]s · ") ~= nil end, 2500)
  end)

  it("closes when the server exits mid-task", function()
    local c = started()
    sent(c, task(1))
    assert.truthy(corner.window())
    c:stop(true)
    wait(function() return corner.window() == nil end)
  end)

  it("is cut on the left to the editor's width", function()
    local c = started()
    local columns = vim.o.columns
    vim.o.columns = 40
    sent(c, task(1))
    local drawn = line_drawn()
    vim.o.columns = columns
    assert.equals(40, vim.fn.strdisplaywidth(drawn))
    assert.matches("^…", drawn)
    assert.matches("<leader>mlt$", drawn)
  end)

  it("is absent with working.corner = false", function()
    sorcerer.setup({ scry = { enabled = false }, lackey = { enabled = true, cmd = { fake, "lsp" } }, working = { corner = false } })
    local c = started()
    sent(c, task(1))
    assert.is_nil(corner.window())
  end)

  it("tells the server lackey handles sorcerer/task", function()
    local c = started()
    assert.truthy(vim.tbl_contains(c.config.init_options.handles, "sorcerer/task"))
  end)
end)
