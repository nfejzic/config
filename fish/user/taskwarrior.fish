# Taskwarrior counts for the prompt, replacing the tmux status segment
# (tmux/bin/tw-status.fish), which Rex has no counterpart for.
#
# Before each prompt this exports TW_STATUS, the colored segment, which the
# starship `env_var.TW_STATUS` module in starship/pure.toml prints as is.
# Inside Rex it also reports the counts as a Program Status record (OSC 7501),
# which shows in Rex's Activity view.
#
# Four `task` calls take ~50ms, too slow for every prompt, so the counts are
# cached and recomputed only when the task database changes, or once a minute
# so that tasks becoming overdue show up even when nothing is edited.

set -g __tw_db "$HOME/.local/share/task/taskchampion.sqlite3"
set -g __tw_mtime ""
set -g __tw_checked_at 0
set -g __tw_reported ""

function __tw_count
    command task rc.verbose=nothing rc.confirmation=off $argv 2>/dev/null | string match -r '^\d+$'
    or echo 0
end

function __tw_prompt --on-event fish_prompt
    test -f "$__tw_db"; or return

    set -l now (date +%s)
    if test (path mtime -- "$__tw_db") = "$__tw_mtime"; and test (math $now - $__tw_checked_at) -lt 60
        return
    end
    set -l wip (__tw_count +ACTIVE count)
    # To do counts only what can be started now, like the `next` report in
    # task/init.nix: a long list of tasks that are stuck behind others is
    # noise that makes the actionable ones harder to see.
    set -l todo (__tw_count +PENDING -WAITING -BLOCKED count)
    set -l blocked (__tw_count +PENDING -WAITING +BLOCKED count)
    # Overdue deliberately includes blocked tasks: a deadline hidden behind a
    # dependency is exactly the one that would slip, and it says "do the
    # blocker now".
    set -l over (__tw_count +OVERDUE count)

    # Even a read-only `task count` writes to the database, so the mtime is
    # taken after the queries; taken before, it would never match again.
    set -g __tw_mtime (path mtime -- "$__tw_db")
    set -g __tw_checked_at $now

    # The segment and its colors are the tmux one's (tmux/bin/tw-status.fish),
    # with the same Nerd Font icons. Neither Comic Code nor Berkeley Mono has
    # them; Rex, like Ghostty, falls back to its bundled Symbols Nerd Font.
    # Unquoted, so fish expands the \u escapes.
    set -l icon_wip \uf04b # nf-fa-play   (in progress)
    set -l icon_todo \uf0ae # nf-fa-tasks  (to do)
    set -l icon_over \uf06d # nf-fa-fire   (overdue)
    set -l icon_blocked \uf056 # nf-fa-minus_circle, a no-entry sign (blocked tasks exist)

    # WIP color: idle / focused / overstretched.
    set -l wip_color green
    if test "$wip" -eq 0
        set wip_color brblack
    else if test "$wip" -gt 2
        set wip_color red
    end

    # TODO color: anything overdue wins, then the number of tasks.
    set -l todo_color red
    if test "$over" -eq 0
        if test "$todo" -eq 0
            set todo_color white
        else if test "$todo" -le 3
            set todo_color yellow
        end
    end

    set -l segment (set_color $wip_color)"$icon_wip $wip "(set_color $todo_color)"$icon_todo $todo"
    test "$over" -gt 0; and set segment "$segment "(set_color red)"$icon_over $over"
    # Blocked tasks get a dim no-entry sign and no number: enough of a
    # reminder that more is queued up, without another count competing for
    # attention. They join the to-do count by themselves once their blockers
    # are done.
    test "$blocked" -gt 0; and set segment "$segment "(set_color brblack)"$icon_blocked"
    set -gx TW_STATUS "$segment"(set_color normal)

    # The record is only for Rex. Other terminals would print the escape
    # sequence or ignore it, so it is not sent there at all.
    test "$TERM_PROGRAM" = rex; or return

    set -l msg "$wip in progress, $todo to do"
    test "$over" -gt 0; and set msg "$msg, $over overdue"
    # The Activity view is looked at on purpose, so the number is fine there.
    test "$blocked" -gt 0; and set msg "$msg, $blocked blocked"

    # Resending an unchanged record could alert Rex again, so only changes go
    # out. Overdue tasks report `error`, which Rex marks for attention;
    # otherwise the record stays `idle`.
    test "$msg" = "$__tw_reported"; and return
    set -g __tw_reported $msg

    set -l state idle
    test "$over" -gt 0; and set state error
    set -l b64 (printf '%s' $msg | base64 | string join '')
    printf '\e]7501;state=%s:id=taskwarrior:app=taskwarrior:msg=%s\e\\' $state $b64
end
