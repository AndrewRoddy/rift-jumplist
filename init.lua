-- rift-jumplist: Neovim's jump list. `<C-o>` goes back to where you were
-- before a jump, and `<C-i>` (or `<Tab>`, which terminals send for it)
-- goes forward again.
--
-- rift doesn't have a jump list, and plugins can't see which key moved the
-- cursor. So a jump is any move of `min_lines` or more lines at once (G,
-- gg, /, n, %, {, }, gd, ...) or into another buffer. Moves in Insert mode
-- don't count.
--
-- rift doesn't tell plugins about some moves (G, gg, searches, L, <C-d>),
-- so whenever anything else happens (<C-o> / <C-i>, a pause, a mode change,
-- an edit) the cursor is checked against where it was last.
local M = {
  name = "rift-jumplist",
  version = "0.2.0",
  api_level = 1,
  options = {
    back = { type = "table", default = { "<C-o>" }, desc = "Keys that go back" },
    forward = { type = "table", default = { "<C-i>", "<Tab>" }, desc = "Keys that go forward" },
    min_lines = { type = "integer", default = 2, desc = "A move of at least this many lines is a jump" },
    max = { type = "integer", default = 100, desc = "Positions kept" },
  },
}

local opts

-- Positions are { buf, row, col }, with rows from 1 and columns from 0.
local list = {}  -- oldest first
local idx = 1    -- where we are in `list`, or one past the end at the newest
local prev       -- where the cursor was last time we looked
local expect     -- where our own <C-o> / <C-i> is moving the cursor to

local function pos(buf, row, col) return { buf = buf, row = row, col = col } end

local function here()
  local cur = rift.win():cursor()
  return pos(rift.buf().id, cur.row, cur.col)
end

local function same_line(a, b) return a.buf == b.buf and a.row == b.row end
local function same_pos(a, b) return same_line(a, b) and a.col == b.col end

local function is_open(buf)
  local ok, b = pcall(rift.buf, buf)
  return ok and b:is_valid()
end

-- Add a position to the list, like Neovim's setpcmark: an older one on the
-- same line gets dropped first.
local function record(p)
  for i = #list, 1, -1 do
    if same_line(list[i], p) then table.remove(list, i) end
  end
  list[#list + 1] = pos(p.buf, p.row, p.col)
  while #list > opts.max do table.remove(list, 1) end
  idx = #list + 1
end

-- The cursor moved. If it was a jump, remember where it came from. With
-- `any_mode` it counts whatever mode we're in now (for a search or a `:`
-- command that moved it).
local function moved(p, any_mode, settled)
  if expect then
    -- Switching buffers can report the new buffer's old position first, so
    -- every move until the cursor gets there is ours too. `settled` means
    -- the cursor has stopped, so if it isn't there now it never will be.
    local ours = same_line(expect, p) or not settled
    if same_line(expect, p) or settled then expect = nil end
    if ours then prev = p return end
  end
  local mode = rift.mode.get()
  -- Another buffer is a jump whatever the mode (`:e` switches from Command
  -- mode). Within a buffer only Normal and Visual moves count.
  if prev and (prev.buf ~= p.buf or ((any_mode or mode == "normal" or mode == "visual")
    and math.abs(prev.row - p.row) >= opts.min_lines)) then
    record(prev)
  end
  prev = p
end

-- Catch up on a move rift didn't tell us about.
local function sync(any_mode)
  local cur = here()
  if not prev or not same_pos(prev, cur) then moved(cur, any_mode, true) end
  expect = nil
end

local function go(p)
  local cur = here()
  local row = p.row
  local buf = rift.buf(p.buf)
  if p.buf ~= cur.buf then buf:show() end
  -- Lines might have been deleted since then.
  row = math.min(row, math.max(buf:info().line_count, 1))
  local col = math.min(p.col, math.max(#buf:line(row) - 1, 0))
  local target = pos(p.buf, row, col)
  if not same_pos(target, cur) then expect = target end
  rift.win():set_cursor({ row = row, col = col })
  prev = target
end

local function usable(p, cur)
  return is_open(p.buf) and not same_line(p, cur)
end

function M.back()
  sync()
  local cur = here()
  if idx > #list then
    -- Going back from the newest spot, so remember it for <C-i>.
    record(cur)
    idx = #list
  end
  local i = idx - 1
  while i >= 1 and not usable(list[i], cur) do i = i - 1 end
  if i < 1 then return end
  idx = i
  go(list[i])
end

function M.forward()
  sync()
  local cur = here()
  local i = idx + 1
  while i <= #list and not usable(list[i], cur) do i = i + 1 end
  if i > #list then return end
  idx = i
  go(list[i])
end

function M.jumps()
  if #list == 0 then
    rift.notify("Jump list is empty", "info")
    return
  end
  local names = {}
  for _, b in ipairs(rift.buf.list()) do
    local info = b:info()
    names[b.id] = info.name or info.path or tostring(b.id)
  end
  local out = {}
  for i, p in ipairs(list) do
    out[#out + 1] = string.format("%s %3d  %d:%d  %s", i == idx and ">" or " ",
      math.abs(i - idx), p.row, p.col, names[p.buf] or "(closed)")
  end
  if idx > #list then out[#out + 1] = ">" end
  rift.ui.float({ title = "Jumps", lines = out })
end

local function map(keys, fn, desc)
  if type(keys) == "string" then keys = { keys } end
  for _, k in ipairs(keys) do
    rift.map.set("n", k, fn, { desc = desc })
  end
end

function M.setup(o)
  opts = o
  rift.cmd.register("JumpBack", M.back, { desc = "Go to the previous jump position" })
  rift.cmd.register("JumpForward", M.forward, { desc = "Go to the next jump position" })
  rift.cmd.register("Jumps", M.jumps, { desc = "Show the jump list" })
  map(opts.back, M.back, "Go to the previous jump position")
  map(opts.forward, M.forward, "Go to the next jump position")

  local function start()
    if not prev then prev = here() end
  end
  rift.event.on("EditorStart", start)
  rift.event.on("CursorMoved", function(ev) moved(pos(ev.buf.id, ev.row, ev.col)) end)
  -- (Wrapped so the event doesn't get passed in as `any_mode`.)
  rift.event.on("CursorHold", function() sync() end)
  rift.event.on("TextChanged", function() sync() end)
  -- Switching buffers doesn't always move the cursor.
  rift.event.on("BufEnter", function()
    if prev then sync() else start() end
  end)
  rift.event.on("ModeChanged", function(ev)
    -- Moves while typing don't count, but a search or a `:` command that
    -- moved the cursor does.
    if ev.from == "insert" or ev.from == "replace" then
      prev = here()
    else
      sync(true)
    end
  end)
  rift.event.on("BufClose", function(ev)
    for i = #list, 1, -1 do
      if list[i].buf == ev.id then
        table.remove(list, i)
        if i < idx then idx = idx - 1 end
      end
    end
    idx = math.min(idx, #list + 1)
  end)
end

return M
