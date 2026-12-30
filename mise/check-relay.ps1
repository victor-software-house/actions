# Resolves the single routing mode for actions/mise on Windows (opt_out,
# local_cache, or edge_relay) once per action invocation so route-mirror.ps1
# performs zero duplicate probes. Emits mode, start, local-cache-base, issuer,
# host, hosts, hosts-csv, and host-served outputs to GITHUB_OUTPUT.
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'mirror-lib.ps1')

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

$mirror = Resolve-MirrorUrl -RawUrl $env:MIRROR_URL
if ($mirror.State -eq 'invalid') {
    Write-Output "::warning::$($mirror.Warning)"
}

$mode = 'opt_out'
$localCacheBase = ''
if ($mirror.State -eq 'valid') {
    $local = Resolve-LocalHttpCacheMode -RawCacheUrl $env:VSH_LOCAL_HTTP_CACHE -RawReplacements $env:MISE_URL_REPLACEMENTS
    if ($local.Mode -eq 'active') {
        $mode = 'local_cache'
        $localCacheBase = $local.Base
    } else {
        if ($local.Warning) {
            Write-Output "::warning::$($local.Warning)"
        }
        $mode = 'edge_relay'
    }
}

$relayHosts = Resolve-RelayHosts -HostName $mirror.Host
$hostServed = if ($env:EDGE_RELAY_ACTIVE -eq '1' -and (Test-RelayHostsServe -HostName $mirror.Host -HostsCsv $env:EDGE_RELAY_HOSTS)) {
    'true'
} else {
    'false'
}

$start = if ($mode -eq 'edge_relay' -and $env:ACTIONS_ID_TOKEN_REQUEST_URL -and $env:EDGE_RELAY_ACTIVE -ne '1') {
    'true'
} else {
    'false'
}

Write-OutputKv -Name 'mode' -Value $mode
Write-OutputKv -Name 'start' -Value $start
Write-OutputKv -Name 'local-cache-base' -Value $localCacheBase
Write-OutputKv -Name 'issuer' -Value $mirror.Issuer
Write-OutputKv -Name 'host' -Value $mirror.Host
Write-OutputKv -Name 'hosts-csv' -Value $relayHosts.HostsCsv
Write-OutputKv -Name 'host-served' -Value $hostServed
Write-OutputKv -Name 'hosts' -Value $relayHosts.Hosts
