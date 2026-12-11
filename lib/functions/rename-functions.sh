#!/usr/bin/env bash
#
# rename-functions.sh
#
# Implementation of `hanif rename`. See lib/commands/rename.sh for the
# dispatcher and help screen.
#
# Renames a local branch and, optionally, the branch it tracks on the remote.
# A remote branch cannot be renamed in place over the git protocol, so the
# remote "rename" is: push the new name (setting it as upstream), then delete
# the old name. Each step is reported, and if one fails the local rename is
# kept and the exact commands to finish by hand are printed.

# Print "<remote>\t<branch>" for the remote branch <local> tracks, or nothing
# if it tracks none. Falls back to origin/<local> when no upstream is
# configured but a branch of the same name exists there (common for branches
# pushed without -u). Only reports branches git has a remote-tracking ref for.
_hanif_rename_remote_branch_for() {
  local local_branch="$1"
  local remote merge remote_branch

  remote=$(git config --get "branch.${local_branch}.remote" 2>/dev/null || true)
  merge=$(git config --get "branch.${local_branch}.merge" 2>/dev/null || true)
  remote_branch="${merge#refs/heads/}"

  # "." means the upstream is another local branch — nothing to rename remotely.
  if [[ -z "$remote" || "$remote" == "." || -z "$remote_branch" ]]; then
    remote="origin"
    remote_branch="$local_branch"
  fi

  if git show-ref --verify --quiet "refs/remotes/${remote}/${remote_branch}"; then
    printf '%s\t%s\n' "$remote" "$remote_branch"
  fi
}

# Print the commands that finish a remote rename by hand.
_hanif_rename_manual_hint() {
  local remote="$1" new="$2" old_remote="$3"
  hint "  To rename it on ${remote} yourself:"
  hint "    git push --set-upstream ${remote} ${new}"
  hint "    git push ${remote} --delete ${old_remote}"
}

hanif_rename_branch() {
  local mode="ask"   # ask | remote | local
  local -a positional=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --remote|-r)           mode="remote"; shift ;;
      --local|-l|--no-remote) mode="local";  shift ;;
      --)                    shift; positional+=("$@"); break ;;
      -*)
        error "Unknown option: $1"
        hint "  Usage: hanif rename [branch] [<old>] <new> [--remote | --local]"
        return 1
        ;;
      *) positional+=("$1"); shift ;;
    esac
  done

  # Accept the spoken form `hanif rename branch <new>`. Only drop the word
  # when something follows it, so `hanif rename branch` still means
  # "rename the current branch to 'branch'".
  if [[ ${#positional[@]} -ge 2 && "${positional[0]}" == "branch" ]]; then
    positional=("${positional[@]:1}")
  fi

  local old="" new=""
  case ${#positional[@]} in
    1) new="${positional[0]}" ;;
    2) old="${positional[0]}"; new="${positional[1]}" ;;
    *)
      error "Usage: hanif rename [branch] [<old>] <new> [--remote | --local]"
      hint "  hanif rename feature/new-name          (renames the current branch)"
      hint "  hanif rename old-name new-name"
      return 1
      ;;
  esac

  is_git_repo || { error "Not inside a git repository"; return 1; }

  if [[ -z "$old" ]]; then
    old=$(get_current_branch || true)
    if [[ -z "$old" || "$old" == "HEAD" ]]; then
      error "Detached HEAD — switch to a branch first, or name it: hanif rename <old> <new>"
      return 1
    fi
  fi

  if ! branch_exists "$old"; then
    error "No local branch named: $old"
    return 1
  fi
  if [[ "$new" == "$old" ]]; then
    error "The branch is already called $old"
    return 1
  fi
  if [[ "$new" == -* ]] || ! git check-ref-format --branch "$new" >/dev/null 2>&1; then
    error "Invalid branch name: $new"
    hint "  See: git help check-ref-format"
    return 1
  fi
  if branch_exists "$new"; then
    error "A local branch named $new already exists"
    return 1
  fi

  # Capture the upstream BEFORE renaming — afterwards the config section has
  # moved to the new name and origin/<old> no longer matches the local name.
  local tracked remote="" old_remote=""
  tracked=$(_hanif_rename_remote_branch_for "$old")
  if [[ -n "$tracked" ]]; then
    remote="${tracked%%$'\t'*}"
    old_remote="${tracked#*$'\t'}"
  fi

  if ! git branch -m "$old" "$new"; then
    error "git branch -m failed"
    return 1
  fi
  success "Renamed local branch: $old → $new"

  if [[ -z "$remote" ]]; then
    hint "  No remote branch tracks it — nothing to rename remotely."
    return 0
  fi

  case "$mode" in
    local)
      info "Left ${remote}/${old_remote} unchanged (--local)."
      _hanif_rename_manual_hint "$remote" "$new" "$old_remote"
      return 0
      ;;
    ask)
      echo ""
      warning "The branch is also on ${remote} as ${old_remote}."
      hint "  Renaming it there pushes ${new} and deletes ${old_remote}."
      hint "  Open pull requests from ${old_remote} are usually closed when it is deleted."
      if ! confirm "Also rename it on ${remote}?"; then
        info "Left ${remote}/${old_remote} unchanged."
        _hanif_rename_manual_hint "$remote" "$new" "$old_remote"
        return 0
      fi
      ;;
  esac

  step "Pushing" "${remote}/${new}"
  if ! git push --set-upstream "$remote" "refs/heads/${new}:refs/heads/${new}"; then
    error "Push failed — the local branch is renamed, the remote is unchanged."
    _hanif_rename_manual_hint "$remote" "$new" "$old_remote"
    return 1
  fi

  if [[ "$old_remote" != "$new" ]]; then
    step "Deleting" "${remote}/${old_remote}"
    if ! git push "$remote" --delete "$old_remote"; then
      error "Could not delete ${remote}/${old_remote} — ${new} was pushed."
      hint "  Delete it yourself with: git push ${remote} --delete ${old_remote}"
      return 1
    fi
  fi

  success "Renamed on ${remote}: ${old_remote} → ${new} (upstream set)"
}
