-- Shows a Rex pane's scrollback, with its colors, for the `scrollback_nvim`
-- action in rex/init.lua (alt+space x). Run as:
--
--     REX_SCROLLBACK_FILE=<file> nvim -c "luafile ~/.config/rex/bin/scrollback.lua"
--
-- The file holds the scrollback as escape sequences (Rex's `vt` format). We
-- strip them into a plain text buffer and draw the colors as extmark
-- highlights. A normal buffer, unlike a terminal buffer, can show long lines
-- unwrapped ('nowrap'), and vi motions, `/` search, visual mode and `y` work
-- as usual; `y` reaches the system clipboard through clipboard=unnamedplus.

-- ==============================================================================
-- Parsing
-- ==============================================================================

-- Rex's `vt` dump only uses a few sequences, since it describes a finished
-- screen rather than a live program:
--
--   ESC [ ... m   SGR: colors and bold/dim/italic/underline/reverse.
--   ESC [ n C     cursor forward n cells, which Rex uses for runs of spaces.
--   ESC [ n X     erase n cells: also blank space, here.
--   ESC [ r;c H   the final cursor position, at the very end.
--
-- Anything else is dropped. Each line becomes its plain text plus a list of
-- spans { start_byte, end_byte, style }.

local function new_style()
  return {}
end

local function copy(style)
  local s = {}
  for k, v in pairs(style) do s[k] = v end
  return s
end

-- The dump starts with the pane's palette (OSC 4, requested with
-- `extra_palette` in rex/init.lua), so palette colors come out exactly as the
-- pane drew them, whatever nvim's own theme is. Until then they stay indexes.
local palette = {}

local function color256(n)
  if n < 16 then return n end
  if palette[n] then return palette[n] end
  if n < 232 then
    n = n - 16
    local levels = { 0, 95, 135, 175, 215, 255 }
    local r, g, b = math.floor(n / 36), math.floor(n / 6) % 6, n % 6
    return string.format("#%02x%02x%02x", levels[r + 1], levels[g + 1], levels[b + 1])
  end
  local v = 8 + (n - 232) * 10
  return string.format("#%02x%02x%02x", v, v, v)
end

local function apply_sgr(style, params)
  if params == "" then params = "0" end
  local codes = {}
  for p in (params .. ";"):gmatch("([^;]*);") do
    table.insert(codes, tonumber(p) or 0)
  end

  local i = 1
  while i <= #codes do
    local c = codes[i]
    if c == 0 then
      style = new_style()
    elseif c == 1 then style.bold = true
    elseif c == 2 then style.dim = true
    elseif c == 3 then style.italic = true
    elseif c == 4 then style.underline = true
    elseif c == 7 then style.reverse = true
    elseif c == 9 then style.strikethrough = true
    elseif c == 22 then style.bold = nil; style.dim = nil
    elseif c == 23 then style.italic = nil
    elseif c == 24 then style.underline = nil
    elseif c == 27 then style.reverse = nil
    elseif c == 29 then style.strikethrough = nil
    elseif c >= 30 and c <= 37 then style.fg = c - 30
    elseif c >= 90 and c <= 97 then style.fg = c - 90 + 8
    elseif c == 39 then style.fg = nil
    elseif c >= 40 and c <= 47 then style.bg = c - 40
    elseif c >= 100 and c <= 107 then style.bg = c - 100 + 8
    elseif c == 49 then style.bg = nil
    elseif c == 38 or c == 48 then
      local key = c == 38 and "fg" or "bg"
      if codes[i + 1] == 5 and codes[i + 2] then
        style[key] = color256(codes[i + 2])
        i = i + 2
      elseif codes[i + 1] == 2 and codes[i + 4] then
        style[key] = string.format("#%02x%02x%02x", codes[i + 2], codes[i + 3], codes[i + 4])
        i = i + 4
      end
    end
    i = i + 1
  end
  return style
end

local function parse(data)
  -- OSC 4 ; n ; rgb:rr/gg/bb ST sets palette entry n.
  data = data:gsub("\27%]4;(%d+);rgb:(%x+)/(%x+)/(%x+)\27\\", function(n, r, g, b)
    palette[tonumber(n)] = "#" .. r:sub(1, 2) .. g:sub(1, 2) .. b:sub(1, 2)
    return ""
  end)

  -- Rex's dump ends with the cursor position and the empty rows under it.
  data = data:gsub("\27%[%d+;%d+H$", ""):gsub("[\r\n%s]+$", "")

  local lines, spans = {}, {}
  local style = new_style()

  for raw in (data .. "\n"):gmatch("(.-)\r?\n") do
    local text, line_spans = {}, {}
    local len = 0
    local pos = 1

    local function emit(chunk)
      if chunk == "" then return end
      -- Zero-width spaces show as `<200b>` in a buffer. The starship prompt is
      -- full of them: starship/pure.toml uses U+200B as the git_status
      -- symbols, so that `*` appears without a count after it.
      chunk = chunk:gsub("\226\128\139", "")
      if chunk == "" then return end
      table.insert(text, chunk)
      if next(style) then
        table.insert(line_spans, { len, len + #chunk, style })
      end
      len = len + #chunk
    end

    while pos <= #raw do
      local esc = raw:find("\27", pos, true)
      if not esc then
        emit(raw:sub(pos))
        break
      end
      emit(raw:sub(pos, esc - 1))

      local params, final, stop = raw:match("^%[([%d;:]*)(%a)()", esc + 1)
      if params then
        if final == "m" then
          style = apply_sgr(copy(style), params:gsub(":", ";"))
        elseif final == "C" or final == "X" then
          emit(string.rep(" ", tonumber(params) or 1))
        end
        pos = stop
      else
        -- An escape we don't know the shape of; skip just the ESC.
        pos = esc + 1
      end
    end

    table.insert(lines, (table.concat(text):gsub("%s+$", "")))
    table.insert(spans, line_spans)
  end

  return lines, spans
end

-- ==============================================================================
-- Highlights
-- ==============================================================================

-- One highlight group per distinct style. The groups are defined, and
-- redefined, by `define_groups` below: `:colorscheme` clears every highlight
-- group, and the nvim config applies its colorscheme on VimEnter, after this
-- file has already run.
local groups = {}
local styles = {}

local function resolve(color)
  if type(color) == "number" then
    return palette[color] or vim.g["terminal_color_" .. color]
  end
  return color
end

local function define_group(name, style)
  local fg, bg = resolve(style.fg), resolve(style.bg)

  -- Dim has no highlight attribute; draw it halfway between the text color
  -- and the background instead.
  if style.dim then
    local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
    local from = fg and tonumber(fg:sub(2), 16) or normal.fg
    local to = normal.bg
    if from and to then
      local mixed = 0
      for shift = 16, 0, -8 do
        local a, b = math.floor(from / 2 ^ shift) % 256, math.floor(to / 2 ^ shift) % 256
        mixed = mixed + math.floor((a + b) / 2) * 2 ^ shift
      end
      fg = string.format("#%06x", mixed)
    end
  end

  -- Without a palette, fall back to cterm palette indexes.
  local ctermfg = type(style.fg) == "number" and style.fg or nil
  local ctermbg = type(style.bg) == "number" and style.bg or nil
  vim.api.nvim_set_hl(0, name, {
    fg = fg, bg = bg, ctermfg = ctermfg, ctermbg = ctermbg,
    bold = style.bold, italic = style.italic, underline = style.underline,
    reverse = style.reverse, strikethrough = style.strikethrough,
  })
end

local function define_groups()
  for name, style in pairs(styles) do
    define_group(name, style)
  end
end

local function group_for(style)
  local key = vim.inspect(style)
  if groups[key] then return groups[key] end

  local name = "RexScrollback" .. (vim.tbl_count(groups) + 1)
  groups[key] = name
  styles[name] = style
  define_group(name, style)
  return name
end

-- ==============================================================================
-- Buffer
-- ==============================================================================

local f = assert(io.open(vim.env.REX_SCROLLBACK_FILE, "rb"))
local data = f:read("*a")
f:close()

local lines, spans = parse(data)

-- A scratch buffer: nothing to save, no "modified" prompt on :q, and no swap
-- file, which must be turned off before any text goes in.
local buf = vim.api.nvim_get_current_buf()
vim.bo[buf].buftype = "nofile"
vim.bo[buf].bufhidden = "wipe"
vim.bo[buf].swapfile = false
vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)

local ns = vim.api.nvim_create_namespace("rex_scrollback")
for row, line_spans in ipairs(spans) do
  local width = #lines[row]
  for _, span in ipairs(line_spans) do
    local start_col, end_col = span[1], math.min(span[2], width)
    if start_col < end_col then
      vim.api.nvim_buf_set_extmark(buf, ns, row - 1, start_col, {
        end_col = end_col,
        hl_group = group_for(span[3]),
      })
    end
  end
end

-- Read-only, and 'nowrap' is the point of this file: long lines scroll
-- sideways (zl / zh, or `$`) instead of wrapping.
vim.bo[buf].modifiable = false
vim.bo[buf].modified = false
vim.wo.wrap = false
vim.wo.number = false
vim.wo.relativenumber = false
vim.wo.signcolumn = "no"
vim.wo.list = false

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("RexScrollback", { clear = true }),
  callback = define_groups,
})

-- Start at the bottom, like tmux's copy mode.
vim.cmd("normal! G")
