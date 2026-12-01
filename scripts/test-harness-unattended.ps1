<#
.SYNOPSIS
    Offline suite for the last package of Phase 3 (B9): AC-306 (write boundaries of every
    command), AC-326 (unattended behavior), AC-324 (static scan of the four CLI files and
    of the new suites) and AC-325 (footprint of the whole phase: phase2-calibrated to
    phase3-done, Phase 4 D-409).

.DESCRIPTION
    One temporary harness from the engine fake host (tests\lib\engine-fake-host.ps1, its
    four guards) with harness.ps1 and the scripts it calls (the real ones). Four parts:
      - AC-326 (no model): harness.ps1 as powershell.exe -NoProfile -NonInteractive with
        stdin a pipe that stays open and idle, for every command that needs no model: a
        command that read stdin or prompted would wait and be killed at the limit;
      - AC-326 and AC-306 (every command of the FR-302 table): harness.ps1 inside the engine
        fake host, stdin closed at once. Each case ends before its limit with the exit code
        of the table, the protocol lines (RUN_ID: first, ERROR: then MANIFEST: last) and a
        valid manifest, and a SHA-256 tripwire around it: the target outside .ai-harness\
        (a .git\index file included) is byte-identical, the harness root changes only in
        runs\<id>\ and logs\, a read-only command and validate change no file, and the
        legacy specify.ps1 changes only specs\ and logs\;
      - AC-324: an AST scan of harness.ps1, lib\cli.ps1, lib\workflow.ps1, lib\manifest.ps1
        for the NFR-301 commands (the scan itself is proven on constructs it must find),
        JSON depth, and .Exception.Message in an assertion of a new suite; every .ps1
        under scripts\ and tests\ parses;
      - AC-325: git diff --name-status phase2-calibrated phase3-done (the two tags, not the
        working tree: Phase 4 D-409) lists only the files of "Affected Files" and
        docs\audits\*phase3* (skipped, and reported as SKIPPED_TESTS, where git or a tag
        is absent).
    No Ollama, no network. PATH is one empty folder for the children. Expected values are
    literals worked out from the spec, or hashes from Get-FileHash.
#>
param()

$ErrorActionPreference = "Stop"

$scriptsDirectory = $PSScriptRoot
. (Join-Path $scriptsDirectory "..\tests\lib\engine-fake-host.ps1")

# git is looked up before PATH is emptied for the children (AC-325 only reads).
$gitExe = $null
$gitCommand = Get-Command -Name "git" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -ne $gitCommand) { $gitExe = [string]$gitCommand.Source }

$fixturesDirectory = Join-Path $root "tests\fixtures"
foreach ($path in @(
        (Join-Path $scriptsDirectory "harness.ps1"),
        (Join-Path $scriptsDirectory "specify.ps1"),
        (Join-Path $scriptsDirectory "lib\cli.ps1"),
        (Join-Path $scriptsDirectory "lib\workflow.ps1"),
        (Join-Path $scriptsDirectory "lib\manifest.ps1"),
        (Join-Path $scriptsDirectory "validate-spec.ps1"),
        (Join-Path $scriptsDirectory "scan-repository.ps1"),
        (Join-Path $scriptsDirectory "build-context.ps1"),
        (Join-Path $scriptsDirectory "lib\run-manifest.schema.json"),
        (Join-Path $fixturesDirectory "minimal-valid-spec.md"),
        (Join-Path $fixturesDirectory "invalid-spec.md"))) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Required path not found: $path" }
}

$originalPath = $env:Path

try {
    Initialize-EngineSuite

    foreach ($name in @("harness.ps1", "specify.ps1", "validate-spec.ps1", "scan-repository.ps1", "build-context.ps1")) {
        Copy-Item -LiteralPath (Join-Path $scriptsDirectory $name) -Destination (Join-Path $harnessRoot "scripts\$name")
    }
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "lib\run-manifest.schema.json") -Destination (Join-Path $harnessRoot "scripts\lib\run-manifest.schema.json")
    $harnessScript = Join-Path $harnessRoot "scripts\harness.ps1"

    $binDirectory = Join-Path $tempRoot "bin"
    [void][System.IO.Directory]::CreateDirectory($binDirectory)
    $env:Path = $binDirectory

    . (Join-Path $harnessRoot "scripts\lib\cli.ps1")

    $baseConfig = New-V2Config
    [System.IO.File]::WriteAllText($harnessConfig, $baseConfig, $utf8NoBom)
    $runsDirectory = Join-Path $harnessRoot "runs"
    $legacySpecsDirectory = Join-Path $harnessRoot "specs"
    [void][System.IO.Directory]::CreateDirectory($legacySpecsDirectory)
    $validSpecText = Read-Utf8 (Join-Path $fixturesDirectory "minimal-valid-spec.md")
    $task = "Deterministic test task"
    $tagsOk = New-Step "ok" @{ models = @("test-model-alpha") }
    $tagsBoth = New-Step "ok" @{ models = @("test-model-alpha", "test-model-beta") }
    $versionOk = New-Step "ok" @{ version = "0.9.9" }
    $script:caseIndex = 0
    $limitSeconds = 120

    # -----------------------------------------------------------------------
    # Helpers
    # -----------------------------------------------------------------------

    function Get-Sha {
        param([string]$Path)
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    # Sorted "relative path|sha256" lines of every file below a folder (hidden files too);
    # -SkipTopLevel names top-level folders left out. A missing folder lists nothing.
    function Get-TreeListing {
        param([string]$Path, [string[]]$SkipTopLevel = @())
        if (-not (Test-Path -LiteralPath $Path)) { return "" }
        $prefix = $Path.TrimEnd('\') + '\'
        $list = New-Object 'System.Collections.Generic.List[string]'
        foreach ($file in @(Get-ChildItem -LiteralPath $Path -Recurse -Force -File)) {
            $relative = $file.FullName.Substring($prefix.Length)
            $top = $relative.Split('\')[0]
            if ($SkipTopLevel -contains $top) { continue }
            $list.Add($relative.ToLowerInvariant() + "|" + (Get-Sha $file.FullName))
        }
        $sorted = $list.ToArray()
        [Array]::Sort($sorted, [System.StringComparer]::Ordinal)
        return ($sorted -join "`n")
    }

    # A target with files of its own, a fake .git\index (the tripwire reads bytes, it does
    # not need git) and a specification family for review and revise.
    function New-Target {
        $script:caseIndex++
        $path = Join-Path $tempRoot ("targets\t" + $script:caseIndex)
        [void][System.IO.Directory]::CreateDirectory($path)
        [void][System.IO.Directory]::CreateDirectory((Join-Path $path "docs"))
        [void][System.IO.Directory]::CreateDirectory((Join-Path $path ".git"))
        [void][System.IO.Directory]::CreateDirectory((Join-Path $path ".ai-harness\specs"))
        [System.IO.File]::WriteAllText((Join-Path $path "README.md"), "# Demo`r`n", $utf8NoBom)
        [System.IO.File]::WriteAllText((Join-Path $path "docs\guide.md"), "guide`r`n", $utf8NoBom)
        [System.IO.File]::WriteAllBytes((Join-Path $path ".git\index"), [byte[]](68, 73, 82, 67, 0, 0, 0, 2, 1, 2, 3, 4))
        [System.IO.File]::WriteAllText((Join-Path $path ".git\HEAD"), "ref: refs/heads/main`n", $utf8NoBom)
        return $path
    }

    function Add-Family {
        param([string]$Target)
        $directory = Join-Path $Target ".ai-harness\specs"
        [System.IO.File]::WriteAllText((Join-Path $directory "demo.md"), $validSpecText, $utf8NoBom)
        [System.IO.File]::WriteAllText((Join-Path $directory "demo.review.md"), "# Specification Review`r`n`r`n## Status`r`n`r`nFAIL`r`n`r`nOld review.`r`n", $utf8NoBom)
    }

    # The snapshot taken BEFORE a command. Invoke-Case empties logs\ before every case, so the
    # folder is emptied here first: the comparison then sees only what the command wrote.
    function Get-SnapshotBefore {
        param([string]$Target)
        if (Test-Path -LiteralPath $harnessLogs) { Remove-Item -LiteralPath $harnessLogs -Recurse -Force }
        return (Get-Snapshot $Target)
    }

    function Get-Snapshot {
        param([string]$Target)
        return [pscustomobject]@{
            TargetAll      = $(if ($Target -ne "") { Get-TreeListing $Target } else { "" })
            TargetOutside  = $(if ($Target -ne "") { Get-TreeListing $Target -SkipTopLevel @(".ai-harness") } else { "" })
            HarnessAll     = (Get-TreeListing $harnessRoot)
            HarnessOutside = (Get-TreeListing $harnessRoot -SkipTopLevel @("runs", "logs"))
            LegacyOutside  = (Get-TreeListing $harnessRoot -SkipTopLevel @("specs", "logs"))
            Runs           = (Get-TreeListing $runsDirectory)
        }
    }

    # The lines of a case without the fake host banner, plus the run id and manifest path.
    function Add-RunFields {
        param($Run)
        $Run | Add-Member -NotePropertyName RunId -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName ManifestPath -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName Manifest -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName ManifestText -NotePropertyValue $null
        $lines = @($Run.Lines)
        $first = @($lines | Where-Object { $_.StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal) })
        if ($first.Count -gt 0) { $Run.RunId = $first[0].Substring(8) }
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal)) {
            $Run.ManifestPath = $lines[$lines.Count - 1].Substring(10)
            if ([System.IO.File]::Exists($Run.ManifestPath)) {
                $Run.ManifestText = [System.IO.File]::ReadAllText($Run.ManifestPath)
                $Run.Manifest = $Run.ManifestText | ConvertFrom-Json
            }
        }
    }

    # harness.ps1 inside the engine fake host, stdin closed, a time limit. Returns the run
    # with Lines (no banner), RunId and Manifest.
    function Invoke-Unattended {
        param([string]$Name, [string[]]$Arguments, [object[]]$TagsSteps = @(), [object[]]$GenerateSteps = @(), [object[]]$VersionSteps = @(), [string]$Script = "harness.ps1", [hashtable]$ScriptArguments = @{}, [switch]$RepeatLastGenerate)
        $splat = @{ Name = $Name; ConfigText = $baseConfig; Script = $Script; TagsSteps = $TagsSteps; GenerateSteps = $GenerateSteps; VersionSteps = $VersionSteps; TypedExceptions = $true; ClosedStdin = $true; TimeoutSec = $limitSeconds }
        if ($Script -ceq "harness.ps1") { $splat.ArgumentList = $Arguments } else { $splat.Arguments = $ScriptArguments }
        if ($RepeatLastGenerate) { $splat.RepeatLastGenerate = $true }
        $case = Invoke-Case @splat
        Assert-Guards $case
        Assert-True "ended before the limit of $limitSeconds s" (-not $case.TimedOut)
        $run = [pscustomobject]@{ ExitCode = $case.ExitCode; Lines = @($case.Lines | Where-Object { -not $_.StartsWith("FAKE-HOST:", [System.StringComparison]::Ordinal) }); Case = $case; ElapsedMs = $case.ElapsedMs }
        Add-RunFields $run
        return $run
    }

    # RUN_ID first, MANIFEST last, for a nonzero exit exactly one ERROR line of the category
    # just before MANIFEST; the manifest is valid and holds the exit code.
    function Assert-Protocol {
        param($Run, [int]$ExitCode, [string]$Category = "")
        $lines = @($Run.Lines)
        Assert-Equal "exit code" $ExitCode $Run.ExitCode
        Assert-True "first line is RUN_ID: ($($lines[0]))" ($lines[0].StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal))
        $last = $lines[$lines.Count - 1]
        Assert-True "last line is MANIFEST: ($last)" ($last.StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal))
        Assert-True "the manifest path is absolute" ([System.IO.Path]::IsPathRooted($last.Substring(10)))
        Assert-True "the manifest exists" ([System.IO.File]::Exists($last.Substring(10)))
        if ($ExitCode -eq 0) { Assert-Equal "ERROR lines" 0 @($lines | Where-Object { $_.StartsWith("ERROR: ", [System.StringComparison]::Ordinal) }).Count }
        else {
            Assert-Equal "ERROR <category> lines" 1 @($lines | Where-Object { $_.StartsWith("ERROR: $($Category): ", [System.StringComparison]::Ordinal) }).Count
            Assert-True "ERROR just before MANIFEST ($($lines[$lines.Count - 2]))" ($lines[$lines.Count - 2].StartsWith("ERROR: $($Category): ", [System.StringComparison]::Ordinal))
        }
        $check = Test-HarnessManifest -Manifest $Run.ManifestText
        Assert-True "the manifest is valid: $(@($check.errors) -join '; ')" $check.valid
        Assert-Equal "manifest exitCode" $ExitCode $Run.Manifest.exitCode
        Assert-Equal "manifest runId" $Run.RunId $Run.Manifest.runId
    }

    # AC-306 for a command that makes a run: the target outside .ai-harness\ and the harness
    # root outside runs\ and logs\ are byte-identical, and every file that is new or changed
    # under runs\ is inside runs\<the run id>\.
    function Assert-RunFootprint {
        param($Before, $After, [string]$RunId, [switch]$NoTarget)
        if (-not $NoTarget) { Assert-Equal "the target outside .ai-harness\" $Before.TargetOutside $After.TargetOutside }
        Assert-Equal "the harness root outside runs\ and logs\" $Before.HarnessOutside $After.HarnessOutside
        $beforeRuns = @{}
        foreach ($line in @($Before.Runs -split "`n" | Where-Object { $_ -ne "" })) { $beforeRuns[$line] = $true }
        foreach ($line in @($After.Runs -split "`n" | Where-Object { $_ -ne "" })) {
            if ($beforeRuns.ContainsKey($line)) { continue }
            Assert-True "a new or changed file under runs\ is inside runs\$RunId\ ($line)" ($line.StartsWith(($RunId.ToLowerInvariant() + "\"), [System.StringComparison]::Ordinal))
        }
        Assert-Equal "no file of runs\ was removed" 0 @($beforeRuns.Keys | Where-Object { $After.Runs -notmatch [regex]::Escape($_) }).Count
    }

    # AC-306 for a read-only command and validate: no file changes anywhere.
    function Assert-NoChange {
        param($Before, $After)
        Assert-Equal "the target" $Before.TargetAll $After.TargetAll
        Assert-Equal "the harness root (runs\ and logs\ included)" $Before.HarnessAll $After.HarnessAll
    }

    $unsupported = @("architecture", "plan", "qa", "code-review", "develop")

    # -----------------------------------------------------------------------
    # Part 1 (AC-326): no model, stdin a pipe that stays open and idle
    # -----------------------------------------------------------------------

    Write-Host ""
    Write-Host "=== AC-326: commands without a model, stdin open and idle ===" -ForegroundColor Cyan

    $openTarget = New-Target
    $specFile = Join-Path $tempRoot "valid.md"
    [System.IO.File]::WriteAllText($specFile, $validSpecText, $utf8NoBom)
    $openRows = @(
        @{ Label = "stages"; Arguments = @("stages"); Exit = 0 },
        @{ Label = "stages -Json"; Arguments = @("stages", "-Json"); Exit = 0 },
        @{ Label = "config"; Arguments = @("config"); Exit = 0 },
        @{ Label = "config -Json"; Arguments = @("config", "-Json"); Exit = 0 },
        @{ Label = "validate"; Arguments = @("validate", "-SpecFile", $specFile); Exit = 0 },
        @{ Label = "list"; Arguments = @("list"); Exit = 0 },
        @{ Label = "scan"; Arguments = @("scan", "-TargetPath", $openTarget); Exit = 0 },
        @{ Label = "context"; Arguments = @("context", "-TargetPath", $openTarget, "-Include", "README.md"); Exit = 0 },
        @{ Label = "a bad option"; Arguments = @("stages", "-NoSuchOption"); Exit = 2 },
        @{ Label = "an unknown command"; Arguments = @("no-such-command"); Exit = 2 },
        @{ Label = "no command at all"; Arguments = @(); Exit = 2 }
    )
    foreach ($command in $unsupported) { $openRows += @{ Label = $command; Arguments = @($command, "-TargetPath", $openTarget); Exit = 4 } }
    foreach ($row in $openRows) {
        Test-Case "AC-326 harness $($row.Label) with stdin open and idle: ends before the limit with exit $($row.Exit)" {
            $child = Invoke-ProcessWithStdin -ArgumentList (@("-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", $harnessScript) + @($row.Arguments)) -Stdin "Open" -TimeoutSec $limitSeconds
            Assert-True "ended before the limit of $limitSeconds s (elapsed $($child.ElapsedMs) ms)" (-not $child.TimedOut)
            Assert-Equal "exit code" $row.Exit $child.ExitCode
            if ($row.Exit -eq 2) { Assert-True "an ERROR: invalid_arguments: line" (@($child.Lines | Where-Object { $_.StartsWith("ERROR: invalid_arguments:", [System.StringComparison]::Ordinal) }).Count -eq 1) }
        }
    }

    # -----------------------------------------------------------------------
    # Part 2 (AC-326, AC-306): every command, stdin closed, with the tripwire
    # -----------------------------------------------------------------------

    Write-Host ""
    Write-Host "=== AC-326 / AC-306: every command, stdin closed, with the SHA-256 tripwire ===" -ForegroundColor Cyan

    $script:specifyRunId = $null
    $script:specifyTarget = $null

    Test-Case "AC-326 / AC-306 specify (success): exit 0, RUN_ID first, MANIFEST last, the target outside .ai-harness\ and the harness root outside runs\ and logs\ unchanged, the new files only in runs\<id>\" {
        $target = New-Target
        $before = Get-SnapshotBefore $target
        $run = Invoke-Unattended -Name "u-specify-ok" -Arguments @("specify", "-TargetPath", $target, "-Name", "demo", "-Task", $task) -TagsSteps @($tagsOk, $tagsOk) -GenerateSteps @((& $okReply $validSpecText), (& $okReply $reviewPass))
        Assert-Protocol $run 0
        $after = Get-Snapshot $target
        Assert-RunFootprint $before $after $run.RunId
        Assert-True "the specification is written below .ai-harness\specs\" (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\demo.md"))
        Assert-True "logs\ has the telemetry of the agent calls" (Test-Path -LiteralPath (Join-Path $harnessLogs "model-calls.jsonl"))
        $script:specifyRunId = $run.RunId
        $script:specifyTarget = $target
    }

    Test-Case "AC-326 / AC-306 specify (failure, a 500 from the reviewer): exit 2 http_error, the same boundaries" {
        $target = New-Target
        $before = Get-SnapshotBefore $target
        $http500 = New-Step "http" @{ status = 500; body = '{"error":"internal server error"}' }
        $run = Invoke-Unattended -Name "u-specify-fail" -Arguments @("specify", "-TargetPath", $target, "-Name", "demo", "-Task", $task) -TagsSteps @($tagsOk, $tagsOk) -GenerateSteps @((& $okReply $validSpecText), $http500, $http500)
        Assert-Protocol $run 2 "http_error"
        Assert-RunFootprint $before (Get-Snapshot $target) $run.RunId
    }

    Test-Case "AC-326 / AC-306 specify refused as artifact_exists: exit 2, no model request, the target is byte-identical (the whole target, .ai-harness\ included)" {
        $before = Get-SnapshotBefore $script:specifyTarget
        $run = Invoke-Unattended -Name "u-specify-exists" -Arguments @("specify", "-TargetPath", $script:specifyTarget, "-Name", "demo", "-Task", $task) -TagsSteps @($tagsOk) -GenerateSteps @((& $okReply $validSpecText))
        Assert-Protocol $run 2 "artifact_exists"
        Assert-Equal "model requests" 0 $run.Case.Calls.Count
        $after = Get-Snapshot $script:specifyTarget
        Assert-Equal "the whole target" $before.TargetAll $after.TargetAll
        Assert-RunFootprint $before $after $run.RunId
    }

    Test-Case "AC-326 / AC-306 review -Revision 0: exit 0, the target outside .ai-harness\ and the harness root outside runs\ and logs\ unchanged" {
        $target = New-Target
        Add-Family $target
        [System.IO.File]::Delete((Join-Path $target ".ai-harness\specs\demo.review.md"))
        $before = Get-SnapshotBefore $target
        $run = Invoke-Unattended -Name "u-review" -Arguments @("review", "-TargetPath", $target, "-Name", "demo", "-Task", $task, "-Revision", "0") -TagsSteps @($tagsOk) -GenerateSteps @((& $okReply $reviewPass))
        Assert-Protocol $run 0
        Assert-RunFootprint $before (Get-Snapshot $target) $run.RunId
        Assert-True "demo.review.md is written" (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\demo.review.md"))
    }

    Test-Case "AC-326 / AC-306 revise -Revision 1: exit 0, the same boundaries" {
        $target = New-Target
        Add-Family $target
        $before = Get-SnapshotBefore $target
        $run = Invoke-Unattended -Name "u-revise" -Arguments @("revise", "-TargetPath", $target, "-Name", "demo", "-Task", $task, "-Revision", "1") -TagsSteps @($tagsOk) -GenerateSteps @((& $okReply $validSpecText))
        Assert-Protocol $run 0
        Assert-RunFootprint $before (Get-Snapshot $target) $run.RunId
        Assert-True "demo.revised-v1.md is written" (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\demo.revised-v1.md"))
    }

    Test-Case "AC-326 / AC-306 review with a missing input is an argument error: exit 2, one ERROR: invalid_arguments: line, no run is created, nothing changes" {
        $target = New-Target
        $before = Get-SnapshotBefore $target
        $run = Invoke-Unattended -Name "u-review-missing" -Arguments @("review", "-TargetPath", $target, "-Name", "demo", "-Task", $task) -TagsSteps @($tagsOk) -GenerateSteps @((& $okReply $reviewPass))
        Assert-Equal "exit" 2 $run.ExitCode
        Assert-Equal "lines" 1 $run.Lines.Count
        Assert-True "ERROR: invalid_arguments:" ($run.Lines[0].StartsWith("ERROR: invalid_arguments:", [System.StringComparison]::Ordinal))
        Assert-NoChange $before (Get-Snapshot $target)
    }

    Test-Case "AC-326 / AC-306 scan: exit 0, only runs\<id>\ is written, the target is byte-identical (the whole target)" {
        $target = New-Target
        $before = Get-SnapshotBefore $target
        $run = Invoke-Unattended -Name "u-scan" -Arguments @("scan", "-TargetPath", $target)
        Assert-Protocol $run 0
        $after = Get-Snapshot $target
        Assert-Equal "the whole target" $before.TargetAll $after.TargetAll
        Assert-RunFootprint $before $after $run.RunId
        Assert-True "scan writes nothing to logs\" (-not (Test-Path -LiteralPath $harnessLogs))
    }

    Test-Case "AC-326 / AC-306 context: exit 0, only runs\<id>\ is written, the target is byte-identical" {
        $target = New-Target
        $before = Get-SnapshotBefore $target
        $run = Invoke-Unattended -Name "u-context" -Arguments @("context", "-TargetPath", $target, "-Include", "README.md,docs/guide.md")
        Assert-Protocol $run 0
        $after = Get-Snapshot $target
        Assert-Equal "the whole target" $before.TargetAll $after.TargetAll
        Assert-RunFootprint $before $after $run.RunId
    }

    Test-Case "AC-326 / AC-306 context refused (context_invalid for a path outside the scan): exit 2, nothing outside runs\<id>\ changes" {
        $target = New-Target
        $before = Get-SnapshotBefore $target
        $run = Invoke-Unattended -Name "u-context-bad" -Arguments @("context", "-TargetPath", $target, "-Include", "missing.md")
        Assert-Protocol $run 2 "context_invalid"
        $after = Get-Snapshot $target
        Assert-Equal "the whole target" $before.TargetAll $after.TargetAll
        Assert-RunFootprint $before $after $run.RunId
    }

    foreach ($command in $unsupported) {
        Test-Case "AC-326 / AC-306 $($command): exit 4, one stage of kind unsupported, the target is byte-identical, only runs\<id>\ is written" {
            $target = New-Target
            $before = Get-SnapshotBefore $target
            $run = Invoke-Unattended -Name "u-unsupported-$command" -Arguments @($command, "-TargetPath", $target)
            Assert-Protocol $run 4 "unsupported_stage"
            $after = Get-Snapshot $target
            Assert-Equal "the whole target" $before.TargetAll $after.TargetAll
            Assert-RunFootprint $before $after $run.RunId
        }
    }

    # The read-only commands: no file changes anywhere, the run of the first case is the
    # one status reads.
    $readOnly = @(
        @{ Label = "status"; Arguments = { @("status", "-RunId", $script:specifyRunId) }; Exit = 0 },
        @{ Label = "status -Json"; Arguments = { @("status", "-RunId", $script:specifyRunId, "-Json") }; Exit = 0 },
        @{ Label = "list"; Arguments = { @("list") }; Exit = 0 },
        @{ Label = "list -Json -Last 1"; Arguments = { @("list", "-Json", "-Last", "1") }; Exit = 0 },
        @{ Label = "stages"; Arguments = { @("stages") }; Exit = 0 },
        @{ Label = "stages -Json"; Arguments = { @("stages", "-Json") }; Exit = 0 },
        @{ Label = "config"; Arguments = { @("config") }; Exit = 0 },
        @{ Label = "config -Json"; Arguments = { @("config", "-Json") }; Exit = 0 },
        @{ Label = "validate (a valid specification)"; Arguments = { @("validate", "-SpecFile", $specFile) }; Exit = 0 },
        @{ Label = "validate (an invalid specification: exit 1)"; Arguments = { @("validate", "-SpecFile", (Join-Path $fixturesDirectory "invalid-spec.md")) }; Exit = 1 }
    )
    foreach ($row in $readOnly) {
        Test-Case "AC-326 / AC-306 $($row.Label): exit $($row.Exit), no run, no prompt, no file changes anywhere (target and harness root, runs\ and logs\ included)" {
            $before = Get-SnapshotBefore $script:specifyTarget
            $run = Invoke-Unattended -Name "u-ro" -Arguments (& $row.Arguments)
            Assert-Equal "exit code" $row.Exit $run.ExitCode
            Assert-True "no RUN_ID line" (@($run.Lines | Where-Object { $_.StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal) }).Count -eq 0)
            Assert-True "no MANIFEST line" (@($run.Lines | Where-Object { $_.StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal) }).Count -eq 0)
            Assert-NoChange $before (Get-Snapshot $script:specifyTarget)
        }
    }

    foreach ($mode in @(@("doctor"), @("doctor", "-Json"))) {
        Test-Case "AC-326 / AC-306 $($mode -join ' ') (without -LoadCheck): exit 0 and no file changes anywhere" {
            $before = Get-SnapshotBefore $script:specifyTarget
            $run = Invoke-Unattended -Name "u-doctor" -Arguments $mode -TagsSteps @($tagsBoth) -VersionSteps @($versionOk)
            Assert-Equal "exit code" 0 $run.ExitCode
            Assert-NoChange $before (Get-Snapshot $script:specifyTarget)
        }
    }

    Test-Case "AC-326 harness.ps1 with no command, an unknown command and an unknown option: exit 2, one ERROR: invalid_arguments: line each, no run, no file changes" {
        $before = Get-SnapshotBefore $script:specifyTarget
        foreach ($arguments in @(@(), @("no-such-command"), @("stages", "-NoSuchOption"))) {
            $run = Invoke-Unattended -Name "u-bad" -Arguments $arguments
            Assert-Equal "exit for '$($arguments -join ' ')'" 2 $run.ExitCode
            Assert-Equal "lines for '$($arguments -join ' ')'" 1 $run.Lines.Count
            Assert-True "ERROR: invalid_arguments:" ($run.Lines[0].StartsWith("ERROR: invalid_arguments:", [System.StringComparison]::Ordinal))
        }
        Assert-NoChange $before (Get-Snapshot $script:specifyTarget)
    }

    Test-Case "AC-306 legacy specify.ps1 (real scripts, fake host, stdin closed): the harness root changes only in specs\ and logs\; no runs\ file is created or changed" {
        $before = Get-SnapshotBefore ""
        $run = Invoke-Unattended -Name "u-legacy" -Script "specify.ps1" -ScriptArguments @{ Task = $task; Name = "legacy-demo" } -TagsSteps @($tagsOk, $tagsOk) -GenerateSteps @((& $okReply $validSpecText), (& $okReply $reviewPass))
        Assert-Equal "exit code" 0 $run.ExitCode
        $after = Get-Snapshot ""
        Assert-Equal "the harness root outside specs\ and logs\" $before.LegacyOutside $after.LegacyOutside
        Assert-Equal "runs\" $before.Runs $after.Runs
        Assert-True "specs\legacy-demo.md is written" (Test-Path -LiteralPath (Join-Path $legacySpecsDirectory "legacy-demo.md"))
        Assert-True "no run id on the output" (@($run.Lines | Where-Object { $_.StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal) -or $_.StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal) }).Count -eq 0)
    }

    # -----------------------------------------------------------------------
    # Part 3 (AC-324): static scans
    # -----------------------------------------------------------------------

    Write-Host ""
    Write-Host "=== AC-324: static scans ===" -ForegroundColor Cyan

    $forbiddenCommands = @("Read-Host", "pause", "Start-Process", "Start-Job", "Start-ThreadJob", "Invoke-WebRequest", "Invoke-RestMethod", "Get-Credential", "Invoke-Expression", "iwr", "irm", "curl", "wget", "saps", "sajb")
    $forbiddenMembers = @("ReadLine", "ReadKey", "ReadToEnd", "OpenStandardInput", "PromptForChoice", "Prompt", "PromptForCredential")

    # Findings of the NFR-301 scan in one script text: "<line>: <what>".
    function Get-Nfr301Findings {
        param([string]$Text)
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$errors)
        $found = New-Object 'System.Collections.Generic.List[string]'
        foreach ($node in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))) {
            $name = [string]$node.GetCommandName()
            if ([string]::IsNullOrEmpty($name)) { continue }
            foreach ($forbidden in $forbiddenCommands) {
                if ($name -ieq $forbidden) { $found.Add("$($node.Extent.StartLineNumber): command $name") }
            }
            if ($name -ieq "ConvertFrom-Json") {
                foreach ($element in @($node.CommandElements)) {
                    if ($element -is [System.Management.Automation.Language.CommandParameterAst] -and $element.ParameterName -ieq "AsHashtable") { $found.Add("$($node.Extent.StartLineNumber): ConvertFrom-Json -AsHashtable") }
                }
            }
            if ($name -ieq "ConvertTo-Json") {
                $depth = $null
                $elements = @($node.CommandElements)
                for ($i = 0; $i -lt $elements.Count; $i++) {
                    if ($elements[$i] -is [System.Management.Automation.Language.CommandParameterAst] -and $elements[$i].ParameterName -ieq "Depth" -and $i + 1 -lt $elements.Count) {
                        $value = $elements[$i + 1]
                        if ($value -is [System.Management.Automation.Language.ConstantExpressionAst]) { $depth = [int]$value.Value } else { $depth = 99 }
                    }
                }
                if ($null -eq $depth -or $depth -lt 10) { $found.Add("$($node.Extent.StartLineNumber): ConvertTo-Json without a -Depth of at least 10") }
            }
        }
        foreach ($node in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true))) {
            $member = [string]$node.Member.Extent.Text
            if ($forbiddenMembers -ccontains $member) { $found.Add("$($node.Extent.StartLineNumber): member $member") }
        }
        foreach ($node in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.MemberExpressionAst] -and $n -isnot [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true))) {
            $text = [string]$node.Extent.Text
            if ($text -imatch '\[console\]::in\b' -or $text -imatch '\[system\.console\]::in\b') { $found.Add("$($node.Extent.StartLineNumber): [Console]::In") }
        }
        return @($found.ToArray())
    }

    $cliFiles = @("harness.ps1", "lib\cli.ps1", "lib\workflow.ps1", "lib\manifest.ps1")

    Test-Case "AC-324 the scan finds every NFR-301 construct it is meant to find (so an empty result below means something)" {
        $samples = [ordered]@{
            "Read-Host"                  = 'Read-Host "x"'
            "pause"                      = 'pause'
            "Start-Process"              = 'Start-Process notepad'
            "Start-Job"                  = 'Start-Job { 1 }'
            "Invoke-WebRequest"          = 'Invoke-WebRequest -Uri http://x'
            "Invoke-RestMethod"          = 'Invoke-RestMethod -Uri http://x'
            "irm alias"                  = 'irm http://x'
            "Host.UI.Prompt"             = '$Host.UI.Prompt("a", "b", $null)'
            "Host.UI.PromptForChoice"    = '$Host.UI.PromptForChoice("a", "b", $null, 0)'
            "Console ReadLine"           = '[Console]::ReadLine()'
            "Console In"                 = '[Console]::In.ReadToEnd()'
            "OpenStandardInput"          = '[Console]::OpenStandardInput()'
            "-AsHashtable"               = 'ConvertFrom-Json -InputObject $x -AsHashtable'
            "ConvertTo-Json no depth"    = 'ConvertTo-Json -InputObject $x'
            "ConvertTo-Json depth 9"     = 'ConvertTo-Json -InputObject $x -Depth 9'
        }
        foreach ($label in $samples.Keys) {
            Assert-True "the scan finds '$label'" (@(Get-Nfr301Findings $samples[$label]).Count -ge 1)
        }
        Assert-Equal "a clean script" 0 @(Get-Nfr301Findings 'ConvertTo-Json -InputObject $x -Depth 10; Write-Output "a"').Count
    }

    foreach ($file in $cliFiles) {
        Test-Case "AC-324 NFR-301 static scan of scripts\${file}: no Read-Host, pause, Start-Process, Start-Job, HTTP cmdlet, host prompt or stdin read, no -AsHashtable, every ConvertTo-Json with a -Depth of at least 10" {
            $text = [System.IO.File]::ReadAllText((Join-Path $scriptsDirectory $file))
            $findings = @(Get-Nfr301Findings $text)
            Assert-Equal "findings" "" ($findings -join "; ")
        }
    }

    # A .Exception.Message that is an argument of an Assert-* command or an operand of a
    # comparison in a suite (PowerShell, .NET and Ollama text is never asserted, NFR-303).
    function Get-MessageAssertions {
        param([string]$Text)
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$errors)
        $found = New-Object 'System.Collections.Generic.List[string]'
        $comparison = @("Ceq", "Cne", "Ieq", "Ine", "Cmatch", "Imatch", "Cnotmatch", "Inotmatch", "Clike", "Ilike", "Cnotlike", "Inotlike", "Ccontains", "Icontains")
        foreach ($node in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.MemberExpressionAst] }, $true))) {
            if ([string]$node.Member.Extent.Text -cne "Message") { continue }
            $inner = $node.Expression
            if ($inner -isnot [System.Management.Automation.Language.MemberExpressionAst] -or [string]$inner.Member.Extent.Text -cne "Exception") { continue }
            $parent = $node.Parent
            $flagged = $false
            while ($null -ne $parent -and $parent -isnot [System.Management.Automation.Language.ScriptBlockAst]) {
                if ($parent -is [System.Management.Automation.Language.CommandAst] -and ([string]$parent.GetCommandName()).StartsWith("Assert-", [System.StringComparison]::OrdinalIgnoreCase)) { $flagged = $true }
                if ($parent -is [System.Management.Automation.Language.BinaryExpressionAst] -and ($comparison -contains [string]$parent.Operator)) { $flagged = $true }
                if ($parent -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and @("Contains", "StartsWith", "EndsWith", "Equals") -contains [string]$parent.Member.Extent.Text) { $flagged = $true }
                $parent = $parent.Parent
            }
            if ($flagged) { $found.Add([string]$node.Extent.StartLineNumber) }
        }
        return @($found.ToArray())
    }

    Test-Case "AC-324 the .Exception.Message scan finds an assertion and a comparison, and not a plain log line" {
        Assert-Equal "an Assert- argument" 1 @(Get-MessageAssertions 'try { x } catch { Assert-True "m" ($_.Exception.Message) }').Count
        Assert-Equal "a comparison" 1 @(Get-MessageAssertions 'try { x } catch { if ($_.Exception.Message -cne "a") { throw "b" } }').Count
        Assert-Equal "a Contains call" 1 @(Get-MessageAssertions 'try { x } catch { $ok = $_.Exception.Message.Contains("a") }').Count
        Assert-Equal "a log line" 0 @(Get-MessageAssertions 'try { x } catch { Write-Host "x $($_.Exception.Message)" }').Count
    }

    # The suites new in Phase 3; the one allowed case compares the text a MOCK stage throws
    # (the test's own literal, not text of PowerShell, .NET or Ollama).
    $newSuites = @(Get-ChildItem -LiteralPath $scriptsDirectory -Filter "test-harness-*.ps1" -File | ForEach-Object { $_.Name }) + @("test-engine-signals.ps1")
    Test-Case "AC-324 no new suite asserts on .Exception.Message (one exemption: test-harness-workflow.ps1 compares the text its own mock throws)" {
        Assert-True "the new suites were found" ($newSuites.Count -ge 9)
        $problems = New-Object 'System.Collections.Generic.List[string]'
        foreach ($suite in $newSuites) {
            $text = [System.IO.File]::ReadAllText((Join-Path $scriptsDirectory $suite))
            $lines = $text -split "`n"
            foreach ($lineNumber in @(Get-MessageAssertions $text)) {
                $source = [string]$lines[[int]$lineNumber - 1]
                if ($suite -ceq "test-harness-workflow.ps1" -and $source.Contains("mock ")) { continue }
                $problems.Add("${suite}:$lineNumber")
            }
        }
        Assert-Equal "assertions on .Exception.Message" "" ($problems -join ", ")
    }

    Test-Case "AC-324 every .ps1 file under scripts\ and tests\ parses (test-syntax.ps1 covers the same set)" {
        $bad = New-Object 'System.Collections.Generic.List[string]'
        $count = 0
        foreach ($folder in @((Join-Path $root "scripts"), (Join-Path $root "tests"))) {
            foreach ($file in @(Get-ChildItem -LiteralPath $folder -Filter "*.ps1" -File -Recurse)) {
                $count++
                $tokens = $null
                $errors = $null
                [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
                if (@($errors).Count -gt 0) { $bad.Add($file.Name) }
            }
        }
        Assert-True "files were parsed ($count)" ($count -ge 60)
        Assert-Equal "files with a syntax error" "" ($bad -join ", ")
    }

    # -----------------------------------------------------------------------
    # Part 4 (AC-325): the footprint of the whole phase
    # -----------------------------------------------------------------------

    Write-Host ""
    Write-Host "=== AC-325: git diff --name-status phase2-calibrated phase3-done ===" -ForegroundColor Cyan

    # The files of "Affected Files" (spec) and the Phase 3 notes; a pattern with a status
    # restriction lists the statuses allowed.
    $allowedPatterns = @(
        @{ Pattern = '^\.gitignore$'; Status = "M" },
        @{ Pattern = '^README\.md$'; Status = "M" },
        @{ Pattern = '^specs/harness-phase-2-shared-engine\.md$'; Status = "M" },
        @{ Pattern = '^specs/harness-phase-3-unified-cli\.md$'; Status = "AM" },
        @{ Pattern = '^docs/audits/[^/]*phase3[^/]*$'; Status = "AM" },
        @{ Pattern = '^docs/phase3-context\.md$'; Status = "AM" },
        # OQ-322 (after the tag, commit 893e0dc): the roadmap row of Affected Files.
        @{ Pattern = '^docs/roadmap/modernization-roadmap\.md$'; Status = "M" },
        @{ Pattern = '^scripts/(harness|specify|review-spec|revise-spec|run-agent|scan-repository)\.ps1$'; Status = "AM" },
        @{ Pattern = '^scripts/lib/(cli|workflow|manifest|agent-exec|telemetry)\.ps1$'; Status = "AM" },
        @{ Pattern = '^scripts/lib/run-manifest\.schema\.json$'; Status = "AM" },
        @{ Pattern = '^scripts/test-(agent-prompts|agent-telemetry-v2|agent-exec|agent-errors|scan-repository|all)\.ps1$'; Status = "M" },
        @{ Pattern = '^scripts/test-engine-callsites\.ps1$'; Status = "D" },
        @{ Pattern = '^scripts/test-engine-callsites-[a-z-]+\.ps1$'; Status = "A" },
        @{ Pattern = '^scripts/test-engine-signals\.ps1$'; Status = "A" },
        @{ Pattern = '^scripts/test-harness-[a-z0-9-]+\.ps1$'; Status = "A" },
        @{ Pattern = '^tests/lib/(engine-fake-host|compare-engine-case-names)\.ps1$'; Status = "A" },
        @{ Pattern = '^tests/fixtures/[^/]+$'; Status = "A" },
        @{ Pattern = '^tests/mocks/[^/]+$'; Status = "A" }
    )

    # Findings of the AC-325 check for a list of "<status>\t<path>" lines.
    function Get-FootprintFindings {
        param([string[]]$Lines)
        $found = New-Object 'System.Collections.Generic.List[string]'
        foreach ($line in $Lines) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            $parts = $line -split "`t"
            $status = $parts[0].Substring(0, 1)
            $path = $parts[$parts.Count - 1]
            if ($path -match '^(\.ai/|AGENTS\.md$|tests/golden/)') { $found.Add("forbidden: $line"); continue }
            $allowed = $false
            foreach ($rule in $allowedPatterns) {
                if ($path -match $rule.Pattern -and $rule.Status.Contains($status) -and $parts.Count -eq 2) { $allowed = $true }
            }
            if (-not $allowed) { $found.Add("not in Affected Files: $line") }
        }
        return @($found.ToArray())
    }

    Test-Case "AC-325 the footprint check finds a changed .ai file, AGENTS.md, a golden, a modified Phase 0 to 2 fixture or mock, a renamed file and a file outside Affected Files" {
        foreach ($bad in @("M`t.ai/config.json", "M`tAGENTS.md", "M`ttests/golden/x.txt", "M`ttests/fixtures/minimal-valid-spec.md", "D`ttests/mocks/runner-success.ps1", "R100`tscripts/a.ps1`tscripts/harness.ps1", "A`tscripts/new-tool.ps1", "M`tscripts/validate-spec.ps1", "M`tscripts/build-context.ps1")) {
            Assert-True "'$bad' is found" (@(Get-FootprintFindings @($bad)).Count -ge 1)
        }
        foreach ($good in @("A`tscripts/lib/cli.ps1", "M`tscripts/lib/agent-exec.ps1", "A`ttests/fixtures/specify-calls-x.txt", "A`tdocs/audits/2026-12-01-phase3-b9.md", "D`tscripts/test-engine-callsites.ps1", "M`tREADME.md")) {
            Assert-Equal "'$good'" 0 @(Get-FootprintFindings @($good)).Count
        }
    }

    # Phase 4 D-409: the two Phase 3 tags, not the working tree, so later phases' files are
    # not in this diff; the allowlist is unchanged.
    Test-Case "AC-325 git diff --name-status phase2-calibrated phase3-done lists only the files of Affected Files and docs\audits\*phase3*, none of .ai\, AGENTS.md, tests\golden\ or a Phase 0 to 2 fixture or mock (skipped without git or a tag)" {
        $lines = $null
        if ($null -ne $gitExe) {
            $tagFrom = & $gitExe -C $root --no-optional-locks rev-parse --verify --quiet "refs/tags/phase2-calibrated" 2>$null
            $fromFound = ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace([string]$tagFrom))
            $tagTo = & $gitExe -C $root --no-optional-locks rev-parse --verify --quiet "refs/tags/phase3-done" 2>$null
            $toFound = ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace([string]$tagTo))
            if ($fromFound -and $toFound) {
                $lines = @(& $gitExe -C $root --no-optional-locks diff --name-status "refs/tags/phase2-calibrated" "refs/tags/phase3-done" 2>$null)
                if ($LASTEXITCODE -ne 0) { $lines = $null }
            }
        }
        if ($null -eq $lines) {
            Write-Host "       [SKIP] git or the tag phase2-calibrated or phase3-done is not available: AC-325 was not verified" -ForegroundColor Yellow
            $script:skippedAc325 = $true
            return
        }
        Assert-True "the diff is not empty" ($lines.Count -gt 50)
        Assert-Equal "files outside the allowed list" "" ((Get-FootprintFindings $lines) -join "; ")
    }
}
finally {
    $env:Path = $originalPath
    Restore-EngineSuite
}

Write-EngineSuiteSummary
if ($script:skippedAc325) { Write-Host "SKIPPED_TESTS: AC-325" }
if ($script:failed -eq 0) { exit 0 }
exit 1
