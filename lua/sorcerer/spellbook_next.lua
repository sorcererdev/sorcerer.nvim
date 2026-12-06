-- The next step of an aggregate, from code: the code lens on the root's type, the first
-- lightbulb action and the key `<leader>mbn` all run the server's `spellbook.next [root, what?]`,
-- and the editor does what the server's status says to do next (`next.do`) instead of the
-- server doing it. The command carries only the root, so the status is asked again at the click
-- and an action never runs stale.
--
-- What `next.do` can be, as the server sends it:
--   { form = { generator, given } }   open the generator's form with the root given
--   { file = { path, line } }         open a file at a line
--   { hole = { path, line, column } } open a file at a hole (column counts characters from 1)
--   { check = { sequence, root, step } } run the step's check
--   { say = "…" }                     only say it
--   { status = { root } }             show the root's status buffer
--
-- A form opened from here that leaves holes is remembered ({ root, flow, step }): the next save
-- asks the status again, and the check of that step runs once when it is what comes next.
local M = {}

local spellbook = require("sorcerer.spellbook")

-- the apply from code still waiting for its holes to be filled: `{ client_id, root, flow, step }`
local remembered = nil

local function say(text, level)
  vim.notify(text, level or vim.log.levels.INFO)
end

-- ---- what the server can do ----

-- True when CLIENT's server knows `spellbook.next` (sorcerer 0.17).
function M.supported(client)
  local provider = (client.server_capabilities or {}).executeCommandProvider or {}
  return vim.tbl_contains(provider.commands or {}, "spellbook.next")
end

local function needs_017()
  say("spellbook: this needs spellbook 0.17", vim.log.levels.WARN)
end

-- ---- the status, and the step it points at ----

-- Ask the status of ROOT (a name as a root input takes it), else of FILE's root, and call
-- HANDLER(payload). A stop is said and ends it.
local function with_status(client, root, file, handler)
  spellbook.command(client, "spellbook.status", { root or vim.NIL, (not root and file) or vim.NIL }, function(payload)
    if payload.stop then return say(payload.stop, vim.log.levels.WARN) end
    handler(payload)
  end)
end

-- The flow and step of PAYLOAD that FORM (`{ generator, given }`) opens, as long as the step is
-- not done; nil when the status has none.
local function step_of_form(payload, form)
  for _, flow in ipairs(payload.flows or {}) do
    for _, step in ipairs(flow.steps) do
      local enter = step.enter or {}
      if enter.form and enter.form.generator == form.generator and step.status ~= "done" then return flow, step end
    end
  end
end

-- The step of the flow SEQUENCE numbered NUMBER in PAYLOAD, or nil.
local function step_numbered(payload, sequence, number)
  for _, flow in ipairs(payload.flows or {}) do
    for _, step in ipairs(flow.steps) do
      if flow.id == sequence and step.number == number then return step end
    end
  end
end

-- ---- the code lens ----

-- Draw the lenses of every buffer CLIENT is attached to again. A 0.12 Neovim
-- redraws them itself when the server asks; an older one is asked to.
local function redraw_lenses(client)
  for buf in pairs(client.attached_buffers or {}) do
    if vim.api.nvim_buf_is_valid(buf) then
      if vim.lsp.codelens.enable then
        pcall(vim.lsp.codelens.enable, true, { bufnr = buf })
      else
        pcall(vim.lsp.codelens.refresh, { bufnr = buf })
      end
    end
  end
end

-- Turn the lenses on for BUF of CLIENT: Neovim 0.12 has a switch; 0.10 and 0.11 are asked to draw
-- them on entering the buffer, on a save and on leaving insert mode.
local function show_lenses(client, buf)
  if vim.lsp.codelens.enable then return vim.lsp.codelens.enable(true, { bufnr = buf }) end
  local group = vim.api.nvim_create_augroup("sorcerer_spellbook_lens_" .. buf, { clear = true })
  local function draw() pcall(vim.lsp.codelens.refresh, { bufnr = buf }) end
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "InsertLeave" }, { group = group, buffer = buf, callback = draw })
  draw()
end

-- ---- opening what the next step points at ----

-- A window that shows code: the current one, else the first that does, else a new split.
local function code_window()
  local here = vim.api.nvim_get_current_win()
  if vim.bo[vim.api.nvim_win_get_buf(here)].buftype == "" then return here end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.bo[vim.api.nvim_win_get_buf(win)].buftype == "" and vim.api.nvim_win_get_config(win).relative == "" then return win end
  end
  vim.cmd("aboveleft split")
  return vim.api.nvim_get_current_win()
end

-- The byte column (from 0) of the character COLUMN (counting characters from 1) of LINE.
-- Example: in `é = 1` the character column 5 is byte 5, since `é` takes two bytes. A column past
-- the line's end is its end.
function M.byte_column(line, column)
  local characters = math.max(column - 1, 0)
  local ok, byte
  if vim.fn.has("nvim-0.11") == 1 then
    ok, byte = pcall(vim.str_byteindex, line, "utf-32", characters, false)
  else
    ok, byte = pcall(vim.str_byteindex, line, characters)
  end
  return ok and byte or #line
end

-- Open PATH (from the project root of CLIENT, or absolute) at LINE (from 1) and, when given, the
-- character COLUMN (from 1) of that line.
local function open_at(client, path, line, column)
  local abs = vim.fs.normalize(vim.fn.fnamemodify(path, ":p") == path and path or vim.fs.joinpath(client.config.root_dir, path))
  local win = code_window()
  vim.api.nvim_set_current_win(win)
  local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(abs))
  if not ok then return say(("spellbook: could not open %s: %s"):format(abs, err), vim.log.levels.WARN) end
  local text = vim.api.nvim_buf_get_lines(0, math.max(line, 1) - 1, math.max(line, 1), false)[1] or ""
  pcall(vim.api.nvim_win_set_cursor, win, { math.max(line, 1), column and M.byte_column(text, column) or 0 })
end

-- Open the form, with only the root given, and remember which step it is for.
local function open_form(client, payload, form)
  local flow, step = step_of_form(payload, form)
  spellbook.open_step({ form.generator, form.given }, {
    client_id = client.id,
    from_code = flow and { root = payload.root, flow = flow.id, step = step.number, trusted = payload.trusted } or nil,
  })
end

-- The step's new line, after its check: `✔ Persistence  workout_repo.rs`.
local function step_line_text(step)
  return vim.trim(("%s %s  %s"):format(step.mark or "", step.name, step.line or ""))
end

-- Run the check of step STEP of the flow SEQUENCE for ROOT, say the step's new line and draw the
-- lenses again.
function M.check(client, sequence, root, step)
  spellbook.command(client, "spellbook.check", { sequence, root, step }, function(answer)
    if answer.stop or answer.problem then say("spellbook: " .. (answer.stop or answer.problem), vim.log.levels.WARN) end
    with_status(client, root, nil, function(payload)
      local shown = step_numbered(payload, sequence, step)
      if shown and not (answer.stop or answer.problem) then say(step_line_text(shown)) end
      redraw_lenses(client)
    end)
  end)
end

-- Do the status PAYLOAD's `next.do` (or show the status when WHAT is "status").
local function do_next(client, payload, what)
  if what == "status" then return require("sorcerer.spellbook_status").open(client, { root = payload.root }) end
  local next_step = payload.next
  if not next_step then return say(("spellbook: nothing to do next on %s"):format(payload.root or "this project")) end
  local action = next_step["do"] or {}
  if action.status then return require("sorcerer.spellbook_status").open(client, { root = action.status.root }) end
  if action.form then return open_form(client, payload, action.form) end
  if action.hole then return open_at(client, action.hole.path, action.hole.line, action.hole.column) end
  if action.file then return open_at(client, action.file.path, action.file.line) end
  if action.check then return M.check(client, action.check.sequence, action.check.root, action.check.step) end
  if action.say then return say(action.say) end
end

-- What the lens, the lightbulb and `<leader>mbn` do: ask the status of ROOT (else of FILE's
-- root) and do what it says comes next; with WHAT "status", open the status instead.
function M.run(client, root, what, file)
  if not M.supported(client) then return needs_017() end
  with_status(client, root, file, function(payload) do_next(client, payload, what) end)
end

-- `<leader>mbn`: the next step of the aggregate in this file.
function M.key()
  local client = spellbook.client_here()
  if not client then
    return say("spellbook: open a file in the project first (and check `spellbook.enabled` and that the spellbook binary is installed)", vim.log.levels.WARN)
  end
  if not M.supported(client) then return needs_017() end
  local name = vim.api.nvim_buf_get_name(0)
  M.run(client, nil, nil, name ~= "" and vim.bo.buftype == "" and vim.fs.normalize(name) or nil)
end

-- ---- the check after an apply from code ----

-- What is remembered, for a spec: `{ client_id, root, flow, step }` or nil.
function M.remembered()
  return remembered and vim.deepcopy(remembered) or nil
end

-- Forget the remembered step (for a spec).
function M.forget()
  remembered = nil
end

-- After an apply started from code (FROM_CODE: `{ root, flow, step, trusted }`) that left
-- HOLES_LEFT holes: remember the step while holes are left; with none left, check it at once in a
-- trusted project.
function M.after_apply(client, from_code, holes_left)
  if holes_left > 0 then
    remembered = { client_id = client.id, root = from_code.root, flow = from_code.flow, step = from_code.step }
  elseif from_code.trusted then
    M.check(client, from_code.flow, from_code.root, from_code.step)
  end
end

-- True when the status PAYLOAD says the check of the remembered step MINE comes next.
local function checks_next(payload, mine)
  local action = payload.next and payload.next["do"]
  local check = action and action.check
  return check ~= nil and check.sequence == mine.flow and check.step == mine.step
end

-- True when the status PAYLOAD still points at holes: the remembered step is not finished.
local function holes_next(payload)
  local action = payload.next and payload.next["do"]
  return action ~= nil and action.hole ~= nil
end

-- A file of the project was saved: when something is remembered, ask where the root stands. The
-- check of the remembered step runs once, and it is forgotten before it runs; once the next
-- step is anything but its holes or its check, it is forgotten without a check.
local function saved(buf)
  local mine = remembered
  local client = mine and vim.lsp.get_client_by_id(mine.client_id)
  if not client or spellbook.root(buf) ~= client.config.root_dir then return end
  with_status(client, mine.root, nil, function(payload)
    if remembered ~= mine then return end
    if holes_next(payload) then return end
    remembered = nil
    if checks_next(payload, mine) then M.check(client, mine.flow, mine.root, mine.step) end
  end)
end

-- ---- setup ----

-- The lens of each spellbook buffer, and the handler of saves.
function M.setup()
  local group = vim.api.nvim_create_augroup("sorcerer_spellbook_next", { clear = true })
  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if client and client.name == "spellbook" and M.supported(client) then show_lenses(client, args.buf) end
    end,
  })
  vim.api.nvim_create_autocmd("BufWritePost", { group = group, callback = function(args) saved(args.buf) end })
end

return M
