-- lackey's language server: `lackey lsp`, a coding agent whose whole interface is the
-- editor. It answers and checks what you write, offers what you ask for, and runs
-- a task in your buffers when you accept: every change lands through `workspace/applyEdit`,
-- undoable. Like conjure it needs, from this client:
--   * `debounce_text_changes = 0`: Neovim sends `didChange` at once, so a task's write never
--     lands over what you typed a moment ago, and your edits reach the agent after its next tool;
--   * lackey attached to every buffer under the project root (a file a task opens included).
-- It draws five notifications the server sends only to a client that lists them in
-- `init_options.handles`:
--   * `sorcerer/ghost` { uri, line (from 0), lines }: grey lines below `line` (`virt_lines`),
--     gone at your next edit of that line, or when `lines` is empty;
--   * `sorcerer/note` { uri }: a note opened in a vertical split beside the code, the cursor
--     left where it was: a task's, or an answer Jev placed in a note (it lands by itself); a
--     note already in a window is read again from the disk instead of split again;
--   * `sorcerer/showDiff` { uri, before, title }: the file before the task against now, a
--     scratch buffer and the live one side by side in diff mode, in a tab of their own;
--   * `sorcerer/task` { task, title, state, standing, text, startedAt, … }: the running task's
--     whole state, drawn as the corner line (corner.lua) and in the task buffer (task_buffer.lua);
--   * `sorcerer/save` { uris }: *Keep this task* asks you to save the files the task wrote;
--     each listed buffer that is loaded and has unsaved text is written, no other (lackey never
--     saves by itself). The task buffer's `s` and `S` save the same way.
-- Everything else (marks, code actions, the picker, edits) is Neovim's own.
local M = {}

M.ghost_ns = vim.api.nvim_create_namespace("sorcerer_ghost")
M.handled = { "sorcerer/ghost", "sorcerer/note", "sorcerer/showDiff", "sorcerer/task", "sorcerer/save" }

local opts = nil
-- the work lackey reports: token -> message, and the token that spoke last
local work, latest = {}, nil
-- the ghosts drawn: buf -> { [line] = extmark id }
local ghosts = {}

function M.root(buf)
  return vim.fs.root(buf, ".sorcerer") or vim.fs.root(buf, ".git")
end

-- Lackey's marks are messages without "lackey: " in front: their source is `lackey` and an
-- editor prints it, but Neovim shows a source only when asked. So where Neovim draws a diagnostic
-- (inline text, virtual lines, the float) lackey's carry their source in front
-- (`lackey: I can do this · ~$0.50 · sonnet`), unless the person's config of that display says
-- `source` itself (then Neovim does it). This wraps the drawing, so it holds whenever and however
-- a display is turned on, and a display turned off stays off.
local LABEL = "lackey: "

local function labelled(diagnostics)
  return vim.tbl_map(function(d)
    if d.source ~= "lackey" then return d end
    return vim.tbl_extend("force", d, { message = LABEL .. d.message })
  end, diagnostics)
end

-- What each wrapper replaced, kept outside this module (keyed by the wrapper, weakly) so that
-- a module reload (`:Lazy reload`) wraps the original again instead of the wrapper.
_G.sorcerer_label_originals = _G.sorcerer_label_originals or setmetatable({}, { __mode = "k" })
local originals = _G.sorcerer_label_originals

local function label_handler(name)
  local handler = vim.diagnostic.handlers[name]
  if not handler or not handler.show then return end
  local show = originals[handler.show] or handler.show
  handler.show = function(namespace, bufnr, diagnostics, handler_opts)
    -- the handler gets every display's options, its own under its name
    local own = type(handler_opts) == "table" and handler_opts[name]
    local sources_itself = type(own) == "table" and own.source ~= nil
    return show(namespace, bufnr, sources_itself and diagnostics or labelled(diagnostics), handler_opts)
  end
  originals[handler.show] = show
end

-- The float is no handler: `vim.diagnostic.open_float` takes a `format` of the message, so a
-- lackey diagnostic gets its label in front there, after the person's own `format`.
local function label_float()
  local open_float = originals[vim.diagnostic.open_float] or vim.diagnostic.open_float
  vim.diagnostic.open_float = function(...)
    local args = { ... }
    local at = type(args[1]) == "table" and 1 or (type(args[2]) == "table" and 2 or nil)
    local given = at and args[at] or {}
    local global = vim.diagnostic.config().float
    local settings = vim.tbl_extend("force", type(global) == "table" and global or {}, given)
    if settings.source == nil then
      local format = settings.format
      given = vim.tbl_extend("force", given, {
        format = function(d)
          local message = format and format(d) or d.message
          return d.source == "lackey" and message and (LABEL .. message) or message
        end,
      })
      args[at or 1] = given
    end
    return open_float(unpack(args, 1, math.max(#args, at or 1)))
  end
  originals[vim.diagnostic.open_float] = open_float
end

function M.label_marks()
  for _, name in ipairs({ "virtual_text", "virtual_lines" }) do label_handler(name) end
  label_float()
end

-- The client config lackey adds to sorcerer/working's: the notifications it handles.
function M.client_config()
  local config = require("sorcerer.working").client_config()
  config.init_options.handles = vim.deepcopy(M.handled)
  -- the key that opens a long answer, so its mark can say it (`<leader>mlo opens the whole answer`)
  -- and the keys that go to a question and send an answer, so a question can say them
  local keys = require("sorcerer.keys")
  config.init_options.keys = {
    openAnswer = keys.lhs("lackey_open_answer"),
    goToQuestion = keys.lhs("lackey_question"),
    sendAnswer = keys.lhs("do"),
  }
  config.handlers["sorcerer/ghost"] = function(_, result) M.ghost(result) end
  config.handlers["sorcerer/note"] = function(_, result) M.note(result) end
  config.handlers["sorcerer/showDiff"] = function(_, result) M.show_diff(result) end
  config.handlers["sorcerer/save"] = function(_, result) M.save(result) end
  config.handlers["sorcerer/task"] = function(_, result)
    require("sorcerer.corner").show(result)
    require("sorcerer.task_buffer").update(result)
  end
  -- a server that exits mid-task says no more: its corner line goes with its marks
  local working_exit = config.on_exit
  config.on_exit = function(code, signal, client_id)
    working_exit(code, signal, client_id)
    vim.schedule(function() require("sorcerer.corner").close() end)
  end
  return config
end

-- Attach lackey to buffer BUF when it is enabled and BUF names a file (on disk or not yet,
-- but no other scheme) under a project root.
function M.attach(buf)
  if not opts or not opts.enabled then return end
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then return end
  local name = vim.api.nvim_buf_get_name(buf)
  -- a file need not be on disk yet: a file lackey's edit creates is only a buffer in Neovim
  -- (CreateFile with ignoreIfExists writes nothing), and lackey must see it to check it landed
  if name == "" or name:match("^%a[%w+.-]*://") then return end
  local root = M.root(buf)
  if not root then return end
  if not require("sorcerer.program").runnable("lackey", opts.cmd) then return end
  vim.lsp.start(
    vim.tbl_extend("error", {
      name = "lackey",
      cmd = opts.cmd,
      root_dir = root,
      flags = { debounce_text_changes = 0 },
    }, M.client_config()),
    { bufnr = buf }
  )
end

local function loaded_buffer(uri)
  local buf = vim.fn.bufnr(vim.uri_to_fname(uri))
  if buf > 0 and vim.api.nvim_buf_is_loaded(buf) then return buf end
end

-- Grey lines under a line, not in the buffer; an empty list takes them away.
function M.ghost(result)
  if not result or not result.uri then return end
  local buf = loaded_buffer(result.uri)
  if not buf then return end
  ghosts[buf] = ghosts[buf] or {}
  local line = result.line or 0
  local old = ghosts[buf][line]
  if old then pcall(vim.api.nvim_buf_del_extmark, buf, M.ghost_ns, old) end
  ghosts[buf][line] = nil
  local lines = result.lines or {}
  if #lines == 0 or line >= vim.api.nvim_buf_line_count(buf) then return end
  local virt = {}
  for _, text in ipairs(lines) do table.insert(virt, { { text, "SorcererGhost" } }) end
  ghosts[buf][line] = vim.api.nvim_buf_set_extmark(buf, M.ghost_ns, line, 0, { virt_lines = virt })
end

-- Your edit of a line with a ghost under it takes the ghost away. The line is the cursor's in
-- the window showing the buffer, which need not be the current window; a buffer no window
-- shows keeps its ghosts.
local function clear_edited_ghost(buf)
  local marks = ghosts[buf]
  if not marks then return end
  local win = vim.fn.bufwinid(buf)
  if win == -1 then return end
  local cursor = vim.api.nvim_win_get_cursor(win)[1] - 1
  local id = marks[cursor]
  if id then
    pcall(vim.api.nvim_buf_del_extmark, buf, M.ghost_ns, id)
    marks[cursor] = nil
  end
end

-- The agent's note, in a vertical split beside the code; the cursor stays where it was.
function M.note(result)
  if not result or not result.uri then return end
  -- a task adds each reply to its one note: a note already loaded is read again from the disk
  -- (unless it has changes not saved: the server adds to that buffer itself and leaves the
  -- file alone), and one already in a window of this tab is not split a second time
  local buf = loaded_buffer(result.uri)
  if buf and not vim.bo[buf].modified then pcall(vim.cmd, "checktime " .. buf) end
  if buf and vim.tbl_contains(vim.fn.tabpagebuflist(), buf) then return end
  local back = vim.api.nvim_get_current_win()
  vim.cmd("vsplit " .. vim.fn.fnameescape(vim.uri_to_fname(result.uri)))
  if vim.api.nvim_win_is_valid(back) then vim.api.nvim_set_current_win(back) end
end

-- Write each buffer RESULT.uris lists that is loaded and has unsaved text, and no other.
-- Returns how many were written (0 when none had unsaved text). The task buffer's `s` and `S`
-- save through it too, so they and *Keep this task* write the same buffers.
function M.save(result)
  local written = 0
  for _, uri in ipairs(result and result.uris or {}) do
    local buf = loaded_buffer(uri)
    if buf and vim.bo[buf].modified then
      vim.api.nvim_buf_call(buf, function() vim.cmd("silent update") end)
      written = written + 1
    end
  end
  return written
end

-- The file before the task against the live buffer, in diff mode, side by side.
function M.show_diff(result)
  if not result or not result.uri then return end
  -- in a tab of its own (`:tabclose` ends it), so the window you were in, unsaved or not, stays
  local buf = vim.fn.bufadd(vim.uri_to_fname(result.uri))
  vim.fn.bufload(buf)
  vim.bo[buf].buflisted = true
  vim.cmd("tab sbuffer " .. buf)
  local live = vim.api.nvim_get_current_win()
  local filetype = vim.bo.filetype
  vim.cmd("leftabove vnew")
  local scratch = vim.api.nvim_get_current_buf()
  vim.bo[scratch].buftype = "nofile"
  vim.bo[scratch].bufhidden = "wipe"
  vim.bo[scratch].swapfile = false
  local before = vim.split(result.before or "", "\n", { plain = true })
  if before[#before] == "" then table.remove(before) end
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, before)
  vim.bo[scratch].modifiable = false
  vim.bo[scratch].filetype = filetype
  pcall(vim.api.nvim_buf_set_name, scratch, result.title or "lackey: before")
  vim.cmd("diffthis")
  vim.api.nvim_set_current_win(live)
  vim.cmd("diffthis")
end

-- Show task: the task buffer (task_buffer.lua), on the task the server holds; `lackey: no task`
-- when nothing runs and nothing is marked.
function M.show_task()
  require("sorcerer.task_buffer").open()
end

-- "lackey: <message>" while a task runs, else "".
function M.status()
  local message = latest and work[latest]
  return message and ("lackey: " .. message) or ""
end

local function follow_progress(ev)
  local client = vim.lsp.get_client_by_id(ev.data.client_id)
  if not client or client.name ~= "lackey" then return end
  local params = ev.data.params or {}
  local value, token = params.value or {}, tostring(params.token)
  if value.kind == "end" then
    work[token] = nil
    if latest == token then latest = next(work) end
  elseif type(value.message) == "string" then
    work[token] = value.message
    latest = token
  end
end

function M.set_highlights()
  vim.api.nvim_set_hl(0, "SorcererGhost", { link = "Comment", default = true })
end

-- OPTS is the `lackey` table of setup.
function M.setup(o)
  opts = o
  M.label_marks()
  work, latest, ghosts = {}, nil, {}
  M.set_highlights()
  local group = vim.api.nvim_create_augroup("sorcerer_lackey", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = M.set_highlights })
  vim.api.nvim_create_autocmd("LspProgress", { group = group, callback = follow_progress })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = group,
    callback = function(a) clear_edited_ghost(a.buf) end,
  })
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "BufWritePost", "BufEnter" }, {
    group = group,
    callback = function(a) M.attach(a.buf) end,
  })
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then M.attach(buf) end
  end
end

return M
