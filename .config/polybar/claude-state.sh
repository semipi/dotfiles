#!/bin/sh
# Records the state of the Claude session in this X window for claude-sessions.sh.
# Called from Claude Code hooks with working, waiting, idle or clear; reads the hook JSON on stdin.
# Sends a desktop notification and marks the window urgent when the session needs you.

[ -n "$WINDOWID" ] || exit 0
directory="${XDG_RUNTIME_DIR:-/tmp}/claude-state"
file="$directory/$WINDOWID"

if [ "$1" = clear ]; then
    rm -f "$file"
    exit 0
fi

previous=$(cat "$file" 2>/dev/null)
mkdir -p "$directory"
printf '%s\n' "$1" > "$file"

case "$1:$previous" in
    waiting:waiting) exit 0 ;;
    waiting:*) message="Claude is waiting for you"; category=claude.waiting ;;
    idle:working) message="Claude is done"; category=claude.done ;;
    *) exit 0 ;;
esac

project=$(jq -r '.cwd // empty' 2>/dev/null)
# One notification per window, replaced by the next; clicking it jumps to the window.
{
    action=$(notify-send --app-name=Claude --category="$category" \
        --hint=string:x-dunst-stack-tag:"claude-$WINDOWID" \
        --action=default=Open "${project##*/}" "$message")
    [ "$action" = default ] && i3-msg "[id=$WINDOWID] focus"
} >/dev/null 2>&1 &
# i3 reacts only when the hint turns on, and a hint set while the window had focus stays set.
# The pause lets i3 see the hint off; i3 reads the current value, so a quick off/on looks unchanged.
{
    xdotool set_window --urgency 0 "$WINDOWID"
    sleep 0.3
    xdotool set_window --urgency 1 "$WINDOWID"
} >/dev/null 2>&1 &
