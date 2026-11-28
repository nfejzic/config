-- WezTerm configuration.
--
-- WezTerm is both the terminal and the multiplexer: the GUI connects to a
-- background mux server (the `unix` domain below), so workspaces outlive the
-- window like tmux sessions do. The tmux workflows (tmux/tmux.conf) are on the
-- same keys after the same prefix, alt+space:
--
--   prefix n  weekly notes           prefix f          open project workspace
--   prefix p  project notes          prefix F          ... after rescanning
--   prefix t  add tasks              prefix s          pick a workspace
--   prefix T  taskwarrior-tui        prefix alt+space  last workspace
--   prefix x  copy mode              prefix ,          rename tab
--   prefix v  quick select           prefix r          reload this file
--   prefix l  launcher
--
-- Panes and tabs are on cmd: cmd+hjkl move (neovim-aware), shift+cmd+hjkl
-- resize, cmd+d / shift+cmd+d split, cmd+w close, cmd+t new tab next to this
-- one, cmd+n / cmd+p next / previous tab.

local wezterm = require("wezterm")
local act = wezterm.action

local config = wezterm.config_builder()
local HOME = os.getenv("HOME")

-- The GUI is started by launchd, whose PATH has none of the nix profiles, so
-- the programs WezTerm runs itself are looked up by hand.
local function find_program(name)
	for _, dir in ipairs({
		"/run/current-system/sw/bin",
		"/etc/profiles/per-user/" .. (os.getenv("USER") or "") .. "/bin",
		HOME .. "/.nix-profile/bin",
		"/opt/homebrew/bin",
		"/usr/local/bin",
		"/usr/bin",
	}) do
		local f = io.open(dir .. "/" .. name, "r")
		if f then
			f:close()
			return dir .. "/" .. name
		end
	end
	return name
end

-- Everything that runs in a popup or in the background goes through fish,
-- which sets up the nix PATH and TASKRC even when it's not interactive.
local FISH = find_program("fish")
local FD = find_program("fd")

-- ==============================================================================
-- Look
-- ==============================================================================

local appearance = wezterm.gui and wezterm.gui.get_appearance() or "Dark"
config.color_scheme = appearance:find("Light") and "kanagawa-lotus" or "rose-pine-moon-custom"

config.font = wezterm.font("Berkeley Mono")
config.font_size = 19
config.harfbuzz_features = {
	"ss05", -- alternative 'r'
	-- Ligatures don't look good in this font.
	"dlig=0",
	"calt=0",
	"liga=0",
}
config.freetype_load_flags = "NO_AUTOHINT"
config.adjust_window_size_when_changing_font_size = false

-- The same font size should look the same on every monitor, so each one gets
-- a DPI tuned by eye. `dpi` covers screens that aren't listed.
local dpi_27in = 124 * 1.2
local dpi_32in = 112 * 1.2
config.dpi = 108
config.dpi_by_screen = {
	["Built-in Retina Display"] = 140 * 1.05,
	["LG HDR QHD"] = dpi_27in,
	["LG HDR 4K"] = dpi_27in,
	["LG ULTRAFINE"] = dpi_27in,
	["LEN T27p-10"] = dpi_27in,
	["DELL U2724DE"] = dpi_27in,
	["DELL P3223QE"] = dpi_32in,
	["DELL P3225QE"] = dpi_32in,
}

config.window_decorations = "MACOS_USE_BACKGROUND_COLOR_AS_TITLEBAR_COLOR|TITLE|RESIZE"
config.window_padding = { left = 0, right = 0, top = 0, bottom = 0 }
config.window_content_alignment = { horizontal = "Center", vertical = "Center" }
config.cursor_blink_rate = 0
config.enable_kitty_keyboard = true
-- The default is 60, which stutters. 255 is the maximum.
config.max_fps = 255

config.use_fancy_tab_bar = false
config.tab_bar_at_bottom = true
config.show_new_tab_button_in_tab_bar = false
config.tab_max_width = 32

-- Make `owner/repo` clickable as a GitHub link, on top of the default rules.
config.hyperlink_rules = wezterm.default_hyperlink_rules()
table.insert(config.hyperlink_rules, {
	regex = [[["]?([\w\d]{1}[-\w\d]+)(/){1}([-\w\d\.]+)["]?]],
	format = "https://www.github.com/$1/$3",
})

-- ==============================================================================
-- Multiplexing
-- ==============================================================================

config.unix_domains = { { name = "unix" } }
config.default_gui_startup_args = { "connect", "unix" }

-- prefix r reloads instead, like tmux's `source-file`.
config.automatically_reload_config = false

-- ==============================================================================
-- Tab titles
-- ==============================================================================

-- Programs may set the terminal title to anything, and agents such as Claude
-- Code fill it with a summary of the conversation. So tabs are not named after
-- the title. In order, a tab is named after:
--
--   1. the name given with prefix , (rename tab), if any;
--   2. the `tab_label` user variable, which fish sets before each command and
--      at each prompt to what its fish_title prints, e.g. `nvim(config)` (see
--      fish/user/wezterm.fish). Other programs don't touch user variables;
--   3. the title, for panes without that fish, e.g. a fresh ssh pane.
--
-- WezTerm can't name tabs after the foreground process itself: panes of the
-- mux server don't report it.
local function tab_label(tab)
	local pane = tab.active_pane
	if tab.tab_title ~= "" then
		return tab.tab_title
	end
	local label = pane.user_vars.tab_label
	if label and label ~= "" then
		return label
	end
	return pane.title
end

-- Background tabs that printed something since you last looked (an agent
-- finishing, a build failing) get a dot.
wezterm.on("format-tab-title", function(tab, _, _, _, _, max_width)
	local marker = ""
	if not tab.is_active and tab.active_pane.has_unseen_output then
		marker = " •"
	end
	local text = " " .. (tab.tab_index + 1) .. " " .. tab_label(tab)
	return wezterm.truncate_right(text, max_width - 1 - wezterm.column_width(marker)) .. marker .. " "
end)

wezterm.on("format-window-title", function(tab)
	return wezterm.mux.get_active_workspace() .. ": " .. tab_label(tab)
end)

-- ==============================================================================
-- Popups
-- ==============================================================================

-- WezTerm has no floating panes, so tmux's display-popup becomes a pane that
-- spans the bottom of the tab, optionally zoomed to fill the whole tab. It
-- starts in the current pane's directory, like `-d "#{pane_current_path}"`,
-- and closes when its command exits, like `-E`.
--
-- On close WezTerm focuses whichever pane comes before the popup in the
-- layout, which isn't necessarily the one you came from. So every popup is
-- remembered here, and update-status (below) puts the focus back once the
-- popup pane is gone.
local popups = {}

local function open_popup(pane, script, opts)
	local tab = pane:tab()
	-- WezTerm can't split a zoomed tab.
	tab:set_zoomed(false)

	local cwd = pane:get_current_working_dir()
	local popup = pane:split({
		direction = "Bottom",
		top_level = true,
		size = opts.size or 0.5,
		cwd = cwd and cwd.file_path or nil,
		args = { FISH, "-c", script },
	})
	-- The new pane is the active one, so this zooms the popup.
	if opts.zoom then
		tab:set_zoomed(true)
	end

	popups[popup:pane_id()] = {
		origin = pane:pane_id(),
		tab_id = tab:tab_id(),
		refresh_tasks = opts.refresh_tasks,
	}
end

local function popup_action(script, opts)
	return wezterm.action_callback(function(_, pane)
		open_popup(pane, script, opts)
	end)
end

-- The scripts stay in tmux/bin, which home-manager installs into
-- ~/.config/tmux/bin, so tmux, Rex and WezTerm share one copy.
local weekly_notes = popup_action(
	"cd ~/Documents/notes/weekly; and nvim (date -d 'next-monday - 7 days' +%Y_%m_%d_week%V.md)",
	{ zoom = true }
)
local project_notes = popup_action("~/.config/tmux/bin/project_notes.fish", { zoom = true })
-- Adding tasks is quick, and it helps to see the pane you came from, so this
-- one isn't zoomed.
local add_tasks = popup_action("~/.config/tmux/bin/task.fish", { size = 0.4, refresh_tasks = true })
local task_tui = popup_action("taskwarrior-tui", { zoom = true, refresh_tasks = true })

-- ==============================================================================
-- Status bar: workspace and taskwarrior counts
-- ==============================================================================

-- The task segment from tmux/bin/tw-status.fish, colored to nudge, not nag:
-- tasks in progress, tasks to do (unblocked only), overdue tasks if there are
-- any, and a dim no-entry sign if some tasks are blocked. The
-- icons come from the Nerd Font symbols WezTerm bundles.
--
-- Counting runs four `task` commands through fish, ~100ms all in all, so the
-- counts are cached. They are recomputed every 15 seconds, like tmux's
-- status-interval, and right after a task popup closes.
local tasks = { segment = {}, refreshed_at = 0 }

local COUNT_TASKS = [[
for filter in '+ACTIVE' '+PENDING -WAITING -BLOCKED' '+OVERDUE' '+PENDING -WAITING +BLOCKED'
    task rc.verbose=nothing (string split ' ' $filter) count 2>/dev/null
end
]]

local function refresh_tasks()
	tasks.refreshed_at = os.time()

	local ok, stdout = wezterm.run_child_process({ FISH, "-c", COUNT_TASKS })
	if not ok then
		tasks.segment = {}
		return
	end
	local counts = {}
	for n in stdout:gmatch("%d+") do
		table.insert(counts, tonumber(n))
	end
	local wip, todo, over, blocked = counts[1] or 0, counts[2] or 0, counts[3] or 0, counts[4] or 0

	-- The colors are tmux's red, green, yellow, white and brightblack, under
	-- WezTerm's names for the ANSI colors.
	--
	-- In progress: idle, focused, or overstretched.
	local wip_color = "Green"
	if wip == 0 then
		wip_color = "Grey"
	elseif wip > 2 then
		wip_color = "Maroon"
	end
	-- To do: anything overdue wins, then the number of tasks.
	local todo_color = "Maroon"
	if over == 0 and todo == 0 then
		todo_color = "Silver"
	elseif over == 0 and todo <= 3 then
		todo_color = "Olive"
	end

	tasks.segment = {
		{ Foreground = { AnsiColor = wip_color } },
		{ Text = "\u{f04b} " .. wip .. " " },
		{ Foreground = { AnsiColor = todo_color } },
		{ Text = "\u{f0ae} " .. todo .. " " },
	}
	if over > 0 then
		table.insert(tasks.segment, { Foreground = { AnsiColor = "Maroon" } })
		table.insert(tasks.segment, { Text = "\u{f06d} " .. over .. " " })
	end
	-- See fish/user/taskwarrior.fish: a dim no-entry sign, no number.
	if blocked > 0 then
		table.insert(tasks.segment, { Foreground = { AnsiColor = "Grey" } })
		table.insert(tasks.segment, { Text = "\u{f056} " })
	end
end

-- WezTerm has no "last workspace", and its workspace switches come from
-- several places (the sessionizer, the workspace picker, the launcher). Rather
-- than hooking each one, the workspace shown at each status update is
-- compared with the one shown before. A switch there and back within one
-- update is missed, which doesn't matter in practice.
local current_workspace, last_workspace

config.status_update_interval = 500

wezterm.on("update-status", function(window, _)
	local workspace = window:active_workspace()
	if workspace ~= current_workspace then
		last_workspace, current_workspace = current_workspace, workspace
	end

	-- Put the focus back where each closed popup came from. If you've
	-- switched to another tab in the meantime, stay there.
	for popup_id, popup in pairs(popups) do
		if not pcall(wezterm.mux.get_pane, popup_id) then
			popups[popup_id] = nil
			if popup.refresh_tasks then
				tasks.refreshed_at = 0
			end
			local found, origin = pcall(wezterm.mux.get_pane, popup.origin)
			if found and window:active_tab():tab_id() == popup.tab_id then
				origin:activate()
			end
		end
	end

	if os.time() - tasks.refreshed_at >= 15 then
		refresh_tasks()
	end

	-- The workspace lights up while the prefix is pressed.
	window:set_left_status(wezterm.format({
		{ Foreground = { AnsiColor = window:leader_is_active() and "Olive" or "Grey" } },
		{ Text = " [" .. workspace .. "] " },
	}))
	window:set_right_status(wezterm.format(tasks.segment))
end)

-- ==============================================================================
-- Sessionizer (tmux/bin/tmux-sessionizer)
-- ==============================================================================

-- Pick a git repository under ~/Developer and switch to the workspace named
-- after it, creating it in the repository if needed. The list is cached until
-- prefix F rescans.
local projects

local function open_project(window, pane)
	if not projects then
		local ok, stdout, stderr = wezterm.run_child_process({
			FD,
			"-H",
			"-I",
			"-td",
			"--prune",
			"--max-depth=3",
			"^.git$",
			HOME .. "/Developer",
		})
		if not ok then
			wezterm.log_error("listing projects failed: " .. stderr)
			return
		end
		projects = {}
		for line in stdout:gmatch("[^\n]+") do
			local dir = line:gsub("/%.git/?$", "")
			table.insert(projects, { id = dir, label = dir })
		end
	end

	window:perform_action(
		act.InputSelector({
			title = "Select project",
			fuzzy = true,
			choices = projects,
			action = wezterm.action_callback(function(win, p, dir)
				if dir then
					win:perform_action(
						act.SwitchToWorkspace({ name = dir:match("[^/]+$"), spawn = { cwd = dir } }),
						p
					)
				end
			end),
		}),
		pane
	)
end

-- ==============================================================================
-- Keys
-- ==============================================================================

-- cmd+t opens the tab next to the current one, like tmux's `new-window -a`.
-- WezTerm puts new tabs at the end, so the tab is moved afterwards.
local function spawn_tab_next_to_current(window, pane)
	local mux_window = window:mux_window()
	local index
	for _, info in ipairs(mux_window:tabs_with_info()) do
		if info.is_active then
			index = info.index
		end
	end
	local cwd = pane:get_current_working_dir()
	mux_window:spawn_tab({ cwd = cwd and cwd.file_path or nil })
	window:perform_action(act.MoveTab(index + 1), pane)
end

-- smart-splits makes cmd+hjkl and shift+cmd+hjkl neovim-aware: inside nvim
-- they become alt+hjkl and alt+shift+hjkl, which nvim handles, and hand the
-- move back to WezTerm at the edge of its own windows. cmd+w does the same for
-- closing (nvim maps alt+w to :quit).
local smart_splits = wezterm.plugin.require("https://github.com/mrjones2014/smart-splits.nvim")

local function close_pane(window, pane)
	if smart_splits.is_vim(pane) then
		window:perform_action(act.SendKey({ key = "w", mods = "ALT" }), pane)
	else
		window:perform_action(act.CloseCurrentPane({ confirm = false }), pane)
	end
end

config.leader = { key = " ", mods = "ALT", timeout_milliseconds = 1000 }

config.keys = {
	-- Both delete the previous word, in the shell and in neovim.
	{ key = "Backspace", mods = "CTRL", action = act.SendKey({ key = "w", mods = "CTRL" }) },
	{ key = "Backspace", mods = "OPT", action = act.SendKey({ key = "w", mods = "CTRL" }) },

	{ key = "d", mods = "SUPER", action = act.SplitHorizontal({ domain = "CurrentPaneDomain" }) },
	{ key = "d", mods = "SUPER|SHIFT", action = act.SplitVertical({ domain = "CurrentPaneDomain" }) },
	{ key = "w", mods = "SUPER", action = wezterm.action_callback(close_pane) },
	{ key = "t", mods = "SUPER", action = wezterm.action_callback(spawn_tab_next_to_current) },
	{ key = "t", mods = "SUPER|SHIFT", action = act.SpawnTab("CurrentPaneDomain") },
	{ key = "n", mods = "SUPER", action = act.ActivateTabRelative(1) },
	{ key = "p", mods = "SUPER", action = act.ActivateTabRelative(-1) },
	{ key = "LeftArrow", mods = "SUPER|SHIFT", action = act.MoveTabRelative(-1) },
	{ key = "RightArrow", mods = "SUPER|SHIFT", action = act.MoveTabRelative(1) },

	{ key = "n", mods = "LEADER", action = weekly_notes },
	{ key = "p", mods = "LEADER", action = project_notes },
	{ key = "t", mods = "LEADER", action = add_tasks },
	{ key = "T", mods = "LEADER", action = task_tui },

	{ key = "f", mods = "LEADER", action = wezterm.action_callback(open_project) },
	{
		key = "F",
		mods = "LEADER",
		action = wezterm.action_callback(function(window, pane)
			projects = nil
			open_project(window, pane)
		end),
	},
	{ key = "s", mods = "LEADER", action = act.ShowLauncherArgs({ flags = "FUZZY|WORKSPACES" }) },
	{
		key = " ",
		mods = "LEADER|ALT",
		action = wezterm.action_callback(function(window, pane)
			if last_workspace then
				window:perform_action(act.SwitchToWorkspace({ name = last_workspace }), pane)
			end
		end),
	},

	{ key = "x", mods = "LEADER", action = act.ActivateCopyMode },
	{ key = "v", mods = "LEADER", action = act.QuickSelect },
	{
		key = "l",
		mods = "LEADER",
		action = act.ShowLauncherArgs({
			flags = "FUZZY|TABS|DOMAINS|KEY_ASSIGNMENTS|WORKSPACES|COMMANDS|LAUNCH_MENU_ITEMS",
		}),
	},
	{
		key = ",",
		mods = "LEADER",
		action = act.PromptInputLine({
			description = "Tab name (empty to name it after its pane again)",
			action = wezterm.action_callback(function(window, _, line)
				if line then
					window:active_tab():set_title(line)
				end
			end),
		}),
	},
	{ key = "r", mods = "LEADER", action = act.ReloadConfiguration },
}

-- Copy mode keeps its defaults, plus vim-style scrolling. The mux server
-- reads this file too, and it has no `wezterm.gui`.
if wezterm.gui then
	config.key_tables = wezterm.gui.default_key_tables()
	for _, key in ipairs({
		{ key = "e", mods = "CTRL", action = act.Multiple({ act.ScrollByLine(1), act.CopyMode("MoveDown") }) },
		{ key = "y", mods = "CTRL", action = act.Multiple({ act.ScrollByLine(-1), act.CopyMode("MoveUp") }) },
		{ key = "d", mods = "CTRL", action = act.CopyMode("PageDown") },
		{ key = "u", mods = "CTRL", action = act.CopyMode("PageUp") },
	}) do
		table.insert(config.key_tables.copy_mode, key)
	end
end

smart_splits.apply_to_config(config, {
	modifiers = {
		move = { wezterm = "SUPER", neovim = "ALT" },
		resize = { wezterm = "SUPER|SHIFT", neovim = "ALT|SHIFT" },
	},
})

return config
