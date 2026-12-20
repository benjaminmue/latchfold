#!/bin/bash
# Writes the Sparkle feed for one release: dist/appcast.xml.
#
#   1. Checks the image (scripts/verify-dmg.sh) and takes version, build number and minimum
#      system from the app inside it, not from the working tree.
#   2. Signs the image with sign_update (EdDSA) and checks the signature against the public
#      key of the repository, the one every installed copy trusts.
#   3. Writes the feed by hand. generate_appcast writes no signature for a single disk image
#      and does not complain. The release notes are embedded as HTML, converted from the
#      given Markdown file: a link would load a whole web page into the small update window.
#   4. Signs the feed itself. The app requires a signed feed (SURequireSignedFeed), so the
#      notes and the download address cannot be changed on the way either.
#   5. Lets the Sparkle of the built app read the feed (scripts/check-update-feed.sh): it
#      must find the update in it and refuse every altered copy.
#
# The private key:
#   - Locally it comes from the login keychain (see scripts/sparkle-generate-key.sh).
#   - In the release workflow it comes from the environment variable SPARKLE_ED_PRIVATE_KEY.
#     It is written to a temporary file that only this user can read, handed to sign_update
#     as a file, and deleted when the script ends. It is never printed and never passed as
#     an argument, where other processes could read it.
#
# Usage: scripts/make-appcast.sh <LatchFold-version.dmg> <version> <notes.md>
set -euo pipefail

usage() { echo "usage: scripts/make-appcast.sh <LatchFold-version.dmg> <version> <notes.md>" >&2; exit 2; }
[[ $# == 3 && -f $1 && -f $3 ]] || usage
readonly DMG="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
readonly VERSION="$2"
readonly NOTES="$(cd "$(dirname "$3")" && pwd)/$(basename "$3")"

cd "$(dirname "$0")/.."

# shellcheck source=scripts/sparkle-common.sh
source scripts/sparkle-common.sh
require_sparkle_tool sign_update

readonly REPOSITORY_URL="https://github.com/benjaminmue/latchfold"
readonly OUTPUT="dist/appcast.xml"
readonly PUBLIC_KEY="$(scripts/sparkle-public-key.sh)"

# The key file is made here, in the main shell and before anything can fail, so that the trap
# knows its name. Made inside sign_update it would be lost: the function also runs in a
# command substitution, and a variable set there is gone when the substitution ends.
key_file=""
cleanup() { [[ -z $key_file ]] || rm -f "$key_file"; }
trap cleanup EXIT
if [[ -n ${SPARKLE_ED_PRIVATE_KEY:-} ]]; then
    key_file="$(umask 077 && mktemp "${TMPDIR:-/tmp}/latchfold-update-key.XXXXXX")"
    printf '%s' "$SPARKLE_ED_PRIVATE_KEY" > "$key_file"
fi

# Runs sign_update with the key from the environment, or from the keychain.
sign_update() {
    if [[ -n $key_file ]]; then
        "$SPARKLE_BIN/sign_update" --ed-key-file "$key_file" "$@"
    else
        "$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" "$@"
    fi
}

echo "==> Checking $(basename "$DMG")"
facts="$(scripts/verify-dmg.sh "$DMG")"
fact() { sed -n "s/^$1=//p" <<< "$facts"; }
[[ "$(fact version)" == "$VERSION" ]] || { echo "error: the image holds version $(fact version), not $VERSION" >&2; exit 1; }
readonly BUILD="$(fact build)"
readonly MINIMUM="$(fact minimum)"

echo "==> Signing the image"
# sign_update prints the attributes for the enclosure: sparkle:edSignature="..." length="..."
attributes="$(sign_update "$DMG")"
[[ $attributes =~ ^sparkle:edSignature=\"([A-Za-z0-9+/=]+)\"\ length=\"([0-9]+)\"$ ]] \
    || { echo "error: sign_update did not return a signature" >&2; exit 1; }
swift scripts/verify-update-signature.swift "$DMG" "${BASH_REMATCH[1]}" "$PUBLIC_KEY"

# Markdown to HTML, for what a changelog section holds: "### " headings, "- " lists,
# paragraphs, `code` and **bold**. Everything is escaped first, so the notes cannot bring
# their own markup, and a "]]>" that would end the CDATA block cannot occur.
# shellcheck disable=SC2016
notes_html="$(sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' "$NOTES" | awk '
    function close_list() { if (in_list) { print "</ul>"; in_list = 0 } }
    /^### /  { close_list(); print "<h3>" substr($0, 5) "</h3>"; next }
    /^- /    { if (!in_list) { print "<ul>"; in_list = 1 } print "<li>" substr($0, 3) "</li>"; next }
    /^[[:space:]]*$/ { close_list(); next }
             { close_list(); print "<p>" $0 "</p>" }
    END      { close_list() }
' | sed -E -e 's/`([^`]*)`/<code>\1<\/code>/g' -e 's/\*\*([^*]*)\*\*/<strong>\1<\/strong>/g')"

mkdir -p "$(dirname "$OUTPUT")"
cat > "$OUTPUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>LatchFold</title>
        <link>$REPOSITORY_URL</link>
        <description>Updates of LatchFold</description>
        <language>en</language>
        <sparkle:bundleIdentifier>ch.bebamu.latchfold</sparkle:bundleIdentifier>
        <item>
            <title>LatchFold $VERSION</title>
            <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
            <sparkle:version>$BUILD</sparkle:version>
            <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>$MINIMUM</sparkle:minimumSystemVersion>
            <description><![CDATA[
<style>body{font:13px -apple-system,sans-serif;margin:0;padding:4px 2px} h3{font-size:13px;margin:14px 0 4px} ul{padding-left:18px} li{margin:3px 0} p{margin:6px 0}</style>
$notes_html
<p>All releases: $REPOSITORY_URL/releases</p>
            ]]></description>
            <enclosure url="$REPOSITORY_URL/releases/download/v$VERSION/$(basename "$DMG")" $attributes type="application/octet-stream"/>
        </item>
    </channel>
</rss>
XML

echo "==> Signing the feed"
xmllint --noout "$OUTPUT"
sign_update "$OUTPUT" > /dev/null
xmllint --noout "$OUTPUT"
# Checked from the reading side: against the public key, and by Sparkle itself.
scripts/check-update-feed.sh "$OUTPUT"

echo
echo "Wrote $OUTPUT for LatchFold $VERSION (build $BUILD)"
