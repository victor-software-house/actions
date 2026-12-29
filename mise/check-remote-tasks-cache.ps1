# Verifies that every discovered remote task include (`git::`, `oci::`, `zip::`)
# is present on disk inside mise's remote task cache before saving the cache on
# Windows runners.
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

$includes = Get-RemoteIncludes -WorkDir $workDir -RepoRoot $repoRoot -OsSuffix 'windows' -MiseEnvList $miseEnvList
if (-not $includes -or $includes.Count -eq 0) {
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

$allPresent = 'true'
foreach ($inc in $includes) {
    if ($inc.StartsWith('git::')) {
        if (-not (Test-GitIncludeCached -Entry $inc)) {
            $allPresent = 'false'
            break
        }
    } elseif ($inc.StartsWith('oci::')) {
        $ociRef = $inc.Substring(5)
        $ociKey = Get-Sha256Hex -Text $ociRef
        $ociDir = Join-Path (Join-Path $cacheDir 'remote-oci-tasks-cache') $ociKey
        if (-not ((Test-Path -LiteralPath $ociDir -PathType Container) -and (Get-ChildItem -LiteralPath $ociDir -Force | Select-Object -First 1))) {
            $allPresent = 'false'
            break
        }
    } elseif ($inc.StartsWith('zip::')) {
        $zipUrl = $inc.Substring(5)
        $zipKey = Get-Sha256Hex -Text $zipUrl
        $zipDir = Join-Path (Join-Path $cacheDir 'remote-zip-tasks-cache') $zipKey
        if (-not ((Test-Path -LiteralPath $zipDir -PathType Container) -and (Get-ChildItem -LiteralPath $zipDir -Force | Select-Object -First 1))) {
            $allPresent = 'false'
            break
        }
    } else {
        $allPresent = 'false'
        break
    }
}

Write-HasFiles $allPresent
exit 0
