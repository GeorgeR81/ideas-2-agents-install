#!/bin/bash
# Installs a package bought with a licence key. The buyer pastes one line into
# Terminal:
#
#   /bin/bash -c "$(curl -fsSL <the public address of this file>)"
#
# It checks the Mac, asks for the licence key, registers this Mac against the
# key (a second Mac is refused), fetches the package for that key, unpacks it
# into a folder the buyer names and starts Claude Code there to follow
# INSTALL.md.
#
# This file is public and holds nothing worth stealing: the package itself is
# only handed over by the key check, for a good key on its registered Mac.
#
# The key is never printed, never put on a command line and never written
# anywhere but ~/.claude/<name>-<package>-licence.json (readable by this user
# only), where the update script reads it.

set -u

NAME="ideas-2-agents"
KEY_CHECK="https://key-check.byblosopher.workers.dev"

# A stand-in key check on this machine, for testing only.
if [ -n "${KEY_CHECK_URL:-}" ]; then
  KEY_CHECK="$KEY_CHECK_URL"
fi

say() { printf '%s\n' "$*"; }
stop() {
  say ""
  say "STOPPED: $*"
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
  exit 1
}

case "$KEY_CHECK" in
  *REPLACE-ME*) stop "this copy of the installer has not been set up by the seller yet. Contact the seller." ;;
  https://*) PROTO="=https" ;;
  http://127.0.0.1:*|http://localhost:*) PROTO="=http" ;;
  *) stop "the download address in this installer is not a secure (https) address." ;;
esac
case "$KEY_CHECK" in
  *[!A-Za-z0-9.:/_-]*) stop "the download address in this installer is not a plain web address." ;;
esac

# Where answers come from: the terminal, even when this script arrived on a pipe.
if [ -t 0 ]; then
  IN=/dev/stdin
elif ( : </dev/tty ) 2>/dev/null; then
  IN=/dev/tty
else
  IN=/dev/stdin
fi

say "Installing $NAME."
say ""
say "Checking this Mac:"

# ---------------------------------------------------------------- 1. the Mac

[ "$(uname -s 2>/dev/null)" = "Darwin" ] || stop "this package runs on macOS only."

MISSING=0
missing() {
  say "  MISSING: $1"
  say "    Fix: $2"
  MISSING=$((MISSING + 1))
}

tools_there() { xcode-select -p >/dev/null 2>&1; }
# On a new Mac, /usr/bin/python3 and /usr/bin/git exist but only offer to
# install Apple's command line tools.
usable() {
  local where
  where=$(command -v "$1" 2>/dev/null) || return 1
  case "$where" in
    /usr/bin/*) tools_there || return 1 ;;
  esac
  return 0
}

# "3.11" is at least "3.9"?
at_least() {
  local have_major have_minor need_major need_minor
  have_major=${1%%.*}; have_minor=${1#*.}
  need_major=${2%%.*}; need_minor=${2#*.}
  [ "$have_major" -gt "$need_major" ] && return 0
  [ "$have_major" -eq "$need_major" ] && [ "$have_minor" -ge "$need_minor" ]
}

python_fix() {
  if command -v brew >/dev/null 2>&1; then
    say "brew install python"
  else
    say "/bin/bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\"   then, in a new Terminal window: brew install python"
  fi
}

PYVER=""
if usable python3; then
  PYVER=$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null)
  case "$PYVER" in
    [0-9]*.[0-9]*) ;;
    *) PYVER="" ;;
  esac
fi
if [ -z "$PYVER" ]; then
  missing "Python 3" "xcode-select --install"
elif ! at_least "$PYVER" "3.9"; then
  missing "Python 3.9 or newer (this Mac has $PYVER)" "$(python_fix)"
else
  say "  ok: Python $PYVER"
fi

if usable git; then
  say "  ok: git"
else
  missing "git" "xcode-select --install"
fi

if command -v claude >/dev/null 2>&1; then
  say "  ok: Claude Code"
else
  missing "Claude Code" "curl -fsSL https://claude.ai/install.sh | bash"
fi

if [ "$MISSING" -gt 0 ]; then
  stop "fix each line above, open a new Terminal window, then paste the install command again."
fi

UUID=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/IOPlatformUUID/ {print $4; exit}')
[ -n "$UUID" ] || stop "could not read this Mac's hardware id, which the licence is registered against."
MACHINE=$(printf '%s' "$NAME:$UUID" | shasum -a 256 | awk '{print $1}')

TMP=$(mktemp -d) || stop "could not make a temporary folder."

# ---------------------------------------------------------------- 2. the key

say ""
say "Paste your licence key (it is in your purchase email) and press Return."
say "The key is not shown as you paste it."
KEY=""
read -r -s KEY <"$IN" || true
say ""
KEY=$(printf '%s' "$KEY" | tr -d '[:space:]')
[ -n "$KEY" ] || stop "no key was pasted."
case "$KEY" in
  *[!A-Za-z0-9_-]*) stop "that does not look like a licence key. Copy it again from your purchase email." ;;
esac
[ "${#KEY}" -ge 8 ] && [ "${#KEY}" -le 128 ] || stop "that does not look like a licence key. Copy it again from your purchase email."

# The key travels only in the body of a request, never on a command line.
request() {   # $1 what to ask, $2 activation id or "", $3 file for the answer, $4 file for the headers
  printf '{"key":"%s","machine":"%s","activation_id":"%s"}' "$KEY" "$MACHINE" "$2" |
    curl -sS --proto "$PROTO" --max-time 300 -X POST \
      -H 'content-type: application/json' --data-binary @- \
      -o "$3" -D "$4" -w '%{http_code}' "$KEY_CHECK/$1" 2>"$TMP/curl.err"
}

field() {     # $1 a JSON file, $2 a field name
  python3 -c 'import json, sys
try:
    v = json.load(open(sys.argv[1])).get(sys.argv[2], "")
except Exception:
    v = ""
print(v if isinstance(v, str) else json.dumps(v))' "$1" "$2"
}

header() {    # $1 a headers file, $2 a header name in lower case
  tr '[:upper:]' '[:lower:]' <"$1" | tr -d '\r' | awk -F': ' -v k="$2" '$1 == k {print $2}' | tail -1
}

refused() {   # $1 the answer file, $2 the status code
  local message
  message=$(field "$1" message)
  if [ -n "$message" ]; then
    stop "$message"
  fi
  stop "the download service could not be reached (answer $2). Check the internet connection and try again."
}

say "Checking the key:"
CODE=$(request check "" "$TMP/check.json" "$TMP/check.h") || CODE="000"
[ "$CODE" = "200" ] || refused "$TMP/check.json" "$CODE"
TIER=$(field "$TMP/check.json" tier)
case "$TIER" in
  small|medium|large) ;;
  *) stop "the download service gave an answer this installer does not understand." ;;
esac
say "  ok: the key is good, for the $TIER package"

NEED="3.9"
[ "$TIER" = "small" ] || NEED="3.11"
if ! at_least "$PYVER" "$NEED"; then
  say "  MISSING: Python $NEED or newer for the $TIER package (this Mac has $PYVER)"
  say "    Fix: $(python_fix)"
  stop "fix the line above, open a new Terminal window, then paste the install command again. Nothing was registered."
fi

LICENCE="$HOME/.claude/$NAME-$TIER-licence.json"

# A key already registered to this Mac, from an earlier run, is used again.
ACTIVATION=""
if [ -f "$LICENCE" ]; then
  ACTIVATION=$(printf '%s' "$KEY" | python3 -c 'import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    d = {}
print(d.get("activation_id", "") if d.get("key") == sys.stdin.read() else "")' "$LICENCE")
fi

# ---------------------------------------------------------------- 3. the folder

DEFAULT="$HOME/$NAME-$TIER"
say ""
say "Which folder should the package go in? Press Return for $DEFAULT"
DEST=""
read -r DEST <"$IN" || true
[ -n "$DEST" ] || DEST="$DEFAULT"
case "$DEST" in
  "~") DEST="$HOME" ;;
  "~/"*) DEST="$HOME/${DEST#\~/}" ;;
esac
case "$DEST" in
  /*) ;;
  *) DEST="$PWD/$DEST" ;;
esac
if [ -e "$DEST" ]; then
  [ -d "$DEST" ] || stop "$DEST is a file. Name a new folder, or an empty one."
  [ -z "$(ls -A "$DEST" 2>/dev/null)" ] || stop "$DEST is not empty. Name a new folder, or an empty one."
fi

# ---------------------------------------------------------------- 4. register this Mac

if [ -n "$ACTIVATION" ]; then
  CODE=$(request check "$ACTIVATION" "$TMP/again.json" "$TMP/again.h") || CODE="000"
  if [ "$CODE" = "200" ]; then
    say "  ok: this Mac is already registered to the key"
  elif [ "$(field "$TMP/again.json" reason)" = "other_machine" ]; then
    ACTIVATION=""      # that registration was removed: register again below
  else
    refused "$TMP/again.json" "$CODE"
  fi
fi
if [ -z "$ACTIVATION" ]; then
  CODE=$(request activate "" "$TMP/activate.json" "$TMP/activate.h") || CODE="000"
  [ "$CODE" = "200" ] || refused "$TMP/activate.json" "$CODE"
  ACTIVATION=$(field "$TMP/activate.json" activation_id)
  case "$ACTIVATION" in
    ""|*[!A-Za-z0-9_-]*) stop "the download service gave an answer this installer does not understand." ;;
  esac
  say "  ok: this Mac is now registered to the key"
fi

# Kept where the update script reads it, and nowhere else.
(
  umask 077
  mkdir -p "$HOME/.claude"
  printf '{"key": "%s", "activation_id": "%s", "package": "%s", "address": "%s"}\n' \
    "$KEY" "$ACTIVATION" "$TIER" "$KEY_CHECK" >"$LICENCE.new" && mv "$LICENCE.new" "$LICENCE"
) || stop "could not write $LICENCE."
chmod 600 "$LICENCE"

# ---------------------------------------------------------------- 5. fetch and unpack

say ""
say "Downloading the $TIER package:"
CODE=$(request download "$ACTIVATION" "$TMP/package.tar.gz" "$TMP/download.h") || CODE="000"
[ "$CODE" = "200" ] || refused "$TMP/package.tar.gz" "$CODE"
VERSION=$(header "$TMP/download.h" x-package-version)
WANT=$(header "$TMP/download.h" x-package-sha256)
case "$VERSION" in
  ""|*[!0-9.]*) stop "the download service gave an answer this installer does not understand." ;;
esac
HAVE=$(shasum -a 256 "$TMP/package.tar.gz" | awk '{print $1}')
[ -n "$WANT" ] && [ "$HAVE" = "$WANT" ] || stop "the download arrived damaged. Paste the install command again."

TOP="$NAME-$TIER-$VERSION/"
tar -tzf "$TMP/package.tar.gz" >"$TMP/list" 2>/dev/null || stop "the download arrived damaged. Paste the install command again."
awk -v top="$TOP" 'index($0, top) != 1 || $0 ~ /(^|\/)\.\.(\/|$)/ {bad = 1} END {exit bad}' "$TMP/list" ||
  stop "the download holds files outside its own folder, so it was not unpacked. Contact the seller."

mkdir -p "$DEST" || stop "could not make $DEST."
tar -xzf "$TMP/package.tar.gz" -C "$DEST" --strip-components 1 || stop "could not unpack the package into $DEST."
[ -f "$DEST/INSTALL.md" ] || stop "the package unpacked without its install guide. Contact the seller."
say "  ok: version $VERSION unpacked into $DEST"

say ""
say "Your licence key is kept in $LICENCE, readable by you alone."
say "Only the update script (install/update.py in the package folder) reads it. Keep the package folder:"
say "updating and removing run from it."

# ---------------------------------------------------------------- 6. hand over to Claude Code

unset KEY
rm -rf "$TMP"
cd "$DEST" || stop "could not open $DEST."
say ""
say "Starting Claude Code in $DEST. If it asks whether you trust this folder, say yes."
say "It will then follow INSTALL.md with you, one step at a time."
if [ -t 0 ]; then
  exec claude "follow INSTALL.md"
elif ( : </dev/tty ) 2>/dev/null; then
  exec claude "follow INSTALL.md" </dev/tty
else
  exec claude "follow INSTALL.md"
fi
