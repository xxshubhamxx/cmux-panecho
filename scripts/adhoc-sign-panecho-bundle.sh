#!/usr/bin/env bash
# Ad-hoc sign a staged Panecho.app (no certificate, no Team ID, no notarization).
#
# Usage:
#   scripts/adhoc-sign-panecho-bundle.sh <Panecho.app> [app-entitlements]
#   scripts/adhoc-sign-panecho-bundle.sh --verify <Panecho.app>
#
# Run it AFTER scripts/stage-panecho-app.sh: staging edits Info.plist and
# deletes files, and any change after signing breaks the seal.
#
# Order is inside-out, deepest path first:
#   1. loose Mach-O files (CLI helpers in Contents/Resources/bin, dylibs,
#      Sparkle's Autoupdate, ...)
#   2. nested code bundles (.framework, .xpc, .app, .appex, .plugin)
#   3. the main app, with the app entitlements (no --deep)
# Every signature is ad-hoc with the hardened runtime. Only CLI helpers and
# the main app get entitlements; nested code gets none.
#
# Contents/Resources/remote-daemons is never touched: those files are payloads
# for remote hosts, pinned by SHA-256 in the Info.plist manifest. Re-signing
# would rewrite their bytes. The main bundle seals them as resources.
#
# Env:
#   PANECHO_HELPER_ENTITLEMENTS  default: cmux-helper.entitlements

set -euo pipefail

# Entitlements that need a provisioning profile or a Team ID. An ad-hoc
# signature has neither, so AMFI kills the process at launch (verified for
# keychain-access-groups, com.apple.developer.*), or the value is meaningless.
FORBIDDEN_RE='com\.apple\.application-identifier|com\.apple\.developer\.|keychain-access-groups|com\.apple\.security\.application-groups'

DAEMONS='*/Contents/Resources/remote-daemons'

is_macho() { /usr/bin/file -b "$1" | grep -q '^Mach-O'; }

check_entitlements_file() {
  if grep -Eq "<key>($FORBIDDEN_RE)" "$1"; then
    echo "error: $1 has a restricted entitlement; ad-hoc signed code cannot launch with it:" >&2
    grep -Eo "<key>($FORBIDDEN_RE)[^<]*" "$1" | sed 's/<key>/  /' >&2
    exit 1
  fi
}

verify_bundle() {
  local app="$1" bad=0 f info ents
  echo "==> codesign --verify --deep --strict"
  /usr/bin/codesign --verify --deep --strict --verbose=2 "$app"

  info="$(/usr/bin/codesign -dvv "$app" 2>&1)"
  grep -q '^Signature=adhoc$' <<<"$info" || { echo "error: main bundle is not ad-hoc signed" >&2; exit 1; }
  grep -q '^Identifier=io\.panecho\.app$' <<<"$info" || { echo "error: main bundle identifier is not io.panecho.app" >&2; exit 1; }
  grep -q 'flags=.*runtime' <<<"$info" || { echo "error: main bundle lacks the hardened runtime flag" >&2; exit 1; }

  echo "==> every Mach-O: valid signature, no restricted entitlement"
  while IFS= read -r -d '' f; do
    is_macho "$f" || continue
    if ! /usr/bin/codesign --verify --strict "$f" 2>/dev/null; then
      echo "error: invalid or missing signature: ${f#"$app/"}" >&2; bad=1; continue
    fi
    # Capture first: piping codesign into grep -q can SIGPIPE it under pipefail.
    ents="$(/usr/bin/codesign -d --entitlements - --xml "$f" 2>/dev/null || true)"
    if grep -Eq "<key>($FORBIDDEN_RE)" <<<"$ents"; then
      echo "error: restricted entitlement in ${f#"$app/"}" >&2; bad=1
    fi
  done < <(find "$app" -type f -not -path "$DAEMONS/*" -print0)
  [[ "$bad" -eq 0 ]] || exit 1
  echo "==> OK: $app is ad-hoc signed and clean"
}

if [[ "${1:-}" == "--verify" ]]; then
  [[ -d "${2:-}" ]] || { echo "usage: $0 --verify <Panecho.app>" >&2; exit 2; }
  verify_bundle "$2"
  exit 0
fi

APP="${1:-}"
APP_ENTITLEMENTS="${2:-panecho.release.entitlements}"
HELPER_ENTITLEMENTS="${PANECHO_HELPER_ENTITLEMENTS:-cmux-helper.entitlements}"
[[ -d "$APP/Contents" ]] || { echo "usage: $0 <Panecho.app> [app-entitlements]" >&2; exit 2; }
for e in "$APP_ENTITLEMENTS" "$HELPER_ENTITLEMENTS"; do
  [[ -f "$e" ]] || { echo "error: entitlements file not found: $e" >&2; exit 1; }
  check_entitlements_file "$e"
done

SIGN=(/usr/bin/codesign --force --sign - --options runtime --timestamp=none)

# Paths, deepest first, so every nested item is signed before its container.
deepest_first() { awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f2-; }

# 1. Loose Mach-O. Bundle main executables (Contents/MacOS) are signed with
#    their bundle in step 2/3. Shell scripts stay unsigned; the main bundle
#    seals them as resources.
while IFS= read -r f; do
  is_macho "$f" || continue
  if [[ "$f" == "$APP/Contents/Resources/bin/"* ]]; then
    echo "==> helper ${f#"$APP/"}"
    "${SIGN[@]}" --entitlements "$HELPER_ENTITLEMENTS" "$f"
  else
    echo "==> mach-o ${f#"$APP/"}"
    "${SIGN[@]}" "$f"
  fi
done < <(find "$APP/Contents" -type f -not -path '*/Contents/MacOS/*' -not -path "$DAEMONS/*" | deepest_first)

# 2. Nested code bundles. Sparkle's nested Updater.app and XPC services come
#    before Sparkle.framework because they are deeper.
while IFS= read -r b; do
  echo "==> bundle ${b#"$APP/"}"
  "${SIGN[@]}" "$b"
done < <(find "$APP/Contents" -type d \( -name '*.framework' -o -name '*.xpc' -o -name '*.app' \
           -o -name '*.appex' -o -name '*.plugin' \) | deepest_first)

# 3. Main app, last, with its own entitlements. No --deep.
echo "==> main bundle"
"${SIGN[@]}" --entitlements "$APP_ENTITLEMENTS" "$APP"

verify_bundle "$APP"
