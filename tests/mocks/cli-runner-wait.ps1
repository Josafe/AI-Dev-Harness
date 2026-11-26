param(
    [string]$Agent,
    [string]$Task,
    [string]$Model,
    [string]$OutputFile,
    [string]$ContextFile,
    [string]$Profile
)

# CLI mock of run-agent.ps1 that waits on event files (Phase 3 B6; AC-316). Not a suite.
#
# It writes "<name>.started" to the folder AI_HARNESS_TEST_EVENT_DIR (<name> is the leaf of
# -OutputFile without .md: the handshake, the run is in its first agent stage and holds
# its artifact lock). Then:
#   AI_HARNESS_TEST_EVENT_COUNT set to N > 0: waits until N "*.started" files exist in the
#     folder (each run waits for the others' start events), then runs cli-runner.ps1 with
#     the same parameters and passes its exit code on. Not reached within 90 s: exit 2,
#     no output.
#   otherwise: sleeps until the test kills the process (120 s at most, then exit 2 and no
#     output), so the run stays "running" with its lock held.

$eventDirectory = $env:AI_HARNESS_TEST_EVENT_DIR
if ([string]::IsNullOrWhiteSpace($eventDirectory)) {
    Write-Host "AI_HARNESS_TEST_EVENT_DIR is not set."
    exit 2
}
[void][System.IO.Directory]::CreateDirectory($eventDirectory)
$name = [System.IO.Path]::GetFileNameWithoutExtension($OutputFile)
[System.IO.File]::WriteAllText((Join-Path $eventDirectory ($name + ".started")), "started", (New-Object System.Text.UTF8Encoding($false)))

$count = 0
if (-not [string]::IsNullOrWhiteSpace($env:AI_HARNESS_TEST_EVENT_COUNT)) { $count = [int]$env:AI_HARNESS_TEST_EVENT_COUNT }
if ($count -le 0) {
    Start-Sleep -Seconds 120
    exit 2
}

$watch = [System.Diagnostics.Stopwatch]::StartNew()
while (@([System.IO.Directory]::GetFiles($eventDirectory, "*.started")).Count -lt $count) {
    if ($watch.Elapsed.TotalSeconds -gt 90) { exit 2 }
    Start-Sleep -Milliseconds 20
}

$global:LASTEXITCODE = $null
& (Join-Path $PSScriptRoot "cli-runner.ps1") @PSBoundParameters
if ($null -ne $global:LASTEXITCODE) { exit $global:LASTEXITCODE }
