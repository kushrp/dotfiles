typeset -U path PATH
path=("$HOME/bin" "$HOME/.local/bin" "$HOME/.grok/bin" "$HOME/.bun/bin"
      "$HOME/.local/share/mise/shims" /opt/homebrew/bin /usr/local/bin $path)

# Load the Bun package token from the macOS login Keychain for all shells.
# GitHub CLI uses its own saved credential. Store/update the package token with:
#   security add-generic-password -U -a "$USER" -s gh-token -w
__gh_token="$(security find-generic-password -a "$USER" -s gh-token -w 2>/dev/null)"
# GITHUB_AUTH_TOKEN is what bun reads for the @rogo-technologies npm registry
# (see ask-rogo bunfig.toml). The PAT must include the read:packages scope.
[ -n "$__gh_token" ] && export GITHUB_AUTH_TOKEN="$__gh_token"
unset __gh_token

# Personal GitHub account (kushrp). Its token lives in a SEPARATE Keychain slot so
# it never clobbers the work package token. Store/update it (paste at the hidden
# prompt) with:
#   security add-generic-password -U -a "$USER" -s gh-token-kushrp -w
# Then use `ghk ...` exactly like `gh ...` for anything under the kushrp account
# (e.g. `ghk repo create kushrp/second-brain --private`). git push needs no token:
# the github-kushrp SSH alias already authenticates as kushrp.
ghk() { GH_TOKEN="$(security find-generic-password -a "$USER" -s gh-token-kushrp -w 2>/dev/null)" gh "$@"; }

# Silence zoxide's doctor "possible configuration issue" warning in ALL shells,
# incl. non-interactive/agent shells that source .zshenv but not the interactive
# .zshrc (where it was previously set). Known false-positive from several tools
# registering precmd/chpwd hooks — see .zshrc §6.
export _ZO_DOCTOR=0

# Snowflake SSO (externalbrowser) logins open in the background and their leftover
# tabs close themselves. Other URLs open normally. The script is local to the Mac mini.
[ -x "$HOME/.local/bin/snowflake-sso-browser" ] && export BROWSER="$HOME/.local/bin/snowflake-sso-browser"

# Zscaler inspects auth.openai.com; /etc/zshenv bundle lacks its root. Codex prefers this over SSL_CERT_FILE.
[[ -r "$HOME/.config/codex-ca/ca.pem" ]] && export CODEX_CA_CERTIFICATE="$HOME/.config/codex-ca/ca.pem"

# gcloud: its 3.14 virtenv lacks ssl.PROTOCOL_TLSv1; pin a Python with a working ssl module
# that this Mac has (the two Macs have different versions).
for p in /opt/homebrew/bin/python3.{12,13}; do
  [ -x "$p" ] && export CLOUDSDK_PYTHON="$p" && break
done
unset p
