#!/usr/bin/env bash
#
# remote command — show remotes, or add / change a remote's URL.

register_command --name "remote" --group "Git" \
  --handler "remote_command" \
  --description "Show remotes, or add / change a remote URL"

remote_command() {
  case "${1:-}" in
    help|--help|-h) show_remote_help; return 0 ;;
  esac
  # shellcheck source=../functions/remote-functions.sh
  source "${FUNCTIONS_DIR}/remote-functions.sh"
  hanif_remote "$@"
}

show_remote_help() {
  print_banner "Show / Set Remote URLs"
  cat <<'EOF'

DESCRIPTION
  List the repository's remotes, or point a remote at a new URL — for
  example when a repo moves from Azure DevOps to GitHub. `set` changes
  the URL when the remote exists and adds the remote when it doesn't.

USAGE
  hanif remote                     List remotes and their URLs
  hanif remote set <url>           Add or change origin
  hanif remote set <name> <url>    Add or change another remote
  hanif remote add [<name>] <url>  Same as set

GITHUB ENTERPRISE CLOUD (<name>.ghe.com)
  On <name>.ghe.com the SSH user is the subdomain, not git:
    myorg@myorg.ghe.com:<owner>/<repo>.git     works
    git@myorg.ghe.com:<owner>/<repo>.git       Permission denied (publickey)
  `hanif remote set` rewrites a git@<name>.ghe.com URL to the working
  form automatically and tells you it did.

SAFETY
  • When a URL changes, the old one is printed with an undo command.
  • Remote names are validated before git is called.

EXAMPLES
  hanif remote
  hanif remote set git@github.com:myorg/myrepo.git
  hanif remote set myorg@myorg.ghe.com:myorg/myrepo.git
  hanif remote set upstream https://github.com/otherorg/myrepo.git

EOF
}
