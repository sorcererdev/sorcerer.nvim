-- What spellbook read in an aggregate ("what I read"), as a float: the server's screen, then the
-- problems it found, if any. The server writes the screen; this file only draws it.
local M = {}

-- The float's lines: the screen, then `problems:` and each problem indented, after a blank line.
-- Example: a screen of 6 lines and one problem give 9 lines, the last two being `problems:` and
-- `  Workout.entries: write Vec<Entry>: an empty list already says there are none`.
function M.lines(reply)
  local lines = vim.deepcopy(reply.lines or {})
  local problems = reply.problems or {}
  if #problems == 0 then return lines end
  table.insert(lines, "")
  table.insert(lines, "problems:")
  for _, problem in ipairs(problems) do table.insert(lines, "  " .. problem) end
  return lines
end

-- The float's title. Example: ` spellbook: what I read in Workout `.
function M.title(reply)
  local name = reply.aggregate and reply.aggregate.name or "the file"
  return (" spellbook: what I read in %s "):format(name)
end

-- Show REPLY (`{ aggregate, lines, problems }` of `spellbook.model`) in a float in the middle of
-- the screen. `q` and `<Esc>` close it. Returns the float's buffer.
function M.show(reply)
  local lines = M.lines(reply)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.b[buf].spellbook_read = true
  local title = M.title(reply)
  local box = require("sorcerer.spellbook_box").now()
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    style = "minimal",
    border = "rounded",
    title = title,
    width = box.width,
    height = box.height,
    row = box.row,
    col = box.col,
  })
  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
  for _, key in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", key, close, { buffer = buf, nowait = true })
  end
  return buf
end

return M
