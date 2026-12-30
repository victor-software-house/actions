# Finalizes download routing for actions/mise on Windows after check-relay.ps1
# and optional edge-relay startup:
# - local_cache: 0ms no-op; leaves runner MISE_URL_REPLACEMENTS and EDGE_RELAY_ACTIVE untouched.
# - opt_out / invalid: writes Astral fallback to GITHUB_ENV (overrides runner/system config).
# - edge_relay: exports relay env on fresh start, probes HEAD <issuer>/healthz once,
#   and routes through the mirror or falls back to Astral on failure.
$ErrorActionPreference = 'Stop'

# Fast path: check-relay.ps1 already validated all three local-cache gates.
if ($env:RELAY_MODE -eq 'local_cache') {
    $shownBase = if ($env:LOCAL_CACHE_BASE) { $env:LOCAL_CACHE_BASE } else { 'runner local HTTP cache' }
    Write-Output "Downloads go through $shownBase via local HTTP cache"
    exit 0
}

. (Join-Path $PSScriptRoot 'mirror-lib.ps1')

function Append-EnvLine {
    param([string]$Line)
    if (-not $env:GITHUB_ENV) { return }
    [IO.File]::AppendAllText($env:GITHUB_ENV, "$Line`n", [Text.UTF8Encoding]::new($false))
}

function Resolve-NodeExtraCaCerts {
    param([string]$CaCert)
    if (-not $CaCert) { return '' }
    $existing = $env:NODE_EXTRA_CA_CERTS
    if (-not $existing -or $existing -eq $CaCert -or -not (Test-Path -LiteralPath $existing -PathType Leaf)) {
        return $CaCert
    }
    try {
        $tempDir = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
        $bundle = Join-Path $tempDir 'edge-relay-ca-bundle.crt'
        $tmpBundle = "$bundle.tmp.$PID"
        $utf8 = [Text.UTF8Encoding]::new($false)
        $existingPem = [IO.File]::ReadAllText($existing, $utf8)
        $relayPem = [IO.File]::ReadAllText($CaCert, $utf8)
        [IO.File]::WriteAllText($tmpBundle, "$existingPem`n$relayPem", $utf8)
        Move-Item -LiteralPath $tmpBundle -Destination $bundle -Force
        return $bundle
    } catch {
        Write-Host "::warning::Could not merge existing NODE_EXTRA_CA_CERTS ($existing); exporting edge-relay CA alone"
        return $CaCert
    }
}

function Export-StartedRelay {
    Append-EnvLine 'EDGE_RELAY_ACTIVE=1'
    $relayCa = if ($env:RELAY_CA_CERT) { $env:RELAY_CA_CERT } else { '' }
    $nodeCa = Resolve-NodeExtraCaCerts -CaCert $relayCa
    if ($nodeCa) {
        Append-EnvLine "NODE_EXTRA_CA_CERTS=$nodeCa"
    }
    return $relayCa
}

$mirror = Resolve-MirrorUrl -RawUrl $env:MIRROR_ISSUER -RequireHttps
if ($env:RELAY_MODE -eq 'opt_out' -or $mirror.State -ne 'valid') {
    if (-not $env:MIRROR_URL) {
        Write-Output '::notice::No mirror-url, so mise downloads from GitHub'
    }
    Append-EnvLine "MISE_URL_REPLACEMENTS=$(Format-MiseUrlReplacements -Mode fallback)"
    exit 0
}

$relayHosts = if ($env:RELAY_HOSTS_CSV) { $env:RELAY_HOSTS_CSV.ToLowerInvariant() } else { $mirror.Host }
$routeMode = 'fallback'
$fallbackReason = 'relay_failed'

if ($env:RELAY_OUTCOME -eq 'success') {
    $startedCa = Export-StartedRelay
    if (-not (Test-RelayHostsServe -HostName $mirror.Host -HostsCsv $relayHosts)) {
        if ($relayHosts) {
            Append-EnvLine "EDGE_RELAY_HOSTS=$relayHosts"
        }
        $fallbackReason = 'host_mismatch'
    } else {
        $healthzUrl = if ($env:MIRROR_HEALTHZ_URL) { $env:MIRROR_HEALTHZ_URL } else { "$($mirror.Issuer)/healthz" }
        if (Test-HttpHealthz -Method HEAD -Url $healthzUrl -TimeoutSeconds 2 -CaCertPath $startedCa) {
            if ($relayHosts) {
                Append-EnvLine "EDGE_RELAY_HOSTS=$relayHosts"
            }
            $routeMode = 'edge_relay'
        } else {
            # Withhold EDGE_RELAY_HOSTS and flag the unhealthy mirror so later
            # steps in the same job neither rebind port 443 nor route through it.
            Append-EnvLine 'EDGE_RELAY_MIRROR_UNHEALTHY=1'
            $fallbackReason = 'healthz_failed'
        }
    }
} elseif ($env:EDGE_RELAY_ACTIVE -eq '1') {
    if ($env:EDGE_RELAY_MIRROR_UNHEALTHY -eq '1') {
        $fallbackReason = 'healthz_failed'
    } elseif (Test-RelayHostsServe -HostName $mirror.Host -HostsCsv $env:EDGE_RELAY_HOSTS) {
        $routeMode = 'edge_relay'
    } else {
        $fallbackReason = 'host_mismatch'
    }
} elseif (-not $env:ACTIONS_ID_TOKEN_REQUEST_URL) {
    $fallbackReason = 'no_oidc'
}

switch ($routeMode) {
    'edge_relay' {
        Write-Output "Downloads go through $($mirror.Issuer) via edge-relay mTLS"
        Append-EnvLine "MISE_URL_REPLACEMENTS=$(Format-MiseUrlReplacements -Mode edge_relay -Base $mirror.Issuer)"
    }
    default {
        switch ($fallbackReason) {
            'host_mismatch' {
                $shownHosts = if ($env:EDGE_RELAY_HOSTS) { $env:EDGE_RELAY_HOSTS } else { 'unknown hosts' }
                Write-Output "::warning::edge-relay is active for $shownHosts, not $($mirror.Host); mise downloads from GitHub"
            }
            'healthz_failed' {
                Write-Output "::warning::Release mirror health check at $($mirror.Issuer)/healthz failed; mise downloads from GitHub"
            }
            'no_oidc' {
                Write-Output '::notice::This job has no OIDC token, so mise downloads from GitHub; grant id-token: write to download through the release mirror'
            }
            default {
                Write-Output "::warning::Could not start edge-relay for $($mirror.Issuer); mise downloads from GitHub"
            }
        }
        Append-EnvLine "MISE_URL_REPLACEMENTS=$(Format-MiseUrlReplacements -Mode fallback)"
    }
}
