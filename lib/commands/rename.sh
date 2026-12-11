#!/usr/bin/env bash
#
# rename command — rename a local branch, and optionally its remote branch.

register_command --name "rename" --group "Git" \
  --handler "rename_command" \
  --description "Rename a branch (locally, optionally on the remote)"

rename_command() {
  case "${1:-}" in
    help|--help|-h) show_rename_help; return 0 ;;
  esac
  # shellcheck source=../functions/rename-functions.sh
  source "${FUNCTIONS_DIR}/rename-functions.sh"
  hanif_rename_branch "$@"
}

show_rename_help() {
  print_banner "Rename a Branch"
  cat <<'EOF'

DESCRIPTION
  Rename a local branch. If the branch is also on the remote (it has an
  upstream, or <remote>/<old> exists), hanif asks whether to rename it
  there too: it pushes the new name, sets it as the upstream, and
  deletes the old name.

USAGE
  hanif rename <new>                 Rename the current branch
  hanif rename <old> <new>           Rename another local branch
  hanif rename branch <new>          Same as `hanif rename <new>`

OPTIONS
  -r, --remote     Also rename the remote branch, without asking
  -l, --local      Only rename locally; leave the remote branch alone

  With neither flag you are asked. When no answer can be read (e.g.
  stdin is closed in a script), the answer is no — the remote is only
  changed when you say so.

NOTES
  • Deleting the old remote branch usually closes pull requests opened
    from it. To keep an open PR, rename the branch in the host's web UI
    (e.g. GitHub → Branches → Rename) and then run `hanif rename --local`.
  • If the push or delete fails, the local rename is kept and the exact
    git commands to finish by hand are printed.

EXAMPLES
  hanif rename feature/OM-12_login_form
  hanif rename branch feature/OM-12_login_form
  hanif rename feature/old_name feature/new_name --remote
  hanif rename feature/OM-12_login_form --local

EOF
}
