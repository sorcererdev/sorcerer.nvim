-- spellbook's language server: `spellbook lsp`, the sorcerer suite's generators and rules. The
-- server shows each open hole of a generated file as a mark (a diagnostic) on save and open, and
-- answers the commands of `:Spellbook new`: its window (spellbook_window.lua) or, on a narrow
-- screen, the chain of Neovim's own pickers here.
-- spellbook is attached to every buffer under the project root, so it sees each file opened or
-- saved; one client a project root (Neovim reuses a client with the same name and root). The
-- root is the nearest `.sorcerer/` upward, else the nearest `.git`, the server's own order.
local M = {}

local opts = nil

-- the generator name of a sync of the owned regions (`:Spellbook sync`, a region's quick fix)
local SYNC = "sync"
-- defined below, with `:Spellbook sync`
local planned_sync

-- The project root of buffer BUF, or nil.
function M.root(buf)
  return vim.fs.root(buf, ".sorcerer") or vim.fs.root(buf, ".git")
end

-- Attach spellbook to buffer BUF when it is enabled and BUF is a file under a project root.
function M.attach(buf)
  if not opts or not opts.enabled then return end
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then return end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == "" or not vim.uv.fs_stat(name) then return end
  local root = M.root(buf)
  if not root then return end
  if not require("sorcerer.program").runnable("spellbook", opts.cmd) then return end
  vim.lsp.start(vim.tbl_extend("error", {
    name = "spellbook",
    cmd = opts.cmd,
    root_dir = root,
    -- the command of the server's quick fixes: the editor runs it, not the server
    commands = {
      ["spellbook.fix"] = function(cmd, ctx) M.fix(cmd.arguments and cmd.arguments[1], ctx) end,
      ["spellbook.model"] = function(cmd, ctx) M.model(cmd.arguments and cmd.arguments[1], ctx) end,
      ["spellbook.open"] = function(cmd, ctx) M.open_step(cmd.arguments, ctx) end,
      ["spellbook.next"] = function(cmd, ctx) M.next_step(cmd.arguments, ctx) end,
    },
  }, require("sorcerer.spellbook_tests").client_config()), { bufnr = buf })
end

-- A file written for the first time (a new file, which has no client until it is on disk) is
-- attached only after its write, so Neovim sends no `didSave` for it: send it, so the server's
-- save work (a hole's mark, a region synced on save) runs on this save and not the next one. A
-- client still starting is waited for, a few seconds at most.
-- Example: `:e commands/close_table.rs`, type, `:w` syncs `commands/mod.rs` at once.
function M.first_save(buf, tries)
  local client = vim.lsp.get_clients({ name = "spellbook", bufnr = buf })[1]
  if not client or not vim.api.nvim_buf_is_valid(buf) then return end
  if not client.initialized then
    if (tries or 0) < 50 then vim.defer_fn(function() M.first_save(buf, (tries or 0) + 1) end, 100) end
    return
  end
  local params = { textDocument = { uri = vim.uri_from_bufnr(buf) } }
  if vim.fn.has("nvim-0.11") == 1 then client:notify("textDocument/didSave", params) else client.notify("textDocument/didSave", params) end
end

-- spellbook shows no progress line, so it has nothing for the status line.
function M.status()
  return ""
end

-- ---- :Spellbook new ----
-- The one place a client here holds more than the three replies' shapes: it asks the server for
-- the generators, the choices of an input and the plan, with the editor's own pickers, then
-- applies. The replies are `{ stop = <sentence> }` (with `input` and `choices` for a missing
-- input) or: generators `[{ id, name, summary, inputs = [{ name, type, prompt, optional }] }]`,
-- choices `{ choices }`, a plan `{ id, generator, files = [{ path, status, text, lines }],
-- holes = [{ name, kind, instruction, source, places = [{ file, line }] }] }`, and an apply
-- `{ written, skipped, refused, holes, first = { file, line }, stops = [{ file, name, kind,
-- instruction, range }] }` (`stops`: each hole's placeholder, UTF-16 range; absent from an older server).

-- how long to wait for the server's own `window/showDocument` to open the first hole
M.show_wait_ms = 2000

-- Ask CLIENT for METHOD; HANDLER(err, result, ctx). Neovim 0.11 made `request` a method.
local function request(client, method, params, handler)
  if vim.fn.has("nvim-0.11") == 1 then
    client:request(method, params, handler)
  else
    client.request(method, params, handler)
  end
end

-- VALUE with every JSON null (`vim.NIL`, which is truthy) taken out, so a reply's `first = null`
-- is nil to the code that reads it.
local function without_nulls(value)
  if value == vim.NIL then return nil end
  if type(value) ~= "table" then return value end
  local clean = {}
  for key, item in pairs(value) do clean[key] = without_nulls(item) end
  return clean
end

-- Run the server COMMAND with ARGUMENTS; HANDLER(reply). A failed request says so.
local function command(client, name, arguments, handler)
  request(client, "workspace/executeCommand", { command = name, arguments = arguments }, function(err, reply)
    if err or reply == nil then
      vim.notify(("spellbook: %s failed: %s"):format(name, err and err.message or "no reply"), vim.log.levels.ERROR)
      return
    end
    handler(without_nulls(reply))
  end)
end

-- the window asks the server through the same door
M.command = command

local function say(text, level)
  vim.notify(text, level or vim.log.levels.INFO)
end

-- The spellbook client of the current buffer's project, or nil.
function M.client_here()
  local buf = vim.api.nvim_get_current_buf()
  local here = vim.lsp.get_clients({ name = "spellbook", bufnr = buf })[1]
  if here then return here end
  local root = M.root(buf)
  for _, client in ipairs(vim.lsp.get_clients({ name = "spellbook" })) do
    if client.config.root_dir == root then return client end
  end
end

-- Ask the value of INPUT (the generator's input table); DONE(value) with nil for a cancel.
-- CHOICES are the values of an enum, already known. An enum that takes new names
-- (`allow_new`) offers `new…` after its choices, which asks the name; with no choices yet it
-- asks the name straight away.
local function ask_value(input, choices, done)
  if choices and input.allow_new and #choices == 0 then choices = nil end
  if choices then
    local items = vim.list_extend(input.optional and { "(skip)" } or {}, choices)
    if input.allow_new then table.insert(items, "new…") end
    vim.ui.select(items, { prompt = input.prompt }, function(item)
      if item == "(skip)" then item = "" end
      if item == "new…" then return ask_value(input, nil, done) end
      done(item)
    end)
  else
    local prompt = input.prompt .. (input.optional and " (empty to skip)" or "") .. ": "
    -- an input with a default shows it in the box, so an empty answer is seen to keep it
    vim.ui.input({ prompt = prompt, default = input.default }, function(text)
      if text ~= nil then text = vim.trim(text) end
      done(text)
    end)
  end
end

-- Resolve each of GENERATOR's inputs in order, the given ones kept; DONE(inputs). With ONLY (a
-- list of names), the inputs it does not name are left alone: a fix asks what its finding does
-- not settle.
local function ask_inputs(client, generator, given, done, only)
  local values = vim.deepcopy(given)
  local function step(i)
    local input = generator.inputs[i]
    if not input then return done(values) end
    local function take(value)
      if value == nil then return end -- cancelled
      if value ~= "" then values[input.name] = value end
      step(i + 1)
    end
    if values[input.name] then return step(i + 1) end
    if only and not vim.tbl_contains(only, input.name) then return step(i + 1) end
    if input.type ~= "enum" then return ask_value(input, nil, take) end
    command(client, "spellbook.choices", { generator.id, values, input.name }, function(reply)
      if reply.stop then return say(reply.stop, vim.log.levels.WARN) end
      -- one choice is taken, unless the input may be given a new name instead
      if #reply.choices == 1 and not input.optional and not input.allow_new then return take(reply.choices[1]) end
      ask_value(input, reply.choices, take)
    end)
  end
  step(1)
end

-- The plan for GENERATOR and VALUES (and the finding FIX answers, when there is one); a stop that
-- names an input asks that input once more.
local function make_plan(client, generator, values, retried, done, fix)
  command(client, "spellbook.plan", fix and { generator.id, values, fix } or { generator.id, values }, function(reply)
    if not reply.stop then return done(reply) end
    if reply.input and not retried then
      local input = vim.tbl_filter(function(i) return i.name == reply.input end, generator.inputs)[1]
      if input then
        say(reply.stop, vim.log.levels.WARN)
        return ask_value(input, #(reply.choices or {}) > 0 and reply.choices or nil, function(value)
          if value == nil or value == "" then return end
          values[input.name] = value
          make_plan(client, generator, values, true, done, fix)
        end)
      end
    end
    say(reply.stop, vim.log.levels.WARN)
  end)
end

-- The conjure client of the project CLIENT serves, or nil.
local function conjure_for(client)
  for _, c in ipairs(vim.lsp.get_clients({ name = "conjure" })) do
    if c.config.root_dir == client.config.root_dir then return c end
  end
end

local function holes_to_fill(holes)
  local n = 0
  for _, hole in ipairs(holes or {}) do
    if hole.source == "placeholder" then n = n + 1 end
  end
  return n
end

-- The hole session keys, or nil when there is to be no session: `hole_keys = false`, or
-- conjure filling the first hole itself (`conjure_holes`).
local function session_keys()
  if not opts or opts.hole_keys == false or opts.conjure_holes then return nil end
  return vim.tbl_extend("force", { next = "<Tab>", prev = "<S-Tab>" }, opts.hole_keys or {})
end

-- The UTF-16 column of byte BYTE in LINE.
local function utf16_column(line, byte)
  if vim.fn.has("nvim-0.11") == 1 then return vim.str_utfindex(line, "utf-16", byte, false) end
  local _, utf16 = vim.str_utfindex(line, byte)
  return utf16
end

-- The stop (`{ name, kind, instruction, range }`) of the status's HOLE in BUF: from its column to
-- the end of the spellbook mark that starts there, else to the end of the line.
local function hole_stop(buf, hole)
  local row, column = hole.line - 1, hole.column - 1
  local stop_at = { line = row, character = 100000 }
  if hole.end_column then stop_at.character = hole.end_column - 1 end
  for _, mark in ipairs(vim.diagnostic.get(buf, { lnum = row })) do
    if not hole.end_column and mark.source == "spellbook" and mark.col == column and mark.end_lnum and mark.end_col and mark.end_col > mark.col then
      local line = vim.api.nvim_buf_get_lines(buf, mark.end_lnum, mark.end_lnum + 1, false)[1] or ""
      stop_at = { line = mark.end_lnum, character = utf16_column(line, mark.end_col) }
    end
  end
  return {
    name = hole.name, kind = hole.kind, instruction = hole.kind,
    range = { start = { line = row, character = column }, ["end"] = stop_at },
  }
end

-- Start the hole session on the first hole's file ABS (shown by now) over REPLY's stops in that
-- file; the holes of other files are counted for the end line. The stops are the holes this
-- apply wrote (the server leaves out older ones). False when there is none to run: no stops (an
-- older server), no hole to fill in the plan, no keys, or the file is not in a window.
local function start_holes(reply, abs, conjure)
  local keys = session_keys()
  local stops = reply.stops or {}
  if not keys or #stops == 0 or holes_to_fill(reply.holes) == 0 then return false end
  local mine, others = {}, {}
  for _, stop in ipairs(stops) do
    if stop.file == stops[1].file then
      table.insert(mine, stop)
    else
      local name = vim.fs.basename(stop.file)
      others[name] = (others[name] or 0) + 1
    end
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(win)
    local name = vim.api.nvim_buf_get_name(buf)
    if name ~= "" and vim.fs.normalize(name) == abs then
      vim.api.nvim_set_current_win(win)
      local conjure_lhs = conjure and require("sorcerer.keys").conjure_lhs() or nil
      require("sorcerer.spellbook_holes").start(buf, mine, keys, conjure_lhs, others)
      return true
    end
  end
  return false
end

-- The changed files (paths from ROOT) that no window shows: the fix's edit left them unsaved in
-- hidden buffers, so the end line names them.
local function not_shown(root, changed)
  local shown = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
    if name ~= "" then shown[vim.fs.normalize(name)] = true end
  end
  return vim.tbl_filter(function(path)
    return not shown[vim.fs.normalize(vim.fs.joinpath(root, path))]
  end, changed or {})
end

-- After an apply: the end line, always, and the first hole's file open, its holes as a session
-- of snippet placeholders (spellbook_holes.lua; the session's hole message follows the end line)
-- or else the holes counted on the end line, and conjure on the first hole when asked. The
-- server asks the editor to show the file; when it has not within the wait, do it.
-- FIXED ({ rule, file }) is set after a fix: the end line then says what it changed. FROM_STATUS
-- is true for an apply started in the status buffer: only the end line, nothing opened, no session.
local function finish(client, reply, fixed, from_status)
  local first = reply.first
  local conjure = conjure_for(client)
  local function end_text()
    return M.end_text(reply, fixed, fixed and not fixed.sync and not_shown(client.config.root_dir, reply.changed) or {}, reply.unsaved)
  end
  local function end_line()
    local n = holes_to_fill(reply.holes)
    local text = end_text()
    if n > 0 then
      local key = require("sorcerer.keys").conjure_lhs()
      text = text .. (conjure and (" · %d holes · %s to conjure the first"):format(n, key or "Conjure here (a code action)")
        or (" · %d holes, marked; ]d walks them"):format(n))
    end
    say(text)
    if first and conjure and opts and opts.conjure_holes then
      local abs = vim.fs.joinpath(client.config.root_dir, first.file)
      request(conjure, "workspace/executeCommand", {
        command = "conjure.conjure",
        arguments = { vim.uri_from_fname(abs), first.line },
      }, function() end)
    end
  end
  if not first or from_status then return end_line() end
  local abs = vim.fs.normalize(vim.fs.joinpath(client.config.root_dir, first.file))
  local waited, timer = 0, assert(vim.uv.new_timer())
  timer:start(0, 50, vim.schedule_wrap(function()
    local shown = false
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
      if name ~= "" and vim.fs.normalize(name) == abs then shown = true end
    end
    waited = waited + 50
    if not shown and waited <= M.show_wait_ms then return end
    timer:stop()
    timer:close()
    if not shown then
      if pcall(vim.cmd.edit, vim.fn.fnameescape(abs)) then
        pcall(vim.api.nvim_win_set_cursor, 0, { first.line, 0 })
      else
        say(("spellbook: could not open %s; the first hole is at line %d"):format(abs, first.line), vim.log.levels.WARN)
        return end_line()
      end
    end
    if start_holes(reply, abs, conjure) then
      say(end_text())
    else
      end_line()
    end
  end))
end

-- The first part of the end line: what a generation wrote and changed (naming the changed files
-- left UNSAVED, whose buffers had edits of yours), or after a fix (FIXED = { rule, file }) what
-- it fixed, changed (naming at most three changed files in HIDDEN, which no window shows) and
-- wrote; a sync (FIXED.sync) what it synced.
-- Example: `spellbook: wrote 2 files`; `spellbook: wrote 26 files · changed 10 files · app.rs has
-- unsaved edits: save it to build`; `spellbook: synced 1 file`;
-- `spellbook: fixed commands-use-ports in close_table.py · changed 2 files · close_table__test.py
-- not shown, unsaved · wrote 4 files`.
function M.end_text(reply, fixed, hidden, unsaved)
  local function files(n) return ("%d %s"):format(n, n == 1 and "file" or "files") end
  if fixed and fixed.sync then return ("spellbook: synced %s"):format(files(#(reply.changed or {}))) end
  if not fixed then return M.generation_text(reply, unsaved or {}) end
  local text = ("spellbook: fixed %s in %s · changed %s"):format(fixed.rule, vim.fs.basename(fixed.file), files(#(reply.changed or {})))
  hidden = hidden or {}
  if #hidden > 0 then
    local names = vim.tbl_map(vim.fs.basename, vim.list_slice(hidden, 1, 3))
    local more = #hidden > 3 and (" and %d more"):format(#hidden - 3) or ""
    text = text .. (" · %s%s not shown, unsaved"):format(table.concat(names, ", "), more)
  end
  if #reply.written > 0 then text = text .. " · wrote " .. files(#reply.written) end
  return text
end

-- What a generation's end line says: the files written and changed, and the changed files left
-- with unsaved edits of yours (UNSAVED, paths), which the build does not see until you save them.
-- Example: `spellbook: wrote 2 files`; `spellbook: changed 2 files · a.py has unsaved edits: save
-- it to build`; two such files are `a.py, b.py have unsaved edits: save them to build`.
function M.generation_text(reply, unsaved)
  local function files(n) return ("%d %s"):format(n, n == 1 and "file" or "files") end
  local written, changed = #(reply.written or {}), #(reply.changed or {})
  local parts = {}
  if written > 0 or changed == 0 then table.insert(parts, "wrote " .. files(written)) end
  if changed > 0 then table.insert(parts, "changed " .. files(changed)) end
  local text = "spellbook: " .. table.concat(parts, " · ")
  if #unsaved == 0 then return text end
  local names = table.concat(vim.tbl_map(vim.fs.basename, unsaved), ", ")
  return text .. (#unsaved == 1 and " · %s has unsaved edits: save it to build" or " · %s have unsaved edits: save them to build"):format(names)
end

-- The buffer of PATH (from ROOT), or nil when none is loaded. Names are compared whole:
-- `vim.fn.bufnr` would read the path as a pattern (`app/[slug]/page.tsx`) or match a longer name.
local function loaded_buffer(root, path)
  local full = vim.fs.normalize(vim.fs.joinpath(root, path))
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.fs.normalize(vim.api.nvim_buf_get_name(buf)) == full then
      return buf
    end
  end
end

-- Which of PLAN's changed files have unsaved edits in a buffer now, before the apply lands in
-- them: `{ [path] = true }`. A file with no buffer, or a clean one, is not named.
local function unsaved_before(root, plan)
  local unsaved = {}
  for _, file in ipairs(plan.files or {}) do
    local buf = file.status == "changed" and loaded_buffer(root, file.path)
    if buf and vim.bo[buf].modified then unsaved[file.path] = true end
  end
  return unsaved
end

-- Save the buffers a generation's edit landed in (REPLY's `changed` the server did not write to
-- disk itself, `saved_to_disk`) that had no unsaved edits before it (UNSAVED, from
-- unsaved_before), so the project builds at once. Returns the changed files left unsaved: the
-- ones with edits of yours, and any whose write failed.
-- Example: `changed = { "src/app.rs", "src/mod.rs" }`, `saved_to_disk = { "src/mod.rs" }`, app.rs
-- clean before: app.rs is written, `{}` is returned; app.rs dirty before: `{ "src/app.rs" }`.
local function save_landed(root, reply, unsaved)
  local on_disk = {}
  for _, path in ipairs(reply.saved_to_disk or {}) do on_disk[path] = true end
  local left = {}
  for _, path in ipairs(reply.changed or {}) do
    local buf = not on_disk[path] and loaded_buffer(root, path)
    if buf and vim.bo[buf].modified then
      local saved = not unsaved[path] and pcall(vim.api.nvim_buf_call, buf, function() vim.cmd("silent write") end)
      if not saved then table.insert(left, path) end
    end
  end
  return left
end

-- The first file an apply wrote, from the project root, or nil: what a new root is looked up by.
local function first_written(reply)
  local first = (reply.written or {})[1]
  if type(first) == "table" then return first.path end
  return first
end

-- Apply PLAN. A plan with changed files open in the editor makes the server send
-- `workspace/applyEdit` before it answers; Neovim's own handler for it lands the edit (one undo
-- step per buffer, the buffers left modified), so nothing here waits on it or replaces it. After
-- a generation (no FIXED) the buffers it landed in are saved when they were clean before, as the
-- server wrote the changed files no buffer holds: the project builds at once. A fix's and a
-- sync's buffers stay modified, for you to look at. FIXED: see finish.
local function apply(client, plan, fixed, applied, from_status, from_code)
  local root = client.config.root_dir
  local unsaved = unsaved_before(root, plan)
  command(client, "spellbook.apply", from_status and { plan.id, { open_first_hole = false } } or { plan.id }, function(reply)
    if reply.stop then return say(reply.stop, vim.log.levels.WARN) end
    if applied then applied() end
    if reply.refused and reply.refused ~= vim.NIL then
      say(("spellbook: %s was not written: %s"):format(reply.refused.path, reply.refused.why), vim.log.levels.WARN)
    end
    if not fixed then reply.unsaved = save_landed(root, reply, unsaved) end
    finish(client, reply, fixed, from_status ~= nil)
    require("sorcerer.spellbook_status").after_apply(client, {
      from = from_status, holes_left = holes_to_fill(reply.holes), wrote = first_written(reply),
    })
    if from_code then require("sorcerer.spellbook_next").after_apply(client, from_code, holes_to_fill(reply.holes)) end
  end)
end

-- Apply a generation's PLAN from CLIENT: the window's Enter (spellbook_window.lua). APPLIED()
-- runs once the server applied it (not on a stop). FROM_STATUS (`{ root, flow, step, trusted }`,
-- or `{ start = true }`), when the window was opened from the status buffer, is reported back to
-- it (spellbook_status.lua); an apply started there opens no file and starts no hole session.
function M.apply_generation(client, plan, applied, from_status, from_code)
  apply(client, plan, nil, applied, from_status, from_code)
end

-- the narrowest screen the window opens on; a narrower one gets the prompt chain
M.window_columns = 110

-- True when `:Spellbook new` opens the window: `spellbook.window` is on, the screen is at least
-- 110 columns wide, and CLIENT's server describes forms (`spellbook.form`, sorcerer 0.9).
local function window_opens(client)
  if opts and opts.window == false then return false end
  if vim.o.columns < M.window_columns then return false end
  local provider = (client.server_capabilities or {}).executeCommandProvider or {}
  return vim.tbl_contains(provider.commands or {}, "spellbook.form")
end

-- GENERATORS without the rows an older server lists for a sequence (`kind = "sequence"`): the
-- status buffer is where a sequence's steps are, not a row to pick.
function M.without_sequences(generators)
  return vim.tbl_filter(function(generator) return generator.kind ~= "sequence" end, generators)
end
local without_sequences = M.without_sequences

-- Open the window, or on a narrow screen the prompts, on the generator NAMED (nil asks which)
-- with GIVEN, the inputs already answered (`{ name = value }`).
local function new_with(client, named, given, from_status, from_code)
  if window_opens(client) then
    return require("sorcerer.spellbook_window").open(client, { generator = named, given = given, from_status = from_status, from_code = from_code })
  end
  command(client, "spellbook.generators", {}, function(listed)
    local generators = without_sequences(listed)
    local function with(generator)
      ask_inputs(client, generator, given, function(values)
        make_plan(client, generator, values, false, function(plan)
          require("sorcerer.spellbook_plan").show(plan, function() apply(client, plan, nil, nil, from_status, from_code) end)
        end)
      end)
    end
    if named then
      local generator = vim.tbl_filter(function(g) return g.id == named end, generators)[1]
      if not generator then return say(("spellbook: no generator named %s"):format(named), vim.log.levels.WARN) end
      return with(generator)
    end
    if #generators == 0 then return say("spellbook: this project has no generators", vim.log.levels.WARN) end
    vim.ui.select(generators, {
      prompt = "Generator",
      format_item = function(g) return g.name .. " — " .. g.summary .. (g.in_sequence and (" · " .. g.in_sequence) or "") end,
    }, function(generator)
      if generator then with(generator) end
    end)
  end)
end

-- `:Spellbook new [generator] [input=value…]`: the window (spellbook_window.lua), or on a narrow
-- screen the prompt chain: pick, answer, preview the plan, apply.
function M.new(args)
  local client = M.client_here()
  if not client then
    return say("spellbook: open a file in the project first (and check `spellbook.enabled` and that the spellbook binary is installed)", vim.log.levels.WARN)
  end
  local named, given = nil, {}
  for _, arg in ipairs(args) do
    local name, value = arg:match("^([%w_%-]+)=(.*)$")
    if name then given[name] = value else named = arg end
  end
  new_with(client, named, given)
end

-- The code action "Spellbook: <generator> for <Root>" of an aggregate's file (the server's
-- `spellbook.open`): the window on that generator with the root filled in, or on a narrow screen
-- the prompts with it filled. ARGUMENTS is `{ generator id, { input = value }, show }`; the last
-- is for VS Code and is ignored here. CTX is the code action's (the client it came from); the
-- status buffer (spellbook_status.lua) adds `from_status`, which an apply then reports back to.
-- Example: `{ "persistence", { root = "Workout" }, true }` opens `persistence` for Workout.
function M.open_step(arguments, ctx)
  local generator, given = arguments and arguments[1], (arguments and arguments[2]) or {}
  local client = (ctx and ctx.client_id and vim.lsp.get_client_by_id(ctx.client_id)) or M.client_here()
  if not client then return say("spellbook: open a file in the project first", vim.log.levels.WARN) end
  if type(generator) ~= "string" then return say("spellbook: the action names no generator", vim.log.levels.WARN) end
  new_with(client, generator, given, ctx and ctx.from_status, ctx and ctx.from_code)
end

-- The code lens, the first code action and `<leader>mbn` (the server's `spellbook.next`): do the
-- next step of a root (spellbook_next.lua). ARGUMENTS is `{ root, what }`: the root as a root
-- input takes it, and `"status"` for the lens that opens the root's steps. CTX is the lens's or
-- the code action's.
-- Example: `{ "Workout" }` does what the status of Workout says comes next.
function M.next_step(arguments, ctx)
  local client = (ctx and ctx.client_id and vim.lsp.get_client_by_id(ctx.client_id)) or M.client_here()
  if not client then return say("spellbook: open a file in the project first", vim.log.levels.WARN) end
  require("sorcerer.spellbook_next").run(client, arguments and arguments[1], arguments and arguments[2])
end

-- ---- :Spellbook fix ----

-- the `input=value` words of a `:Spellbook fix` line, taken by the next fix that runs
local extra_inputs = {}

-- The sentence for a buffer with unsaved changes.
-- Example: `spellbook: save close_table.py first; a fix is planned against the file on disk`.
function M.dirty_text(file)
  return ("spellbook: save %s first; a fix is planned against the file on disk"):format(vim.fs.basename(file))
end

-- Run the fix a quick fix carries: ARG is the code action's command argument `{ generator,
-- inputs, missing, fix }` and CTX the buffer it was asked in. The buffer must be saved (the plan
-- is made on the file on disk); then it is the New chain from step 2: the generator is the
-- fix's, the inputs the finding settled are kept, only `missing` is asked, and the plan gets the
-- finding with the buffer's version. Applying lands the changed files through `applyEdit`.
function M.fix(arg, ctx)
  local given = extra_inputs
  extra_inputs = {}
  local fix = type(arg) == "table" and arg.fix
  if not fix or not arg.generator then
    return say("spellbook: this fix has no shape this plugin knows; update sorcerer.nvim", vim.log.levels.WARN)
  end
  local buf = ctx and ctx.bufnr or vim.api.nvim_get_current_buf()
  if vim.bo[buf].modified then return say(M.dirty_text(fix.file), vim.log.levels.WARN) end
  local client = (ctx and ctx.client_id and vim.lsp.get_client_by_id(ctx.client_id)) or M.client_here()
  if not client then
    return say("spellbook: open a file in the project first", vim.log.levels.WARN)
  end
  if arg.generator == SYNC then return planned_sync(client, arg.inputs or {}) end
  local request_fix = {
    file = fix.file, line = fix.line, rule = fix.rule, index = fix.index,
    version = vim.lsp.util.buf_versions[buf] or 0,
  }
  command(client, "spellbook.generators", {}, function(generators)
    local generator = vim.tbl_filter(function(g) return g.id == arg.generator end, generators)[1]
    if not generator then return say(("spellbook: no generator named %s"):format(arg.generator), vim.log.levels.WARN) end
    local inputs = vim.tbl_extend("force", arg.inputs or {}, given)
    ask_inputs(client, generator, inputs, function(values)
      make_plan(client, generator, values, false, function(plan)
        require("sorcerer.spellbook_plan").show(plan, function() apply(client, plan, { rule = fix.rule, file = fix.file }) end, arg.inputs)
      end, request_fix)
    end, arg.missing)
  end)
end

-- ---- :Spellbook sync ----

-- The plan of a sync, shown, then applied: the New chain entered at the plan with the generator
-- `sync`, which the server knows by name (nothing is asked). Nothing to do is said instead, with
-- the plan's notes (a region not set up). INPUTS: a region's quick fix gives its region and file.
-- A changed region file with unsaved changes in a buffer is refused, by name: the edit is made
-- against the file on disk.
planned_sync = function(client, inputs)
  command(client, "spellbook.plan", { SYNC, inputs }, function(plan)
    if plan.stop then return say(plan.stop, vim.log.levels.WARN) end
    if #(plan.files or {}) == 0 then
      return say(table.concat(vim.list_extend({ "spellbook: regions up to date" }, plan.notes or {}), " · "))
    end
    for _, file in ipairs(plan.files) do
      local buf = vim.fn.bufnr(vim.fs.joinpath(client.config.root_dir, file.path))
      if buf ~= -1 and vim.bo[buf].modified then return say(M.dirty_text(file.path), vim.log.levels.WARN) end
    end
    require("sorcerer.spellbook_plan").show(plan, function() apply(client, plan, { sync = true }) end)
  end)
end

-- `:Spellbook sync`: every owned region refreshed, the plan shown (each region file's hunks),
-- <CR> lands it through the editor.
function M.sync()
  local client = M.client_here()
  if not client then
    return say("spellbook: open a file in the project first (and check `spellbook.enabled` and that the spellbook binary is installed)", vim.log.levels.WARN)
  end
  planned_sync(client, {})
end

-- True for the quick fix that runs `spellbook.fix`.
function M.is_fix(action)
  return type(action.command) == "table" and action.command.command == "spellbook.fix"
end

-- Run the first spellbook fix offered on the cursor's line; GIVEN (`input=value` words) answers
-- inputs the finding does not settle.
function M.fix_here(given)
  extra_inputs = given or {}
  local taken = false
  vim.lsp.buf.code_action({
    apply = true,
    context = { only = { "quickfix" } },
    filter = function(action)
      if taken or not M.is_fix(action) then return false end
      taken = true
      return true
    end,
  })
  -- Neovim says `No code actions available` when the line has none; the words wait no longer
  vim.defer_fn(function()
    if not taken then extra_inputs = {} end
  end, 1000)
end

-- ---- :Spellbook check ----

-- The quickfix items of `spellbook check --json`'s FINDINGS, their files under ROOT.
-- Example: { rule = "commands-use-ports", file = "src/a.py", line = 2, severity = "error" }
-- becomes an `E` item at src/a.py:2.
local function check_items(findings, root)
  local types = { error = "E", warn = "W", hint = "I" }
  local items = {}
  for _, f in ipairs(findings) do
    table.insert(items, {
      filename = vim.fs.joinpath(root, f.file),
      lnum = f.line,
      type = types[f.severity] or "I",
      text = ("%s: %s"):format(f.rule, f.message),
    })
  end
  return items
end

-- Run `spellbook ARGS…` in the project root and hand DONE its decoded JSON, or say why not.
-- WHAT names the run in what is said ("check").
local function spellbook_json(args, what, done)
  local root = M.root(0) or vim.uv.cwd()
  local cmd = vim.list_extend({ opts and opts.cmd and opts.cmd[1] or "spellbook" }, args)
  vim.system(cmd, { cwd = root, text = true }, vim.schedule_wrap(function(ran)
    if ran.code ~= 0 and ran.code ~= 1 then
      local why = vim.trim((ran.stderr or "") ~= "" and ran.stderr or (ran.stdout or ""))
      return say(("spellbook: %s could not run: %s"):format(what, why), vim.log.levels.ERROR)
    end
    local ok, report = pcall(vim.json.decode, ran.stdout or "")
    if not ok or type(report) ~= "table" then
      return say(("spellbook: %s printed something unreadable"):format(what), vim.log.levels.ERROR)
    end
    done(report, root)
  end))
end

-- `:Spellbook check [file…]`: run the rules over the project, or only over FILES (paths from the
-- project root), and list the findings in the quickfix list (opened when there are any), else
-- say the conventions hold.
function M.check(files)
  local args = vim.list_extend({ "check", "--json" }, files or {})
  spellbook_json(args, "check", function(report, root)
    local items = check_items(report.findings or {}, root)
    vim.fn.setqflist({}, " ", { title = "spellbook check", items = items })
    if #items == 0 then
      return say(files and #files > 0 and ("spellbook: conventions hold in %s"):format(table.concat(files, ", ")) or "spellbook: conventions hold")
    end
    vim.cmd("copen")
  end)
end

-- Check this file (`<leader>mbk`): `:Spellbook check` on the current file alone, as saved.
function M.check_file()
  local name = vim.api.nvim_buf_get_name(0)
  local root = M.root(0)
  if name == "" or not root then return say("spellbook: open a file in the project first", vim.log.levels.WARN) end
  local relative = vim.fs.normalize(name):sub(#vim.fs.normalize(root) + 2)
  if vim.bo.modified then say("spellbook: checking the saved file; this buffer has unsaved changes") end
  M.check({ relative })
end

-- `:Spellbook holes`: the holes still open in the project in the quickfix list (opened when there
-- are any), each with what it wants; else say there are none.
function M.holes()
  spellbook_json({ "holes", "--json" }, "holes", function(open, root)
    local items = {}
    for _, hole in ipairs(open) do
      table.insert(items, {
        filename = vim.fs.joinpath(root, hole.file),
        lnum = hole.line,
        type = "I",
        text = ("%s: %s"):format(hole.name, hole.instruction),
      })
    end
    vim.fn.setqflist({}, " ", { title = "spellbook holes", items = items })
    if #items == 0 then return say("spellbook: no open holes") end
    vim.cmd("copen")
  end)
end

-- ---- what spellbook read ----

-- The path of buffer BUF under its project root, with `/`, as the server names a file.
local function project_path(buf, root)
  local name = vim.fs.normalize(vim.api.nvim_buf_get_name(buf))
  local prefix = vim.fs.normalize(root) .. "/"
  return name:sub(1, #prefix) == prefix and name:sub(#prefix + 1) or name
end

-- What the server read in an aggregate: the float, or the sentence on the end line when the file
-- is not read as one (or the server stops). WHAT is an aggregate's name (`Workout`,
-- `workouts::Workout`) or a project-relative path; nil reads the current file. `show = false`
-- keeps the server from also sending the screen as a message, since it is drawn here. CTX is the
-- code action's (the client and buffer it came from).
function M.model(what, ctx)
  local buf = ctx and ctx.bufnr or vim.api.nvim_get_current_buf()
  local client = (ctx and ctx.client_id and vim.lsp.get_client_by_id(ctx.client_id)) or M.client_here()
  if not client then return say("spellbook: open a file in the project first", vim.log.levels.WARN) end
  what = (what and what ~= "") and what or project_path(buf, client.config.root_dir)
  command(client, "spellbook.model", { what, false }, function(reply)
    if reply.stop then return say("spellbook: " .. reply.stop, vim.log.levels.WARN) end
    if reply.not_aggregate then return say("spellbook: " .. reply.not_aggregate) end
    require("sorcerer.spellbook_read").show(reply)
  end)
end

-- Start the hole session on the one hole HOLE (`{ name, kind, line, column, text }` from the
-- status, 1-based) of BUF, the current buffer: its placeholder is selected and typing replaces it.
-- The placeholder runs to the end of the mark the server drew there, else to the end of the line.
-- False when holes are set to run no session (`hole_keys = false`, or conjure fills them).
function M.hole_session(client, buf, hole)
  local keys = session_keys()
  if not keys then return false end
  local conjure = conjure_for(client) and require("sorcerer.keys").conjure_lhs() or nil
  require("sorcerer.spellbook_holes").start(buf, { hole_stop(buf, hole) }, keys, conjure, {})
  return true
end

-- OPTS is the `spellbook` table of setup.
function M.setup(o)
  opts = o
  require("sorcerer.spellbook_next").setup()
  vim.api.nvim_create_user_command("Spellbook", function(c)
    local sub = table.remove(c.fargs, 1)
    if sub == "new" then return M.new(c.fargs) end
    if sub == "check" then return M.check(c.fargs) end
    if sub == "holes" then return M.holes() end
    if sub == "sync" then return M.sync() end
    if sub == "model" then return M.model(c.fargs[1]) end
    if sub == "status" then return require("sorcerer.spellbook_status").command(c.fargs[1]) end
    if sub == "test" then return require("sorcerer.spellbook_tests").command(c.fargs[1]) end
    if sub == "fix" then
      local given = {}
      for _, arg in ipairs(c.fargs) do
        local name, value = arg:match("^([%w_%-]+)=(.*)$")
        if name then given[name] = value end
      end
      return M.fix_here(given)
    end
    say("spellbook: use `:Spellbook new [generator] [input=value…]`, `:Spellbook fix [input=value…]`, `:Spellbook sync`, `:Spellbook model [name]`, `:Spellbook status [Root]`, `:Spellbook test [here|file|all|last|failed|stop|results|quickfix]`, `:Spellbook check [file…]` or `:Spellbook holes`", vim.log.levels.WARN)
  end, {
    nargs = "*",
    complete = function(lead, line)
      local tests = require("sorcerer.spellbook_tests")
      local test_lead = line:match("^%s*Spellbook%s+test%s+(%S*)$")
      if test_lead then
        return vim.tbl_filter(function(s) return vim.startswith(s, test_lead) end, tests.subcommands)
      end
      if not line:match("^%s*Spellbook%s+%S*$") then return {} end
      return vim.tbl_filter(function(s) return vim.startswith(s, lead) end, { "new", "fix", "sync", "model", "status", "test", "check", "holes" })
    end,
    desc = "spellbook: write a generator's files",
  })
  require("sorcerer.spellbook_tests").setup()
  require("sorcerer.program").forget()
  local group = vim.api.nvim_create_augroup("sorcerer_spellbook", { clear = true })
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "BufWritePost", "BufEnter" }, {
    group = group,
    callback = function(a)
      local was_attached = #vim.lsp.get_clients({ name = "spellbook", bufnr = a.buf }) > 0
      M.attach(a.buf)
      if a.event == "BufWritePost" and not was_attached then M.first_save(a.buf) end
    end,
  })
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then M.attach(buf) end
  end
end

return M
