# Synthetic fixture of a normal shell profile: never execute.
case $- in *i*) ;; *) return;; esac
export PATH="$HOME/.local/bin:$PATH"
if [ -x /usr/bin/dircolors ]; then
    test -r ~/.dircolors && eval "$(dircolors -b ~/.dircolors)" || eval "$(dircolors -b)"
fi
alias ll='ls -alF'
alias overwrite='git push --force'
eval "$(direnv hook bash)"
