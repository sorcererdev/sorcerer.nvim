-- What the spellbook window and apply specs share: the fake server, a temp project, canned
-- replies, the log of commands, the scripted pickers and pressing a buffer's own keys.
local S = {}

S.fake = vim.fn.fnamemodify("tests/fake-lsp", ":p")

function S.wait(pred, ms) assert(vim.wait(ms or 5000, pred, 10), "timed out") end

function S.clients(name) return vim.lsp.get_clients({ name = name or "spellbook" }) end

-- a temp project: ".git" at the top, src/a.py, src/b.py and notes.txt
function S.project()
  local root = vim.fn.resolve(vim.fn.tempname())
  vim.fn.mkdir(root .. "/.git", "p")
  vim.fn.mkdir(root .. "/src", "p")
  vim.fn.writefile({ "def f(x):", "    pass", "" }, root .. "/src/a.py")
  vim.fn.writefile({ "x = 1" }, root .. "/src/b.py")
  vim.fn.writefile({ "notes" }, root .. "/notes.txt")
  return root
end

function S.stop_all()
  for _, name in ipairs({ "spellbook", "conjure", "scry" }) do
    for _, c in ipairs(S.clients(name)) do c:stop(true) end
  end
  S.wait(function() return #S.clients() == 0 end)
end

-- Write the fake server's canned replies into a fresh directory: COMMANDS maps a command to its
-- reply, FILES a file name to its JSON (`workspace_applyEdit.json`, `spellbook_form_by_given.json`).
function S.replies(commands, files)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  for name, value in pairs(commands) do
    vim.fn.writefile({ vim.json.encode(value) }, dir .. "/workspace_executeCommand_" .. name .. ".json")
  end
  for name, value in pairs(files or {}) do
    vim.fn.writefile({ vim.json.encode(value) }, dir .. "/" .. name)
  end
  vim.env.FAKE_LSP_REPLIES = dir
end

-- the arguments of each executeCommand of NAME the fake logged, in order
function S.logged(log, name)
  local found = {}
  if vim.fn.filereadable(log) == 0 then return found end
  for _, line in ipairs(vim.fn.readfile(log)) do
    local msg = vim.json.decode(line)
    if msg.method == "workspace/executeCommand" and msg.params.command == name then table.insert(found, msg.params.arguments) end
  end
  return found
end

function S.floats()
  local found = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= "" then table.insert(found, win) end
  end
  return found
end

function S.close_floats()
  for _, win in ipairs(S.floats()) do
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
end

-- run the buffer-local normal-mode map KEY of BUF
function S.press(buf, key)
  vim.api.nvim_buf_call(buf, function() vim.fn.maparg(key, "n", false, true).callback() end)
end

-- The scripted pickers: ANSWERS is consumed in order; a number picks that item of a select, a
-- string is the text of an input, false cancels. Returns the log of what was asked (a select
-- logs its items as given and as `shown`, through its `format_item`).
function S.pickers(answers)
  local asked = { select = {}, input = {} }
  local function next_answer() return table.remove(answers, 1) end
  vim.ui.select = function(items, o, cb)
    local shown = vim.tbl_map(o.format_item or tostring, items)
    table.insert(asked.select, { items = items, shown = shown, prompt = o.prompt })
    local a = next_answer()
    cb(a and items[a] or nil, a or nil)
  end
  vim.ui.input = function(o, cb)
    table.insert(asked.input, { prompt = o.prompt, default = o.default })
    local a = next_answer()
    cb(a or nil)
  end
  return asked
end

return S
