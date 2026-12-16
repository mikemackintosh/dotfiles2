# doctl.zsh — doctl with its API token read from 1Password on every call.
#
# The token reaches doctl as a config file on a pipe (/dev/fd/N) written by a
# shell builtin. Not DIGITALOCEAN_ACCESS_TOKEN and not --access-token: exec
# telemetry (EDR) records a new process's environment and argv. `doctl auth`
# is refused because `auth init` writes the token to
# ~/Library/Application Support/doctl/config.yaml.
#
# Item: $DOCTL_OP_REF (set it in ~/.private), default op://Employee/dcs-doctl/credential.

doctl() {
  local ref=${DOCTL_OP_REF:-op://Employee/dcs-doctl/credential} token
  case "${1:-}" in
    # __complete runs per keystroke; it must not read the token.
    ""|version|completion|__complete*|help|--help|-h) command doctl "$@"; return ;;
    auth)
      print -u2 "doctl: auth is disabled, it stores the token on disk. The token comes from $ref."
      return 1 ;;
  esac
  if typeset -f _op_signin_retry >/dev/null && ! _op_signin_retry; then
    print -u2 "doctl: no 1Password session — unlock 1Password and retry."
    return 1
  fi
  token=$(command op read "$ref") || return 1
  [[ -n $token ]] || { print -u2 "doctl: $ref is empty."; return 1; }
  command doctl --config <(print -r -- "access-token: \"$token\"") "$@"
}
