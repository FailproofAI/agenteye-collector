#!/bin/sh
# AgentEye collector installer.
#
#   curl -fsSL https://raw.githubusercontent.com/FailproofAI/agenteye-collector/main/install.sh | sh
#
# Downloads the right binary for your OS/arch from the public GitHub Releases,
# verifies its SHA-256 checksum, installs it on your PATH, and — if you pass a URL
# and key — installs it as a background service. Tokenless.
#
# Configure via flags or env vars:
#   curl -fsSL <url> | sh -s -- --url https://ingest.example.com/events --key sk-… --codex-enabled
#   curl -fsSL <url> | AGENTEYE_URL=… AGENTEYE_KEY=… sh
set -eu

REPO="FailproofAI/agenteye-collector"
BIN="agenteye-collector"

URL="${AGENTEYE_URL:-}"
KEY="${AGENTEYE_KEY:-}"
VERSION="${AGENTEYE_COLLECTOR_VERSION:-}"
CODEX=""
SYSTEM=""
while [ $# -gt 0 ]; do
  case "$1" in
    --url) URL="$2"; shift 2 ;;
    --url=*) URL="${1#*=}"; shift ;;
    --key) KEY="$2"; shift 2 ;;
    --key=*) KEY="${1#*=}"; shift ;;
    --version) VERSION="$2"; shift 2 ;;
    --version=*) VERSION="${1#*=}"; shift ;;
    --codex-enabled | --codex) CODEX="--codex-enabled"; shift ;;
    --system) SYSTEM="--system"; shift ;;
    *) echo "warning: ignoring unknown arg '$1'" >&2; shift ;;
  esac
done

err() { echo "error: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
dl() { # dl <url> <out>
  if have curl; then curl -fsSL "$1" -o "$2"
  elif have wget; then wget -qO "$2" "$1"
  else err "need curl or wget to download"; fi
}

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

# --- resolve version (latest, or pinned) ---
if [ -z "$VERSION" ]; then
  dl "https://api.github.com/repos/$REPO/releases/latest" "$tmp/rel.json"
  tag=$(grep -m1 '"tag_name"' "$tmp/rel.json" | sed -E 's/.*"tag_name":[[:space:]]*"([^"]+)".*/\1/')
  [ -n "$tag" ] || err "could not resolve the latest version"
else
  case "$VERSION" in v*) tag="$VERSION" ;; *) tag="v$VERSION" ;; esac
fi
base="https://github.com/$REPO/releases/download/$tag"

# --- download + verify ---
echo "downloading $asset ($tag) …"
dl "$base/$asset" "$tmp/$asset"
dl "$base/SHA256SUMS" "$tmp/SHA256SUMS"

echo "verifying checksum …"
want=$(awk -v a="$asset" 'index($0, a) { print $1; exit }' "$tmp/SHA256SUMS")
[ -n "$want" ] || err "no checksum for $asset in SHA256SUMS"
if have sha256sum; then got=$(sha256sum "$tmp/$asset" | awk '{print $1}')
elif have shasum; then got=$(shasum -a 256 "$tmp/$asset" | awk '{print $1}')
else err "need sha256sum or shasum to verify the download"; fi
[ "$want" = "$got" ] || err "checksum mismatch for $asset (expected $want, got $got)"

# --- install onto PATH ---
chmod +x "$tmp/$asset"
dest=/usr/local/bin
# Only elevate with sudo when it can actually succeed: passwordless sudo, or a
# controlling terminal to prompt on. In a non-interactive `curl | sh` (CI, no tty)
# fall back to a user-writable dir instead of failing on a sudo password prompt.
if [ -w "$dest" ]; then
  mv "$tmp/$asset" "$dest/$BIN"
elif have sudo && { : </dev/tty; } 2>/dev/null; then
  # A controlling terminal exists, so sudo can prompt for a password.
  echo "installing to $dest (sudo) …"
  sudo mv "$tmp/$asset" "$dest/$BIN"
else
  dest="$HOME/.local/bin"
  mkdir -p "$dest"
  mv "$tmp/$asset" "$dest/$BIN"
  case ":$PATH:" in
    *":$dest:"*) : ;;
    *) echo "note: add $dest to your PATH (e.g. export PATH=\"$dest:\$PATH\")" ;;
  esac
fi
echo "installed $BIN $tag to $dest/$BIN"

# --- optionally configure + start the service ---
if [ -n "$URL" ] && [ -n "$KEY" ]; then
  echo "setting up the background service …"
  "$dest/$BIN" service install --url "$URL" --key "$KEY" $CODEX $SYSTEM
  echo "done — verify with:  $BIN health"
else
  cat <<EOF

Installed. To start capturing your local Codex sessions, set up the service:

  $BIN service install --url <YOUR_AGENTEYE_URL> --key <YOUR_EVENTS_ADD_KEY> --codex-enabled

Then verify with:  $BIN health
Update later with:  $BIN update
EOF
fi
