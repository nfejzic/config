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
-- Anything else is dropped. Each line becomes its plain text, and each run
-- of styled text a highlight span.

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

-- Styles are interned: every distinct style gets one table and one key, so
-- spans can refer to it by a small integer instead of copying tables.
local style_list, style_ids = {}, {}

local function style_key(style)
  return table.concat({
    tostring(style.fg), tostring(style.bg),
    style.bold and "b" or "", style.dim and "d" or "", style.italic and "i" or "",
    style.underline and "u" or "", style.reverse and "r" or "", style.strikethrough and "s" or "",
  }, ",")
end

local function intern(style)
  if next(style) == nil then return 0 end
  local key = style_key(style)
  local id = style_ids[key]
  if not id then
    id = #style_list + 1
    style_list[id] = style
    style_ids[key] = id
  end
  return id
end

local ZWSP = "\226\128\139"
local find, sub, rep, concat = string.find, string.sub, string.rep, table.concat

local function parse(data)
  -- OSC 4 ; n ; rgb:rr/gg/bb ST sets palette entry n.
  data = data:gsub("\27%]4;(%d+);rgb:(%x+)/(%x+)/(%x+)\27\\", function(n, r, g, b)
    palette[tonumber(n)] = "#" .. r:sub(1, 2) .. g:sub(1, 2) .. b:sub(1, 2)
    return ""
  end)

  -- Rex's dump ends with the cursor position and the empty rows under it.
  -- The ends are trimmed by hand: gsub with a `$`-anchored pattern still
  -- tries every position in the string, which costs ~0.4 s on a full dump.
  local last = #data
  local cursor_at = find(data, "\27%[%d+;%d+H$", math.max(1, last - 32))
  if cursor_at then last = cursor_at - 1 end
  while last > 0 and find(sub(data, last, last), "^[\r\n%s]$") do
    last = last - 1
  end
  data = sub(data, 1, last)

  -- Zero-width spaces show as `<200b>` in a buffer. The starship prompt is
  -- full of them: starship/pure.toml uses U+200B as the git_status symbols,
  -- so that `*` appears without a count after it.
  if find(data, ZWSP, 1, true) then
    data = data:gsub(ZWSP, "")
  end

  -- `spans` is flat: row, start, end, style id, four entries per span.
  local lines, spans = {}, {}
  local nspans = 0
  local sgr_cache = {}
  local style, sid = new_style(), 0

  local parts, nparts, len = {}, 0, 0
  local pos, size = 1, #data

  -- Lines are trimmed by hand too, for the same reason as above.
  local byte = string.byte
  local function finish_line()
    local text = concat(parts, "", 1, nparts)
    local last = #text
    while last > 0 do
      local c = byte(text, last)
      if c ~= 32 and c ~= 9 and c ~= 13 then break end
      last = last - 1
    end
    lines[#lines + 1] = last == #text and text or sub(text, 1, last)
    nparts, len = 0, 0
  end

  while pos <= size do
    -- The next escape or line break, whichever comes first.
    local stop = find(data, "[\27\n]", pos)
    local chunk_end = (stop or size + 1) - 1

    if chunk_end >= pos then
      local chunk = sub(data, pos, chunk_end)
      if sub(chunk, -1) == "\r" then chunk = sub(chunk, 1, -2) end
      if chunk ~= "" then
        nparts = nparts + 1
        parts[nparts] = chunk
        if sid ~= 0 then
          spans[nspans + 1], spans[nspans + 2], spans[nspans + 3], spans[nspans + 4] =
            #lines, len, len + #chunk, sid
          nspans = nspans + 4
        end
        len = len + #chunk
      end
    end

    if not stop then break end

    if sub(data, stop, stop) == "\n" then
      finish_line()
      pos = stop + 1
    else
      local _, seq_end, params, final = find(data, "^%[([%d;:]*)(%a)", stop + 1)
      if seq_end then
        if final == "m" then
          -- Rex emits a full SGR for nearly every cell run, mostly the same
          -- few; cache the resulting style per (current style, codes).
          local cache_key = sid .. "|" .. params
          local cached = sgr_cache[cache_key]
          if cached then
            sid = cached
            style = sid == 0 and new_style() or style_list[sid]
          else
            style = apply_sgr(copy(style), (params:gsub(":", ";")))
            sid = intern(style)
            sgr_cache[cache_key] = sid
          end
        elseif final == "C" or final == "X" then
          local blank = rep(" ", tonumber(params) or 1)
          nparts = nparts + 1
          parts[nparts] = blank
          if sid ~= 0 then
            spans[nspans + 1], spans[nspans + 2], spans[nspans + 3], spans[nspans + 4] =
              #lines, len, len + #blank, sid
            nspans = nspans + 4
          end
          len = len + #blank
        end
        pos = seq_end + 1
      else
        -- An escape we don't know the shape of; skip just the ESC.
        pos = stop + 1
      end
    end
  end
  finish_line()

  return lines, spans
end

-- ==============================================================================
-- Highlights
-- ==============================================================================

-- One highlight group per distinct style, `RexScrollback<id>`. They are
-- defined, and redefined, by `define_groups`: `:colorscheme` clears every
-- highlight group, and the nvim config applies its colorscheme on VimEnter,
-- after this file has already run.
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
  for id, style in ipairs(style_list) do
    define_group("RexScrollback" .. id, style)
  end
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

define_groups()

-- The highlights are extmarks, in a span list built by `parse`. Trailing
-- whitespace was trimmed from each line, so a span may end past it.
local ns = vim.api.nvim_create_namespace("rex_scrollback")
local set_extmark = vim.api.nvim_buf_set_extmark
local group_names = {}
for id = 1, #style_list do group_names[id] = "RexScrollback" .. id end
for i = 1, #spans, 4 do
  local row, start_col, end_col = spans[i], spans[i + 1], spans[i + 2]
  local width = #lines[row + 1]
  if end_col > width then end_col = width end
  if start_col < end_col then
    set_extmark(buf, ns, row, start_col, { end_col = end_col, hl_group = group_names[spans[i + 3]] })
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
