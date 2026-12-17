# Musiplex Focus blocker for Windows
# version 1
#
# Blocks the websites and IP addresses on your Focus list while Focus is on, and closes the
# apps on it even when Musiplex isn't running.
#
# Installed once with your permission (Musiplex > Focus > Turn on website blocking) in
# Program Files, with a scheduled task that Musiplex starts when Focus goes on. It stops by
# itself when Focus goes off, so nothing runs the rest of the time.
#
# - Websites: the hosts file (the name and www.), a Windows DNS rule for every other
#   subdomain, and the firewall on the addresses they resolve to.
# - IP addresses: the firewall.
#
# Everything read from the list is checked before use. -Remove takes it all out again.
param([switch]$Install, [switch]$Remove, [string]$StateFile)
$ErrorActionPreference = 'Stop'

$Task   = 'Musiplex Focus'
$Name   = 'Musiplex Focus'
$Home_  = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Musiplex Focus'
$Script = Join-Path $Home_ 'focus_blocker.ps1'
$Where  = Join-Path $Home_ 'focus-list-path.txt'
$WinDir = [Environment]::GetFolderPath('Windows')
$Hosts  = Join-Path $WinDir 'System32\drivers\etc\hosts'
$Begin  = '# >>> Musiplex Focus'
$End    = '# <<< Musiplex Focus'
$Bytes  = [Text.Encoding]::GetEncoding(28591)      # keeps every byte of the hosts file as it is
$Keep   = 'explorer','csrss','winlogon','wininit','services','lsass','smss','svchost','dwm','system','registry',
          'fontdrvhost','sihost','ctfmon','taskhostw','conhost','logonui','consent','musiplex','workload'

function Read-Shared([string]$Path) {
    $f = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]'ReadWrite,Delete'))
    try { (New-Object IO.StreamReader($f, [Text.Encoding]::UTF8)).ReadToEnd() } finally { $f.Dispose() }
}

function Read-List {
    $s = @{ On = $false; Domains = @(); Ips = @(); Apps = @() }
    try { $text = Read-Shared $script:ListPath } catch { return $s }
    foreach ($line in ($text -split "`r?`n" | Select-Object -First 3000)) {
        if ($line -ceq 'on') { $s.On = $true }
        elseif ($line -cmatch '^domain ([a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)+)$' -and $Matches[1].Length -le 253) { $s.Domains += $Matches[1] }
        elseif ($line -cmatch '^ip ([0-9a-f:.]+)(/([0-9]{1,3}))?$') {
            $addr = $null; $size = $Matches[3]; $text1 = $Matches[1]
            if ([Net.IPAddress]::TryParse($text1, [ref]$addr)) {
                $max = if ($addr.AddressFamily -eq 'InterNetworkV6') { 128 } else { 32 }
                if (-not $size) { $s.Ips += $text1 }
                elseif ([int]$size -ge 1 -and [int]$size -le $max) { $s.Ips += "$text1/$size" }
            }
        }
        elseif ($line -match '^app ([^\\/:*?"<>|\x00-\x1f\[\]]{1,120})\.exe$' -and $Keep -notcontains $Matches[1]) { $s.Apps += $Matches[1] }
    }
    if (-not $s.On) { $s.Domains = @(); $s.Ips = @(); $s.Apps = @() }
    $s
}

function Set-HostsBlock([string[]]$Domains) {
    $old = if (Test-Path -LiteralPath $Hosts) { $Bytes.GetString([IO.File]::ReadAllBytes($Hosts)) } else { '' }
    $out = New-Object Collections.Generic.List[string]
    $skip = $false
    foreach ($line in ($old -split "`r?`n")) {
        if ($line -ceq $Begin) { $skip = $true } elseif ($line -ceq $End) { $skip = $false } elseif (-not $skip) { $out.Add($line) }
    }
    while ($out.Count -and $out[$out.Count - 1] -eq '') { $out.RemoveAt($out.Count - 1) }
    if ($Domains.Count) {
        $out.Add($Begin)
        foreach ($d in $Domains) { $out.Add("0.0.0.0 $d www.$d"); $out.Add(":: $d www.$d") }
        $out.Add($End)
    }
    $new = ($out -join "`r`n") + "`r`n"
    if ($new -cne $old) { [IO.File]::WriteAllBytes($Hosts, $Bytes.GetBytes($new)) }
}

# Sends every lookup of the site and its subdomains to this PC, where nothing answers.
function Set-DnsBlock([string[]]$Domains) {
    Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Comment -eq $Name } |
        ForEach-Object { Remove-DnsClientNrptRule -Name $_.Name -Force -ErrorAction SilentlyContinue }
    foreach ($d in $Domains) {
        Add-DnsClientNrptRule -Namespace $d, ".$d" -NameServers '127.0.0.1' -Comment $Name -ErrorAction SilentlyContinue | Out-Null
    }
    Clear-DnsClientCache -ErrorAction SilentlyContinue
}

# Only addresses on the internet: a wrong DNS answer must never block your own network.
function Test-Public([string]$Ip) {
    $a = $null
    if (-not [Net.IPAddress]::TryParse($Ip, [ref]$a)) { return $false }
    $b = $a.GetAddressBytes()
    if ($b.Length -eq 4) {
        return -not ($b[0] -in 0, 10, 127 -or $b[0] -ge 224 -or ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127) -or
            ($b[0] -eq 169 -and $b[1] -eq 254) -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and $b[1] -eq 168))
    }
    ($b[0] -band 0xE0) -eq 0x20        # 2000::/3
}

# The addresses behind the websites, straight from the network's DNS server.
function Find-Addresses([string[]]$Domains) {
    $servers = @(Get-DnsClientServerAddress -ErrorAction SilentlyContinue | ForEach-Object { $_.ServerAddresses } |
        Where-Object { $_ -and $_ -notlike '127.*' -and $_ -ne '::1' -and $_ -notlike 'fec0:*' } | Select-Object -Unique -First 2)
    $until = (Get-Date).AddSeconds(30)
    $found = @()
    foreach ($d in $Domains) {
        foreach ($n in $d, "www.$d") {
            if ((Get-Date) -gt $until) { break }
            foreach ($s in $servers) {
                $r = @(Resolve-DnsName -Name $n -Type A_AAAA -Server $s -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction SilentlyContinue |
                    Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
                if ($r.Count) { $found += $r; break }
            }
        }
    }
    @($found | Where-Object { Test-Public $_ } | Select-Object -Unique)
}

function Set-FirewallBlock([string[]]$Addresses) {
    Get-NetFirewallRule -Group $Name -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    if ($Addresses.Count) {
        New-NetFirewallRule -DisplayName $Name -Group $Name -Direction Outbound -Action Block -Profile Any -RemoteAddress $Addresses | Out-Null
    }
}

function Clear-Block { Set-HostsBlock @(); Set-DnsBlock @(); Set-FirewallBlock @() }

# Apps on the list, in your own session only (never Windows' own services).
function Close-Apps([string[]]$Apps) {
    if (-not $Apps.Count) { return }
    Get-Process | Where-Object { $_.SessionId -ne 0 -and $Apps -contains $_.ProcessName -and -not ($_.Path -and $_.Path.StartsWith($WinDir, 'OrdinalIgnoreCase')) } |
        Stop-Process -Force -ErrorAction SilentlyContinue
}

function Start-Blocking {
    $script:ListPath = ([IO.File]::ReadAllText($Where)).Trim()
    $last = $null; $lastFw = $null; $found = @(); $looked = Get-Date
    while ($true) {
        $s = Read-List
        if (-not $s.On) {
            Clear-Block
            if (-not (Read-List).On) { return }
            $last = $null; $lastFw = $null
            continue
        }
        try {
            $sig = $s.Domains -join ','
            Set-HostsBlock $s.Domains            # also puts it back if someone takes it out
            if ($sig -cne $last) {
                Set-DnsBlock @()                 # so the look-up below isn't blocked itself
                $found = Find-Addresses $s.Domains
                Set-DnsBlock $s.Domains
                $looked = Get-Date; $last = $sig
            } elseif ($s.Domains.Count -and ((Get-Date) - $looked).TotalSeconds -gt 300) {
                $found = @($found + (Find-Addresses $s.Domains) | Select-Object -Unique)     # sites move
                $looked = Get-Date
            }
            $fw = @($s.Ips + $found | Select-Object -Unique)
            if (($fw -join ',') -cne $lastFw) { Set-FirewallBlock $fw; $lastFw = $fw -join ',' }
            Close-Apps $s.Apps
        } catch {                                # say why, and try again in a moment
            $last = $null
            try { [IO.File]::WriteAllText((Join-Path $Home_ 'last-error.txt'), "$(Get-Date -Format s) $($_ | Out-String)") } catch { }
        }
        Start-Sleep -Seconds 2
    }
}

if ($Install) {
    if ($StateFile -notmatch '^[A-Za-z]:\\[^\x00-\x1f"<>|]+\\focus-block\.txt$') { throw "That isn't a Musiplex Focus list." }
    New-Item -ItemType Directory -Force -Path $Home_ | Out-Null
    Stop-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue
    if ($PSCommandPath -ne $Script) { Copy-Item -LiteralPath $PSCommandPath -Destination $Script -Force }
    [IO.File]::WriteAllText($Where, $StateFile)
    $exe = Join-Path $WinDir 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $action = New-ScheduledTaskAction -Execute $exe -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`""
    $who = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
    Register-ScheduledTask -TaskName $Task -Action $action -Principal $who -Settings $set -Trigger (New-ScheduledTaskTrigger -AtStartup) `
        -Description 'Blocks the websites on your Musiplex Focus list. Runs only while Focus is on.' -Force | Out-Null
    # Musiplex (running as you, without admin) may start this task, but not change it.
    $svc = New-Object -ComObject Schedule.Service
    $svc.Connect()
    $svc.GetFolder('\').GetTask($Task).SetSecurityDescriptor('D:(A;;FA;;;BA)(A;;FA;;;SY)(A;;GRGX;;;IU)', 0)
    Start-ScheduledTask -TaskName $Task
}
elseif ($Remove) {
    Stop-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $Task -Confirm:$false -ErrorAction SilentlyContinue
    Clear-Block
    Remove-Item -LiteralPath $Home_ -Recurse -Force -ErrorAction SilentlyContinue
}
else { Start-Blocking }
