<#
.SYNOPSIS
Installs Met Mods on a Meticulous machine from this PC.

.DESCRIPTION
Downloads the latest release of the Met Mods Dial and backend to this PC, checks each .deb against its
SHA-256, then sends them to the machine and installs them there, over one SSH connection: one password.
The machine itself downloads nothing. It installs only on an idle machine, and restarts the Dial and the
backend. Run it again to update.

The script keeps its own record of the machine's SSH identity, in ~/.ssh/met-mods_known_hosts, leaving
the user's known_hosts alone. A Meticulous update gives the machine a new identity: the script asks
before accepting it.

Met Mods is built from Meticulous's beta. Before downloading, it asks whether to go on if the machine is
on another channel, or its Dial or backend has commits the Met Mods build doesn't.

Met Mods are unofficial: not made, tested or supported by Meticulous.

.PARAMETER Machine
The machine's address, hostname or SSH alias; asked for when left out. Logs in as root unless it names a
user (user@address).

.PARAMETER Pre
Installs the newest pre-releases instead: the untested builds of the latest pushes, for testing.

.PARAMETER Force
Installs without asking about the machine's channel, software or identity, and even when its state
can't be read or it isn't idle.

.EXAMPLE
.\install-met-mods.ps1 -Machine 192.168.1.20
#>
[CmdletBinding()]
param(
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

# A repository's latest release, or with -Pre its newest pre-release; $null if it has none.
function Get-Release([string] $Repository) {
    try {
        if ($Pre) {
            $releases = Invoke-RestMethod "https://api.github.com/repos/$Repository/releases?per_page=30"
            $newest = @($releases | Where-Object { $_.prerelease }) | Select-Object -First 1
            if ($newest) {
                return $newest
            }
            return $null
        }
        return Invoke-RestMethod "https://api.github.com/repos/$Repository/releases/latest"
    } catch {
        $response = $_.Exception.Response
        if ($response -and [int] $response.StatusCode -eq 404) {
            return $null
        }

        # GitHub allows 60 requests an hour without an account, and says when the count resets.
        if ($response -and $response.Headers['X-RateLimit-Remaining'] -eq '0') {
            $resetAt = [DateTimeOffset]::FromUnixTimeSeconds([long] $response.Headers['X-RateLimit-Reset'])
            $minutes = [int] [Math]::Max(1, [Math]::Ceiling(($resetAt - [DateTimeOffset]::UtcNow).TotalMinutes))
            if ($minutes -eq 1) {
                $wait = '1 minute'
            } else {
                $wait = "$minutes minutes"
            }

            Stop-Install "GitHub's limit for downloads without an account has been reached. Try again in $wait."
        }

        Stop-Install "Couldn't reach GitHub to find Met Mods. Check your internet connection and try again."
    }
}

# Draws the download meter on one line, at most every 100 ms unless it's the last time. The total is
# $null when GitHub didn't give every file's size: then it shows only what's downloaded.
function Show-DownloadMeter([switch] $Last) {
    if (-not $Last -and $script:meterClock.ElapsedMilliseconds -lt 100) {
        return
    }

    $script:meterClock.Restart()
    $downloaded = '{0:0.0}' -f ($script:downloadedBytes / 1MB)
    if ($script:downloadSize) {
        $fraction = [Math]::Min(1.0, [double] $script:downloadedBytes / $script:downloadSize)
        $filled = [int] [Math]::Floor($fraction * 30)
        $bar = ([string] [char] 0x2588 * $filled) + ([string] [char] 0x2591 * (30 - $filled))
        $percent = [int] [Math]::Floor($fraction * 100)
        $total = '{0:0.0}' -f ($script:downloadSize / 1MB)
        $line = "Downloading Met Mods  $bar  $percent%  $downloaded of $total MB"
    } else {
        $line = "Downloading Met Mods  $downloaded MB"
    }

    Write-Host -NoNewline "`r$line"
}

# Downloads a file to a path, adding its bytes to the download meter as they arrive.
function Save-Download([string] $Url, [string] $Path) {
    $request = [Net.HttpWebRequest]::Create($Url)
    $request.UserAgent = 'install-met-mods'
    $response = $request.GetResponse()
    $source = $response.GetResponseStream()
    $target = [IO.File]::Create($Path)
    try {
        $buffer = New-Object byte[] 65536
        while (($read = $source.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $target.Write($buffer, 0, $read)
            $script:downloadedBytes += $read
            Show-DownloadMeter
        }
    } finally {
        $target.Dispose()
        $source.Dispose()
        $response.Dispose()
    }
}

# Sets $MachineHost and $MachinePort to where SSH connects for the target: an SSH alias isn't an address,
# and ssh resolves it from its config. Anything ssh writes to stderr, such as a warning when stdin isn't a
# terminal, would stop the script under 'Stop'.
function Resolve-Machine {
    $ErrorActionPreference = 'Continue'
    $script:MachineHost = $target.Split('@')[-1]
    $script:MachinePort = 22
    foreach ($line in (& ssh -G $target 2>$null)) {
        if ($line -like 'hostname *') {
            $script:MachineHost = $line.Substring('hostname '.Length).ToLowerInvariant()
        } elseif ($line -like 'port *') {
            $script:MachinePort = [int] $line.Substring('port '.Length)
        }
    }
}

# Meticulous's software on the machine, from its API; $null if it can't be reached. The image records the
# commits it was built from, and they stay the same once Met Mods replaces the packages.
function Get-MachineInfo {
    try {
        return Invoke-RestMethod "http://$MachineHost/api/v1/machine" -TimeoutSec 5
    } catch {
        return $null
    }
}

# Whether this script has recorded the machine's identity: it has connected before.
function Test-IdentityRecorded {
    $ErrorActionPreference = 'Continue'
    if (-not (Test-Path $KnownHostsPath)) {
        return $false
    }

    return [bool] (& ssh-keygen -F $HostEntry -f $KnownHostsPath 2>$null)
}

# Whether the machine shows another identity than the recorded one. ssh checks it before logging in, so
# a connection that may not ask for a password is enough, and ssh's own warning says when it changed.
# (Windows' ssh-keyscan can't read the machine's keys: it doesn't support the key exchange it offers.)
function Test-IdentityChanged {
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = (Get-Command ssh).Source
    $start.Arguments = "-o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=5 -o $KnownHostsOption $target exit"
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardError = $true
    $probe = [Diagnostics.Process]::Start($start)
    $probe.StandardInput.Close()
    $errors = $probe.StandardError.ReadToEnd()
    $probe.WaitForExit()
    return $errors.Contains('REMOTE HOST IDENTIFICATION HAS CHANGED')
}

# Forgets the machine's recorded identity, so the next connection records the new one.
function Remove-RecordedHostKeys {
    $ErrorActionPreference = 'Continue'
    & ssh-keygen -R $HostEntry -f $KnownHostsPath 2>$null | Out-Null
}

# Asks a yes/no question after a warning, unless -Force; stops if the answer isn't yes.
function Confirm-Install([string] $Question = 'Install anyway? [y/N]') {
    if ($Force) {
        return
    }

    $answer = Read-Host $Question
    if ($answer -notmatch '^(y|yes)$') {
        Write-Host 'Nothing installed.'
        exit 1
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
    [ -n "$state" ] || fail "Couldn't tell whether your machine is in use. Nothing installed. Add -Force to the command to install anyway."
    [ "$state" = idle ] || fail "Your machine is in use. Nothing installed. Run this again once it's idle."
fi

echo "Installing..."
dpkg -i meticulous-backend_arm64.deb meticulous-dial_arm64.deb >/dev/null
systemctl restart meticulous-backend meticulous-dial
sleep 8
for service in meticulous-backend meticulous-dial; do
    systemctl is-active --quiet "$service" || fail "Met Mods is installed, but your machine's software didn't start ($service).
Restart your machine. If it still doesn't start, open an issue at github.com/mfleyfel/meticulous-dial/issues with this message."
done
'@

foreach ($tool in 'ssh', 'ssh-keygen') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        Stop-Install "This needs Windows' OpenSSH Client. Add it in Settings > System > Optional features."
    }
}

# Windows' own tar, not one from Git or elsewhere on the PATH.
$tarPath = Join-Path $env:SystemRoot 'System32\tar.exe'
if (-not (Test-Path $tarPath)) {
    Stop-Install 'This needs Windows 10 (version 1803) or later.'
}

if (-not $Machine) {
    $Machine = (Read-Host "Your machine's IP address (on the machine: Wifi > See network details > IP)").Trim()
    if (-not $Machine) {
        Write-Host 'Nothing installed.'
        exit 1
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

Resolve-Machine
if ($MachinePort -eq 22) {
    $HostEntry = $MachineHost
} else {
    $HostEntry = "[$MachineHost]:$MachinePort"
}

$KnownHostsFolder = Join-Path $env:USERPROFILE '.ssh'
$KnownHostsPath = Join-Path $KnownHostsFolder 'met-mods_known_hosts'
# ssh expands ~ itself, which spares quoting a profile folder with spaces in its name.
$KnownHostsOption = 'UserKnownHostsFile=~/.ssh/met-mods_known_hosts'

$tags = @{}
$downloadSize = 0
foreach ($part in $Repositories.Keys) {
    $repository = $Repositories[$part]
    $release = Get-Release $repository
    if (-not $release) {
        Stop-Install "There's no Met Mods $kind yet."
    }

    $tags[$part] = $release.tag_name
    $asset = @($release.assets | Where-Object { $_.name -eq "meticulous-${part}_arm64.deb" }) | Select-Object -First 1
    if ($asset -and $null -ne $downloadSize) {
        $downloadSize += [long] $asset.size
    } else {
        $downloadSize = $null
    }
}

# ---- compare with Meticulous's software on the machine
$machineInfo = Get-MachineInfo
$warnings = @()
$olderMetModsDate = $null
$newerMachineCommitDate = $null
$unchecked = "Couldn't check which Meticulous software your machine is running. Installing without comparing it to Met Mods."
if (-not $machineInfo -or -not $machineInfo.image_build_channel) {
    Write-Host $unchecked -ForegroundColor Yellow
} elseif ($machineInfo.image_build_channel -ne 'beta') {
    $warnings += "Your machine is on `"$($machineInfo.image_build_channel)`" release."
    $warnings += "Met Mods is built from Meticulous's `"beta`" release."
    $warnings += "Installing Met Mods will result in your machine running Meticulous's latest `"beta`" release."
} else {
    foreach ($part in $Repositories.Keys) {
        $repository = $Repositories[$part]
        $imageCommit = "$($machineInfo.repository_info.$part.commit)".Split(' ')[0]
        try {
            if (-not $imageCommit) {
                throw "The machine doesn't say which $part commit it has."
            }

            $comparison = Invoke-RestMethod "https://api.github.com/repos/$repository/compare/$imageCommit...$($tags[$part])"
        } catch {
            # One part unchecked leaves the whole answer unknown: say so once and stop comparing.
            Write-Host $unchecked -ForegroundColor Yellow
            $olderMetModsDate = $null
            break
        }

        # Behind: the machine has Meticulous changes this Met Mods doesn't. The merge base is the newest
        # Meticulous change it has.
        if ([int] $comparison.behind_by -gt 0) {
            $metModsDate = [datetime] $comparison.merge_base_commit.commit.committer.date
            if (-not $olderMetModsDate -or $metModsDate -lt $olderMetModsDate) {
                $olderMetModsDate = $metModsDate
            }

            $machineCommitDate = [datetime] $comparison.base_commit.commit.committer.date
            if (-not $newerMachineCommitDate -or $machineCommitDate -gt $newerMachineCommitDate) {
                $newerMachineCommitDate = $machineCommitDate
            }
        }
    }

    if ($olderMetModsDate) {
        # When Meticulous built the machine's software, or failing that its newest change.
        try {
            $machineDate = [datetime] $machineInfo.software_version
        } catch {
            $machineDate = $newerMachineCommitDate
        }

        $dateFormat = 'd MMM yyyy'
        $culture = [Globalization.CultureInfo]::InvariantCulture
        $machineDateText = $machineDate.ToString($dateFormat, $culture)
        $metModsDateText = $olderMetModsDate.ToString($dateFormat, $culture)
        $warnings += 'Your machine has newer Meticulous software than the current Met Mods release is built from.'
        $warnings += "Your machine: $machineDateText."
        $warnings += "Met Mods: $metModsDateText."
        $warnings += ''
        $warnings += 'Installing will revert to this older version, until Met Mods is updated.'
        $warnings += 'You can install anyway, or wait for a Met Mods update.'
    }
}

if ($warnings.Count -gt 0) {
    foreach ($warning in $warnings) {
        Write-Host $warning -ForegroundColor Yellow
    }

    Confirm-Install
}

# ---- the machine's identity: new after a Meticulous update
if ((Test-IdentityRecorded) -and (Test-IdentityChanged)) {
    Write-Host "Your machine's identity has changed since you last installed Met Mods." -ForegroundColor Yellow
    Write-Host 'This is expected after a Meticulous software update.' -ForegroundColor Yellow
    Confirm-Install 'Continue installation? [y/N]'
    Remove-RecordedHostKeys
}

$work = Join-Path ([IO.Path]::GetTempPath()) ("met-mods-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null
try {
    # ---- download and check, on this PC
    $downloadedBytes = 0
    $meterClock = [Diagnostics.Stopwatch]::StartNew()
    Show-DownloadMeter -Last
    $files = @()
    foreach ($part in $Repositories.Keys) {
        $repository = $Repositories[$part]
        $tag = $tags[$part]
        $file = "meticulous-${part}_arm64.deb"
        $releaseUrl = "https://github.com/$repository/releases/download/$tag"
        try {
            Save-Download "$releaseUrl/$file" (Join-Path $work $file)
            Invoke-WebRequest "$releaseUrl/$file.sha256" -OutFile (Join-Path $work "$file.sha256") -UseBasicParsing
        } catch {
            # The meter's line is still open.
            Write-Host ''
            Stop-Install "Couldn't download Met Mods. Check your internet connection and try again."
        }

        $expected = ((Get-Content (Join-Path $work "$file.sha256") -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
        $actual = (Get-FileHash -Algorithm SHA256 -Path (Join-Path $work $file)).Hash.ToLowerInvariant()
        if ($actual -ne $expected) {
            Write-Host ''
            Stop-Install "Met Mods didn't download correctly. Try again."
        }

        $files += Join-Path $work $file
    }

    Show-DownloadMeter -Last
    Write-Host ''

    # The machine runs sh: the script goes over with Unix line endings.
    $machineScriptPath = Join-Path $work 'met-mods-install.sh'
    [IO.File]::WriteAllText($machineScriptPath, ($MachineScript -replace "`r`n", "`n"))
    $files += $machineScriptPath

    # ---- send and install, on the machine: one connection, so one password. The files go as a tar on
    # ssh's stdin; ssh reads the password from the console, not stdin.
    $bundlePath = Join-Path $work 'met-mods.tar'
    $names = @($files | ForEach-Object { Split-Path $_ -Leaf })
    & $tarPath -cf $bundlePath -C $work @names
    if ($LASTEXITCODE -ne 0) {
        Stop-Install "Couldn't prepare Met Mods to send to your machine."
    }

    if ($Force) {
        $forceFlag = 1
    } else {
        $forceFlag = 0
    }

    New-Item -ItemType Directory -Force -Path $KnownHostsFolder | Out-Null
    $remoteCommand = "tar -xf - -C /tmp && sh /tmp/met-mods-install.sh $forceFlag"
    # LogLevel=ERROR leaves out ssh's notice that it recorded the machine's identity.
    $sshOptions = "-o StrictHostKeyChecking=accept-new -o $KnownHostsOption -o LogLevel=ERROR"
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = (Get-Command ssh).Source
    $start.Arguments = "$sshOptions $target `"$remoteCommand`""
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    Write-Host 'Connecting to your machine...'

    # The process writes its stdin through the console's input encoding, and in a UTF-8 console that
    # starts with a byte order mark, which would corrupt the tar: start ssh with one that has none.
    $consoleEncoding = [Console]::InputEncoding
    try {
        [Console]::InputEncoding = New-Object Text.UTF8Encoding $false
        $ssh = [Diagnostics.Process]::Start($start)
    } finally {
        [Console]::InputEncoding = $consoleEncoding
    }

    $bundle = [IO.File]::OpenRead($bundlePath)
    try {
        $bundle.CopyTo($ssh.StandardInput.BaseStream)
    } catch [IO.IOException] {
        # ssh closed its stdin early, having failed to connect: its exit code says so below.
    } finally {
        $bundle.Dispose()
        try {
            $ssh.StandardInput.Close()
        } catch [IO.IOException] {
        }
    }

    $ssh.WaitForExit()

    # 255 is ssh's own failure, to connect or log in; anything else, the machine's script has explained.
    if ($ssh.ExitCode -eq 255) {
        Stop-Install "Couldn't connect to your machine. Check its address and password, and that SSH is on in Advanced Settings."
    }

    if ($ssh.ExitCode -ne 0) {
        exit 1
    }

    Write-Host "Met Mods is installed. Its settings are in Experimental, Met Mods." -ForegroundColor Green
} finally {
    Remove-Item -Recurse -Force -Path $work
}
