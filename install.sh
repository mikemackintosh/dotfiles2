#!/usr/bin/env bash
# Bootstrap these dotfiles on a Mac, from a box that has nothing but
# macOS on it. One command, in dependency order, and it never aborts
# half-way: anything that can't be done is collected and reprinted as
# a numbered TODO list at the end.
#
# Usage:
#   install.sh                  full bootstrap (default)
#   install.sh --check          audit only; no changes (alias: doctor)
#   install.sh --no-macos       bootstrap, but skip the system prefs
#   install.sh links            symlinks only
#   install.sh brew             Homebrew + Brewfile only
#   install.sh rust             rustup + stable toolchain into ~/.cargo only
#   install.sh macos            system prefs only (bin/macos-defaults)
#   install.sh fda              open the Full Disk Access pane for this terminal
#   install.sh identity [ARGS]  pick signing/push keys from 1Password (bin/git-identity)
set -euo pipefail

DOTFILES="$(cd "$(dirname "$0")" && pwd)"
BACKUP="$HOME/.dotfiles-backup-$(date +%Y%m%d-%H%M%S)"
BREWFILE="$DOTFILES/Brewfile"

# Deferred failures. Nothing in this script exits on a recoverable
# problem; it appends the fix to this list and keeps going, so one
# missing permission can't cost you the other twenty steps.
TODO=()

bold=$'\033[1m'; blue=$'\033[1;34m'; green=$'\033[32m'
yellow=$'\033[33m'; red=$'\033[31m'; reset=$'\033[0m'
[[ -t 1 ]] || { bold=; blue=; green=; yellow=; red=; reset=; }

step() { printf '\n%s==>%s %s%s%s\n' "$blue" "$reset" "$bold" "$*" "$reset"; }
info() { printf '    %s\n' "$*"; }
ok()   { printf '    %sok%s   %s\n' "$green" "$reset" "$*"; }
warn() { printf '    %swarn%s %s\n' "$yellow" "$reset" "$*" >&2; }
die()  { printf '\n%serror%s %s\n' "$red" "$reset" "$*" >&2; exit 1; }
todo() { TODO+=("$1"); warn "$1"; }

# Pairs of: <source-in-dotfiles> <dest-in-home>
PAIRS=(
    ".zshrc                  $HOME/.zshrc"
    ".zprofile               $HOME/.zprofile"
    ".hushlogin              $HOME/.hushlogin"
    ".gitconfig              $HOME/.gitconfig"
    "tmux/tmux.conf          $HOME/.config/tmux/tmux.conf"
    "vim                     $HOME/.vim"
    "ghostty/config          $HOME/.config/ghostty/config"
    "ghostty/themes          $HOME/.config/ghostty/themes"
    "claude/statusline.sh    $HOME/.claude/statusline.sh"
    "claude/settings.json    $HOME/.claude/settings.json"
    "claude/CLAUDE.md        $HOME/.claude/CLAUDE.md"
    "claude/bash-guard.sh    $HOME/.claude/bash-guard.sh"
)

# ---------------------------------------------------------------- utils

macos_major() { sw_vers -productVersion 2>/dev/null | cut -d. -f1 || echo 0; }

brew_shellenv() {
    command -v brew >/dev/null 2>&1 && return 0
    local b
    for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
        [[ -x "$b" ]] && { eval "$("$b" shellenv)"; return 0; }
    done
    return 1
}

# ------------------------------------------------------- signing probes

# The keys live in 1Password and only a human can put them there, so the
# most an installer can do is prove which link in the chain is missing.
# These two probes are shared by the install path and the doctor.

ONE_P_SOCK="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
SIGN_KEYFILE=""; SIGN_DETAIL=""; SIGN_PROG=""; AGENT_DETAIL=""

# user.signingkey is either literal key material or a path to a .pub.
# Normalizes both into a readable file at $SIGN_KEYFILE.
signing_keyfile() {
    local key; key="$(git config --get user.signingkey || true)"
    key="${key#key::}"
    SIGN_KEYFILE=""
    if [[ "$key" == ssh-* ]]; then
        SIGN_KEYFILE="${TMPDIR:-/tmp}/dotfiles-signingkey.pub"
        printf '%s\n' "$key" > "$SIGN_KEYFILE"
    elif [[ -r "${key/#\~/$HOME}" ]]; then
        SIGN_KEYFILE="${key/#\~/$HOME}"
    else
        return 1
    fi
}

# Is 1Password's agent running AND serving the key git signs with?
# 0 = yes, 1 = no agent socket, 2 = agent up but not offering that key.
agent_probe() {
    AGENT_DETAIL=""
    if [[ ! -S "$ONE_P_SOCK" ]]; then
        AGENT_DETAIL="no agent socket — turn on 1Password → Settings → Developer → Use the SSH agent"
        return 1
    fi
    if ! signing_keyfile; then
        AGENT_DETAIL="user.signingkey is neither key material nor a readable file"
        return 2
    fi
    local fp listing
    # Exit status of this pipeline is irrelevant — an empty $fp is the
    # failure signal, and it is tested below.
    fp="$(ssh-keygen -lf "$SIGN_KEYFILE" 2>/dev/null | awk '{print $2}')"
    listing="${TMPDIR:-/tmp}/dotfiles-agentprobe.$$"
    SSH_AUTH_SOCK="$ONE_P_SOCK" ssh-add -l >"$listing" 2>&1 || true
    if [[ -n "$fp" ]] && grep -qF "$fp" "$listing"; then
        AGENT_DETAIL="$fp"
        rm -f "$listing"
        return 0
    fi
    AGENT_DETAIL="agent is running but does not offer ${fp:-the signing key} — check the key's vault is one the agent may serve (~/.config/1Password/ssh/agent.toml)"
    rm -f "$listing"
    return 2
}

# Signing is only proven by signing. Everything else checks that a key is
# CONFIGURED; a locked 1Password, a dead op-ssh-sign IPC socket, or a
# gpg.ssh.program naming a path this host does not have all pass those
# checks and fail at your next commit instead. Expect an approval prompt.
# 0 = signed, 1 = failed, 2 = not SSH-signing, nothing to prove.
sign_probe() {
    SIGN_DETAIL=""; SIGN_PROG=""
    local fmt; fmt="$(git config --get gpg.format || true)"
    if [[ "$fmt" != ssh ]]; then
        SIGN_DETAIL="not SSH-signing (gpg.format=${fmt:-unset}) — nothing to prove"
        return 2
    fi
    if ! signing_keyfile; then
        SIGN_DETAIL="user.signingkey is neither key material nor a readable file"
        return 1
    fi
    local prog; prog="$(git config --get gpg.ssh.program || true)"
    [[ -n "$prog" ]] || prog="ssh-keygen"
    prog="${prog/#\~/$HOME}"
    SIGN_PROG="$(basename "$prog")"
    if [[ "$prog" != ssh-keygen && ! -x "$prog" ]]; then
        SIGN_DETAIL="gpg.ssh.program $prog does not exist on this host — every commit dies before reaching the agent"
        return 1
    fi
    local payload log rc=0
    payload="${TMPDIR:-/tmp}/dotfiles-signprobe.$$"
    log="${TMPDIR:-/tmp}/dotfiles-signprobe.log.$$"
    echo dotfiles > "$payload"
    # Point the signer at 1Password's agent explicitly. install.sh runs
    # before zsh/ssh-agent.zsh has ever been sourced — on a new host the
    # inherited SSH_AUTH_SOCK is still macOS's empty agent, and ssh-keygen
    # would fail for a reason the user does not actually have.
    local sock="${SSH_AUTH_SOCK:-}"
    [[ -S "$ONE_P_SOCK" ]] && sock="$ONE_P_SOCK"
    if SSH_AUTH_SOCK="$sock" "$prog" -Y sign -n git -f "$SIGN_KEYFILE" < "$payload" >"$log" 2>&1; then
        SIGN_DETAIL="$SIGN_PROG"
    else
        rc=$?
        SIGN_DETAIL="$(tail -n1 "$log")"
        [[ -n "$SIGN_DETAIL" ]] || SIGN_DETAIL="exit $rc, no output"
        rc=1
    fi
    rm -f "$payload" "$log"
    return $rc
}

# Can `op` actually resolve secrets? kuse, kclusters and sops all need it.
# `op account list` answers even when signed OUT (it just lists configured
# accounts), so it is NOT enough — it reported "integrated" while op could
# read nothing, which surfaced far away as kuse rendering an empty kubeconfig
# and commits hanging on signing. `op whoami` is the real session check: it
# returns non-zero when there is no active session, and never blocks on an
# approval prompt. Neither call triggers one.
# 0 = signed in, 1 = no op, 2 = op present but no account, 3 = not signed in.
op_probe() {
    OP_DETAIL=""
    if ! command -v op >/dev/null 2>&1; then
        OP_DETAIL="1Password CLI (op) missing — kuse and kclusters exit 127. Run: brew bundle --file=$BREWFILE"
        return 1
    fi
    local log="${TMPDIR:-/tmp}/dotfiles-op.$$" n=0
    op account list >"$log" 2>&1 || true
    n=$(grep -c "@" "$log" || true)
    rm -f "$log"
    if (( n == 0 )); then
        OP_DETAIL="op sees no account — turn on 1Password → Settings → Developer → Integrate with 1Password CLI"
        return 2
    fi
    if ! op whoami >/dev/null 2>&1; then
        OP_DETAIL="op is not signed in ($n account(s)) — unlock 1Password, or run: eval \$(op signin). Until then kuse/kclusters/sops read nothing."
        return 3
    fi
    OP_DETAIL="$n account(s), signed in"
    return 0
}

KUBE_MAP="$HOME/.private/kube-clusters.zsh"

# kuse sets SOPS_AGE_KEY_CMD; sops before 3.10 ignores it and decryption
# fails with "no identity matched" — far from the cause. Also reports how
# many synced clusters carry a sops-age-key (optional, so 0 is fine).
# 0 = ok, 1 = sops/age missing or too old.
sops_probe() {
    SOPS_DETAIL="" SOPS_CLUSTERS=""
    if ! command -v sops >/dev/null 2>&1 || ! command -v age-keygen >/dev/null 2>&1; then
        SOPS_DETAIL="sops/age missing — kuse cannot decrypt cluster secrets. Run: brew bundle --file=$BREWFILE"
        return 1
    fi
    local v
    v=$(sops --disable-version-check --version 2>/dev/null | awk '{print $2; exit}') || true
    local major=${v%%.*} rest=${v#*.}
    local minor=${rest%%.*}
    if [[ ! $major =~ ^[0-9]+$ || ! $minor =~ ^[0-9]+$ ]] || (( major < 3 || (major == 3 && minor < 10) )); then
        SOPS_DETAIL="sops ${v:-?} predates SOPS_AGE_KEY_CMD (3.10) — run: brew upgrade sops"
        return 1
    fi
    SOPS_DETAIL="sops $v"
    if [[ -f "$KUBE_MAP" ]]; then
        if grep -q '^KUBE_SOPS=(' "$KUBE_MAP"; then
            SOPS_CLUSTERS="$(awk '/^KUBE_SOPS=\(/{f=1;next} f&&/^\)/{f=0} f&&NF{n++} END{print n+0}' "$KUBE_MAP") cluster(s) with a sops-age-key"
        else
            SOPS_CLUSTERS="cluster map predates SOPS support — run: kclusters sync"
        fi
    fi
    return 0
}

# The .dockerignore baseline + build guard, and registry-login's standing.
# No vault read (that needs approval), only local signals. Sets REG_* vars.
# 0 = everything present, 1 = something to fix.
registry_probe() {
    REG_IGNORE="" REG_GUARD="" REG_LOGINS=""
    local rc=0
    [[ -f "$DOTFILES/docker/dockerignore" ]] \
        && REG_IGNORE="ok" \
        || { REG_IGNORE="missing docker/dockerignore template"; rc=1; }
    # The build guard only fires once zsh/docker.zsh is in the plugin list.
    if grep -q '^\s*"docker"' "$DOTFILES/.zshrc" 2>/dev/null; then
        REG_GUARD="ok"
    else
        REG_GUARD="zsh/docker.zsh not sourced in .zshrc — build guard inactive"
        rc=1
    fi
    # Registries docker already has cached creds for, via the credential
    # helper. Zero isn't a failure — just a hint to run registry-login.
    local store helper n=0
    store="$(awk -F'"' '/"credsStore"/{print $4; exit}' "$HOME/.docker/config.json" 2>/dev/null)"
    helper="docker-credential-${store:-desktop}"
    if command -v "$helper" >/dev/null 2>&1; then
        n="$("$helper" list 2>/dev/null | grep -c '://' || true)"
        [[ "$n" -gt 0 ]] && REG_LOGINS="$n registry login(s) cached" \
                         || REG_LOGINS="no registry logins — run: kuse <cluster> && registry-login"
    else
        REG_LOGINS="credential helper $helper not found"
    fi
    return $rc
}

# Ask for sudo once, up front, and hold the ticket for the whole run.
# Without this the password prompt lands 4 minutes in, behind a wall of
# brew output, and the install silently stalls waiting on it.
SUDO_PID=""
sudo_prime() {
    [[ -n "$SUDO_PID" ]] && return 0
    info "Some steps need sudo (/etc/shells, Xcode license). Priming now."
    sudo -v || die "sudo required"
    ( while true; do sudo -n true; sleep 50; kill -0 "$$" 2>/dev/null || exit; done ) &
    SUDO_PID=$!
    trap 'kill "$SUDO_PID" 2>/dev/null || true' EXIT
}

# ------------------------------------------------------------ preflight

preflight() {
    step "Preflight"

    [[ "$(uname -s)" == "Darwin" ]] || die "these dotfiles are macOS-only"

    # sudo makes $HOME /var/root, which silently sends dockutil and every
    # `defaults write` to root's preferences instead of yours. Screenshot
    # evidence that this is not theoretical: it wrote a Dock for /var/root.
    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        die "do not run this with sudo — run it as $(logname 2>/dev/null || echo yourself).
      It prompts for sudo only where it genuinely needs root."
    fi

    local ver major
    ver="$(sw_vers -productVersion)"; major="$(macos_major)"
    ok "macOS $ver"
    if (( major < 12 )); then
        todo "macOS $ver is older than this repo targets (12+). Some prefs will be skipped."
    fi

    # Command Line Tools. Everything downstream (git, brew, compilers)
    # depends on these, and the installer is a GUI dialog we have to wait on.
    if xcode-select -p >/dev/null 2>&1; then
        ok "Command Line Tools present"
    else
        info "Installing Command Line Tools (a GUI dialog will appear)..."
        xcode-select --install >/dev/null 2>&1 || true
        local waited=0
        while ! xcode-select -p >/dev/null 2>&1; do
            (( waited >= 1800 )) && break
            sleep 10; waited=$(( waited + 10 ))
            (( waited % 60 == 0 )) && info "  waiting on Command Line Tools... (${waited}s)"
        done
        if xcode-select -p >/dev/null 2>&1; then
            ok "Command Line Tools installed"
        else
            todo "Command Line Tools did not finish. Run: xcode-select --install"
        fi
    fi

    # Xcode's license blocks git and every other xcrun shim until accepted.
    if [[ -d /Applications/Xcode.app ]]; then
        if defaults read /Library/Preferences/com.apple.dt.Xcode \
               IDEXcodeVersionForAgreedToGMLicense >/dev/null 2>&1; then
            ok "Xcode license accepted"
        else
            sudo_prime
            info "Accepting the Xcode license..."
            if sudo xcodebuild -license accept >/dev/null 2>&1; then
                ok "Xcode license accepted"
            else
                todo "Xcode license not accepted. Run: sudo xcodebuild -license accept"
            fi
        fi
    fi

    do_fda
}

has_fda() { ls "$HOME/Library/Application Support/com.apple.TCC" >/dev/null 2>&1; }

# The .app that owns this shell — TCC grants go to it, not to zsh.
# Launch Services sets __CFBundleIdentifier for the app that started us; it
# is the only thing that tells CryTerm (our iTerm2 fork) from iTerm, since
# both report TERM_PROGRAM=iTerm.app. Then $TERM_PROGRAM, then the process
# walk; iTerm-family shells hang off iTermServer, outside the bundle, so the
# walk never reaches them. Under tmux all miss and the caller prints a
# generic name.
terminal_app() {
    local id=${__CFBundleIdentifier:-} path pid=$$ comm
    if [[ -n $id ]] && path=$(osascript -e "POSIX path of (path to application id \"$id\")" 2>/dev/null); then
        printf '%s\n' "${path%/}"; return 0
    fi
    id=
    case ${TERM_PROGRAM:-} in
        iTerm.app)      id=com.googlecode.iterm2 ;;
        Apple_Terminal) id=com.apple.Terminal ;;
        ghostty)        id=com.mitchellh.ghostty ;;
        WezTerm)        id=com.github.wez.wezterm ;;
        vscode)         id=com.microsoft.VSCode ;;
    esac
    if [[ -n ${id:-} ]] && path=$(osascript -e "POSIX path of (path to application id \"$id\")" 2>/dev/null); then
        printf '%s\n' "${path%/}"; return 0
    fi
    while (( pid > 1 )); do
        comm=$(ps -o comm= -p "$pid" 2>/dev/null) || return 0
        if [[ $comm == *.app/Contents/MacOS/* ]]; then
            printf '%s.app\n' "${comm%%.app/Contents/MacOS/*}"; return 0
        fi
        pid=$(ps -o ppid= -p "$pid" 2>/dev/null) || return 0
        pid=${pid//[[:space:]]/}
    done
}

# Full Disk Access is the one thing no script can grant itself: TCC.db is
# SIP-protected and tccutil can only reset. So open the pane, reveal the
# app to drag in, and leave the rest as a TODO. Probing a TCC-protected
# directory is the standard non-destructive test.
do_fda() {
    if has_fda; then ok "Terminal has Full Disk Access"; return 0; fi
    local app name
    app=$(terminal_app)
    name=${app:+$(basename "$app" .app)}
    name=${name:-${TERM_PROGRAM:-your terminal}}
    warn "$name lacks Full Disk Access — cursor colors will be skipped."
    info "Opening System Settings → Privacy & Security → Full Disk Access."
    open 'x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles' \
        >/dev/null 2>&1 || true
    if [[ -n $app && -d $app ]]; then
        info "Revealing $app in Finder: drag it into the list (or + and pick it)."
        open -R "$app" >/dev/null 2>&1 || true
    fi
    info "Choose \"Quit & Reopen\" when asked — a running app never gains the grant."
    todo "Grant Full Disk Access to $name, restart it, then: macos-defaults"
}

# ----------------------------------------------------------- homebrew

do_brew() {
    step "Homebrew"

    if brew_shellenv; then
        ok "brew at $(command -v brew)"
    else
        info "Installing Homebrew..."
        sudo_prime
        # GIT_CONFIG_GLOBAL=/dev/null: the installer is a git clone of a
        # public https URL. Any url.insteadOf rewrite in ~/.gitconfig turns
        # that into ssh, which fails with "Permission denied (publickey)" on
        # a machine that has no key yet. Ignoring the global config makes
        # the bootstrap immune to whatever git config is already linked.
        NONINTERACTIVE=1 GIT_CONFIG_GLOBAL=/dev/null /bin/bash -c \
            "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" \
            || todo "Homebrew install failed. Re-run: $DOTFILES/install.sh brew"
        brew_shellenv || { todo "brew still not on PATH — skipping Brewfile"; return 0; }
        ok "brew at $(command -v brew)"
    fi

    [[ -f "$BREWFILE" ]] || { warn "no Brewfile at $BREWFILE"; return 0; }

    step "Brewfile packages"
    # brew bundle exits non-zero if ANY entry fails (commonly the mas/Xcode
    # line when the App Store isn't signed in). That must not kill the run,
    # and the exit status has to be captured directly — not through a pipe.
    if brew bundle --file="$BREWFILE" --no-upgrade; then
        ok "all Brewfile entries installed"
    else
        todo "Some Brewfile entries failed (often 'mas'/Xcode — sign into the App Store first).
      Re-run: brew bundle --file=$BREWFILE"
    fi
}

# --------------------------------------------------------------- rust

# Rust via rustup, into ~/.cargo. Not a Brewfile entry: brew's rustup is
# keg-only and puts nothing on PATH, and iTerm2's Makefile looks for rustup
# in ~/.cargo/bin by name (paranoid-deps builds adblock-rust and
# railroad_dsl with it). --no-modify-path because .zprofile is a symlink into
# this repo and already adds ~/.cargo/bin; letting rustup-init append its own
# line would dirty the repo. Downloaded, then run — not `curl | sh`, whose
# exit status would be sh's, hiding a failed download.
do_rust() {
    step "Rust toolchain"
    local rustup="$HOME/.cargo/bin/rustup"
    if [[ -x $rustup ]]; then
        ok "rustup at $rustup"
        return 0
    fi
    info "Installing rustup with the stable toolchain..."
    local init="${TMPDIR:-/tmp}/rustup-init.$$"
    if curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs -o "$init" \
        && sh "$init" -y --no-modify-path --default-toolchain stable; then
        ok "rustup at $rustup"
    else
        todo "rustup install failed. Re-run: $DOTFILES/install.sh rust"
    fi
    rm -f "$init"
}

# -------------------------------------------------------------- links

link() {
    local src="$DOTFILES/$1" dst="$2"

    if [[ ! -e "$src" ]]; then
        warn "skip $dst — source missing: $src"
        return
    fi

    if [[ -L "$dst" ]]; then
        local current; current="$(readlink "$dst")"
        if [[ "$current" == "$src" ]]; then
            ok "$dst"
            return
        fi
        info "swap $dst (was -> $current)"
        rm "$dst"
    elif [[ -e "$dst" ]]; then
        mkdir -p "$BACKUP/$(dirname "${dst#"$HOME"/}")"
        mv "$dst" "$BACKUP/${dst#"$HOME"/}"
        info "back $dst -> $BACKUP/${dst#"$HOME"/}"
    fi

    mkdir -p "$(dirname "$dst")"
    ln -s "$src" "$dst"
    ok "$dst -> $src"
}

do_links() {
    step "Symlinks"
    local pair src dst
    for pair in "${PAIRS[@]}"; do
        read -r src dst <<<"$pair"
        link "$src" "$dst"
    done

    step "Directories and executables"

    # GOPATH layout. Falls back to $HOME/go (Go's own default since 1.16).
    # Creates the standard bin/pkg/src triple plus the personal project
    # root, then exposes that root at ~/Projects. CHASE_LINKS in .zshrc
    # makes `cd ~/Projects` resolve to the real path.
    local gopath="${GOPATH:-$HOME/go}"
    mkdir -p "$gopath"/{bin,pkg,src}
    local proj_target="$gopath/src/github.com/mikemackintosh"
    local proj_link="$HOME/Projects"
    mkdir -p "$proj_target"
    if [[ ! -e "$proj_link" && ! -L "$proj_link" ]]; then
        ln -s "$proj_target" "$proj_link"
        ok "$proj_link -> $proj_target"
    elif [[ -L "$proj_link" && "$(readlink "$proj_link")" != "$proj_target" ]]; then
        warn "$proj_link already points at $(readlink "$proj_link") — leaving as-is"
    else
        ok "$proj_link"
    fi

    # Every real script in bin/ plus the hooks. Globbed rather than listed,
    # so a new tool is executable the moment it lands (the old hand-kept
    # list silently went stale every time one was added).
    local f count=0
    for f in "$DOTFILES"/bin/*; do
        [[ -L "$f" ]] && continue          # docker-shim aliases
        [[ -f "$f" ]] || continue
        chmod +x "$f"; count=$(( count + 1 ))
    done
    chmod +x "$DOTFILES/install.sh" "$DOTFILES/claude/statusline.sh" \
             "$DOTFILES/claude/bash-guard.sh" \
             "$DOTFILES/docker/claude-review/cc-status-stub" \
             "$DOTFILES"/githooks/* 2>/dev/null || true
    ok "chmod +x on $count scripts in bin/ plus hooks"

    # Containerized toolchain shims: each name is a symlink to bin/docker-shim,
    # which dispatches by $0 to a Docker image. These languages/CLIs are kept
    # OFF the host on purpose. Self-heal in case any went missing.
    local t
    for t in node npm npx yarn pnpm corepack bun deno \
             python3 python pip3 pip uv uvx poetry \
             ruby gem bundle bundler irb \
             kotlinc kotlin kotlinc-jvm kotlinc-js kotlinc-wasm kotlinr kapt; do
        ln -sf docker-shim "$DOTFILES/bin/$t"
    done
    ok "docker-shim aliases"

    # Browser MCP for Claude Code. Because node is a shim, the stock
    # `npx chrome-devtools-mcp@latest` runs in a container with no Chrome and
    # no route to the Mac's loopback; bin/chrome-devtools-mcp runs it in the
    # Playwright image instead. Declarative: drop whatever definition exists,
    # then add this one, so re-running converges.
    if command -v claude >/dev/null 2>&1; then
        claude mcp get chrome-devtools >/dev/null 2>&1 && \
            claude mcp remove chrome-devtools >/dev/null 2>&1 || true
        if claude mcp add --scope user chrome-devtools -- \
               "$DOTFILES/bin/chrome-devtools-mcp" >/dev/null 2>&1; then
            ok "chrome-devtools MCP registered"
        else
            todo "Could not register the chrome-devtools MCP. Run: claude mcp add --scope user chrome-devtools -- $DOTFILES/bin/chrome-devtools-mcp"
        fi
    else
        info "claude not installed — skipping MCP registration"
    fi
}

# --------------------------------------------------------- git identity

# user.name, user.email and the signing key live in ~/.private/gitconfig,
# deliberately outside this repo. .gitconfig [include]s that path
# unconditionally, so when the file is absent git has no identity at all
# and the first commit dies on "empty ident name" with nothing pointing
# at the cause. Check for it, and derive allowed_signers from it.
do_gitidentity() {
    step "Git identity"

    local priv="$HOME/.private/gitconfig" picker="$DOTFILES/bin/git-identity"
    local toml="$HOME/.config/1Password/ssh/agent.toml" why=""
    if [[ ! -f "$priv" || -z "$(git config --get user.signingkey || true)" ]]; then
        why="No signing identity yet."
    elif [[ ! -f "$toml" ]]; then
        # Identity exists but the agent offers keys in its own order, so a
        # deploy key can still shadow the account key on push.
        why="Key order is not pinned (no agent.toml)."
    fi
    if [[ -n "$why" && -t 0 && -t 1 && -x "$picker" ]]; then
        # Interactive: the picker fills the files from what the 1Password
        # agent offers. Non-interactive runs get the TODO below instead.
        local REPLY
        read -r -p "    $why Pick keys from 1Password now? [Y/n] " REPLY </dev/tty || REPLY=n
        if [[ "${REPLY:-y}" == [Yy]* ]]; then
            "$picker" base || warn "picker did not finish — run: install.sh identity"
        fi
    fi
    if [[ ! -f "$priv" ]]; then
        todo "No $priv — run: install.sh identity  (or copy gitconfig.private.example there by hand). Until then git has no identity and every commit fails."
        return 0
    fi
    ok "$priv"
    if [[ -f "$toml" ]]; then
        ok "agent.toml pins the key order"
    else
        todo "No agent.toml — run: git-identity base. Until then 1Password offers keys in its own order, and a read-only deploy key can win the push."
    fi

    local email key fmt
    email="$(git config --get user.email || true)"
    key="$(git config --get user.signingkey || true)"
    key="${key#key::}"
    fmt="$(git config --get gpg.format || true)"

    if [[ -n "$email" ]]; then ok "user.email $email"
    else todo "user.email is unset — add it to $priv"; fi

    if [[ "$fmt" != "ssh" || -z "$key" || -z "$email" ]]; then
        info "not SSH-signing (gpg.format=${fmt:-unset}) — skipping allowed_signers"
        return 0
    fi

    # user.signingkey is either literal key material or a path to a .pub.
    local material="$key"
    if [[ "$key" != ssh-* ]]; then
        local path="${key/#\~/$HOME}"
        if [[ -r "$path" ]]; then material="$(head -1 "$path")"; else
            todo "user.signingkey is neither key material nor a readable file: $key"
            return 0
        fi
    fi

    # .gitconfig points [gpg "ssh"] allowedSignersFile here unconditionally,
    # so a missing file makes every `git log --show-signature` fail with
    # "Unable to open allowed keys file" even when the signature is good.
    local signers="$HOME/.config/git/allowed_signers"
    local line; line="$(echo "$material" | cut -d' ' -f1,2)"
    line="$email $line"
    mkdir -p "$(dirname "$signers")"
    if [[ -f "$signers" ]] && grep -qxF "$line" "$signers"; then
        ok "allowed_signers"
    else
        printf '%s\n' "$line" >>"$signers"
        ok "allowed_signers <- user.email + user.signingkey"
    fi
}

# ------------------------------------------------------ ssh + signing

# The half of the setup no script can do: the keys live in 1Password and
# only you can put them there and register them on GitHub. What this step
# does is prove which link is missing on THIS host, and put the exact
# next action in the TODO list rather than letting you discover it at
# your first commit or push.
do_ssh() {
    step "SSH agent + signing"

    if [[ -f "$HOME/.ssh/config" ]]; then
        ok "~/.ssh/config"
    else
        todo "No ~/.ssh/config — cp $DOTFILES/ssh-config.example ~/.ssh/config && chmod 600 ~/.ssh/config"
    fi

    local rc=0
    agent_probe || rc=$?
    case "$rc" in
        0) ok "1Password agent serves the signing key" ;;
        *) todo "1Password SSH agent: $AGENT_DETAIL" ;;
    esac

    rc=0
    sign_probe || rc=$?
    case "$rc" in
        0) ok "signing works ($SIGN_PROG)" ;;
        2) info "$SIGN_DETAIL" ;;
        *) todo "Commits cannot be signed: $SIGN_DETAIL" ;;
    esac

    rc=0
    op_probe || rc=$?
    case "$rc" in
        0) ok "1Password CLI integrated ($OP_DETAIL)" ;;
        *) todo "$OP_DETAIL" ;;
    esac
    # Private and per-machine, so it never arrives with the repo. Not run
    # from here: it reads every vault, which wants your approval.
    if [[ -f "$KUBE_MAP" ]]; then
        ok "kuse cluster map"
    elif (( rc == 0 )); then
        todo "No kuse cluster map — run: kclusters sync"
    fi
    if sops_probe; then
        ok "$SOPS_DETAIL${SOPS_CLUSTERS:+ — $SOPS_CLUSTERS}"
    else
        todo "$SOPS_DETAIL"
    fi

    if registry_probe; then
        ok "docker build guard + .dockerignore ($REG_LOGINS)"
    else
        [[ $REG_IGNORE == ok ]] || todo "$REG_IGNORE"
        [[ $REG_GUARD  == ok ]] || todo "$REG_GUARD"
    fi

    # Not checkable from here — GitHub needs the key twice, under two
    # different headings, and nothing local can see either. `gh` is
    # denied in this repo on purpose, and we are not going to make a
    # network call from an installer to find out.
    info "GitHub needs this key registered TWICE: as an Authentication key"
    info "(to push) and again as a Signing key (for Verified commits)."
}

# --------------------------------------------------------- login shell

do_shell() {
    step "Login shell"
    brew_shellenv || { warn "no brew — keeping the system zsh"; return 0; }

    local brew_zsh; brew_zsh="$(brew --prefix)/bin/zsh"
    if [[ ! -x "$brew_zsh" ]]; then
        warn "brew zsh not installed — keeping the system zsh"
        return 0
    fi

    if ! grep -qxF "$brew_zsh" /etc/shells; then
        sudo_prime
        info "Registering $brew_zsh in /etc/shells..."
        echo "$brew_zsh" | sudo tee -a /etc/shells >/dev/null \
            || todo "Add $brew_zsh to /etc/shells by hand"
    fi

    local current
    current=$(dscl . -read "/Users/$USER" UserShell 2>/dev/null | awk '{print $2}') || true
    if [[ "$current" == "$brew_zsh" ]]; then
        ok "login shell is $brew_zsh"
    else
        info "Switching login shell from $current to $brew_zsh..."
        if chsh -s "$brew_zsh"; then
            ok "login shell is $brew_zsh (takes effect in a new terminal)"
        else
            todo "Set your login shell by hand: chsh -s $brew_zsh"
        fi
    fi
}

# --------------------------------------------------- scheduled image audit

LAUNCH_AGENT_LABEL="dotfiles.image-audit"
LAUNCH_AGENT_PLIST="$HOME/Library/LaunchAgents/$LAUNCH_AGENT_LABEL.plist"

# Render the launchd template with this machine's paths and load it, so
# bin/image-audit runs weekly. Idempotent: bootout then bootstrap re-points
# an existing agent at a fresh plist. launchd hands agents a bare PATH, so we
# bake in brew + docker + repo bin or trivy/jq/docker/rebuild-images vanish.
do_launchagents() {
    step "Scheduled image audit"
    [[ "$(uname -s)" == "Darwin" ]] || { info "not macOS — skipping"; return 0; }
    local tpl="$DOTFILES/launchd/$LAUNCH_AGENT_LABEL.plist"
    [[ -f "$tpl" ]] || { warn "no launchd template at $tpl"; return 0; }
    if ! command -v trivy >/dev/null 2>&1; then
        todo "trivy missing — the weekly image audit needs it. Run: brew bundle --file=$BREWFILE, then: $0"
        return 0
    fi
    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
    local agent_path="/opt/homebrew/bin:$HOME/.docker/bin:$DOTFILES/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    sed -e "s#__BIN__#$DOTFILES/bin/image-audit#" \
        -e "s#__LOG__#$HOME/Library/Logs/image-audit.log#" \
        -e "s#__PATH__#$agent_path#" "$tpl" > "$LAUNCH_AGENT_PLIST"
    launchctl bootout "gui/$(id -u)/$LAUNCH_AGENT_LABEL" >/dev/null 2>&1 || true
    if launchctl bootstrap "gui/$(id -u)" "$LAUNCH_AGENT_PLIST" >/dev/null 2>&1 \
       || launchctl load -w "$LAUNCH_AGENT_PLIST" >/dev/null 2>&1; then
        ok "weekly image-audit scheduled (Mon 09:00) → ~/Library/Logs/image-audit.log"
    else
        todo "could not load the image-audit agent. Run: launchctl bootstrap gui/$(id -u) $LAUNCH_AGENT_PLIST"
    fi
}

# --------------------------------------------------------- macos prefs

do_macos() {
    step "macOS system preferences"
    if [[ ! -x "$DOTFILES/bin/macos-defaults" ]]; then
        todo "bin/macos-defaults missing or not executable"
        return 0
    fi
    # --no-logout: the bootstrap owns the "log out now?" question, once,
    # at the very end — not in the middle of a multi-step install.
    if "$DOTFILES/bin/macos-defaults" --no-logout; then
        ok "system preferences applied"
    else
        todo "Some system preferences were skipped. Re-run: macos-defaults"
    fi
}

# ------------------------------------------------------------- doctor

check() {
    local failed=0
    step "Symlinks"
    local pair src dst expected
    for pair in "${PAIRS[@]}"; do
        read -r src dst <<<"$pair"
        expected="$DOTFILES/$src"
        if [[ ! -L "$dst" ]]; then
            [[ -e "$dst" ]] && warn "$dst exists but is not a symlink" \
                            || warn "$dst missing"
            failed=1
        elif [[ "$(readlink "$dst")" != "$expected" ]]; then
            warn "$dst -> $(readlink "$dst") (expected $expected)"
            failed=1
        else
            ok "$dst"
        fi
    done

    step "System"
    ok "macOS $(sw_vers -productVersion)"
    xcode-select -p >/dev/null 2>&1 && ok "Command Line Tools" \
        || { warn "Command Line Tools missing — xcode-select --install"; failed=1; }
    if [[ -d /Applications/Xcode.app ]]; then
        defaults read /Library/Preferences/com.apple.dt.Xcode \
            IDEXcodeVersionForAgreedToGMLicense >/dev/null 2>&1 \
            && ok "Xcode license accepted" \
            || { warn "Xcode license not accepted — sudo xcodebuild -license accept"; failed=1; }
    fi
    has_fda \
        && ok "Full Disk Access granted to this terminal" \
        || warn "no Full Disk Access for this terminal (cursor colors can't be set) — run: install.sh fda"

    local shell_now
    shell_now=$(dscl . -read "/Users/$USER" UserShell 2>/dev/null | awk '{print $2}') || true
    if brew_shellenv && [[ -x "$(brew --prefix)/bin/zsh" ]]; then
        [[ "$shell_now" == "$(brew --prefix)/bin/zsh" ]] \
            && ok "login shell $shell_now" \
            || { warn "login shell is $shell_now, expected $(brew --prefix)/bin/zsh"; failed=1; }
    fi

    step "Brew dependencies"
    if ! brew_shellenv; then
        warn "brew is not installed"
        failed=1
    elif [[ ! -f "$BREWFILE" ]]; then
        info "no Brewfile at $BREWFILE"
    elif brew bundle check --file="$BREWFILE" --no-upgrade >/dev/null 2>&1; then
        # --no-upgrade: an outdated formula is INSTALLED, which is what the
        # doctor asks about. Without it `brew bundle check` counts anything
        # stale as unsatisfied and the doctor is red most weeks, which trains
        # you to ignore it. Staleness is reported below as information.
        ok "all packages present"
        local stale="${TMPDIR:-/tmp}/dotfiles-outdated.$$"
        brew outdated --quiet >"$stale" 2>/dev/null || true
        if [[ -s $stale ]]; then
            info "outdated (not a failure): $(tr '\n' ' ' <"$stale")"
            info "  refresh with: brew upgrade"
        fi
        rm -f "$stale"
    else
        warn "missing packages — run: brew bundle --file=$BREWFILE"
        # Not a pipeline: `brew bundle check` exits non-zero by design here,
        # and under `set -o pipefail` that status would abort the doctor
        # before it printed the Apps section or its verdict.
        local detail="${TMPDIR:-/tmp}/dotfiles-bundle-check.$$"
        brew bundle check --file="$BREWFILE" --verbose --no-upgrade >"$detail" 2>&1 || true
        sed 's/^/        /' "$detail"
        rm -f "$detail"
        failed=1
    fi

    step "Rust toolchain"
    if [[ -x $HOME/.cargo/bin/rustup ]]; then
        ok "rustup at $HOME/.cargo/bin/rustup"
    else
        warn "rustup missing — run: $DOTFILES/install.sh rust"
        failed=1
    fi

    step "Git identity"
    local priv="$HOME/.private/gitconfig"
    # The "Key order" step below reports the pinned case.
    if [[ ! -f "$HOME/.config/1Password/ssh/agent.toml" ]]; then
        warn "no agent.toml — a read-only deploy key can win the push. Run: git-identity base"
        failed=1
    fi
    local signers="$HOME/.config/git/allowed_signers"
    if [[ -f "$priv" ]]; then ok "$priv"
    else warn "$priv missing — copy gitconfig.private.example there"; failed=1; fi
    local d_email d_key
    d_email="$(git config --get user.email || true)"
    d_key="$(git config --get user.signingkey || true)"
    d_key="${d_key#key::}"
    [[ -n "$d_email" ]] && ok "user.email $d_email" \
        || { warn "user.email unset — git cannot commit"; failed=1; }
    if [[ -z "$d_key" ]]; then
        info "no user.signingkey — commits will be unsigned"
    else
        # Compare on the base64 field alone: the key may be stored as
        # literal material or as a path to a .pub, and comments differ.
        local d_mat=""
        if [[ "$d_key" == ssh-* ]]; then
            d_mat="$(echo "$d_key" | cut -d' ' -f2)"
        elif [[ -r "${d_key/#\~/$HOME}" ]]; then
            d_mat="$(head -1 "${d_key/#\~/$HOME}" | cut -d' ' -f2)"
        fi
        if [[ -n "$d_mat" ]] && [[ -f "$signers" ]] && grep -qF "$d_mat" "$signers"; then
            ok "allowed_signers"
        elif [[ -f "$signers" ]]; then
            warn "$signers does not list user.signingkey"; failed=1
        else
            warn "$signers missing — good signatures show as untrusted. Run: install.sh"; failed=1
        fi

        # Proof, not configuration — see sign_probe. This is the check
        # that catches a locked 1Password or a dead op-ssh-sign socket,
        # both of which pass every check above.
        local s_rc=0
        sign_probe || s_rc=$?
        case "$s_rc" in
            0) ok "signing works ($SIGN_PROG)" ;;
            2) info "$SIGN_DETAIL" ;;
            *) warn "signing FAILS: $SIGN_DETAIL"; failed=1 ;;
        esac
    fi

    step "SSH agent"
    local a_rc=0
    agent_probe || a_rc=$?
    case "$a_rc" in
        0) ok "1Password agent serves the signing key" ;;
        *) warn "$AGENT_DETAIL"; failed=1 ;;
    esac
    if [[ -f "$HOME/.ssh/config" ]]; then
        ok "~/.ssh/config"
    else
        warn "no ~/.ssh/config — cp $DOTFILES/ssh-config.example ~/.ssh/config"; failed=1
    fi

    step "1Password CLI + kuse + sops"
    local o_rc=0
    op_probe || o_rc=$?
    case "$o_rc" in
        0) ok "op integrated ($OP_DETAIL)" ;;
        *) warn "$OP_DETAIL"; failed=1 ;;
    esac
    if [[ -f "$KUBE_MAP" ]]; then
        ok "$KUBE_MAP"
    else
        warn "no kuse cluster map — run: kclusters sync"; failed=1
    fi
    if sops_probe; then
        ok "$SOPS_DETAIL${SOPS_CLUSTERS:+ — $SOPS_CLUSTERS}"
    else
        warn "$SOPS_DETAIL"; failed=1
    fi
    # zsh/doctl.zsh never reads this file; a token in it is a leftover from
    # `doctl auth init`.
    local doctl_cfg="$HOME/Library/Application Support/doctl/config.yaml"
    if grep -qE "dop_v1_[0-9a-f]{20,}|^access-token:[[:space:]]*[^[:space:]\"']" "$doctl_cfg" 2>/dev/null; then
        warn "doctl token on disk — revoke it, then blank access-token in $doctl_cfg"; failed=1
    else
        ok "no doctl token on disk"
    fi

    step "Container runtime"
    # Half of bin/ is containerized: claude-in-docker, git-review, git-feature,
    # codex-security, chrome-devtools-mcp, kube.zsh and every docker-shim alias
    # (node, npm, python3, ruby, …). Without a runtime they all exit 127, so a
    # doctor that ignores docker reports "all good" on a machine where they
    # cannot run.
    # Docker Desktop installs its CLI only into ~/.docker/bin, which .zprofile
    # adds to PATH for LOGIN shells. The doctor may be run from a non-login
    # shell (a script, an agent, `sh -c`), so look there explicitly rather
    # than reporting a working Docker as missing.
    local docker_bin=""
    if command -v docker >/dev/null 2>&1; then
        docker_bin=docker
    elif [[ -x "$HOME/.docker/bin/docker" ]]; then
        docker_bin="$HOME/.docker/bin/docker"
    fi
    if [[ -z $docker_bin ]]; then
        warn "docker missing — every docker-shim alias (node, python3, ruby, …) and claude-in-docker, git-review, git-feature, codex-security will exit 127. Run: brew bundle --file=$BREWFILE"
        failed=1
    else
        local dlog="${TMPDIR:-/tmp}/dotfiles-docker.$$"
        if "$docker_bin" info >"$dlog" 2>&1; then
            ok "docker reachable"
        else
            warn "docker installed but not responding — start Docker Desktop"
            failed=1
        fi
        rm -f "$dlog"

        if registry_probe; then
            ok "build guard + .dockerignore template"
            info "registry logins: $REG_LOGINS"
        else
            [[ $REG_IGNORE == ok ]] || { warn "$REG_IGNORE"; failed=1; }
            [[ $REG_GUARD  == ok ]] || { warn "$REG_GUARD";  failed=1; }
        fi

        # No `launchctl list | grep -q`: grep -q closes the pipe, launchctl
        # dies with SIGPIPE, and pipefail reads the whole thing as failure.
        local agents; agents="$(launchctl list 2>/dev/null || true)"
        if ! command -v trivy >/dev/null 2>&1; then
            warn "trivy missing — weekly image audit can't run. Run: brew bundle --file=$BREWFILE"; failed=1
        elif [[ "$agents" == *"$LAUNCH_AGENT_LABEL"* ]]; then
            ok "weekly image-audit agent loaded"
        else
            warn "image-audit agent not loaded — run: $DOTFILES/install.sh launchagents"; failed=1
        fi
    fi

    step "Terminal font and theme"
    # grep -q SIGPIPEs system_profiler, and pipefail would read that as
    # "font missing". Log it, then grep the log.
    local flog="${TMPDIR:-/tmp}/dotfiles-fonts.$$"
    system_profiler SPFontsDataType >"$flog" 2>/dev/null || true
    if grep -q "MesloLGL Nerd Font Mono" "$flog"; then
        ok "MesloLGL Nerd Font Mono"
    else
        warn "Nerd Font missing — the prompt renders as tofu. Run: brew bundle --file=$BREWFILE"
        failed=1
    fi
    rm -f "$flog"
    local theme
    theme="$(defaults read com.googlecode.iterm2 TabStyleWithAutomaticOption 2>/dev/null || true)"
    [[ "$theme" == "5" ]] && ok "iTerm2 theme Minimal" \
        || warn "iTerm2 theme is not Minimal — run: macos-defaults"

    # Which key signs and pushes where, and whether agent.toml pins the
    # agent order so a read-only deploy key cannot shadow the account key.
    # bin/git-identity owns that view and prints its own steps.
    "$DOTFILES/bin/git-identity" status || failed=1

    step "Apps"
    local app
    for app in "iTerm" "Google Chrome" "1Password" "Alfred 5" "Visual Studio Code"; do
        [[ -d "/Applications/$app.app" ]] && ok "$app.app" \
            || { warn "/Applications/$app.app missing"; failed=1; }
    done

    echo
    if (( failed )); then
        printf '%sdoctor: issues found%s\n' "$yellow" "$reset"
        return 1
    fi
    printf '%sdoctor: all good%s\n' "$green" "$reset"
}

# --------------------------------------------------------------- main

summary() {
    if [[ -d "$BACKUP" ]]; then
        step "Backups"
        info "Replaced files saved to $BACKUP"
    fi

    if (( ${#TODO[@]} )); then
        step "${#TODO[@]} thing(s) still need you"
        local i=1 t
        for t in "${TODO[@]}"; do
            printf '    %s%d.%s %s\n' "$bold" "$i" "$reset" "$t"
            i=$(( i + 1 ))
        done
        echo
        info "Re-run '$DOTFILES/install.sh --check' once they're done."
    else
        step "Done"
        info "Nothing left to do by hand."
    fi

    echo
    info "Open a new terminal to pick up the new login shell."
    info "Tap-to-click and cursor size need a logout to take effect."

    # One logout prompt for the whole install, at the end, only if we
    # actually have a human on the other end.
    [[ -t 0 ]] || return 0
    echo
    printf '    Log out now to finish applying them? [y/N] '
    local ans; read -r ans || return 0
    if [[ "$ans" == [yY] ]]; then
        info "Logging out..."
        # Raw "rlgo" Apple event — logout without the 60s confirmation dialog.
        osascript -e 'tell application "loginwindow" to «event aevtrlgo»'
    fi
}

main() {
    local run_macos=1
    case "${1:-}" in
        --check|-c|doctor) check; exit $? ;;
        links)             preflight; do_links; summary; exit 0 ;;
        brew)              preflight; do_brew;  summary; exit 0 ;;
        # No preflight: rustup installs into ~/.cargo and needs no sudo.
        rust)              do_rust; summary; exit 0 ;;
        macos)             exec "$DOTFILES/bin/macos-defaults" ;;
        # No preflight: this step touches nothing and needs no sudo.
        ssh)               do_ssh; summary; exit 0 ;;
        fda)               do_fda; summary; exit 0 ;;
        launchagents)      do_launchagents; summary; exit 0 ;;
        identity)          exec "$DOTFILES/bin/git-identity" "${@:2}" ;;
        --no-macos)        run_macos=0 ;;
        "")                ;;
        *) die "Usage: $0 [--check|--no-macos|links|brew|rust|macos|ssh|fda|launchagents|identity]" ;;
    esac

    preflight
    do_brew          # first: everything below wants git, dockutil, zsh
    do_rust
    do_links
    do_gitidentity
    do_ssh
    do_shell
    do_launchagents
    (( run_macos )) && do_macos
    summary
}

main "$@"
