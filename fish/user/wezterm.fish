# Tab labels for WezTerm.
#
# Any program can set the terminal title, and agents such as Claude Code fill
# it with a summary of the conversation. So WezTerm doesn't name tabs after
# the title (see wezterm/wezterm.lua), but after the `tab_label` user
# variable, which only this file sets: before each command, to what
# fish_title prints for it, e.g. `claude(config)`, and back to `fish(config)`
# at the next prompt.

function __wezterm_tab_label --argument-names label
    set -l b64 (printf '%s' $label | base64 | string join '')
    printf '\e]1337;SetUserVar=tab_label=%s\a' $b64
end

function __wezterm_tab_label_preexec --on-event fish_preexec
    __wezterm_tab_label (fish_title $argv[1])
end

function __wezterm_tab_label_prompt --on-event fish_prompt
    __wezterm_tab_label (fish_title)
end
