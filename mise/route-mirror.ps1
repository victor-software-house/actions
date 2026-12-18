# Routes mise downloads through the release mirror on Windows runners.
# Exchanges the job OIDC token for a mirror session token and writes
# MISE_URL_REPLACEMENTS to GITHUB_ENV.
$ErrorActionPreference = 'Stop'

$mirror = if ($env:MIRROR_URL) { $env:MIRROR_URL.TrimEnd('/') } else { '' }
$mirrorKey = if ($env:MIRROR_KEY) { $env:MIRROR_KEY } else { '' }
$session = ''
$expires = ''
$user = 'ci'

if ($mirror -and $mirror -match '[^A-Za-z0-9._~:/-]') {
    Write-Output '::warning::The mirror-url input holds characters an address cannot carry; mise downloads from GitHub'
    $mirror = ''
}

if ($mirror) {
    if ($mirror -notmatch '://') {
        $mirror = "https://$mirror"
    }
    Write-Output "::add-mask::$mirror"
    $mirrorHost = ($mirror -split '://', 2)[1]
    if ($mirrorHost) {
        Write-Output "::add-mask::$mirrorHost"
    }
}

if ($mirrorKey) {
    Write-Output "::add-mask::$mirrorKey"
    if ($mirrorKey -match '[^A-Za-z0-9_~-]') {
        Write-Output '::warning::The mirror key holds characters a user name cannot carry; the job sends no key'
    } else {
        $user = "ci.$mirrorKey"
    }
}

if (-not $mirror) {
    Write-Output '::notice::No mirror-url, so mise downloads from GitHub'
} elseif (-not $env:ACTIONS_ID_TOKEN_REQUEST_URL) {
    Write-Output '::notice::This job has no OIDC token, so mise downloads from GitHub; grant id-token: write to download through the release mirror'
} else {
    $oidc = ''
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $oidcResp = Invoke-RestMethod `
                -Uri "$($env:ACTIONS_ID_TOKEN_REQUEST_URL)&audience=$mirror" `
                -Headers @{ Authorization = "bearer $($env:ACTIONS_ID_TOKEN_REQUEST_TOKEN)" } `
                -TimeoutSec 10
            if ($oidcResp.value) {
                $oidc = [string]$oidcResp.value
                break
            }
        } catch {
            if ($attempt -lt 3) { Start-Sleep -Seconds 2 }
        }
    }

    if ($oidc) {
        Write-Output "::add-mask::$oidc"
        $headers = if ($user -eq 'ci') {
            @{ Authorization = "Bearer $oidc" }
        } else {
            $basic = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${user}:${oidc}"))
            @{ Authorization = "Basic $basic" }
        }

        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                $reply = Invoke-RestMethod `
                    -Method Post `
                    -Uri "$mirror/token" `
                    -Headers $headers `
                    -TimeoutSec 10
                if ($reply.token) {
                    $session = [string]$reply.token
                    $expires = if ($reply.expires_at -is [datetime]) {
                        $reply.expires_at.ToUniversalTime().ToString('o')
                    } else {
                        [string]$reply.expires_at
                    }
                    break
                }
            } catch {
                if ($attempt -lt 3) { Start-Sleep -Seconds 2 }
            }
        }
    }

    if ($session -and $session -match '[^A-Za-z0-9._~-]') {
        $session = ''
    }

    if ($session) {
        Write-Output "::add-mask::$session"
        Write-Output "Downloads go through $mirror with a session token valid until $expires"
    } else {
        Write-Output "::warning::Could not get a session token from $mirror; mise downloads from GitHub"
    }
}

if ($session) {
    $parts = $mirror -split '://', 2
    $target = "$($parts[0])://${user}:${session}@$($parts[1])/"
    $line = 'MISE_URL_REPLACEMENTS={"https://github.com/": "' + $target + '", "regex:^https://ghcr\\.io/(token\\?.*scope=repository%3Avictor-software-house%2F.*|v2/victor-software-house/.*)$": "' + $target + '$1"}'
} else {
    $line = 'MISE_URL_REPLACEMENTS={"https://github.com/astral-sh/": "https://releases.astral.sh/github/"}'
}

if ($env:GITHUB_ENV) {
    [IO.File]::AppendAllText($env:GITHUB_ENV, "$line`n", [Text.UTF8Encoding]::new($false))
}
