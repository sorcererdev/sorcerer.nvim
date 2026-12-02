-- The one box every spellbook float fills: the generator window, a sequence's checklist, the full
-- review of a plan and the model read-out. It depends only on the editor's size, never on what the
-- float shows, so moving between them or acting in one never resizes or moves anything.
local M = {}

-- The box for the editor as it is now: 4 columns and 3 lines of margin on each side, at least 40
-- by 10. WIDTH and HEIGHT are inside the border; ROW and COL place the border's top-left corner.
-- Example: in a 160 × 48 editor the box is 150 × 40 at row 3, col 4 (the border makes it
-- 152 × 42).
function M.now()
  local width = math.max(40, vim.o.columns - 10)
  local height = math.max(10, vim.o.lines - 8)
  return {
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height - 2) / 2)),
    col = math.max(0, math.floor((vim.o.columns - width - 2) / 2)),
  }
end

return M
