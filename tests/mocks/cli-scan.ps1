param(
    [string]$RootPath,
    [string]$OutputFile
)

# CLI mock of scan-repository.ps1 (Phase 3 B8; AC-319, AC-320). Appends
# "scan|<Key>=<value>|..." (bound parameters, keys in ordinal order, backslash, CR and LF
# escaped, as the scenario mocks do) to AI_HARNESS_TEST_RECORD_FILE, then runs the REAL
# scripts\scan-repository.ps1 with the same parameters, so the recorded order of the stage
# calls is real and the stage outcome is the real script's (a throw propagates, no exit
# code stays no code).

$recordFile = $env:AI_HARNESS_TEST_RECORD_FILE
if (-not [string]::IsNullOrWhiteSpace($recordFile)) {
    $entry = "scan"
    $keys = [string[]]@($PSBoundParameters.Keys)
    [Array]::Sort($keys, [System.StringComparer]::Ordinal)
    foreach ($key in $keys) {
        $value = ([string]$PSBoundParameters[$key]).Replace('\', '\\').Replace("`r", '\r').Replace("`n", '\n')
        $entry += "|$key=$value"
    }
    [System.IO.File]::AppendAllText($recordFile, "$entry`r`n", (New-Object System.Text.UTF8Encoding($false)))
}

$global:LASTEXITCODE = $null
& (Join-Path $PSScriptRoot "..\..\scripts\scan-repository.ps1") @PSBoundParameters
if ($null -ne $global:LASTEXITCODE) { exit $global:LASTEXITCODE }
