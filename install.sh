#!/usr/bin/env bash
# One-shot installer for kushrp/dotfiles.
#
# Usage (after `git clone`):
#   ./install.sh                  # full install, prompts before .macos defaults
#   ./install.sh --no-brew        # skip Homebrew + brew bundle
#   ./install.sh --with-macos -y  # also apply .macos defaults non-interactively
#
# Design rules:
#   1. Idempotent — every step is safe to re-run.
#   2. Never silently overwrite — existing files are moved to
#      ~/.dotfiles-backup/<timestamp>/ before being replaced by a symlink.
#   3. Never abort early — failures are collected and printed at the end so
#      a single broken step doesn't hide downstream problems.
#   4. OS-aware — macOS is fully supported today; Linux support is stubbed
#      step-by-step (each platform-specific function branches on $OS).

set -uo pipefail   # intentionally not -e; we collect failures rather than abort.

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_ROOT="$HOME/.dotfiles-backup"
BACKUP_DIR="$BACKUP_ROOT/$(date +%Y%m%d-%H%M%S)"

SKIP_BREW=0
SKIP_CASKS=0
SKIP_MACOS=1            # destructive, opt-in via --with-macos
ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --no-brew)     SKIP_BREW=1 ;;
    --no-casks)    SKIP_CASKS=1 ;;
    --no-macos)    SKIP_MACOS=1 ;;
    --with-macos)  SKIP_MACOS=0 ;;
    -y|--yes)      ASSUME_YES=1 ;;
    -h|--help)
      sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) printf 'Unknown arg: %s\n' "$arg" >&2; exit 2 ;;
  esac
done

# --- logging ---------------------------------------------------------------
log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '  \033[1;32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[1;33m!\033[0m %s\n' "$*" >&2; }
err()  { printf '  \033[1;31m✗\033[0m %s\n' "$*" >&2; }

FAILURES=()
fail() { FAILURES+=("$1"); err "$1"; }

ensure_backup_dir() {
  [[ -d "$BACKUP_DIR" ]] || { mkdir -p "$BACKUP_DIR"; log "Backups → $BACKUP_DIR"; }
}

# --- OS detection ----------------------------------------------------------
# Sets:
#   OS        macos | linux
#   DISTRO    "" on macos; on linux: the ID from /etc/os-release (ubuntu, debian, fedora, arch, ...)
#   PKG_MGR   brew | apt | dnf | pacman | ""
detect_os() {
  case "$(uname -s)" in
    Darwin)
      OS="macos"
      DISTRO=""
      PKG_MGR="brew"
      ;;
    Linux)
      OS="linux"
      DISTRO=""
      if [[ -f /etc/os-release ]]; then
        # shellcheck disable=SC1091
        DISTRO="$(. /etc/os-release && echo "${ID:-}")"
      fi
      if   command -v apt-get >/dev/null; then PKG_MGR="apt"
      elif command -v dnf     >/dev/null; then PKG_MGR="dnf"
      elif command -v pacman  >/dev/null; then PKG_MGR="pacman"
      else PKG_MGR=""
      fi
      ;;
    *) err "Unsupported OS: $(uname -s)"; exit 1 ;;
  esac
}

# --- preflight -------------------------------------------------------------
preflight() {
  log "Preflight"
  ok "$OS${DISTRO:+ ($DISTRO)} — pkg manager: ${PKG_MGR:-none}"

  case "$OS" in
    macos)
      ok "macOS $(sw_vers -productVersion) on $(uname -m)"
      if ! xcode-select -p &>/dev/null; then
        log "Installing Xcode Command Line Tools (a GUI prompt will appear)..."
        xcode-select --install || true
        warn "Wait for the installer to finish, then re-run ./install.sh"
        exit 1
      fi
      ok "Xcode Command Line Tools present"
      ;;
    linux)
      command -v git  >/dev/null || warn "git missing — install via $PKG_MGR first"
      command -v curl >/dev/null || warn "curl missing — install via $PKG_MGR first"
      ;;
  esac
}

# --- package manager bootstrap --------------------------------------------
install_package_manager() {
  (( SKIP_BREW )) && { warn "skipping package-manager bootstrap (--no-brew)"; return; }
  case "$OS" in
    macos)
      log "Homebrew"
      if command -v brew &>/dev/null; then
        ok "already installed: $(brew --version | head -n1)"
      else
        log "installing Homebrew (non-interactive)..."
        NONINTERACTIVE=1 /bin/bash -c \
          "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" \
          || { fail "Homebrew install"; return; }
      fi
      # Make brew visible in *this* script run.
      if [[ -x /opt/homebrew/bin/brew ]]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
      elif [[ -x /usr/local/bin/brew ]]; then
        eval "$(/usr/local/bin/brew shellenv)"
      fi
      ;;
    linux)
      log "Package manager"
      if [[ -z "$PKG_MGR" ]]; then
        fail "no supported package manager found (apt/dnf/pacman)"
      else
        ok "using $PKG_MGR"
      fi
      ;;
  esac
}

install_packages() {
  (( SKIP_BREW )) && return
  case "$OS" in
    macos)
      command -v brew &>/dev/null || { fail "brew not on PATH, skipping bundle"; return; }

      # Cache sudo upfront so cask installs that need to chmod or run pkg
      # installers don't fail half-way through with "a terminal is required
      # to read the password". Skipped silently in fully non-interactive runs.
      if (( ! SKIP_CASKS )) && [[ -t 0 ]] && ! sudo -n true 2>/dev/null; then
        log "brew bundle may need sudo for some casks — caching credentials"
        sudo -v || warn "sudo cache failed; some casks may need manual install"
      fi

      if (( SKIP_CASKS )); then
        # Filter out cask lines on the fly so we only install formulae.
        log "brew bundle (formulae only, --no-casks)"
        grep -v '^[[:space:]]*cask ' "$DOTFILES/Brewfile" \
          | brew bundle --file=- \
          || fail "brew bundle formulae (see output above)"
      else
        log "brew bundle (Brewfile)"
        brew bundle --file="$DOTFILES/Brewfile" \
          || fail "brew bundle (some entries failed; see output above)"
      fi
      if [[ -f "$DOTFILES/Brewfile.local" ]]; then
        log "brew bundle (Brewfile.local)"
        brew bundle --file="$DOTFILES/Brewfile.local" \
          || fail "brew bundle Brewfile.local"
      fi
      ;;
    linux)
      local list="$DOTFILES/linux/packages.$PKG_MGR.txt"
      if [[ ! -f "$list" ]]; then
        warn "no package list for $PKG_MGR at $list — skipping"
        return
      fi
      log "Installing packages via $PKG_MGR ($list)"
      case "$PKG_MGR" in
        apt)    sudo apt-get update && xargs -a "$list" sudo apt-get install -y ;;
        dnf)    xargs -a "$list" sudo dnf install -y ;;
        pacman) xargs -a "$list" sudo pacman -S --noconfirm --needed ;;
      esac || fail "$PKG_MGR install"
      ;;
  esac
}

# --- Bun (cross-platform, installs via bun.sh) -----------------------------
install_bun() {
  log "Bun"
  if command -v bun &>/dev/null || [[ -x "$HOME/.bun/bin/bun" ]]; then
    ok "already installed"
    return
  fi
  curl -fsSL https://bun.sh/install | bash || fail "Bun install"
}

# --- symlinks (OS-independent) ---------------------------------------------
DOTFILES_TO_LINK=(
  .aliases
  .bash_profile
  .bash_prompt
  .bashrc
  .curlrc
  .editorconfig
  .exports
  .functions
  .gitattributes
  .gitconfig
  .gvimrc
  .hgignore
  .hushlogin
  .inputrc
  .screenrc
  .tmux.conf
  .tmux-cheatsheet.md
  .vimrc
  .wgetrc
  .zprofile
  .zshrc
)

CLAUDE_SETTINGS_BACKED_UP=false
# One copy of settings.json, taken before the first of the three writers runs.
# Returns non-zero when the copy fails so the caller can stop: wire-hooks.py
# rebuilds the file from {} on a parse error, so writing without a backup is how
# a hand-edited settings.json disappears.
backup_claude_settings() {
  $CLAUDE_SETTINGS_BACKED_UP && return 0
  local s="$HOME/.claude/settings.json"
  if [[ ! -f "$s" ]]; then
    CLAUDE_SETTINGS_BACKED_UP=true
    return 0
  fi
  ensure_backup_dir
  cp "$s" "$BACKUP_DIR/claude-settings.json" || return 1
  CLAUDE_SETTINGS_BACKED_UP=true
}

link_file() {
  local src="$1" dst="$2"
  if [[ ! -e "$src" ]]; then warn "missing in repo: $src"; return; fi
  if [[ -L "$dst" && "$(readlink "$dst")" == "$src" ]]; then return; fi
  if [[ -e "$dst" || -L "$dst" ]]; then
    ensure_backup_dir
    # Key the backup on the destination path. Several links share a basename
    # (two AGENTS.md), so a basename key silently keeps only the last one.
    mv "$dst" "$BACKUP_DIR/$(printf '%s' "${dst#"$HOME"/}" | tr / -)" \
      || { fail "backup $dst"; return; }
  fi
  mkdir -p "$(dirname "$dst")"
  ln -s "$src" "$dst" || fail "symlink $dst"
}

symlink_dotfiles() {
  log "Linking dotfiles into \$HOME"
  for name in "${DOTFILES_TO_LINK[@]}"; do
    link_file "$DOTFILES/$name" "$HOME/$name"
  done
  ok "shell + tool dotfiles linked"
}

setup_ghostty() {
  log "Ghostty config"
  link_file "$DOTFILES/.config/ghostty/config" "$HOME/.config/ghostty/config"
  # Custom cursor shaders referenced by the config (relative `shaders/...`).
  link_file "$DOTFILES/.config/ghostty/shaders" "$HOME/.config/ghostty/shaders"
  ok "linked → ~/.config/ghostty/config (+ shaders)"
}

setup_bat() {
  log "bat config + Tokyo Night theme"
  link_file "$DOTFILES/.config/bat/config" "$HOME/.config/bat/config"
  link_file "$DOTFILES/.config/bat/themes" "$HOME/.config/bat/themes"
  # Themes only take effect after the cache is (re)built.
  command -v bat >/dev/null 2>&1 && bat cache --build >/dev/null 2>&1 \
    && ok "bat cache built" || warn "bat not installed yet — run 'bat cache --build' later"
}

setup_lazygit() {
  log "lazygit Tokyo Night theme"
  # macOS lazygit reads from ~/Library/Application Support, not XDG.
  link_file "$DOTFILES/.config/lazygit/config.yml" \
    "$HOME/Library/Application Support/lazygit/config.yml"
}

setup_cc_notify() {
  log "cc-notify config (agent notifications → Slack/Discord)"
  # Webhook URLs are secrets, so the real config is copied from the example and
  # filled in by hand; it is never tracked or symlinked.
  mkdir -p "$HOME/.config/cc-notify"
  local cfg="$HOME/.config/cc-notify/config"
  if [[ -f "$cfg" ]]; then
    ok "cc-notify config exists — leaving it"
  else
    cp "$DOTFILES/.config/cc-notify/config.example" "$cfg"
    chmod 600 "$cfg"
    ok "created $cfg — add your Slack and/or Discord webhook URL(s)"
  fi
}

setup_agent_slack() {
  log "agent-slack (Slack <-> Claude fleet bridge)"
  mkdir -p "$HOME/.config/agent-slack"
  local cfg="$HOME/.config/agent-slack/config"
  if [[ -f "$cfg" ]]; then
    ok "agent-slack config exists — leaving it"
  else
    cp "$DOTFILES/.config/agent-slack/config.example" "$cfg"; chmod 600 "$cfg"
    ok "created $cfg — add SLACK_BOT_TOKEN / SLACK_APP_TOKEN / SLACK_KUSH_CLAUDE_CHANNEL"
  fi
  # macOS LaunchAgent. The script is copied to ~/.local/bin (real copy) because
  # launchd cannot execute from ~/Documents (TCC). uv installs deps on first run.
  if [[ "$(uname -s)" == "Darwin" ]]; then
    mkdir -p "$HOME/.local/bin"
    cp "$DOTFILES/bin/agent-slack" "$HOME/.local/bin/agent-slack"; chmod +x "$HOME/.local/bin/agent-slack"
    local plist="$HOME/Library/LaunchAgents/com.kush.agent-slack-fleet.plist"
    sed "s#__HOME__#$HOME#g" \
      "$DOTFILES/.config/agent-slack/com.kush.agent-slack-fleet.plist" > "$plist"
    launchctl unload "$plist" 2>/dev/null
    # Only auto-load once real tokens exist, else KeepAlive crash-loops on a fresh box.
    if grep -Eq '^SLACK_BOT_TOKEN="xoxb-[0-9A-Za-z]{6}' "$cfg"; then
      launchctl load -w "$plist" 2>/dev/null && ok "agent-slack fleet LaunchAgent loaded"
    else
      warn "agent-slack: add tokens to $cfg, then: launchctl load -w $plist"
    fi
  fi
}

setup_starship() {
  log "Starship config"
  link_file "$DOTFILES/.config/starship.toml" "$HOME/.config/starship.toml"
}

setup_neovim() {
  log "Neovim (LazyVim)"
  # Link the entire ~/.config/nvim tree to the repo. lazy.nvim self-bootstraps
  # on first launch, so just having the config in place is enough.
  link_file "$DOTFILES/.config/nvim" "$HOME/.config/nvim"
  if command -v nvim >/dev/null 2>&1; then
    ok "nvim found: $(nvim --version | head -n1)"
  else
    warn "nvim not installed yet — first launch after brew bundle will bootstrap LazyVim"
  fi
}

setup_llm() {
  log "llm (terminal AI pipe)"
  if ! command -v llm >/dev/null 2>&1; then
    warn "llm not installed yet; will set up on next run after brew bundle"
    return
  fi
  # Anthropic plugin (idempotent — no-op if already present).
  if ! llm plugins 2>/dev/null | grep -q llm-anthropic; then
    llm install llm-anthropic >/dev/null 2>&1 || warn "llm install llm-anthropic failed"
  fi
  # Default model for bare `llm '...'` and the ai/explain helpers.
  # (llm-anthropic exposes the dotted alias claude-sonnet-4.6.)
  llm models default claude-sonnet-4.6 >/dev/null 2>&1 || true
  ok "llm ready (set ANTHROPIC_API_KEY in ~/.extra, or run: llm keys set anthropic)"
}

setup_zsh_tips() {
  log "zsh tips file"
  link_file "$DOTFILES/.config/zsh/tips.txt" "$HOME/.config/zsh/tips.txt"
}

setup_sesh() {
  log "sesh config"
  link_file "$DOTFILES/.config/sesh/sesh.toml" "$HOME/.config/sesh/sesh.toml"
}

setup_bin() {
  log "repo scripts → ~/bin"
  # ~/bin is on $PATH (see .zshrc). Symlink every file in the repo's bin/.
  [[ -d "$DOTFILES/bin" ]] || return 0
  mkdir -p "$HOME/bin"
  local f n=0
  for f in "$DOTFILES"/bin/*; do
    [[ -f "$f" ]] || continue
    [[ "$f" == *.test.zsh ]] && continue
    [[ -x "$f" ]] || continue
    link_file "$f" "$HOME/bin/$(basename "$f")"
    n=$((n + 1))
  done
  ok "linked $n script(s)"
}

setup_claude() {
  log "Claude Code (statusline, settings wiring, global CLAUDE.md)"
  # Hook scripts are NOT linked here. setup_agents runs first and links every one
  # of them from ~/.agents/claude-hooks, the single writable copy. Keeping a
  # second copy in this repo is what let require-smell-review drift back.
  mkdir -p "$HOME/.claude/hooks"
  link_file "$DOTFILES/claude/statusline.sh"                  "$HOME/.claude/statusline.sh"
  link_file "$DOTFILES/claude/CLAUDE.md"                      "$HOME/.claude/CLAUDE.md"
  # Retire the old notify-stop hook (superseded by cc-status.sh).
  [[ -L "$HOME/.claude/hooks/notify-stop.sh" ]] && rm -f "$HOME/.claude/hooks/notify-stop.sh"

  # settings.json is Claude-managed + machine-specific, so we don't symlink it —
  # wire-settings.py idempotently sets statusLine + the cc-status agent hooks,
  # preserving any other hooks. Back it up first.
  local s="$HOME/.claude/settings.json"
  if ! command -v python3 >/dev/null 2>&1; then
    warn "python3 missing — run claude/wire-settings.py against $s manually"
    return
  fi
  backup_claude_settings || { fail "backup claude settings — settings.json left untouched"; return; }
  # wire-settings.py and wire-handoff.py name hook paths. Without ~/.agents the
  # scripts do not exist, and a settings.json full of dead paths errors on every
  # event, so leave it alone and say why.
  if [[ ! -e "$HOME/.claude/hooks/cc-status.sh" ]]; then
    warn "hook scripts absent — clone ~/.agents, then re-run; settings.json left untouched"
    return
  fi
  python3 "$DOTFILES/claude/wire-settings.py" "$s" >/dev/null \
    && ok "settings.json: statusLine + agent-status hooks wired" \
    || fail "wire-settings.py"
  # Separately wire the token-threshold handoff hooks (Stop + SessionStart/clear),
  # idempotently and without clobbering the hooks wire-settings.py just added.
  python3 "$DOTFILES/claude/wire-handoff.py" "$s" >/dev/null \
    && ok "settings.json: handoff Stop + SessionStart(clear) hooks wired" \
    || fail "wire-handoff.py"
}

# Shared agent runtime. Canonical store is ~/.agents (Rogo-Technologies/kush-rogo-skills).
# Skills, the reviewer agent, Claude hook scripts, and the drift check live there.
# Vendor bundles (Cloudflare, Remotion) stay untracked in ~/.agents/skills.
setup_agents() {
  log "Agent runtime (~/.agents)"
  local agents="$HOME/.agents"
  local repo="git@github.com:Rogo-Technologies/kush-rogo-skills.git"
  if [[ ! -d "$agents/.git" && ! -d "$agents" ]]; then
    if command -v git >/dev/null 2>&1; then
      git clone "$repo" "$agents" \
        && ok "cloned kush-rogo-skills → ~/.agents" \
        || { fail "clone kush-rogo-skills"; return; }
    else
      fail "git missing — cannot clone ~/.agents"
      return
    fi
  elif [[ ! -d "$agents/.git" ]]; then
    warn "$agents exists without .git — clone $repo over it by hand if this is a fresh machine"
  fi

  mkdir -p "$HOME/.claude/skills" "$HOME/.codex/skills" "$HOME/.config/opencode/skills" \
    "$HOME/.grok/skills" "$HOME/.cursor/skills" "$HOME/.hermes/skills" \
    "$HOME/.gemini/skills" \
    "$HOME/.claude/agents" "$HOME/.codex/agents" "$HOME/.grok/agents" \
    "$HOME/.claude/hooks"

  # One global instructions file, read under every name each harness looks for.
  # Grok and Cursor are deliberately absent: Grok loads ~/.claude/CLAUDE.md through
  # Claude compat and scans ~/.cursor/ the same way, so a file in either place
  # would load the same rules twice. ~/.claude/AGENTS.md is absent for the same
  # reason: Claude Code loads it alongside ~/.claude/CLAUDE.md.
  [[ -L "$HOME/.claude/AGENTS.md" ]] && rm -f "$HOME/.claude/AGENTS.md"
  link_file "$DOTFILES/claude/CLAUDE.md" "$HOME/.codex/AGENTS.md"
  link_file "$DOTFILES/claude/CLAUDE.md" "$HOME/.config/opencode/AGENTS.md"
  link_file "$DOTFILES/claude/CLAUDE.md" "$HOME/.gemini/GEMINI.md"
  link_file "$DOTFILES/claude/forbidden.md" "$HOME/.claude/forbidden.md"

  if [[ -x "$agents/bin/sync-skills.sh" ]]; then
    "$agents/bin/sync-skills.sh" --apply \
      && ok "skills fanned out to claude/codex/opencode/grok/cursor/hermes/gemini" \
      || fail "sync-skills.sh"
  else
    warn "no $agents/bin/sync-skills.sh — pull kush-rogo-skills"
  fi

  if command -v python3 >/dev/null 2>&1 && [[ -f "$agents/bin/render-codex-agent.py" ]]; then
    python3 "$agents/bin/render-codex-agent.py" --apply \
      && ok "reviewer linked (Claude/Grok) + Codex toml generated" \
      || fail "render-codex-agent.py"
  fi

  if command -v python3 >/dev/null 2>&1 && [[ -f "$agents/bin/wire-hooks.py" ]]; then
    backup_claude_settings || { fail "backup claude settings — skipping wire-hooks.py"; return; }
    python3 "$agents/bin/wire-hooks.py" --apply \
      && ok "claude-hooks linked + smell-review/deny-view-edits wired" \
      || fail "wire-hooks.py"
  fi

  if [[ -x "$agents/bin/drift-check.sh" ]]; then
    "$agents/bin/drift-check.sh" \
      && ok "drift-check clean" \
      || warn "drift-check reported copies that are not symlinks"
  fi
}

# AI personas: heavy tool suites kept OUT of the default agent prompt and loaded
# on demand via launchers (ct/cxt/ot in .zshrc). Single source of truth lives in
# personas/<name>/; symlinked into each tool's expected location.
setup_personas() {
  log "AI personas (on-demand tool suites)"
  local p="$DOTFILES/personas/travel"
  link_file "$p/travel-hacker"     "$HOME/.claude/personas/travel-hacker"
  link_file "$p/claude.mcp.json"   "$HOME/.claude/personas/travel.mcp.json"
  link_file "$p/codex.config.toml" "$HOME/.codex/travel.config.toml"
  link_file "$p/opencode.json"     "$HOME/.config/opencode/travel.json"
  ok "travel persona linked → claude/codex/opencode (launch: ct / cxt / ot)"
}

setup_brain() {
  # The second-brain repo (separate from dotfiles) owns its own hook symlinks +
  # settings wiring via wire-brain-settings.py: SessionStart knowledge-index inject,
  # SessionEnd capture, PostToolUse(Read) usage logging, MCP recall. Run it if the
  # repo is present so a fresh laptop gets the brain hooks too. Optional by design —
  # a machine without the vault repo just skips it.
  local brain="$HOME/Documents/second-brain"
  log "Second brain (knowledge-index + capture hooks)"
  if [[ ! -f "$brain/wire-brain-settings.py" ]]; then
    warn "no $brain — clone kushrp/second-brain to enable brain hooks; skipping"
    return
  fi
  command -v python3 >/dev/null 2>&1 || { warn "python3 missing — skipping brain wiring"; return; }
  python3 "$brain/wire-brain-settings.py" >/dev/null \
    && ok "second-brain hooks symlinked + wired (index, capture, usage log)" \
    || fail "wire-brain-settings.py"
  # Periodic self-healing/synthesis jobs (launchd) are opt-in — they touch the vault
  # and assume connectors. Enable on a primary machine with:
  #   python3 ~/Documents/second-brain/install-schedule.py
}

setup_tmux() {
  log "tmux + tpm (plugin manager)"
  local tpm_dir="$HOME/.tmux/plugins/tpm"
  if [[ ! -d "$tpm_dir" ]]; then
    git clone --depth 1 https://github.com/tmux-plugins/tpm "$tpm_dir" >/dev/null 2>&1 \
      || { fail "clone tpm"; return; }
  fi
  if command -v tmux >/dev/null 2>&1; then
    # Headless install of the plugins listed in ~/.tmux.conf. Needs a server,
    # not an attached client.
    tmux start-server 2>/dev/null
    tmux source-file "$HOME/.tmux.conf" 2>/dev/null || true
    "$tpm_dir/bin/install_plugins" >/dev/null 2>&1 || warn "tpm install_plugins returned non-zero"
    ok "tmux plugins installed (prefix C-a, then I to reinstall / U to update)"
  else
    warn "tmux not installed yet — re-run after brew bundle"
  fi
}

setup_atuin() {
  log "atuin config"
  # atuin writes a default config on first run. Back it up and replace with
  # ours (which disables the startup network update-check).
  link_file "$DOTFILES/.config/atuin/config.toml" "$HOME/.config/atuin/config.toml"
}

setup_precommit() {
  log "pre-commit hooks"
  if ! command -v pre-commit >/dev/null 2>&1; then
    warn "pre-commit not installed yet; will activate on next install.sh after brew bundle"
    return
  fi
  if [[ ! -d "$DOTFILES/.git" ]]; then
    warn "dotfiles dir is not a git repo, skipping pre-commit install"
    return
  fi
  # `pre-commit install` writes .git/hooks/pre-commit (and commit-msg per
  # default_install_hook_types in .pre-commit-config.yaml). Idempotent.
  ( cd "$DOTFILES" && pre-commit install --install-hooks >/dev/null 2>&1 ) \
    || fail "pre-commit install"
  ok "pre-commit hooks active in $DOTFILES"
}

setup_mise_default_node() {
  log "mise — default node + idiomatic version files"
  if ! command -v mise >/dev/null 2>&1; then
    warn "mise not installed yet; skipping"
    return
  fi

  # Opt in to .nvmrc / .python-version / .ruby-version / .go-version /
  # .terraform-version reading. By default mise only reads .tool-versions
  # and .mise.toml, which silently breaks repos that ship .nvmrc.
  if ! mise settings set idiomatic_version_file_enable_tools \
       "node,python,ruby,go,terraform" 2>&1 | grep -v '^$'; then
    warn "mise settings set failed (above)"
  fi

  # mise refuses to load config files it hasn't been told to trust. Trust
  # our global config explicitly so install.sh and shell init don't get a
  # "Config files not trusted" prompt on a fresh laptop.
  mkdir -p "$HOME/.config/mise"
  mise trust "$HOME/.config/mise/config.toml" >/dev/null 2>&1 || true

  # Global default node = LTS. Per-repo .nvmrc / .tool-versions override.
  # Don't suppress errors — if this fails, the user needs to see why.
  if mise use --global "node@lts"; then
    ok "mise: node@$(mise current node 2>/dev/null | head -n1 || echo '?')"
  else
    fail "mise use --global node@lts (see error above)"
  fi
}


setup_fzf_keybindings() {
  # fzf ships shell integration but it's not auto-installed. Wire it up
  # non-interactively (no prompts, no changes to .zshrc — .zshrc sources
  # the integration files directly).
  log "fzf shell integration"
  local fzf_install
  if command -v brew >/dev/null 2>&1; then
    fzf_install="$(brew --prefix)/opt/fzf/install"
  fi
  if [[ -x "$fzf_install" ]]; then
    "$fzf_install" --all --no-bash --no-fish --no-update-rc --xdg >/dev/null \
      || warn "fzf install script returned non-zero (usually harmless)"
    ok "fzf integration ready"
  else
    warn "fzf install script not found; brew bundle may not have completed"
  fi
}

ensure_vim_dirs() {
  # ~/.vim/{backups,swaps,undo} must be real, writable dirs (vim writes here).
  # ~/.vim/{colors,syntax} ship in the repo; symlink them so `.vimrc` can
  # `colorscheme solarized` etc. without a separate plugin manager.
  mkdir -p "$HOME/.vim/backups" "$HOME/.vim/swaps" "$HOME/.vim/undo"
  link_file "$DOTFILES/.vim/colors" "$HOME/.vim/colors"
  link_file "$DOTFILES/.vim/syntax" "$HOME/.vim/syntax"
}

setup_extra() {
  # shellcheck disable=SC2088  # tilde is display-only; path resolution uses $HOME below
  log '~/.extra (secrets, identity)'
  if [[ -f "$HOME/.extra" ]]; then
    ok "already exists, leaving alone"
    return
  fi
  cp "$DOTFILES/.extra.example" "$HOME/.extra" || { fail "seed ~/.extra"; return; }
  chmod 600 "$HOME/.extra"
  warn "created from template — edit it to set git identity + tokens:"
  warn "    \$EDITOR ~/.extra"
}

set_default_shell() {
  log "Default shell"
  if [[ "${SHELL:-}" == *zsh* ]]; then
    ok "already zsh ($SHELL)"
    return
  fi
  local target
  case "$OS" in
    macos) target="/bin/zsh" ;;
    linux) target="$(command -v zsh || true)" ;;
  esac
  if [[ -z "$target" || ! -x "$target" ]]; then
    warn "zsh not found, skipping chsh"
    return
  fi
  if ! grep -q "^${target}$" /etc/shells 2>/dev/null; then
    warn "$target not listed in /etc/shells; skipping chsh"
    return
  fi
  chsh -s "$target" || fail "chsh -s $target"
}

# --- OS-specific defaults --------------------------------------------------
apply_os_defaults() {
  (( SKIP_MACOS )) && { warn "skipping OS defaults — pass --with-macos to apply on macOS"; return; }
  case "$OS" in
    macos)
      log ".macos (system defaults)"
      if (( ! ASSUME_YES )); then
        read -rp "  Apply .macos system defaults? Some require a reboot. (y/N) " reply
        [[ "$reply" =~ ^[Yy]$ ]] || { warn "skipped"; return; }
      fi
      bash "$DOTFILES/.macos" || fail ".macos"
      ;;
    linux)
      warn "no OS defaults script for Linux yet"
      ;;
  esac
}

# --- verification ----------------------------------------------------------
verify_stack() {
  log "Verifying stack"
  local -a needed=(
    zsh git gh brew bun nvim tmux
    starship zoxide fzf rg fd bat eza
    mise direnv atuin lazygit delta llm
    navi tldr sesh terminal-notifier
    pre-commit gitleaks
  )
  for cmd in "${needed[@]}"; do
    if command -v "$cmd" >/dev/null 2>&1; then
      ok "$cmd → $(command -v "$cmd")"
    else
      warn "$cmd missing"
    fi
  done

  # Ghostty config sanity check (if ghostty is installed).
  if command -v ghostty >/dev/null 2>&1; then
    if ghostty +validate-config --config-file="$HOME/.config/ghostty/config" >/dev/null 2>&1; then
      ok "ghostty config valid"
    else
      fail "ghostty +validate-config"
    fi
  fi

  # Neovim headless smoke test: load init.lua without errors.
  if command -v nvim >/dev/null 2>&1; then
    if nvim --headless '+qall' >/dev/null 2>&1; then
      ok "nvim launches cleanly"
    else
      warn "nvim returned non-zero on headless launch (likely first-run plugin install)"
    fi
  fi
}

# --- summary ---------------------------------------------------------------
summary() {
  echo
  if (( ${#FAILURES[@]} == 0 )); then
    printf '\033[1;32m==> All steps succeeded.\033[0m\n'
  else
    printf '\033[1;31m==> Completed with %d failure(s):\033[0m\n' "${#FAILURES[@]}"
    for f in "${FAILURES[@]}"; do printf '    - %s\n' "$f"; done
  fi
  [[ -d "$BACKUP_DIR" ]] && printf '    backups: %s\n' "$BACKUP_DIR"

  cat <<'EOF'

Next:
  1. Open a new terminal (or `exec zsh -l`) so the new shell config loads.
  2. Edit ~/.extra to set git identity + API tokens (it is gitignored).
  3. Sign into gh:  gh auth login
  4. (macOS) Launch Ghostty — it will pick up ~/.config/ghostty/config.
  5. (Optional) Re-run with --with-macos to apply ~/.macos defaults.
EOF
}

main() {
  detect_os
  preflight
  install_package_manager
  install_packages
  install_bun
  ensure_vim_dirs
  symlink_dotfiles
  setup_ghostty
  setup_starship
  setup_neovim
  setup_bin
  setup_tmux
  setup_sesh
  setup_bat
  setup_lazygit
  setup_cc_notify
  setup_agent_slack
  setup_llm
  setup_zsh_tips
  setup_agents
  setup_claude
  setup_personas
  setup_brain
  setup_atuin
  setup_precommit
  setup_fzf_keybindings
  setup_mise_default_node
  setup_extra
  set_default_shell
  apply_os_defaults
  verify_stack
  summary
}

main "$@"
