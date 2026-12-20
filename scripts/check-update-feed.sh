#!/bin/bash
# Checks an update feed with the Sparkle that is built into the app, not only with arithmetic:
# does the updater read what scripts/make-appcast.sh wrote, and does it refuse a feed that was
# changed, is unsigned, is signed with another key or belongs to another app?
#
#   1. The signature inside the feed is checked against the public key of the repository.
#   2. A copy of the built app serves as the host that asks (scripts/probe-update-feed.swift).
#      The copy gets its own bundle identifier, because Sparkle keeps its settings under that
#      name and the settings of an installed LatchFold must stay untouched, and it gets the
#      public half of a key pair made for this run, so that this script can sign test feeds
#      without the real private key. Everything else in its Info.plist is what the release
#      carries: signed feed required, bundle identifier required.
#   3. The feed is copied, its bundle identifier set to the one of the host, and signed with
#      the key of this run. Nothing else is changed. Then:
#        - a host with build number 0 must find the update,
#        - a host with the build number of the feed must read the feed and find nothing newer,
#        - a feed changed after signing must be refused,
#        - a feed without a signature must be refused,
#        - a feed signed with yet another key must be refused,
#        - the original feed must be refused twice over: other key, other bundle identifier,
#        - a correctly signed feed that names another app must be refused,
#        - a feed that is not there must be refused.
#
# Sparkle does not read a feed from a file, so the test feeds are served by a web server of
# this script that listens on 127.0.0.1 only, on a free port, and is stopped at the end.
# No update is downloaded or installed. The copies, the keys of this run and the settings
# Sparkle wrote for the host copy are removed at the end.
#
# Usage: scripts/check-update-feed.sh <appcast.xml>   (after scripts/build-app.sh --distribution)
set -euo pipefail

[[ $# == 1 && -f $1 ]] || { echo "usage: scripts/check-update-feed.sh <appcast.xml>" >&2; exit 2; }
readonly FEED="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"

cd "$(dirname "$0")/.."

# shellcheck source=scripts/sparkle-common.sh
source scripts/sparkle-common.sh
require_sparkle_tool sign_update

readonly APP="dist/release.noindex/LatchFold.app"
readonly FRAMEWORKS=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64"
readonly APP_ID="ch.bebamu.latchfold"
readonly HOST_ID="ch.bebamu.latchfold.feedprobe"
readonly PUBLIC_KEY="$(scripts/sparkle-public-key.sh)"
readonly WORK="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/latchfold-feed.XXXXXX")" && pwd -P)"
readonly FEEDS="$WORK/feeds"

server_pid=""
cleanup() {
    if [[ -n $server_pid ]]; then
        kill "$server_pid" 2> /dev/null || true
        wait "$server_pid" 2> /dev/null || true
    fi
    rm -rf "$WORK"
    defaults delete "$HOST_ID" > /dev/null 2>&1 || true
    # defaults delete empties the domain, the system can leave an empty file of it behind.
    rm -f "$HOME/Library/Preferences/$HOST_ID.plist"
    rm -rf "$HOME/Library/Caches/$HOST_ID"
}
trap cleanup EXIT

fail() { echo "FAIL: $1" >&2; exit 1; }

[[ -d $APP ]] || fail "$APP is missing. Run scripts/build-app.sh --distribution first."
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist" 2> /dev/null)" == "$PUBLIC_KEY" ]] \
    || fail "$APP does not carry the public update key. Run scripts/build-app.sh --distribution first."

echo "==> Checking the signature inside the feed"
# Sparkle appends "<!-- sparkle-signatures:" with the signature and the number of bytes it covers.
feed_signature="$(sed -n 's/^edSignature: //p' "$FEED")"
feed_length="$(sed -n 's/^length: //p' "$FEED")"
[[ $feed_signature =~ ^[A-Za-z0-9+/=]+$ && $feed_length =~ ^[0-9]+$ ]] || fail "the feed carries no signature"
head -c "$feed_length" "$FEED" > "$WORK/signed-part.xml"
swift scripts/verify-update-signature.swift "$WORK/signed-part.xml" "$feed_signature" "$PUBLIC_KEY"

echo "==> Building the probe and its host"
mkdir "$FEEDS"
swiftc -F "$FRAMEWORKS" -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/$FRAMEWORKS" \
    scripts/probe-update-feed.swift -o "$WORK/probe"
swift scripts/make-throwaway-key.swift "$WORK/key" "$WORK/key.public"
swift scripts/make-throwaway-key.swift "$WORK/other-key" "$WORK/other-key.public"

# A host copy with the given build number. Only its Info.plist matters, it is never started.
host() {
    local copy="$WORK/host-$1/LatchFold.app"
    mkdir -p "$(dirname "$copy")"
    ditto "$APP" "$copy"
    /usr/libexec/PlistBuddy \
        -c "Set :CFBundleIdentifier $HOST_ID" \
        -c "Set :CFBundleVersion $1" \
        -c "Set :SUPublicEDKey $(< "$WORK/key.public")" \
        "$copy/Contents/Info.plist"
    echo "$copy"
}

# Signs a test feed in place with a key of this run.
sign_feed() { "$SPARKLE_BIN/sign_update" --ed-key-file "$1" "$FEEDS/$2" > /dev/null; }

# Asks Sparkle and compares with what is expected: "update", "none" or "refused".
expect() {
    local wanted="$1" what="$2" bundle="$3" feed="$4" answer
    answer="$("$WORK/probe" "$bundle" "http://127.0.0.1:$port/$feed" 2> "$WORK/probe.log")" || true
    if [[ ${answer%% *} == "$wanted" ]]; then
        echo "OK: $what: $answer"
    else
        cat "$WORK/probe.log" >&2
        fail "$what: expected \"$wanted\", Sparkle answered \"$answer\""
    fi
}

readonly FEED_BUILD="$(sed -n 's:.*<sparkle\:version>\([0-9]*\)</sparkle\:version>.*:\1:p' "$FEED")"
[[ -n $FEED_BUILD ]] || fail "the feed names no build number"
readonly ID_ELEMENT="<sparkle:bundleIdentifier>$APP_ID</sparkle:bundleIdentifier>"
grep -qF "$ID_ELEMENT" "$FEED" || fail "the feed does not name the bundle identifier of LatchFold"
readonly OLD_HOST="$(host 0)"
readonly CURRENT_HOST="$(host "$FEED_BUILD")"

# The feed for the host: only the bundle identifier differs, then signed with this run's key.
sed "s|$ID_ELEMENT|${ID_ELEMENT//$APP_ID/$HOST_ID}|" "$FEED" > "$FEEDS/good.xml"
sign_feed "$WORK/key" good.xml

sed 's|https://github.com/benjaminmue/latchfold/releases/download/|https://example.com/download/|' \
    "$FEEDS/good.xml" > "$FEEDS/changed.xml"
! cmp -s "$FEEDS/good.xml" "$FEEDS/changed.xml" || fail "the download address was not found in the feed"

perl -0pe 's/<!-- sparkle-signatures:.*\z//s' "$FEEDS/good.xml" > "$FEEDS/unsigned.xml"
! grep -q "^edSignature: " "$FEEDS/unsigned.xml" || fail "the signature could not be removed for the test"

cp "$FEEDS/good.xml" "$FEEDS/other-key.xml"
sign_feed "$WORK/other-key" other-key.xml

cp "$FEED" "$FEEDS/original.xml"
cp "$FEED" "$FEEDS/other-app.xml"
sign_feed "$WORK/key" other-app.xml

echo "==> Serving the test feeds on 127.0.0.1"
(cd "$FEEDS" && exec python3 -u -m http.server 0 --bind 127.0.0.1 > "$WORK/server.log" 2>&1) &
server_pid=$!
port=""
for _ in $(seq 50); do
    port="$(sed -n 's/.* port \([0-9][0-9]*\) .*/\1/p' "$WORK/server.log" | head -n 1)"
    [[ -z $port ]] || break
    sleep 0.1
done
[[ -n $port ]] || fail "the web server for the test feeds did not start"

echo "==> Asking Sparkle"
expect update "older app, signed feed" "$OLD_HOST" good.xml
expect none "current app, signed feed" "$CURRENT_HOST" good.xml
expect refused "feed changed after signing" "$OLD_HOST" changed.xml
expect refused "feed without signature" "$OLD_HOST" unsigned.xml
expect refused "feed signed with another key" "$OLD_HOST" other-key.xml
expect refused "original feed, unknown key and other app" "$OLD_HOST" original.xml
expect refused "signed feed of another app" "$OLD_HOST" other-app.xml
expect refused "feed that does not exist" "$OLD_HOST" missing.xml

echo "OK: Sparkle reads the feed and refuses every altered one."
