#!/usr/bin/env bash
# Generate (once) or print the Sparkle EdDSA keys used to sign TestDeck updates.
#   Public key  → Resources/Info.plist, SUPublicEDKey
#   Private key → macOS Keychain (account "testdeck"); backup in secrets/sparkle/ (gitignored)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KEYS_DIR="$ROOT/secrets/sparkle"
ACCOUNT="testdeck"

find_generate_keys() {
  command -v generate_keys 2>/dev/null && return
  find "$ROOT/.build/DerivedData" "$HOME/Library/Developer/Xcode/DerivedData" -path '*/Sparkle/bin/generate_keys' 2>/dev/null | head -1
}

GENERATE_KEYS="$(find_generate_keys)"
if [[ -z "$GENERATE_KEYS" ]]; then
  echo "generate_keys not found: build TestDeck once (resolves the Sparkle package), then run this again." >&2
  exit 1
fi

if PUB="$("$GENERATE_KEYS" --account "$ACCOUNT" -p 2>/dev/null)"; then
  echo "A key for \"$ACCOUNT\" is already in the Keychain."
else
  "$GENERATE_KEYS" --account "$ACCOUNT"
  PUB="$("$GENERATE_KEYS" --account "$ACCOUNT" -p)"
fi

mkdir -p "$KEYS_DIR"
if [[ ! -f "$KEYS_DIR/ed25519-priv.key" ]]; then
  "$GENERATE_KEYS" --account "$ACCOUNT" -x "$KEYS_DIR/ed25519-priv.key"
  chmod 600 "$KEYS_DIR/ed25519-priv.key"
  echo "Private key backup: $KEYS_DIR/ed25519-priv.key (keep it out of git, store it safely)"
fi
printf '%s\n' "$PUB" > "$KEYS_DIR/ed25519-pub.txt"
echo "Public key (SUPublicEDKey in Resources/Info.plist): $PUB"
