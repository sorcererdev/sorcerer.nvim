-- The corner line: while lackey runs a task, or the task waits for you, one line at the bottom
-- right of the editor says what it does, wherever you are working:
--
--   ⟳ lackey: rename Order to Purchase · 5 of 16 · writing invoice.py (212 lines) · $0.61 · 4m12s · <leader>mlt
--
-- It is drawn from the server's `sorcerer/task` (the task's whole state; lackey's internals
-- book, "The server", has the message). The server writes the sentence; this file adds the
-- title in front, the clock (ticked here once a second from `startedAt` while the agent runs,
-- plus a resumed task's `earlierSeconds`) and the key that shows the task behind, and picks the colour:
-- `SorcererCorner` (linked to `Comment`), `SorcererCornerWaiting` (linked to `WarningMsg`)
-- while the task waits for your answer. The line is gone when the task ends (`standing` is
-- `ended`) or the server exits.
--
-- It is a float that never takes the cursor: not focusable, one line, above the status line,
-- cut on the left when the editor is narrower than it. `working = { corner = false }` in setup
-- turns it off.
local M = {}

local enabled = true
-- the task drawn, its float and buffer, and the clock's timer
local task, win, buf, clock = nil, nil, nil, nil

function M.set_highlights()
  vim.api.nvim_set_hl(0, "SorcererCorner", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "SorcererCornerWaiting", { link = "WarningMsg", default = true })
end

-- The seconds since the epoch of an ISO 8601 time in UTC (`2026-12-03T22:14:05Z`, fractions of a
-- second ignored), or nil. Counted by the civil-calendar rule, not os.time, which reads local
-- time.
local function epoch_seconds(iso)
  local y, mo, d, h, mi, s = tostring(iso):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then return nil end
  y, mo = tonumber(y), tonumber(mo)
  if mo <= 2 then y = y - 1 end
  local era = math.floor(y / 400)
  local year_of_era = y - era * 400
  local day_of_year = math.floor((153 * (mo + (mo > 2 and -3 or 9)) + 2) / 5) + tonumber(d) - 1
  local day_of_era = year_of_era * 365 + math.floor(year_of_era / 4) - math.floor(year_of_era / 100) + day_of_year
  local days = era * 146097 + day_of_era - 719468
  return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
end

-- A time as lackey writes it: `9s`, `4m12s`.
function M.clock_text(seconds)
  local minutes = math.floor(seconds / 60)
  if minutes == 0 then return seconds .. "s" end
  return string.format("%dm%02ds", minutes, seconds % 60)
end

-- The clock of task VIEW at NOW (seconds since the epoch): `4m12s`. It ticks from this run's
-- `startedAt` only while the agent runs (`state` running or asking); a task waiting on its
-- question shows `earlierSeconds`, every run's, standing still.
function M.clock(view, now)
  local started = epoch_seconds(view.startedAt) or now
  local runs = view.state == "running" or view.state == "asking"
  local seconds = (tonumber(view.earlierSeconds) or 0) + (runs and math.max(0, now - started) or 0)
  return M.clock_text(seconds)
end

-- The corner line of task VIEW at NOW (seconds since the epoch), without the cut: the title, the
-- server's sentence, the clock (`M.clock`) and the key that shows the task (when it is bound).
-- Example: 252 s after its start, `⟳ lackey: rename Order · 5 of 16 · $0.61 · 4m12s · <leader>mlt`.
function M.text(view, now)
  local parts = { "⟳ lackey: " .. (view.title or ""), view.text, M.clock(view, now) }
  local key = require("sorcerer.keys").lhs("lackey_task")
  if key then table.insert(parts, key) end
  return table.concat(vim.tbl_filter(function(part) return part and part ~= "" end, parts), " · ")
end

-- TEXT cut on the left to WIDTH display cells, with `…` where it was cut.
local function cut_to(text, width)
  if vim.fn.strdisplaywidth(text) <= width then return text end
  local chars = vim.fn.strchars(text)
  local from = 0
  while from < chars and vim.fn.strdisplaywidth("…" .. vim.fn.strcharpart(text, from)) > width do
    from = from + 1
  end
  return "…" .. vim.fn.strcharpart(text, from)
end

local function stop_clock()
  if clock then
    clock:stop()
    clock:close()
    clock = nil
  end
end

-- Takes the line away.
function M.close()
  stop_clock()
  if win and vim.api.nvim_win_is_valid(win) then pcall(vim.api.nvim_win_close, win, true) end
  if buf and vim.api.nvim_buf_is_valid(buf) then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
  task, win, buf = nil, nil, nil
end

-- Where the float goes: the bottom right, above the command line and the last status line.
local function float_config(width)
  local status_line = vim.o.laststatus > 0 and 1 or 0
  return {
    relative = "editor",
    anchor = "SE",
    row = math.max(1, vim.o.lines - vim.o.cmdheight - status_line),
    col = vim.o.columns,
    width = math.max(1, width),
    height = 1,
    focusable = false,
    style = "minimal",
    zindex = 40,
  }
end

local function open_float(config)
  return vim.api.nvim_open_win(buf, false, vim.tbl_extend("force", config, { noautocmd = true }))
end

-- Draws the line for the task held, at the time now.
local function draw()
  if not task then return end
  local text = cut_to(M.text(task, os.time()), vim.o.columns)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { text })
  local config = float_config(vim.fn.strdisplaywidth(text))
  if win and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_win_set_config(win, config)
  else
    win = open_float(config)
  end
  local group = task.standing == "waitingForAnswer" and "SorcererCornerWaiting" or "SorcererCorner"
  vim.wo[win].winhighlight = "Normal:" .. group .. ",NormalFloat:" .. group
end

local function keep_clock()
  if clock then return end
  clock = vim.uv.new_timer()
  clock:start(1000, 1000, vim.schedule_wrap(function()
    if clock then draw() end
  end))
end

-- Draws task VIEW (a `sorcerer/task` message), or takes the line away when it has ended.
function M.show(view)
  if not enabled or type(view) ~= "table" then return end
  if view.standing == "ended" then return M.close() end
  task = view
  draw()
  keep_clock()
end

-- Whether the mouse is on the line. The float never takes the focus, so a mapping on its buffer
-- would never be reached and `getmousepos()` names the window under it: the click is placed by
-- the float's own cells.
local function mouse_on_line()
  if not (win and vim.api.nvim_win_is_valid(win)) then return false end
  local mouse = vim.fn.getmousepos()
  local at = vim.api.nvim_win_get_position(win)
  local column = mouse.screencol - 1
  return mouse.screenrow - 1 == at[1] and column >= at[2] and column < at[2] + vim.api.nvim_win_get_width(win)
end

-- A click on the line shows the task. The click itself still goes to the window under the line.
local function watch_clicks()
  local left_mouse = vim.keycode("<LeftMouse>")
  vim.on_key(function(key)
    if key == left_mouse and mouse_on_line() then vim.schedule(require("sorcerer.task_buffer").open) end
  end, vim.api.nvim_create_namespace("sorcerer_corner_click"))
end

-- The float, while the line is drawn (for the specs).
function M.window()
  if win and vim.api.nvim_win_is_valid(win) then return win end
end

-- OPTS is the `working` table of setup: `corner = false` draws no corner line.
function M.setup(opts)
  enabled = not (opts and opts.corner == false)
  M.close()
  M.set_highlights()
  local group = vim.api.nvim_create_augroup("sorcerer_corner", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = M.set_highlights })
  vim.api.nvim_create_autocmd("VimResized", { group = group, callback = function() draw() end })
  watch_clicks()
end

return M
