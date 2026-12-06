-- The plan of a generation as a scratch float: each file with its status, then the text of each
-- new file, its holes lit, and the hunks of each changed file (a fix's), `+` lines in DiffAdd and
-- `-` lines in DiffDelete. <CR> applies, q or <Esc> cancels. Nothing here talks to a server.
local M = {}

local ns = vim.api.nvim_create_namespace("sorcerer_spellbook_plan")

-- `+3 −1`, `region modules: +1 −0` or `region ports: set up, 2 items`.
local function changed_text(file)
  local counts = ("+%d −%d"):format(file.added or 0, file.removed or 0)
  if not file.region then return counts end
  if file.set_up then
    return ("region %s: set up, %d %s"):format(file.region, file.set_up, file.set_up == 1 and "item" or "items")
  end
  return ("region %s: %s"):format(file.region, counts)
end

-- The float's lines; the (0-based) lines to light as holes, each with the placeholder's text
-- (or "" when the server did not say); the sections: each new file's `{ path, first_row
-- (0-based row of its first line), text }`; and the (0-based) rows of a diff's added and removed
-- lines, `{ [row] = "DiffAdd" | "DiffDelete" }`. PLAN is the server's reply.
-- The plan's notes (a generator's, such as `This starts Aggregate`) come first, one line each.
-- Example: a changed file with `+3 -1` is the row `~ close_table.py (+3 −1)`, then under
-- `── close_table.py ──` its hunks; a file whose owned region changes names it,
-- `~ commands/mod.rs (region modules: +1 −0)` (`(region ports: set up, 2 items)` for a sync that
-- sets one up).
function M.lines(plan)
  local lines, lit, sections, diff = {}, {}, {}, {}
  for _, note in ipairs(plan.notes or {}) do table.insert(lines, note) end
  for _, file in ipairs(plan.files) do
    if file.status == "skipped" then
      table.insert(lines, ("= %s (exists, skipped)"):format(file.path))
    elseif file.status == "changed" then
      table.insert(lines, ("~ %s (%s)"):format(file.path, changed_text(file)))
    else
      table.insert(lines, ("+ %s (%d lines)"):format(file.path, file.lines))
    end
  end
  local placeholders = 0
  for _, hole in ipairs(plan.holes) do
    if hole.source == "placeholder" then placeholders = placeholders + 1 end
  end
  table.insert(lines, ("%d %s to fill"):format(placeholders, placeholders == 1 and "hole" or "holes"))
  for _, file in ipairs(plan.files) do
    if file.status == "changed" then
      table.insert(lines, "")
      table.insert(lines, ("── %s ──"):format(file.path))
      for _, hunk in ipairs(file.hunks or {}) do
        table.insert(lines, hunk.header)
        for _, row in ipairs(hunk.lines) do
          table.insert(lines, row)
          local sign = row:sub(1, 1)
          if sign == "+" then diff[#lines - 1] = "DiffAdd" elseif sign == "-" then diff[#lines - 1] = "DiffDelete" end
        end
      end
    elseif file.status == "new" then
      table.insert(lines, "")
      table.insert(lines, ("── %s ──"):format(file.path))
      local first = #lines
      local body = vim.split(file.text, "\n", { plain = true, trimempty = true })
      vim.list_extend(lines, body)
      table.insert(sections, { path = file.path, first_row = first, text = table.concat(body, "\n") })
      for _, hole in ipairs(plan.holes) do
        for _, place in ipairs(hole.places) do
          if hole.source == "placeholder" and place.file == file.path then lit[first + place.line - 1] = place.text or "" end
        end
      end
    end
  end
  return lines, lit, sections, diff
end

-- Colour each section of BUF as its file's language: the tree-sitter `highlights` captures of a
-- parser over the section's text, as `@capture.lang` extmarks (so a colour scheme's own groups
-- apply). A file with no filetype, parser or highlights query is left plain, silently.
-- Example: a section for `a.lua` gets `@keyword.lua` on its `local`; a `.nolang` one nothing.
function M.highlight(buf, sections)
  for _, section in ipairs(sections) do
    local ft = vim.filetype.match({ filename = section.path })
    -- Neovim 0.10 knows a language only once it is loaded, so the filetype itself is the fallback
    local lang = ft and (vim.treesitter.language.get_lang(ft) or ft)
    local ok, parser = false, nil
    if lang then ok, parser = pcall(vim.treesitter.get_string_parser, section.text, lang) end
    local query = ok and vim.treesitter.query.get(lang, "highlights")
    if ok and query then
      local tree = parser:parse()[1]
      for id, node in query:iter_captures(tree:root(), section.text) do
        local name = query.captures[id]
        if name:sub(1, 1) ~= "_" then
          local sr, sc, er, ec = node:range()
          pcall(vim.api.nvim_buf_set_extmark, buf, ns, section.first_row + sr, sc, {
            end_row = section.first_row + er,
            end_col = ec,
            hl_group = "@" .. name .. "." .. lang,
            priority = 100,
          })
        end
      end
    end
  end
end

-- Light the placeholder PLACE_TEXT on row ROW of BUF (the whole line when its text is unknown).
local function light_hole(buf, row, place_text)
  local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ""
  local from, to = line:find(place_text, 1, true)
  if place_text == "" or not from then
    from = (line:find("%S") or 1)
    to = #line
  end
  vim.api.nvim_buf_set_extmark(buf, ns, row, from - 1, { end_row = row, end_col = to, hl_group = "SorcererHolePlaceholder", priority = 150 })
end

-- The float's title. Example: ` spellbook: command · <CR> apply · q cancel `; for a fix
-- ` spellbook: fix commands-use-ports · Use a port the service has · 2 files changed · 4 new ·
-- app bistro (from the finding) · <CR> apply · q cancel `; for a sync ` spellbook: sync · 1 file
-- changed · <CR> apply · q cancel `. SETTLED is the inputs the finding gave.
function M.title(plan, settled)
  if plan.generator == "sync" then
    local n = #plan.files
    return (" spellbook: sync · %d %s changed · <CR> apply · q cancel "):format(n, n == 1 and "file" or "files")
  end
  if not plan.fix then return (" spellbook: %s · <CR> apply · q cancel "):format(plan.generator) end
  local changed, fresh = 0, 0
  for _, file in ipairs(plan.files) do
    if file.status == "changed" then changed = changed + 1 elseif file.status == "new" then fresh = fresh + 1 end
  end
  local parts = { ("spellbook: fix %s"):format(plan.fix.rule), plan.fix.label,
    ("%d %s changed"):format(changed, changed == 1 and "file" or "files") }
  if fresh > 0 then table.insert(parts, ("%d new"):format(fresh)) end
  local names = vim.tbl_keys(settled or {})
  table.sort(names)
  if #names > 0 then
    table.insert(parts, table.concat(vim.tbl_map(function(n) return n .. " " .. settled[n] end, names), ", ") .. " (from the finding)")
  end
  return " " .. table.concat(parts, " · ") .. " · <CR> apply · q cancel "
end

-- Put PLAN's lines in BUF, coloured: each new file as its language, its holes lit, the diff
-- lines of a changed file. What BUF held before is replaced. Returns the number of lines.
function M.draw(buf, plan)
  local lines, lit, sections, diff = M.lines(plan)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  M.highlight(buf, sections)
  for row, place_text in pairs(lit) do light_hole(buf, row, place_text) end
  for row, group in pairs(diff) do
    vim.api.nvim_buf_set_extmark(buf, ns, row, 0, { line_hl_group = group, priority = 90 })
  end
  vim.bo[buf].modifiable = false
  return #lines
end

-- Show PLAN in a float. ON_APPLY runs on <CR>; `q` and <Esc> close the float. SETTLED names
-- the inputs a fix's finding gave, for the title. ON_BACK, when given, runs after `q` or <Esc>,
-- and the title says `q back` instead of `q cancel`: the generator window's full review opens
-- on top of the form, and `q` returns to it with everything still typed.
function M.show(plan, on_apply, settled, on_back)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  M.draw(buf, plan)
  local box = require("sorcerer.spellbook_box").now()
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    style = "minimal",
    border = "rounded",
    title = on_back and M.title(plan, settled):gsub("q cancel $", "q back ") or M.title(plan, settled),
    zindex = 60,
    width = box.width,
    height = box.height,
    row = box.row,
    col = box.col,
  })
  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
  vim.keymap.set("n", "<CR>", function()
    close()
    on_apply()
  end, { buffer = buf, nowait = true })
  local function leave()
    close()
    if on_back then on_back() end
  end
  for _, key in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", key, leave, { buffer = buf, nowait = true })
  end
  return buf
end

return M
