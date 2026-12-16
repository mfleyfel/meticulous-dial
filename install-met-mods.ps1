<#
.SYNOPSIS
Installs Met Mods on a Meticulous machine from this PC.

.DESCRIPTION
Downloads the latest release of the Met Mods Dial and backend to this PC, checks each .deb against its
SHA-256, copies them to the machine over SSH and installs them there. The machine itself downloads
nothing. It installs only on an idle machine, and restarts the Dial and the backend. Run it again to
update.

Met Mods are unofficial: not made, tested or supported by Meticulous.

.PARAMETER Machine
The machine's address or hostname. Logs in as root unless it names a user (user@address).

.PARAMETER Pre
Installs the newest pre-releases instead: the untested builds of the latest pushes, for testing.

.PARAMETER Force
Installs even when the machine's state can't be read or it isn't idle.

.EXAMPLE
.\install-met-mods.ps1 -Machine 192.168.1.20
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $Machine,
    [switch] $Pre,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$Repositories = [ordered]@{
    dial    = 'mfleyfel/meticulous-dial'
    backend = 'mfleyfel/meticulous-backend'
}

function Stop-Install([string] $Message) {
    Write-Host $Message -ForegroundColor Red
    exit 1
}

# The tag of a repository's latest release, or with -Pre of its newest pre-release; $null if it has none.
function Get-ReleaseTag([string] $Repository) {
    try {
        if ($Pre) {
            $releases = Invoke-RestMethod "https://api.github.com/repos/$Repository/releases?per_page=30"
            $newest = @($releases | Where-Object { $_.prerelease }) | Select-Object -First 1
            if ($newest) {
                return $newest.tag_name
            }
            return $null
        }
        return (Invoke-RestMethod "https://api.github.com/repos/$Repository/releases/latest").tag_name
    } catch {
        $response = $_.Exception.Response
        if ($response -and [int] $response.StatusCode -eq 404) {
            return $null
        }
        Stop-Install "Couldn't ask GitHub for $Repository's releases: $($_.Exception.Message)"
    }
}

# What runs on the machine: unless forced, checks it is idle, then installs both packages, restarts them
# and checks they run. It deletes the copies whatever happens.
$MachineScript = @'
set -eu
force=$1
cd /tmp
trap 'rm -f /tmp/meticulous-dial_arm64.deb /tmp/meticulous-backend_arm64.deb /tmp/met-mods-install.sh' EXIT

fail() {
    echo "$*" >&2
    exit 1
}

if [ "$force" != 1 ]; then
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
    [ -n "$state" ] || fail "Couldn't read the machine's state from the backend. -Force installs anyway."
    [ "$state" = idle ] || fail "The machine is busy ($state). Run it again once it's idle."
fi

dpkg -i meticulous-backend_arm64.deb meticulous-dial_arm64.deb >/dev/null
systemctl restart meticulous-backend meticulous-dial
sleep 8
for service in meticulous-backend meticulous-dial; do
    systemctl is-active --quiet "$service" || fail "$service didn't start. Its log: journalctl -u $service"
done
dpkg-query -W -f '${Package} ${Version}\n' meticulous-backend meticulous-dial
'@

foreach ($tool in 'ssh', 'scp') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        Stop-Install "$tool isn't installed. On Windows it's the OpenSSH Client, in Settings > System > Optional features."
    }
}

if ($Pre) {
    $kind = 'pre-release'
} else {
    $kind = 'release'
}

if ($Machine.Contains('@')) {
    $target = $Machine
} else {
    $target = "root@$Machine"
}

$work = Join-Path ([IO.Path]::GetTempPath()) ("met-mods-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null
try {
    # ---- download and check, on this PC
    $files = @()
    foreach ($part in $Repositories.Keys) {
        $repository = $Repositories[$part]
        $tag = Get-ReleaseTag $repository
        if (-not $tag) {
            Stop-Install "$repository has no $kind yet."
        }

        $file = "meticulous-${part}_arm64.deb"
        Write-Host "Downloading $file from $tag..."
        foreach ($name in $file, "$file.sha256") {
            try {
                Invoke-WebRequest "https://github.com/$repository/releases/download/$tag/$name" -OutFile (Join-Path $work $name) -UseBasicParsing
            } catch {
                Stop-Install "Couldn't download $name from ${tag}: $($_.Exception.Message)"
            }
        }

        $expected = ((Get-Content (Join-Path $work "$file.sha256") -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
        $actual = (Get-FileHash -Algorithm SHA256 -Path (Join-Path $work $file)).Hash.ToLowerInvariant()
        if ($actual -ne $expected) {
            Stop-Install "$file from $tag doesn't match its .sha256."
        }

        $files += Join-Path $work $file
    }

    # The machine runs sh: the script goes over with Unix line endings.
    $machineScriptPath = Join-Path $work 'met-mods-install.sh'
    [IO.File]::WriteAllText($machineScriptPath, ($MachineScript -replace "`r`n", "`n"))
    $files += $machineScriptPath

    # ---- copy and install, on the machine
    Write-Host "Copying to $target..."
    & scp -q @files "${target}:/tmp/"
    if ($LASTEXITCODE -ne 0) {
        Stop-Install "Couldn't copy the files to $target."
    }

    Write-Host "Installing..."
    if ($Force) {
        $forceFlag = 1
    } else {
        $forceFlag = 0
    }
    & ssh $target "sh /tmp/met-mods-install.sh $forceFlag"
    if ($LASTEXITCODE -ne 0) {
        exit 1
    }

    Write-Host "Met Mods is installed. Its settings are in Experimental, Met Mods." -ForegroundColor Green
} finally {
    Remove-Item -Recurse -Force -Path $work
}
