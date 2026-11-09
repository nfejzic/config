-- Shows a Rex pane's scrollback, with its colors, for the `scrollback_nvim`
-- action in rex/init.lua (alt+space x). Run as:
--
--     REX_SCROLLBACK_FILE=<file> nvim -c "luafile ~/.config/rex/bin/scrollback.lua"
--
-- The file holds the scrollback as escape sequences (Rex's `vt` format).
-- A plain buffer would show those as literal `^[[38;5;7m` noise, so the file
-- is played through nvim's built-in terminal, which renders the colors.
-- Terminal buffers still get normal mode, so vi motions, `/` search, visual
-- mode and `y` work as in any buffer, and `y` reaches the system clipboard
-- through clipboard=unnamedplus.
--
-- Two quirks of terminal buffers: lines longer than this window wrap at its
-- width, and the buffer ends with nvim's "[Process exited 0]" line.

local file = vim.env.REX_SCROLLBACK_FILE

-- Rex keeps about 100,000 lines; 100,000 is also nvim's maximum.
vim.o.scrollback = 100000

vim.cmd.terminal("cat " .. vim.fn.shellescape(file))

vim.wo.number = false
vim.wo.relativenumber = false
vim.wo.signcolumn = "no"

-- Start at the bottom, like tmux's copy mode. `cat` may still be printing
-- when this file finishes, so wait until it has exited.
vim.api.nvim_create_autocmd("TermClose", {
  buffer = 0,
  once = true,
  callback = function()
    vim.schedule(function()
      vim.cmd("normal! G")
    end)
  end,
})
