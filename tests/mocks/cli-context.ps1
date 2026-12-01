param(
    [string]$ManifestFile,
    [string[]]$Include,
    [string]$OutputFile,
    [int]$MaxTotalChars,
    [int]$MaxFileBytes
)

# CLI mock of build-context.ps1 (Phase 3 B8; AC-319, AC-320). Appends
# "context|<Key>=<value>|..." (bound parameters, keys in ordinal order, an array joined
# with commas, backslash, CR and LF escaped) to AI_HARNESS_TEST_RECORD_FILE, then runs the
# REAL scripts\build-context.ps1 with the same parameters: every guard is the real
# script's, a throw propagates, no exit code stays no code.

$recordFile = $env:AI_HARNESS_TEST_RECORD_FILE
if (-not [string]::IsNullOrWhiteSpace($recordFile)) {
    $entry = "context"
    $keys = [string[]]@($PSBoundParameters.Keys)
    [Array]::Sort($keys, [System.StringComparer]::Ordinal)
    foreach ($key in $keys) {
        $raw = $PSBoundParameters[$key]
        if ($raw -is [array]) { $raw = (@($raw) -join ',') }
        $value = ([string]$raw).Replace('\', '\\').Replace("`r", '\r').Replace("`n", '\n')
        $entry += "|$key=$value"
    }
    [System.IO.File]::AppendAllText($recordFile, "$entry`r`n", (New-Object System.Text.UTF8Encoding($false)))
}

$global:LASTEXITCODE = $null
& (Join-Path $PSScriptRoot "..\..\scripts\build-context.ps1") @PSBoundParameters
if ($null -ne $global:LASTEXITCODE) { exit $global:LASTEXITCODE }
