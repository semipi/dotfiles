#!/bin/sh
# Prints the number of Claude sessions per state as a polybar label; prints an empty line when none run.

directory="${XDG_RUNTIME_DIR:-/tmp}/claude-state"
working=0
waiting=0
idle=0

for file in "$directory"/*; do
    [ -f "$file" ] || continue
    if ! xdotool getwindowname "$(basename "$file")" >/dev/null 2>&1; then
        rm -f "$file"
        continue
    fi
    case "$(cat "$file")" in
        working) working=$((working + 1)) ;;
        waiting) waiting=$((waiting + 1)) ;;
        idle) idle=$((idle + 1)) ;;
    esac
done

label=""
[ "$working" -gt 0 ] && label="$label  %{F#a2d1ec}%{T2}▶%{T-} $working%{F-}"
[ "$waiting" -gt 0 ] && label="$label  %{F#bf616a}%{T2}⏸%{T-} $waiting%{F-}"
[ "$idle" -gt 0 ] && label="$label  %{F#707880}%{T2}●%{T-} $idle%{F-}"

echo "${label#  }"
