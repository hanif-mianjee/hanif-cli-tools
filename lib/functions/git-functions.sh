# Git Helper Functions for zsh
# Source this file in your ~/.zshrc

# gitup - Update main/master branch
# Usage: gitup
gitup() {
  is_git_repo || { error "Not a git repository"; return 1; }

  local target
  if git show-ref --verify --quiet refs/heads/main; then
    target="main"
  else
    target="master"
  fi

  step "Switching to $target"
  git checkout "$target" || return 1

  step "Fetching all remotes & pulling"
  git fetch --all && git pull
  success "$target is up to date"
}

# gitupall - Update all local branches with remote changes
# Usage: gitupall
# - Stashes local changes before updating
# - Fetches once and merges locally (avoids multiple password prompts)
# - Restores stash after completion
gitupall() {
  is_git_repo || { error "Not a git repository"; return 1; }

  local stash_created=false

  if [[ -n "$(git status --porcelain)" ]]; then
    step "Stashing local changes"
    git stash push -m "Auto stash before updating branches" && stash_created=true
  fi

  step "Fetching all remote updates"
  git fetch --all || { error "Failed to fetch"; return 1; }

  local current_branch=$(git rev-parse --abbrev-ref HEAD)

  info "Updating all local branches…"
  for branch in $(git branch --format='%(refname:short)'); do
    hint "──────────────────────────────"
    step "Updating" "$branch"

    git checkout "$branch" 2>/dev/null || { warning "Could not checkout $branch"; continue; }

    local upstream=$(git rev-parse --abbrev-ref "$branch@{upstream}" 2>/dev/null)
    if [[ -n "$upstream" ]]; then
      git merge --ff-only "$upstream" || warning "Could not fast-forward $branch"
    else
      info "No upstream configured for $branch"
    fi
  done

  step "Switching back to" "$current_branch"
  git checkout "$current_branch" 2>/dev/null

  success "All branches updated"

  if [[ "$stash_created" == "true" ]]; then
    step "Restoring stashed changes"
    git stash pop || warning "Stash pop failed — run 'git stash pop' manually"
  fi
}

# _gitclean_own_commits <branch>
# Prints how many commits would be lost with the branch: those in no other
# branch or tag. Prints 0 when main already has the same changes through a
# squash or rebase merge, where the commits themselves are never in main.
_gitclean_own_commits() {
  local branch="$1"
  local count base merge_base squashed picked

  # If git cannot tell, report one commit so that the caller asks.
  count=$(git rev-list --count "refs/heads/$branch" --not \
    --exclude="$branch" --branches --remotes --tags 2>/dev/null) || count=1

  if [[ "$count" != "0" ]]; then
    for base in $(git for-each-ref --format='%(refname)' \
      refs/heads/main refs/heads/master 'refs/remotes/*/main' 'refs/remotes/*/master'); do
      merge_base=$(git merge-base "$base" "refs/heads/$branch" 2>/dev/null) || continue

      # Rebase merge: main has every commit again, under a new hash.
      picked=$(git cherry "$base" "refs/heads/$branch" 2>/dev/null) || continue
      if [[ -n "$picked" ]] && ! grep -q '^+' <<< "$picked"; then
        count=0
        break
      fi

      # Squash merge: turn the branch into one commit and look for that in main.
      squashed=$(git commit-tree "refs/heads/$branch^{tree}" -p "$merge_base" -m squashed 2>/dev/null) || continue
      if [[ "$(git cherry "$base" "$squashed" 2>/dev/null)" == "- $squashed" ]]; then
        count=0
        break
      fi
    done
  fi

  printf '%s\n' "$count"
}

# _gitclean_confirm_loss <branch> <count>
# Shows the commits that exist nowhere else and asks. No answer means no.
_gitclean_confirm_loss() {
  local branch="$1" count="$2"
  local noun="commits that are"
  [[ "$count" == "1" ]] && noun="commit that is"

  warning "$branch is gone from the remote, but has $count $noun in no other branch:"
  git --no-pager log --format='     %h %s' --max-count=5 "refs/heads/$branch" --not \
    --exclude="$branch" --branches --remotes --tags 2>/dev/null
  if (( count > 5 )); then
    hint "     … and $((count - 5)) more"
  fi
  confirm "Delete '$branch' anyway?"
}

# gitclean - Delete local branches that were removed from remote
# Usage: gitclean
# - Protects main, master, and current branch
# - Only deletes a branch when the remote branch it follows was deleted
# - Asks first when the branch has commits that are in no other branch
gitclean() {
  is_git_repo || { error "Not a git repository"; return 1; }

  local current_branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
  [[ "$current_branch" == "HEAD" ]] && { warning "Detached HEAD state"; current_branch=""; }

  # Build the protected branch list, excluding empty entries (defensive against
  # the detached HEAD case above where current_branch is "").
  local protected_branches=("main" "master")
  [[ -n "$current_branch" ]] && protected_branches+=("$current_branch")

  # One remote that cannot be reached must not stop the cleanup of the others.
  # It is safe to go on: without a fetch, no more branches can count as gone.
  local remote fetched=false failed=false
  for remote in $(git remote); do
    step "Fetching updates from" "$remote"
    if git fetch --prune "$remote"; then
      fetched=true
    else
      failed=true
      warning "Could not reach $remote — its branches stay as they were"
    fi
  done
  if [[ "$failed" == true && "$fetched" == false ]]; then
    error "Failed to fetch"
    return 1
  fi

  info "Checking for local branches that were deleted from remote…"

  # Collect outcomes so we can render a summary table at the end.
  local -a summary_rows=()
  local deleted_count=0 kept_count=0 protected_count=0

  # Read the list before the loop: inside it, stdin belongs to the questions.
  # git itself says which upstream a branch follows and whether it is gone. The
  # branch's own name says nothing: it can follow a branch with another name.
  # The separator is a control character, which a branch name cannot contain.
  local sep=$'\x1f'
  local -a branch_rows=()
  local row
  while IFS= read -r row; do
    branch_rows+=("$row")
  done < <(git for-each-ref \
    --format='%(refname:short)%1f%(upstream)%1f%(upstream:track)' refs/heads/)

  if [[ ${#branch_rows[@]} -eq 0 ]]; then
    info "No branches yet — nothing to clean"
    return 0
  fi

  local branch upstream track own hash
  for row in "${branch_rows[@]}"; do
    IFS="$sep" read -r branch upstream track <<< "$row"

    # Skip protected branches
    if [[ " ${protected_branches[*]} " == *" ${branch} "* ]]; then
      hint "  ⛔  Skipping protected branch: $branch"
      summary_rows+=("$(printf '%s\t%s\t%s' "$branch" "protected" "kept (protected)")")
      protected_count=$((protected_count + 1))
      continue
    fi

    # No upstream, or one that is a local branch: it was never on a remote.
    if [[ "$upstream" != refs/remotes/* ]]; then
      hint "  •  Keeping local-only branch: $branch"
      summary_rows+=("$(printf '%s\t%s\t%s' "$branch" "local-only" "kept (no upstream)")")
      kept_count=$((kept_count + 1))
      continue
    fi

    if [[ "$track" != "[gone]" ]]; then
      hint "  ✓  Keeping active branch: $branch"
      summary_rows+=("$(printf '%s\t%s\t%s' "$branch" "active" "kept")")
      kept_count=$((kept_count + 1))
      continue
    fi

    own=$(_gitclean_own_commits "$branch")
    hash=$(git rev-parse --short "refs/heads/$branch")
    if [[ "$own" != "0" ]] && ! _gitclean_confirm_loss "$branch" "$own"; then
      hint "  •  Keeping $branch"
      summary_rows+=("$(printf '%s\t%s\t%s' "$branch" "gone" "kept (own commits)")")
      kept_count=$((kept_count + 1))
      continue
    fi

    warning "Deleting branch (gone from remote): $branch"
    if git branch -D "$branch"; then
      [[ "$own" != "0" ]] && hint "     To get it back: git branch $branch $hash"
      summary_rows+=("$(printf '%s\t%s\t%s' "$branch" "gone" "deleted")")
      deleted_count=$((deleted_count + 1))
    else
      summary_rows+=("$(printf '%s\t%s\t%s' "$branch" "gone" "kept (could not delete)")")
      kept_count=$((kept_count + 1))
    fi
  done

  # Render summary table.
  if [[ ${#summary_rows[@]} -gt 0 ]]; then
    echo ""
    print_banner "Branch Cleanup Summary"
    echo ""
    printf '%s\n' "${summary_rows[@]}" | render_table "BRANCH|UPSTREAM|RESULT"
    echo ""
    success "Done — $deleted_count deleted, $kept_count kept, $protected_count protected"
  fi
}

# newfeature - Create a new branch with smart naming
# Usage: newfeature [--prefix <p> | --no-prefix] <description>
#        newfeature "TICKET-123: description"
#
# The branch prefix defaults to "feature" and is resolved in this order:
#   1. --prefix <p> / -p <p> / --no-prefix   (this invocation only)
#   2. $HANIF_NF_PREFIX                      (persist with: hanif env set)
#   3. "feature"
#
# Examples:
#   newfeature "add user authentication"
#     → creates: feature/add_user_authentication
#
#   newfeature "OM-755: fix login bug"
#     → creates: feature/OM-755_fix_login_bug
#
#   newfeature --prefix hotfix "OM-755: fix login bug"
#     → creates: hotfix/OM-755_fix_login_bug
#
#   newfeature --no-prefix "spike idea"
#     → creates: spike_idea
newfeature() {
  is_git_repo || { error "Not a git repository"; return 1; }

  # ---- Leading flags -----------------------------------------------------
  # Parsed here rather than only in the command handler so the exported
  # ``newfeature`` shell function behaves identically to ``hanif nf``. Parsing
  # stops at the first non-flag word, so the description itself may still
  # contain anything — including a literal "--prefix" — beyond that point.
  local prefix="${HANIF_NF_PREFIX-feature}"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --prefix|-p)
        if [[ $# -lt 2 ]]; then
          error "Missing value for $1"
          hint "  newfeature --prefix hotfix 'OM-755: fix login bug'"
          return 1
        fi
        prefix="$2"
        shift 2
        ;;
      --no-prefix)
        prefix=""
        shift
        ;;
      --)
        shift
        break
        ;;
      *)
        break
        ;;
    esac
  done

  if [[ -z "${1:-}" ]]; then
    error "Usage: newfeature [--prefix <p>|--no-prefix] <description>"
    hint "  newfeature add login form"
    hint "  newfeature 'TICKET-123: add login form'"
    return 1
  fi

  # Join the remaining words so quoting stays optional.
  local input="$*"

  # Normalise the prefix: drop a trailing slash (exactly one is added below)
  # and reject anything git would not accept inside a ref path.
  prefix="${prefix%/}"
  if [[ -n "$prefix" && ! "$prefix" =~ ^[A-Za-z0-9._/-]+$ ]]; then
    error "Invalid branch prefix: $prefix"
    hint "  Use letters, numbers and . _ / - only (e.g. --prefix hotfix)"
    return 1
  fi

  # Step 1: Extract optional ticket number from start of input.
  # Matches patterns like: OM-755, JIRA-123, ABC-42
  # Example: "OM-755: fix bug" → ticket="OM-755"
  local ticket
  ticket=$(printf '%s' "$input" | grep -oE '^[A-Za-z]+-[0-9]+' || true)

  # Step 2: Get description (remove the ticket if one was found). Parameter
  # expansion rather than sed, so no part of the input is ever interpreted as
  # a regular expression.
  local description="${input#"$ticket"}"

  # Step 3: Slugify. sanitize_branch_name (lib/utils/common.sh) is the shared
  # implementation: it turns disallowed characters into word separators,
  # collapses runs, trims and lowercases.
  local clean
  clean=$(sanitize_branch_name "$description")

  # Step 4: Build the name. The ticket keeps its original case so the branch
  # still matches the ID in Jira / Azure Boards.
  local branch_name="$clean"
  if [[ -n "$ticket" ]]; then
    if [[ -n "$clean" ]]; then
      branch_name="${ticket}_${clean}"
    else
      branch_name="$ticket"
    fi
  fi

  # A description made only of punctuation sanitizes away to nothing; without
  # this we would hand git a bare "feature/" and surface a cryptic git error.
  if [[ -z "$branch_name" ]]; then
    error "Description contains no usable characters: $input"
    hint "  Include at least one letter or number, e.g. 'OM-755: fix login bug'"
    return 1
  fi

  [[ -n "$prefix" ]] && branch_name="${prefix}/${branch_name}"

  # Step 5: Enforce max length (60 chars) to keep branch names reasonable,
  # trimming back to the last word boundary instead of cutting mid-word.
  if [[ ${#branch_name} -gt 60 ]]; then
    branch_name="${branch_name:0:60}"
    local trimmed="${branch_name%_*}"
    # Only trim back if a boundary exists after the prefix, so we can never
    # reduce the name to just the prefix.
    if [[ "$trimmed" != "$branch_name" && -n "${trimmed##*/}" ]]; then
      branch_name="$trimmed"
    fi
  fi

  # Drop a separator left dangling by truncation.
  branch_name="${branch_name%[-_]}"

  step "Creating branch" "$branch_name"
  git checkout -b "$branch_name"
}

# gitrebase - Rebase current branch onto updated base branch
# Usage: gitrebase main
# - Updates the base branch first
# - Stashes local changes before rebase
# - Restores stash after successful rebase
gitrebase() {
  is_git_repo || { error "Not a git repository"; return 1; }

  if [[ -z "${1:-}" ]]; then
    error "Usage: gitrebase <base-branch>"
    hint "  Example: gitrebase main"
    return 1
  fi

  local base_branch="$1"
  local current_branch=$(git rev-parse --abbrev-ref HEAD)
  
  # Validations
  [[ "$current_branch" == "HEAD" ]] && { error "Cannot rebase from detached HEAD"; return 1; }
  [[ "$current_branch" == "$base_branch" ]] && { error "Cannot rebase a branch onto itself"; return 1; }
  git show-ref --verify --quiet "refs/heads/$base_branch" || { error "Base branch '$base_branch' does not exist"; return 1; }

  # Stash if needed
  local stash_created=false
  if [[ -n "$(git status --porcelain)" ]]; then
    step "Stashing local changes"
    git stash push -m "Auto stash before rebase with $base_branch" && stash_created=true || { error "Failed to stash"; return 1; }
  fi

  # Update base branch
  step "Updating base branch" "'$base_branch'"
  git checkout "$base_branch" || { [[ "$stash_created" == "true" ]] && git stash pop; return 1; }
  
  if ! git fetch --all; then
    error "Failed to fetch updates"
    git checkout "$current_branch" 2>/dev/null
    [[ "$stash_created" == "true" ]] && git stash pop
    return 1
  fi
  
  git pull --ff-only || warning "Could not fast-forward $base_branch"
  
  # Return to current branch
  step "Switching back to" "'$current_branch'"
  git checkout "$current_branch" || { [[ "$stash_created" == "true" ]] && git stash pop; return 1; }

  # Rebase
  step "Rebasing" "'$current_branch' onto '$base_branch'"
  if git rebase "$base_branch"; then
    success "Rebase completed successfully"
  else
    warning "Rebase conflicts — resolve and run: git rebase --continue"
    info "Or abort with: git rebase --abort"
    [[ "$stash_created" == "true" ]] && info "Run 'git stash pop' after resolving rebase"
    return 1
  fi

  # Restore stash
  if [[ "$stash_created" == "true" ]]; then
    step "Restoring stashed changes"
    git stash pop || warning "Stash pop failed — run 'git stash pop' manually"
  fi

  success "Done — '$current_branch' rebased onto '$base_branch'"
}

# gitamend - Amend the last commit with staged changes
# Usage: gitamend          (keeps existing message, stages all changes)
#        gitamend "msg"    (updates commit message)
# - Stages all changes, amends last commit with current date
# - Useful for small fixes/typos you want folded into the last commit
gitamend() {
  is_git_repo || { error "Not a git repository"; return 1; }

  # Stage all changes
  git add -A

  local has_changes=true
  if [[ -z "$(git diff --cached --name-only)" ]]; then
    has_changes=false
  fi

  if [[ -n "${1:-}" ]]; then
    # Message provided: amend even without changes (to update message)
    git commit --amend --date=now --no-verify -m "$*"
  elif [[ "$has_changes" = true ]]; then
    git commit --amend --date=now --no-edit --no-verify
  else
    warning "No changes to amend and no message provided"
    return 1
  fi

  success "Amended last commit"
}

# gitignore - Add a path to .gitignore and remove it from git tracking
# Usage: gitignore <path>
# - Creates .gitignore if it doesn't exist
# - Appends path to .gitignore (avoids duplicates)
# - Removes path from git index (keeps file on disk)
gitignore_add() {
  is_git_repo || { error "Not a git repository"; return 1; }

  if [[ -z "${1:-}" ]]; then
    error "Usage: hanif gi <path>"
    hint "  Example: hanif gi .env"
    hint "  Example: hanif gi node_modules/"
    return 1
  fi

  local path="$1"

  # Create .gitignore if it doesn't exist
  if [[ ! -f .gitignore ]]; then
    info "Creating .gitignore file…"
    touch .gitignore
    success "Created .gitignore"
  fi

  # Check if path is already in .gitignore
  if grep -qxF "$path" .gitignore 2>/dev/null; then
    warning "'$path' is already in .gitignore"
  else
    # Append path to .gitignore
    echo "$path" >> .gitignore
    success "Added '$path' to .gitignore"
  fi

  # Remove from git index (keep file on disk)
  if git ls-files --error-unmatch "$path" >/dev/null 2>&1; then
    info "Removing '$path' from git index…"
    git rm -r --cached "$path" >/dev/null 2>&1
    success "Removed '$path' from git tracking (file kept on disk)"
  else
    info "'$path' is not currently tracked by git"
  fi

  echo ""
  info "Next steps:"
  hint "  1. Review changes: git status"
  hint "  2. Commit:         git commit -m \"Add $path to .gitignore\""
}