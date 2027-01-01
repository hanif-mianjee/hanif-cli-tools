#!/usr/bin/env bash
#
# Tests for `hanif clean` — delete local branches whose remote branch was
# deleted, and nothing else. Throwaway bare repositories stand in for remotes.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
HANIF="$PROJECT_ROOT/bin/hanif"

# shellcheck source=test-framework.sh
source "$SCRIPT_DIR/test-framework.sh"

TEST_HOME=""
TEST_REPO=""
TEST_REMOTE=""

setup() {
  TEST_HOME=$(mktemp -d)
  TEST_REPO=$(mktemp -d)
  TEST_REMOTE=$(mktemp -d)
  export HOME="$TEST_HOME"
  export HANIF_SKIP_UPDATE_CHECK=1
  git init -q --bare "$TEST_REMOTE"
  (
    cd "$TEST_REPO"
    git init -q
    git symbolic-ref HEAD refs/heads/main
    git config user.email "t@t"
    git config user.name "t"
    echo a > f && git add f && git commit -qm init
    git remote add origin "$TEST_REMOTE"
    git push -q -u origin main
  )
}

teardown() {
  local d
  for d in "$TEST_HOME" "$TEST_REPO" "$TEST_REMOTE"; do
    if [[ -n "$d" && -d "$d" ]] && [[ "$d" == /tmp/* || "$d" == /var/folders/* ]]; then
      rm -rf "$d"
    fi
  done
  unset HANIF_SKIP_UPDATE_CHECK
}

_git() { git -C "$TEST_REPO" "$@"; }

# Run hanif clean in the test repo, feeding $1 to stdin.
_clean() { (cd "$TEST_REPO" && printf '%s' "$1" | "$HANIF" clean 2>&1); }

# _commit <file> — a commit on the current branch.
_commit() {
  echo "$1" > "$TEST_REPO/$1"
  _git add "$1"
  _git commit -qm "add $1"
}

# _push_branch <name> [remote] — create a branch with one commit and push it.
_push_branch() {
  _git checkout -q -b "$1" main
  _commit "${1//\//_}.txt"
  _git push -q -u "${2:-origin}" "$1"
  _git checkout -q main
}

# _delete_on_remote <name> — what the host does after a merge; the clone does
# not know yet.
_delete_on_remote() { git -C "$TEST_REMOTE" update-ref -d "refs/heads/$1"; }

_assert_exists() {
  ((TESTS_RUN++)) || true
  if _git show-ref --verify --quiet "refs/heads/$2"; then
    ((TESTS_PASSED++)) || true; echo -e "\033[0;32m✓\033[0m $1"
  else
    ((TESTS_FAILED++)) || true; echo -e "\033[0;31m✗\033[0m $1 (branch $2 was deleted)"
  fi
}
_assert_gone() {
  ((TESTS_RUN++)) || true
  if _git show-ref --verify --quiet "refs/heads/$2"; then
    ((TESTS_FAILED++)) || true; echo -e "\033[0;31m✗\033[0m $1 (branch $2 is still there)"
  else
    ((TESTS_PASSED++)) || true; echo -e "\033[0;32m✓\033[0m $1"
  fi
}

# ---------------------------------------------------------------------------
# What must never be deleted
# ---------------------------------------------------------------------------

# Regression: the branch tracks origin/main, so it has an upstream, but there
# is no origin/my_work. That counted as "gone from remote".
test_keeps_unpushed_branch_that_tracks_main() {
  _git checkout -q -b my_work origin/main
  _commit only_here.txt
  _git checkout -q main
  local out
  out=$(_clean "y")
  _assert_exists "Unpushed branch that tracks origin/main is kept" my_work
  assert_contains "It is reported as active" "$out" "Keeping active branch: my_work"
}

test_keeps_branch_pushed_under_another_name() {
  _git checkout -q -b local_name main
  _commit renamed.txt
  _git push -q -u origin local_name:remote_name
  _git checkout -q main
  _clean "y" >/dev/null
  _assert_exists "Branch pushed under another name is kept" local_name
}

test_keeps_branch_on_remote_not_called_origin() {
  _git remote rename origin upstream
  _push_branch feature/elsewhere upstream
  _clean "y" >/dev/null
  _assert_exists "Branch on a remote not called origin is kept" feature/elsewhere
}

test_keeps_local_only_branch() {
  _git branch --no-track local_only main
  local out
  out=$(_clean "y")
  _assert_exists "Branch without an upstream is kept" local_only
  assert_contains "It is reported as local-only" "$out" "Keeping local-only branch: local_only"
}

test_keeps_branch_that_followed_a_local_branch() {
  _git branch --no-track base main
  _git checkout -q -b on_top --track base
  _git checkout -q main
  _git branch -q -D base
  _clean "y" >/dev/null
  _assert_exists "Branch that followed a deleted local branch is kept" on_top
}

test_keeps_protected_and_current_branch() {
  _push_branch feature/current
  _delete_on_remote feature/current
  _delete_on_remote main
  _git checkout -q feature/current
  _clean "y" >/dev/null
  _assert_exists "The current branch is kept" feature/current
  _assert_exists "main is kept" main
}

# ---------------------------------------------------------------------------
# What is deleted without a question
# ---------------------------------------------------------------------------

test_deletes_merged_branch_without_asking() {
  _push_branch feature/merged
  _git merge -q --no-ff -m merge feature/merged
  _delete_on_remote feature/merged
  local out
  out=$(_clean "")
  _assert_gone "Merged branch is deleted" feature/merged
  assert_contains "The summary counts it" "$out" "1 deleted"
}

# GitHub's "Squash and merge": none of the branch's commits are in main, only
# one new commit with the same changes.
test_deletes_squash_merged_branch_without_asking() {
  _push_branch feature/squashed
  _git checkout -q feature/squashed
  _commit second.txt
  _git push -q
  _git checkout -q main
  _git merge -q --squash feature/squashed >/dev/null 2>&1
  _git commit -qm "squashed (#1)"
  _commit later.txt
  _delete_on_remote feature/squashed
  _clean "" >/dev/null
  _assert_gone "Squash-merged branch is deleted" feature/squashed
}

test_deletes_squash_merged_branch_when_only_the_remote_main_is_updated() {
  _push_branch feature/squashed
  _git merge -q --squash feature/squashed >/dev/null 2>&1
  _git commit -qm "squashed (#1)"
  _git push -q
  _git reset -q --hard HEAD~1
  _delete_on_remote feature/squashed
  _clean "" >/dev/null
  _assert_gone "Squash-merged branch is deleted when local main is behind" feature/squashed
}

test_deletes_rebase_merged_branch_without_asking() {
  _push_branch feature/rebased
  _git checkout -q feature/rebased
  _commit second.txt
  _git push -q
  _git checkout -q main
  _commit before.txt
  _git cherry-pick feature/rebased~1 feature/rebased >/dev/null 2>&1
  _delete_on_remote feature/rebased
  _clean "" >/dev/null
  _assert_gone "Rebase-merged branch is deleted" feature/rebased
}

test_deletes_gone_branch_on_remote_not_called_origin() {
  _git remote rename origin upstream
  _push_branch feature/done upstream
  _git merge -q --no-ff -m merge feature/done
  _delete_on_remote feature/done
  _clean "" >/dev/null
  _assert_gone "Merged branch on another remote is deleted" feature/done
}

# ---------------------------------------------------------------------------
# What asks first: commits that exist nowhere else
# ---------------------------------------------------------------------------

test_asks_before_deleting_own_commits() {
  _push_branch feature/unmerged
  _delete_on_remote feature/unmerged
  local out
  out=$(_clean "n")
  _assert_exists "Answering no keeps the branch" feature/unmerged
  assert_contains "The warning names the branch" "$out" "feature/unmerged is gone from the remote"
  assert_contains "It says how many commits would be lost" "$out" "1 commit that is in no other branch"
  assert_contains "It lists the commit" "$out" "add feature_unmerged.txt"
  assert_contains "The summary says why it was kept" "$out" "kept (own commits)"
}

test_answering_yes_deletes_own_commits() {
  _push_branch feature/unmerged
  _delete_on_remote feature/unmerged
  local out hash
  hash=$(_git rev-parse --short feature/unmerged)
  out=$(_clean "y")
  _assert_gone "Answering yes deletes the branch" feature/unmerged
  assert_contains "It says how to get the branch back" "$out" "git branch feature/unmerged $hash"
}

test_no_answer_keeps_own_commits() {
  _push_branch feature/unmerged
  _delete_on_remote feature/unmerged
  (cd "$TEST_REPO" && "$HANIF" clean </dev/null >/dev/null 2>&1)
  _assert_exists "With no answer (a script) the branch is kept" feature/unmerged
}

test_asks_about_commits_added_after_the_merge() {
  _push_branch feature/more
  _git merge -q --no-ff -m merge feature/more
  _delete_on_remote feature/more
  _git checkout -q feature/more
  _commit after_merge.txt
  _git checkout -q main
  local out
  out=$(_clean "n")
  _assert_exists "A commit added after the merge is not lost" feature/more
  assert_contains "Only that commit is counted" "$out" "1 commit that is in no other branch"
}

test_each_branch_gets_its_own_answer() {
  _push_branch feature/aaa
  _push_branch feature/bbb
  _delete_on_remote feature/aaa
  _delete_on_remote feature/bbb
  _clean $'y\nn\n' >/dev/null
  _assert_gone "The first answer is for the first branch" feature/aaa
  _assert_exists "The second answer is for the second branch" feature/bbb
}

# The other branch keeps the commits until it is deleted itself, so the last
# one still has to ask.
test_two_branches_with_the_same_commits_are_not_both_deleted() {
  _push_branch feature/one
  _git branch -q --no-track feature/two feature/one
  _git push -q -u origin feature/two 2>/dev/null
  _delete_on_remote feature/one
  _delete_on_remote feature/two
  _clean "" >/dev/null
  _assert_gone "The first copy is deleted" feature/one
  _assert_exists "The last copy of the commits is kept" feature/two
}

test_sync_keeps_unpushed_work() {
  _git checkout -q -b my_work origin/main
  _commit only_here.txt
  _git checkout -q main
  (cd "$TEST_REPO" && "$HANIF" sync </dev/null >/dev/null 2>&1)
  _assert_exists "hanif sync keeps an unpushed branch" my_work
}

test_unreachable_second_remote_does_not_stop_clean() {
  _push_branch feature/merged
  _git merge -q --no-ff -m merge feature/merged
  _delete_on_remote feature/merged
  _git remote add broken "$TEST_HOME/does-not-exist"
  local out
  out=$(_clean "")
  _assert_gone "Clean works when another remote cannot be reached" feature/merged
  assert_contains "And it says which one" "$out" "Could not reach broken"
}

test_offline_deletes_nothing() {
  _push_branch feature/merged
  _git merge -q --no-ff -m merge feature/merged
  _delete_on_remote feature/merged
  _git remote set-url origin "$TEST_HOME/does-not-exist"
  local code=0
  (cd "$TEST_REPO" && "$HANIF" clean </dev/null >/dev/null 2>&1) || code=$?
  assert_equals "Clean fails when no remote can be reached" "1" "$code"
  _assert_exists "And deletes nothing" feature/merged
}

test_detached_head() {
  _push_branch feature/merged
  _git merge -q --no-ff -m merge feature/merged
  _delete_on_remote feature/merged
  _git checkout -q --detach
  _clean "" >/dev/null
  _assert_gone "Clean works with a detached HEAD" feature/merged
  _assert_exists "main is kept with a detached HEAD" main
}

test_repo_without_commits() {
  local empty="$TEST_HOME/empty" out
  git init -q "$empty"
  out=$(cd "$empty" && "$HANIF" clean </dev/null 2>&1)
  assert_contains "A repository without commits has nothing to clean" "$out" "nothing to clean"
}

test_repo_without_a_remote() {
  _git remote remove origin
  _git branch --no-track local_only main
  local out
  out=$(_clean "")
  _assert_exists "Without a remote every branch is kept" local_only
  assert_contains "And clean finishes normally" "$out" "0 deleted"
}

test_branch_open_in_another_worktree_is_reported_as_kept() {
  _push_branch feature/open
  _git merge -q --no-ff -m merge feature/open
  _delete_on_remote feature/open
  _git worktree add -q "$TEST_HOME/wt" feature/open
  local out
  out=$(_clean "")
  _assert_exists "A branch open in another worktree is kept" feature/open
  assert_contains "And it is not counted as deleted" "$out" "0 deleted"
}

# ---------------------------------------------------------------------------

main() {
  suite "clean: what is never deleted"
  run_test test_keeps_unpushed_branch_that_tracks_main
  run_test test_keeps_branch_pushed_under_another_name
  run_test test_keeps_branch_on_remote_not_called_origin
  run_test test_keeps_local_only_branch
  run_test test_keeps_branch_that_followed_a_local_branch
  run_test test_keeps_protected_and_current_branch
  run_test test_branch_open_in_another_worktree_is_reported_as_kept
  run_test test_offline_deletes_nothing
  run_test test_repo_without_commits
  run_test test_repo_without_a_remote
  run_test test_sync_keeps_unpushed_work

  suite "clean: what is deleted without a question"
  run_test test_deletes_merged_branch_without_asking
  run_test test_deletes_squash_merged_branch_without_asking
  run_test test_deletes_squash_merged_branch_when_only_the_remote_main_is_updated
  run_test test_deletes_rebase_merged_branch_without_asking
  run_test test_deletes_gone_branch_on_remote_not_called_origin
  run_test test_unreachable_second_remote_does_not_stop_clean
  run_test test_detached_head

  suite "clean: what asks first"
  run_test test_asks_before_deleting_own_commits
  run_test test_answering_yes_deletes_own_commits
  run_test test_no_answer_keeps_own_commits
  run_test test_asks_about_commits_added_after_the_merge
  run_test test_each_branch_gets_its_own_answer
  run_test test_two_branches_with_the_same_commits_are_not_both_deleted

  print_summary
}

main "$@"
