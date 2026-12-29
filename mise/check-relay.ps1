# Checks whether edge-relay should be started for the release mirror on Windows.
# Emits start, issuer, host, hosts, hosts-csv, and host-served outputs to GITHUB_OUTPUT.
$ErrorActionPreference = 'Stop'

function Write-OutputKv {
    param([string]$Name, [string]$Value)
    if (-not $env:GITHUB_OUTPUT) { return }
    if ($Value -match "[\r\n]") {
        $block = "${Name}<<__EDGE_RELAY_HOSTS__`n${Value}`n__EDGE_RELAY_HOSTS__`n"
    } else {
        $block = "${Name}=${Value}`n"
    }
    [IO.File]::AppendAllText($env:GITHUB_OUTPUT, $block, [Text.UTF8Encoding]::new($false))
}

$mirror = if ($env:MIRROR_URL) { $env:MIRROR_URL.TrimEnd('/') } else { '' }
$hostName = ''

if ($mirror -and $mirror -match '[^A-Za-z0-9._~:/-]') {
    Write-Output '::warning::The mirror-url input holds characters an address cannot carry; mise downloads from GitHub'
    $mirror = ''
}

if ($mirror) {
    if ($mirror -match '^https://') {
        # Already an HTTPS issuer address.
    } elseif ($mirror -match '://') {
        Write-Output '::warning::The mirror-url input must use https; mise downloads from GitHub'
        $mirror = ''
    } else {
        $mirror = "https://$mirror"
    }
}

if ($mirror) {
    $rest = $mirror.Substring('https://'.Length)
    $slashIdx = $rest.IndexOf('/')
    if ($slashIdx -ge 0) {
        $authority = $rest.Substring(0, $slashIdx)
        $path = $rest.Substring($slashIdx)
    } else {
        $authority = $rest
        $path = ''
    }
    if ($authority -match '^([^:]+):443$') {
        $hostName = $Matches[1].ToLowerInvariant()
    } elseif ($authority -match ':') {
        $hostName = ''
    } else {
        $hostName = $authority.ToLowerInvariant()
    }
    if (-not $hostName -or $hostName -match '[^a-z0-9.-]') {
        Write-Output '::warning::The mirror-url input must use a valid https host on port 443; mise downloads from GitHub'
        $mirror = ''
        $hostName = ''
    } else {
        $mirror = "https://${hostName}${path}"
    }
}

if ($hostName -eq 'releases.vsh.dev' -or $hostName -eq 'nix-cache.vsh.dev') {
    $hosts = "releases.vsh.dev`nnix-cache.vsh.dev"
    $hostsCsv = 'releases.vsh.dev,nix-cache.vsh.dev'
} else {
    $hosts = $hostName
    $hostsCsv = $hostName
}

$hostServed = 'false'
if ($hostName -and $env:EDGE_RELAY_ACTIVE -eq '1') {
    $activeHosts = if ($env:EDGE_RELAY_HOSTS) { $env:EDGE_RELAY_HOSTS.ToLowerInvariant() } else { '' }
    if ((",$activeHosts,").Contains(",$hostName,")) {
        $hostServed = 'true'
    }
}

$start = if ($mirror -and $env:ACTIONS_ID_TOKEN_REQUEST_URL -and $env:EDGE_RELAY_ACTIVE -ne '1') {
    'true'
} else {
    'false'
}

Write-OutputKv -Name 'start' -Value $start
Write-OutputKv -Name 'issuer' -Value $mirror
Write-OutputKv -Name 'host' -Value $hostName
Write-OutputKv -Name 'hosts-csv' -Value $hostsCsv
Write-OutputKv -Name 'host-served' -Value $hostServed
Write-OutputKv -Name 'hosts' -Value $hosts
