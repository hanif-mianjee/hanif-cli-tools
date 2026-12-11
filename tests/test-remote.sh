#!/usr/bin/env bash
#
# Tests for `hanif remote` — list remotes and add / change a remote URL.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
HANIF="$PROJECT_ROOT/bin/hanif"

# shellcheck source=test-framework.sh
source "$SCRIPT_DIR/test-framework.sh"

TEST_HOME=""
TEST_REPO=""

setup() {
  TEST_HOME=$(mktemp -d)
  TEST_REPO=$(mktemp -d)
  export HOME="$TEST_HOME"
  export HANIF_SKIP_UPDATE_CHECK=1
  git -C "$TEST_REPO" init -q
}

teardown() {
  local d
  for d in "$TEST_HOME" "$TEST_REPO"; do
    if [[ -n "$d" && -d "$d" ]] && [[ "$d" == /tmp/* || "$d" == /var/folders/* ]]; then
      rm -rf "$d"
    fi
  done
  unset HANIF_SKIP_UPDATE_CHECK
}

_hanif()   { (cd "$TEST_REPO" && "$HANIF" "$@" 2>&1); }
_url_of()  { git -C "$TEST_REPO" remote get-url "$1" 2>/dev/null || true; }

# ---------------------------------------------------------------------------

test_remote_set_adds_missing_origin() {
  local out
  out=$(_hanif remote set git@github.com:myorg/myrepo.git)
  assert_equals "origin added" "git@github.com:myorg/myrepo.git" "$(_url_of origin)"
  assert_contains "Reports the add" "$out" "Added origin"
}

test_remote_set_changes_existing_origin() {
  git -C "$TEST_REPO" remote add origin "git@ssh.dev.azure.com:v3/myorg/myproj/myrepo"
  local out
  out=$(_hanif remote set git@github.com:myorg/myrepo.git)
  assert_equals "origin changed" "git@github.com:myorg/myrepo.git" "$(_url_of origin)"
  assert_contains "Prints the old URL" "$out" "git@ssh.dev.azure.com:v3/myorg/myproj/myrepo"
  assert_contains "Prints an undo command" "$out" \
    "hanif remote set origin git@ssh.dev.azure.com:v3/myorg/myproj/myrepo"
}

test_remote_add_alias_and_named_remote() {
  _hanif remote add upstream https://github.com/otherorg/myrepo.git >/dev/null
  assert_equals "Named remote added via 'add'" "https://github.com/otherorg/myrepo.git" "$(_url_of upstream)"
  assert_equals "origin not created" "" "$(_url_of origin)"
}

test_remote_set_fixes_ghe_scp_user() {
  local out
  out=$(_hanif remote set git@myorg.ghe.com:myorg/myrepo.git)
  assert_equals "git@<name>.ghe.com rewritten to <name>@" \
    "myorg@myorg.ghe.com:myorg/myrepo.git" "$(_url_of origin)"
  assert_contains "Explains the rewrite" "$out" "subdomain as the SSH user"
}

test_remote_set_fixes_ghe_ssh_url_user() {
  _hanif remote set ssh://git@myorg.ghe.com/myorg/myrepo.git >/dev/null
  assert_equals "ssh://git@<name>.ghe.com rewritten" \
    "ssh://myorg@myorg.ghe.com/myorg/myrepo.git" "$(_url_of origin)"
}

test_remote_set_keeps_correct_ghe_url() {
  local out
  out=$(_hanif remote set myorg@myorg.ghe.com:myorg/myrepo.git)
  assert_equals "Correct GHE URL kept" "myorg@myorg.ghe.com:myorg/myrepo.git" "$(_url_of origin)"
  if [[ "$out" == *"subdomain as the SSH user"* ]]; then
    ((TESTS_RUN++)) || true; ((TESTS_FAILED++)) || true
    echo -e "\033[0;31m✗\033[0m No rewrite warning for a correct URL"
  else
    ((TESTS_RUN++)) || true; ((TESTS_PASSED++)) || true
    echo -e "\033[0;32m✓\033[0m No rewrite warning for a correct URL"
  fi
}

test_remote_list_shows_urls() {
  git -C "$TEST_REPO" remote add origin git@github.com:myorg/myrepo.git
  git -C "$TEST_REPO" remote add upstream https://github.com/otherorg/myrepo.git
  local out
  out=$(_hanif remote)
  assert_contains "Lists origin URL"   "$out" "git@github.com:myorg/myrepo.git"
  assert_contains "Lists upstream URL" "$out" "https://github.com/otherorg/myrepo.git"
}

test_remote_list_empty() {
  local out
  out=$(_hanif remote list)
  assert_contains "Says when there are no remotes" "$out" "No remotes configured"
}

test_remote_rejects_invalid_name() {
  local out status=0
  out=$(_hanif remote set 'bad name;x' git@github.com:myorg/myrepo.git) || status=$?
  assert_contains "Invalid remote name rejected" "$out" "Invalid remote name"
  assert_equals "Invalid name exits non-zero" "1" "$status"
}

test_remote_outside_repo_errors() {
  local out status=0
  out=$(cd "$TEST_HOME" && "$HANIF" remote set git@github.com:myorg/myrepo.git 2>&1) || status=$?
  assert_contains "Outside a repo errors" "$out" "Not inside a git repository"
  assert_equals "Outside a repo exits non-zero" "1" "$status"
}

# ---------------------------------------------------------------------------

main() {
  suite "remote — set"
  run_test test_remote_set_adds_missing_origin
  run_test test_remote_set_changes_existing_origin
  run_test test_remote_add_alias_and_named_remote

  suite "remote — GitHub Enterprise Cloud"
  run_test test_remote_set_fixes_ghe_scp_user
  run_test test_remote_set_fixes_ghe_ssh_url_user
  run_test test_remote_set_keeps_correct_ghe_url

  suite "remote — list"
  run_test test_remote_list_shows_urls
  run_test test_remote_list_empty

  suite "remote — validation"
  run_test test_remote_rejects_invalid_name
  run_test test_remote_outside_repo_errors

  print_summary
}

main
