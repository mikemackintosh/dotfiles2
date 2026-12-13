# CLAUDE.md — guidance for Claude working in this repo

Personal macOS dotfiles. Most code is small bash/zsh/awk; vim has
vendored plugins; git is configured via `.gitconfig` + `~/.private/`.

## House rules

These are non-obvious and have bitten us before — uphold them.

- **No `gh` CLI, ever.** `claude/settings.json` denies it. For
  GitHub operations use the `mcp__claude_ai_MCPLocker__github__*`
  MCP tools. Plain `git` is fine.
- **Pure shell, no plugin managers, no starship.** The prompt
  (`zsh/prompt.zsh`) is hand-rolled because the user rejects
  starship-class deps for prompt/always-on shell code.
- **Vendor third-party deps as plain committed source, not
  submodules.** See `vim/pack/vendor/start/` and `vim/upgrade.sh` +
  `vim/vendor.lock`. Reason: security review of imported code.
- **Never commit personal identity.** `.gitconfig` is sanitized;
  identity comes from `~/.private/gitconfig` (and
  `~/.private/gitconfig-work` for work-org paths) via
  `[include]` and `[includeIf]`. Don't move identity into the
  committed config.
- **Comments are sparse.** Code should be self-explanatory; comment
  only the non-obvious WHY (a workaround, a constraint, a
  surprising choice). No multi-paragraph docstrings.

## Layout

```
.zshrc .zprofile .gitconfig .hushlogin   → symlinked into $HOME
Brewfile                                  → brew bundle deps
README.md                                 → user-facing reference
bin/                                      → user scripts (on $PATH)
  memories                                  Claude memory browser/creator/grep
  tmux-sessionizer                          fzf project picker (prefix+T in tmux)
  git-review                                local PR review via /tmp + containerized claude
  git-feature                               new feature/bug branch + containerized claude in tmux
  git-identity                              picker: which 1Password key signs/pushes,
                                            per machine (agent.toml) or per repo path;
                                            push/pull keeps ~/.private/gitconfig in
                                            a 1Password document
  pr-spin                                   back-compat symlink → git-feature
  claude-in-docker                          runs claude with narrow host mounts (safe --dangerously-*)
  kclusters                                 sync kube-* 1Password items into the
                                            map `kuse` reads (Go, cmd/kclusters);
                                            optional sops-age-key → KUBE_SOPS,
                                            registry fields → KUBE_REGISTRIES
  codex-security                            npx codex-security + seccomp=unconfined (bwrap needs it)
  gen-compose-override                      randomizes docker-compose ports per PR/branch
  notify                                    osascript notification wrapper
  macos-defaults                            apply scrolling / cursor / Dock prefs
                                            (version-gated, macOS 12-26)
  iterm-themes                              import iterms/*.itermcolors into iTerm2
  term-marks                                portable OSC 133 marks for remote hosts
  docker-shim                               multi-call Docker shim; tool names
                                            (node/pnpm/python3/ruby/…) symlink to it;
                                            npm/npx/yarn refused → pnpm (DOCKER_SHIM_ALLOW_NPM=1
                                            to override); mounts only the project, $HOME a volume
  registry-login                            docker login to Docker Hub / private /
                                            ECR / GCR from the kuse cluster's item
  dockerignore-init                         create/merge .dockerignore from
                                            docker/dockerignore
  rebuild-images                            rebuild docker/<name>/ → <name>:local
                                            (pulls base, re-resolves latest)
                                            + re-pulls the shim images
  image-audit                               trivy-scan the images for CVEs;
                                            --fix pulls/rebuilds stale ones
                                            (weekly LaunchAgent, see launchd/)
claude/                                   → Claude Code config
  settings.json                             symlinked into ~/.claude/
  statusline.sh                             symlinked into ~/.claude/
  CLAUDE.md                                 symlinked into ~/.claude/ (global
                                            answer-style + shell rules)
  bash-guard.sh                             symlinked into ~/.claude/;
                                            PreToolUse Bash gate (see below)
  prompts/                                  workflow prompt templates
    security-review.md                        branded security-assessment report
cmd/kclusters/                            → Go source for bin/kclusters (own go.mod)
docker/                                   → Dockerfiles built by our tools
  dockerignore                              baseline .dockerignore template
  claude-review/                            base image for claude-in-docker
launchd/                                  → LaunchAgent templates (rendered by install.sh)
  dotfiles.image-audit.plist                weekly bin/image-audit --fix
docs/                                     → per-tool deep-dive docs
  git-review.md, git-feature.md             ← start here to learn a tool
githooks/                                 → git hooks (NOT wired by default —
                                            no global core.hooksPath; see pitfalls)
  pre-commit                                lefthook stub, no lefthook.yml → a no-op
  pre-push                                  gitleaks (only if core.hooksPath is set)
gitconfig.private.example                 → template for ~/.private/gitconfig
ssh-config.example                        → template for ~/.ssh/config
install.sh                                → idempotent symlink installer;
                                            `--check` audits state
iterms/                                   → iTerm2 color themes
kube/config.tpl                           → kubeconfig template, all op:// refs
                                            (rendered per shell by `kuse`)
tmux/tmux.conf                            → tmux config
vim/                                      → vimrc + vendored plugins
zsh/                                      → plugin files sourced by .zshrc
  prompt.zsh, prompt-themes.zsh             prompt engine + themes/shapes
  docker.zsh                                `docker build` refuses a context
                                            with no .dockerignore
  kube.zsh                                  `k` — kubectl in Docker (+ `kconfig`,
                                            `kuse` per-cluster 1Password config)
  doctl.zsh                                 `doctl` with its token from 1Password,
                                            passed as a config on a pipe (not
                                            env/argv — EDR records those)
  gcloud.zsh                                `guse` — gcloud credential from its own
                                            1Password item, per shell (+ `gx`)
  op.zsh                                     wraps `op` to auto-`op signin`
                                            (with retries) when the session died
  ssh-agent.zsh                             pins SSH_AUTH_SOCK to 1Password's
                                            agent (macOS ships an empty one)
  term-integration.zsh                      OSC 133 marks, OSC 7 cwd, DEC 2026
  mouse-guard.zsh                           clears stuck mouse reporting after
                                            a dropped ssh/tmux session
```

## How to validate a change

Before committing any shell code:

```sh
zsh -n path/to/file.zsh         # syntax check zsh
bash -n path/to/file.sh         # syntax check bash
./install.sh --check            # symlinks + brew deps healthy
```

`./install.sh --check` will warn about missing brew deps — that's
expected on machines that haven't run `brew bundle`.

## Common pitfalls

- `git tag` without `-m` errors because `[tag] gpgsign = true` makes
  every tag annotated/signed. Use `git branch backup/...` for
  ephemeral safety refs instead.
- `gitleaks` is available as a pre-push hook but is NOT active by
  default — there is no global `core.hooksPath`. Enable it per repo with
  `git config core.hooksPath ~/.dotfiles/githooks`. When active, false
  positives in vendored trees are allowlisted in `.gitleaks.toml`; for a
  one-off add a `# gitleaks:allow` comment, never `--no-verify` silently.
- Docker is a hard dependency of half of `bin/`. Every docker-shim
  alias (`node`, `npm`, `python3`, `ruby`, …) plus `claude-in-docker`,
  `git-review`, `git-feature`, `codex-security` and the
  `chrome-devtools` MCP exit 127 without it. The Brewfile installs
  Docker Desktop and `install.sh --check` fails when it is absent —
  it used to report "all good" on a machine where none of them ran.
- Commits are SSH-signed with a key from 1Password. If `~/.private/`
  is missing, git has no identity at all and every commit fails;
  `install.sh` now reports that instead of leaving you to guess.
- `$SSH_AUTH_SOCK` on macOS points at an agent holding **nothing**
  (`/private/tmp/com.apple.launchd.*/Listeners`). `ssh` does not care —
  `IdentityAgent` in `~/.ssh/config` overrides it — so anything that
  talks to the agent directly is the only thing that breaks, and it
  breaks far from the cause: `ssh-keygen -Y sign` cannot sign, and
  `claude-in-docker` forwarded that empty socket into the container for
  months. `zsh/ssh-agent.zsh` pins it to 1Password's socket; don't
  reintroduce a path-pattern test for "is this the keychain agent".
- 1Password has **two independent surfaces** and one can work while the
  other is dead: the **SSH agent** (serves keys; `ssh-keygen -Y sign`,
  `git push`) and the **CLI session** (`op inject`/`op read`; kuse,
  kclusters, sops). The agent signing a commit does NOT mean `op` can read
  a secret — `op whoami` is the CLI check (`op account list` succeeds even
  signed out, so it is not). A dead CLI session surfaced far away as kuse
  rendering an empty kubeconfig ("is a directory" in a Makefile). `zsh/op.zsh`
  wraps `op` to `op signin` (retried) when the session is gone; `op_probe`
  in install.sh now checks `op whoami`, not just the account list.
- `op-ssh-sign` does not use the SSH agent socket — it talks to the
  1Password app over `s.sock` in the same group container. That IPC can
  die on its own ("failed to fill whole buffer") while the agent still
  signs fine, so `bin/git-ssh-sign` retries with `ssh-keygen` when
  op-ssh-sign *fails*, not just when it is absent.
- A read-only **deploy key** in the 1Password agent can shadow your
  account key: ssh offers keys in agent order and stops at the first
  GitHub accepts, so pushes fail with "marked as read only" even
  though auth succeeded. `ssh -T git@github.com` answering
  `Hi owner/repo!` instead of `Hi username!` is the tell; pin the
  account key per `ssh-config.example`.
- SOPS keys are per cluster and never on disk: `kuse` sets
  `SOPS_AGE_KEY_CMD` to `op read` the item's `sops-age-key`. Don't
  reintroduce `SOPS_AGE_KEY_FILE`, and keep sops >= 3.10 — older
  versions ignore `SOPS_AGE_KEY_CMD` and fail with "no identity matched".
- The docker shims inherit no host env; secrets reach a container only
  via `DOCKER_SHIM_ENV="NAME …"` (names, never values on argv).
- There is NO global `core.hooksPath` (dropped in ce9561c for a lefthook
  migration that was never finished — no lefthook.yml exists, lefthook
  isn't installed). So githooks/ runs nowhere by default. To use the
  gitleaks pre-push, set it yourself: `git config core.hooksPath
  ~/.dotfiles/githooks` (per repo, or `--global`).
- `~/.config/1Password/ssh/agent.toml` is an ALLOWLIST, not a sort: once it
  exists the agent serves only the items listed. `bin/git-identity` writes
  it; hand-editing it to drop a key silently breaks every host using that
  key, and the change only lands after 1Password relocks or restarts.
- `~/.dotfiles/bin` is on `$PATH` (set in `.zshrc`). Any new script
  there is auto-callable from anywhere; `install.sh` chmod's every
  real file in `bin/` by glob (skipping the docker-shim symlinks),
  so a new tool needs no edit to the installer.
- `install.sh` is `set -euo pipefail`. A pipeline whose first stage
  legitimately exits non-zero (`brew bundle check`, `dscl`) will
  kill the whole run — redirect to a file and read that, or append
  `|| true` to the assignment.
- `claude/bash-guard.sh` is a `PreToolUse` hook on Bash. It **denies**
  `git stash`, `… || cp/mv` fallback backups, and a pipe feeding `&&`
  into a state change; it **asks** on `reset --hard`, bare
  `git checkout -- <path>`, force-push and `rm -rf`. Matching is
  syntactic, on the command string with quoted runs stripped, so a
  command that merely names one of these does not trip it.

## Conventions for new tools

When adding a new bin/script:
1. Put it at `bin/<name>` with `#!/usr/bin/env bash` or `zsh`.
2. Header comment: one-line summary, usage block, brief example.
3. `install.sh` chmod's it automatically (glob over `bin/`) — no
   installer edit needed.
4. Mention it in `README.md` under "Tools in `bin/`".
5. If it has a Claude prompt template, drop it under
   `claude/prompts/` and read it from the script.
6. If it touches macOS system state, gate on `sw_vers -productVersion`
   rather than assuming the current release, refuse to run as root
   (sudo makes `$HOME=/var/root`), and skip-and-report instead of
   `exit 1` so one missing tool can't abort the rest.
