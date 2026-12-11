#!/usr/bin/env bash
#
# remote-functions.sh
#
# Implementation of `hanif remote`. See lib/commands/remote.sh for the
# dispatcher and help screen.

# Same rule `hanif pr` applies to remote names.
_HANIF_REMOTE_NAME_RE='^[A-Za-z0-9._/-]+$'

# GitHub Enterprise Cloud (<name>.ghe.com) authenticates over SSH as the
# subdomain, not "git": git@myorg.ghe.com is refused with "Permission denied
# (publickey)" even when the key is registered. Rewrite the user in both SSH
# URL forms; print the URL unchanged when it needs no fixing.
_hanif_remote_fix_ghe_url() {
  local url="$1" user host rest
  if [[ "$url" =~ ^git@([A-Za-z0-9.-]+\.ghe\.com):(.*)$ ]]; then
    host="${BASH_REMATCH[1]}"; rest="${BASH_REMATCH[2]}"
    user=$(hanif_ssh_user_for_host "$host")
    printf '%s@%s:%s\n' "$user" "$host" "$rest"
  elif [[ "$url" =~ ^ssh://git@([A-Za-z0-9.-]+\.ghe\.com)([:/].*)$ ]]; then
    host="${BASH_REMATCH[1]}"; rest="${BASH_REMATCH[2]}"
    user=$(hanif_ssh_user_for_host "$host")
    printf 'ssh://%s@%s%s\n' "$user" "$host" "$rest"
  else
    printf '%s\n' "$url"
  fi
}

hanif_remote_list() {
  local -a names=()
  local name
  while IFS= read -r name; do
    [[ -n "$name" ]] && names+=("$name")
  done < <(git remote 2>/dev/null || true)

  if [[ ${#names[@]} -eq 0 ]]; then
    info "No remotes configured."
    hint "  Add one with: hanif remote set <url>"
    return 0
  fi

  local fetch push
  for name in "${names[@]}"; do
    fetch=$(git remote get-url "$name" 2>/dev/null || true)
    push=$(git remote get-url --push "$name" 2>/dev/null || true)
    kv "$name" "$fetch"
    if [[ -n "$push" && "$push" != "$fetch" ]]; then
      kv "$name (push)" "$push"
    fi
  done
}

hanif_remote_set() {
  local name="origin" url=""
  case $# in
    1) url="$1" ;;
    2) name="$1"; url="$2" ;;
    *)
      error "Usage: hanif remote set [<name>] <url>"
      hint "  hanif remote set git@github.com:myorg/myrepo.git"
      hint "  hanif remote set upstream https://github.com/myorg/myrepo.git"
      return 1
      ;;
  esac

  if [[ "$name" == -* || ! "$name" =~ $_HANIF_REMOTE_NAME_RE ]]; then
    error "Invalid remote name: $name"
    return 1
  fi
  if [[ -z "$url" || "$url" =~ [[:space:]] || "$url" == -* ]]; then
    error "Invalid remote URL: '$url'"
    return 1
  fi

  local fixed
  fixed=$(_hanif_remote_fix_ghe_url "$url")
  if [[ "$fixed" != "$url" ]]; then
    warning "GitHub Enterprise Cloud expects the subdomain as the SSH user, not git."
    hint "  Using:  $fixed"
    hint "  (instead of $url)"
    url="$fixed"
  fi

  local old
  if old=$(git remote get-url "$name" 2>/dev/null); then
    if [[ "$old" == "$url" ]]; then
      info "$name already points at $url"
      return 0
    fi
    git remote set-url "$name" "$url" || { error "git remote set-url failed"; return 1; }
    success "Changed $name"
    kv "old" "$old"
    kv "new" "$url"
    hint "  Undo with: hanif remote set $name $old"
  else
    git remote add "$name" "$url" || { error "git remote add failed"; return 1; }
    success "Added $name → $url"
  fi
  hint "  Check access with: git fetch $name"
}

hanif_remote() {
  is_git_repo || { error "Not inside a git repository"; return 1; }

  local sub="${1:-list}"
  [[ $# -gt 0 ]] && shift

  case "$sub" in
    list|ls|-v)  hanif_remote_list ;;
    set|add)     hanif_remote_set "$@" ;;
    *)
      error "Unknown subcommand: $sub"
      hint "  Usage: hanif remote [list] | hanif remote set [<name>] <url>"
      return 1
      ;;
  esac
}
