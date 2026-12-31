# gcloud.zsh — gcloud against the account `guse` loaded into this shell.
#
#   guse Infra/acme    load op://Infra/gcloud-acme from 1Password
#   guse acme          the same, from $GCLOUD_OP_VAULT (default: Personal)
#   gcloud projects list
#   gx terraform plan  anything else that needs the credential (ADC)
#   guse               print the active account
#   guse -             forget it, and use gcloud's own login in this shell
#
# With $GCLOUD_OP_DEFAULT set (a guse name, in ~/.private/gcloud.zsh), the first
# gcloud or gx in a shell loads that account by itself.
#
# Same shape as kuse (kube.zsh): the credential JSON sits in a non-exported
# variable and reaches each command as a 0600 temp file that lives exactly as
# long as the command. Nothing is written to gcloud's own credential store,
# so there is no `gcloud auth login` state to leak between shells.
#
# Item: gcloud-<name> in the vault, with fields
#   credential   a credential JSON (service-account key, or the authorized_user
#                file `gcloud auth application-default login` writes)
#   project      optional default project

: ${GCLOUD_OP_VAULT:=Personal}

# Load $GCLOUD_OP_DEFAULT when nothing is loaded. A failure stops the command:
# falling through to gcloud's own login is what ends in Google's bare "Please
# enter your password:" once a Workspace session expires.
_gcloud_autoload() {
  [[ -n $_GCLOUD_CRED || -n $_GCLOUD_NATIVE ]] && return 0
  [[ -n $GCLOUD_OP_DEFAULT ]] && { guse "$GCLOUD_OP_DEFAULT"; return }
  [[ -t 2 ]] && print -u2 "gcloud: no guse account loaded — using gcloud's own login. Set GCLOUD_OP_DEFAULT in ~/.private/gcloud.zsh to load one from 1Password."
  return 0
}

# gcloud reads CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE; terraform and the Google
# SDKs read GOOGLE_APPLICATION_CREDENTIALS instead, so gx sets both.
gx() {
  (( $# )) || { print -u2 "usage: gx <command> [args]   e.g. gx terraform plan"; return 2 }
  _gcloud_autoload || return
  [[ -n $_GCLOUD_CRED ]] || { command "$@"; return }
  local TMPPREFIX=${${TMPDIR:-/tmp}%/}/zsh
  () {
    local f=$1 d; shift
    # gcloud caches the minted access token in $CLOUDSDK_CONFIG/access_tokens.db
    # (0644, valid an hour) even with the override, so its config dir is
    # throwaway too. Costs one token mint per call.
    d=$(mktemp -d ${TMPPREFIX}gcloud.XXXXXX) || return
    local -a env=(CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE=$f GOOGLE_APPLICATION_CREDENTIALS=$f
                  CLOUDSDK_CONFIG=$d CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK=true)
    [[ -n $_GCLOUD_PROJECT ]] && env+=(CLOUDSDK_CORE_PROJECT=$_GCLOUD_PROJECT)
    { command env $env "$@" } always { rm -rf -- $d }
  } =(print -r -- "$_GCLOUD_CRED") "$@"
}
gcloud() {
  # These manage gcloud itself, so they need no credential loaded.
  if [[ -z $_GCLOUD_CRED ]]; then
    case ${1:-} in
      ""|auth|config|components|info|help|version|--help|-h|--version|-v) command gcloud "$@"; return ;;
    esac
  fi
  gx gcloud "$@"
}

guse() {
  local name=$1
  if [[ -z $name ]]; then
    print "${GCLOUD_ACCOUNT:-<none>}${_GCLOUD_PROJECT:+  (project $_GCLOUD_PROJECT)}"
    return
  fi
  if [[ $name == - ]]; then
    unset _GCLOUD_CRED _GCLOUD_PROJECT GCLOUD_ACCOUNT
    typeset -g _GCLOUD_NATIVE=1
    return
  fi
  [[ $name =~ '^([^/]+/)?[A-Za-z0-9._-]+$' ]] || { print -u2 "usage: guse [<vault>/]<name>"; return 2 }
  local vault=$GCLOUD_OP_VAULT item=gcloud-${name:t}
  [[ $name == */* ]] && vault=${name:h}
  if ! command -v op &>/dev/null; then
    print -u2 "guse: 1Password CLI (op) not found"
    return 127
  fi
  if typeset -f _op_signin_retry >/dev/null && ! _op_signin_retry; then
    print -u2 "guse: 1Password CLI is not signed in — unlock 1Password, or run: eval \$(op signin)"
    return 1
  fi

  local cred rc=0
  cred=$(command op read "op://$vault/$item/credential") || rc=$?
  # Keep the previous account rather than switch to one gcloud can't use.
  if (( rc )) || [[ $cred != *'"type"'* ]]; then
    print -u2 "guse: no credential JSON at $vault/$item/credential — ${GCLOUD_ACCOUNT:-nothing} still active."
    return 1
  fi

  unset _GCLOUD_NATIVE
  typeset -g _GCLOUD_CRED=$cred
  typeset -g _GCLOUD_PROJECT=$(command op read "op://$vault/$item/project" 2>/dev/null)
  export GCLOUD_ACCOUNT=$vault/${name:t}
}
