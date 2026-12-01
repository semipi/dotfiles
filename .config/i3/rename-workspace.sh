#!/bin/sh
# Prompts for a name for the focused workspace and renames it to "<number> <name>".
# Empty input resets the name to the plain number; cancelling the prompt changes nothing.

number=$(i3-msg -t get_workspaces | python3 -c '
import json, sys
print(next(w["num"] for w in json.load(sys.stdin) if w["focused"]))
') || exit 1

[ "$number" -ge 0 ] || exit 1

name=$(rofi -dmenu -p "Workspace $number" < /dev/null) || exit 0
name=$(printf '%s' "$name" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/[\\"]/\\&/g')

if [ -z "$name" ]; then
    i3-msg "rename workspace to \"$number\""
else
    i3-msg "rename workspace to \"$number $name\""
fi
