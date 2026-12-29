# Exports edge-relay environment variables when the relay started in this step,
# then writes MISE_URL_REPLACEMENTS to GITHUB_ENV on Windows runners.
$ErrorActionPreference = 'Stop'

function Append-EnvLine {
    param([string]$Line)
    if (-not $env:GITHUB_ENV) { return }
    [IO.File]::AppendAllText($env:GITHUB_ENV, "$Line`n", [Text.UTF8Encoding]::new($false))
}

function Resolve-NodeExtraCaCerts {
    param([string]$CaCert)
    if (-not $CaCert) { return '' }
    $existing = $env:NODE_EXTRA_CA_CERTS
    if ($existing -and $existing -ne $CaCert -and (Test-Path -LiteralPath $existing -PathType Leaf)) {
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
        }
    }
    return $CaCert
}

$mirror = if ($env:MIRROR_ISSUER) { $env:MIRROR_ISSUER.TrimEnd('/') } else { '' }
if ($mirror -and $mirror -match '[^A-Za-z0-9._~:/-]') {
    $mirror = ''
}

$hostName = if ($env:MIRROR_HOST) { $env:MIRROR_HOST.ToLowerInvariant() } else { '' }
if (-not $hostName -and $mirror) {
    $rest = ($mirror -split '://', 2)[-1]
    $authority = ($rest -split '/', 2)[0]
    $hostName = (($authority -split ':', 2)[0]).ToLowerInvariant()
}

$relayHosts = if ($env:RELAY_HOSTS_CSV) { $env:RELAY_HOSTS_CSV.ToLowerInvariant() } else { $hostName }
$relayServesHost = $false
$hostMismatch = $false

if ($env:RELAY_OUTCOME -eq 'success') {
    Append-EnvLine 'EDGE_RELAY_ACTIVE=1'
    if ($relayHosts) {
        Append-EnvLine "EDGE_RELAY_HOSTS=$relayHosts"
    }
    $relayCa = if ($env:RELAY_CA_CERT) { $env:RELAY_CA_CERT } else { '' }
    $nodeCa = Resolve-NodeExtraCaCerts -CaCert $relayCa
    if ($nodeCa) {
        Append-EnvLine "NODE_EXTRA_CA_CERTS=$nodeCa"
    }
    if ($hostName) {
        if ((",$relayHosts,").Contains(",$hostName,")) {
            $relayServesHost = $true
        } else {
            $hostMismatch = $true
        }
    }
} elseif ($env:EDGE_RELAY_ACTIVE -eq '1' -and $hostName) {
    $activeHosts = if ($env:EDGE_RELAY_HOSTS) { $env:EDGE_RELAY_HOSTS.ToLowerInvariant() } else { '' }
    if ((",$activeHosts,").Contains(",$hostName,")) {
        $relayServesHost = $true
    } else {
        $hostMismatch = $true
    }
}

if (-not $mirror) {
    if (-not $env:MIRROR_URL) {
        Write-Output '::notice::No mirror-url, so mise downloads from GitHub'
    }
    $line = 'MISE_URL_REPLACEMENTS={"https://github.com/astral-sh/": "https://releases.astral.sh/github/"}'
} elseif ($relayServesHost) {
    $target = "$mirror/"
    Write-Output "Downloads go through $mirror via edge-relay mTLS"
    $line = 'MISE_URL_REPLACEMENTS={"https://github.com/": "' + $target + '", "regex:^https://ghcr\\.io/(token\\?.*scope=repository%3Avictor-software-house%2F.*|v2/victor-software-house/.*)$": "' + $target + '$1"}'
} else {
    if ($hostMismatch) {
        $shownHosts = if ($env:EDGE_RELAY_HOSTS) { $env:EDGE_RELAY_HOSTS } else { 'unknown hosts' }
        Write-Output "::warning::edge-relay is active for $shownHosts, not $hostName; mise downloads from GitHub"
    } elseif (-not $env:ACTIONS_ID_TOKEN_REQUEST_URL) {
        Write-Output '::notice::This job has no OIDC token, so mise downloads from GitHub; grant id-token: write to download through the release mirror'
    } else {
        Write-Output "::warning::Could not start edge-relay for $mirror; mise downloads from GitHub"
    }
    $line = 'MISE_URL_REPLACEMENTS={"https://github.com/astral-sh/": "https://releases.astral.sh/github/"}'
}

Append-EnvLine $line
