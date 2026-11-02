#!/bin/zsh
zdotdir="${ZDOTDIR:-$HOME}"
prezto_dir="$zdotdir/.zprezto"
dotfiles_dir="${0:A:h}"

git clone --recursive https://github.com/sorin-ionescu/prezto.git "$prezto_dir"
setopt EXTENDED_GLOB
for rcfile in "$prezto_dir"/runcoms/^README.md(.N); do
  [[ "${rcfile:t}" == zshenv ]] && continue
  ln -s "$rcfile" "$zdotdir/.${rcfile:t}"
done

zshenv="$zdotdir/.zshenv"
prezto_zshenv="$prezto_dir/runcoms/zshenv"
if [[ ! -e "$zshenv" && ! -L "$zshenv" ]]; then
  ln -s "$dotfiles_dir/zshenv" "$zshenv"
elif [[ -L "$zshenv" && "$zshenv" -ef "$prezto_zshenv" ]]; then
  rm "$zshenv"
  ln -s "$dotfiles_dir/zshenv" "$zshenv"
fi

rm -f "$zdotdir/.zshrc"
ln -s "$dotfiles_dir/zshrc" "$zdotdir/.zshrc"
rm -f "$zdotdir/.zpreztorc"
ln -s "$dotfiles_dir/zpreztorc" "$zdotdir/.zpreztorc"
