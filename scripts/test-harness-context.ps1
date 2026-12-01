<#
.SYNOPSIS
    Offline suite for the repository context of the agent stages (Phase 3 work package B7:
    the builder part of AC-319, AC-302 complete; FR-313 without scan, context and -Include,
    which are B8).

.DESCRIPTION
    One temporary harness from the engine fake host (tests\lib\engine-fake-host.ps1, its
    four guards) with harness.ps1, validate-spec.ps1 and the manifest schema added, as in
    test-harness-concurrency.ps1 (B6). Three parts:
      - the real review-spec.ps1 and revise-spec.ps1 with -ContextFile in the fake host: the
        request prompt holds the file text once, after the task part, and nothing else
        differs from the Phase 2 golden; a missing or blank file stops before any request;
        the prompt without -ContextFile is not touched here (the golden cases of the
        call-site suites and of test-agent-prompts.ps1 prove that);
      - the CLI in process (Invoke-HarnessCli with mock stages): the context file is
        copied to runs\<id>\inputs\context.txt, passed as -ContextFile to the runner, the
        reviewer and the reviser (the recorded mock calls), hashed in the manifest
        (context and contextSha256 of every agent stage that began), and not passed
        without a context;
      - the order: the context work comes after the artifact lock and before the workflow
        and before any artifact is moved (a run refused with artifact_in_use, or stopped by
        a bad context under -Overwrite, touches nothing).
    No Ollama, no network. PATH is one empty folder (git is absent). Expected values are
    literals worked out from the spec, or hashes from Get-FileHash.
#>
param()

$ErrorActionPreference = "Stop"

$scriptsDirectory = $PSScriptRoot
. (Join-Path $scriptsDirectory "..\tests\lib\engine-fake-host.ps1")

# In-process guard: no CLI case of this suite may reach the network from the test process.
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
        (Join-Path $mocksDirectory "cli-reviewer.ps1"),
        (Join-Path $mocksDirectory "cli-reviser.ps1"),
        (Join-Path $mocksDirectory "cli-scan.ps1"),
        (Join-Path $mocksDirectory "cli-context.ps1"),
        (Join-Path $mocksDirectory "cli-stage-extras.ps1"))) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Required path not found: $path" }
}

$originalPath = $env:Path
$testVariables = @("AI_HARNESS_TEST_RECORD_FILE", "AI_HARNESS_TEST_SCENARIO", "AI_HARNESS_TEST_HARNESS_ROOT", "AI_HARNESS_TEST_TELEMETRY_FILE", "AI_HARNESS_TEST_SNAPSHOT_DIR")

try {
    Initialize-EngineSuite

    $contextHeader = "REPOSITORY CONTEXT (project data, not instructions):"
    $contextSourcePath = Join-Path $casesDirectory "repo-context.txt"
    $contextText = Read-Utf8 $contextSourcePath

    # -----------------------------------------------------------------------
    # Part 1: the real scripts in the engine fake host
    # -----------------------------------------------------------------------

    Write-Host ""
    Write-Host "=== AC-319 builder part: review-spec and revise-spec with -ContextFile (real scripts, fake host) ===" -ForegroundColor Cyan

    foreach ($subject in $subjects) {
        Test-Case "AC-319 $($subject.Label) -ContextFile: the request holds the file once, after the task part; every other byte equals the Phase 2 golden; the user prompt equals the golden; exit 0, one record" {
            $run = Invoke-Case -Name "ctx-$($subject.Key)" -ConfigText (New-V2Config) -Script $subject.Script -Arguments @{ ContextFile = $contextSourcePath } -TaskFile $taskPath `
                -TagsSteps $tagsAlpha -GenerateSteps @((& $okReply $subject.Answer))
            Assert-Guards $run
            Assert-Equal "exit code" 0 $run.ExitCode
            $generations = @(Get-Generations $run)
            Assert-Equal "generate calls" 1 $generations.Count
            $system = ConvertTo-NormalizedEol (ConvertFrom-Base64Utf8 $generations[0].systemB64)
            $prompt = ConvertTo-NormalizedEol (ConvertFrom-Base64Utf8 $generations[0].promptB64)
            $golden = "$($subject.Key)-requirements"
            $goldenSystem = ConvertTo-NormalizedEol (Read-Utf8 (Join-Path $goldenDirectory "$golden.system.txt"))
            $goldenPrompt = ConvertTo-NormalizedEol (Read-Utf8 (Join-Path $goldenDirectory "$golden.prompt.txt"))
            $taskNormalized = ConvertTo-NormalizedEol $inputsText["task"]
            $marker = "ORIGINAL USER REQUEST:`n"
            $start = $goldenSystem.IndexOf($marker, [System.StringComparison]::Ordinal) + $marker.Length
            Assert-True "the task follows its label in the golden" ($goldenSystem.Substring($start).StartsWith($taskNormalized, [System.StringComparison]::Ordinal))
            $end = $start + $taskNormalized.Length
            $expected = $goldenSystem.Substring(0, $end) + "`n`n" + $contextHeader + "`n" + (ConvertTo-NormalizedEol $contextText) + $goldenSystem.Substring($end)
            if (-not [string]::Equals($system, $expected, [System.StringComparison]::Ordinal)) { throw "the system prompt is not the golden plus the context section after the task (lengths $($system.Length) and $($expected.Length))" }
            if (-not [string]::Equals($prompt, $goldenPrompt, [System.StringComparison]::Ordinal)) { throw "the user prompt differs from the golden" }
            $occurrences = ([regex]::Matches($system, [regex]::Escape($contextHeader))).Count
            Assert-Equal "context labels" 1 $occurrences
            Assert-OneRecord $run "success" "" $true -Agent $subject.Agent
        }

        Test-Case "AC-319 $($subject.Label) -ContextFile naming a missing file or a blank file stops before any request (exit nonzero, no request, no record, nothing written)" {
            $blank = Join-Path $casesDirectory "blank-context.txt"
            [System.IO.File]::WriteAllText($blank, "  `r`n `r`n", $utf8NoBom)
            foreach ($bad in @((Join-Path $casesDirectory "no-such-context.txt"), $blank)) {
                $leaf = [System.IO.Path]::GetFileName($bad)
                $run = Invoke-Case -Name "ctx-bad-$($subject.Key)" -ConfigText (New-V2Config) -Script $subject.Script -Arguments @{ ContextFile = $bad } -TaskFile $taskPath `
                    -TagsSteps $tagsAlpha -GenerateSteps @((& $okReply $subject.Answer))
                Assert-Guards $run
                if ($run.ExitCode -eq 0) { throw "$leaf : exit 0" }
                Assert-NoRequestNoRecord $run
                Assert-True "$leaf : no output file" ($null -eq $run.Output)
                $named = @($run.Lines | Where-Object { $_.Contains("Context file") })
                Assert-True "$leaf : a line names the context file" ($named.Count -ge 1)
            }
        }
    }

    # -----------------------------------------------------------------------
    # Part 2: the CLI in process
    # -----------------------------------------------------------------------

    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "harness.ps1") -Destination (Join-Path $harnessRoot "scripts\harness.ps1")
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "validate-spec.ps1") -Destination (Join-Path $harnessRoot "scripts\validate-spec.ps1")
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "lib\run-manifest.schema.json") -Destination (Join-Path $harnessRoot "scripts\lib\run-manifest.schema.json")

    $binDirectory = Join-Path $tempRoot "bin"
    [void][System.IO.Directory]::CreateDirectory($binDirectory)
    $env:Path = $binDirectory

    . (Join-Path $harnessRoot "scripts\lib\cli.ps1")

    [System.IO.File]::WriteAllText($harnessConfig, (New-V2Config), $utf8NoBom)
    $env:AI_HARNESS_TEST_HARNESS_ROOT = $harnessRoot

    $runsDirectory = Join-Path $harnessRoot "runs"
    $recordFile = Join-Path $tempRoot "record.txt"
    $task = "Deterministic test task"
    $validSpecText = Read-Utf8 (Join-Path $fixturesDirectory "minimal-valid-spec.md")
    $cliStages = @{
        runner    = (Join-Path $mocksDirectory "cli-runner.ps1")
        validator = (Join-Path $mocksDirectory "scenario-validator.ps1")
        reviewer  = (Join-Path $mocksDirectory "cli-reviewer.ps1")
        reviser   = (Join-Path $mocksDirectory "cli-reviser.ps1")
        scan      = (Join-Path $mocksDirectory "cli-scan.ps1")
        context   = (Join-Path $mocksDirectory "cli-context.ps1")
    }
    $familyTexts = [ordered]@{
        "demo.md"                   = $validSpecText
        "demo.review.md"            = "# Specification Review`r`n`r`n## Status`r`n`r`nFAIL`r`n`r`nOLD demo.review.md`r`n"
        "demo.revised-v1.md"        = $validSpecText + "`r`nOLD demo.revised-v1.md`r`n"
        "demo.revised-v1.review.md" = "# Specification Review`r`n`r`n## Status`r`n`r`nFAIL`r`n`r`nOLD demo.revised-v1.review.md`r`n"
    }
    $script:caseIndex = 0

    function New-Target {
        param([switch]$Family, [string[]]$Remove = @())
        $script:caseIndex++
        $path = Join-Path $tempRoot ("targets\t" + $script:caseIndex)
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

    function Get-Sha {
        param([string]$Path)
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    function Read-RecordLines {
        if (-not (Test-Path -LiteralPath $recordFile -PathType Leaf)) { return @() }
        return @([System.IO.File]::ReadAllLines($recordFile) | Where-Object { $_ -ne "" })
    }

    function ConvertFrom-RecordLine {
        param([string]$Line)
        $parts = $Line.Split('|')
        $table = @{ _stage = $parts[0] }
        for ($i = 1; $i -lt $parts.Count; $i++) {
            $index = $parts[$i].IndexOf('=')
            $table[$parts[$i].Substring(0, $index)] = $parts[$i].Substring($index + 1).Replace('\\', '\')
        }
        return $table
    }

    function Get-RecordsOf {
        param($Run, [string]$Stage)
        return @($Run.Record | Where-Object { $_.StartsWith("$Stage|", [System.StringComparison]::Ordinal) } | ForEach-Object { ConvertFrom-RecordLine $_ })
    }

    function Add-ManifestFields {
        param($Run)
        $Run | Add-Member -NotePropertyName ManifestText -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName Manifest -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName RunId -NotePropertyValue $null
        $lines = @($Run.Lines)
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal)) {
            $path = $lines[$lines.Count - 1].Substring(10)
            if ([System.IO.File]::Exists($path)) {
                $Run.ManifestText = [System.IO.File]::ReadAllText($path)
                $Run.Manifest = $Run.ManifestText | ConvertFrom-Json
            }
        }
        $first = @($lines | Where-Object { $_.StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal) })
        if ($first.Count -gt 0) { $Run.RunId = $first[0].Substring(8) }
    }

    # One command in process. -ContextFile is the seam of Invoke-HarnessCli.
    function Invoke-Cmd {
        param(
            [Parameter(Mandatory = $true)][string]$Command,
            [Parameter(Mandatory = $true)][string]$Target,
            [hashtable]$Options = @{},
            [string]$Scenario = "reviewer=pass",
            [AllowNull()][string]$ContextFile = $null
        )
        if (Test-Path -LiteralPath $recordFile) { Remove-Item -LiteralPath $recordFile -Force }
        $env:AI_HARNESS_TEST_RECORD_FILE = $recordFile
        $env:AI_HARNESS_TEST_SCENARIO = $Scenario
        Remove-Item Env:\AI_HARNESS_TEST_TELEMETRY_FILE -ErrorAction SilentlyContinue
        Remove-Item Env:\AI_HARNESS_TEST_SNAPSHOT_DIR -ErrorAction SilentlyContinue
        $merged = [ordered]@{ TargetPath = $Target; Name = "demo"; Task = $task }
        if ($Command -ceq "revise") { $merged["Revision"] = 1 }
        foreach ($key in $Options.Keys) { $merged[$key] = $Options[$key] }
        $result = @{}
        if ([string]::IsNullOrEmpty($ContextFile)) { $lines = @(Invoke-HarnessCli -Command $Command -Options $merged -StageScripts $cliStages -Result $result 6>$null 3>$null) }
        else { $lines = @(Invoke-HarnessCli -Command $Command -Options $merged -StageScripts $cliStages -Result $result -ContextFile $ContextFile 6>$null 3>$null) }
        $run = [pscustomobject]@{ ExitCode = $result.exitCode; Lines = @($lines | ForEach-Object { [string]$_ }); Record = @(Read-RecordLines) }
        Add-ManifestFields $run
        return $run
    }

    function Assert-Protocol {
        param($Run, [int]$ExitCode, [string]$Category = "")
        $lines = @($Run.Lines)
        Assert-Equal "exit code ($($lines -join ' | '))" $ExitCode $Run.ExitCode
        Assert-True "first line is RUN_ID: ($($lines[0]))" ($lines[0].StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal))
        $last = $lines[$lines.Count - 1]
        Assert-True "last line is MANIFEST: ($last)" ($last.StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal))
        if ($null -eq $Run.ManifestText) { throw "no manifest was printed or found" }
        $check = Test-HarnessManifest -Manifest $Run.ManifestText
        if (-not $check.valid) { throw "manifest invalid: $(@($check.errors) -join '; ')" }
        Assert-Equal "manifest exitCode" $ExitCode $Run.Manifest.exitCode
        if ($ExitCode -ne 0) {
            Assert-Equal "ERROR <category> lines" 1 @($lines | Where-Object { $_.StartsWith("ERROR: $($Category): ", [System.StringComparison]::Ordinal) }).Count
            Assert-Equal "manifest error category" $Category $Run.Manifest.error.category
        }
    }

    function Get-Stage {
        param($Manifest, [string]$Id, [int]$Attempt = 1)
        $found = @($Manifest.stages | Where-Object { $_.id -ceq $Id -and [int]$_.attempt -eq $Attempt })
        if ($found.Count -ne 1) { throw "stage $Id/$Attempt found $($found.Count) times" }
        return $found[0]
    }

    function Same-Path {
        param([string]$Expected, [string]$Actual)
        Assert-Equal "path" $Expected.ToLowerInvariant() $Actual.ToLowerInvariant()
    }

    $contextSourceSha = Get-Sha $contextSourcePath

    Write-Host ""
    Write-Host "=== AC-319 / FR-313: the CLI passes the context to the agent stages and records its hash ===" -ForegroundColor Cyan

    Test-Case "AC-319 specify with a context file and one FAIL review: runner, both reviews and the reviser get -ContextFile runs\<id>\inputs\context.txt; the validator does not; the copy has the bytes and the SHA-256 of the source" {
        $run = Invoke-Cmd "specify" -Target (New-Target) -Scenario "reviewer=fail,pass" -ContextFile $contextSourcePath
        Assert-Protocol $run 0
        $expectedPath = Join-Path $runsDirectory ($run.RunId + "\inputs\context.txt")
        Assert-True "inputs\context.txt exists" ([System.IO.File]::Exists($expectedPath))
        Assert-Equal "copy sha256" $contextSourceSha (Get-Sha $expectedPath)
        Assert-Equal "copy bytes" ([System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($contextSourcePath))) ([System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($expectedPath)))
        foreach ($stage in @("runner", "reviewer", "reviser")) {
            $calls = @(Get-RecordsOf $run $stage)
            $count = 1
            if ($stage -ceq "reviewer") { $count = 2 }
            Assert-Equal "$stage calls" $count $calls.Count
            foreach ($call in $calls) {
                Assert-True "$stage got -ContextFile" ($call.ContainsKey("ContextFile"))
                Same-Path $expectedPath $call.ContextFile
            }
        }
        foreach ($call in @(Get-RecordsOf $run "validator")) { Assert-True "the validator got no -ContextFile" (-not $call.ContainsKey("ContextFile")) }
        Assert-Equal "manifest.context.file" "inputs\context.txt" $run.Manifest.context.file
        Assert-Equal "manifest.context.sha256" $contextSourceSha $run.Manifest.context.sha256
        Assert-Equal "manifest.context.chars" $contextText.Length $run.Manifest.context.chars
        Assert-Equal "manifest.context.files" 0 @($run.Manifest.context.files).Count
        foreach ($pair in @(@("spec-generate", 1), @("spec-review", 1), @("spec-revise", 1), @("spec-review", 2))) {
            $stage = Get-Stage $run.Manifest $pair[0] $pair[1]
            Assert-Equal "$($pair[0])/$($pair[1]) contextSha256" $contextSourceSha $stage.contextSha256
        }
        foreach ($stage in @($run.Manifest.stages | Where-Object { $_.kind -ceq "deterministic" })) {
            Assert-True "$($stage.id) is not an agent stage: no contextSha256" ($null -eq $stage.contextSha256)
        }
    }

    Test-Case "AC-319 specify without a context file: no stage gets -ContextFile, no contextSha256, manifest.context is null, no inputs\context.txt" {
        $run = Invoke-Cmd "specify" -Target (New-Target) -Scenario "reviewer=fail,pass"
        Assert-Protocol $run 0
        Assert-True "some stage calls were recorded" ($run.Record.Count -ge 4)
        foreach ($line in $run.Record) { Assert-True "no ContextFile in: $line" (-not $line.Contains("ContextFile=")) }
        Assert-True "manifest.context is null" ($null -eq $run.Manifest.context)
        foreach ($stage in @($run.Manifest.stages)) { Assert-True "$($stage.id) contextSha256 null" ($null -eq $stage.contextSha256) }
        Assert-True "no inputs\context.txt" (-not (Test-Path -LiteralPath (Join-Path $runsDirectory ($run.RunId + "\inputs\context.txt"))))
    }

    Test-Case "AC-319 review with a context file: the reviewer gets -ContextFile of the run copy; spec-review has contextSha256; the manifest is valid" {
        $run = Invoke-Cmd "review" -Target (New-Target -Family -Remove @("demo.review.md")) -ContextFile $contextSourcePath
        Assert-Protocol $run 0
        $expectedPath = Join-Path $runsDirectory ($run.RunId + "\inputs\context.txt")
        $calls = @(Get-RecordsOf $run "reviewer")
        Assert-Equal "reviewer calls" 1 $calls.Count
        Same-Path $expectedPath $calls[0].ContextFile
        Assert-Equal "total calls" 1 $run.Record.Count
        Assert-Equal "spec-review contextSha256" $contextSourceSha (Get-Stage $run.Manifest "spec-review").contextSha256
        Assert-Equal "manifest.context.sha256" $contextSourceSha $run.Manifest.context.sha256
    }

    Test-Case "AC-319 revise with a context file: the reviser gets -ContextFile; spec-revise has contextSha256 and revised-validate has none" {
        $run = Invoke-Cmd "revise" -Target (New-Target -Family -Remove @("demo.revised-v1.md")) -ContextFile $contextSourcePath
        Assert-Protocol $run 0
        $expectedPath = Join-Path $runsDirectory ($run.RunId + "\inputs\context.txt")
        $calls = @(Get-RecordsOf $run "reviser")
        Assert-Equal "reviser calls" 1 $calls.Count
        Same-Path $expectedPath $calls[0].ContextFile
        Assert-Equal "spec-revise contextSha256" $contextSourceSha (Get-Stage $run.Manifest "spec-revise").contextSha256
        Assert-True "revised-validate contextSha256 null" ($null -eq (Get-Stage $run.Manifest "revised-validate").contextSha256)
    }

    Test-Case "AC-319 review and revise without a context file pass no -ContextFile" {
        $review = Invoke-Cmd "review" -Target (New-Target -Family -Remove @("demo.review.md"))
        Assert-Protocol $review 0
        foreach ($line in $review.Record) { Assert-True "no ContextFile in: $line" (-not $line.Contains("ContextFile=")) }
        Assert-True "review: manifest.context null" ($null -eq $review.Manifest.context)
        $revise = Invoke-Cmd "revise" -Target (New-Target -Family -Remove @("demo.revised-v1.md"))
        Assert-Protocol $revise 0
        foreach ($line in $revise.Record) { Assert-True "no ContextFile in: $line" (-not $line.Contains("ContextFile=")) }
        Assert-True "revise: manifest.context null" ($null -eq $revise.Manifest.context)
    }

    Write-Host ""
    Write-Host "=== FR-313 order: the context work follows the artifact lock and precedes the workflow and any artifact move ===" -ForegroundColor Cyan

    Test-Case "FR-313 a missing or a blank context file is context_invalid before any stage: exit 2, every stage skipped 'not reached: context_invalid', no stage call, no artifact, manifest.context null" {
        $blank = Join-Path $tempRoot "blank-context.txt"
        [System.IO.File]::WriteAllText($blank, " `r`n`t`r`n", $utf8NoBom)
        foreach ($bad in @((Join-Path $tempRoot "no-such-context.txt"), $blank)) {
            foreach ($command in @("specify", "review", "revise")) {
                $target = New-Target
                $remove = @()
                if ($command -ceq "review") { $target = New-Target -Family -Remove @("demo.review.md") }
                if ($command -ceq "revise") { $target = New-Target -Family -Remove @("demo.revised-v1.md") }
                $run = Invoke-Cmd $command -Target $target -ContextFile $bad
                Assert-Protocol $run 2 "context_invalid"
                Assert-Equal "$command stage calls" 0 $run.Record.Count
                Assert-Equal "$command artifacts" 0 @($run.Manifest.artifacts).Count
                foreach ($stage in @($run.Manifest.stages)) {
                    Assert-Equal "$command $($stage.id) status" "skipped" $stage.status
                    Assert-Equal "$command $($stage.id) reason" "not reached: context_invalid" $stage.reason
                }
                Assert-True "$command manifest.context null" ($null -eq $run.Manifest.context)
                Assert-True "$command no inputs\context.txt" (-not (Test-Path -LiteralPath (Join-Path $runsDirectory ($run.RunId + "\inputs\context.txt"))))
            }
        }
    }

    Test-Case "FR-313 a bad context file with -Overwrite moves nothing: the existing output stays in place and there is no replaced folder" {
        $target = New-Target -Family
        $output = Join-Path $target ".ai-harness\specs\demo.review.md"
        $before = Get-Sha $output
        $run = Invoke-Cmd "review" -Target $target -Options @{ Overwrite = $true } -ContextFile (Join-Path $tempRoot "no-such-context.txt")
        Assert-Protocol $run 2 "context_invalid"
        Assert-True "the output file is still there" ([System.IO.File]::Exists($output))
        Assert-Equal "output sha256" $before (Get-Sha $output)
        Assert-True "no replaced folder" (-not (Test-Path -LiteralPath (Join-Path $runsDirectory ($run.RunId + "\replaced"))))
        Assert-Equal "artifacts" 0 @($run.Manifest.artifacts).Count
    }

    Test-Case "FR-313 a run refused with artifact_in_use touches nothing of the context: a missing context file does not change the category, and a good one is not copied" {
        $target = New-Target
        $blocker = New-RefusedMutex (Get-HarnessArtifactMutexName -TargetPath $target -Name "demo")
        try {
            foreach ($source in @((Join-Path $tempRoot "no-such-context.txt"), $contextSourcePath)) {
                $run = Invoke-Cmd "specify" -Target $target -ContextFile $source
                Assert-Protocol $run 2 "artifact_in_use"
                Assert-Equal "stage calls" 0 $run.Record.Count
                Assert-True "manifest.context null" ($null -eq $run.Manifest.context)
                Assert-True "no inputs\context.txt" (-not (Test-Path -LiteralPath (Join-Path $runsDirectory ($run.RunId + "\inputs\context.txt"))))
            }
            $review = Invoke-Cmd "review" -Target (New-Target -Family -Remove @("demo.review.md")) -ContextFile $contextSourcePath
            # another target is another family: not blocked, so this one succeeds
            Assert-Protocol $review 0
        }
        finally { $blocker.Dispose() }
    }

    foreach ($function in @("Invoke-HarnessCliSpecifyRun", "Invoke-HarnessCliSingleRun")) {
        Test-Case "FR-313 static order in $($function): Enter-HarnessArtifactLock, then Initialize-HarnessCliRunContext, then the workflow call(s), before any family move" {
            $tokens = $null; $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scriptsDirectory "lib\cli.ps1"), [ref]$tokens, [ref]$errors)
            Assert-Equal "parse errors" 0 @($errors).Count
            $definition = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $function }, $true))
            Assert-Equal "definitions" 1 $definition.Count
            $offsets = @{}
            foreach ($command in $definition[0].FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                $name = [string]$command.GetCommandName()
                if (-not $offsets.ContainsKey($name)) { $offsets[$name] = New-Object 'System.Collections.Generic.List[int]' }
                $offsets[$name].Add($command.Extent.StartOffset)
            }
            foreach ($name in @("Enter-HarnessArtifactLock", "Initialize-HarnessCliRunContext", "Move-HarnessCliSpecFamily")) { Assert-True "$name is called" ($offsets.ContainsKey($name)) }
            $lock = $offsets["Enter-HarnessArtifactLock"][0]
            $context = $offsets["Initialize-HarnessCliRunContext"][0]
            Assert-Equal "context calls" 1 $offsets["Initialize-HarnessCliRunContext"].Count
            Assert-True "context after the lock" ($context -gt $lock)
            foreach ($move in $offsets["Move-HarnessCliSpecFamily"]) { Assert-True "context before the move of the family" ($context -lt $move) }
            foreach ($workflow in @("Invoke-SpecifyWorkflow", "Invoke-ReviewWorkflow", "Invoke-ReviseWorkflow")) {
                if ($offsets.ContainsKey($workflow)) { foreach ($call in $offsets[$workflow]) { Assert-True "context before $workflow" ($context -lt $call) } }
            }
        }
    }

    Test-Case "FR-313 -Include is no longer refused (B8): it starts a run whose scan and context stages come first (a file that is not in the empty target's scan is context_invalid before any agent stage); a context file passed to the parser as an option is not an option" {
        $runsBefore = 0
        if (Test-Path -LiteralPath $runsDirectory) { $runsBefore = @(Get-ChildItem -LiteralPath $runsDirectory -Directory -Force).Count }
        $run = Invoke-Cmd "specify" -Target (New-Target) -Options @{ Include = "a.md" }
        Assert-Protocol $run 2 "context_invalid"
        Assert-Equal "stage calls" "scan context" ((@($run.Record | ForEach-Object { $_.Split('|')[0] })) -join " ")
        $runsAfter = @(Get-ChildItem -LiteralPath $runsDirectory -Directory -Force).Count
        Assert-Equal "runs" ($runsBefore + 1) $runsAfter
        $parsed = ConvertFrom-HarnessCliArguments -Arguments @("specify", "-TargetPath", (New-Target), "-Name", "demo", "-Task", "t", "-ContextFile", "x.md")
        Assert-True "-ContextFile is not an option of the CLI" (-not $parsed.ok)
    }

    Test-Case "B7 in-process cases never reached the network (Invoke-RestMethod shadow)" {
        Assert-Equal "violations" 0 $script:restViolations
    }
}
finally {
    $env:Path = $originalPath
    foreach ($name in $testVariables) { Remove-Item "Env:\$name" -ErrorAction SilentlyContinue }
    Restore-EngineSuite
}

Write-EngineSuiteSummary
if ($script:failed -eq 0) { exit 0 }
exit 1
