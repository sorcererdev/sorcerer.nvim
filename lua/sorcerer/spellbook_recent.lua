-- The generators you applied lately, per project root, kept in
-- `stdpath("state")/sorcerer/recent.json` as `{ [root] = { id, … } }`, the latest first. They are
-- a sort order for the window's list and nothing more: a generator the project no longer has is
-- simply not listed, and a file that cannot be read is an empty memory.
local M = {}

-- at most this many generators are remembered for one root
local KEPT = 20

-- the file the memory lives in (a spec points it at a temp file)
M.file = vim.fs.joinpath(vim.fn.stdpath("state"), "sorcerer", "recent.json")

-- The whole memory, `{}` when the file is missing or unreadable.
local function read()
  local ok, lines = pcall(vim.fn.readfile, M.file)
  if not ok then return {} end
  local decoded, memory = pcall(vim.json.decode, table.concat(lines, "\n"))
  return decoded and type(memory) == "table" and memory or {}
end

-- GENERATORS (the server's summaries) reordered for ROOT: the ones applied lately first, the
-- latest at the top, then the rest in the server's order.
-- Example: generators crud, command, page with `page` applied last gives page, crud, command.
function M.order(root, generators)
  local rank = {}
  for i, id in ipairs(read()[root] or {}) do rank[id] = i end
  local ordered = vim.list_extend({}, generators)
  local position = {}
  for i, generator in ipairs(generators) do position[generator] = i end
  table.sort(ordered, function(a, b)
    local ra, rb = rank[a.id] or math.huge, rank[b.id] or math.huge
    if ra ~= rb then return ra < rb end
    return position[a] < position[b]
  end)
  return ordered
end

-- Remember that the generator ID was applied in ROOT: it moves to the top of that root's list.
-- A write that fails is silent; the memory is a convenience.
function M.remember(root, id)
  local memory = read()
  local ids = vim.tbl_filter(function(other) return other ~= id end, memory[root] or {})
  table.insert(ids, 1, id)
  memory[root] = vim.list_slice(ids, 1, KEPT)
  pcall(vim.fn.mkdir, vim.fs.dirname(M.file), "p")
  pcall(vim.fn.writefile, { vim.json.encode(memory) }, M.file)
end

return M
