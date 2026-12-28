# Prepares mise cache inputs on Windows runners before mise-action runs.
# Persists MISE_DISABLE_TOOLS and writes a deterministic lockfile cache key.
$ErrorActionPreference = 'Stop'

$inputVersion = if ($env:INPUT_VERSION) { $env:INPUT_VERSION } else { '' }
$workDir = if ($env:WORK_DIR) { $env:WORK_DIR } else { '.' }
$installMode = if ($env:INSTALL_MODE) { $env:INSTALL_MODE } else { 'true' }
$cacheKeyInput = if ($env:CACHE_KEY_INPUT) { $env:CACHE_KEY_INPUT } else { '' }
$miseEnvList = if ($env:INPUT_MISE_ENV) { $env:INPUT_MISE_ENV } elseif ($env:MISE_ENV) { $env:MISE_ENV } else { '' }
$disableTools = if ($env:MISE_DISABLE_TOOLS) { $env:MISE_DISABLE_TOOLS } else { '' }
$osSuffix = 'windows'

function Get-MinVersion {
    param([string]$FilePath)
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return '' }
    foreach ($raw in [IO.File]::ReadLines($FilePath)) {
        if ($raw -match '^\s*\[') { break }
        if ($raw -match '^\s*min_version\s*=\s*"([^"]+)"') { return $Matches[1] }
        if ($raw -match "^\s*min_version\s*=\s*'([^']+)'") { return $Matches[1] }
    }
    return ''
}

$resolvedVersion = $inputVersion
if (-not $resolvedVersion) {
    foreach ($cfg in @("$workDir/mise.toml", "$workDir/.config/mise/config.toml", './mise.toml', './.config/mise/config.toml')) {
        $resolvedVersion = Get-MinVersion -FilePath $cfg
        if ($resolvedVersion) { break }
    }
}
if (-not $resolvedVersion) {
    Write-Error "No mise version input was provided and no top-level min_version was found in mise.toml (checked $workDir and repository root)"
    exit 1
}
if ($resolvedVersion -notmatch '^[0-9]{4}\.(1[0-2]|[1-9])\.(0|[1-9][0-9]*)$') {
    Write-Error "Invalid mise version $resolvedVersion (expected CalVer YYYY.M.P such as 2026.12.20)"
    exit 1
}

if ($disableTools -and $env:GITHUB_ENV) {
    [IO.File]::AppendAllText($env:GITHUB_ENV, "MISE_DISABLE_TOOLS=$disableTools`n", [Text.UTF8Encoding]::new($false))
}

function Get-ToolsSection {
    param([string]$FilePath)
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return @() }
    $inTools = $false
    $out = [Collections.Generic.List[string]]::new()
    foreach ($raw in [IO.File]::ReadLines($FilePath)) {
        if ($raw -match '^\s*\[') {
            $hdr = ($raw -replace '#.*$', '').TrimEnd()
            $inTools = $hdr -match '^\s*\[tools(\..+)?\]$'
            if ($inTools) { $out.Add($hdr) }
            continue
        }
        if ($inTools) {
            $trimmed = $raw.TrimStart()
            if ($trimmed -eq '' -or $trimmed.StartsWith('#')) { continue }
            $out.Add($trimmed)
        }
    }
    return $out
}

function Get-ActiveConfigs {
    $list = [Collections.Generic.List[string]]::new()
    if ($miseEnvList) {
        $envs = @($miseEnvList.Split(',') | Where-Object { $_ -ne '' })
        [Array]::Reverse($envs)
        foreach ($envName in $envs) {
            $list.Add("$workDir/mise.$envName.toml")
            $list.Add("$workDir/.config/mise/config.$envName.toml")
        }
    }
    $list.Add("$workDir/mise.$osSuffix.toml")
    $list.Add("$workDir/.config/mise/config.$osSuffix.toml")
    $list.Add("$workDir/mise.toml")
    $list.Add("$workDir/.config/mise/config.toml")
    $confDir = Join-Path $workDir '.config/mise/conf.d'
    if (Test-Path -LiteralPath $confDir -PathType Container) {
        foreach ($f in (Get-ChildItem -LiteralPath $confDir -Filter '*.toml' -File | Sort-Object Name)) {
            $list.Add("$workDir/.config/mise/conf.d/$($f.Name)")
        }
    }
    return $list
}

$lockHash = ''
$cacheKeyOut = ''

if (-not $cacheKeyInput) {
    $locks = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($base in @($workDir, "$workDir/.config/mise")) {
        $candidates = [Collections.Generic.List[string]]::new()
        $candidates.Add("$base/mise.lock")
        $candidates.Add("$base/mise.$osSuffix.lock")
        if ($miseEnvList) {
            foreach ($envName in ($miseEnvList.Split(',') | Where-Object { $_ -ne '' })) {
                $candidates.Add("$base/mise.$envName.lock")
            }
        }
        foreach ($cand in $candidates) {
            if (Test-Path -LiteralPath $cand -PathType Leaf) {
                [void]$locks.Add($cand)
            }
        }
    }

    if ($locks.Count -gt 0) {
        $sortedLocks = [string[]]($locks | Sort-Object -CaseSensitive)
        $existingConfigs = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($cfg in (Get-ActiveConfigs)) {
            if (Test-Path -LiteralPath $cfg -PathType Leaf) {
                [void]$existingConfigs.Add($cfg)
            }
        }
        $sortedConfigs = [string[]]($existingConfigs | Sort-Object -CaseSensitive)

        $sb = [Text.StringBuilder]::new()
        [void]$sb.Append("install=$installMode`n")
        [void]$sb.Append("disable=$disableTools`n")
        foreach ($lf in $sortedLocks) {
            [void]$sb.Append("--- lock $lf ---`n")
            $raw = [IO.File]::ReadAllText($lf) -replace "`r`n", "`n"
            [void]$sb.Append($raw)
        }
        foreach ($cfg in $sortedConfigs) {
            $toolsBlock = Get-ToolsSection -FilePath $cfg
            if ($toolsBlock.Count -gt 0) {
                [void]$sb.Append("--- tools $cfg ---`n")
                foreach ($line in $toolsBlock) {
                    [void]$sb.Append("$line`n")
                }
            }
        }

        $bytes = [Text.Encoding]::UTF8.GetBytes($sb.ToString())
        $digest = [Security.Cryptography.SHA256]::HashData($bytes)
        $lockHash = ([BitConverter]::ToString($digest) -replace '-', '').ToLowerInvariant()
        $cacheKeyOut = "{{cache_key_prefix}}-{{platform}}{{#if version}}-{{version}}{{/if}}{{#if mise_env}}-{{mise_env}}{{/if}}{{#if install_args_hash}}-{{install_args_hash}}{{/if}}{{#if plugins_hash}}-{{plugins_hash}}{{/if}}-lock-$lockHash"
    }
}

if ($env:GITHUB_OUTPUT) {
    $out = "version=$resolvedVersion`ndisable_tools=$disableTools`nlock_hash=$lockHash`ncache_key=$cacheKeyOut`n"
    [IO.File]::AppendAllText($env:GITHUB_OUTPUT, $out, [Text.UTF8Encoding]::new($false))
}
