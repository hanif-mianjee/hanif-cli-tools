#!/usr/bin/env bash
#
# Tests for `hanif rename` — rename a branch locally and, optionally, on the
# remote. A throwaway bare repository stands in for the remote.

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
    git checkout -q -b feature/old_name
    git push -q -u origin feature/old_name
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

# Run hanif rename in the test repo, feeding $1 to stdin; extra args follow.
_rename() {
  local answer="$1"; shift
  (cd "$TEST_REPO" && printf '%s' "$answer" | "$HANIF" rename "$@" 2>&1)
}

_local_has()  { git -C "$TEST_REPO" show-ref --verify --quiet "refs/heads/$1"; }
_remote_has() { git -C "$TEST_REMOTE" show-ref --verify --quiet "refs/heads/$1"; }

_assert_true() {
  local desc="$1"; shift
  ((TESTS_RUN++)) || true
  if "$@"; then
    ((TESTS_PASSED++)) || true; echo -e "\033[0;32m✓\033[0m $desc"
  else
    ((TESTS_FAILED++)) || true; echo -e "\033[0;31m✗\033[0m $desc"
  fi
}
_assert_false() {
  local desc="$1"; shift
  ((TESTS_RUN++)) || true
  if "$@"; then
    ((TESTS_FAILED++)) || true; echo -e "\033[0;31m✗\033[0m $desc"
  else
    ((TESTS_PASSED++)) || true; echo -e "\033[0;32m✓\033[0m $desc"
  fi
}

# ---------------------------------------------------------------------------

test_rename_registered() {
  local out
  out=$("$HANIF" rename --help 2>&1)
  assert_contains "rename --help shows usage" "$out" "hanif rename <old> <new>"
}

test_rename_current_branch_declined_remote() {
  local out
  out=$(_rename "n" feature/new_name)
  assert_contains "Reports the local rename" "$out" "feature/old_name → feature/new_name"
  _assert_true  "New local branch exists"         _local_has feature/new_name
  _assert_false "Old local branch is gone"        _local_has feature/old_name
  assert_equals "Still on the renamed branch" "feature/new_name" \
    "$(git -C "$TEST_REPO" rev-parse --abbrev-ref HEAD)"
  _assert_true  "Declining leaves the remote old branch" _remote_has feature/old_name
  _assert_false "Declining does not push the new name"   _remote_has feature/new_name
  assert_contains "Prints the manual commands" "$out" "git push origin --delete feature/old_name"
}

test_rename_no_answer_means_local_only() {
  # Empty stdin (as in a script): the confirm reads nothing → no.
  _rename "" feature/new_name >/dev/null || true
  _assert_true  "Local branch renamed"         _local_has feature/new_name
  _assert_true  "Remote untouched without an answer" _remote_has feature/old_name
}

test_rename_confirmed_renames_remote() {
  _rename "y" feature/new_name >/dev/null
  _assert_true  "Remote has the new branch"   _remote_has feature/new_name
  _assert_false "Remote old branch deleted"   _remote_has feature/old_name
  assert_equals "Upstream points at the new remote branch" "origin/feature/new_name" \
    "$(git -C "$TEST_REPO" rev-parse --abbrev-ref 'feature/new_name@{upstream}')"
}

test_rename_remote_flag_skips_prompt() {
  _rename "" feature/new_name --remote >/dev/null
  _assert_true  "--remote: remote has the new branch" _remote_has feature/new_name
  _assert_false "--remote: remote old branch deleted" _remote_has feature/old_name
}

test_rename_local_flag_leaves_remote() {
  _rename "y" feature/new_name --local >/dev/null
  _assert_true  "--local: local branch renamed"      _local_has feature/new_name
  _assert_true  "--local: remote old branch kept"    _remote_has feature/old_name
  _assert_false "--local: new name not pushed"       _remote_has feature/new_name
}

test_rename_branch_keyword_accepted() {
  _rename "n" branch feature/new_name >/dev/null
  _assert_true  "'rename branch <new>' renames the current branch" _local_has feature/new_name
  _assert_false "'branch' is not treated as a branch name"         _local_has branch
}

test_rename_explicit_old_and_new() {
  git -C "$TEST_REPO" checkout -q main
  git -C "$TEST_REPO" branch -q other_branch
  _rename "" other_branch renamed_branch >/dev/null
  _assert_true  "Explicit <old> <new>: new exists" _local_has renamed_branch
  _assert_false "Explicit <old> <new>: old gone"   _local_has other_branch
  assert_equals "Current branch unchanged" "main" \
    "$(git -C "$TEST_REPO" rev-parse --abbrev-ref HEAD)"
}

test_rename_untracked_branch_has_no_remote_step() {
  git -C "$TEST_REPO" checkout -q -b local_only
  local out
  out=$(_rename "" local_only renamed_local)
  assert_contains "Says there is nothing to rename remotely" "$out" "nothing to rename remotely"
}

test_rename_rejects_invalid_name() {
  local out status=0
  out=$(_rename "" "bad..name") || status=$?
  _assert_false "Invalid name exits non-zero" test "$status" -eq 0
  assert_contains "Invalid name explained" "$out" "Invalid branch name: bad..name"
  _assert_true  "Branch unchanged after invalid name" _local_has feature/old_name
}

test_rename_rejects_existing_target() {
  local out
  out=$(_rename "" main || true)
  assert_contains "Existing target rejected" "$out" "already exists"
  _assert_true "Branch unchanged after rejection" _local_has feature/old_name
}

test_rename_rejects_detached_head() {
  git -C "$TEST_REPO" checkout -q --detach
  local out
  out=$(_rename "" new_name || true)
  assert_contains "Detached HEAD rejected" "$out" "Detached HEAD"
}

# ---------------------------------------------------------------------------

main() {
  suite "rename — local"
  run_test test_rename_registered
  run_test test_rename_explicit_old_and_new
  run_test test_rename_branch_keyword_accepted
  run_test test_rename_untracked_branch_has_no_remote_step

  suite "rename — remote"
  run_test test_rename_current_branch_declined_remote
  run_test test_rename_no_answer_means_local_only
  run_test test_rename_confirmed_renames_remote
  run_test test_rename_remote_flag_skips_prompt
  run_test test_rename_local_flag_leaves_remote

  suite "rename — validation"
  run_test test_rename_rejects_invalid_name
  run_test test_rename_rejects_existing_target
  run_test test_rename_rejects_detached_head

  print_summary
}

main
