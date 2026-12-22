#!/usr/bin/env bash
# Builds a signed, notarized Typefix release and its Sparkle update feed.
#
#   scripts/release.sh 1.0.0
#
# Output in dist/: Typefix.zip and Typefix.dmg (both notarized and stapled), appcast.xml (the Sparkle feed,
# signed with the update key) and SHA256SUMS.txt. Upload all four to the GitHub release for tag v<version>.
#
# Runs on a Mac with Xcode 26, and needs:
#   - A "Developer ID Application" certificate for TEAM_ID in the keychain.
#   - Notarization credentials, either
#       NOTARY_PROFILE=<name>   a profile saved with `xcrun notarytool store-credentials <name>`, or
#       NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER_ID   an App Store Connect API key (.p8), as in CI.
#   - The Sparkle update signing key: in the login keychain (made with Sparkle's generate_keys), or
#     SPARKLE_PRIVATE_KEY=<the exported key> as in CI. Its public half must be SUPublicEDKey in app/project.yml.
#
# Optional: TEAM_ID (default 2M22F8FTD7), SKIP_NOTARIZE=1 for a quick local check of the signing only.
set -euo pipefail

VERSION="${1:?usage: scripts/release.sh <version, e.g. 1.0.0>}"
VERSION="${VERSION#v}"
TEAM_ID="${TEAM_ID:-2M22F8FTD7}"
REPO_URL="https://github.com/Alexanderhnj/typefix"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/typefix-release"
DERIVED="$WORK/derived"
ARCHIVE="$WORK/Typefix.xcarchive"
NOTES="$ROOT/docs/releases/v$VERSION.md"

# The build number Sparkle compares. The commit count only grows on main, so every release is newer than the last.
BUILD="$(git -C "$ROOT" rev-list --count HEAD)"

say() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

[[ -f "$NOTES" ]] || die "missing release notes: docs/releases/v$VERSION.md"
IDENTITY="$(security find-identity -v -p codesigning | awk -v t="($TEAM_ID)" '/Developer ID Application/ && index($0, t) {print $2; exit}')"
[[ -n "$IDENTITY" ]] || die "no \"Developer ID Application\" certificate for team $TEAM_ID in the keychain"
PUBKEY="$(sed -n 's/^ *SUPublicEDKey: *"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$ROOT/app/project.yml")"
[[ -n "$PUBKEY" ]] || die "SUPublicEDKey in app/project.yml is empty: the release could never update itself"

notarize() {
  local file="$1"
  if [[ "${SKIP_NOTARIZE:-}" == 1 ]]; then echo "skipping notarization of $(basename "$file")"; return; fi
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 30m
  elif [[ -n "${NOTARY_KEY_PATH:-}" ]]; then
    xcrun notarytool submit "$file" --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" \
      --issuer "$NOTARY_ISSUER_ID" --wait --timeout 30m
  else
    die "set NOTARY_PROFILE, or NOTARY_KEY_PATH, NOTARY_KEY_ID and NOTARY_ISSUER_ID"
  fi
}

rm -rf "$WORK" "$DIST"
mkdir -p "$WORK" "$DIST"

say "Archiving Typefix $VERSION ($BUILD)"
xcodebuild archive -project "$ROOT/app/Typefix.xcodeproj" -scheme Typefix -configuration Release \
  -destination 'generic/platform=macOS' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  -derivedDataPath "$DERIVED" -archivePath "$ARCHIVE" \
  -skipPackagePluginValidation -skipMacroValidation \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM="$TEAM_ID" \
  OTHER_CODE_SIGN_FLAGS="--timestamp" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" | tail -n 20

say "Exporting with Developer ID"
cat > "$WORK/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>teamID</key><string>$TEAM_ID</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$WORK/export" \
  -exportOptionsPlist "$WORK/ExportOptions.plist" | tail -n 5
APP="$WORK/export/Typefix.app"

say "Checking the signature"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -dv "$APP" 2>&1 | grep -q "flags=0x10000(runtime)" || die "the app is not signed with the hardened runtime"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist")" == "$PUBKEY" ]] \
  || die "the built app does not carry SUPublicEDKey"

say "Notarizing the app"
ditto -c -k --keepParent "$APP" "$WORK/Typefix-notarize.zip"
notarize "$WORK/Typefix-notarize.zip"
if [[ "${SKIP_NOTARIZE:-}" != 1 ]]; then
  xcrun stapler staple "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
fi

say "Packaging"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/Typefix.zip"
mkdir -p "$WORK/dmg"
cp -R "$APP" "$WORK/dmg/"
ln -s /Applications "$WORK/dmg/Applications"
# The window people see: background, size and icon places (scripts/dmg/layout.py makes the DS_Store)
mkdir "$WORK/dmg/.background"
cp "$ROOT/scripts/dmg/background.tiff" "$WORK/dmg/.background/background.tiff"
cp "$ROOT/scripts/dmg/DS_Store" "$WORK/dmg/.DS_Store"
hdiutil create -volname Typefix -srcfolder "$WORK/dmg" -ov -format UDZO "$DIST/Typefix.dmg" >/dev/null
codesign --sign "$IDENTITY" --timestamp "$DIST/Typefix.dmg"
notarize "$DIST/Typefix.dmg"
[[ "${SKIP_NOTARIZE:-}" == 1 ]] || xcrun stapler staple "$DIST/Typefix.dmg"

say "Signing the update for Sparkle"
SIGN_UPDATE="$(find "$DERIVED/SourcePackages/artifacts" -type f -name sign_update -path '*/bin/*' | head -n1)"
[[ -x "$SIGN_UPDATE" ]] || die "Sparkle's sign_update was not found in the build's packages"
if [[ -n "${SPARKLE_PRIVATE_KEY:-}" ]]; then
  ENCLOSURE="$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$SIGN_UPDATE" --ed-key-file - "$DIST/Typefix.zip")"
else
  ENCLOSURE="$("$SIGN_UPDATE" "$DIST/Typefix.zip")"
fi
[[ "$ENCLOSURE" == *edSignature* ]] || die "sign_update gave no signature: $ENCLOSURE"

say "Writing appcast.xml"
python3 - "$NOTES" "$DIST/appcast.xml" "$VERSION" "$BUILD" "$REPO_URL" "$ENCLOSURE" <<'PY'
import html, re, sys
from email.utils import formatdate
notes, out, version, build, repo, enclosure = sys.argv[1:]

def inline(t):
    t = html.escape(t, quote=False)
    t = re.sub(r"`([^`]+)`", r"<code>\1</code>", t)
    t = re.sub(r"\*\*([^*]+)\*\*", r"<b>\1</b>", t)
    t = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r'<a href="\2">\1</a>', t)
    return t

# A small Markdown subset (headings, bullets, paragraphs) is all the notes use, and all Sparkle needs.
parts, para, items = [], [], []
def flush():
    global para, items
    if para: parts.append("<p>" + inline(" ".join(para)) + "</p>"); para = []
    if items: parts.append("<ul>" + "".join(f"<li>{inline(i)}</li>" for i in items) + "</ul>"); items = []
for line in open(notes, encoding="utf-8").read().splitlines():
    s = line.strip()
    if not s or s.startswith("<!--"): flush(); continue
    m = re.match(r"(#+)\s+(.*)", s)
    if m:
        flush()
        if len(m.group(1)) > 1: parts.append(f"<h3>{inline(m.group(2))}</h3>")
        continue
    if s.startswith(("- ", "* ")):
        if para: flush()
        items.append(s[2:]); continue
    if items and line.startswith("  "): items[-1] += " " + s; continue
    para.append(s)
flush()

xml = f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Typefix</title>
    <link>{repo}</link>
    <language>en</language>
    <item>
      <title>Typefix {version}</title>
      <pubDate>{formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>{repo}/releases/tag/v{version}</sparkle:fullReleaseNotesLink>
      <description><![CDATA[{"".join(parts)}]]></description>
      <enclosure url="{repo}/releases/download/v{version}/Typefix.zip" type="application/octet-stream" {enclosure.strip()} />
    </item>
  </channel>
</rss>
'''
open(out, "w", encoding="utf-8").write(xml)
PY

(cd "$DIST" && shasum -a 256 Typefix.zip Typefix.dmg > SHA256SUMS.txt)
say "Done: Typefix $VERSION ($BUILD)"
ls -lh "$DIST"
