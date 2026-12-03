-- scry's margin in code buffers: one sign a row for the findings scry publishes (source
-- `scry`, code = the issue type, `<type>-stale` when the unit changed since the review),
-- each issue type its own group with the line number tinted the same; every finding also says
-- its first sentence at the end of its line, in its own text group per type. Neovim's own signs and virtual text
-- skip scry's diagnostics, so a finding shows once; its words are whole in the diagnostic
-- float and in scry's "Show why" action.
-- Three more kinds of mark are told apart from scry's and from each other, each its own glyph
-- and group, drawn here in the `sorcerer_marks` namespace (Neovim's own display skips them
-- while their look is on): a spellbook hole `◇` (SorcererHole, the placeholder itself in
-- SorcererHolePlaceholder), a spellbook rule finding `≡` (SorcererRuleError/Warn/Hint by
-- severity) and a conjured change `✦` (SorcererConjured). A glyph set to `false` gives that
-- kind back to Neovim's own display.
local M = {}

M.sign_ns = vim.api.nvim_create_namespace("sorcerer_scry_signs")
M.marks_ns = vim.api.nvim_create_namespace("sorcerer_marks")
M.default_looks = { hole = "◇", rule = "≡", conjured = "✦" }
M.looks = vim.deepcopy(M.default_looks)
M.default_glyphs = { bug = "!", assumption = "?", convention = "§", design = "~" }
M.glyphs = vim.deepcopy(M.default_glyphs)
M.fallback_glyph = "•"
M.text = true
M.bug_text = true
M.enabled = true
M.bug_text_width = 60

-- each issue type's sign (and line number) group; any other type gets SorcererSign
M.groups = { bug = "SorcererBug", assumption = "SorcererAssumption", convention = "SorcererConvention" }

-- each issue type's end-of-line text group; any other type gets SorcererText
M.text_groups = { bug = "SorcererBugText", assumption = "SorcererAssumptionText", convention = "SorcererConventionText" }

function M.set_highlights()
  vim.api.nvim_set_hl(0, "SorcererSign", { link = "DiagnosticSignHint", default = true })
  vim.api.nvim_set_hl(0, "SorcererBug", { link = "DiagnosticSignError", default = true })
  vim.api.nvim_set_hl(0, "SorcererAssumption", { link = "DiagnosticSignWarn", default = true })
  vim.api.nvim_set_hl(0, "SorcererConvention", { link = "DiagnosticSignInfo", default = true })
  vim.api.nvim_set_hl(0, "SorcererBugText", { link = "DiagnosticVirtualTextError", default = true })
  vim.api.nvim_set_hl(0, "SorcererAssumptionText", { link = "DiagnosticVirtualTextWarn", default = true })
  vim.api.nvim_set_hl(0, "SorcererConventionText", { link = "DiagnosticVirtualTextInfo", default = true })
  vim.api.nvim_set_hl(0, "SorcererText", { link = "DiagnosticVirtualTextHint", default = true })
  vim.api.nvim_set_hl(0, "SorcererStale", { link = "Comment", default = true })
  vim.api.nvim_set_hl(0, "SorcererHole", { link = "Special", default = true })
  vim.api.nvim_set_hl(0, "SorcererHolePlaceholder", { link = "DiagnosticUnderlineHint", default = true })
  vim.api.nvim_set_hl(0, "SorcererRuleError", { link = "DiagnosticSignError", default = true })
  vim.api.nvim_set_hl(0, "SorcererRuleWarn", { link = "DiagnosticSignWarn", default = true })
  vim.api.nvim_set_hl(0, "SorcererRuleHint", { link = "DiagnosticSignHint", default = true })
  vim.api.nvim_set_hl(0, "SorcererConjured", { link = "DiagnosticSignOk", default = true })
end

-- The first sentence of MESSAGE's first line, cut to WIDTH characters with an ellipsis.
local function first_sentence(message, width)
  local line = vim.trim(vim.split(tostring(message or ""), "\n", { plain = true })[1] or "")
  local sentence = line:match("^(.-[%.!?])%s") or line
  if vim.fn.strchars(sentence) > width then sentence = vim.fn.strcharpart(sentence, 0, width - 1) .. "…" end
  return sentence
end

-- Which look a spellbook or conjure diagnostic D has ("hole", "rule", "conjured"), or nil.
local function look_of(d)
  if d.source == "spellbook" then return d.code == "hole" and "hole" or "rule" end
  if d.source == "conjure" and d.code == "change" then return "conjured" end
end

-- Neovim's handler NAME, showing everything but what sorcerer draws itself: scry's findings
-- (while `scry.signs` is on); for the signs handler, holes, rule findings and conjured changes
-- whose look is on; for the underline handler, conjured changes whose look is on. Wrapped once a session; turning a look off turns the
-- skipping off again.
local wrapped = {}
local function without_own(name)
  local h = vim.diagnostic.handlers[name]
  if wrapped[name] or not h or not h.show then return end
  wrapped[name] = true
  local show = h.show
  h.show = function(namespace, bufnr, diagnostics, opts)
    local keep = {}
    for _, d in ipairs(diagnostics) do
      local look = look_of(d)
      -- A conjured change is a record of what conjure wrote (for undo and why), not a problem:
      -- its `✦` is enough, and an underline would make finished code look wrong.
      local ours
      if name == "underline" then
        ours = look == "conjured" and M.looks.conjured
      else
        ours = (d.source == "scry" and M.enabled) or (name == "signs" and M.looks[look])
      end
      if not ours then table.insert(keep, d) end
    end
    return show(namespace, bufnr, keep, opts)
  end
end

local severity_groups = {
  [vim.diagnostic.severity.ERROR] = "SorcererRuleError",
  [vim.diagnostic.severity.WARN] = "SorcererRuleWarn",
  [vim.diagnostic.severity.INFO] = "SorcererRuleHint",
  [vim.diagnostic.severity.HINT] = "SorcererRuleHint",
}

-- Whether row ROW of buffer BUF still holds END_COL columns (END_COL nil: whether the row is
-- there at all). A diagnostic does not move with edits: after a formatter or a workspace edit it
-- can name a row or a column the buffer no longer has, until its server publishes again.
-- Example: on a 27-column line, fits(buf, row, 58) is false and fits(buf, row) is true.
local function fits(buf, row, end_col)
  if row >= vim.api.nvim_buf_line_count(buf) then return false end
  if end_col == nil then return true end
  return end_col <= #vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
end

-- Draw the hole, rule and conjured marks of buffer BUF.
local function place_marks(buf)
  for _, d in ipairs(vim.diagnostic.get(buf)) do
    local look = look_of(d)
    local glyph = look and fits(buf, d.lnum) and M.looks[look]
    if glyph then
      local mark
      if look == "hole" then
        mark = { sign_text = glyph, sign_hl_group = "SorcererHole", priority = 15 }
        -- the placeholder itself, when the server gave its span (a whole-line range spans lines)
        if d.end_lnum == nil or d.end_lnum == d.lnum then
          local end_col = d.end_col
          if end_col and end_col > d.col and fits(buf, d.lnum, end_col) then
            vim.api.nvim_buf_set_extmark(buf, M.marks_ns, d.lnum, d.col, { end_row = d.lnum, end_col = end_col, hl_group = "SorcererHolePlaceholder", priority = 15 })
          end
        end
      elseif look == "rule" then
        local group = severity_groups[d.severity] or "SorcererRuleHint"
        mark = { sign_text = glyph, sign_hl_group = group, priority = 18 }
      else
        mark = { sign_text = glyph, sign_hl_group = "SorcererConjured", number_hl_group = "SorcererConjured", priority = 25 }
      end
      vim.api.nvim_buf_set_extmark(buf, M.marks_ns, d.lnum, 0, mark)
    end
  end
end

-- Whether a finding of issue type KIND says its words at the end of its line: `scry.text`
-- turns them all off, `scry.bug_text = false` (the older option) only the bugs'.
local function says_words(kind)
  return M.text and (kind ~= "bug" or M.bug_text)
end

-- The extmark options for one finding F ({ d, kind, stale }): its glyph, its tinted line
-- number and, unless turned off, its first sentence at the end of the line. A stale finding
-- is dimmed throughout. Example: a convention "Use the clock. It is faked." gives the sign
-- `§` and the text `§ Use the clock.` in SorcererConventionText.
local function finding_mark(f)
  local group = f.stale and "SorcererStale" or (M.groups[f.kind] or "SorcererSign")
  local glyph = M.glyphs[f.kind] or M.fallback_glyph
  local mark = { sign_text = glyph, sign_hl_group = group, number_hl_group = group, priority = 20 }
  if says_words(f.kind) then
    local words_group = f.stale and "SorcererStale" or (M.text_groups[f.kind] or "SorcererText")
    mark.virt_text = { { glyph .. " " .. first_sentence(f.d.message, M.bug_text_width), words_group } }
    mark.virt_text_pos = "eol"
  end
  return mark
end

function M.place_signs(buf)
  if not vim.api.nvim_buf_is_valid(buf) then return end
  vim.api.nvim_buf_clear_namespace(buf, M.sign_ns, 0, -1)
  vim.api.nvim_buf_clear_namespace(buf, M.marks_ns, 0, -1)
  place_marks(buf)
  if not M.enabled then return end
  -- one finding a row: a bug before any other type
  local rows, order = {}, {}
  for _, d in ipairs(vim.diagnostic.get(buf)) do
    if d.source == "scry" and fits(buf, d.lnum) then
      local kind, stale = tostring(d.code or ""):gsub("%-stale$", "")
      local had = rows[d.lnum]
      if not had then table.insert(order, d.lnum) end
      if not had or (kind == "bug" and had.kind ~= "bug") then rows[d.lnum] = { d = d, kind = kind, stale = stale > 0 } end
    end
  end
  for _, lnum in ipairs(order) do
    vim.api.nvim_buf_set_extmark(buf, M.sign_ns, lnum, 0, finding_mark(rows[lnum]))
  end
end

-- OPTS is the `scry` table of setup: `signs` (glyphs by issue type, or false), `text` (the end-of-line words, every type) and
-- `bug_text` (false: no words for bugs only).
-- ALL, when given, is the whole setup table: it holds the looks of holes (`spellbook.signs.hole`),
-- rule findings (`spellbook.signs.rule`) and conjured changes (`conjure.sign`).
function M.setup(opts, all)
  opts = opts or {}
  all = all or {}
  local book, conj = all.spellbook or {}, all.conjure or {}
  local book_signs = book.signs
  M.looks = {
    hole = (book_signs ~= false) and (type(book_signs) == "table" and book_signs.hole or M.default_looks.hole) or nil,
    rule = (book_signs ~= false) and (type(book_signs) == "table" and book_signs.rule or M.default_looks.rule) or nil,
    conjured = (conj.sign ~= false) and (conj.sign or M.default_looks.conjured) or nil,
  }
  for _, kind in ipairs({ "hole", "rule" }) do
    if type(book_signs) == "table" and book_signs[kind] == false then M.looks[kind] = nil end
  end
  M.enabled = opts.signs ~= false
  M.glyphs = vim.tbl_extend("force", M.default_glyphs, type(opts.signs) == "table" and opts.signs or {})
  M.text = opts.text ~= false
  M.bug_text = opts.bug_text ~= false
  M.set_highlights()
  without_own("signs")
  without_own("virtual_text")
  without_own("underline")
  local group = vim.api.nvim_create_augroup("sorcerer_signs", { clear = true })
  vim.api.nvim_create_autocmd("DiagnosticChanged", { group = group, callback = function(a) M.place_signs(a.buf) end })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = M.set_highlights })
end

return M
