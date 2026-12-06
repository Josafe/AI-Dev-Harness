<#
.SYNOPSIS
    Offline suite for the artifact lock and concurrent runs (Phase 3 work package B6):
    AC-316 (FR-310, FR-311 d, RN-11) and the FR-311 c rework of the telemetry writer (one
    deadline per call, FileSystemRights.AppendData, a CSV held open by another program),
    with the abandoned-mutex proofs of gate 3A finding 6.

.DESCRIPTION
    One temporary harness from the engine fake host (tests\lib\engine-fake-host.ps1, its
    four guards) with harness.ps1, validate-spec.ps1 and the manifest schema added, as in
    test-harness-review-status.ps1 (B5). The CLI is run:
      - in process: Invoke-HarnessCli with the mock stages of B2 and B4; Invoke-RestMethod
        is shadowed, so any request of an in-process case is a violation;
      - in child processes (powershell.exe -File): a driver that calls Invoke-HarnessCli
        with a mock stage that waits on event files (tests\mocks\cli-runner-wait.ps1 and
        cli-reviewer-wait.ps1). The handshake is the event file: a waiting run is in its
        agent stage and holds its artifact lock; no fixed sleep is used to order events.
    Telemetry cases use their own temporary roots and child workers (hold the telemetry
    mutex, hold the CSV open, write records). A Global\ name the process may not open is
    built with a mutex whose DACL denies the current user.
    No Ollama, no network. PATH is one empty folder (git is absent). Expected values are
    literals worked out from the spec, or hashes from Get-FileHash.
#>
param()

$ErrorActionPreference = "Stop"

$scriptsDirectory = $PSScriptRoot
. (Join-Path $scriptsDirectory "..\tests\lib\engine-fake-host.ps1")

# In-process guard: no case of this suite may reach the network from the test process.
$script:restViolations = 0
function Invoke-RestMethod {
    $script:restViolations++
    throw "violation: Invoke-RestMethod was called by an in-process case"
}

$fixturesDirectory = Join-Path $root "tests\fixtures"
foreach ($path in @(
        (Join-Path $scriptsDirectory "harness.ps1"),
        (Join-Path $scriptsDirectory "lib\cli.ps1"),
        (Join-Path $scriptsDirectory "lib\workflow.ps1"),
        (Join-Path $scriptsDirectory "validate-spec.ps1"),
        (Join-Path $scriptsDirectory "lib\run-manifest.schema.json"),
        (Join-Path $fixturesDirectory "minimal-valid-spec.md"),
        (Join-Path $mocksDirectory "scenario-runner.ps1"),
        (Join-Path $mocksDirectory "scenario-validator.ps1"),
        (Join-Path $mocksDirectory "scenario-reviewer.ps1"),
        (Join-Path $mocksDirectory "scenario-reviser.ps1"),
        (Join-Path $mocksDirectory "cli-runner.ps1"),
        (Join-Path $mocksDirectory "cli-runner-wait.ps1"),
        (Join-Path $mocksDirectory "cli-reviewer.ps1"),
        (Join-Path $mocksDirectory "cli-reviser.ps1"),
        (Join-Path $mocksDirectory "cli-reviewer-wait.ps1"),
        (Join-Path $mocksDirectory "cli-stage-extras.ps1"))) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Required path not found: $path" }
}

$originalPath = $env:Path
$testVariables = @("AI_HARNESS_TEST_RECORD_FILE", "AI_HARNESS_TEST_SCENARIO", "AI_HARNESS_TEST_HARNESS_ROOT", "AI_HARNESS_TEST_TELEMETRY_FILE", "AI_HARNESS_TEST_SNAPSHOT_DIR", "AI_HARNESS_TEST_EVENT_FILE", "AI_HARNESS_TEST_EVENT_DIR", "AI_HARNESS_TEST_EVENT_COUNT")
$script:drivers = New-Object 'System.Collections.Generic.List[object]'

try {
    Initialize-EngineSuite

    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "harness.ps1") -Destination (Join-Path $harnessRoot "scripts\harness.ps1")
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "validate-spec.ps1") -Destination (Join-Path $harnessRoot "scripts\validate-spec.ps1")
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "lib\run-manifest.schema.json") -Destination (Join-Path $harnessRoot "scripts\lib\run-manifest.schema.json")

    $binDirectory = Join-Path $tempRoot "bin"
    [void][System.IO.Directory]::CreateDirectory($binDirectory)
    $env:Path = $binDirectory

    . (Join-Path $harnessRoot "scripts\lib\cli.ps1")
    $cliLibrary = Join-Path $harnessRoot "scripts\lib\cli.ps1"
    $telemetryLibrary = Join-Path $harnessRoot "scripts\lib\telemetry.ps1"

    $baseConfig = New-V2Config
    [System.IO.File]::WriteAllText($harnessConfig, $baseConfig, $utf8NoBom)
    $env:AI_HARNESS_TEST_HARNESS_ROOT = $harnessRoot

    $runsDirectory = Join-Path $harnessRoot "runs"
    $recordFile = Join-Path $tempRoot "record.txt"
    $telemetryPlanFile = Join-Path $tempRoot "telemetry-plan.json"
    $task = "Deterministic test task"
    $validSpecText = Read-Utf8 (Join-Path $fixturesDirectory "minimal-valid-spec.md")

    $cliStages = @{
        runner    = (Join-Path $mocksDirectory "cli-runner.ps1")
        validator = (Join-Path $mocksDirectory "scenario-validator.ps1")
        reviewer  = (Join-Path $mocksDirectory "cli-reviewer.ps1")
        reviser   = (Join-Path $mocksDirectory "cli-reviser.ps1")
    }
    $runnerWaitStages = @{
        runner    = (Join-Path $mocksDirectory "cli-runner-wait.ps1")
        validator = $cliStages.validator
        reviewer  = $cliStages.reviewer
        reviser   = $cliStages.reviser
    }
    $reviewerWaitStages = @{
        runner    = $cliStages.runner
        validator = $cliStages.validator
        reviewer  = (Join-Path $mocksDirectory "cli-reviewer-wait.ps1")
        reviser   = $cliStages.reviser
    }

    $script:caseIndex = 0

    # -----------------------------------------------------------------------
    # Helpers (the CLI ones follow test-harness-review-status.ps1, B5)
    # -----------------------------------------------------------------------

    $familyTexts = [ordered]@{
        "demo.md"                   = $validSpecText
        "demo.review.md"            = "# Specification Review`r`n`r`n## Status`r`n`r`nFAIL`r`n`r`nOLD demo.review.md`r`n"
        "demo.revised-v1.md"        = $validSpecText + "`r`nOLD demo.revised-v1.md`r`n"
        "demo.revised-v1.review.md" = "# Specification Review`r`n`r`n## Status`r`n`r`nFAIL`r`n`r`nOLD demo.revised-v1.review.md`r`n"
    }

    # A target folder; -Family writes the files above except -Remove. -Leaf names the folder.
    function New-Target {
        param([switch]$Family, [string[]]$Remove = @(), [string]$Leaf = "")
        $script:caseIndex++
        if ($Leaf -eq "") { $Leaf = "t" + $script:caseIndex }
        $path = Join-Path $tempRoot ("targets\" + $Leaf)
        [void][System.IO.Directory]::CreateDirectory($path)
        if ($Family) {
            $directory = Join-Path $path ".ai-harness\specs"
            [void][System.IO.Directory]::CreateDirectory($directory)
            foreach ($fileName in $familyTexts.Keys) {
                if ($Remove -contains $fileName) { continue }
                [System.IO.File]::WriteAllText((Join-Path $directory $fileName), $familyTexts[$fileName], $utf8NoBom)
            }
        }
        return $path
    }

    function Get-Sha {
        param([string]$Path)
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    # "relative name=SHA-256;..." of every file under a folder (recursive), ordinal order.
    function Get-ListingText {
        param([string]$Directory)
        if (-not (Test-Path -LiteralPath $Directory)) { return "<none>" }
        $entries = New-Object 'System.Collections.Generic.List[string]'
        foreach ($file in @(Get-ChildItem -LiteralPath $Directory -Recurse -Force -File)) {
            $entries.Add($file.FullName.Substring($Directory.Length).TrimStart('\').ToLowerInvariant() + "=" + (Get-Sha $file.FullName))
        }
        $array = $entries.ToArray()
        [System.Array]::Sort($array, [System.StringComparer]::Ordinal)
        return ($array -join ";")
    }

    function Read-RecordLines {
        param([string]$Path = $recordFile)
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
        return @([System.IO.File]::ReadAllLines($Path) | Where-Object { $_ -ne "" })
    }

    function Set-StageEnvironment {
        param([string]$Scenario = "", $Telemetry = $null)
        if (Test-Path -LiteralPath $recordFile) { Remove-Item -LiteralPath $recordFile -Force }
        $env:AI_HARNESS_TEST_RECORD_FILE = $recordFile
        $env:AI_HARNESS_TEST_SCENARIO = $Scenario
        if ($null -ne $Telemetry) {
            [System.IO.File]::WriteAllText($telemetryPlanFile, (ConvertTo-Json -InputObject $Telemetry -Depth 6), $utf8NoBom)
            $env:AI_HARNESS_TEST_TELEMETRY_FILE = $telemetryPlanFile
        }
        else { Remove-Item Env:\AI_HARNESS_TEST_TELEMETRY_FILE -ErrorAction SilentlyContinue }
        Remove-Item Env:\AI_HARNESS_TEST_SNAPSHOT_DIR -ErrorAction SilentlyContinue
    }

    function Add-ManifestFields {
        param($Run)
        $Run | Add-Member -NotePropertyName ManifestPath -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName ManifestText -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName Manifest -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName RunId -NotePropertyValue $null
        $lines = @($Run.Lines)
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal)) {
            $Run.ManifestPath = $lines[$lines.Count - 1].Substring(10)
            if ([System.IO.File]::Exists($Run.ManifestPath)) {
                $Run.ManifestText = [System.IO.File]::ReadAllText($Run.ManifestPath)
                $Run.Manifest = $Run.ManifestText | ConvertFrom-Json
            }
        }
        $first = @($lines | Where-Object { $_.StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal) })
        if ($first.Count -gt 0) { $Run.RunId = $first[0].Substring(8) }
    }

    # One command in process. -Options is merged over TargetPath, Name demo and Task; a
    # $null value removes the key. Returns { ExitCode, Lines, Record, Manifest... }.
    function Invoke-Cmd {
        param(
            [Parameter(Mandatory = $true)][string]$Command,
            [Parameter(Mandatory = $true)][string]$Target,
            [hashtable]$Options = @{},
            [string]$Scenario = "reviewer=pass",
            $Telemetry = $null,
            $Stages = $null
        )
        if ($null -eq $Stages) { $Stages = $cliStages }
        Set-StageEnvironment -Scenario $Scenario -Telemetry $Telemetry
        $merged = [ordered]@{ TargetPath = $Target; Name = "demo"; Task = $task }
        foreach ($key in $Options.Keys) {
            if ($null -eq $Options[$key]) { if ($merged.Contains($key)) { $merged.Remove($key) } }
            else { $merged[$key] = $Options[$key] }
        }
        $result = @{}
        $lines = @(Invoke-HarnessCli -Command $Command -Options $merged -StageScripts $Stages -Result $result 6>$null 3>$null)
        $run = [pscustomobject]@{ ExitCode = $result.exitCode; Lines = @($lines | ForEach-Object { [string]$_ }); Record = @(Read-RecordLines) }
        Add-ManifestFields $run
        return $run
    }

    function Invoke-Reader {
        param([string]$Command, [hashtable]$Options = @{})
        $result = @{}
        $lines = @(Invoke-HarnessCli -Command $Command -Options $Options -Result $result 6>$null)
        return [pscustomobject]@{ ExitCode = $result.exitCode; Lines = @($lines | ForEach-Object { [string]$_ }) }
    }

    function Assert-ValidManifest {
        param($Run)
        if ($null -eq $Run.ManifestText) { throw "no manifest was printed or found" }
        $check = Test-HarnessManifest -Manifest $Run.ManifestText
        if (-not $check.valid) { throw "manifest invalid: $(@($check.errors) -join '; ')" }
    }

    # RUN_ID first, MANIFEST last, exactly one ERROR <category> line just before it for a
    # nonzero exit; the manifest is valid and holds the exit code and the category.
    function Assert-Protocol {
        param($Run, [int]$ExitCode, [string]$Category = "")
        $lines = @($Run.Lines)
        Assert-Equal "exit code ($($lines -join ' | '))" $ExitCode $Run.ExitCode
        Assert-True "first line is RUN_ID: ($($lines[0]))" ($lines[0].StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal))
        $last = $lines[$lines.Count - 1]
        Assert-True "last line is MANIFEST: ($last)" ($last.StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal))
        if ($ExitCode -eq 0) { Assert-Equal "ERROR lines" 0 @($lines | Where-Object { $_.StartsWith("ERROR: ", [System.StringComparison]::Ordinal) }).Count }
        else {
            Assert-Equal "ERROR <category> lines" 1 @($lines | Where-Object { $_.StartsWith("ERROR: $($Category): ", [System.StringComparison]::Ordinal) }).Count
            Assert-True "ERROR just before MANIFEST ($($lines[$lines.Count - 2]))" ($lines[$lines.Count - 2].StartsWith("ERROR: $($Category): ", [System.StringComparison]::Ordinal))
        }
        Assert-ValidManifest $Run
        Assert-Equal "manifest exitCode" $ExitCode $Run.Manifest.exitCode
        Assert-Equal "manifest runId" $lines[0].Substring(8) $Run.Manifest.runId
        if ($ExitCode -ne 0) { Assert-Equal "manifest error category" $Category $Run.Manifest.error.category }
    }

    # artifact_in_use: exit 2, the run failed, every planned stage skipped "not reached:
    # artifact_in_use", no stage script called. -Reason held or refused picks the message.
    function Assert-InUse {
        param($Run, [string]$Reason = "held")
        Assert-Protocol $Run 2 "artifact_in_use"
        Assert-Equal "run status" "failed" $Run.Manifest.status
        Assert-True "stages planned" (@($Run.Manifest.stages).Count -ge 1)
        foreach ($stage in @($Run.Manifest.stages)) {
            Assert-Equal "stage $($stage.id) status" "skipped" $stage.status
            Assert-Equal "stage $($stage.id) reason" "not reached: artifact_in_use" $stage.reason
        }
        Assert-Equal "stage calls" 0 $Run.Record.Count
        Assert-Equal "artifacts" 0 @($Run.Manifest.artifacts).Count
        $errorText = [string]$Run.Manifest.error.message
        if ($Reason -ceq "refused") { Assert-True "refused message ($errorText)" ($errorText.Contains("cannot be opened")) }
        else { Assert-True "held message ($errorText)" ($errorText.StartsWith("Another run holds the specification family of", [System.StringComparison]::Ordinal)) }
    }

    function Read-TelemetryRecords {
        param([string]$Root = $harnessRoot)
        $jsonl = Join-Path $Root "logs\model-calls.jsonl"
        if (-not (Test-Path -LiteralPath $jsonl)) { return @() }
        return @([System.IO.File]::ReadAllLines($jsonl) | Where-Object { $_.Trim() -ne "" } | ForEach-Object { $_.TrimStart([char]0xFEFF) | ConvertFrom-Json })
    }

    function Wait-ForFile {
        param([string]$Path, [int]$TimeoutSec = 90)
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath $Path)) {
            if ($watch.Elapsed.TotalSeconds -gt $TimeoutSec) { throw "timed out waiting for $Path" }
            [System.Threading.Thread]::Sleep(10)
        }
    }

    # The CLI driver of the child processes: Invoke-HarnessCli with the options and stage
    # scripts of two JSON files; the exit code is the command's.
    $driverPath = Join-Path $tempRoot "cli-driver.ps1"
    [System.IO.File]::WriteAllText($driverPath, @'
param([string]$HarnessRoot, [string]$Command, [string]$OptionsFile, [string]$StagesFile)
$ErrorActionPreference = "Stop"
. (Join-Path $HarnessRoot "scripts\lib\cli.ps1")
$options = [ordered]@{}
foreach ($p in ([System.IO.File]::ReadAllText($OptionsFile) | ConvertFrom-Json).PSObject.Properties) { $options[$p.Name] = [string]$p.Value }
$stages = @{}
foreach ($p in ([System.IO.File]::ReadAllText($StagesFile) | ConvertFrom-Json).PSObject.Properties) { $stages[$p.Name] = [string]$p.Value }
$result = @{ exitCode = 2 }
Invoke-HarnessCli -Command $Command -Options $options -StageScripts $stages -Result $result
exit ([int]$result.exitCode)
'@, $utf8NoBom)

    # Starts the driver in a child process with -Environment set for it (a $null value
    # removes the variable); this process's variables are restored afterwards.
    function Start-Driver {
        param([string]$Tag, [string]$Command, $Options, $Stages, [hashtable]$Environment = @{})
        $directory = Join-Path $tempRoot ("drivers\" + $Tag)
        [void][System.IO.Directory]::CreateDirectory($directory)
        $optionsFile = Join-Path $directory "options.json"
        $stagesFile = Join-Path $directory "stages.json"
        [System.IO.File]::WriteAllText($optionsFile, (ConvertTo-Json -InputObject $Options), $utf8NoBom)
        [System.IO.File]::WriteAllText($stagesFile, (ConvertTo-Json -InputObject $Stages), $utf8NoBom)
        $stdout = Join-Path $directory "stdout.txt"
        $stderr = Join-Path $directory "stderr.txt"
        $saved = @{}
        foreach ($key in $Environment.Keys) {
            $saved[$key] = [System.Environment]::GetEnvironmentVariable($key)
            [System.Environment]::SetEnvironmentVariable($key, $Environment[$key])
        }
        try {
            $argumentText = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $driverPath + '" -HarnessRoot "' + $harnessRoot + '" -Command ' + $Command + ' -OptionsFile "' + $optionsFile + '" -StagesFile "' + $stagesFile + '"'
            $process = Start-Process -FilePath $powerShellExe -ArgumentList $argumentText -NoNewWindow -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
            $null = $process.Handle
        }
        finally {
            foreach ($key in $saved.Keys) { [System.Environment]::SetEnvironmentVariable($key, $saved[$key]) }
        }
        $driver = [pscustomobject]@{ Tag = $Tag; Process = $process; Stdout = $stdout; Stderr = $stderr }
        $script:drivers.Add($driver)
        return $driver
    }

    function Wait-Driver {
        param($Driver, [int]$TimeoutSec = 150)
        if (-not $Driver.Process.WaitForExit($TimeoutSec * 1000)) { $Driver.Process.Kill(); [void]$Driver.Process.WaitForExit(30000); throw "driver $($Driver.Tag) timed out" }
        $Driver.Process.WaitForExit()
        $lines = @()
        if (Test-Path -LiteralPath $Driver.Stdout) { $lines = @([System.IO.File]::ReadAllLines($Driver.Stdout) | ForEach-Object { [string]$_ }) }
        $run = [pscustomobject]@{ ExitCode = $Driver.Process.ExitCode; Lines = @($lines | Where-Object { $_.StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal) -or $_.StartsWith("ERROR: ", [System.StringComparison]::Ordinal) -or $_.StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal) }); Record = @() }
        Add-ManifestFields $run
        return $run
    }

    function Stop-Driver {
        param($Driver)
        if ($null -ne $Driver -and -not $Driver.Process.HasExited) { $Driver.Process.Kill(); [void]$Driver.Process.WaitForExit(30000) }
    }

    # A named mutex whose DACL denies the current user every right: any other open of the
    # name is refused (UnauthorizedAccessException), the creator's own handle works.
    function New-RefusedMutex {
        param([string]$Name)
        $security = New-Object System.Security.AccessControl.MutexSecurity
        $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $security.AddAccessRule((New-Object System.Security.AccessControl.MutexAccessRule($sid, [System.Security.AccessControl.MutexRights]::FullControl, [System.Security.AccessControl.AccessControlType]::Deny)))
        $created = $false
        $mutex = [System.Threading.Mutex]::new($false, $Name, [ref]$created, $security)
        if (-not $created) { $mutex.Dispose(); throw "the refused mutex $Name already existed" }
        return $mutex
    }

    # The telemetry worker of the child processes (FR-311 c cases).
    $workerPath = Join-Path $tempRoot "telemetry-worker.ps1"
    [System.IO.File]::WriteAllText($workerPath, @'
param([string]$Lib, [string]$Root, [string]$Mode, [string]$Ready = "", [string]$Stop = "", [string]$Go = "", [string]$Tag = "w", [int]$Count = 0, [int]$HoldMs = 0)
$ErrorActionPreference = "Stop"
. $Lib
if ($Mode -eq "hold-mutex") {
    $mutex = New-Object System.Threading.Mutex -ArgumentList $false, (Get-HarnessTelemetryMutexName -LogDir (Join-Path $Root "logs"))
    [void]$mutex.WaitOne()
    [System.IO.File]::WriteAllText($Ready, "held")
    while (-not (Test-Path -LiteralPath $Stop)) { [System.Threading.Thread]::Sleep(20) }
    $mutex.ReleaseMutex()
    exit 0
}
if ($Mode -eq "hold-csv" -or $Mode -eq "hold-jsonl") {
    $leaf = "model-calls.v3.csv"
    if ($Mode -eq "hold-jsonl") { $leaf = "model-calls.jsonl" }
    $stream = New-Object System.IO.FileStream -ArgumentList (Join-Path $Root "logs\$leaf"), ([System.IO.FileMode]::Open), ([System.IO.FileAccess]::ReadWrite), ([System.IO.FileShare]::Read)
    [System.IO.File]::WriteAllText($Ready, "held")
    [System.Threading.Thread]::Sleep($HoldMs)
    $stream.Dispose()
    exit 0
}
if ($Mode -eq "hold-none") {
    # -Root is the full path of the file: opened with FileShare.None, so any other open fails with a sharing violation.
    $stream = New-Object System.IO.FileStream -ArgumentList $Root, ([System.IO.FileMode]::Open), ([System.IO.FileAccess]::ReadWrite), ([System.IO.FileShare]::None)
    [System.IO.File]::WriteAllText($Ready, "held")
    [System.Threading.Thread]::Sleep($HoldMs)
    $stream.Dispose()
    exit 0
}
if ($Mode -eq "write") {
    while (-not (Test-Path -LiteralPath $Go)) { [System.Threading.Thread]::Sleep(2) }
    for ($i = 1; $i -le $Count; $i++) {
        Write-HarnessModelTelemetry -Root $Root -Agent "worker" -Model "m" -StartedAt ([datetime]::UtcNow) -Status "success" -CallId "$Tag-$i" -LockWaitMs 0 -WarningAction SilentlyContinue
    }
    exit 0
}
exit 3
'@, $utf8NoBom)

    function Start-Worker {
        param([string]$Root, [string]$Mode, [string]$Ready = "", [string]$Stop = "", [string]$Go = "", [string]$Tag = "w", [int]$Count = 0, [int]$HoldMs = 0)
        $argumentList = @("-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", "`"$workerPath`"", "-Lib", "`"$telemetryLibrary`"", "-Root", "`"$Root`"", "-Mode", $Mode, "-Tag", $Tag, "-Count", "$Count", "-HoldMs", "$HoldMs")
        if ($Ready -ne "") { $argumentList += @("-Ready", "`"$Ready`"") }
        if ($Stop -ne "") { $argumentList += @("-Stop", "`"$Stop`"") }
        if ($Go -ne "") { $argumentList += @("-Go", "`"$Go`"") }
        $process = Start-Process -FilePath $powerShellExe -ArgumentList $argumentList -PassThru -WindowStyle Hidden
        $null = $process.Handle
        $worker = [pscustomobject]@{ Tag = $Tag; Process = $process }
        $script:drivers.Add($worker)
        return $worker
    }

    function Wait-Worker {
        param($Worker, [int]$TimeoutSec = 120)
        if (-not $Worker.Process.WaitForExit($TimeoutSec * 1000)) { $Worker.Process.Kill(); throw "worker $($Worker.Tag) timed out" }
        $Worker.Process.WaitForExit()
        Assert-Equal "worker $($Worker.Tag) exit code" 0 $Worker.Process.ExitCode
    }

    function New-TelemetryRoot {
        $script:caseIndex++
        $path = Join-Path $tempRoot ("telemetry\c" + $script:caseIndex)
        [void][System.IO.Directory]::CreateDirectory($path)
        return $path
    }

    # One in-process writer call. Returns { ElapsedMs, Warnings[], Threw }.
    function Invoke-Writer {
        param([string]$Root, [string]$CallId, [int]$LockWaitMs = 10000)
        $collected = @()
        $threw = $false
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        try { Write-HarnessModelTelemetry -Root $Root -Agent "case" -Model "m" -StartedAt ([datetime]::UtcNow) -Status "success" -CallId $CallId -LockWaitMs $LockWaitMs -WarningVariable collected -WarningAction SilentlyContinue }
        catch { $threw = $true }
        $watch.Stop()
        return [pscustomobject]@{ ElapsedMs = [long]$watch.ElapsedMilliseconds; Warnings = @($collected | ForEach-Object { [string]$_ }); Threw = $threw }
    }

    function Get-CsvCallIds {
        param([string]$Root)
        return @(Import-Csv -LiteralPath (Join-Path $Root "logs\model-calls.v3.csv") | ForEach-Object { [string]$_.call_id })
    }

    # -----------------------------------------------------------------------
    # AC-316: concurrent runs and the artifact lock
    # -----------------------------------------------------------------------

    Test-Case "AC-316 two specify runs with different names on one target, each runner waiting for the other's start event, both exit 0 with valid manifests and different ids; the telemetry holds exactly the expected records with the right run_id and each stage callId is its record's call_id" {
        $target = New-Target
        $eventDirectory = Join-Path $tempRoot "events\parallel"
        $plan = [ordered]@{ runner1 = @(@{ agent = "spec" }); reviewer1 = @(@{ agent = "spec-reviewer" }) }
        [System.IO.File]::WriteAllText($telemetryPlanFile, (ConvertTo-Json -InputObject $plan -Depth 6), $utf8NoBom)
        $before = @(Read-TelemetryRecords).Count
        $children = @()
        try {
            foreach ($name in @("alpha", "beta")) {
                $environment = @{
                    AI_HARNESS_TEST_RECORD_FILE    = (Join-Path $tempRoot "record-$name.txt")
                    AI_HARNESS_TEST_SCENARIO       = "reviewer=pass"
                    AI_HARNESS_TEST_TELEMETRY_FILE = $telemetryPlanFile
                    AI_HARNESS_TEST_EVENT_DIR      = $eventDirectory
                    AI_HARNESS_TEST_EVENT_COUNT    = "2"
                }
                $children += Start-Driver -Tag "parallel-$name" -Command "specify" -Options ([ordered]@{ TargetPath = $target; Name = $name; Task = $task; RunId = "b6-par-$name" }) -Stages $runnerWaitStages -Environment $environment
            }
            $runs = @($children | ForEach-Object { Wait-Driver $_ })
        }
        finally { foreach ($child in $children) { Stop-Driver $child } }

        Assert-True "alpha waited for beta's start (event files)" ((Test-Path -LiteralPath (Join-Path $eventDirectory "alpha.started")) -and (Test-Path -LiteralPath (Join-Path $eventDirectory "beta.started")))
        $records = @(Read-TelemetryRecords)
        Assert-Equal "telemetry records added" ($before + 4) $records.Count
        foreach ($index in 0, 1) {
            $name = @("alpha", "beta")[$index]
            $run = $runs[$index]
            Assert-Protocol $run 0
            Assert-Equal "$name run id" "b6-par-$name" $run.RunId
            Assert-Equal "$name status" "succeeded" $run.Manifest.status
            Assert-Equal "$name stages" "spec-generate/1/succeeded spec-validate/1/succeeded spec-review/1/succeeded" (@($run.Manifest.stages | ForEach-Object { "$($_.id)/$($_.attempt)/$($_.status)" }) -join " ")
            $mine = @($records | Where-Object { $_.run_id -ceq "b6-par-$name" })
            Assert-Equal "$name telemetry records" 2 $mine.Count
            $generate = @($run.Manifest.stages | Where-Object { $_.id -ceq "spec-generate" })[0]
            $review = @($run.Manifest.stages | Where-Object { $_.id -ceq "spec-review" })[0]
            Assert-Equal "$name spec-generate callId" ([string](@($mine | Where-Object { $_.agent -ceq "spec" })[0].call_id)) ([string]$generate.callId)
            Assert-Equal "$name spec-review callId" ([string](@($mine | Where-Object { $_.agent -ceq "spec-reviewer" })[0].call_id)) ([string]$review.callId)
            Assert-True "$name.md written" (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\$name.md"))
            Assert-True "$name.review.md written" (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\$name.review.md"))
        }
        Assert-True "different run ids" ($runs[0].RunId -cne $runs[1].RunId)
    }

    Test-Case "AC-316 RN-11 one key for specify, review and revise: while 'review demo -Revision 1' holds the family at its event file, specify (with and without -Overwrite), review, revise -Overwrite, another case of the name and the relative, trailing-backslash and 8.3 spellings of the target all exit 2 artifact_in_use and change nothing under .ai-harness; status and list work meanwhile; another name succeeds with concurrent_run_detected" {
        $target = New-Target -Family -Remove @("demo.revised-v1.review.md") -Leaf "concurrency-lock-spelling-target"
        $harnessDirectory = Join-Path $target ".ai-harness"
        $eventFile = Join-Path $tempRoot "events\review-holder.txt"
        [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $eventFile))
        $holder = $null
        try {
            $environment = @{ AI_HARNESS_TEST_RECORD_FILE = (Join-Path $tempRoot "record-holder-review.txt"); AI_HARNESS_TEST_SCENARIO = ""; AI_HARNESS_TEST_EVENT_FILE = $eventFile; AI_HARNESS_TEST_TELEMETRY_FILE = $null }
            $holder = Start-Driver -Tag "holder-review" -Command "review" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Task = $task; Revision = "1"; RunId = "b6-holder-review" }) -Stages $reviewerWaitStages -Environment $environment
            Wait-ForFile $eventFile
            $listing = Get-ListingText $harnessDirectory

            Assert-InUse (Invoke-Cmd "specify" -Target $target)
            Assert-InUse (Invoke-Cmd "specify" -Target $target -Options @{ Overwrite = $true })
            Assert-InUse (Invoke-Cmd "review" -Target $target)
            Assert-InUse (Invoke-Cmd "revise" -Target $target -Options @{ Revision = 1; Overwrite = $true })
            Assert-InUse (Invoke-Cmd "review" -Target $target -Options @{ Name = "DEMO"; Revision = 1 })
            Push-Location -LiteralPath (Split-Path -Parent $target)
            try { Assert-InUse (Invoke-Cmd "specify" -Target (".\" + (Split-Path -Leaf $target))) }
            finally { Pop-Location }
            Assert-InUse (Invoke-Cmd "specify" -Target ($target + "\"))
            $short = $null
            try { $short = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($target).ShortPath } catch { $short = $null }
            if ($null -ne $short -and $short -cne $target) { Assert-InUse (Invoke-Cmd "specify" -Target $short) }
            else { Write-Host "       [NOTE] no 8.3 alias for the target on this volume: the short spelling was not exercised" -ForegroundColor Yellow }
            Assert-Equal "nothing changed under .ai-harness" $listing (Get-ListingText $harnessDirectory)

            $status = (Invoke-Reader "status" @{ RunId = "b6-holder-review"; Json = $true })
            Assert-Equal "status exit while the lock is held" 0 $status.ExitCode
            Assert-Equal "holder status" "running" ($status.Lines[0] | ConvertFrom-Json).status
            $list = Invoke-Reader "list" @{ Json = $true }
            Assert-Equal "list exit while the lock is held" 0 $list.ExitCode
            Assert-Equal "list shows the holder running" "running" (@(($list.Lines[0] | ConvertFrom-Json).runs | Where-Object { $_.runId -ceq "b6-holder-review" })[0].status)

            $fresh = Invoke-Cmd "specify" -Target $target -Options @{ Name = "fresh" }
            Assert-Protocol $fresh 0
            Assert-True "concurrent_run_detected (the holder is live, same ollamaUrl)" (@($fresh.Manifest.warnings) -ccontains "concurrent_run_detected")
            Assert-True "fresh.md written" (Test-Path -LiteralPath (Join-Path $harnessDirectory "specs\fresh.md"))
            Assert-True "the holder is still running" (-not $holder.Process.HasExited)
        }
        finally { Stop-Driver $holder }
    }

    Test-Case "AC-316 gate finding 6: a second specify of the name exits 2 artifact_in_use while the first holds it; after the holder is killed while this process keeps the mutex open (abandoned), a third succeeds and the killed run is abandoned" {
        $target = New-Target
        $eventDirectory = Join-Path $tempRoot "events\abandoned"
        $holder = $null
        $keeper = $null
        try {
            $environment = @{ AI_HARNESS_TEST_RECORD_FILE = (Join-Path $tempRoot "record-holder-specify.txt"); AI_HARNESS_TEST_SCENARIO = ""; AI_HARNESS_TEST_EVENT_DIR = $eventDirectory; AI_HARNESS_TEST_EVENT_COUNT = $null; AI_HARNESS_TEST_TELEMETRY_FILE = $null }
            $holder = Start-Driver -Tag "holder-specify" -Command "specify" -Options ([ordered]@{ TargetPath = $target; Name = "demo3"; Task = $task; RunId = "b6-holder-specify" }) -Stages $runnerWaitStages -Environment $environment
            Wait-ForFile (Join-Path $eventDirectory "demo3.started")
            $listing = Get-ListingText (Join-Path $target ".ai-harness")
            Assert-InUse (Invoke-Cmd "specify" -Target $target -Options @{ Name = "demo3" })
            Assert-Equal "nothing changed under .ai-harness" $listing (Get-ListingText (Join-Path $target ".ai-harness"))

            # The parent opens the same name before killing the holder, so the kernel mutex
            # survives the kill and the next WaitOne meets AbandonedMutexException.
            $keeper = New-Object System.Threading.Mutex -ArgumentList $false, (Get-HarnessArtifactMutexName -TargetPath $target -Name "demo3")
            $holder.Process.Kill()
            [void]$holder.Process.WaitForExit(30000)

            $third = Invoke-Cmd "specify" -Target $target -Options @{ Name = "demo3" }
            Assert-Protocol $third 0
            Assert-Equal "third run status" "succeeded" $third.Manifest.status
            Assert-True "demo3.md written" (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\demo3.md"))
            Assert-True "no concurrent_run_detected (the holder is dead)" (@($third.Manifest.warnings) -cnotcontains "concurrent_run_detected")
            $dead = (Invoke-Reader "status" @{ RunId = "b6-holder-specify"; Json = $true }).Lines[0] | ConvertFrom-Json
            Assert-Equal "the killed run is abandoned" "abandoned" $dead.status
        }
        finally {
            Stop-Driver $holder
            if ($null -ne $keeper) { $keeper.Dispose() }
        }
    }

    Test-Case "AC-316 m-2 the lock is released when a run ends, not only when the process ends: after an in-process specify run of a name, a child process run on the same target and name, started while this process is still alive, is not refused (exit 0)" {
        $target = New-Target
        $child = $null
        # This process keeps a second handle on the mutex of the name before the first run. A
        # lock that a run does not release stays owned by this thread, and the kernel mutex
        # stays alive even when the garbage collector finalizes the run's own, unreachable
        # handle; without the keeper the outcome would depend on when the collector runs.
        $keeper = New-Object System.Threading.Mutex -ArgumentList $false, (Get-HarnessArtifactMutexName -TargetPath $target -Name "demo")
        try {
            $first = Invoke-Cmd "specify" -Target $target
            Assert-Protocol $first 0
            Assert-True "the first run wrote demo.md" (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\demo.md"))
            # The family is removed so that the child does not meet artifact_exists; the lock
            # key (target and name) is the same.
            Remove-Item -LiteralPath (Join-Path $target ".ai-harness\specs") -Recurse -Force
            $environment = @{ AI_HARNESS_TEST_RECORD_FILE = (Join-Path $tempRoot "record-m2-second.txt"); AI_HARNESS_TEST_SCENARIO = "reviewer=pass"; AI_HARNESS_TEST_TELEMETRY_FILE = $null }
            $child = Start-Driver -Tag "m2-second" -Command "specify" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Task = $task; RunId = "b6-m2-second" }) -Stages $cliStages -Environment $environment
            $second = Wait-Driver $child
        }
        finally {
            Stop-Driver $child
            $keeper.Dispose()
        }
        Assert-Protocol $second 0
        Assert-Equal "second run status" "succeeded" $second.Manifest.status
        Assert-True "demo.md written by the child" (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\demo.md"))
    }

    Test-Case "AC-316 a Global\ artifact mutex name the process may not open gives artifact_in_use (nothing touched); once it is gone the same command succeeds" {
        $target = New-Target
        $blocker = New-RefusedMutex (Get-HarnessArtifactMutexName -TargetPath $target -Name "refused")
        try {
            $run = Invoke-Cmd "specify" -Target $target -Options @{ Name = "refused" }
            Assert-InUse $run -Reason "refused"
            Assert-True "nothing under .ai-harness\specs" (-not (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\refused.md")))
        }
        finally { $blocker.Dispose() }
        $again = Invoke-Cmd "specify" -Target $target -Options @{ Name = "refused" }
        Assert-Protocol $again 0
    }

    Test-Case "FR-311 d the artifact mutex name is Global\AiHarnessArtifact- plus the first 16 hex of SHA-256 of the lower-cased resolved target, '|', the lower-cased name; spellings of one target give one name, other targets or names another" {
        $target = New-Target -Leaf "concurrency-name-target-folder"
        $resolved = Resolve-HarnessCliPath -Path $target
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($resolved.ToLowerInvariant() + "|demo")
        $stream = New-Object System.IO.MemoryStream(, $bytes)
        $expected = "Global\AiHarnessArtifact-" + (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash.Substring(0, 16).ToLowerInvariant()
        $name = Get-HarnessArtifactMutexName -TargetPath $target -Name "demo"
        Assert-Equal "name" $expected $name
        Assert-True "format" ($name -cmatch '\AGlobal\\AiHarnessArtifact-[0-9a-f]{16}\z')
        Assert-Equal "trailing backslash" $name (Get-HarnessArtifactMutexName -TargetPath ($target + "\") -Name "demo")
        Assert-Equal "upper-case target and name" $name (Get-HarnessArtifactMutexName -TargetPath $target.ToUpperInvariant() -Name "DEMO")
        Assert-Equal "dot segments" $name (Get-HarnessArtifactMutexName -TargetPath ($target + "\x\..") -Name "demo")
        $short = $null
        try { $short = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($target).ShortPath } catch { $short = $null }
        if ($null -ne $short -and $short -cne $target) { Assert-Equal "8.3 alias" $name (Get-HarnessArtifactMutexName -TargetPath $short -Name "demo") }
        else { Write-Host "       [NOTE] no 8.3 alias for the target on this volume: the short spelling was not exercised" -ForegroundColor Yellow }
        Assert-True "another name" ($name -cne (Get-HarnessArtifactMutexName -TargetPath $target -Name "other"))
        Assert-True "another target" ($name -cne (Get-HarnessArtifactMutexName -TargetPath (New-Target) -Name "demo"))
        Assert-True "not the telemetry mutex" ($name -cne (Get-HarnessTelemetryMutexName -LogDir $target))
    }

    Test-Case "FR-310 concurrent_run_detected: a run recorded running with a live process (this one) and the same harness.ollamaUrl gives the next run the warning and it succeeds; another URL, a finished run, a stale pid or a run beyond the 50 newest folders give none" {
        $source = Invoke-Cmd "review" -Target (New-Target -Family -Remove @("demo.review.md"))
        Assert-Protocol $source 0
        Assert-True "no warning before the fake run exists" (@($source.Manifest.warnings) -cnotcontains "concurrent_run_detected")
        $fakeDirectory = Join-Path $runsDirectory "b6-fake-live"
        $fakeManifest = Join-Path $fakeDirectory "manifest.json"
        $self = [System.Diagnostics.Process]::GetCurrentProcess()
        $ownStart = Get-HarnessUtcTimestamp -At $self.StartTime
        $self.Dispose()
        $fillers = @()
        try {
            [void][System.IO.Directory]::CreateDirectory($fakeDirectory)
            $writeFake = {
                param([string]$Status, [string]$Url, [string]$Start)
                $m = $source.ManifestText | ConvertFrom-Json
                $m.runId = "b6-fake-live"
                $m.status = $Status
                $m.process.pid = [int]$PID
                $m.process.processStartUtc = $Start
                $m.harness.ollamaUrl = $Url
                [System.IO.File]::WriteAllText($fakeManifest, (ConvertTo-Json -InputObject $m -Depth 12), $utf8NoBom)
            }
            $hasWarning = {
                $run = Invoke-Cmd "review" -Target (New-Target -Family -Remove @("demo.review.md"))
                Assert-Protocol $run 0
                return (@($run.Manifest.warnings) -ccontains "concurrent_run_detected")
            }
            & $writeFake "running" $fakeUrl $ownStart
            Assert-True "live run, same URL: warning" (& $hasWarning)
            & $writeFake "running" ($fakeUrl + "/") $ownStart
            Assert-True "live run, same URL with a trailing slash: warning" (& $hasWarning)
            & $writeFake "running" "http://127.0.0.1:10" $ownStart
            Assert-True "another URL: no warning" (-not (& $hasWarning))
            & $writeFake "succeeded" $fakeUrl $ownStart
            Assert-True "a finished run: no warning" (-not (& $hasWarning))
            & $writeFake "running" $fakeUrl (Get-HarnessUtcTimestamp -At ([datetime]::UtcNow.AddHours(-3)))
            Assert-True "a stale pid (its start time 3 h off): no warning" (-not (& $hasWarning))
            & $writeFake "running" $fakeUrl $ownStart
            for ($i = 1; $i -le 50; $i++) {
                $filler = Join-Path $runsDirectory ("b6-filler-" + $i)
                [void][System.IO.Directory]::CreateDirectory($filler)
                $fillers += $filler
            }
            Assert-True "the live run is the 51st newest folder: no warning" (-not (& $hasWarning))
        }
        finally {
            foreach ($filler in $fillers) { Remove-Item -LiteralPath $filler -Recurse -Force -ErrorAction SilentlyContinue }
            Remove-Item -LiteralPath $fakeDirectory -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Test-Case "RN-11 static: Enter-HarnessArtifactLock is called once by Invoke-HarnessCliSpecifyRun and once by Invoke-HarnessCliSingleRun (same name argument), released in the finally of both handlers; status, list, scan and context never reference the lock" {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($cliLibrary, [ref]$tokens, [ref]$parseErrors)
        Assert-Equal "parse errors" 0 @($parseErrors).Count
        $functionOf = {
            param($node)
            $parent = $node.Parent
            while ($null -ne $parent -and -not ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst])) { $parent = $parent.Parent }
            if ($null -eq $parent) { return "" }
            return $parent.Name
        }
        $calls = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -ceq "Enter-HarnessArtifactLock" }, $true))
        Assert-Equal "Enter calls" "Invoke-HarnessCliSpecifyRun,Invoke-HarnessCliSingleRun,Invoke-HarnessCliApproveRun,Invoke-HarnessCliDevelopRun,Invoke-HarnessCliProposalCheckRun,Invoke-HarnessCliRecordRun" (@($calls | ForEach-Object { & $functionOf $_ }) -join ",")
        foreach ($call in $calls) { Assert-True "Enter takes -Name `$name ($($call.Extent.Text))" ($call.Extent.Text.Contains('-TargetPath $Run.TargetPath -Name $name')) }
        $exits = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -ceq "Exit-HarnessArtifactLock" }, $true))
        Assert-Equal "Exit calls" "Invoke-HarnessCommandSpecify,Invoke-HarnessCliSingleCommand,Invoke-HarnessCliPhase5Command,Invoke-HarnessCommandProposalCheck,Invoke-HarnessCommandRecord" (@($exits | ForEach-Object { & $functionOf $_ }) -join ",")
        foreach ($exit in $exits) {
            $inFinally = $false
            $parent = $exit.Parent
            while ($null -ne $parent) {
                if ($parent -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $parent.Finally -and $parent.Finally.Extent.StartOffset -le $exit.Extent.StartOffset -and $exit.Extent.EndOffset -le $parent.Finally.Extent.EndOffset) { $inFinally = $true }
                $parent = $parent.Parent
            }
            Assert-True "Exit in a finally ($(& $functionOf $exit))" $inFinally
        }
        foreach ($name in @("Invoke-HarnessCommandStatus", "Invoke-HarnessCommandList", "Invoke-HarnessCommandScan", "Invoke-HarnessCommandContext", "Read-HarnessCliRunManifest")) {
            $function = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name }, $true))
            Assert-Equal "$name defined once" 1 $function.Count
            Assert-True "$name does not reference the artifact lock" ($function[0].Extent.Text.IndexOf("ArtifactLock", [System.StringComparison]::Ordinal) -lt 0)
        }
    }

    # -----------------------------------------------------------------------
    # FR-311 c: the telemetry writer (B6: one deadline, AppendData, a held CSV) and the
    # abandoned telemetry mutex (gate finding 6); FR-307 refused name (gate finding 11)
    # -----------------------------------------------------------------------

    Test-Case "FR-311 c gate finding 6: a telemetry holder killed while this process keeps the mutex open leaves it abandoned; the next writer counts it as acquired: no warning, no wait, its record written" {
        $caseRoot = New-TelemetryRoot
        $ready = Join-Path $caseRoot "ready.txt"
        $keeper = $null
        $holder = $null
        try {
            $holder = Start-Worker -Root $caseRoot -Mode "hold-mutex" -Ready $ready -Stop (Join-Path $caseRoot "never.txt") -Tag "hold"
            Wait-ForFile $ready
            $keeper = New-Object System.Threading.Mutex -ArgumentList $false, (Get-HarnessTelemetryMutexName -LogDir (Join-Path $caseRoot "logs"))
            $holder.Process.Kill()
            [void]$holder.Process.WaitForExit(30000)
            $write = Invoke-Writer -Root $caseRoot -CallId "after-kill" -LockWaitMs 5000
            Assert-True "no throw" (-not $write.Threw)
            Assert-Equal "warnings ($($write.Warnings -join ' | '))" 0 $write.Warnings.Count
            Assert-True "no wait for the limit ($($write.ElapsedMs) ms)" ($write.ElapsedMs -lt 4000)
            Assert-Equal "JSONL records" "after-kill" (@(Read-TelemetryRecords -Root $caseRoot | ForEach-Object { $_.call_id }) -join ",")
            Assert-Equal "CSV rows" "after-kill" ((Get-CsvCallIds $caseRoot) -join ",")
        }
        finally {
            if ($null -ne $holder) { Stop-Driver $holder }
            if ($null -ne $keeper) { $keeper.Dispose() }
        }
    }

    Test-Case "FR-311 c one deadline per call (gate finding 3, option a): with the mutex held by another process and the JSONL locked, a writer with -LockWaitMs 2000 returns after about 2 s, not the wait plus a fresh retry; it warns and never throws" {
        $caseRoot = New-TelemetryRoot
        [void](Invoke-Writer -Root $caseRoot -CallId "first")
        $ready = Join-Path $caseRoot "ready.txt"
        $stop = Join-Path $caseRoot "stop.txt"
        $holder = $null
        $jsonlHold = $null
        try {
            $holder = Start-Worker -Root $caseRoot -Mode "hold-mutex" -Ready $ready -Stop $stop -Tag "hold"
            Wait-ForFile $ready
            $jsonlHold = New-Object System.IO.FileStream -ArgumentList (Join-Path $caseRoot "logs\model-calls.jsonl"), ([System.IO.FileMode]::Open), ([System.IO.FileAccess]::ReadWrite), ([System.IO.FileShare]::None)
            $write = Invoke-Writer -Root $caseRoot -CallId "late" -LockWaitMs 2000
            Assert-True "no throw" (-not $write.Threw)
            Assert-True "it waited for the mutex ($($write.ElapsedMs) ms)" ($write.ElapsedMs -ge 1900)
            Assert-True "one deadline: about 2 s, not 4 s ($($write.ElapsedMs) ms)" ($write.ElapsedMs -lt 3300)
            Assert-Equal "lock warning" 1 @($write.Warnings | Where-Object { $_.StartsWith("Telemetry lock not taken", [System.StringComparison]::Ordinal) }).Count
            Assert-Equal "failure warning" 1 @($write.Warnings | Where-Object { $_.StartsWith("Telemetry logging failed", [System.StringComparison]::Ordinal) }).Count
        }
        finally {
            if ($null -ne $jsonlHold) { $jsonlHold.Dispose() }
            [System.IO.File]::WriteAllText($stop, "stop")
            if ($null -ne $holder) { Wait-Worker $holder }
        }
        Assert-Equal "JSONL records" "first" (@(Read-TelemetryRecords -Root $caseRoot | ForEach-Object { $_.call_id }) -join ",")
    }

    Test-Case "FR-311 c gate finding 8: a CSV that another program holds open denying write sharing: the JSONL record is written, the CSV row is skipped after about 1 s with one warning, the call does not fail; once released the next row is appended" {
        $caseRoot = New-TelemetryRoot
        [void](Invoke-Writer -Root $caseRoot -CallId "csv-1")
        $csvPath = Join-Path $caseRoot "logs\model-calls.v3.csv"
        $before = Get-Sha $csvPath
        $hold = New-Object System.IO.FileStream -ArgumentList $csvPath, ([System.IO.FileMode]::Open), ([System.IO.FileAccess]::ReadWrite), ([System.IO.FileShare]::Read)
        try { $write = Invoke-Writer -Root $caseRoot -CallId "csv-2" -LockWaitMs 10000 }
        finally { $hold.Dispose() }
        Assert-True "no throw" (-not $write.Threw)
        Assert-Equal "warnings ($($write.Warnings -join ' | '))" 1 $write.Warnings.Count
        Assert-True "the CSV warning" ($write.Warnings[0].StartsWith("Telemetry CSV row skipped: the CSV file stayed locked", [System.StringComparison]::Ordinal))
        Assert-True "a short retry first ($($write.ElapsedMs) ms)" ($write.ElapsedMs -ge 900)
        Assert-True "about 1 s, not the 10 s deadline ($($write.ElapsedMs) ms)" ($write.ElapsedMs -lt 4000)
        Assert-Equal "CSV unchanged" $before (Get-Sha $csvPath)
        Assert-Equal "JSONL records" "csv-1,csv-2" (@(Read-TelemetryRecords -Root $caseRoot | ForEach-Object { $_.call_id }) -join ",")
        $next = Invoke-Writer -Root $caseRoot -CallId "csv-3"
        Assert-Equal "warnings after the release" 0 $next.Warnings.Count
        Assert-Equal "CSV rows" "csv-1,csv-3" ((Get-CsvCallIds $caseRoot) -join ",")
    }

    Test-Case "FR-311 c the JSONL retry spends the deadline: a JSONL held open denying write sharing by another process for 1.5 s (more than the about 0.6 s the A1 loop lasted once PowerShell compiled it) still gets its record, without a warning" {
        $caseRoot = New-TelemetryRoot
        [void](Invoke-Writer -Root $caseRoot -CallId "held-1")
        $ready = Join-Path $caseRoot "ready.txt"
        $holder = Start-Worker -Root $caseRoot -Mode "hold-jsonl" -Ready $ready -HoldMs 1500 -Tag "jsonl"
        try {
            Wait-ForFile $ready
            $write = Invoke-Writer -Root $caseRoot -CallId "held-2" -LockWaitMs 10000
        }
        finally { Wait-Worker $holder }
        Assert-True "no throw" (-not $write.Threw)
        Assert-Equal "warnings ($($write.Warnings -join ' | '))" 0 $write.Warnings.Count
        Assert-True "it waited for the hold ($($write.ElapsedMs) ms)" ($write.ElapsedMs -ge 1000)
        Assert-Equal "JSONL records" "held-1,held-2" (@(Read-TelemetryRecords -Root $caseRoot | ForEach-Object { $_.call_id }) -join ",")
        Assert-Equal "CSV rows" "held-1,held-2" ((Get-CsvCallIds $caseRoot) -join ",")
    }

    Test-Case "B7 the reader retry spends its budget: a JSONL held with FileShare.None by another process for 1.5 s (far more than 20 loop passes of 25 ms) is read once it is released, not reported absent after about 0.6 s" {
        $caseRoot = New-TelemetryRoot
        [void](Invoke-Writer -Root $caseRoot -CallId "reader-1")
        $jsonl = Join-Path $caseRoot "logs\model-calls.jsonl"
        $expectedLength = (Get-Item -LiteralPath $jsonl).Length
        $ready = Join-Path $caseRoot "ready.txt"
        $holder = Start-Worker -Root $jsonl -Mode "hold-none" -Ready $ready -HoldMs 1500 -Tag "reader"
        try {
            Wait-ForFile $ready
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $read = Read-HarnessModelTelemetry -Root $caseRoot
            $elapsed = $watch.ElapsedMilliseconds
        }
        finally { Wait-Worker $holder }
        Assert-True "the reader found the file (Exists, $elapsed ms)" $read.Exists
        Assert-Equal "length" $expectedLength $read.Length
        Assert-Equal "lines" 1 @($read.Lines).Count
        Assert-True "it waited for the hold ($elapsed ms)" ($elapsed -ge 1000)
        Assert-True "no lock timeout" (-not $read.LockTimedOut)
    }

    Test-Case "FR-311 c a CSV held open by another process for a moment (released within the short retry) still gets its row, without a warning" {
        $caseRoot = New-TelemetryRoot
        [void](Invoke-Writer -Root $caseRoot -CallId "brief-1")
        $ready = Join-Path $caseRoot "ready.txt"
        $holder = Start-Worker -Root $caseRoot -Mode "hold-csv" -Ready $ready -HoldMs 300 -Tag "csv"
        try {
            Wait-ForFile $ready
            $write = Invoke-Writer -Root $caseRoot -CallId "brief-2" -LockWaitMs 10000
        }
        finally { Wait-Worker $holder }
        Assert-True "no throw" (-not $write.Threw)
        Assert-Equal "warnings ($($write.Warnings -join ' | '))" 0 $write.Warnings.Count
        Assert-Equal "CSV rows" "brief-1,brief-2" ((Get-CsvCallIds $caseRoot) -join ",")
    }

    Test-Case "FR-311 c gate finding 7 AppendData: four child processes that write 50 records each without the mutex (another process holds it, -LockWaitMs 0) lose no JSONL record" {
        $caseRoot = New-TelemetryRoot
        [void](Invoke-Writer -Root $caseRoot -CallId "seed")
        $ready = Join-Path $caseRoot "ready.txt"
        $stop = Join-Path $caseRoot "stop.txt"
        $go = Join-Path $caseRoot "go.txt"
        $holder = $null
        $writers = @()
        try {
            $holder = Start-Worker -Root $caseRoot -Mode "hold-mutex" -Ready $ready -Stop $stop -Tag "hold"
            Wait-ForFile $ready
            $writers = @(1..4 | ForEach-Object { Start-Worker -Root $caseRoot -Mode "write" -Go $go -Tag "u$_" -Count 50 })
            [System.IO.File]::WriteAllText($go, "go")
            foreach ($writer in $writers) { Wait-Worker $writer }
        }
        finally {
            foreach ($writer in $writers) { Stop-Driver $writer }
            [System.IO.File]::WriteAllText($stop, "stop")
            if ($null -ne $holder) { Wait-Worker $holder }
        }
        $lines = @([System.IO.File]::ReadAllLines((Join-Path $caseRoot "logs\model-calls.jsonl")) | Where-Object { $_.Trim() -ne "" })
        Assert-Equal "JSONL lines" 201 $lines.Count
        $ids = @{}
        foreach ($line in $lines) { $ids[[string]($line.TrimStart([char]0xFEFF) | ConvertFrom-Json).call_id] = $true }
        Assert-Equal "distinct call_id" 201 $ids.Count
    }

    Test-Case "FR-307 gate finding 11 (B4 code): a refused telemetry mutex name sets LockTimedOut on the reader at once, and a specify run records telemetry_lock_timeout on its agent stages while the record is still joined" {
        $blocker = New-RefusedMutex (Get-HarnessTelemetryMutexName -LogDir $harnessLogs)
        try {
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $read = Read-HarnessModelTelemetry -Root $harnessRoot -LengthOnly
            Assert-True "LockTimedOut for a refused name" $read.LockTimedOut
            Assert-True "no wait for a refused name ($($watch.ElapsedMilliseconds) ms)" ($watch.ElapsedMilliseconds -lt 2000)
            $run = Invoke-Cmd "specify" -Target (New-Target) -Options @{ Name = "refusedlog" } -Telemetry ([ordered]@{ runner1 = @(@{ callId = "b6-refused-call" }) })
            Assert-Protocol $run 0
            $generate = @($run.Manifest.stages | Where-Object { $_.id -ceq "spec-generate" })[0]
            Assert-True "spec-generate warning telemetry_lock_timeout" (@($generate.warnings) -ccontains "telemetry_lock_timeout")
            Assert-Equal "record joined without the lock" "b6-refused-call" $generate.callId
            Assert-True "run warning telemetry_lock_timeout" (@($run.Manifest.warnings) -ccontains "telemetry_lock_timeout")
        }
        finally { $blocker.Dispose() }
    }

    Test-Case "B6 in-process cases never reached the network (Invoke-RestMethod shadow)" {
        Assert-Equal "violations" 0 $script:restViolations
    }
}
finally {
    foreach ($driver in $script:drivers) { try { if (-not $driver.Process.HasExited) { $driver.Process.Kill(); [void]$driver.Process.WaitForExit(30000) } } catch { } }
    $env:Path = $originalPath
    foreach ($name in $testVariables) { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
    Restore-EngineSuite
}

Write-EngineSuiteSummary
if ($script:failed -eq 0) { exit 0 }
exit 1
