# Caddy for Windows (HTTPS for Musiplex Server), from Caddy's own GitHub releases, checked against
# its published SHA-512 checksums. Used by the GitHub builds:  pwsh Windows/get-caddy.ps1 -Dest dist
param([Parameter(Mandatory = $true)][string]$Dest)
$ErrorActionPreference = 'Stop'
$headers = @{ 'User-Agent' = 'musiplex-build' }
if ($env:GH_TOKEN) { $headers.Authorization = "Bearer $env:GH_TOKEN" }
$rel = Invoke-RestMethod https://api.github.com/repos/caddyserver/caddy/releases/latest -Headers $headers
$v = $rel.tag_name.TrimStart('v')
$zip = "caddy_${v}_windows_amd64.zip"
$base = "https://github.com/caddyserver/caddy/releases/download/v$v"
$tmp = Join-Path ([IO.Path]::GetTempPath()) "caddy-$v"
New-Item -ItemType Directory -Force $tmp | Out-Null
Invoke-WebRequest "$base/$zip" -OutFile "$tmp/$zip"
Invoke-WebRequest "$base/caddy_${v}_checksums.txt" -OutFile "$tmp/sums.txt"
$want = (Get-Content "$tmp/sums.txt" | Where-Object { ($_ -split '\s+')[1] -eq $zip } | ForEach-Object { ($_ -split '\s+')[0] }) | Select-Object -First 1
$got = (Get-FileHash "$tmp/$zip" -Algorithm SHA512).Hash.ToLower()
if (-not $want -or $want.ToLower() -ne $got) { throw "Caddy $v's checksum didn't match" }
Expand-Archive "$tmp/$zip" "$tmp/x" -Force
New-Item -ItemType Directory -Force $Dest | Out-Null
Copy-Item "$tmp/x/caddy.exe" (Join-Path $Dest 'caddy.exe') -Force
Write-Host "Caddy $v (checksum ok) -> $Dest"
