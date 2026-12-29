# Pre-hydrates pinned GitHub `git::` mise task checkouts into mise's
# remote-git-tasks-cache directory on Windows runners using immutable commit
# tarballs (`/<owner>/<repo>/archive/<sha>.tar.gz`).
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'remote-tasks-lib.ps1')

$workDir = if ($env:WORK_DIR) { $env:WORK_DIR } else { '.' }
$repoRoot = if ($env:GITHUB_WORKSPACE) { $env:GITHUB_WORKSPACE } else { '' }
$miseEnvList = if ($env:INPUT_MISE_ENV) { $env:INPUT_MISE_ENV } elseif ($env:MISE_ENV) { $env:MISE_ENV } else { '' }

$cacheDir = Resolve-MiseCacheDir
$gitCacheRoot = Join-Path $cacheDir 'remote-git-tasks-cache'

$includes = Get-RemoteTaskIncludes -WorkDir $workDir -RepoRoot $repoRoot -OsSuffix 'windows' -MiseEnvList $miseEnvList
if (-not $includes -or $includes.Count -eq 0) { exit 0 }

$parsed = [Collections.Generic.List[object]]::new()
foreach ($inc in $includes) {
    $item = Parse-PinnedGitHubGitInclude -Entry $inc
    if ($null -ne $item) { $parsed.Add($item) }
}
if ($parsed.Count -eq 0) { exit 0 }

$mirror = Get-GitHubMirrorFromReplacements -RawJson $env:MISE_URL_REPLACEMENTS
$githubBase = if ($env:MISE_HYDRATE_GITHUB_BASE) { $env:MISE_HYDRATE_GITHUB_BASE.TrimEnd('/') } else { 'https://github.com' }

function Test-ExtractedPath {
    param(
        [string]$Root,
        [string]$RelPath
    )
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return $false }
    $current = $Root
    foreach ($segment in $RelPath.Split('/')) {
        if (-not $segment -or $segment -eq '.' -or $segment -eq '..') { return $false }
        $current = Join-Path $current $segment
        if (-not (Test-Path -LiteralPath $current)) { return $false }
        $item = Get-Item -LiteralPath $current -Force
        if ($item.LinkType) { return $false }
    }
    $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $targetFull = [IO.Path]::GetFullPath($current)
    return ($targetFull -eq $rootFull -or $targetFull.StartsWith("$rootFull\", [StringComparison]::OrdinalIgnoreCase))
}

function Invoke-TarballDownload {
    param(
        [string]$Owner,
        [string]$Repo,
        [string]$Sha,
        [string]$OutFile
    )
    $archiveRel = "$Owner/$Repo/archive/$Sha.tar.gz"
    if ($null -ne $mirror) {
        $cfgLines = [Collections.Generic.List[string]]::new()
        $cfgLines.Add("url = `"$($mirror.Base)/$archiveRel`"")
        if ($mirror.Auth) {
            $cfgLines.Add("user = `"$($mirror.Auth)`"")
        }
        $cfg = ($cfgLines -join "`n") + "`n"
        $cfg | & curl.exe -fsSL --connect-timeout 5 --max-time 20 --retry 2 --retry-max-time 30 --config - -o $OutFile 2>$null
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $OutFile -PathType Leaf)) {
            return 'mirror'
        }
        Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue
    }
    & curl.exe -fsSL --connect-timeout 5 --max-time 20 --retry 2 --retry-max-time 30 -o $OutFile "$githubBase/$archiveRel" 2>$null
    if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $OutFile -PathType Leaf)) {
        return 'github'
    }
    Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue
    return ''
}

[void](New-Item -ItemType Directory -Force -Path $gitCacheRoot)

$groups = $parsed | Group-Object -Property { "$($_.Url)`0$($_.Sha)" }
foreach ($group in $groups) {
    $first = $group.Group[0]
    $cacheKey = Get-Sha256Hex -Text "$($first.Url)$($first.Sha)"
    $dest = Join-Path $gitCacheRoot $cacheKey
    $shortSha = $first.Sha.Substring(0, 12)

    $allPresent = $true
    foreach ($entry in $group.Group) {
        if (-not (Test-ExtractedPath -Root $dest -RelPath $entry.Path)) {
            $allPresent = $false
            break
        }
    }
    if ($allPresent) { continue }

    $nonce = [Guid]::NewGuid().ToString('N')
    $tmpArchive = Join-Path $gitCacheRoot ".hydrate-$cacheKey.$nonce.tar.gz"
    $tmpDir = Join-Path $gitCacheRoot ".hydrate-$cacheKey.$nonce"
    [void](New-Item -ItemType Directory -Force -Path $tmpDir)

    $source = Invoke-TarballDownload -Owner $first.Owner -Repo $first.Repo -Sha $first.Sha -OutFile $tmpArchive
    if (-not $source) {
        Remove-Item -LiteralPath $tmpArchive, $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Output "Could not hydrate remote git task cache for $($first.Owner)/$($first.Repo)@$shortSha; leaving mise to clone it"
        continue
    }

    & tar.exe -xzf $tmpArchive --strip-components=1 -C $tmpDir 2>$null
    $tarExit = $LASTEXITCODE
    Remove-Item -LiteralPath $tmpArchive -Force -ErrorAction SilentlyContinue
    if ($tarExit -ne 0) {
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Output "Could not extract remote git task tarball for $($first.Owner)/$($first.Repo)@$shortSha; leaving mise to clone it"
        continue
    }

    $valid = $true
    foreach ($entry in $group.Group) {
        if (-not (Test-ExtractedPath -Root $tmpDir -RelPath $entry.Path)) {
            $valid = $false
            break
        }
    }
    if (-not $valid) {
        Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Output "Extracted archive for $($first.Owner)/$($first.Repo)@$shortSha lacked expected task path; leaving mise to clone it"
        continue
    }

    if (Test-Path -LiteralPath $dest) {
        Remove-Item -LiteralPath $dest -Recurse -Force -ErrorAction SilentlyContinue
    }
    Move-Item -LiteralPath $tmpDir -Destination $dest -Force
    if ($source -eq 'mirror') {
        Write-Output "Hydrated remote git task cache for $($first.Owner)/$($first.Repo)@$shortSha via release mirror"
    } else {
        Write-Output "Hydrated remote git task cache for $($first.Owner)/$($first.Repo)@$shortSha via GitHub archive"
    }
}

# Hydration is best-effort: do not leak a failed native curl/tar exit code to the step.
exit 0
