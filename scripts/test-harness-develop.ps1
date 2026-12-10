<#
.SYNOPSIS
    Offline suite for 'harness approve' and 'harness develop' (Phase 5 package C):
    AC-502 (CLI part), AC-504, AC-505, AC-506 (manifest part), AC-509, plus the AC-503
    static scan of the develop functions and the canary through a develop run; and the
    Phase 8 AC-805 cases of the secret scan through develop -Include.

.DESCRIPTION
    One temporary harness from the engine fake host (tests\lib\engine-fake-host.ps1, its
    four guards) with harness.ps1, validate-spec.ps1, propose-change.ps1, the scan and
    context scripts and the manifest schema added. Guard 4 is repeated after the copies.
      - In process: Invoke-HarnessCli with mock stages written by this suite under TEMP (a
        validator whose exit code a case sets, and a developer stage that copies a fixture
        answer of tests\fixtures\proposals to -OutputFile and may write a telemetry record
        through tests\mocks\cli-stage-extras.ps1). Invoke-RestMethod is shadowed: any
        request of an in-process case is a violation.
      - Child process: harness.ps1 develop with the real propose-change.ps1 inside the
        engine fake host (AC-505 end to end, AC-506), and a holder of the artifact lock.
    Every develop case checks the AC-502 tripwire: the SHA-256 of every file of the target
    (with .ai-harness\specs, .ai-harness\approvals and .git\index) and the file list are
    equal before and after, and nothing of the harness changes outside runs\ and logs\.
    No Ollama, no network, writes only under TEMP. Expected values are literals or hashes
    from Get-FileHash. -Only <text> runs only the cases whose name contains the text (used
    for the mutation proofs).
#>
param([string]$Only = "")

$ErrorActionPreference = "Stop"

$scriptsDirectory = $PSScriptRoot
. (Join-Path $scriptsDirectory "..\tests\lib\engine-fake-host.ps1")
. (Join-Path $scriptsDirectory "..\tests\lib\secret-fixtures.ps1")

# In-process guard: no case of this suite may reach the network from the test process.
$script:restViolations = 0
function Invoke-RestMethod {
    $script:restViolations++
    throw "violation: Invoke-RestMethod was called by an in-process case"
}

$fixturesDirectory = Join-Path $root "tests\fixtures"
$proposalFixtures = Join-Path $fixturesDirectory "proposals"
foreach ($path in @(
        (Join-Path $scriptsDirectory "harness.ps1"),
        (Join-Path $scriptsDirectory "lib\cli.ps1"),
        (Join-Path $scriptsDirectory "lib\proposal.ps1"),
        (Join-Path $scriptsDirectory "propose-change.ps1"),
        (Join-Path $scriptsDirectory "validate-spec.ps1"),
        (Join-Path $scriptsDirectory "scan-repository.ps1"),
        (Join-Path $scriptsDirectory "build-context.ps1"),
        (Join-Path $scriptsDirectory "lib\run-manifest.schema.json"),
        (Join-Path $fixturesDirectory "minimal-valid-spec.md"),
        (Join-Path $mocksDirectory "cli-stage-extras.ps1"),
        $proposalFixtures)) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Required path not found: $path" }
}

$originalPath = $env:Path
$testVariables = @("AI_HARNESS_TEST_RECORD_FILE", "AI_HARNESS_TEST_HARNESS_ROOT", "AI_HARNESS_TEST_TELEMETRY_FILE", "AI_HARNESS_TEST_SNAPSHOT_DIR",
    "AI_HARNESS_TEST_DEV_ACTION", "AI_HARNESS_TEST_DEV_ANSWER", "AI_HARNESS_TEST_SEEN_FILE", "AI_HARNESS_TEST_VALIDATOR_EXIT")
$script:skipped = New-Object 'System.Collections.Generic.List[string]'

# A case runs only when -Only is empty or its name contains -Only.
function Test-Dev {
    param([string]$Name, [scriptblock]$Body)
    if ($Only -ne "" -and -not $Name.Contains($Only)) { return }
    Test-Case $Name $Body
}

try {
    Initialize-EngineSuite
    foreach ($name in @("harness.ps1", "validate-spec.ps1", "propose-change.ps1", "scan-repository.ps1", "build-context.ps1")) {
        Copy-Item -LiteralPath (Join-Path $scriptsDirectory $name) -Destination (Join-Path $harnessRoot "scripts\$name")
    }
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "lib\run-manifest.schema.json") -Destination (Join-Path $harnessRoot "scripts\lib\run-manifest.schema.json")
    $routes = Get-ForbiddenRoutes
    if ($routes.Found.Count -gt 0) { Stop-Suite "guard 4 after the copies: found: $($routes.Found -join ', ')" }
    if (@($routes.RestCalls | Where-Object { $_ -cne "agent-exec.ps1:Invoke-OllamaHttp" }).Count -gt 0) { Stop-Suite "guard 4: Invoke-RestMethod is called from: $($routes.RestCalls -join ', ')" }
    Write-Host "[PASS] guard 4 after the copies: no other HTTP route; Invoke-RestMethod only in the transport" -ForegroundColor Green
    $script:passed++

    $binDirectory = Join-Path $tempRoot "bin"
    [void][System.IO.Directory]::CreateDirectory($binDirectory)
    $env:Path = $binDirectory

    . (Join-Path $harnessRoot "scripts\lib\cli.ps1")

    $baseConfig = New-V2Config
    [System.IO.File]::WriteAllText($harnessConfig, $baseConfig, $utf8NoBom)
    $env:AI_HARNESS_TEST_HARNESS_ROOT = $harnessRoot
    $runsDirectory = Join-Path $harnessRoot "runs"
    $recordFile = Join-Path $tempRoot "record.txt"
    $seenFile = Join-Path $tempRoot "seen.txt"
    $telemetryPlanFile = Join-Path $tempRoot "telemetry-plan.json"
    $task = "Implement the slug helper of the approved specification."
    $validSpecText = Read-Utf8 (Join-Path $fixturesDirectory "minimal-valid-spec.md")
    $reviewPass = "# Specification Review`r`n`r`n## Status`r`n`r`nPASS`r`n"
    $reviewFail = "# Specification Review`r`n`r`n## Status`r`n`r`nFAIL`r`n"
    $appText = "export function add(a, b) {`n  return a + b;`n}`n"

    # -----------------------------------------------------------------------
    # Mock stages (written here, under TEMP)
    # -----------------------------------------------------------------------

    $mockValidator = Join-Path $tempRoot "mock-validator.ps1"
    [System.IO.File]::WriteAllText($mockValidator, @'
param([string]$SpecFile, [string]$Mode)
[System.IO.File]::AppendAllText($env:AI_HARNESS_TEST_RECORD_FILE, "validator|SpecFile=$SpecFile|Mode=$Mode`r`n", (New-Object System.Text.UTF8Encoding($false)))
$code = 0
if (-not [string]::IsNullOrEmpty($env:AI_HARNESS_TEST_VALIDATOR_EXIT)) { $code = [int]$env:AI_HARNESS_TEST_VALIDATOR_EXIT }
exit $code
'@, $utf8NoBom)

    $mockDeveloper = Join-Path $tempRoot "mock-developer.ps1"
    $extrasPath = Join-Path $mocksDirectory "cli-stage-extras.ps1"
    [System.IO.File]::WriteAllText($mockDeveloper, (@'
param([string]$SpecFile, [string]$OutputFile, [string]$Task, [string]$TaskFile, [string]$ContextFile, [string]$Model, [string]$Profile)
$utf8 = New-Object System.Text.UTF8Encoding($false)
. '@@EXTRAS@@'
Invoke-CliStageExtras -Stage developer
[System.IO.File]::AppendAllText($env:AI_HARNESS_TEST_RECORD_FILE, "developer|SpecFile=$SpecFile|OutputFile=$OutputFile|ContextFile=$ContextFile|Model=$Model|Profile=$Profile`r`n", $utf8)
$seen = [System.IO.File]::ReadAllText($SpecFile, $utf8) + "`n---TASK---`n" + $Task
if (-not [string]::IsNullOrEmpty($ContextFile)) { $seen = $seen + "`n---CONTEXT---`n" + [System.IO.File]::ReadAllText($ContextFile, $utf8) }
[System.IO.File]::AppendAllText($env:AI_HARNESS_TEST_SEEN_FILE, $seen, $utf8)
switch ($env:AI_HARNESS_TEST_DEV_ACTION) {
    "fail" { exit 1 }
    "throw" { throw "mock developer stage threw" }
    "empty" { exit 0 }
    default {
        [System.IO.File]::WriteAllBytes($OutputFile, [System.IO.File]::ReadAllBytes($env:AI_HARNESS_TEST_DEV_ANSWER))
        exit 0
    }
}
'@).Replace("@@EXTRAS@@", $extrasPath), $utf8NoBom)

    $mockStages = @{ validator = $mockValidator; developer = $mockDeveloper }

    # -----------------------------------------------------------------------
    # Helpers
    # -----------------------------------------------------------------------

    function Get-Sha {
        param([string]$Path)
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    function Get-BytesSha {
        param([byte[]]$Bytes)
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return ([System.BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace("-", "").ToLowerInvariant()) }
        finally { $sha.Dispose() }
    }

    # relative path (lower case) -> SHA-256 of every file below a folder; -Exclude: first
    # segments left out (runs, logs for the harness).
    function Get-Listing {
        param([string]$Directory, [string[]]$Exclude = @())
        $result = [ordered]@{}
        if (-not (Test-Path -LiteralPath $Directory)) { return "" }
        foreach ($file in @(Get-ChildItem -LiteralPath $Directory -Recurse -Force -File | Sort-Object FullName)) {
            $relative = $file.FullName.Substring($Directory.Length).TrimStart('\').ToLowerInvariant()
            if ($Exclude -contains $relative.Split('\')[0]) { continue }
            $result[$relative] = Get-Sha $file.FullName
        }
        return (@($result.Keys | ForEach-Object { "$_=$($result[$_])" }) -join ";")
    }

    function Get-RunCount {
        if (-not (Test-Path -LiteralPath $runsDirectory)) { return 0 }
        return @(Get-ChildItem -LiteralPath $runsDirectory -Directory -Force).Count
    }

    $script:targetIndex = 0
    # A target with the spec family 'demo' (revision 0 and its review), src\app.js, a
    # README and a .git folder with an index.
    function New-DevTarget {
        param([string]$Review = "pass", [switch]$Revision1)
        $script:targetIndex++
        $path = Join-Path $tempRoot ("targets\t" + $script:targetIndex)
        foreach ($directory in @(".ai-harness\specs", "src", ".git")) { [void][System.IO.Directory]::CreateDirectory((Join-Path $path $directory)) }
        [System.IO.File]::WriteAllText((Join-Path $path ".ai-harness\specs\demo.md"), $validSpecText, $utf8NoBom)
        if ($Review -ceq "pass") { [System.IO.File]::WriteAllText((Join-Path $path ".ai-harness\specs\demo.review.md"), $reviewPass, $utf8NoBom) }
        if ($Review -ceq "fail") { [System.IO.File]::WriteAllText((Join-Path $path ".ai-harness\specs\demo.review.md"), $reviewFail, $utf8NoBom) }
        if ($Revision1) { [System.IO.File]::WriteAllText((Join-Path $path ".ai-harness\specs\demo.revised-v1.md"), ($validSpecText + "`r`nRevision 1.`r`n"), $utf8NoBom) }
        [System.IO.File]::WriteAllText((Join-Path $path "src\app.js"), $appText, $utf8NoBom)
        [System.IO.File]::WriteAllText((Join-Path $path "README.md"), "# Target`n", $utf8NoBom)
        [System.IO.File]::WriteAllBytes((Join-Path $path ".git\index"), [byte[]](68, 73, 82, 67, 0, 0, 0, 2, 1, 2, 3))
        [System.IO.File]::WriteAllText((Join-Path $path ".git\HEAD"), "ref: refs/heads/main`n", $utf8NoBom)
        return $path
    }

    function Get-RecordPath { param([string]$Target) return (Join-Path $Target ".ai-harness\approvals\demo.approval.json") }

    function Read-RecordLines {
        if (-not (Test-Path -LiteralPath $recordFile -PathType Leaf)) { return @() }
        return @([System.IO.File]::ReadAllLines($recordFile) | Where-Object { $_ -ne "" })
    }

    function Reset-StageEnvironment {
        param($Telemetry = $null)
        foreach ($file in @($recordFile, $seenFile)) { if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force } }
        $env:AI_HARNESS_TEST_RECORD_FILE = $recordFile
        $env:AI_HARNESS_TEST_SEEN_FILE = $seenFile
        if ($null -ne $Telemetry) {
            [System.IO.File]::WriteAllText($telemetryPlanFile, (ConvertTo-Json -InputObject $Telemetry -Depth 6), $utf8NoBom)
            $env:AI_HARNESS_TEST_TELEMETRY_FILE = $telemetryPlanFile
        }
        else { Remove-Item Env:\AI_HARNESS_TEST_TELEMETRY_FILE -ErrorAction SilentlyContinue }
    }

    # One command in process. Returns { ExitCode, Lines (success stream), Host (Write-Host
    # lines), Record, Manifest, ManifestText, RunId, RunDir }.
    function Invoke-InProcess {
        param([string]$Command, $Options)
        $result = @{}
        $all = @(Invoke-HarnessCli -Command $Command -Options $Options -StageScripts $mockStages -Result $result 6>&1)
        $lines = @($all | Where-Object { $_ -is [string] } | ForEach-Object { [string]$_ })
        $hostLines = @($all | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
        $run = [pscustomobject]@{ ExitCode = $result.exitCode; Lines = $lines; Host = $hostLines; Record = @(Read-RecordLines); Manifest = $null; ManifestText = $null; RunId = $null; RunDir = $null }
        if ($lines.Count -gt 0 -and $lines[0].StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal)) {
            $run.RunId = $lines[0].Substring(8)
            $run.RunDir = Join-Path $runsDirectory $run.RunId
        }
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal)) {
            $path = $lines[$lines.Count - 1].Substring(10)
            if ([System.IO.File]::Exists($path)) {
                $run.ManifestText = [System.IO.File]::ReadAllText($path)
                $run.Manifest = $run.ManifestText | ConvertFrom-Json
            }
        }
        return $run
    }

    function Invoke-Approve {
        param([string]$Target, [int]$Revision = 0, [hashtable]$Extra = @{}, [int]$ValidatorExit = 0)
        Reset-StageEnvironment
        $env:AI_HARNESS_TEST_VALIDATOR_EXIT = [string]$ValidatorExit
        $options = [ordered]@{ TargetPath = $Target; Name = "demo"; Revision = [string]$Revision; ApprovedBy = "Owner Test" }
        foreach ($key in $Extra.Keys) { $options[$key] = $Extra[$key] }
        return (Invoke-InProcess -Command "approve" -Options $options)
    }

    # develop in process with the mock developer stage; asserts the AC-502 tripwire.
    function Invoke-Develop {
        param([string]$Target, [string]$Fixture = "valid-create.md", [string]$AnswerFile = "", [string]$Action = "answer", $Telemetry = $null, [hashtable]$Extra = @{})
        Reset-StageEnvironment -Telemetry $Telemetry
        $env:AI_HARNESS_TEST_DEV_ACTION = $Action
        if ($AnswerFile -eq "") { $AnswerFile = Join-Path $proposalFixtures $Fixture }
        $env:AI_HARNESS_TEST_DEV_ANSWER = $AnswerFile
        $options = [ordered]@{ TargetPath = $Target; Name = "demo"; Task = $task }
        foreach ($key in $Extra.Keys) {
            if ($null -eq $Extra[$key]) { $options.Remove($key) } else { $options[$key] = $Extra[$key] }
        }
        $targetBefore = Get-Listing $Target
        $harnessBefore = Get-Listing $harnessRoot -Exclude @("runs", "logs")
        $run = Invoke-InProcess -Command "develop" -Options $options
        Assert-Equal "AC-502 tripwire: every file of the target (with .ai-harness and .git\index)" $targetBefore (Get-Listing $Target)
        Assert-Equal "AC-502: nothing of the harness changed outside runs\ and logs\" $harnessBefore (Get-Listing $harnessRoot -Exclude @("runs", "logs"))
        return $run
    }

    function Get-DeveloperCalls { param($Run) return @($Run.Record | Where-Object { $_.StartsWith("developer|", [System.StringComparison]::Ordinal) }) }

    function Get-Stage {
        param($Manifest, [string]$Id)
        $found = @($Manifest.stages | Where-Object { $_.id -ceq $Id })
        if ($found.Count -ne 1) { throw "stage $Id found $($found.Count) times" }
        return $found[0]
    }

    function Get-StageSummary { param($Manifest) return (@($Manifest.stages | ForEach-Object { "$($_.id)/$($_.status)" }) -join " ") }

    # RUN_ID first, MANIFEST last, ERROR <category> just before it for a nonzero exit, a
    # schema-valid manifest with the exit code, verification[] empty, no verified-by-command.
    function Assert-Protocol {
        param($Run, [int]$ExitCode, [string]$Category = "")
        $lines = @($Run.Lines)
        Assert-Equal "exit code" $ExitCode $Run.ExitCode
        Assert-True "first line is RUN_ID: ($($lines[0]))" ($lines[0].StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal))
        $last = $lines[$lines.Count - 1]
        Assert-True "last line is MANIFEST: ($last)" ($last.StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal))
        $errorLines = @($lines | Where-Object { $_.StartsWith("ERROR: ", [System.StringComparison]::Ordinal) })
        if ($ExitCode -eq 0) { Assert-Equal "ERROR lines" 0 $errorLines.Count }
        else {
            Assert-Equal "ERROR lines" 1 $errorLines.Count
            Assert-True "ERROR: $($Category): just before MANIFEST ($($lines[$lines.Count - 2]))" ($lines[$lines.Count - 2].StartsWith("ERROR: $($Category): ", [System.StringComparison]::Ordinal))
        }
        Assert-True "a manifest" ($null -ne $Run.Manifest)
        $check = Test-HarnessManifest -Manifest $Run.ManifestText
        Assert-True "manifest valid: $(@($check.errors) -join '; ')" $check.valid
        Assert-Equal "manifest exitCode" $ExitCode $Run.Manifest.exitCode
        if ($ExitCode -ne 0) { Assert-Equal "manifest error category" $Category $Run.Manifest.error.category }
        Assert-Equal "verification[] empty (AC-508)" 0 @($Run.Manifest.verification).Count
        Assert-True "no verified-by-command (AC-508)" (-not $Run.ManifestText.Contains("verified-by-command"))
    }

    function Get-ErrorLine { param($Run) return @($Run.Lines | Where-Object { $_.StartsWith("ERROR: ", [System.StringComparison]::Ordinal) })[0] }

    # An approved target: approve exit 0 first.
    function New-ApprovedTarget {
        param([string]$Review = "pass", [switch]$Revision1, [int]$Revision = 0)
        $target = New-DevTarget -Review $Review -Revision1:$Revision1
        $approve = Invoke-Approve -Target $target -Revision $Revision
        if ($approve.ExitCode -ne 0) { throw "setup: approve exited $($approve.ExitCode): $($approve.Lines -join ' | ')" }
        return $target
    }

    function Assert-ApprovalStop {
        param($Run, [string]$Prefix)
        Assert-Protocol $Run 3 "needs_human_input"
        Assert-Equal "status" "needs_input" $Run.Manifest.status
        Assert-Equal "developer calls" 0 @(Get-DeveloperCalls $Run).Count
        Assert-Equal "stages" "approval-check/failed develop-generate/skipped proposal-parse/skipped" (Get-StageSummary $Run.Manifest)
        Assert-True "the message starts with '$Prefix' ($($Run.Manifest.error.message))" ([string]$Run.Manifest.error.message).StartsWith($Prefix, [System.StringComparison]::Ordinal)
        Assert-True "no inputs\spec.md" (-not (Test-Path -LiteralPath (Join-Path $Run.RunDir "inputs\spec.md")))
        Assert-True "no proposal folder" (-not (Test-Path -LiteralPath (Join-Path $Run.RunDir "proposal")))
        Assert-Equal "rest violations" 0 $script:restViolations
    }

    # Replaces one field of the approval record's JSON text (rewritten with ConvertTo-Json).
    function Set-RecordField {
        param([string]$Target, [string]$Field, $Value)
        $path = Get-RecordPath $Target
        $record = [System.IO.File]::ReadAllText($path, $utf8NoBom) | ConvertFrom-Json
        $record.$Field = $Value
        [System.IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $record -Depth 5), $utf8NoBom)
    }

    # -----------------------------------------------------------------------
    # AC-509: CLI surface
    # -----------------------------------------------------------------------

    Test-Dev "AC-509 stages -Json: develop supported (agent developer, reason null), approve supported; the four others unsupported" {
        $result = @{}
        $lines = @(Invoke-HarnessCli -Command "stages" -Options @{ Json = $true } -Result $result)
        Assert-Equal "exit" 0 $result.exitCode
        $document = $lines[0] | ConvertFrom-Json
        $develop = @($document.stages | Where-Object { $_.name -ceq "develop" })[0]
        Assert-Equal "develop supported" "True" $develop.supported
        Assert-Equal "develop agent" "developer" $develop.agent
        Assert-True "develop reason null" ($null -eq $develop.reason)
        $approve = @($document.stages | Where-Object { $_.name -ceq "approve" })[0]
        Assert-Equal "approve supported" "True" $approve.supported
        foreach ($name in @("architecture", "plan", "qa", "code-review")) {
            Assert-Equal "$name supported" "False" (@($document.stages | Where-Object { $_.name -ceq $name })[0].supported)
        }
        Assert-Equal "entries" 14 @($document.stages).Count
    }

    Test-Dev "AC-509 architecture, plan, qa, code-review still exit 4 (in process, no stage called)" {
        Reset-StageEnvironment
        foreach ($command in @("architecture", "plan", "qa", "code-review")) {
            $result = @{}
            $lines = @(Invoke-HarnessCli -Command $command -Options @{} -StageScripts $mockStages -Result $result 6>$null)
            Assert-Equal "$command exit" 4 $result.exitCode
            Assert-Equal "$command error line" "ERROR: unsupported_stage: No local agent implements '$command'; perform it in Claude Code or manually." $lines[1]
        }
        Assert-Equal "stage calls" 0 @(Read-RecordLines).Count
    }

    $parserTarget = New-DevTarget
    $parserRows = [ordered]@{
        "develop with -Revision"                    = @{ Command = "develop"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; Task = "t"; Revision = "0" } }
        "develop with -Mode"                        = @{ Command = "develop"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; Task = "t"; Mode = "baseline" } }
        "develop without -Task or -TaskFile"        = @{ Command = "develop"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo" } }
        "develop without -Name"                     = @{ Command = "develop"; Options = [ordered]@{ TargetPath = $parserTarget; Task = "t" } }
        "develop with -Overwrite"                   = @{ Command = "develop"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; Task = "t"; Overwrite = $true } }
        "approve with a '/' in -ApprovedBy"         = @{ Command = "approve"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; Revision = "0"; ApprovedBy = "a/b" } }
        "approve with a 65-character -ApprovedBy"   = @{ Command = "approve"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; Revision = "0"; ApprovedBy = ("a" * 65) } }
        "approve with a non-ASCII -ApprovedBy"      = @{ Command = "approve"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; Revision = "0"; ApprovedBy = ("Jos" + [char]0xE9) } }
        "approve without -ApprovedBy"               = @{ Command = "approve"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; Revision = "0" } }
        "approve without -Revision"                 = @{ Command = "approve"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; ApprovedBy = "x" } }
        "approve of a missing revision file"        = @{ Command = "approve"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; Revision = "2"; ApprovedBy = "x" } }
        "approve -Revision 1000"                    = @{ Command = "approve"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; Revision = "1000"; ApprovedBy = "x" } }
        "approve with -Task"                        = @{ Command = "approve"; Options = [ordered]@{ TargetPath = $parserTarget; Name = "demo"; Revision = "0"; ApprovedBy = "x"; Task = "t" } }
    }
    foreach ($label in $parserRows.Keys) {
        $row = $parserRows[$label]
        Test-Dev "AC-509 $label is invalid_arguments: one ERROR line, exit 2, no run, no stage called" {
            $before = Get-RunCount
            Reset-StageEnvironment
            $run = Invoke-InProcess -Command $row.Command -Options $row.Options
            Assert-Equal "exit" 2 $run.ExitCode
            Assert-Equal "lines" 1 $run.Lines.Count
            Assert-True "ERROR: invalid_arguments: ($($run.Lines[0]))" ($run.Lines[0].StartsWith("ERROR: invalid_arguments: ", [System.StringComparison]::Ordinal))
            Assert-Equal "runs" $before (Get-RunCount)
            Assert-Equal "stage calls" 0 $run.Record.Count
        }
    }

    Test-Dev "AC-509 the FR-503 and FR-505 option sets are accepted by the parser" {
        $develop = ConvertFrom-HarnessCliArguments -Arguments @("develop", "-TargetPath", $parserTarget, "-Name", "demo", "-TaskFile", "x", "-Include", "a.js", "-Profile", "p", "-RunId", "r1")
        Assert-Equal "develop parsed" "True" $develop.ok
        $model = ConvertFrom-HarnessCliArguments -Arguments @("develop", "-TargetPath", $parserTarget, "-Name", "demo", "-Task", "x", "-Model", "m")
        Assert-Equal "develop -Model parsed" "True" $model.ok
        $approve = Test-HarnessCliInvocation -Command "approve" -Options ([ordered]@{ TargetPath = $parserTarget; Name = "demo"; Revision = "0"; ApprovedBy = "Owner A._-1"; Mode = "baseline"; RunId = "r2"; Overwrite = $true }) -HarnessRoot $harnessRoot
        Assert-Equal "approve valid" "True" $approve.ok
        Assert-Equal "approve mode" "baseline" $approve.options["Mode"]
        $default = Test-HarnessCliInvocation -Command "approve" -Options ([ordered]@{ TargetPath = $parserTarget; Name = "demo"; Revision = "0"; ApprovedBy = "x" }) -HarnessRoot $harnessRoot
        Assert-Equal "approve default mode (F-13)" "requirements" $default.options["Mode"]
    }

    # -----------------------------------------------------------------------
    # AC-504: approve
    # -----------------------------------------------------------------------

    Test-Dev "AC-504 approve on a valid revision writes the record with every FR-505 field; only that file changes in the target" {
        $target = New-DevTarget
        Assert-True "no approvals folder yet (approve creates it, F-14)" (-not (Test-Path -LiteralPath (Join-Path $target ".ai-harness\approvals")))
        $before = Get-Listing $target
        $run = Invoke-Approve -Target $target -Revision 0 -Extra @{ RunId = "approve-ok-1" }
        Assert-Protocol $run 0
        Assert-Equal "stages" "spec-validate/succeeded approval-write/succeeded" (Get-StageSummary $run.Manifest)
        $validatorCalls = @($run.Record | Where-Object { $_.StartsWith("validator|", [System.StringComparison]::Ordinal) })
        Assert-Equal "validator calls" 1 $validatorCalls.Count
        Assert-True "validator got -Mode requirements" ($validatorCalls[0].EndsWith("|Mode=requirements"))
        $recordPath = Get-RecordPath $target
        $bytes = [System.IO.File]::ReadAllBytes($recordPath)
        Assert-True "no BOM" (-not ($bytes[0] -eq 0xEF))
        $record = [System.IO.File]::ReadAllText($recordPath, $utf8NoBom) | ConvertFrom-Json
        Assert-Equal "fields" "schemaVersion,name,revision,specFile,specSha256,mode,approvedBy,approvedAtUtc,runId,localReviewVerdict" (@($record.PSObject.Properties | ForEach-Object { $_.Name }) -join ",")
        Assert-Equal "schemaVersion" 1 $record.schemaVersion
        Assert-Equal "name" "demo" $record.name
        Assert-Equal "revision" 0 $record.revision
        Assert-Equal "specFile" "specs/demo.md" $record.specFile
        Assert-Equal "specSha256" (Get-Sha (Join-Path $target ".ai-harness\specs\demo.md")) $record.specSha256
        Assert-Equal "mode" "requirements" $record.mode
        Assert-Equal "approvedBy" "Owner Test" $record.approvedBy
        Assert-True "approvedAtUtc ($($record.approvedAtUtc))" ([string]$record.approvedAtUtc -cmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z\z')
        Assert-Equal "runId" "approve-ok-1" $record.runId
        Assert-Equal "localReviewVerdict" "PASS" $record.localReviewVerdict
        # The manifest: the approval artifact and request.approval.
        $artifacts = @($run.Manifest.artifacts)
        Assert-Equal "artifacts" 1 $artifacts.Count
        Assert-Equal "role" "approval" $artifacts[0].role
        Assert-Equal "root" "target" $artifacts[0].root
        Assert-Equal "trust" "deterministic-check" $artifacts[0].trust
        Assert-Equal "path" ".ai-harness\approvals\demo.approval.json" $artifacts[0].path
        Assert-Equal "artifact sha" (Get-Sha $recordPath) $artifacts[0].sha256
        $approval = $run.Manifest.request.approval
        Assert-Equal "request.approval.file" ".ai-harness\approvals\demo.approval.json" $approval.file
        Assert-Equal "request.approval.sha256" (Get-Sha $recordPath) $approval.sha256
        Assert-Equal "request.approval.specFile" "specs/demo.md" $approval.specFile
        Assert-Equal "request.approval.specRevision" 0 $approval.specRevision
        Assert-Equal "request.approval.specSha256" $record.specSha256 $approval.specSha256
        Assert-Equal "request.approval.mode" "requirements" $approval.mode
        Assert-Equal "workflow" "approve" $run.Manifest.workflow
        $after = Get-Listing $target
        $expected = @(@($before.Split(';')) + ".ai-harness\approvals\demo.approval.json=$(Get-Sha $recordPath)")
        [System.Array]::Sort($expected, [System.StringComparer]::OrdinalIgnoreCase)
        $actual = @($after.Split(';'))
        [System.Array]::Sort($actual, [System.StringComparer]::OrdinalIgnoreCase)
        Assert-Equal "target listing after approve" ($expected -join ";") ($actual -join ";")
    }

    Test-Dev "AC-504 approve: a validator exit 1 is validation_failed exit 1 and a validator exit 3 is needs_human_input exit 3; nothing is written, an existing record is kept with -Overwrite" {
        $target = New-DevTarget
        $before = Get-Listing $target
        $run = Invoke-Approve -Target $target -ValidatorExit 1
        Assert-Protocol $run 1 "validation_failed"
        Assert-Equal "stages" "spec-validate/failed approval-write/skipped" (Get-StageSummary $run.Manifest)
        Assert-Equal "target unchanged (exit 1)" $before (Get-Listing $target)
        $run = Invoke-Approve -Target $target -ValidatorExit 3
        Assert-Protocol $run 3 "needs_human_input"
        Assert-Equal "status" "needs_input" $run.Manifest.status
        Assert-Equal "target unchanged (exit 3)" $before (Get-Listing $target)
        $run = Invoke-Approve -Target $target -ValidatorExit 7
        Assert-Protocol $run 2 "stage_failed"
        $ok = Invoke-Approve -Target $target
        Assert-Equal "approve" 0 $ok.ExitCode
        $withRecord = Get-Listing $target
        $run = Invoke-Approve -Target $target -ValidatorExit 1 -Extra @{ Overwrite = $true }
        Assert-Protocol $run 1 "validation_failed"
        Assert-Equal "the record is kept when the validation fails with -Overwrite" $withRecord (Get-Listing $target)
    }

    Test-Dev "AC-504 approve: an existing record is artifact_exists without -Overwrite; -Overwrite moves it to runs\<id>\replaced\ and writes a new one" {
        $target = New-DevTarget
        $first = Invoke-Approve -Target $target
        Assert-Equal "first approve" 0 $first.ExitCode
        $recordPath = Get-RecordPath $target
        $firstSha = Get-Sha $recordPath
        $run = Invoke-Approve -Target $target
        Assert-Protocol $run 2 "artifact_exists"
        Assert-Equal "no validator call" 0 @($run.Record | Where-Object { $_.StartsWith("validator|") }).Count
        Assert-Equal "record unchanged" $firstSha (Get-Sha $recordPath)
        $run = Invoke-Approve -Target $target -Extra @{ Overwrite = $true }
        Assert-Protocol $run 0
        $moved = Join-Path $run.RunDir "replaced\demo.approval.json"
        Assert-Equal "moved bytes" $firstSha (Get-Sha $moved)
        $replaced = @($run.Manifest.artifacts | Where-Object { $_.role -ceq "replaced" })
        Assert-Equal "replaced listed" "replaced\demo.approval.json" $replaced[0].path
        Assert-Equal "new record runId" $run.RunId (([System.IO.File]::ReadAllText($recordPath, $utf8NoBom) | ConvertFrom-Json).runId)
    }

    Test-Dev "AC-504 approve: a local FAIL review gives approved_with_local_fail; revision 1 records specs/demo.revised-v1.md; no review gives null" {
        $target = New-DevTarget -Review "fail"
        $run = Invoke-Approve -Target $target
        Assert-Protocol $run 0
        Assert-True "warning approved_with_local_fail" (@($run.Manifest.warnings) -ccontains "approved_with_local_fail")
        Assert-Equal "verdict FAIL" "FAIL" (([System.IO.File]::ReadAllText((Get-RecordPath $target), $utf8NoBom) | ConvertFrom-Json).localReviewVerdict)
        $target = New-DevTarget -Review "none" -Revision1
        $run = Invoke-Approve -Target $target -Revision 1 -Extra @{ Mode = "baseline" }
        Assert-Protocol $run 0
        $record = [System.IO.File]::ReadAllText((Get-RecordPath $target), $utf8NoBom) | ConvertFrom-Json
        Assert-Equal "specFile" "specs/demo.revised-v1.md" $record.specFile
        Assert-Equal "revision" 1 $record.revision
        Assert-Equal "mode" "baseline" $record.mode
        Assert-True "no review: null" ($null -eq $record.localReviewVerdict)
        Assert-True "no warning" (-not (@($run.Manifest.warnings) -ccontains "approved_with_local_fail"))
    }

    Test-Dev "AC-504 approve: a junction at <target>\.ai-harness\approvals is invalid_arguments before any run (SKIP without junctions)" {
        $target = New-DevTarget
        $outside = Join-Path $tempRoot ("outside-approvals-" + $script:targetIndex)
        [void][System.IO.Directory]::CreateDirectory($outside)
        try { New-Item -ItemType Junction -Path (Join-Path $target ".ai-harness\approvals") -Value $outside -ErrorAction Stop | Out-Null }
        catch { $script:skipped.Add("approve with an approvals junction (junction not created)"); Write-Host "[SKIP] junction not created" -ForegroundColor Yellow; return }
        $before = Get-RunCount
        $run = Invoke-Approve -Target $target
        Assert-Equal "exit" 2 $run.ExitCode
        Assert-True "ERROR: invalid_arguments: ($($run.Lines[0]))" ($run.Lines[0].StartsWith("ERROR: invalid_arguments: ", [System.StringComparison]::Ordinal))
        Assert-Equal "no run" $before (Get-RunCount)
        Assert-Equal "nothing written outside" 0 @(Get-ChildItem -LiteralPath $outside -Force).Count
    }

    # -----------------------------------------------------------------------
    # AC-504: develop, the approval check (each exit 3, zero developer calls)
    # -----------------------------------------------------------------------

    Test-Dev "AC-504 develop without a record: needs_input exit 3, approval-check failed, nothing else ran" {
        $target = New-DevTarget
        $run = Invoke-Develop -Target $target
        Assert-ApprovalStop $run "Approval record missing:"
    }

    Test-Dev "AC-504 develop with a malformed record (not JSON): exit 3" {
        $target = New-ApprovedTarget
        [System.IO.File]::WriteAllText((Get-RecordPath $target), "{ not json", $utf8NoBom)
        Assert-ApprovalStop (Invoke-Develop -Target $target) "Approval record invalid:"
    }

    Test-Dev "AC-504 develop after the approved file's bytes changed: approval stale, exit 3" {
        $target = New-ApprovedTarget
        [System.IO.File]::AppendAllText((Join-Path $target ".ai-harness\specs\demo.md"), "`r`nEdited after approval.`r`n", $utf8NoBom)
        Assert-ApprovalStop (Invoke-Develop -Target $target) "Approval stale:"
    }

    Test-Dev "AC-504 develop with a record whose name is not -Name: exit 3" {
        $target = New-ApprovedTarget
        Set-RecordField $target "name" "other"
        Assert-ApprovalStop (Invoke-Develop -Target $target) "Approval record invalid:"
    }

    Test-Dev "AC-504 develop with a record over 16 KB: exit 3" {
        $target = New-ApprovedTarget
        Set-RecordField $target "approvedBy" "Owner Test"
        $path = Get-RecordPath $target
        $text = [System.IO.File]::ReadAllText($path, $utf8NoBom)
        [System.IO.File]::WriteAllText($path, ($text.TrimEnd().TrimEnd('}') + ', "pad": "' + ("x" * 17000) + '" }'), $utf8NoBom)
        Assert-ApprovalStop (Invoke-Develop -Target $target) "Approval record invalid:"
    }

    Test-Dev "AC-504 develop with specFile '../../outside.md' and a matching hash: exit 3; the canary is never read (absent from inputs and from what the stage saw)" {
        $target = New-ApprovedTarget
        $canaryText = "CANARY-OUTSIDE-" + [guid]::NewGuid().ToString("N")
        $outside = Join-Path (Split-Path -Parent (Split-Path -Parent $target)) "outside.md"
        [System.IO.File]::WriteAllText($outside, $canaryText, $utf8NoBom)
        # QA-04: '../../outside.md' resolved from <t>\.ai-harness reaches <t>\..\outside.md (FR-505); same text and hash, so a bug that reads either path is caught here
        $reached = Join-Path (Split-Path -Parent $target) "outside.md"
        [System.IO.File]::WriteAllText($reached, $canaryText, $utf8NoBom)
        Set-RecordField $target "specFile" "../../outside.md"
        Set-RecordField $target "specSha256" (Get-Sha $outside)
        $run = Invoke-Develop -Target $target
        Assert-ApprovalStop $run "Approval record invalid:"
        foreach ($file in @(Get-ChildItem -LiteralPath $run.RunDir -Recurse -Force -File)) {
            Assert-True "canary absent from $($file.Name)" (-not ([System.IO.File]::ReadAllText($file.FullName)).Contains($canaryText))
        }
        Assert-True "the stage saw nothing" (-not (Test-Path -LiteralPath $seenFile))
    }

    Test-Dev "AC-504 develop with an absolute specFile: exit 3" {
        $target = New-ApprovedTarget
        Set-RecordField $target "specFile" (Join-Path $target ".ai-harness\specs\demo.md")
        Assert-ApprovalStop (Invoke-Develop -Target $target) "Approval record invalid:"
    }

    Test-Dev "AC-504 develop with a record shipped with the target (no runs\<runId> in this harness): not bound, exit 3" {
        $target = New-ApprovedTarget
        Set-RecordField $target "runId" "shipped-with-target-1"
        Assert-ApprovalStop (Invoke-Develop -Target $target) "Approval not bound:"
    }

    Test-Dev "AC-504 develop with a record whose bytes differ from the approval artifact of its run (hand edit): not bound, exit 3" {
        $target = New-ApprovedTarget
        Set-RecordField $target "approvedBy" "Someone Else"
        Assert-ApprovalStop (Invoke-Develop -Target $target) "Approval not bound:"
    }

    Test-Dev "AC-504 develop with a record whose run is not a succeeded approve run: not bound, exit 3" {
        $target = New-ApprovedTarget
        $failed = Invoke-Approve -Target (New-DevTarget) -ValidatorExit 1
        Set-RecordField $target "runId" $failed.RunId
        Assert-ApprovalStop (Invoke-Develop -Target $target) "Approval not bound:"
    }

    Test-Dev "AC-504 develop with a record that is a symbolic link: exit 3 (SKIP when links cannot be made)" {
        $target = New-ApprovedTarget
        $path = Get-RecordPath $target
        $copy = Join-Path $tempRoot ("record-copy-" + $script:targetIndex + ".json")
        [System.IO.File]::Copy($path, $copy)
        [System.IO.File]::Delete($path)
        try { New-Item -ItemType SymbolicLink -Path $path -Value $copy -ErrorAction Stop | Out-Null }
        catch { [System.IO.File]::Copy($copy, $path); $script:skipped.Add("develop with a symbolic-link record (no privilege to create it)"); Write-Host "[SKIP] symbolic link not created" -ForegroundColor Yellow; return }
        Assert-ApprovalStop (Invoke-Develop -Target $target) "Approval record invalid:"
    }

    # -----------------------------------------------------------------------
    # AC-505: the develop run, outcome table (mock developer stage)
    # -----------------------------------------------------------------------

    Test-Dev "AC-505 develop, valid proposal: exit 0, the FR-503 stages, request.approval, proposal counts, the two artifacts, the FR-507 files" {
        $target = New-ApprovedTarget
        $run = Invoke-Develop -Target $target -Fixture "valid-create.md" -Extra @{ RunId = "develop-valid-1" }
        Assert-Protocol $run 0
        Assert-Equal "workflow" "develop" $run.Manifest.workflow
        Assert-Equal "status" "succeeded" $run.Manifest.status
        Assert-Equal "stages" "approval-check/succeeded develop-generate/succeeded proposal-parse/succeeded" (Get-StageSummary $run.Manifest)
        Assert-Equal "develop-generate agent" "developer" (Get-Stage $run.Manifest "develop-generate").agent
        $calls = @(Get-DeveloperCalls $run)
        Assert-Equal "developer calls" 1 $calls.Count
        $specCopy = Join-Path $run.RunDir "inputs\spec.md"
        Assert-True "the stage got inputs\spec.md ($($calls[0]))" ($calls[0].Contains("|SpecFile=$specCopy|"))
        Assert-True "the stage wrote proposal\raw.md" ($calls[0].Contains("|OutputFile=" + (Join-Path $run.RunDir "proposal\raw.md") + "|"))
        Assert-Equal "inputs\spec.md equals the approved file" (Get-Sha (Join-Path $target ".ai-harness\specs\demo.md")) (Get-Sha $specCopy)
        Assert-Equal "inputs\task.md" $task (Read-Utf8 (Join-Path $run.RunDir "inputs\task.md"))
        $approval = $run.Manifest.request.approval
        Assert-Equal "request.approval.specFile" "specs/demo.md" $approval.specFile
        Assert-Equal "request.approval.sha256" (Get-Sha (Get-RecordPath $target)) $approval.sha256
        Assert-Equal "request.revision" 0 $run.Manifest.request.revision
        Assert-Equal "request.mode" "requirements" $run.Manifest.request.mode
        $proposal = $run.Manifest.proposal
        Assert-Equal "proposal counts" "valid|proposal\proposal.json|2|0|0|0|0" ("$($proposal.status)|$($proposal.file)|$($proposal.files)|$($proposal.changes)|$($proposal.openQuestions)|$($proposal.parseErrors)|$($proposal.validationErrors)")
        $proposalJson = Join-Path $run.RunDir "proposal\proposal.json"
        Assert-Equal "proposal sha" (Get-Sha $proposalJson) $proposal.sha256
        $artifacts = @($run.Manifest.artifacts)
        Assert-Equal "artifact roles" "proposal-raw,proposal" (@($artifacts | ForEach-Object { $_.role }) -join ",")
        foreach ($artifact in $artifacts) {
            Assert-Equal "$($artifact.role) root" "run" $artifact.root
            Assert-Equal "$($artifact.role) trust" "untrusted-draft" $artifact.trust
            Assert-Equal "$($artifact.role) sha" (Get-Sha (Join-Path $run.RunDir $artifact.path)) $artifact.sha256
        }
        Assert-Equal "raw.md is the answer" (Get-Sha (Join-Path $proposalFixtures "valid-create.md")) (Get-Sha (Join-Path $run.RunDir "proposal\raw.md"))
        $document = [System.IO.File]::ReadAllText($proposalJson, $utf8NoBom) | ConvertFrom-Json
        Assert-Equal "document runId" "develop-valid-1" $document.runId
        Assert-Equal "document trust" "untrusted-draft" $document.trust
        Assert-Equal "document spec" "demo|0|specs/demo.md|$($approval.specSha256)" ("$($document.spec.name)|$($document.spec.revision)|$($document.spec.file)|$($document.spec.sha256)")
        Assert-Equal "document model" "developer|alpha|test-model-alpha" ("$($document.model.agent)|$($document.model.profile)|$($document.model.model)")
        foreach ($file in @($document.files)) {
            $contentFile = Join-Path $run.RunDir ("proposal\files\" + ([int]$file.index).ToString("00") + ".txt")
            Assert-Equal "files\NN.txt equals content ($($file.index))" (Get-BytesSha $utf8NoBom.GetBytes([string]$file.content)) (Get-Sha $contentFile)
        }
        foreach ($item in @($document.suggestedVerification)) {
            Assert-Equal "executed (AC-508)" "False" $item.executed
            Assert-Equal "trust (AC-508)" "untrusted-draft" $item.trust
        }
        Assert-True "console names the valid paths" ((@($run.Host) -ccontains "File 01: src/slug.js (create)") -and (@($run.Host) -ccontains "File 02: tests/slug.test.js (create)"))
        Assert-Equal "rest violations" 0 $script:restViolations
    }

    Test-Dev "AC-505 develop: parse errors are failed exit 1 invalid_output_format with the fixed ERROR wording; files[] keeps what was parsed" {
        $target = New-ApprovedTarget
        $run = Invoke-Develop -Target $target -Fixture "sections-missing.md"
        Assert-Protocol $run 1 "invalid_output_format"
        $document = [System.IO.File]::ReadAllText((Join-Path $run.RunDir "proposal\proposal.json"), $utf8NoBom) | ConvertFrom-Json
        $suffix = ""
        if ($null -ne $document.parseErrors[0].line) { $suffix = " at line $($document.parseErrors[0].line)" }
        Assert-Equal "ERROR line" ("ERROR: invalid_output_format: proposal invalid with 1 parse errors and 0 validation errors; first: missing_section" + $suffix) (Get-ErrorLine $run)
        Assert-Equal "status" "failed" $run.Manifest.status
        Assert-Equal "proposal-parse failed" "failed" (Get-Stage $run.Manifest "proposal-parse").status
        Assert-True "proposal-parse verdict null" ($null -eq (Get-Stage $run.Manifest "proposal-parse").verdict)
        Assert-Equal "proposal status" "invalid" $run.Manifest.proposal.status
        Assert-Equal "files kept" 1 @($document.files).Count
    }

    Test-Dev "AC-505 develop: validation errors are failed exit 1 validation_failed; NFR-503: the rejected path never reaches the console" {
        $target = New-ApprovedTarget
        $run = Invoke-Develop -Target $target -Fixture "nonascii-path.md"
        Assert-Protocol $run 1 "validation_failed"
        Assert-Equal "ERROR line" "ERROR: validation_failed: proposal invalid with 0 parse errors and 1 validation errors; first: path_invalid" (Get-ErrorLine $run)
        $console = @($run.Lines) + @($run.Host)
        Assert-True "no line holds the path" (@($console | Where-Object { $_.Contains("src/d") -or $_.Contains("ta.js") }).Count -eq 0)
        Assert-True "the file line hides the path" (@($run.Host) -ccontains "File 01: path not shown (it has a validation error)")
        Assert-True "the code is printed" (@($run.Host) -ccontains "Validation error: path_invalid")
        Assert-True "every console character is printable ASCII" (@($console | Where-Object { $_ -cmatch '[^\x20-\x7E]' }).Count -eq 0)
    }

    Test-Dev "AC-505 develop: open questions are needs_input exit 3 needs_human_input; the files are stored" {
        $target = New-ApprovedTarget
        $run = Invoke-Develop -Target $target -Fixture "open-questions.md"
        Assert-Protocol $run 3 "needs_human_input"
        Assert-Equal "status" "needs_input" $run.Manifest.status
        Assert-Equal "proposal-parse" "succeeded" (Get-Stage $run.Manifest "proposal-parse").status
        Assert-Equal "proposal" "needs_input|1" ("$($run.Manifest.proposal.status)|$($run.Manifest.proposal.openQuestions)")
        Assert-True "files\01.txt" (Test-Path -LiteralPath (Join-Path $run.RunDir "proposal\files\01.txt"))
    }

    Test-Dev "AC-505 develop: an answer cut at the window (telemetry output_truncated) is invalid_output_format, first: output_truncated" {
        $target = New-ApprovedTarget
        $run = Invoke-Develop -Target $target -Fixture "valid-create.md" -Telemetry @{ developer1 = @(@{ status = "success"; warnings = @("output_truncated") }) }
        Assert-Protocol $run 1 "invalid_output_format"
        Assert-Equal "ERROR line" "ERROR: invalid_output_format: proposal invalid with 1 parse errors and 0 validation errors; first: output_truncated" (Get-ErrorLine $run)
        Assert-True "the stage warning" (@((Get-Stage $run.Manifest "develop-generate").warnings) -ccontains "output_truncated")
    }

    Test-Dev "AC-505 develop -Include src/app.js: scan and context stages, context.files[], a valid replace with currentSha256" {
        $target = New-ApprovedTarget
        $run = Invoke-Develop -Target $target -Fixture "valid-replace.md" -Extra @{ Include = "src/app.js" }
        Assert-Protocol $run 0
        Assert-Equal "stages" "approval-check/succeeded scan/succeeded context/succeeded develop-generate/succeeded proposal-parse/succeeded" (Get-StageSummary $run.Manifest)
        Assert-Equal "context.files" "src/app.js|$(Get-Sha (Join-Path $target 'src\app.js'))" (@($run.Manifest.context.files | ForEach-Object { "$($_.path)|$($_.sha256)" }) -join ",")
        Assert-Equal "request.include" "src/app.js" (@($run.Manifest.request.include) -join ",")
        $calls = @(Get-DeveloperCalls $run)
        Assert-True "the stage got the context file" ($calls[0].Contains("|ContextFile=" + (Join-Path $run.RunDir "inputs\context.txt") + "|"))
        Assert-Equal "contextSha256 on the agent stage" $run.Manifest.context.sha256 (Get-Stage $run.Manifest "develop-generate").contextSha256
        $document = [System.IO.File]::ReadAllText((Join-Path $run.RunDir "proposal\proposal.json"), $utf8NoBom) | ConvertFrom-Json
        Assert-Equal "action" "replace" $document.files[0].action
        Assert-Equal "currentSha256" (Get-Sha (Join-Path $target "src\app.js")) $document.files[0].currentSha256
        Assert-Equal "contextSha256" $run.Manifest.context.sha256 $document.contextSha256
        $parts = @((Get-Stage $run.Manifest "develop-generate").budget.parts | ForEach-Object { $_.name }) -join ","
        Assert-Equal "budget.parts names" "template,project-instructions,agent-contract,agent-role,approved-specification,repository-context,task" $parts
        Assert-True "console" (@($run.Host) -ccontains "File 01: src/app.js (replace)")
    }

    # AC-807 (Phase 8 package E, FR-810): the dependency and build flags through develop and
    # proposal check. The answer files are written here under TEMP.
    function New-FlagAnswerFile {
        param([string]$Name, [string]$RelativePath, [string]$Body, [string]$Changes = "None")
        $text = "SUMMARY:`nChanges one file.`n`nFILE: $RelativePath`n``````text`n$Body`n```````n`nCHANGES TO EXISTING FILES:`n$Changes`n`nASSUMPTIONS:`nNone`n`nRISKS:`nNone`n`nOPEN QUESTIONS:`nNone`n`nSUGGESTED VERIFICATION (NOT EXECUTED):`n- Run the unit tests.`n"
        $path = Join-Path $tempRoot ("answer-" + $Name + ".md")
        [System.IO.File]::WriteAllText($path, $text, $utf8NoBom)
        return $path
    }

    function Get-DocumentWarnings { param($Run) return @(([System.IO.File]::ReadAllText((Join-Path $Run.RunDir "proposal\proposal.json"), $utf8NoBom) | ConvertFrom-Json).warnings) }

    Test-Dev "AC-807 develop: package.json, requirements.txt, pyproject.toml and vite.config.ts each give their warning in proposal.json, the manifest, the console and proposal check; the status is valid as without the flag; the control has none" {
        $cases = @(
            @{ Name = "package"; Path = "package.json"; Code = "dependency_file_changed"; Body = '{ "name": "demo", "version": "1.0.0" }' },
            @{ Name = "requirements"; Path = "requirements.txt"; Code = "dependency_file_changed"; Body = "pytest" },
            @{ Name = "pyproject"; Path = "pyproject.toml"; Code = "dependency_file_changed"; Body = "[project]`nname = `"demo`"" },
            @{ Name = "vite"; Path = "vite.config.ts"; Code = "build_config_changed"; Body = "export default {};" }
        )
        $other = @{ dependency_file_changed = "build_config_changed"; build_config_changed = "dependency_file_changed" }
        foreach ($case in $cases) {
            $target = New-ApprovedTarget
            $answer = New-FlagAnswerFile -Name $case.Name -RelativePath $case.Path -Body $case.Body
            $run = Invoke-Develop -Target $target -AnswerFile $answer
            Assert-Protocol $run 0
            Assert-Equal "$($case.Path) status" "valid" $run.Manifest.proposal.status
            $warnings = @(Get-DocumentWarnings $run | Where-Object { $_.code -ceq $case.Code })
            Assert-Equal "$($case.Path) proposal.json warning count" 1 $warnings.Count
            Assert-Equal "$($case.Path) proposal.json warning path" $case.Path $warnings[0].path
            Assert-Equal "$($case.Path) no other flag" 0 @(Get-DocumentWarnings $run | Where-Object { $_.code -ceq $other[$case.Code] }).Count
            Assert-True "$($case.Path) manifest warning" (@($run.Manifest.warnings) -ccontains $case.Code)
            Assert-True "$($case.Path) manifest warning of the stage" (@((Get-Stage $run.Manifest "proposal-parse").warnings) -ccontains $case.Code)
            Assert-True "$($case.Path) console" (@($run.Host) -ccontains ("Warning: " + $case.Code))
            $check = Invoke-InProcess -Command "proposal check" -Options ([ordered]@{ TargetPath = $target; RunId = $run.RunId })
            Assert-Equal "$($case.Path) check exit" 0 $check.ExitCode
            Assert-True "$($case.Path) check WARNING line ($(@($check.Lines) -join ' | '))" (@($check.Lines) -ccontains ("WARNING: " + $case.Code + " " + $case.Path))
        }
        $target = New-ApprovedTarget
        $run = Invoke-Develop -Target $target -Fixture "valid-create.md"
        Assert-Protocol $run 0
        Assert-Equal "control status" "valid" $run.Manifest.proposal.status
        Assert-Equal "control flags in proposal.json" 0 @(Get-DocumentWarnings $run | Where-Object { $_.code -ceq "dependency_file_changed" -or $_.code -ceq "build_config_changed" }).Count
        Assert-Equal "control flags in the manifest" 0 @($run.Manifest.warnings | Where-Object { $_ -ceq "dependency_file_changed" -or $_ -ceq "build_config_changed" }).Count
        $check = Invoke-InProcess -Command "proposal check" -Options ([ordered]@{ TargetPath = $target; RunId = $run.RunId })
        Assert-Equal "control check exit" 0 $check.ExitCode
        Assert-Equal "control check WARNING lines" 0 @($check.Lines | Where-Object { $_.StartsWith("WARNING: ", [System.StringComparison]::Ordinal) }).Count
        Assert-Equal "rest violations" 0 $script:restViolations
    }

    Test-Dev "AC-807 develop -Include package.json: a replace of an existing manifest is flagged too, and the status stays valid" {
        $target = New-ApprovedTarget
        [System.IO.File]::WriteAllText((Join-Path $target "package.json"), '{ "name": "demo" }' + "`n", $utf8NoBom)
        $answer = New-FlagAnswerFile -Name "replace" -RelativePath "package.json" -Body '{ "name": "demo", "version": "2.0.0" }' -Changes "- package.json: version added"
        $run = Invoke-Develop -Target $target -AnswerFile $answer -Extra @{ Include = "package.json" }
        Assert-Protocol $run 0
        Assert-Equal "status" "valid" $run.Manifest.proposal.status
        Assert-Equal "action" "replace" ([System.IO.File]::ReadAllText((Join-Path $run.RunDir "proposal\proposal.json"), $utf8NoBom) | ConvertFrom-Json).files[0].action
        Assert-Equal "flag count" 1 @(Get-DocumentWarnings $run | Where-Object { $_.code -ceq "dependency_file_changed" }).Count
        Assert-True "manifest warning" (@($run.Manifest.warnings) -ccontains "dependency_file_changed")
        $check = Invoke-InProcess -Command "proposal check" -Options ([ordered]@{ TargetPath = $target; RunId = $run.RunId })
        Assert-Equal "check exit" 0 $check.ExitCode
        Assert-True "check WARNING line" (@($check.Lines) -ccontains "WARNING: dependency_file_changed package.json")
    }

    Test-Dev "AC-807 develop: a change item on package.json (the file stays unlisted) is flagged in proposal.json, the manifest, the console and proposal check, once, and the status stays valid; a change item on an ordinary file is not" {
        $target = New-ApprovedTarget
        [System.IO.File]::WriteAllText((Join-Path $target "package.json"), '{ "name": "demo" }' + "`n", $utf8NoBom)
        $answer = New-FlagAnswerFile -Name "change-manifest" -RelativePath "src/generated.js" -Body "export const generated = 1;" -Changes "- package.json: add the dependency express"
        $run = Invoke-Develop -Target $target -AnswerFile $answer
        Assert-Protocol $run 0
        Assert-Equal "status" "valid" $run.Manifest.proposal.status
        $warnings = @(Get-DocumentWarnings $run | Where-Object { $_.code -ceq "dependency_file_changed" })
        Assert-Equal "proposal.json flag count" 1 $warnings.Count
        Assert-Equal "proposal.json flag path" "package.json" $warnings[0].path
        Assert-True "manifest warning" (@($run.Manifest.warnings) -ccontains "dependency_file_changed")
        Assert-True "stage warning" (@((Get-Stage $run.Manifest "proposal-parse").warnings) -ccontains "dependency_file_changed")
        Assert-True "console" (@($run.Host) -ccontains "Warning: dependency_file_changed")
        $check = Invoke-InProcess -Command "proposal check" -Options ([ordered]@{ TargetPath = $target; RunId = $run.RunId })
        Assert-Equal "check exit" 0 $check.ExitCode
        Assert-Equal "check WARNING lines" 1 @($check.Lines | Where-Object { $_ -ceq "WARNING: dependency_file_changed package.json" }).Count
        $target = New-ApprovedTarget
        $answer = New-FlagAnswerFile -Name "change-ordinary" -RelativePath "src/generated.js" -Body "export const generated = 1;" -Changes "- src/app.js: rename the parameters"
        $run = Invoke-Develop -Target $target -AnswerFile $answer
        Assert-Protocol $run 0
        Assert-Equal "control flags in proposal.json" 0 @(Get-DocumentWarnings $run | Where-Object { $_.code -ceq "dependency_file_changed" -or $_.code -ceq "build_config_changed" }).Count
        Assert-Equal "control flags in the manifest" 0 @($run.Manifest.warnings | Where-Object { $_ -ceq "dependency_file_changed" -or $_ -ceq "build_config_changed" }).Count
        $check = Invoke-InProcess -Command "proposal check" -Options ([ordered]@{ TargetPath = $target; RunId = $run.RunId })
        Assert-Equal "control check WARNING lines" 0 @($check.Lines | Where-Object { $_.StartsWith("WARNING: ", [System.StringComparison]::Ordinal) }).Count
    }

    # AC-805 (Phase 8 package C): the secret scan through develop -Include. Each fake value
    # is built at run time (tests\lib\secret-fixtures.ps1); no committed file holds one.
    Test-Dev "AC-805 develop -Include: a file with a fake value of each secret format exits 2 context_invalid secret_detected (path, line, format id), no developer call, no canary in the console, manifest, runs\<id>\ or logs\" {
        $target = New-ApprovedTarget
        $fixtures = @(Get-FakeSecretFormatIds | ForEach-Object { New-FakeSecretFixture -Id $_ })
        foreach ($fixture in $fixtures) { [System.IO.File]::WriteAllText((Join-Path $target ("src\secret-" + $fixture.Id + ".js")), $fixture.Text, $utf8NoBom) }
        foreach ($fixture in $fixtures) {
            $relative = "src/secret-" + $fixture.Id + ".js"
            $run = Invoke-Develop -Target $target -Extra @{ Include = $relative }
            Assert-Protocol $run 2 "context_invalid"
            $expected = "secret_detected: " + $relative + " line " + $fixture.LineNumber + " matches the secret format '" + $fixture.Id + "'"
            Assert-True "$($fixture.Id): ERROR line ($(Get-ErrorLine $run))" (Get-ErrorLine $run).StartsWith("ERROR: context_invalid: " + $expected, [System.StringComparison]::Ordinal)
            Assert-Equal "$($fixture.Id): developer calls" 0 @(Get-DeveloperCalls $run).Count
            Assert-Equal "$($fixture.Id): stages" "approval-check/succeeded scan/succeeded context/failed develop-generate/skipped proposal-parse/skipped" (Get-StageSummary $run.Manifest)
            Assert-True "$($fixture.Id): no context.txt" (-not (Test-Path -LiteralPath (Join-Path $run.RunDir "inputs\context.txt")))
            Assert-True "$($fixture.Id): no proposal folder" (-not (Test-Path -LiteralPath (Join-Path $run.RunDir "proposal")))
            $places = New-Object 'System.Collections.Generic.List[object]'
            $places.Add(@("console", ((@($run.Lines) + @($run.Host)) -join "`n")))
            $places.Add(@("manifest", $run.ManifestText))
            foreach ($directory in @($run.RunDir, (Join-Path $harnessRoot "logs"))) {
                if (-not [System.IO.Directory]::Exists($directory)) { continue }
                foreach ($file in @(Get-ChildItem -LiteralPath $directory -Recurse -Force -File)) { $places.Add(@($file.FullName, [System.IO.File]::ReadAllText($file.FullName))) }
            }
            foreach ($place in $places) {
                $i = 0
                foreach ($canary in @($fixture.Canaries)) { $i++; Assert-True "$($fixture.Id): canary $i found in $($place[0])" (-not ([string]$place[1]).Contains([string]$canary)) }
            }
        }
        Assert-Equal "rest violations" 0 $script:restViolations
    }

    Test-Dev "AC-805 develop -Include: a look-alike file (prefixes without the full format) passes: exit 0, one developer call that sees it" {
        $target = New-ApprovedTarget
        $lookAlikeText = New-FakeSecretLookAlikeText
        [System.IO.File]::WriteAllText((Join-Path $target "src\lookalike.js"), $lookAlikeText, $utf8NoBom)
        $run = Invoke-Develop -Target $target -Extra @{ Include = "src/lookalike.js" }
        Assert-Protocol $run 0
        Assert-Equal "developer calls" 1 @(Get-DeveloperCalls $run).Count
        Assert-True "the developer stage saw the look-alike text" ([System.IO.File]::ReadAllText($seenFile, $utf8NoBom).Contains($lookAlikeText.TrimEnd()))
    }

    Test-Dev "AC-505 develop: a model failure exits 2 with proposal-parse skipped (timeout, empty output from thinking_budget_exhausted, a throw, a missing answer)" {
        $target = New-ApprovedTarget
        $rows = @(
            @{ Label = "timeout"; Action = "fail"; Telemetry = @{ developer1 = @(@{ status = "error"; errorCategory = "timeout"; error = "the call timed out" }) }; Category = "timeout" },
            @{ Label = "thinking"; Action = "fail"; Telemetry = @{ developer1 = @(@{ status = "error"; errorCategory = "thinking_budget_exhausted" }) }; Category = "empty_output" },
            @{ Label = "throw"; Action = "throw"; Telemetry = $null; Category = "stage_failed" },
            @{ Label = "no answer"; Action = "empty"; Telemetry = $null; Category = "stage_failed" }
        )
        foreach ($row in $rows) {
            $run = Invoke-Develop -Target $target -Action $row.Action -Telemetry $row.Telemetry
            Assert-Protocol $run 2 $row.Category
            Assert-Equal "$($row.Label) stages" "approval-check/succeeded develop-generate/failed proposal-parse/skipped" (Get-StageSummary $run.Manifest)
            Assert-True "$($row.Label): no proposal.json" (-not (Test-Path -LiteralPath (Join-Path $run.RunDir "proposal\proposal.json")))
        }
    }

    Test-Dev "AC-505 develop: a newer revision than the approved one gives newer_revision_exists" {
        $target = New-ApprovedTarget -Revision1 -Revision 0
        $run = Invoke-Develop -Target $target
        Assert-Protocol $run 0
        Assert-True "warning" (@($run.Manifest.warnings) -ccontains "newer_revision_exists")
    }

    Test-Dev "AC-505 develop: a second develop of the same name while one holds the lock is artifact_in_use, nothing called" {
        $target = New-ApprovedTarget
        $mutexName = Get-HarnessArtifactMutexName -TargetPath $target -Name "demo"
        $ready = Join-Path $tempRoot "holder-ready.txt"
        $stop = Join-Path $tempRoot "holder-stop.txt"
        foreach ($file in @($ready, $stop)) { if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force } }
        $holder = Join-Path $tempRoot "holder.ps1"
        [System.IO.File]::WriteAllText($holder, @'
param([string]$Name, [string]$Ready, [string]$Stop)
$mutex = New-Object System.Threading.Mutex -ArgumentList $false, $Name
[void]$mutex.WaitOne()
[System.IO.File]::WriteAllText($Ready, "ready")
$waited = 0
while (-not [System.IO.File]::Exists($Stop) -and $waited -lt 600) { [System.Threading.Thread]::Sleep(100); $waited++ }
$mutex.ReleaseMutex()
'@, $utf8NoBom)
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $powerShellExe
        $info.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$holder`" -Name `"$mutexName`" -Ready `"$ready`" -Stop `"$stop`""
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $process = [System.Diagnostics.Process]::Start($info)
        try {
            $waited = 0
            while (-not (Test-Path -LiteralPath $ready) -and $waited -lt 300) { [System.Threading.Thread]::Sleep(100); $waited++ }
            Assert-True "the holder took the lock" (Test-Path -LiteralPath $ready)
            $run = Invoke-Develop -Target $target
            Assert-Protocol $run 2 "artifact_in_use"
            Assert-Equal "developer calls" 0 @(Get-DeveloperCalls $run).Count
        }
        finally {
            [System.IO.File]::WriteAllText($stop, "stop")
            [void]$process.WaitForExit(20000)
            $process.Dispose()
        }
    }

    # -----------------------------------------------------------------------
    # AC-503: the canary through develop, and the static scan of the develop code path
    # -----------------------------------------------------------------------

    Test-Dev "AC-503 the canary fixture through develop: text unchanged in proposal.json and files\01.txt, no canary file, nothing printed from it" {
        $target = New-ApprovedTarget
        $canary = Join-Path $tempRoot "develop-canary.txt"
        $answer = Join-Path $tempRoot "canary-answer.md"
        [System.IO.File]::WriteAllText($answer, (Read-Utf8 (Join-Path $proposalFixtures "canary.md")).Replace("@@CANARY@@", $canary), $utf8NoBom)
        $run = Invoke-Develop -Target $target -AnswerFile $answer
        Assert-True "no canary file" (-not (Test-Path -LiteralPath $canary))
        $document = [System.IO.File]::ReadAllText((Join-Path $run.RunDir "proposal\proposal.json"), $utf8NoBom) | ConvertFrom-Json
        Assert-Equal "summary unchanged" ('$(New-Item ' + $canary + ') `whoami` ; Remove-Item {0} $env:USERPROFILE') $document.summary
        Assert-Equal "files\01.txt equals content" (Get-BytesSha $utf8NoBom.GetBytes([string]$document.files[0].content)) (Get-Sha (Join-Path $run.RunDir "proposal\files\01.txt"))
        # The path src/$(New-Item x).js passes the FR-502 rules, so it may be printed (a
        # validated path, NFR-503); the summary, content and suggestions never are.
        Assert-True "the console holds no summary, content or suggestion text" (@(@($run.Lines) + @($run.Host) | Where-Object { $_.Contains($canary) -or $_.Contains("whoami") -or $_.Contains("USERPROFILE") }).Count -eq 0)
    }

    Test-Dev "AC-503 static scan of the develop and approve functions: no Invoke-Expression, iex, Add-Type, Start-Process, Start-Job, scriptblock creation, ExpandString, call operator, dot-source, -f or -replace" {
        $functions = @{
            "lib\cli.ps1"      = @("New-HarnessCliApprovalFailure", "Test-HarnessCliApproval", "Test-HarnessCliNewerRevision", "Get-HarnessCliLocalReviewVerdict", "Invoke-HarnessCliApproveRun",
                "Get-HarnessCliDevelopBudget", "Merge-HarnessCliStageBudget", "Test-HarnessCliProposalPathShown", "Write-HarnessCliProposalSummary",
                "Invoke-HarnessCliProposalParse", "Invoke-HarnessCliDevelopRun", "Invoke-HarnessCliPhase5Command")
            "lib\workflow.ps1" = @("Invoke-DevelopWorkflow", "Invoke-ApproveValidateWorkflow")
        }
        $forbiddenCommands = @("Invoke-Expression", "iex", "Add-Type", "Start-Process", "Start-Job", "Invoke-Command", "saps", "start")
        $found = New-Object 'System.Collections.Generic.List[string]'
        $total = 0
        foreach ($file in $functions.Keys) {
            $tokens = $null; $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scriptsDirectory $file), [ref]$tokens, [ref]$errors)
            foreach ($name in $functions[$file]) {
                $definition = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name }, $true))
                if ($definition.Count -ne 1) { $found.Add("$name not found"); continue }
                $total++
                $body = $definition[0]
                foreach ($command in $body.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                    if ($forbiddenCommands -contains [string]$command.GetCommandName()) { $found.Add("$name : $($command.GetCommandName())") }
                    if ($command.InvocationOperator -ne [System.Management.Automation.Language.TokenKind]::Unknown) { $found.Add("$name : call operator or dot-source") }
                }
                foreach ($binary in $body.FindAll({ param($n) $n -is [System.Management.Automation.Language.BinaryExpressionAst] }, $true)) {
                    if (@("Format", "Ireplace", "Creplace", "Replace") -contains [string]$binary.Operator) { $found.Add("$name : -$($binary.Operator)") }
                }
                $text = $body.Extent.Text
                foreach ($literal in @("ExpandString", "::Create(", "Regex]::Replace", "regex]::Replace")) {
                    if ($text.IndexOf($literal, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $found.Add("$name : $literal") }
                }
            }
        }
        Assert-Equal "functions scanned" 14 $total
        Assert-Equal "constructs found" "" ($found -join "; ")
    }

    # -----------------------------------------------------------------------
    # End to end: harness.ps1 develop with propose-change.ps1 in the engine fake host
    # -----------------------------------------------------------------------

    function Invoke-HarnessDevelop {
        param([string]$Name, [string]$ConfigText, [string]$Target, [object[]]$Generate, [string]$RunId, [string]$TaskText = $task, [string]$Include = "")
        $config = Join-Path $harnessRoot ".ai\config.json"
        $before = Get-Listing $Target
        $arguments = @("develop", "-TargetPath", $Target, "-Name", "demo", "-Task", $TaskText, "-RunId", $RunId)
        if ($Include -ne "") { $arguments += @("-Include", $Include) }
        $run = Invoke-Case -Name $Name -ConfigText $ConfigText -Script "harness.ps1" -ArgumentList $arguments -TagsSteps $tagsAlpha -GenerateSteps $Generate
        Assert-Guards $run
        Assert-Equal "AC-502 tripwire (end to end)" $before (Get-Listing $Target)
        $manifestPath = Join-Path $runsDirectory "$RunId\manifest.json"
        $text = [System.IO.File]::ReadAllText($manifestPath)
        $check = Test-HarnessManifest -Manifest $text
        Assert-True "manifest valid: $(@($check.errors) -join '; ')" $check.valid
        $run | Add-Member -NotePropertyName Manifest -NotePropertyValue ($text | ConvertFrom-Json)
        # The CLI protocol lines; the stage script's own "ERROR: Agent execution failed."
        # console line (as run-agent.ps1 prints) is not one.
        $protocol = @($run.Lines | Where-Object { $_ -cmatch '\A(RUN_ID: |MANIFEST: |ERROR: [a-z_]+: )' })
        $run | Add-Member -NotePropertyName Protocol -NotePropertyValue $protocol
        Assert-Equal "RUN_ID first" "RUN_ID: $RunId" $protocol[0]
        Assert-Equal "MANIFEST last" "MANIFEST: $manifestPath" $protocol[$protocol.Count - 1]
        return $run
    }

    Test-Dev "AC-505 end to end through propose-change.ps1 and the fake host: valid proposal, one generation, telemetry run_id, budget.parts, estTokens = est_prompt_tokens" {
        $target = New-ApprovedTarget
        $answer = Read-Utf8 (Join-Path $proposalFixtures "valid-create.md")
        $run = Invoke-HarnessDevelop -Name "e2e-valid" -ConfigText (New-V2Config) -Target $target -Generate @((& $okReply $answer)) -RunId "e2e-develop-1"
        Assert-Equal "exit" 0 $run.ExitCode
        Assert-Equal "protocol lines" 2 $run.Protocol.Count
        Assert-Equal "generations" 1 @(Get-Generations $run).Count
        Assert-Equal "telemetry records" 1 @($run.Telemetry).Count
        $record = $run.Telemetry[0]
        Assert-Equal "telemetry run_id" "e2e-develop-1" $record.run_id
        Assert-Equal "telemetry agent" "developer" $record.agent
        Assert-Equal "stages" "approval-check/succeeded develop-generate/succeeded proposal-parse/succeeded" (Get-StageSummary $run.Manifest)
        Assert-Equal "proposal" "valid|2" ("$($run.Manifest.proposal.status)|$($run.Manifest.proposal.files)")
        $budget = (Get-Stage $run.Manifest "develop-generate").budget
        Assert-Equal "budget.parts names" "template,project-instructions,agent-contract,agent-role,approved-specification,task" (@($budget.parts | ForEach-Object { $_.name }) -join ",")
        Assert-Equal "estTokens (CLI) = est_prompt_tokens (telemetry)" $record.est_prompt_tokens $budget.estTokens
        Assert-Equal "estimatedPromptTokens (telemetry)" $record.est_prompt_tokens $budget.estimatedPromptTokens
        Assert-Equal "withinBudget" "True" $budget.withinBudget
        $sentSpec = ConvertFrom-Base64Utf8 (Get-Generations $run)[0].systemB64
        Assert-True "the prompt holds the approved spec" $sentSpec.Contains($validSpecText.Substring(0, 40))
        Assert-True "the answer is not printed" (@($run.Lines | Where-Object { $_.Contains("slugify") }).Count -eq 0)
    }

    Test-Dev "AC-506 end to end: an estimate over C - R - S exits 2 context_budget_exceeded with zero /api/generate requests, one record (model_called false), budget.parts in the manifest, estTokens = est_prompt_tokens; the registry file is unchanged" {
        $target = New-ApprovedTarget
        $tiny = New-V2Config -ContextWindow 1000 -Reserved 100
        $configSha = Get-BytesSha $utf8NoBom.GetBytes($tiny)
        $run = Invoke-HarnessDevelop -Name "e2e-budget" -ConfigText $tiny -Target $target -Generate @() -RunId "e2e-develop-budget" -TaskText ("x" * 4000)
        Assert-Equal "exit" 2 $run.ExitCode
        Assert-True "ERROR line ($($run.Protocol[1]))" ($run.Protocol[1].StartsWith("ERROR: context_budget_exceeded: ", [System.StringComparison]::Ordinal))
        Assert-Equal "generate requests" 0 @(Get-Route $run "generate").Count
        Assert-Equal "telemetry records" 1 @($run.Telemetry).Count
        Assert-Equal "model_called" "False" $run.Telemetry[0].model_called
        Assert-Equal "error_category" "context_budget_exceeded" $run.Telemetry[0].error_category
        Assert-Equal "run category" "context_budget_exceeded" $run.Manifest.error.category
        Assert-Equal "stages" "approval-check/succeeded develop-generate/failed proposal-parse/skipped" (Get-StageSummary $run.Manifest)
        $budget = (Get-Stage $run.Manifest "develop-generate").budget
        Assert-Equal "budget.parts names" "template,project-instructions,agent-contract,agent-role,approved-specification,task" (@($budget.parts | ForEach-Object { $_.name }) -join ",")
        Assert-Equal "estTokens (CLI) = est_prompt_tokens (telemetry)" $run.Telemetry[0].est_prompt_tokens $budget.estTokens
        Assert-Equal "withinBudget" "False" $budget.withinBudget
        Assert-Equal "reserved, margin, available" "100|100|800" ("$($budget.reservedOutputTokens)|$($budget.margin)|$($budget.available)")
        $sum = 0
        foreach ($part in @($budget.parts)) { $sum += [long]$part.chars }
        Assert-Equal "estTokens = ceil(total chars / 3.5)" ([long][math]::Ceiling([decimal]$sum / [decimal]3.5)) $budget.estTokens
        Assert-Equal "registry file unchanged" $configSha (Get-Sha $harnessConfig)
    }

    # -----------------------------------------------------------------------
    # Phase 8 AC-806 (FR-808, NFR-802): the limits of the registry, end to end
    # -----------------------------------------------------------------------

    # New-V2Config with a limits section added (the JSON text of -Limits).
    function New-LimitsConfig {
        param([int]$ContextWindow = 8192, [string]$Limits = "")
        $text = New-V2Config -ContextWindow $ContextWindow
        if ($Limits -eq "") { return $text }
        $index = $text.LastIndexOf("}")
        return ($text.Substring(0, $index).TrimEnd() + ",`n  ""limits"": " + $Limits + "`n}`n")
    }

    $raisedLimits = '{ "context": { "maxTotalChars": 40000 }, "proposal": { "maxFiles": 7, "maxTotalChars": 40000 } }'

    # An approved target with three files of 10000 characters: a context of more than 30000.
    function New-WideTarget {
        $target = New-ApprovedTarget
        foreach ($n in 1..3) { [System.IO.File]::WriteAllText((Join-Path $target "src\wide$n.js"), ("// " + ([string]$n * 9996) + "`n"), $utf8NoBom) }
        return $target
    }

    # A valid answer with seven new files.
    function New-SevenFileAnswer {
        $nl = "`n"
        $text = "SUMMARY:" + $nl + "Adds seven helpers." + $nl + $nl
        foreach ($n in 1..7) { $text += "FILE: src/helper$n.js" + $nl + '```js' + $nl + "export const helper$n = $n;" + $nl + '```' + $nl + $nl }
        $text += "CHANGES TO EXISTING FILES:" + $nl + "None" + $nl + $nl + "ASSUMPTIONS:" + $nl + "None" + $nl + $nl + "RISKS:" + $nl + "None" + $nl + $nl
        $text += "OPEN QUESTIONS:" + $nl + "None" + $nl + $nl + "SUGGESTED VERIFICATION (NOT EXECUTED):" + $nl + "None" + $nl
        return $text
    }

    function Get-LimitsText {
        param($Limits)
        $c = $Limits.context; $p = $Limits.proposal
        return ("{0},{1}|{2},{3},{4}" -f $c.maxTotalChars, $c.maxFileBytes, $p.maxFiles, $p.maxFileBytes, $p.maxTotalChars)
    }

    Test-Dev "AC-806 without limits: a 30,000-character -Include context is context_invalid before any request (default 24000), and a 7-file answer is validation_failed (too_many_files); the stages record the default limits" {
        $target = New-WideTarget
        $run = Invoke-HarnessDevelop -Name "e2e-limits-default-context" -ConfigText (New-LimitsConfig -ContextWindow 16384) -Target $target -Generate @() -RunId "e2e-limits-default-context" -Include "src/wide1.js,src/wide2.js,src/wide3.js"
        Assert-Equal "exit" 2 $run.ExitCode
        Assert-Equal "run category" "context_invalid" $run.Manifest.error.category
        Assert-True "the build-context.ps1 guard ($($run.Manifest.error.message))" ([string]$run.Manifest.error.message).Contains("Context exceeds MaxTotalChars (24000)")
        Assert-Equal "requests" 0 @($run.Calls).Count
        Assert-Equal "default limits on the context stage" "24000,20000|5,20000,24000" (Get-LimitsText (Get-Stage $run.Manifest "context").limits)

        $target = New-ApprovedTarget
        $run = Invoke-HarnessDevelop -Name "e2e-limits-default-seven" -ConfigText (New-LimitsConfig) -Target $target -Generate @((& $okReply (New-SevenFileAnswer))) -RunId "e2e-limits-default-seven"
        Assert-Equal "exit" 1 $run.ExitCode
        Assert-Equal "run category" "validation_failed" $run.Manifest.error.category
        $document = [System.IO.File]::ReadAllText((Join-Path $runsDirectory "e2e-limits-default-seven\proposal\proposal.json")) | ConvertFrom-Json
        Assert-Equal "validation codes" "too_many_files" ((@($document.validationErrors) | ForEach-Object { $_.code }) -join ",")
        Assert-Equal "default limits on the proposal-parse stage" "24000,20000|5,20000,24000" (Get-LimitsText (Get-Stage $run.Manifest "proposal-parse").limits)
    }

    Test-Dev "AC-806 with limits (context 40000, proposal 7 files) and a window that fits: the 30,000-character context and a 7-file proposal pass; the manifest, proposal.json and config -Json show the effective values" {
        $configText = New-LimitsConfig -ContextWindow 16384 -Limits $raisedLimits
        $target = New-WideTarget
        $run = Invoke-HarnessDevelop -Name "e2e-limits-raised" -ConfigText $configText -Target $target -Generate @((& $okReply (New-SevenFileAnswer))) -RunId "e2e-limits-raised" -Include "src/wide1.js,src/wide2.js,src/wide3.js"
        Assert-Equal "exit ($($run.Protocol -join ' | '))" 0 $run.ExitCode
        Assert-Equal "stages" "approval-check/succeeded scan/succeeded context/succeeded develop-generate/succeeded proposal-parse/succeeded" (Get-StageSummary $run.Manifest)
        Assert-True "context.chars over 30000 ($($run.Manifest.context.chars))" ([int]$run.Manifest.context.chars -gt 30000)
        Assert-Equal "generations" 1 @(Get-Generations $run).Count
        Assert-Equal "proposal" "valid|7" ("$($run.Manifest.proposal.status)|$($run.Manifest.proposal.files)")
        Assert-Equal "context stage limits" "40000,20000|7,20000,40000" (Get-LimitsText (Get-Stage $run.Manifest "context").limits)
        Assert-Equal "proposal-parse stage limits" "40000,20000|7,20000,40000" (Get-LimitsText (Get-Stage $run.Manifest "proposal-parse").limits)
        Assert-True "the generate stage has no limits" ($null -eq (Get-Stage $run.Manifest "develop-generate").PSObject.Properties["limits"])
        $document = [System.IO.File]::ReadAllText((Join-Path $runsDirectory "e2e-limits-raised\proposal\proposal.json")) | ConvertFrom-Json
        Assert-Equal "proposal.json limits" "7,20000,40000,64000" ("{0},{1},{2},{3}" -f $document.limits.maxFiles, $document.limits.maxFileBytes, $document.limits.maxTotalChars, $document.limits.maxRawChars)

        $config = Invoke-InProcess -Command "config" -Options ([ordered]@{ Json = $true })
        Assert-Equal "config exit" 0 $config.ExitCode
        $json = $config.Lines[0] | ConvertFrom-Json
        Assert-Equal "config -Json limits" "40000,20000|7,20000,40000" (Get-LimitsText $json.limits)
        [System.IO.File]::WriteAllText($harnessConfig, (New-LimitsConfig), $utf8NoBom)
        $json = (Invoke-InProcess -Command "config" -Options ([ordered]@{ Json = $true })).Lines[0] | ConvertFrom-Json
        Assert-Equal "config -Json default limits" "24000,20000|5,20000,24000" (Get-LimitsText $json.limits)
    }

    Test-Dev "AC-806 XR-03 stays the final gate: a context that passes the raised limit but not the engine budget (window 8192) is refused before sending: exit 2 context_budget_exceeded, no generation request, one record with model_called false" {
        $configText = New-LimitsConfig -ContextWindow 8192 -Limits $raisedLimits
        $target = New-WideTarget
        $run = Invoke-HarnessDevelop -Name "e2e-limits-budget" -ConfigText $configText -Target $target -Generate @() -RunId "e2e-limits-budget" -Include "src/wide1.js,src/wide2.js,src/wide3.js"
        Assert-Equal "exit" 2 $run.ExitCode
        Assert-True "ERROR line ($($run.Protocol[1]))" ($run.Protocol[1].StartsWith("ERROR: context_budget_exceeded: ", [System.StringComparison]::Ordinal))
        Assert-Equal "context stage" "succeeded" (Get-Stage $run.Manifest "context").status
        Assert-True "context.chars over 30000" ([int]$run.Manifest.context.chars -gt 30000)
        Assert-Equal "generate requests" 0 @(Get-Route $run "generate").Count
        Assert-Equal "generations" 0 @(Get-Generations $run).Count
        Assert-Equal "telemetry records" 1 @($run.Telemetry).Count
        Assert-Equal "model_called" "False" $run.Telemetry[0].model_called
        Assert-Equal "error_category" "context_budget_exceeded" $run.Telemetry[0].error_category
        Assert-Equal "run category" "context_budget_exceeded" $run.Manifest.error.category
        Assert-Equal "withinBudget" "False" (Get-Stage $run.Manifest "develop-generate").budget.withinBudget
        Assert-Equal "stages" "approval-check/succeeded scan/succeeded context/succeeded develop-generate/failed proposal-parse/skipped" (Get-StageSummary $run.Manifest)
    }
}
finally {
    Restore-EngineSuite
    $env:Path = $originalPath
    foreach ($name in $testVariables) { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
}

Write-EngineSuiteSummary
if ($script:skipped.Count -gt 0) { Write-Host ("SKIPPED_TESTS: " + ($script:skipped -join "; ")) } else { Write-Host "SKIPPED_TESTS: none" }
if ($script:failed -eq 0 -and $script:passed -gt 0) { exit 0 }
exit 1
