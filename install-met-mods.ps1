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

Unless a login key works, it asks for the machine's root password itself and hands it to ssh through
SSH_ASKPASS. The user can save it in ~/.ssh/met-mods_password, encrypted for their Windows account; it's
saved only once the machine has accepted it, and forgotten if the machine stops accepting it.

Met Mods is built from Meticulous's beta. Before downloading, it asks whether to go on if the machine is
on another channel, or its Dial or backend has commits the Met Mods build doesn't.

Met Mods are unofficial: not made, tested or supported by Meticulous.

.PARAMETER Machine
The machine's address, hostname or SSH alias. Left out, the script uses the one that worked last time,
kept in ~/.ssh/met-mods_machine, or asks for its IP address. A typed IP address is swapped for the
machine's own <hostname>.local name when that answers, so it keeps working when the IP changes. Logs in as root unless it names a user (user@address).

.PARAMETER Pre
Installs the newest pre-releases instead: the untested builds of the latest pushes, for testing.

.PARAMETER Force
Installs without asking about the machine's channel, software or identity, and even when its API doesn't
answer, its state can't be read or it isn't idle.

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

# Ends the script with an exit code, first waiting for Enter: started with Run with PowerShell, its window
# closes as soon as it ends, before its last lines can be read.
function Exit-Install([int] $Code) {
    Write-Host ''
    Read-Host 'Press Enter to close' | Out-Null
    exit $Code
}

function Stop-Install([string] $Message) {
    Write-Host $Message -ForegroundColor Red
    Exit-Install 1
}

trap {
    Write-Host $_ -ForegroundColor Red
    Exit-Install 1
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
        $total = '{0:0.0}' -f ($script:downloadSize / 1MB)
        Write-Meter "Downloading Met Mods  $(Get-MeterBar $fraction)  $downloaded of $total MB"
    } else {
        Write-Meter "Downloading Met Mods  $downloaded MB"
    }
}

# A meter's bar and percentage for a fraction from 0 to 1.
function Get-MeterBar([double] $Fraction) {
    $filled = [int] [Math]::Floor($Fraction * 30)
    $bar = ([string] [char] 0x2588 * $filled) + ([string] [char] 0x2591 * (30 - $filled))
    $percent = [int] [Math]::Floor($Fraction * 100)
    return "$bar  $percent%"
}

# Redraws the meter's line in place, padded to cover a longer line drawn before it.
function Write-Meter([string] $Line) {
    $padded = $Line.PadRight($script:meterWidth)
    $script:meterWidth = $Line.Length
    Write-Host -NoNewline "`r$padded"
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

# Meticulous's software on the machine, from its API; $null if no Meticulous machine answers there. The
# image records the commits it was built from, and they stay the same once Met Mods replaces the packages.
function Get-MachineInfo {
    try {
        $info = Invoke-RestMethod "http://$MachineHost/api/v1/machine" -TimeoutSec 5
    } catch {
        return $null
    }

    # Something else at that address, a router's web page say, can answer too.
    if ($info -isnot [psobject] -or $info.PSObject.Properties.Name -notcontains 'serial') {
        return $null
    }

    return $info
}

# Tries to log in without a password, as a login key would, and returns how it went: 'ok' if it logged
# in, 'changed' if the machine's identity isn't the recorded one, 'unreachable' if SSH doesn't answer, or
# 'password' if it needs the password. A machine it hasn't met before gets its identity recorded.
# (Windows' ssh-keyscan can't read the machine's keys: it doesn't support the key exchange it offers.)
function Test-Login {
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = (Get-Command ssh).Source
    $start.Arguments = "-o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -o $KnownHostsOption $target exit"
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardError = $true
    $probe = [Diagnostics.Process]::Start($start)
    $probe.StandardInput.Close()
    $errors = $probe.StandardError.ReadToEnd()
    $probe.WaitForExit()
    if ($probe.ExitCode -eq 0) {
        return 'ok'
    }

    if ($errors.Contains('REMOTE HOST IDENTIFICATION HAS CHANGED')) {
        return 'changed'
    }

    if ($errors.Contains('Permission denied')) {
        return 'password'
    }

    return 'unreachable'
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
        Exit-Install 1
    }
}

# What ssh runs for the password, as SSH_ASKPASS: decrypts it from the file MET_MODS_PASSWORD_FILE names
# and prints it for ssh. Only the Windows account that encrypted it can.
$AskPassScript = @'
@powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$password = Get-Content -LiteralPath $env:MET_MODS_PASSWORD_FILE | ConvertTo-SecureString; [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($password))"
'@

# What runs on the machine: unless forced, checks it is idle, then installs both packages, restarts them
# and checks they run. It deletes the copies whatever happens. Its output goes to the PC, which draws
# "PROGRESS <percent> <step>" lines as the install meter and shows "FAIL <message>" lines in red.
$MachineScript = @'
set -eu
cd /tmp
files='/tmp/meticulous-backend_arm64.deb /tmp/meticulous-dial_arm64.deb /tmp/met-mods-install.sh'
progress=/tmp/met-mods-progress

# Run as "service": the install itself, as a service of its own rather than part of the SSH session, so
# it finishes even if the connection drops (Ctrl+C on the PC, say) instead of leaving the packages half
# replaced. It writes each step to the progress file, and deletes the files when it's done.
if [ "$1" = service ]; then
    trap "rm -f $files" EXIT
    echo "0 Installing (1 of 2)" > "$progress"
    dpkg -i /tmp/meticulous-backend_arm64.deb >/dev/null
    echo "30 Installing (2 of 2)" > "$progress"
    dpkg -i /tmp/meticulous-dial_arm64.deb >/dev/null
    echo "60 Starting your machine's software" > "$progress"
    systemctl restart meticulous-backend meticulous-dial
    exit 0
fi

force=$1
trap "rm -f $files $progress" EXIT

fail() {
    printf '%s\n' "$*" | sed 's/^/FAIL /'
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

# The service deletes the files when it's done: this script may end first, and must leave them.
trap "rm -f $progress" EXIT
rm -f "$progress"
systemd-run --quiet --wait --collect sh /tmp/met-mods-install.sh service &
install=$!

# Pass each new step on to the PC while the service runs; --wait passes its exit code on.
last=""
while kill -0 "$install" 2>/dev/null; do
    step=$(cat "$progress" 2>/dev/null || true)
    if [ -n "$step" ] && [ "$step" != "$last" ]; then
        echo "PROGRESS $step"
        last=$step
    fi
    sleep 0.2
done

wait "$install" || fail "Met Mods couldn't be installed. Restart your machine. If it still doesn't work, open an issue at github.com/mfleyfel/meticulous-dial/issues with this message."

# The software takes a few seconds to come up: the meter fills from 65% to 95% over them.
tick=0
while [ "$tick" -lt 16 ]; do
    echo "PROGRESS $((65 + tick * 30 / 16)) Waiting for your machine's software to start"
    sleep 0.5
    tick=$((tick + 1))
done

echo "PROGRESS 95 Checking it's running"
for service in meticulous-backend meticulous-dial; do
    systemctl is-active --quiet "$service" || fail "Met Mods is installed, but your machine's software didn't start ($service).
Restart your machine. If it still doesn't start, open an issue at github.com/mfleyfel/meticulous-dial/issues with this message."
done

echo "PROGRESS 100 Done"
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

if ($Pre) {
    Write-Host "This installs an untested Met Mods pre-release. This generally means it's not yet been tested by the author. You should never need to do this." -ForegroundColor Yellow
}

if ($Pre) {
    $kind = 'pre-release'
} else {
    $kind = 'release'
}

$KnownHostsFolder = Join-Path $env:USERPROFILE '.ssh'
$KnownHostsPath = Join-Path $KnownHostsFolder 'met-mods_known_hosts'
# ssh expands ~ itself, which spares quoting a profile folder with spaces in its name.
$KnownHostsOption = 'UserKnownHostsFile=~/.ssh/met-mods_known_hosts'
# The address that worked last time, next to the record of the machine's identity.
$SavedMachinePath = Join-Path $KnownHostsFolder 'met-mods_machine'

# ---- the address: before downloading or asking for a password, check a Meticulous machine answers.
# One given with -Machine is used as it is; a remembered or typed one that doesn't answer is asked again.
$machineGiven = [bool] $Machine
$machineTyped = $false
if (-not $Machine -and (Test-Path $SavedMachinePath)) {
    $Machine = "$(Get-Content $SavedMachinePath -TotalCount 1)".Trim()
    if ($Machine) {
        Write-Host "Using your machine at $($Machine.Split('@')[-1])."
    }
}

while ($true) {
    if (-not $Machine) {
        $Machine = (Read-Host "Your machine's IP address (on the machine: Wifi > See network details > IP)").Trim()
        if (-not $Machine) {
            Write-Host 'Nothing installed.'
            Exit-Install 1
        }

        $machineTyped = $true
    }

    if ($Machine.Contains('@')) {
        $target = $Machine
    } else {
        $target = "root@$Machine"
    }

    Resolve-Machine
    $machineInfo = Get-MachineInfo
    if ($machineInfo -or $Force) {
        break
    }

    $address = $Machine.Split('@')[-1]
    Write-Host "Couldn't find a Meticulous machine at $address." -ForegroundColor Red
    if ($machineGiven) {
        Stop-Install 'Check its IP address, on the machine in Wifi > See network details.'
    }

    $Machine = ''
}

# A typed IP address changes when the router hands out another, but the machine's own name on the
# network, <hostname>.local, follows it. Use and remember the name instead, if the same machine answers.
if ($machineTyped -and $machineInfo.hostname) {
    $typedMachine = $Machine
    $typedInfo = $machineInfo
    $name = "$($machineInfo.hostname).local".ToLowerInvariant()
    if ($typedMachine.Contains('@')) {
        $Machine = $typedMachine.Split('@')[0] + '@' + $name
    } else {
        $Machine = $name
    }

    $target = "root@$name"
    if ($Machine.Contains('@')) {
        $target = $Machine
    }

    Resolve-Machine
    $machineInfo = Get-MachineInfo
    if (-not $machineInfo -or $machineInfo.serial -ne $typedInfo.serial) {
        $Machine = $typedMachine
        $machineInfo = $typedInfo
        if ($Machine.Contains('@')) {
            $target = $Machine
        } else {
            $target = "root@$Machine"
        }

        Resolve-Machine
    }
}

if ($machineInfo) {
    New-Item -ItemType Directory -Force -Path $KnownHostsFolder | Out-Null
    Set-Content -Path $SavedMachinePath -Value $Machine -Encoding ASCII
}

# SSH is a switch on the machine, off unless the user turned it on: the machine's settings say which.
if ($machineInfo) {
    try {
        $machineSettings = Invoke-RestMethod "http://$MachineHost/api/v1/settings" -TimeoutSec 5
    } catch {
        $machineSettings = $null
    }

    if ($machineSettings -and $machineSettings.ssh_enabled -eq $false) {
        Write-Host 'SSH is turned off on your machine.' -ForegroundColor Red
        Stop-Install 'Turn it on in config > Advanced Settings > SSH, then run this again.'
    }
}

if ($MachinePort -eq 22) {
    $HostEntry = $MachineHost
} else {
    $HostEntry = "[$MachineHost]:$MachinePort"
}

$tags = @{}
$downloadSize = 0
foreach ($part in $Repositories.Keys) {
    $repository = $Repositories[$part]
    $release = Get-Release $repository
    if (-not $release) {
        Stop-Install "No Met Mods $kind available."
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

# ---- logging in: the machine's identity, new after a Meticulous update, and its password
New-Item -ItemType Directory -Force -Path $KnownHostsFolder | Out-Null
$login = Test-Login
if ($login -eq 'changed') {
    Write-Host "Your machine's identity has changed since you last installed Met Mods." -ForegroundColor Yellow
    Write-Host 'This is expected after a Meticulous software update.' -ForegroundColor Yellow
    Confirm-Install 'Continue installation? [y/N]'
    Remove-RecordedHostKeys
    $login = Test-Login
}

if ($login -eq 'unreachable') {
    Stop-Install "Couldn't connect to your machine. Check that SSH is on, on the machine in config > Advanced Settings."
}

# The password is saved encrypted with Windows' own per-user encryption: only this Windows account can
# read it back. A typed one is kept for this run only, unless the user chooses to save it.
$SavedPasswordPath = Join-Path $KnownHostsFolder 'met-mods_password'
$password = $null
$passwordSaved = $false
$savePassword = $false
if ($login -eq 'password') {
    if (Test-Path $SavedPasswordPath) {
        $passwordSaved = $true
    } else {
        Write-Host ''
        Write-Host "Your machine's password is needed to connect and install Met Mods."
        Write-Host "It can be found on the Meticulous under config > Advanced Settings > ROOT PASSWORD."
        $password = Read-Host 'Password' -AsSecureString
        if ($password.Length -eq 0) {
            Write-Host 'Nothing installed.'
            Exit-Install 1
        }

        Write-Host ''
        Write-Host "Met Mods can save your password on this PC, so you don't need to enter it again when updating or re-installing Met Mods."
        Write-Host 'It is encrypted, and only your Windows account can read it.'
        Write-Host 'Anyone using this PC with your Windows account could use it to get access to your machine.'
        Write-Host "It can be removed by deleting $SavedPasswordPath."
        $answer = Read-Host 'Would you like to save the password? [y/N]'
        $savePassword = $answer -match '^(y|yes)$'
        Write-Host ''
    }
}

$work = Join-Path ([IO.Path]::GetTempPath()) ("met-mods-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $work | Out-Null
try {
    # ---- download and check, on this PC
    $downloadedBytes = 0
    $meterWidth = 0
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
    $start.Arguments = "$sshOptions -o NumberOfPasswordPrompts=1 $target `"$remoteCommand`""
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true

    # ssh asks a program for the password instead of the console (SSH_ASKPASS): a small batch file that
    # decrypts it from a file. A typed password not being saved goes in a file in the temporary folder.
    if ($login -eq 'password') {
        if ($passwordSaved) {
            $passwordPath = $SavedPasswordPath
        } else {
            $passwordPath = Join-Path $work 'password'
            Set-Content -Path $passwordPath -Value (ConvertFrom-SecureString $password) -Encoding ASCII
        }

        $askPassPath = Join-Path $work 'askpass.cmd'
        Set-Content -Path $askPassPath -Value $AskPassScript -Encoding ASCII
        $start.EnvironmentVariables['SSH_ASKPASS'] = $askPassPath
        $start.EnvironmentVariables['SSH_ASKPASS_REQUIRE'] = 'force'
        $start.EnvironmentVariables['MET_MODS_PASSWORD_FILE'] = $passwordPath
    }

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

    # The machine's output: progress lines redraw the install meter, failures show in red.
    $meterWidth = 0
    $meterOpen = $false
    while ($null -ne ($line = $ssh.StandardOutput.ReadLine())) {
        if ($line.StartsWith('PROGRESS ')) {
            $fields = $line.Split(' ', 3)
            $fraction = [int] $fields[1] / 100
            Write-Meter "Installing Met Mods  $(Get-MeterBar $fraction)  $($fields[2])"
            $meterOpen = $true
            continue
        }

        if ($meterOpen) {
            Write-Host ''
            $meterOpen = $false
        }

        if ($line.StartsWith('FAIL ')) {
            Write-Host $line.Substring('FAIL '.Length) -ForegroundColor Red
        } else {
            Write-Host $line
        }
    }

    if ($meterOpen) {
        Write-Host ''
    }

    # ssh says little, and only when something goes wrong: it can wait until the end.
    $sshErrors = $ssh.StandardError.ReadToEnd()
    $ssh.WaitForExit()

    # 255 is ssh's own failure, to connect or log in; anything else, the machine's script has explained.
    if ($ssh.ExitCode -eq 255 -and $sshErrors.Contains('Permission denied')) {
        if ($passwordSaved) {
            Remove-Item -Force $SavedPasswordPath
            Write-Host "Your machine didn't accept the saved password, so it has been forgotten." -ForegroundColor Red
            Stop-Install 'Run this again to enter the password.'
        }

        Write-Host "Your machine didn't accept the password." -ForegroundColor Red
        Stop-Install "Check it on the machine in config > Advanced Settings > ROOT PASSWORD."
    }

    if ($ssh.ExitCode -eq 255) {
        Stop-Install "Couldn't connect to your machine. Check that SSH is on, on the machine in config > Advanced Settings."
    }

    # Logged in, so the password is right: keep it if the user chose to.
    if ($savePassword) {
        Set-Content -Path $SavedPasswordPath -Value (ConvertFrom-SecureString $password) -Encoding ASCII
    }

    if ($ssh.ExitCode -ne 0) {
        Exit-Install 1
    }

    Write-Host "Met Mods is installed. Its settings are in Experimental > Met Mods." -ForegroundColor Green
} finally {
    Remove-Item -Recurse -Force -Path $work
}

Exit-Install 0
