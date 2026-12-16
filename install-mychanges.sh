#!/bin/sh
# Installs MyChanges on a Meticulous machine: the latest release of the Dial and of the backend, each a
# build that was tested before it was merged into main, and checked against its .sha256. Run it on the
# machine as root:
#
#   curl -fsSL https://raw.githubusercontent.com/mfleyfel/meticulous-dial/main/install-mychanges.sh -o /tmp/install-mychanges.sh
#   sh /tmp/install-mychanges.sh
#
# --pre installs the newest pre-releases instead: the untested builds of the latest pushes, for testing.
# It changes nothing unless the machine is idle. MYCHANGES_FORCE=1 skips that check, for a machine whose
# backend is not answering.
set -eu

DIAL_REPO=mfleyfel/meticulous-dial
BACKEND_REPO=mfleyfel/meticulous-backend

fail() {
    echo "$*" >&2
    exit 1
}

pre=false
for argument in "$@"; do
    case "$argument" in
        --pre) pre=true ;;
        *) fail "Unknown option: $argument. The only option is --pre." ;;
    esac
done

# ---- the machine
[ "$(id -u)" = 0 ] || fail "Run it as root."
arch=$(dpkg --print-architecture)
[ "$arch" = arm64 ] || fail "This isn't a Meticulous machine: it's $arch, not arm64."
for package in meticulous-backend meticulous-dial; do
    dpkg -s "$package" >/dev/null 2>&1 || fail "This isn't a Meticulous machine: $package isn't installed."
done
for tool in curl python3 sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || fail "$tool isn't installed."
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# ---- the builds
# Prints the tag of a repository's latest release, or with --pre of its newest pre-release; nothing if it
# has none.
release_tag() {
    python3 - "$1" "$pre" <<'EOF'
import json
import sys
import urllib.error
import urllib.request

repo, pre = sys.argv[1], sys.argv[2] == "true"
url = "https://api.github.com/repos/%s/releases%s" % (repo, "?per_page=30" if pre else "/latest")
try:
    answer = json.load(urllib.request.urlopen(url, timeout=15))
except urllib.error.HTTPError as error:
    if error.code == 404:
        raise SystemExit
    raise
releases = [r for r in answer if r.get("prerelease")] if pre else [answer]
if releases:
    print(releases[0]["tag_name"])
EOF
}

if [ "$pre" = true ]; then
    kind=pre-release
else
    kind=release
fi
dial_tag=$(release_tag "$DIAL_REPO") || fail "Couldn't ask GitHub for the Dial's $kind."
backend_tag=$(release_tag "$BACKEND_REPO") || fail "Couldn't ask GitHub for the backend's $kind."
[ -n "$dial_tag" ] || fail "The Dial has no $kind yet."
[ -n "$backend_tag" ] || fail "The backend has no $kind yet."

# ---- idle
if [ "${MYCHANGES_FORCE:-}" != 1 ]; then
    # The backend's own status, from its Socket.IO polling transport.
    state=$(python3 - <<'EOF'
import json
import time
import urllib.request

base = "http://localhost/socket.io/?EIO=4&transport=polling"


def get(url):
    return urllib.request.urlopen(url, timeout=5).read().decode()


handshake = json.loads(get(base)[1:])
url = base + "&sid=" + handshake["sid"]
urllib.request.urlopen(urllib.request.Request(url, data=b"40", method="POST"), timeout=5).read()
end = time.time() + 5
while time.time() < end:
    for packet in get(url).split("\x1e"):
        if packet.startswith("42"):
            event, data = json.loads(packet[2:])[:2]
            if event == "status":
                print(data.get("state") or "")
                raise SystemExit
EOF
) || state=""
    [ -n "$state" ] || fail "Couldn't read the machine's state from the backend. MYCHANGES_FORCE=1 installs anyway."
    [ "$state" = idle ] || fail "The machine is busy ($state). Run it again once it's idle."
fi

# ---- download and check
# Downloads a release's .deb with its .sha256 and checks the one against the other.
fetch() {
    repo=$1 tag=$2 file=$3 package=$4
    for name in "$file" "$file.sha256"; do
        curl -fsSL "https://github.com/$repo/releases/download/$tag/$name" -o "$work/$name" \
            || fail "Couldn't download $name from $tag."
    done
    (cd "$work" && sha256sum -c --status "$file.sha256") || fail "$file from $tag doesn't match its .sha256."
    [ "$(dpkg-deb -f "$work/$file" Package)" = "$package" ] || fail "$file from $tag isn't $package."
}

echo "Downloading the Dial $dial_tag and the backend $backend_tag ($kind)..."
fetch "$DIAL_REPO" "$dial_tag" meticulous-dial_arm64.deb meticulous-dial
fetch "$BACKEND_REPO" "$backend_tag" meticulous-backend_arm64.deb meticulous-backend

# ---- install
echo "Installing..."
dpkg -i "$work/meticulous-backend_arm64.deb" "$work/meticulous-dial_arm64.deb" >/dev/null
systemctl restart meticulous-backend meticulous-dial
sleep 8
for service in meticulous-backend meticulous-dial; do
    systemctl is-active --quiet "$service" || fail "$service didn't start. Its log: journalctl -u $service"
done

dpkg-query -W -f '${Package} ${Version}\n' meticulous-backend meticulous-dial
echo "MyChanges is installed. Its settings are in Experimental, MyChanges."
