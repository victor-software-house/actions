# Shared PowerShell helpers for discovering, keying, and parsing mise remote
# task and config includes (git::, oci::, zip::) on Windows runners.

function Get-Sha256Hex {
    param([string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    $digest = [Security.Cryptography.SHA256]::HashData($bytes)
    return ([BitConverter]::ToString($digest) -replace '-', '').ToLowerInvariant()
}

function Resolve-MiseCacheDir {
    if ($env:MISE_CACHE_DIR) { return $env:MISE_CACHE_DIR }
    if ($env:XDG_CACHE_HOME) { return Join-Path $env:XDG_CACHE_HOME 'mise' }
    if ($env:TEMP) { return Join-Path $env:TEMP 'mise' }
    return Join-Path ([IO.Path]::GetTempPath()) 'mise'
}

function Get-RemoteConfigDirs {
    param(
        [string]$WorkDir,
        [string]$RepoRoot
    )
    $wd = if ($WorkDir) { $WorkDir.TrimEnd('\', '/') } else { '.' }
    if (-not $wd) { $wd = '.' }
    $root = if ($RepoRoot) { $RepoRoot.TrimEnd('\', '/') } else { '' }

    $dirs = [Collections.Generic.List[string]]::new()
    if ([IO.Path]::IsPathRooted($wd)) {
        if ($root -and $wd.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase)) {
            $cur = $wd
            while ($cur) {
                $dirs.Add($cur)
                if ([StringComparer]::OrdinalIgnoreCase.Equals($cur, $root)) { break }
                $parent = Split-Path -Path $cur -Parent
                if (-not $parent -or $parent -eq $cur) { break }
                $cur = $parent
            }
            $dirs.Reverse()
        } else {
            $dirs.Add($wd)
        }
        return $dirs
    }

    $norm = $wd -replace '\\', '/'
    while ($norm.StartsWith('./')) { $norm = $norm.Substring(2) }
    if (-not $norm) { $norm = '.' }
    if ($norm -eq '.') {
        $dirs.Add('.')
        return $dirs
    }
    $cur = $norm
    while ($true) {
        $dirs.Add($cur)
        if ($cur -eq '.') { break }
        $idx = $cur.LastIndexOf('/')
        $cur = if ($idx -lt 0) { '.' } else { $cur.Substring(0, $idx) }
    }
    $dirs.Reverse()
    return $dirs
}

function Get-ActiveConfigsInDir {
    param(
        [string]$Dir,
        [string]$OsSuffix,
        [string]$MiseEnvList
    )
    $list = [Collections.Generic.List[string]]::new()
    foreach ($baseCfg in @(
        (Join-Path $Dir 'mise.toml'),
        (Join-Path $Dir '.mise.toml'),
        (Join-Path $Dir '.config/mise/config.toml'),
        (Join-Path $Dir '.mise/config.toml')
    )) {
        if (Test-Path -LiteralPath $baseCfg -PathType Leaf) { $list.Add($baseCfg) }
    }
    $confDir = Join-Path $Dir '.config/mise/conf.d'
    if (Test-Path -LiteralPath $confDir -PathType Container) {
        foreach ($f in (Get-ChildItem -LiteralPath $confDir -Filter '*.toml' -File | Sort-Object Name)) {
            $list.Add($f.FullName)
        }
    }
    if ($OsSuffix) {
        foreach ($osCfg in @(
            (Join-Path $Dir "mise.$OsSuffix.toml"),
            (Join-Path $Dir ".mise.$OsSuffix.toml"),
            (Join-Path $Dir ".config/mise/config.$OsSuffix.toml")
        )) {
            if (Test-Path -LiteralPath $osCfg -PathType Leaf) { $list.Add($osCfg) }
        }
    }
    if ($MiseEnvList) {
        foreach ($envName in ($MiseEnvList.Split(',') | Where-Object { $_ -ne '' })) {
            foreach ($envCfg in @(
                (Join-Path $Dir "mise.$envName.toml"),
                (Join-Path $Dir ".mise.$envName.toml"),
                (Join-Path $Dir ".config/mise/config.$envName.toml")
            )) {
                if (Test-Path -LiteralPath $envCfg -PathType Leaf) { $list.Add($envCfg) }
            }
        }
    }
    return $list
}

function Get-TypedRemoteIncludesFromFile {
    param([string]$FilePath)
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return @() }
    $out = [Collections.Generic.List[object]]::new()
    $state = 'normal'
    $buf = [Text.StringBuilder]::new()
    $trimWs = $false
    $firstNl = $false
    $inTable = $false
    $inConfigInclude = $false
    $bracketDepth = 0
    $braceDepth = 0

    $emit = {
        param([string]$val)
        if ($val -match '[\r\n\s]') { return }
        if ($val -match '^git::.*//' -or $val -match '^oci::' -or $val -match '^zip::https?://') {
            $kind = if ($inConfigInclude) { 'config' } else { 'task' }
            $out.Add([pscustomobject]@{ Kind = $kind; Include = $val })
        }
    }

    foreach ($rawLine in [IO.File]::ReadLines($FilePath)) {
        $line = $rawLine.TrimEnd("`r")
        if ($state -eq 'normal' -and $bracketDepth -eq 0 -and $braceDepth -eq 0) {
            if ($line -match '^[ \t]*\[') {
                $inTable = $true
                $inConfigInclude = $false
            } elseif (-not $inTable -and $line -match '^[ \t]*("include"|''include''|include)[ \t]*=') {
                $inConfigInclude = $true
            } elseif ($line -notmatch '^[ \t]*(#.*)?$') {
                $inConfigInclude = $false
            }
        }
        $n = $line.Length
        $i = 0
        if ($state -eq 'ml_basic' -or $state -eq 'ml_literal') {
            if ($firstNl) {
                $firstNl = $false
            } elseif (-not $trimWs) {
                [void]$buf.Append("`n")
            }
        }
        while ($i -lt $n) {
            $c = $line[$i]
            if ($state -eq 'normal') {
                if ($c -eq '#') { break }
                if ($c -eq '[') { $bracketDepth++; $i++; continue }
                if ($c -eq ']') { if ($bracketDepth -gt 0) { $bracketDepth-- }; $i++; continue }
                if ($c -eq '{') { $braceDepth++; $i++; continue }
                if ($c -eq '}') { if ($braceDepth -gt 0) { $braceDepth-- }; $i++; continue }
                if ($i + 2 -lt $n -and $line.Substring($i, 3) -eq '"""') {
                    $state = 'ml_basic'
                    [void]$buf.Clear()
                    $trimWs = $false
                    $firstNl = ($i + 3 -ge $n)
                    $i += 3
                    continue
                }
                if ($i + 2 -lt $n -and $line.Substring($i, 3) -eq "'''") {
                    $state = 'ml_literal'
                    [void]$buf.Clear()
                    $trimWs = $false
                    $firstNl = ($i + 3 -ge $n)
                    $i += 3
                    continue
                }
                if ($c -eq '"') {
                    $state = 'basic'
                    [void]$buf.Clear()
                    $i++
                    continue
                }
                if ($c -eq "'") {
                    $state = 'literal'
                    [void]$buf.Clear()
                    $i++
                    continue
                }
                $i++
            } elseif ($state -eq 'basic') {
                if ($c -eq '\' -and $i + 1 -lt $n) {
                    $nxt = $line[$i + 1]
                    if ($nxt -eq 'n') { [void]$buf.Append("`n") }
                    elseif ($nxt -eq 't') { [void]$buf.Append("`t") }
                    else { [void]$buf.Append($nxt) }
                    $i += 2
                    continue
                }
                if ($c -eq '"') {
                    & $emit $buf.ToString()
                    $state = 'normal'
                    $i++
                    continue
                }
                [void]$buf.Append($c)
                $i++
            } elseif ($state -eq 'literal') {
                if ($c -eq "'") {
                    & $emit $buf.ToString()
                    $state = 'normal'
                    $i++
                    continue
                }
                [void]$buf.Append($c)
                $i++
            } elseif ($state -eq 'ml_basic') {
                if ($trimWs) {
                    if ($c -eq ' ' -or $c -eq "`t") { $i++; continue }
                    $trimWs = $false
                }
                if ($i + 2 -lt $n -and $line.Substring($i, 3) -eq '"""') {
                    & $emit $buf.ToString()
                    $state = 'normal'
                    $i += 3
                    continue
                }
                if ($c -eq '\') {
                    $rest = $line.Substring($i + 1)
                    if ($rest -match '^[ \t]*$') {
                        $trimWs = $true
                        break
                    }
                    if ($i + 1 -lt $n) {
                        $nxt = $line[$i + 1]
                        if ($nxt -eq 'n') { [void]$buf.Append("`n") }
                        elseif ($nxt -eq 't') { [void]$buf.Append("`t") }
                        else { [void]$buf.Append($nxt) }
                        $i += 2
                        continue
                    }
                }
                [void]$buf.Append($c)
                $i++
            } elseif ($state -eq 'ml_literal') {
                if ($i + 2 -lt $n -and $line.Substring($i, 3) -eq "'''") {
                    & $emit $buf.ToString()
                    $state = 'normal'
                    $i += 3
                    continue
                }
                [void]$buf.Append($c)
                $i++
            }
        }
        if ($state -eq 'basic' -or $state -eq 'literal') {
            $state = 'normal'
        }
    }
    return $out
}

function Get-RemoteIncludesFromFile {
    param([string]$FilePath)
    return @((Get-TypedRemoteIncludesFromFile -FilePath $FilePath) | ForEach-Object { $_.Include })
}

function Get-RemoteIncludes {
    param(
        [string]$WorkDir,
        [string]$RepoRoot,
        [string]$OsSuffix,
        [string]$MiseEnvList
    )
    $set = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($dir in (Get-RemoteConfigDirs -WorkDir $WorkDir -RepoRoot $RepoRoot)) {
        foreach ($cfg in (Get-ActiveConfigsInDir -Dir $dir -OsSuffix $OsSuffix -MiseEnvList $MiseEnvList)) {
            foreach ($inc in (Get-RemoteIncludesFromFile -FilePath $cfg)) {
                [void]$set.Add($inc)
            }
        }
    }
    return [string[]]($set | Sort-Object -CaseSensitive)
}

function Get-RemoteTaskIncludes {
    param(
        [string]$WorkDir,
        [string]$RepoRoot,
        [string]$OsSuffix,
        [string]$MiseEnvList
    )
    $set = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($dir in (Get-RemoteConfigDirs -WorkDir $WorkDir -RepoRoot $RepoRoot)) {
        foreach ($cfg in (Get-ActiveConfigsInDir -Dir $dir -OsSuffix $OsSuffix -MiseEnvList $MiseEnvList)) {
            foreach ($item in (Get-TypedRemoteIncludesFromFile -FilePath $cfg)) {
                if ($item.Kind -eq 'task') {
                    [void]$set.Add($item.Include)
                }
            }
        }
    }
    return [string[]]($set | Sort-Object -CaseSensitive)
}

function Test-ValidRemoteGitPath {
    param([string]$RelPath)
    if (-not $RelPath) { return $false }
    if ($RelPath.Contains('\') -or $RelPath -match '^[A-Za-z]:' -or $RelPath.StartsWith('/') -or $RelPath.EndsWith('/')) {
        return $false
    }
    foreach ($seg in $RelPath.Split('/')) {
        if (-not $seg -or $seg -eq '.' -or $seg -eq '..') { return $false }
    }
    return $true
}

function Parse-PinnedGitHubGitInclude {
    param([string]$Entry)
    if ($Entry -notmatch '^git::(https://github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)\.git)//([^?]+)\?ref=([0-9a-f]{40})(?:&.*)?$') {
        return $null
    }
    $relPath = $Matches[4]
    if (-not (Test-ValidRemoteGitPath -RelPath $relPath)) { return $null }
    return [pscustomobject]@{
        Url   = $Matches[1]
        Owner = $Matches[2]
        Repo  = $Matches[3]
        Path  = $relPath
        Sha   = $Matches[5]
    }
}

function Test-RemoteIncludeImmutable {
    param([string]$Entry)
    if ($Entry.StartsWith('git::')) {
        return ($Entry -match '\?ref=[0-9a-f]{40}(?:&|$)')
    }
    if ($Entry.StartsWith('oci::')) {
        return ($Entry -match '@sha256:[0-9a-f]{64}$')
    }
    return $false
}

function Get-RemoteTasksCacheKey {
    param(
        [string]$OsSuffix,
        [string[]]$Includes,
        [string]$UtcDay = ([DateTime]::UtcNow.ToString('yyyy-MM-dd'))
    )
    if (-not $Includes -or $Includes.Count -eq 0) { return '' }
    $keyOs = if ($OsSuffix) { $OsSuffix } else { 'windows' }
    $digest = Get-Sha256Hex -Text (($Includes -join "`n") + "`n")
    $immutable = $true
    foreach ($inc in $Includes) {
        if (-not (Test-RemoteIncludeImmutable -Entry $inc)) {
            $immutable = $false
            break
        }
    }
    if ($immutable) {
        return "mise-remote-tasks-v1-$keyOs-$digest"
    }
    return "mise-remote-tasks-v1-$keyOs-$digest-$UtcDay"
}

function Get-GitHubMirrorFromReplacements {
    param([string]$RawJson)
    if (-not $RawJson) { return $null }
    try {
        $obj = $RawJson | ConvertFrom-Json -AsHashtable
    } catch {
        return $null
    }
    $target = $obj['https://github.com/']
    if (-not ($target -is [string]) -or -not $target) { return $null }
    if ($target -match '[^A-Za-z0-9._~:/@\[\]-]') { return $null }
    if ($target -notmatch '^(https?)://(?:([^@]+)@)?(.+?)/?$') { return $null }
    return [pscustomobject]@{
        Base = "$($Matches[1])://$($Matches[3])"
        Auth = if ($Matches[2]) { $Matches[2] } else { '' }
    }
}

function Get-RemoteTasksWarmupPendingFile {
    param([string]$CacheDir)
    if (-not $env:RUNNER_TEMP -or -not $CacheDir) { return $null }
    $keyInput = $CacheDir.TrimEnd('\', '/')
    if (-not $keyInput) { $keyInput = $CacheDir }
    $cacheId = Get-Sha256Hex -Text $keyInput
    return Join-Path $env:RUNNER_TEMP "mise-remote-tasks-warmup-$cacheId.pending"
}

function Remove-WarmupEntries {
    param([string[]]$Paths)
    $allRemoved = $true
    foreach ($target in $Paths) {
        if (-not $target) { continue }
        if (Test-Path -LiteralPath $target) {
            Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $target) {
            $allRemoved = $false
        }
    }
    return $allRemoved
}

function Clear-WarmupPendingFile {
    param([string]$PendingFile)
    if (-not $PendingFile -or -not (Test-Path -LiteralPath $PendingFile -PathType Leaf)) {
        return $true
    }
    [string[]]$targets = @([IO.File]::ReadAllLines($PendingFile))
    if (Remove-WarmupEntries -Paths $targets) {
        Remove-Item -LiteralPath $PendingFile -Force -ErrorAction SilentlyContinue
        return $true
    }
    [string[]]$surviving = @($targets | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
    $tmpFile = "$PendingFile.tmp.$PID.$([Guid]::NewGuid().ToString('N'))"
    try {
        [IO.File]::WriteAllLines($tmpFile, $surviving, [Text.UTF8Encoding]::new($false))
        [IO.File]::Move($tmpFile, $PendingFile, $true)
    } catch {
        Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue
    }
    return $false
}

function Clear-InterruptedWarmupEntries {
    param([string]$CacheDir)
    $pendingFile = Get-RemoteTasksWarmupPendingFile -CacheDir $CacheDir
    if (-not $pendingFile -or -not (Test-Path -LiteralPath $pendingFile -PathType Leaf)) {
        return $true
    }
    if (-not (Clear-WarmupPendingFile -PendingFile $pendingFile)) {
        [Console]::Error.WriteLine('Could not discard partial remote task cache entries; keeping cleanup marker')
        return $false
    }
    [Console]::Error.WriteLine('Discarded partial remote task cache entries from interrupted warm-up')
    return $true
}
