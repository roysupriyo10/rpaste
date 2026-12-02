# rpaste shell module for bash and zsh. Load it from .bashrc or .zshrc with:
#   [ -r ~/.config/rpaste/shell.sh ] && . ~/.config/rpaste/shell.sh

# Interactive SSH gets the clipboard tunnel; everything else passes through.
if [ -x "$HOME/.local/bin/ssh" ]; then
  ssh() { "$HOME/.local/bin/ssh" "$@"; }
fi

# Shell functions of other modules, present only where those are set up.
[ ! -r "$HOME/.config/rpaste/kitty.sh" ] || . "$HOME/.config/rpaste/kitty.sh"
