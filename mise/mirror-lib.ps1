# Shared release mirror and loopback local HTTP cache helpers for actions/mise on Windows.
# Dot-sourced by mise/check-relay.ps1 and mise/route-mirror.ps1.

function Remove-TrailingSlashes {
    param([string]$Value)
    if (-not $Value) { return '' }
    $trimmed = $Value.TrimEnd('/')
    if (-not $trimmed -and $Value.StartsWith('/')) { return '/' }
    return $trimmed
}

function Resolve-MirrorUrl {
    param(
        [string]$RawUrl,
        [switch]$RequireHttps
    )
    $result = [pscustomobject]@{
        State   = 'empty'
        Issuer  = ''
        Host    = ''
        Path    = ''
        Warning = ''
    }
    if (-not $RawUrl) { return $result }

    $val = Remove-TrailingSlashes -Value $RawUrl
    if (-not $val -or $val -eq '/') {
        $result.State = 'invalid'
        $result.Warning = 'The mirror-url input must use a valid https host on port 443; mise downloads from GitHub'
        return $result
    }
    if ($val -match '[^A-Za-z0-9._~:/-]') {
        $result.State = 'invalid'
        $result.Warning = 'The mirror-url input holds characters an address cannot carry; mise downloads from GitHub'
        return $result
    }
    if ($val -notmatch '^https://') {
        if ($RequireHttps -or $val -match '://') {
            $result.State = 'invalid'
            $result.Warning = 'The mirror-url input must use https; mise downloads from GitHub'
            return $result
        }
        $val = "https://$val"
    }

    $rest = $val.Substring('https://'.Length)
    $slashIdx = $rest.IndexOf('/')
    $authority = if ($slashIdx -ge 0) { $rest.Substring(0, $slashIdx) } else { $rest }
    $path = if ($slashIdx -ge 0) { $rest.Substring($slashIdx) } else { '' }

    $hostName = ''
    if ($authority -match '^([^:]+):443$') {
        $hostName = $Matches[1].ToLowerInvariant()
    } elseif ($authority -notmatch ':') {
        $hostName = $authority.ToLowerInvariant()
    }

    if (-not $hostName -or $hostName -match '[^a-z0-9.-]') {
        $result.State = 'invalid'
        $result.Warning = 'The mirror-url input must use a valid https host on port 443; mise downloads from GitHub'
        return $result
    }

    $result.State = 'valid'
    $result.Host = $hostName
    $result.Path = $path
    $result.Issuer = "https://${hostName}${path}"
    return $result
}

function Test-ValidTcpPort {
    param([string]$PortText)
    if ($PortText -notmatch '^[1-9][0-9]{0,4}$') { return $false }
    $portNum = [int]$PortText
    return ($portNum -ge 1 -and $portNum -le 65535)
}

function Resolve-LocalHttpCache {
    param([string]$RawUrl)
    $badMsg = 'VSH_LOCAL_HTTP_CACHE must be a loopback http:// URL with an explicit port (127.0.0.1, localhost, or [::1]); ignoring local cache'
    $result = [pscustomobject]@{
        State   = 'empty'
        Base    = ''
        Warning = ''
    }
    if (-not $RawUrl) { return $result }

    $val = Remove-TrailingSlashes -Value $RawUrl
    if ($val -match '[^A-Za-z0-9._~:/\[\]-]' -or $val -notmatch '^http://') {
        $result.State = 'invalid'
        $result.Warning = $badMsg
        return $result
    }

    $rest = $val.Substring('http://'.Length)
    $slashIdx = $rest.IndexOf('/')
    $authority = if ($slashIdx -ge 0) { $rest.Substring(0, $slashIdx) } else { $rest }
    $path = if ($slashIdx -ge 0) { $rest.Substring($slashIdx) } else { '' }
    if ($path -match '[\[\]]') {
        $result.State = 'invalid'
        $result.Warning = $badMsg
        return $result
    }

    $hostPart = ''
    $portPart = ''
    if ($authority -match '^(\[::1\]):(.+)$') {
        $hostPart = $Matches[1]
        $portPart = $Matches[2]
    } elseif ($authority -match '^([^:]+):(.+)$') {
        $hostPart = $Matches[1].ToLowerInvariant()
        $portPart = $Matches[2]
    } else {
        $result.State = 'invalid'
        $result.Warning = $badMsg
        return $result
    }

    if ($hostPart -notin @('127.0.0.1', 'localhost', '[::1]') -or -not (Test-ValidTcpPort -PortText $portPart)) {
        $result.State = 'invalid'
        $result.Warning = $badMsg
        return $result
    }

    $result.State = 'valid'
    $result.Base = "http://${hostPart}:${portPart}${path}"
    return $result
}

function Test-LocalCacheReplacements {
    param(
        [string]$RawJson,
        [string]$Base
    )
    $result = [pscustomobject]@{
        State        = 'empty'
        GitHubTarget = ''
    }
    if (-not $RawJson) { return $result }
    $compact = $RawJson -replace '\s', ''
    if (-not $compact -or $compact -eq '{}') { return $result }

    $parsed = $null
    try {
        $parsed = $RawJson | ConvertFrom-Json -AsHashtable -Depth 4
    } catch {
        $result.State = 'invalid'
        return $result
    }

    if (-not ($parsed -is [hashtable]) -or $parsed.Count -eq 0) {
        $result.State = 'invalid'
        return $result
    }

    $prefix = "$Base/"
    foreach ($entry in $parsed.GetEnumerator()) {
        if (-not ($entry.Value -is [string]) -or -not $entry.Value.StartsWith($prefix, [StringComparison]::Ordinal)) {
            $result.State = 'invalid'
            return $result
        }
    }

    $result.State = 'valid'
    if ($parsed.ContainsKey('https://github.com/')) {
        $result.GitHubTarget = Remove-TrailingSlashes -Value $parsed['https://github.com/']
    }
    return $result
}

function Test-HttpHealthz {
    param(
        [ValidateSet('GET', 'HEAD')]
        [string]$Method,
        [string]$Url,
        [int]$TimeoutSeconds = 1,
        [string]$CaCertPath = ''
    )
    $handler = [System.Net.Http.HttpClientHandler]::new()
    try {
        if ($CaCertPath -and (Test-Path -LiteralPath $CaCertPath -PathType Leaf)) {
            $customRoots = [System.Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
            $customRoots.ImportFromPemFile($CaCertPath)
            # SocketsHttpHandler invokes the TLS callback on a .NET thread-pool
            # thread with no PowerShell runspace, so compile the validator in C#.
            if (-not ('VshMirrorCaValidator' -as [type])) {
                Add-Type -TypeDefinition @'
using System;
using System.Net.Http;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;

public static class VshMirrorCaValidator {
    public static Func<HttpRequestMessage, X509Certificate2, X509Chain, SslPolicyErrors, bool> Create(X509Certificate2Collection roots) {
        return (req, cert, chain, errors) => {
            if (errors == SslPolicyErrors.None) return true;
            if (cert == null || (errors & ~SslPolicyErrors.RemoteCertificateChainErrors) != 0) return false;
            using (var verify = new X509Chain()) {
                verify.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
                verify.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
                verify.ChainPolicy.CustomTrustStore.AddRange(roots);
                return verify.Build(cert);
            }
        };
    }
}
'@
            }
            $handler.ServerCertificateCustomValidationCallback = [VshMirrorCaValidator]::Create($customRoots)
        }
        $httpClient = [System.Net.Http.HttpClient]::new($handler)
        try {
            $httpClient.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
            $httpMethod = if ($Method -eq 'HEAD') { [System.Net.Http.HttpMethod]::Head } else { [System.Net.Http.HttpMethod]::Get }
            $req = [System.Net.Http.HttpRequestMessage]::new($httpMethod, $Url)
            try {
                $resp = $httpClient.Send($req)
                try {
                    return $resp.IsSuccessStatusCode
                } finally {
                    $resp.Dispose()
                }
            } finally {
                $req.Dispose()
            }
        } finally {
            $httpClient.Dispose()
        }
    } catch {
        return $false
    } finally {
        $handler.Dispose()
    }
}

function Resolve-LocalHttpCacheMode {
    param(
        [string]$RawCacheUrl,
        [string]$RawReplacements
    )
    $result = [pscustomobject]@{
        Mode         = 'none'
        Base         = ''
        GitHubTarget = ''
        Warning      = ''
    }
    if (-not $RawCacheUrl) { return $result }

    $cache = Resolve-LocalHttpCache -RawUrl $RawCacheUrl
    if ($cache.State -ne 'valid') {
        $result.Mode = 'fallback'
        $result.Warning = $cache.Warning
        return $result
    }

    $repl = Test-LocalCacheReplacements -RawJson $RawReplacements -Base $cache.Base
    if ($repl.State -eq 'empty') {
        $result.Mode = 'fallback'
        return $result
    }
    if ($repl.State -ne 'valid') {
        $result.Mode = 'fallback'
        $result.Warning = "MISE_URL_REPLACEMENTS must be a non-empty JSON object targeting $($cache.Base)/; ignoring local cache"
        return $result
    }

    if (-not (Test-HttpHealthz -Method GET -Url "$($cache.Base)/healthz" -TimeoutSeconds 1)) {
        $result.Mode = 'fallback'
        $result.Warning = "Local HTTP cache at $($cache.Base)/healthz is unreachable; falling back to release mirror"
        return $result
    }

    $result.Mode = 'active'
    $result.Base = $cache.Base
    $result.GitHubTarget = $repl.GitHubTarget
    return $result
}

function Resolve-RelayHosts {
    param([string]$HostName)
    if ($HostName -eq 'releases.vsh.dev' -or $HostName -eq 'nix-cache.vsh.dev') {
        return [pscustomobject]@{
            Hosts    = "releases.vsh.dev`nnix-cache.vsh.dev"
            HostsCsv = 'releases.vsh.dev,nix-cache.vsh.dev'
        }
    }
    return [pscustomobject]@{
        Hosts    = $HostName
        HostsCsv = $HostName
    }
}

function Test-RelayHostsServe {
    param(
        [string]$HostName,
        [string]$HostsCsv
    )
    if (-not $HostName -or -not $HostsCsv) { return $false }
    $normalized = $HostsCsv.ToLowerInvariant()
    return (",$normalized,").Contains(",$HostName,")
}

function Format-MiseUrlReplacements {
    param(
        [ValidateSet('edge_relay', 'fallback')]
        [string]$Mode,
        [string]$Base
    )
    switch ($Mode) {
        'edge_relay' {
            return '{"https://github.com/": "' + $Base + '/", "regex:^https://ghcr\\.io/(token\\?.*scope=repository%3Avictor-software-house%2F.*|v2/victor-software-house/.*)$": "' + $Base + '/$1"}'
        }
        default {
            return '{"https://github.com/astral-sh/": "https://releases.astral.sh/github/"}'
        }
    }
}
