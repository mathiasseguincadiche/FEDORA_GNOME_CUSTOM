# shellcheck shell=bash
# Small, memorable aliases. No destructive command is hidden behind an alias.
alias ll='ls -lah --group-directories-first --color=auto'
alias la='ls -A --color=auto'
alias ..='cd ..'
alias ...='cd ../..'

alias g='git'
alias gs='git status --short --branch'
alias ga='git add'
alias gc='git commit'
alias gp='git push'
alias gpl='git pull --ff-only'
alias gl='git log --oneline --decorate --graph -20'

# Docker, Kubernetes and Terraform live in the Rocky Linux DevOps VM, not on
# the host: their aliases exist only where the tool is installed. Compose is
# "dco" so that the dc calculator keeps its name.
if command -v docker >/dev/null 2>&1; then
  alias dco='docker compose'
  alias dps='docker ps'
fi

if command -v kubectl >/dev/null 2>&1; then
  alias k='kubectl'
  alias kgp='kubectl get pods'
  alias kgs='kubectl get services'
  alias kgn='kubectl get nodes'
  alias kd='kubectl describe'
  alias kl='kubectl logs'
fi

if command -v terraform >/dev/null 2>&1; then
  alias tf='terraform'
  alias tfi='terraform init'
  alias tfp='terraform plan'
  alias tff='terraform fmt'
  alias tfv='terraform validate'
fi
