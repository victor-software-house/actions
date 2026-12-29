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

function Remove-WarmupEntries {
    param([string[]]$Paths)
    foreach ($target in $Paths) {
        if ($target -and (Test-Path -LiteralPath $target)) {
            Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

$pendingFile = $null
if ($env:RUNNER_TEMP) {
    [void][IO.Directory]::CreateDirectory($env:RUNNER_TEMP)
    $cacheKeyInput = $cacheDir.TrimEnd('\', '/')
    if (-not $cacheKeyInput) { $cacheKeyInput = $cacheDir }
    $cacheId = Get-Sha256Hex -Text $cacheKeyInput
    $pendingFile = Join-Path $env:RUNNER_TEMP "mise-remote-tasks-warmup-$cacheId.pending"
}

if ($pendingFile -and (Test-Path -LiteralPath $pendingFile -PathType Leaf)) {
    $staleTargets = [IO.File]::ReadAllLines($pendingFile)
    Remove-WarmupEntries -Paths $staleTargets
    Remove-Item -LiteralPath $pendingFile -Force -ErrorAction SilentlyContinue
    [Console]::Error.WriteLine('Discarded partial remote task cache entries from interrupted warm-up')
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

function Resolve-GitIncludeCachePaths {
    param([string]$Entry)
    $rest = $Entry.Substring(5)
    if ($rest -match '^(https?|ssh)://([^/].*?)//(.+)$') {
        $url = "$($Matches[1])://$($Matches[2])"
        $tail = $Matches[3]
    } elseif ($rest -match '^(.+?)//(.+)$') {
        $url = $Matches[1]
        $tail = $Matches[2]
    } else {
        return $null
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
    $repoDir = Join-Path (Join-Path $cacheDir 'remote-git-tasks-cache') $key
    $target = Join-Path $repoDir ($relPath -replace '/', [IO.Path]::DirectorySeparatorChar)
    return [pscustomobject]@{ RepoDir = $repoDir; Target = $target }
}

function Get-ConfigIncludeCachePath {
    param(
        [string]$AbsConfig,
        [string]$Ref
    )
    $key = Get-Sha256Hex -Text "$AbsConfig`n$Ref"
    return Join-Path (Join-Path $cacheDir 'config-includes') "$key.toml"
}

function Test-NonEmptyDir {
    param([string]$DirPath)
    return ((Test-Path -LiteralPath $DirPath -PathType Container) -and ($null -ne (Get-ChildItem -LiteralPath $DirPath -Force | Select-Object -First 1)))
}

function Test-AllIncludesCached {
    foreach ($pair in $pairs) {
        $inc = $pair.Include
        if ($pair.Kind -eq 'config') {
            $cfgTarget = Get-ConfigIncludeCachePath -AbsConfig $pair.Config -Ref $inc
            if (-not (Test-Path -LiteralPath $cfgTarget -PathType Leaf)) { return $false }
            continue
        }
        if ($inc.StartsWith('git::')) {
            $gitPaths = Resolve-GitIncludeCachePaths -Entry $inc
            if ($null -eq $gitPaths -or -not (Test-Path -LiteralPath $gitPaths.Target)) { return $false }
        } elseif ($inc.StartsWith('oci::')) {
            $ociKey = Get-Sha256Hex -Text $inc.Substring(5)
            $ociDir = Join-Path (Join-Path $cacheDir 'remote-oci-tasks-cache') $ociKey
            if (-not (Test-NonEmptyDir -DirPath $ociDir)) { return $false }
        } elseif ($inc.StartsWith('zip::')) {
            $zipKey = Get-Sha256Hex -Text $inc.Substring(5)
            $zipDir = Join-Path (Join-Path $cacheDir 'remote-zip-tasks-cache') $zipKey
            if (-not (Test-NonEmptyDir -DirPath $zipDir)) { return $false }
        } else {
            return $false
        }
    }
    return $true
}

function Get-MissingWarmupTargets {
    $targets = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($pair in $pairs) {
        $inc = $pair.Include
        if ($pair.Kind -eq 'config') {
            $cfgTarget = Get-ConfigIncludeCachePath -AbsConfig $pair.Config -Ref $inc
            if (-not (Test-Path -LiteralPath $cfgTarget -PathType Leaf)) { [void]$targets.Add($cfgTarget) }
            continue
        }
        if ($inc.StartsWith('git::')) {
            $gitPaths = Resolve-GitIncludeCachePaths -Entry $inc
            if ($null -ne $gitPaths -and -not (Test-Path -LiteralPath $gitPaths.RepoDir)) {
                [void]$targets.Add($gitPaths.RepoDir)
            }
        } elseif ($inc.StartsWith('oci::')) {
            $ociKey = Get-Sha256Hex -Text $inc.Substring(5)
            $ociDir = Join-Path (Join-Path $cacheDir 'remote-oci-tasks-cache') $ociKey
            if (-not (Test-NonEmptyDir -DirPath $ociDir)) { [void]$targets.Add($ociDir) }
        } elseif ($inc.StartsWith('zip::')) {
            $zipKey = Get-Sha256Hex -Text $inc.Substring(5)
            $zipDir = Join-Path (Join-Path $cacheDir 'remote-zip-tasks-cache') $zipKey
            if (-not (Test-NonEmptyDir -DirPath $zipDir)) { [void]$targets.Add($zipDir) }
        }
    }
    return [string[]]$targets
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

$missingTargets = Get-MissingWarmupTargets
if ($pendingFile) {
    $pendingTmp = "$pendingFile.tmp.$PID.$([Guid]::NewGuid().ToString('N'))"
    [IO.File]::WriteAllLines($pendingTmp, $missingTargets, [Text.UTF8Encoding]::new($false))
    [IO.File]::Move($pendingTmp, $pendingFile, $true)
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
        try {
            $proc.Kill($true)
            [void]$proc.WaitForExit(5000)
        } catch {}
        [Console]::Error.WriteLine('Remote task cache warm-up timed out; skipping cache save')
    } elseif ($proc.ExitCode -ne 0) {
        [Console]::Error.WriteLine("Remote task cache warm-up failed (exit $($proc.ExitCode)); skipping cache save")
    } else {
        $warmOk = $true
    }
} catch {
    [Console]::Error.WriteLine('Remote task cache warm-up failed; skipping cache save')
} finally {
    if ($null -ne $proc) {
        try {
            if (-not $proc.HasExited) {
                $proc.Kill($true)
                [void]$proc.WaitForExit(5000)
            }
        } catch {}
        $proc.Dispose()
    }
}

if (-not $warmOk) {
    Remove-WarmupEntries -Paths $missingTargets
    if ($pendingFile) {
        Remove-Item -LiteralPath $pendingFile -Force -ErrorAction SilentlyContinue
    }
    Write-HasFiles 'false'
    exit 0
}

if (Test-AllIncludesCached) {
    if ($pendingFile) {
        Remove-Item -LiteralPath $pendingFile -Force -ErrorAction SilentlyContinue
    }
    Write-HasFiles 'true'
} else {
    Remove-WarmupEntries -Paths $missingTargets
    if ($pendingFile) {
        Remove-Item -LiteralPath $pendingFile -Force -ErrorAction SilentlyContinue
    }
    [Console]::Error.WriteLine('Remote task catalogs remain incomplete after warm-up; skipping cache save')
    Write-HasFiles 'false'
}
exit 0
