# Verifies that every discovered remote include (`git::`, `oci::`, `zip::`) is
# present inside mise's cache before saving on Windows runners. When any
# catalog is still missing after pre-hydration, runs `mise tasks ls` once so
# mise populates the remaining catalogs before checking again.
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'remote-tasks-lib.ps1')

$workDir = if ($env:WORK_DIR) { $env:WORK_DIR } else { '.' }
$repoRoot = if ($env:GITHUB_WORKSPACE) { $env:GITHUB_WORKSPACE } else { '' }
$miseEnvList = if ($env:INPUT_MISE_ENV) { $env:INPUT_MISE_ENV } elseif ($env:MISE_ENV) { $env:MISE_ENV } else { '' }
$cacheDir = if ($env:REMOTE_CACHE_DIR) { $env:REMOTE_CACHE_DIR } else { Resolve-MiseCacheDir }

function Write-HasFiles {
    param([string]$Value)
    if ($env:GITHUB_OUTPUT) {
        [IO.File]::AppendAllText($env:GITHUB_OUTPUT, "has_files=$Value`n", [Text.UTF8Encoding]::new($false))
    } else {
        Write-Output $Value
    }
}

if (-not $cacheDir) {
    Write-HasFiles 'false'
    exit 0
}

$pairs = [Collections.Generic.List[object]]::new()
$seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($dir in (Get-RemoteConfigDirs -WorkDir $workDir -RepoRoot $repoRoot)) {
    foreach ($cfg in (Get-ActiveConfigsInDir -Dir $dir -OsSuffix 'windows' -MiseEnvList $miseEnvList)) {
        $absCfg = [IO.Path]::GetFullPath($cfg)
        foreach ($item in (Get-TypedRemoteIncludesFromFile -FilePath $cfg)) {
            $dedupKey = "$($item.Kind)`0$absCfg`0$($item.Include)"
            if ($seen.Add($dedupKey)) {
                $pairs.Add([pscustomobject]@{ Kind = $item.Kind; Config = $absCfg; Include = $item.Include })
            }
        }
    }
}

if ($pairs.Count -eq 0) {
    Write-HasFiles 'false'
    exit 0
}

function Test-GitIncludeCached {
    param([string]$Entry)
    $rest = $Entry.Substring(5)
    if ($rest -match '^(https?|ssh)://([^/].*?)//(.+)$') {
        $url = "$($Matches[1])://$($Matches[2])"
        $tail = $Matches[3]
    } elseif ($rest -match '^(.+?)//(.+)$') {
        $url = $Matches[1]
        $tail = $Matches[2]
    } else {
        return $false
    }
    $qIdx = $tail.IndexOf('?')
    if ($qIdx -ge 0) {
        $relPath = $tail.Substring(0, $qIdx)
        $query = $tail.Substring($qIdx + 1)
    } else {
        $relPath = $tail
        $query = ''
    }
    $ref = ''
    if ($query -match '^ref=([^&]+)') {
        $ref = $Matches[1]
    }
    $key = Get-Sha256Hex -Text "$url$ref"
    $target = Join-Path (Join-Path (Join-Path $cacheDir 'remote-git-tasks-cache') $key) ($relPath -replace '/', '\')
    return (Test-Path -LiteralPath $target)
}

function Test-ConfigIncludeCached {
    param(
        [string]$AbsConfig,
        [string]$Ref
    )
    $key = Get-Sha256Hex -Text "$AbsConfig`n$Ref"
    $target = Join-Path (Join-Path $cacheDir 'config-includes') "$key.toml"
    return (Test-Path -LiteralPath $target -PathType Leaf)
}

function Test-AllIncludesCached {
    foreach ($pair in $pairs) {
        $inc = $pair.Include
        if ($pair.Kind -eq 'config') {
            if (-not (Test-ConfigIncludeCached -AbsConfig $pair.Config -Ref $inc)) { return $false }
            continue
        }
        if ($inc.StartsWith('git::')) {
            if (-not (Test-GitIncludeCached -Entry $inc)) { return $false }
        } elseif ($inc.StartsWith('oci::')) {
            $ociKey = Get-Sha256Hex -Text $inc.Substring(5)
            $ociDir = Join-Path (Join-Path $cacheDir 'remote-oci-tasks-cache') $ociKey
            if (-not ((Test-Path -LiteralPath $ociDir -PathType Container) -and (Get-ChildItem -LiteralPath $ociDir -Force | Select-Object -First 1))) {
                return $false
            }
        } elseif ($inc.StartsWith('zip::')) {
            $zipKey = Get-Sha256Hex -Text $inc.Substring(5)
            $zipDir = Join-Path (Join-Path $cacheDir 'remote-zip-tasks-cache') $zipKey
            if (-not ((Test-Path -LiteralPath $zipDir -PathType Container) -and (Get-ChildItem -LiteralPath $zipDir -Force | Select-Object -First 1))) {
                return $false
            }
        } else {
            return $false
        }
    }
    return $true
}

if (Test-AllIncludesCached) {
    Write-HasFiles 'true'
    exit 0
}

$miseCmd = Get-Command mise -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -eq $miseCmd) {
    [Console]::Error.WriteLine('mise unavailable; skipping remote task cache warm-up')
    Write-HasFiles 'false'
    exit 0
}

$warmupTimeoutSec = 60
if ($env:MISE_REMOTE_TASKS_WARMUP_TIMEOUT -match '^[1-9][0-9]{0,3}$') {
    $parsedTimeout = [int]$env:MISE_REMOTE_TASKS_WARMUP_TIMEOUT
    if ($parsedTimeout -le 3600) { $warmupTimeoutSec = $parsedTimeout }
}

$psi = [Diagnostics.ProcessStartInfo]::new($miseCmd.Source)
$psi.Arguments = 'tasks ls'
$psi.WorkingDirectory = [IO.Path]::GetFullPath($workDir)
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.UseShellExecute = $false
$proc = $null
$warmOk = $false
try {
    $proc = [Diagnostics.Process]::Start($psi)
    $proc.BeginOutputReadLine()
    $proc.BeginErrorReadLine()
    if (-not $proc.WaitForExit($warmupTimeoutSec * 1000)) {
        try { $proc.Kill($true) } catch {}
        [Console]::Error.WriteLine('Remote task cache warm-up timed out; skipping cache save')
    } elseif ($proc.ExitCode -ne 0) {
        [Console]::Error.WriteLine("Remote task cache warm-up failed (exit $($proc.ExitCode)); skipping cache save")
    } else {
        $warmOk = $true
    }
} catch {
    [Console]::Error.WriteLine('Remote task cache warm-up failed; skipping cache save')
} finally {
    if ($null -ne $proc) { $proc.Dispose() }
}

if (-not $warmOk) {
    Write-HasFiles 'false'
    exit 0
}

if (Test-AllIncludesCached) {
    Write-HasFiles 'true'
} else {
    [Console]::Error.WriteLine('Remote task catalogs remain incomplete after warm-up; skipping cache save')
    Write-HasFiles 'false'
}
exit 0
