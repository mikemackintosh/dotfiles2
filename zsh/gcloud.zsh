# gcloud.zsh — gcloud against the account `guse` loaded into this shell.
#
#   guse acme          load gcloud-acme from 1Password
#   gcloud projects list
#   gx terraform plan  anything else that needs the credential (ADC)
#   guse               print the active account
#   guse -             forget it
#
# Same shape as kuse (kube.zsh): the credential JSON sits in a non-exported
# variable and reaches each command as a 0600 temp file that lives exactly as
# long as the command. Nothing is written to gcloud's own credential store,
# so there is no `gcloud auth login` state to leak between shells.
#
# Item: gcloud-<name> in $GCLOUD_OP_VAULT (default: Personal), with fields
#   credential   a credential JSON (service-account key, or the authorized_user
#                file `gcloud auth application-default login` writes)
#   project      optional default project
# Items elsewhere go in ~/.private/*.zsh, as a vault or vault/item:
#   GCLOUD_ACCOUNTS=(acme Infra/gcp-acme)

: ${GCLOUD_OP_VAULT:=Personal}
typeset -gA GCLOUD_ACCOUNTS

# gcloud reads CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE; terraform and the Google
# SDKs read GOOGLE_APPLICATION_CREDENTIALS instead, so gx sets both.
gx() {
  (( $# )) || { print -u2 "usage: gx <command> [args]   e.g. gx terraform plan"; return 2 }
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
gcloud() { gx gcloud "$@" }

guse() {
  local name=$1
  if [[ -z $name ]]; then
    print "${GCLOUD_ACCOUNT:-<none>}${_GCLOUD_PROJECT:+  (project $_GCLOUD_PROJECT)}"
    return
  fi
  if [[ $name == - ]]; then
    unset _GCLOUD_CRED _GCLOUD_PROJECT GCLOUD_ACCOUNT
    return
  fi
  [[ $name =~ '^[A-Za-z0-9._-]+$' ]] || { print -u2 "guse: bad name '$name'"; return 2 }
  if ! command -v op &>/dev/null; then
    print -u2 "guse: 1Password CLI (op) not found"
    return 127
  fi
  if typeset -f _op_signin_retry >/dev/null && ! _op_signin_retry; then
    print -u2 "guse: 1Password CLI is not signed in — unlock 1Password, or run: eval \$(op signin)"
    return 1
  fi

  local ref=${GCLOUD_ACCOUNTS[$name]:-$GCLOUD_OP_VAULT}
  local vault=${ref%%/*} item=gcloud-$name
  [[ $ref == */* ]] && item=${ref#*/}

  local cred rc=0
  cred=$(command op read "op://$vault/$item/credential") || rc=$?
  # Keep the previous account rather than switch to one gcloud can't use.
  if (( rc )) || [[ $cred != *'"type"'* ]]; then
    print -u2 "guse: no credential JSON at $vault/$item/credential — ${GCLOUD_ACCOUNT:-nothing} still active."
    return 1
  fi

  typeset -g _GCLOUD_CRED=$cred
  typeset -g _GCLOUD_PROJECT=$(command op read "op://$vault/$item/project" 2>/dev/null)
  export GCLOUD_ACCOUNT=$name
}

_guse() { compadd -- - ${(k)GCLOUD_ACCOUNTS} }
(( $+functions[compdef] )) && compdef _guse guse
