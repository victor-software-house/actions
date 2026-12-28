# Resolves and validates the mise CalVer release to install on Windows runners.
# Dot-source with $env:MISE_RESOLVE_SOURCE_ONLY = '1' to import functions only.
$ErrorActionPreference = 'Stop'

# Exact jdx/mise CalVer pattern: YYYY.M.P with no leading zeros on month/patch.
# \A and \z anchor the entire string so trailing newlines cannot bypass -match.
$script:MiseCalVerRegex = '\A[0-9]{4}\.(1[0-2]|[1-9])\.(0|[1-9][0-9]*)\z'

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

function Test-MiseVersion {
    param([string]$Version)
    return ($Version -match $script:MiseCalVerRegex)
}

function Find-MinVersionInDir {
    param([string]$Dir)
    foreach ($cfg in @("$Dir/mise.toml", "$Dir/.config/mise/config.toml")) {
        $found = Get-MinVersion -FilePath $cfg
        if ($found) { return $found }
    }
    $confDir = Join-Path $Dir '.config/mise/conf.d'
    if (Test-Path -LiteralPath $confDir -PathType Container) {
        foreach ($f in (Get-ChildItem -LiteralPath $confDir -Filter '*.toml' -File | Sort-Object Name)) {
            $found = Get-MinVersion -FilePath $f.FullName
            if ($found) { return $found }
        }
    }
    return ''
}

function Resolve-MiseVersion {
    param(
        [string]$ExplicitVersion = '',
        [string]$WorkDir = '.'
    )
    if (-not $WorkDir) { $WorkDir = '.' }

    $resolved = $ExplicitVersion
    if (-not $resolved) {
        $resolved = Find-MinVersionInDir -Dir $WorkDir
    }
    if (-not $resolved -and $WorkDir -ne '.') {
        $resolved = Find-MinVersionInDir -Dir '.'
    }

    if (-not $resolved) {
        Write-Error "No mise version input was provided and no top-level min_version was found in mise.toml or .config/mise/conf.d/*.toml (checked $WorkDir and repository root)"
        exit 1
    }

    if (-not (Test-MiseVersion -Version $resolved)) {
        Write-Error "Invalid mise version $resolved (expected CalVer YYYY.M.P such as 2026.12.20)"
        exit 1
    }

    return $resolved
}

if ($env:MISE_RESOLVE_SOURCE_ONLY -ne '1') {
    $inputVersion = if ($env:INPUT_VERSION) { $env:INPUT_VERSION } else { '' }
    $workDir = if ($env:WORK_DIR) { $env:WORK_DIR } else { '.' }
    $version = Resolve-MiseVersion -ExplicitVersion $inputVersion -WorkDir $workDir
    if ($env:GITHUB_OUTPUT) {
        [IO.File]::AppendAllText($env:GITHUB_OUTPUT, "version=$version`n", [Text.UTF8Encoding]::new($false))
    } else {
        Write-Output $version
    }
}
