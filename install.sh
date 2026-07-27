#!/bin/sh
# AgentEye collector installer.
#
#   curl -fsSL https://raw.githubusercontent.com/FailproofAI/agenteye-collector/main/install.sh | sh
#
# Downloads the right binary for your OS/arch from the public GitHub Releases,
# verifies its SHA-256 checksum, installs it on your PATH, and — if you pass a URL
# and key — installs it as a background service. Tokenless.
#
# Session capture is off until you turn it on per source: --codex-enabled,
# --openclaw-enabled, --hermes-enabled. Combine as many as you run.
#
# Configure via flags or env vars:
#   curl -fsSL <url> | sh -s -- --key sk-… --codex-enabled --hermes-enabled
#   curl -fsSL <url> | AGENTEYE_URL=… AGENTEYE_KEY=… sh
set -eu

REPO="FailproofAI/agenteye-collector"
BIN="agenteye-collector"

# Defined before the argument loop below, which calls err() on an unknown flag.
err() { echo "error: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
dl() { # dl <url> <out>
  # Name the URL on failure. Both downloaders are quiet by design (-s / -q), so an
  # unhandled 404 would otherwise abort under `set -e` with no output at all — the
  # user sees "downloading …" and then nothing.
  if have curl; then curl -fsSL "$1" -o "$2" || err "download failed: $1"
  elif have wget; then wget -qO "$2" "$1" || err "download failed: $1"
  else err "need curl or wget to download"; fi
}

URL="${AGENTEYE_URL:-}"
KEY="${AGENTEYE_KEY:-}"
VERSION="${AGENTEYE_COLLECTOR_VERSION:-}"
CHANNEL=stable
CODEX=""
OPENCLAW=""
HERMES=""
OPENCLAW_OPTS=""
SYSTEM=""
while [ $# -gt 0 ]; do
  case "$1" in
    --url) URL="$2"; shift 2 ;;
    --url=*) URL="${1#*=}"; shift ;;
    --key) KEY="$2"; shift 2 ;;
    --key=*) KEY="${1#*=}"; shift ;;
    --version) VERSION="$2"; shift 2 ;;
    --version=*) VERSION="${1#*=}"; shift ;;
    --beta) CHANNEL=beta; shift ;;
    # One branch per capture source. These are a hand-kept mirror of the binary's
    # own flags — the collector growing a source does NOT update this file, so add
    # a branch here in the same change, and mirror it into the README's flag list.
    --codex-enabled | --codex) CODEX="--codex-enabled"; shift ;;
    --openclaw-enabled | --openclaw) OPENCLAW="--openclaw-enabled"; shift ;;
    --hermes-enabled | --hermes) HERMES="--hermes-enabled"; shift ;;
    # OpenClaw tuning. Only needed when OpenClaw does not write where it usually does
    # (its runtime log lives in /tmp, which container deployments do not mount out).
    --openclaw-log-dir) OPENCLAW_OPTS="$OPENCLAW_OPTS --openclaw-log-dir $2"; shift 2 ;;
    --openclaw-log-dir=*) OPENCLAW_OPTS="$OPENCLAW_OPTS --openclaw-log-dir ${1#*=}"; shift ;;
    --openclaw-state-dir) OPENCLAW_OPTS="$OPENCLAW_OPTS --openclaw-home $2"; shift 2 ;;
    --openclaw-state-dir=*) OPENCLAW_OPTS="$OPENCLAW_OPTS --openclaw-home ${1#*=}"; shift ;;
    --no-openclaw-gateway-log) OPENCLAW_OPTS="$OPENCLAW_OPTS --openclaw-gateway-log-enabled false"; shift ;;
    --openclaw-single-agent) OPENCLAW_OPTS="$OPENCLAW_OPTS --openclaw-agent-id-from-path false"; shift ;;
    --system) SYSTEM="--system"; shift ;;
    # Unknown flags are FATAL, not a warning. This branch used to warn and continue,
    # which made the missing --openclaw-enabled / --hermes-enabled branches above
    # invisible: the README documented both, passing either printed one line into a
    # `curl | sh` pipeline nobody reads, the service installed with the source OFF,
    # and the installer still exited 0. Failing closed turns the next missed flag
    # into a loud error instead of silent non-capture.
    *) err "unknown option '$1'. Supported: --url --key --version --beta --codex-enabled --openclaw-enabled --hermes-enabled --openclaw-state-dir --openclaw-log-dir --no-openclaw-gateway-log --openclaw-single-agent --system" ;;
  esac
done

# --- detect os/arch (must match the release asset names) ---
os=$(uname -s)
arch=$(uname -m)
case "$os" in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *) err "unsupported OS '$os'. On Windows, download the .exe from https://github.com/$REPO/releases and run it under Task Scheduler." ;;
esac
case "$arch" in
  x86_64 | amd64) arch=x86_64 ;;
  arm64 | aarch64) arch=arm64 ;;
  *) err "unsupported architecture '$arch'" ;;
esac
asset="${BIN}-${os}-${arch}"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM

# --- resolve version (channel, or pinned) ---
#
# Read the channel pointers from versions.json rather than the GitHub API's
# releases/latest. That endpoint EXCLUDES pre-releases, so on a repo publishing only
# betas it 404s and this installer would die with no usable version. It is also rate
# limited to 60 requests/hour per IP, which a fleet behind one NAT would exhaust.
# raw.githubusercontent.com has neither problem (it does cache for a few minutes).
#
# Extract one channel's tag: strip all whitespace so the JSON is one line, isolate the
# channel's object, then pull its tag. A null channel has no {...} and yields "".
manifest_tag() { # manifest_tag <file> <channel>
  tr -d '\n\r\t ' < "$1" \
    | sed -n "s/.*\"$2\":{\([^}]*\)}.*/\1/p" \
    | sed -n 's/.*"tag":"\([^"]*\)".*/\1/p'
}

if [ -n "$VERSION" ]; then
  case "$VERSION" in v*) tag="$VERSION" ;; *) tag="v$VERSION" ;; esac
else
  dl "https://raw.githubusercontent.com/$REPO/main/versions.json" "$tmp/versions.json"
  tag=$(manifest_tag "$tmp/versions.json" "$CHANNEL")

  # Nothing promoted to stable yet is an expected state, not a broken install: fall back
  # to beta so `curl | sh` works, but say so, and point at the matching update command —
  # otherwise the user lands on a pre-release whose `update` (stable by default) would
  # then report nothing to do, forever.
  if [ -z "$tag" ] && [ "$CHANNEL" = stable ]; then
    tag=$(manifest_tag "$tmp/versions.json" beta)
    if [ -n "$tag" ]; then
      CHANNEL=beta
      echo "note: no stable release published yet — installing the current beta ($tag)."
      echo "      keep it current with:  agenteye-collector update --beta"
    fi
  fi
  [ -n "$tag" ] || err "could not resolve a $CHANNEL release from versions.json"
fi
base="https://github.com/$REPO/releases/download/$tag"

# --- download + verify ---
echo "downloading $asset ($tag) …"
dl "$base/$asset" "$tmp/$asset"
dl "$base/SHA256SUMS" "$tmp/SHA256SUMS"

echo "verifying checksum …"
# Match the asset name exactly. A substring match would let a shorter name pick up a
# longer one's hash (e.g. `…-windows-x86_64` matching `…-windows-x86_64.exe`).
# The `*` prefix is sha256sum's binary-mode marker.
want=$(awk -v a="$asset" '{ n = $2; sub(/^\*/, "", n); if (n == a) { print $1; exit } }' "$tmp/SHA256SUMS")
[ -n "$want" ] || err "no checksum for $asset in SHA256SUMS"
if have sha256sum; then got=$(sha256sum "$tmp/$asset" | awk '{print $1}')
elif have shasum; then got=$(shasum -a 256 "$tmp/$asset" | awk '{print $1}')
else err "need sha256sum or shasum to verify the download"; fi
[ "$want" = "$got" ] || err "checksum mismatch for $asset (expected $want, got $got)"

# --- install onto PATH ---
chmod +x "$tmp/$asset"

# Install into a user-writable dir on PATH. Used both when we never had privileges and as
# the fallback when a sudo install fails, so the two paths can't drift.
install_user_local() {
  dest="$HOME/.local/bin"
  mkdir -p "$dest"
  mv "$tmp/$asset" "$dest/$BIN"
  case ":$PATH:" in
    *":$dest:"*) : ;;
    *) echo "note: add $dest to your PATH (e.g. export PATH=\"$dest:\$PATH\")" ;;
  esac
}

dest=/usr/local/bin
# Only elevate with sudo when it can actually succeed: passwordless sudo, or a
# controlling terminal to prompt on. In a non-interactive `curl | sh` (CI, no tty)
# fall back to a user-writable dir instead of failing on a sudo password prompt.
if [ -w "$dest" ]; then
  mv "$tmp/$asset" "$dest/$BIN"
elif have sudo && { : </dev/tty; } 2>/dev/null; then
  # A controlling terminal exists, so sudo can prompt for a password — but the prompt can
  # still fail (wrong password, requiretty, sudoers disallows), and `set -e` would abort
  # the whole install on that. Fall back to the user-writable dir instead of leaving the
  # user with nothing installed.
  echo "installing to $dest (sudo) …"
  if ! sudo mv "$tmp/$asset" "$dest/$BIN"; then
    echo "note: sudo install failed; falling back to a user-writable dir."
    install_user_local
  fi
else
  install_user_local
fi
echo "installed $BIN $tag to $dest/$BIN"

# --- optionally configure + start the service ---
# The URL defaults to the hosted ingest endpoint, so a key alone is enough to start
# shipping events; pass --url only to point at a different (e.g. self-hosted) server.
if [ -n "$KEY" ]; then
  echo "setting up the background service …"
  url_arg=""
  [ -n "$URL" ] && url_arg="--url $URL"
  # word-split is intentional: each of these is either empty or one whole flag
  # ("--url <url>", "--codex-enabled", …), so an empty one must vanish entirely
  # rather than become an empty argument.
  # shellcheck disable=SC2086
  "$dest/$BIN" service install $url_arg --key "$KEY" $CODEX $OPENCLAW $OPENCLAW_OPTS $HERMES $SYSTEM
  if [ -z "$CODEX$OPENCLAW$HERMES" ]; then
    echo "note: no session capture enabled — the service will ship spooled events only."
    echo "      re-run with --codex-enabled, --openclaw-enabled and/or --hermes-enabled to capture sessions."
  fi
  echo "done — verify with:  $BIN health"
else
  cat <<EOF

Installed. To start capturing your local coding-agent sessions, set up the service with
your key (events go to the hosted endpoint by default — add --url to point at your own
server), enabling each agent you run:

  $BIN service install --key <YOUR_EVENTS_ADD_KEY> --codex-enabled --openclaw-enabled --hermes-enabled

That is one command — drop the flags for agents you do not run. Re-running it replaces the
previous configuration rather than adding to it.

Then verify with:  $BIN health
Update later with:  $BIN update
EOF
fi
