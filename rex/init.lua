-- Rex configuration, ported from tmux/tmux.conf and ghostty/tmux/config.
--
-- Under Ghostty + tmux, Ghostty forwarded every cmd+X to tmux as alt+X, and
-- tmux did the work. Rex is both the terminal and the multiplexer, so here
-- cmd+X and alt+X are both bound directly to the action tmux performed for
-- alt+X. The tmux prefix (alt+space) survives as the first key of sequences.
--
-- Theme and font are not set here: Rex keeps them in its app settings. The
-- font is written by rex/init.nix; the theme has to be imported by hand.

local HOME = os.getenv("HOME")
local TERMINAL = "com.superlogical.terminal"

-- ==============================================================================
-- Session history (for tmux's `switch-client -l`)
-- ==============================================================================

-- Rex has no "last session" action and no event for the app switching
-- sessions, so we keep our own most-recently-used list. Every action in this
-- file records the session it ran in (the pane-movement
-- keys are pressed constantly, so the list stays fresh). Switching back then
-- means going to the most recent session that isn't the current one.
--
-- The list lives in a file rather than a Lua variable, because nothing says
-- the config's Lua state survives between actions, and it must survive a
-- config reload anyway.
--
-- Known gap: a session you switch to with the mouse and leave again without
-- pressing any of these keys is never recorded, so it is skipped.

local STATE_DIR = HOME .. "/.local/state/rex"
local SESSION_HISTORY = STATE_DIR .. "/session-history"
local SESSION_HISTORY_MAX = 16

local function read_session_history()
	local ids = {}
	local f = io.open(SESSION_HISTORY, "r")
	if f then
		for line in f:lines() do
			if line ~= "" then
				table.insert(ids, line)
			end
		end
		f:close()
	end
	return ids
end

local function remember_session(session_id)
	if not session_id then
		return
	end
	local ids = read_session_history()
	-- Most actions run in the session already at the top; skip the write.
	if ids[1] == session_id then
		return
	end

	local updated = { session_id }
	for _, id in ipairs(ids) do
		if id ~= session_id and #updated < SESSION_HISTORY_MAX then
			table.insert(updated, id)
		end
	end

	local f = io.open(SESSION_HISTORY, "w")
	if not f then
		rex.exec({ "mkdir", "-p", STATE_DIR })
		f = io.open(SESSION_HISTORY, "w")
	end
	if f then
		f:write(table.concat(updated, "\n"), "\n")
		f:close()
	end
end

-- The focused pane's working directory, so new tabs and popups start where
-- you are, like tmux's -c / -d "#{pane_current_path}".
local function focused_cwd()
	local res = rex.block.call(TERMINAL, "pwd", {})
	if not res or not res.pwd then
		return nil
	end
	-- The terminal reports an OSC 7 URL: file://<host>/<percent-encoded path>.
	local path = res.pwd:gsub("^file://[^/]*", "")
	return (path:gsub("%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end))
end

-- ==============================================================================
-- Neovim-aware pane navigation (smart-splits replacement)
-- ==============================================================================

-- In tmux, smart-splits made alt+hjkl, alt+shift+hjkl and alt+w neovim-aware:
-- inside nvim the key went to nvim (which moves between its own windows), and
-- elsewhere tmux acted on its panes. Rex has no smart-splits backend, so these
-- actions do the same check themselves by asking the focused terminal for its
-- foreground process. At the edge of its layout, nvim hands the move back to
-- Rex by running `rex focus <direction>` (see nvim/lua/plugins/smart_splits.lua).

local function nvim_in_foreground()
	local proc = rex.block.call(TERMINAL, "process", {})
	local fg = proc and proc.foreground
	if not fg then
		-- Not a terminal, or the process is unknown: let Rex handle the key.
		return false
	end
	-- The nix wrapper may exec nvim under a name such as `.nvim-wrapped`.
	return fg.name:match("nvim") ~= nil
end

rex.action({
	name = "smart_focus",
	title = "Focus Pane (Neovim-aware)",
	args = { direction = "string" },
	run = function(ctx, args)
		remember_session(ctx.session_id)
		if nvim_in_foreground() then
			local nvim_keys = { left = "h", down = "j", up = "k", right = "l" }
			rex.client.queue("pane.send_key", { key = "alt+" .. nvim_keys[args.direction] })
		else
			rex.client.queue("pane.focus", { direction = args.direction })
		end
	end,
})

rex.action({
	name = "smart_resize",
	title = "Resize Pane (Neovim-aware)",
	args = { direction = "string" },
	run = function(ctx, args)
		remember_session(ctx.session_id)
		if nvim_in_foreground() then
			local nvim_keys = { left = "h", down = "j", up = "k", right = "l" }
			rex.client.queue("pane.send_key", { key = "alt+shift+" .. nvim_keys[args.direction] })
		else
			-- tmux resized by 3 cells (@smart-splits_resize_step_size).
			rex.client.queue("pane.resize", { amount = 3, direction = args.direction })
		end
	end,
})

-- Counts the panes in the tab (a Rex "window") holding `block_id`, floating
-- ones included, so closing a popup over a single pane closes only the popup.
-- Returns nil when the layout can't be read, and the caller then falls back
-- to closing just the pane.
local function panes_in_tab(block_id)
	local view = rex.session.view({})
	for _, window in ipairs(view and view.windows or {}) do
		local count, found = 0, false
		for _, layer in ipairs(window.layers or {}) do
			for _, block in ipairs(layer.blocks or {}) do
				count = count + 1
				if block.block_id == block_id then
					found = true
				end
			end
		end
		if found then
			return count
		end
	end
	return nil
end

rex.action({
	name = "smart_close",
	title = "Close Pane (Neovim-aware)",
	run = function(ctx, args)
		remember_session(ctx.session_id)
		if nvim_in_foreground() then
			-- nvim maps <A-w> to :quit on its own window.
			rex.client.queue("pane.send_key", { key = "alt+w" })
		elseif panes_in_tab(ctx.block_id) == 1 then
			-- The last pane: close the whole tab, like tmux's kill-pane did when
			-- it took the window with it.
			rex.client.queue("client.tab.close", {})
		else
			rex.client.queue("pane.close", {})
		end
	end,
})

for _, mod in ipairs({ "cmd", "alt" }) do
	rex.bind(mod .. "+h", "smart_focus", { direction = "left" })
	rex.bind(mod .. "+j", "smart_focus", { direction = "down" })
	rex.bind(mod .. "+k", "smart_focus", { direction = "up" })
	rex.bind(mod .. "+l", "smart_focus", { direction = "right" })

	rex.bind("shift+" .. mod .. "+h", "smart_resize", { direction = "left" })
	rex.bind("shift+" .. mod .. "+j", "smart_resize", { direction = "down" })
	rex.bind("shift+" .. mod .. "+k", "smart_resize", { direction = "up" })
	rex.bind("shift+" .. mod .. "+l", "smart_resize", { direction = "right" })

	rex.bind(mod .. "+w", "smart_close")
end

-- ==============================================================================
-- Splits, tabs and windows
-- ==============================================================================

-- cmd+d, shift+cmd+d and cmd+t are left out on purpose: Rex's defaults on them
-- already split right, split down and open a new tab.
rex.bind("alt+d", "pane.split", { direction = "right" })
rex.bind("alt+shift+d", "pane.split", { direction = "down" })
rex.bind("alt+shift+=", "pane.balance")

-- New tab right after the current one, like tmux's `new-window -a`. Rex only
-- adds tabs at the end, so the tab is created there and then moved; the app
-- is then told to show it by position, because it doesn't follow the
-- server's idea of the active tab. Plain `new-window` (at the end) stays
-- Rex's own client.tab.new.
rex.action({
	name = "tab_new_next",
	title = "New Tab Next to Current",
	run = function(ctx)
		-- Only the app's own actions here. Creating and moving the tab on the
		-- server, then asking the app to show it, got the app out of step: it
		-- showed the wrong tab about half the time. The app runs queued actions
		-- in order, so each move applies to the tab the previous step showed.
		--
		-- The server is only asked how many tabs follow the current one. The
		-- current tab is the one holding the focused pane; the server's
		-- active_window_id isn't kept in sync with the tab the app shows.
		local view = assert(rex.session.view({}))
		local current_idx = nil

		for i, w in ipairs(view.windows) do
			for _, layer in ipairs(w.layers or {}) do
				for _, block in ipairs(layer.blocks or {}) do
					if block.block_id == ctx.block_id then
						current_idx = i
					end
				end
			end
		end

		-- New Tab adds the tab at the end and shows it. Moving it back past
		-- every tab after the current one puts it right after the current one.
		rex.client.queue("client.tab.new", {})
		local tabs_after = current_idx and (#view.windows - current_idx) or 0
		for _ = 1, tabs_after do
			rex.client.queue("client.tab.move.backward", {})
		end
	end,
})

rex.bind("cmd+t", "tab_new_next")
rex.bind("alt+t", "tab_new_next")
rex.bind("alt+shift+t", "client.tab.new")
rex.bind("shift+cmd+t", "client.tab.new")

-- The same actions as Rex's defaults on ctrl+tab and ctrl+shift+tab, which
-- stay as they are.
rex.bind("alt+n", "client.tab.next")
rex.bind("alt+p", "client.tab.previous")
rex.bind("cmd+n", "client.tab.next")
rex.bind("cmd+p", "client.tab.previous")

-- Tabs by number. cmd+1 to cmd+8 already go to tabs 1 to 8 by default; only
-- cmd+9 differs, because Rex sends it to the last tab and tmux to tab 9.
for i = 1, 9 do
	rex.bind("alt+" .. i, "client.tab.goto", { index = i })
end
rex.bind("cmd+9", "client.tab.goto", { index = 9 })

rex.bind("shift+cmd+n", "client.window.new")

-- ==============================================================================
-- Clipboard, fonts, config, and shell editing
-- ==============================================================================

rex.bind("cmd+c", "pane.copy")
rex.bind("cmd+v", "pane.paste")
rex.bind("cmd+0", "client.font.reset")
rex.bind("shift+cmd+,", "client.config.reload")

-- Both delete the previous word (ctrl+w) in the shell and in neovim.
rex.bind("ctrl+backspace", "pane.send_key", { key = "ctrl+w" })
rex.bind("alt+backspace", "pane.send_key", { key = "ctrl+w" })

-- ==============================================================================
-- Popups (tmux display-popup) and the alt+space prefix
-- ==============================================================================

-- tmux's display-popup becomes a floating pane centred over the window. It
-- starts in the focused pane's directory, like `-d "#{pane_current_path}"`,
-- and closes when its command exits, like `-E`.

local function open_popup(command, size)
	local _, err = rex.session.new_layer({
		bounds = { (1 - size) / 2, (1 - size) / 2, size, size },
		focus = true,
		layout = rex.layout.block({
			flavor = "com.superlogical.terminal.shell",
			options = { command = command, cwd = focused_cwd() },
		}),
	})
	if err then
		error("opening the popup failed: " .. err)
	end
end

-- The scripts stay in tmux/bin, which home-manager installs into
-- ~/.config/tmux/bin, so both multiplexers share one copy.
rex.action({
	name = "task_add",
	title = "Add Tasks",
	keywords = "taskwarrior todo",
	run = function()
		open_popup({ HOME .. "/.config/tmux/bin/task.fish" }, 0.6)
	end,
})

rex.action({
	name = "task_tui",
	title = "Open Taskwarrior TUI",
	keywords = "taskwarrior todo",
	run = function()
		open_popup({ "taskwarrior-tui" }, 0.9)
	end,
})

rex.action({
	name = "notes_weekly",
	title = "Open Weekly Notes",
	run = function()
		open_popup({
			"sh",
			"-c",
			'cd ~/Documents/notes/weekly; date -d "next-monday - 7 days" +"%Y_%m_%d_week%V.md" | xargs nvim',
		}, 0.8)
	end,
})

rex.action({
	name = "notes_project",
	title = "Open Project Notes",
	run = function()
		open_popup({ HOME .. "/.config/tmux/bin/project_notes.fish" }, 0.8)
	end,
})

rex.bind("alt+space>t", "task_add")
rex.bind("alt+space>shift+t", "task_tui")
rex.bind("alt+space>n", "notes_weekly")
rex.bind("alt+space>p", "notes_project")

-- cmd+k now focuses up, so the session picker moves to the prefix. tmux's
-- `prefix s` opened a fuzzy session chooser, which is what this does.
rex.bind("alt+space>s", "session.switch")

-- ==============================================================================
-- Last session
-- ==============================================================================

-- See "Session history" at the top for how the history is kept.
rex.action({
	name = "session_last",
	title = "Go to Last Session",
	keywords = "previous recent toggle switch-client",
	run = function(ctx)
		local live = {}
		local list = rex.call("session.list")
		for _, s in ipairs(list and list.sessions or {}) do
			live[s.session_id] = true
		end

		for _, id in ipairs(read_session_history()) do
			if id ~= ctx.session_id and live[id] then
				remember_session(ctx.session_id)
				remember_session(id)
				rex.client.queue("session.select", { session_id = id })
				return
			end
		end
	end,
})

-- tmux had this on `prefix M-space`, so pressing alt+space twice toggles.
rex.bind("alt+space>alt+space", "session_last")

-- ==============================================================================
-- Sessionizer (tmux/bin/tmux-sessionizer)
-- ==============================================================================

-- Pick a repository with fzf in a popup, then switch to its session, creating
-- it first if needed. All of that happens in rex/bin/rex-sessionizer; this
-- action only opens the popup and returns at once.
--
-- It must not wait for the popup: the app sends key presses and actions to
-- the server one at a time, so an action that waits holds back every key
-- typed meanwhile, including the ones meant for fzf, which then never
-- finishes. The script switches the app itself with `rex do session.select`,
-- which needs Remote Control (Settings > Server > Client Info).

rex.action({
	name = "sessionizer",
	title = "Open Project Session…",
	keywords = "sessionizer project repository fzf",
	run = function(ctx)
		remember_session(ctx.session_id)
		open_popup({ HOME .. "/.config/rex/bin/rex-sessionizer" }, 0.8)
	end,
})

-- Lets the sessionizer script add its switch to the session history, since a
-- switch from the CLI isn't a key action and isn't recorded otherwise.
rex.action({
	name = "session_last_record",
	title = "Record Session Switch",
	args = { from = "string", to = "string" },
	run = function(ctx, args)
		remember_session(args.from)
		remember_session(args.to)
	end,
})

rex.bind("alt+space>f", "sessionizer")

-- ==============================================================================
-- Scrollback in Neovim (instead of tmux copy-mode-vi)
-- ==============================================================================

-- Rex has no keyboard copy mode. Instead, dump the pane's screen and
-- scrollback, colors included, into a scratch file and show it in nvim in a
-- popup: vi motions, search, visual mode, and `y` (nvim uses the system
-- clipboard, clipboard=unnamedplus). The popup starts at the bottom, like copy
-- mode. rex/bin/scrollback.lua explains how the colors are shown.

rex.action({
	name = "scrollback_nvim",
	title = "Open Scrollback in Neovim",
	keywords = "copy mode vi select scrollback history",
	run = function(ctx)
		remember_session(ctx.session_id)

		-- Large scrollback comes back in parts: the first reply carries an `id`
		-- when more remains, and blob_read returns the rest piece by piece.
		-- `vt` keeps the colors as escape sequences, and `extra_palette` adds
		-- the pane's palette; rex/bin/scrollback.lua turns both into highlights.
		-- `unwrap` joins lines the pane wrapped, so the popup shows each as one
		-- unwrapped line.
		local first, err = rex.block.call(TERMINAL, "format", {
			format = "vt",
			extra_palette = true,
			trim = true,
			unwrap = true,
			max_bytes = 983040,
		})
		if err then
			error("reading the scrollback failed: " .. err)
		end

		local parts = { first.content }
		local offset = #first.content
		while first.id do
			local chunk, berr = rex.block.call(TERMINAL, "blob_read", {
				id = first.id,
				offset = offset,
				max_bytes = 983040,
			})
			if berr then
				error("reading the scrollback failed: " .. berr)
			end
			table.insert(parts, chunk.data)
			offset = offset + #chunk.data
			if chunk.eof or #chunk.data == 0 then
				break
			end
		end

		local path = os.tmpname()
		local f = assert(io.open(path, "w"))
		f:write(table.concat(parts))
		f:close()

		open_popup({
			"sh",
			"-c",
			'REX_SCROLLBACK_FILE="$1" nvim -c "luafile $HOME/.config/rex/bin/scrollback.lua"; rm -f "$1"',
			"sh",
			path,
		}, 0.9)
	end,
})

-- tmux had copy mode on `prefix x`.
rex.bind("alt+space>x", "scrollback_nvim")
