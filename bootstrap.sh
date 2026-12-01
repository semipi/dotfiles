#!/bin/bash
set -euo pipefail

# When booting from the USB stick fails, hit <tab> at the installation type prompt and set "vga=normal".

dotfiles="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

sudo pacman -Syu --needed --noconfirm \
    git cmake gcc make python python-numpy python-scipy python-matplotlib python-yaml python-cvxopt \
    boost openmp fftw eigen \
    xorg-server xorg-xinit xorg-xrdb xterm i3-wm i3lock xss-lock dex rofi polybar \
    network-manager-applet libpulse libnotify dunst jq xdotool ttf-jetbrains-mono-nerd adwaita-fonts \
    neovim ripgrep nushell glab fzf bash-completion ranger glances

cd ~
for pair in Desktop:desktop Documents:documents Downloads:downloads Pictures:pictures Videos:videos; do
    from="${pair%%:*}"
    to="${pair##*:}"
    [ -d "$from" ] && [ ! -e "$to" ] && mv "$from" "$to"
done

cd "$dotfiles"
git ls-files | grep -v '^bootstrap\.sh$' | while read -r file; do
    mkdir -p "$HOME/$(dirname "$file")"
    ln -sfn "$dotfiles/$file" "$HOME/$file"
done
