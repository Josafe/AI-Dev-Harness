<#
.SYNOPSIS
    Offline suite for Phase 6 (controlled application). Package A part: 'harness proposal
    check' in both forms, the backup, the size limits, the -Verify file and the D-608 parser:
    AC-601, AC-603 (check part), AC-604, AC-605, AC-610 (check part), AC-614. Package B
    adds the record cases (AC-602, AC-606 to AC-608).

.DESCRIPTION
    One temporary harness under TEMP: scripts\lib\*.ps1, the manifest schema and
    harness.ps1 copied from this checkout; PATH holds one empty folder (no git). Each case
    builds its own temporary target and its runs:
      - an approve run made in process by Invoke-HarnessCli with a mock validator stage
        written here (it only exits 0);
      - a develop run built here: the proposal with the Phase 5 parser and writer
        (ConvertFrom-HarnessProposalText, Test-HarnessProposal, New-HarnessProposalDocument,
        Write-HarnessProposalArtifacts) and a succeeded develop manifest.
    The base fixture (AC-601): a valid proposal with one replace path that is also a
    changes[] entry (src/app.js, CRLF, a described file), one create path (src/new.js), one
    change item in the context (src/util.js, with a BOM), one outside it (src/data.json,
    binary-looking bytes) and one protected change item (.github/workflows/ci.yml).
    Every check case asserts the AC-603 tripwire: the SHA-256 of every file of the target
    (with .ai-harness\specs, .ai-harness\approvals and .git\index) and its file and folder
    list are equal before and after, and nothing of the harness changes outside runs\ and
    logs\. No Ollama, no network, no git, no model; writes only under TEMP. Expected values
    are literals or hashes from Get-FileHash. -Only <text> runs only the cases whose name
    contains the text (used for the mutation proofs).
#>
param([string]$Only = "")

$ErrorActionPreference = "Stop"

$scriptsDirectory = $PSScriptRoot
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$powerShellExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
foreach ($path in @((Join-Path $scriptsDirectory "harness.ps1"), (Join-Path $scriptsDirectory "lib\cli.ps1"), (Join-Path $scriptsDirectory "lib\application.ps1"),
        (Join-Path $scriptsDirectory "lib\proposal.ps1"), (Join-Path $scriptsDirectory "lib\run-manifest.schema.json"), $powerShellExe)) {
    if (-not (Test-Path -LiteralPath $path)) { throw "Required path not found: $path" }
}

$script:passed = 0
$script:failed = 0
$script:skipped = New-Object 'System.Collections.Generic.List[string]'
$originalPath = $env:Path
$originalRunId = $env:AI_HARNESS_RUN_ID
$env:AI_HARNESS_RUN_ID = $null

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("ai-harness-apply-" + [guid]::NewGuid().ToString("N").Substring(0, 12))
$harnessRoot = Join-Path $tempRoot "harness"

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    if ($Only -ne "" -and -not $Name.Contains($Only)) { return }
    # A case that cannot run here sets $script:skipReason and returns (never a PASS).
    $script:skipReason = $null
    try {
        & $Body
        if ($null -ne $script:skipReason) {
            $script:skipped.Add($Name)
            Write-Host "[SKIP] $Name ($script:skipReason)" -ForegroundColor Yellow
            return
        }
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host "       $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Assert-Equal {
    param([string]$What, $Expected, $Actual)
    if (-not ("$Expected" -ceq "$Actual")) { throw "$What : expected '$Expected', got '$Actual'" }
}

function Assert-True {
    param([string]$What, $Condition)
    if (-not $Condition) { throw "$What : condition is false" }
}

try {
    # -----------------------------------------------------------------------
    # The temporary harness
    # -----------------------------------------------------------------------
    foreach ($directory in @("scripts\lib", ".ai")) { [void][System.IO.Directory]::CreateDirectory((Join-Path $harnessRoot $directory)) }
    Get-ChildItem -LiteralPath (Join-Path $scriptsDirectory "lib") -File | Where-Object { $_.Extension -eq ".ps1" -or $_.Extension -eq ".json" } |
        ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $harnessRoot "scripts\lib\$($_.Name)") }
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "harness.ps1") -Destination (Join-Path $harnessRoot "scripts\harness.ps1")
    $binDirectory = Join-Path $tempRoot "bin"
    [void][System.IO.Directory]::CreateDirectory($binDirectory)
    $env:Path = $binDirectory

    . (Join-Path $harnessRoot "scripts\lib\cli.ps1")
    $harnessRoot = Resolve-HarnessCliPath -Path $harnessRoot
    $tempRoot = Resolve-HarnessCliPath -Path $tempRoot
    $runsDirectory = Join-Path $harnessRoot "runs"

    $mockValidator = Join-Path $tempRoot "mock-validator.ps1"
    [System.IO.File]::WriteAllText($mockValidator, "param([string]`$SpecFile, [string]`$Mode)`r`nexit 0`r`n", $utf8NoBom)
    $mockStages = @{ validator = $mockValidator }

    # -----------------------------------------------------------------------
    # Helpers
    # -----------------------------------------------------------------------

    function Get-Sha {
        param([string]$Path)
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    # Every file (relative path = SHA-256) and every folder (relative path/) below a folder;
    # -Exclude: first segments left out (runs, logs for the harness).
    function Get-Listing {
        param([string]$Directory, [string[]]$Exclude = @())
        $entries = New-Object 'System.Collections.Generic.List[string]'
        if (-not (Test-Path -LiteralPath $Directory)) { return "" }
        foreach ($item in @(Get-ChildItem -LiteralPath $Directory -Recurse -Force | Sort-Object FullName)) {
            $relative = $item.FullName.Substring($Directory.Length).TrimStart('\').ToLowerInvariant()
            if ($Exclude -contains $relative.Split('\')[0]) { continue }
            if ($item.PSIsContainer) { $entries.Add("$relative/") } else { $entries.Add("$relative=$(Get-Sha $item.FullName)") }
        }
        return ($entries -join ";")
    }

    function Write-Bytes { param([string]$Path, [byte[]]$Bytes) [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $Path)); [System.IO.File]::WriteAllBytes($Path, $Bytes) }
    function Write-Text { param([string]$Path, [string]$Text) Write-Bytes $Path $utf8NoBom.GetBytes($Text) }

    $appBytes = $utf8NoBom.GetBytes("const a = 1;`r`nconst b = 2;`r`n")
    $utilBytes = [byte[]](@(0xEF, 0xBB, 0xBF) + @($utf8NoBom.GetBytes("export const u = 1;`n")))
    $dataBytes = [byte[]](0x7B, 0x00, 0xFF, 0xFE, 0x80, 0x0D, 0x0A, 0x7D, 0x0D)
    $ciBytes = $utf8NoBom.GetBytes("name: ci`n")
    $specText = "# Specification`n`n## Goal`n`nA demo.`n"
    $answer = @'
SUMMARY:
Updates the app and adds a module.

FILE: src/app.js
```js
const a = 1;
const b = 3;
```

FILE: src/new.js
```js
export const n = 1;
```

CHANGES TO EXISTING FILES:
- src/app.js: set b to 3
- src/util.js: export a second constant
- src/data.json: add a key
- .github/workflows/ci.yml: run the new test

ASSUMPTIONS:
- None.

RISKS:
- None found.

OPEN QUESTIONS:
None

SUGGESTED VERIFICATION (NOT EXECUTED):
1. Run the unit tests.
'@

    $script:fixtureIndex = 0
    # The base fixture: target, approve run, develop run. -Revision1 adds demo.revised-v1.md.
    # -Answer replaces the proposal text (status must still be valid unless -Status is given).
    function New-Fixture {
        param([switch]$Revision1, [string]$Answer = $answer, [string]$RunStatus = "succeeded")
        $script:fixtureIndex++
        $target = Join-Path $tempRoot ("targets\t" + $script:fixtureIndex)
        foreach ($directory in @(".ai-harness\specs", "src", ".git", ".github\workflows")) { [void][System.IO.Directory]::CreateDirectory((Join-Path $target $directory)) }
        Write-Text (Join-Path $target ".ai-harness\specs\demo.md") $specText
        Write-Text (Join-Path $target ".ai-harness\specs\demo.review.md") "# Specification Review`n`n## Status`n`nPASS`n"
        if ($Revision1) { Write-Text (Join-Path $target ".ai-harness\specs\demo.revised-v1.md") ($specText + "Revision 1.`n") }
        Write-Bytes (Join-Path $target "src\app.js") $appBytes
        Write-Bytes (Join-Path $target "src\util.js") $utilBytes
        Write-Bytes (Join-Path $target "src\data.json") $dataBytes
        Write-Bytes (Join-Path $target ".github\workflows\ci.yml") $ciBytes
        Write-Text (Join-Path $target "README.md") "# Target`n"
        Write-Bytes (Join-Path $target ".git\index") ([byte[]](68, 73, 82, 67, 0, 0, 0, 2, 1, 2, 3))
        Write-Text (Join-Path $target ".git\HEAD") "ref: refs/heads/main`n"
        $target = Resolve-HarnessCliPath -Path $target

        $approveResult = @{}
        $approveLines = @(Invoke-HarnessCli -Command "approve" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Revision = "0"; ApprovedBy = "Owner Test" }) -StageScripts $mockStages -Result $approveResult 6>$null)
        if ($approveResult.exitCode -ne 0) { throw "setup: approve exited $($approveResult.exitCode): $($approveLines -join ' | ')" }
        $approveManifest = [System.IO.File]::ReadAllText($approveLines[$approveLines.Count - 1].Substring(10)) | ConvertFrom-Json

        $runId = "dev-" + $script:fixtureIndex
        $runDir = Join-Path $runsDirectory $runId
        $proposalDirectory = Join-Path $runDir "proposal"
        [void][System.IO.Directory]::CreateDirectory($proposalDirectory)
        $context = @(
            [ordered]@{ path = "src/app.js"; sha256 = (Get-Sha (Join-Path $target "src\app.js")); sizeBytes = $appBytes.Length },
            [ordered]@{ path = "src/util.js"; sha256 = (Get-Sha (Join-Path $target "src\util.js")); sizeBytes = $utilBytes.Length })
        $proposal = ConvertFrom-HarnessProposalText -Text $Answer
        [void](Test-HarnessProposal -Proposal $proposal -TargetRoot $target -ContextFiles @($context | ForEach-Object { [pscustomobject]$_ }))
        $spec = [pscustomobject]@{ name = "demo"; revision = 0; file = "specs/demo.md"; sha256 = (Get-Sha (Join-Path $target ".ai-harness\specs\demo.md")) }
        $document = New-HarnessProposalDocument -Proposal $proposal -RunId $runId -Spec $spec -Model ([pscustomobject]@{ agent = "developer"; profile = "deep"; model = "m" })
        $written = Write-HarnessProposalArtifacts -Document $document -OutputDirectory $proposalDirectory

        $manifest = New-HarnessCliManifest -RunId $runId -Workflow "develop" -HarnessRoot $harnessRoot -TargetPath $target
        $manifest.status = $RunStatus
        $manifest.exitCode = $(if ($RunStatus -ceq "succeeded") { 0 } elseif ($RunStatus -ceq "needs_input") { 3 } else { 1 })
        $manifest.endedAtUtc = Get-HarnessUtcTimestamp
        if ($RunStatus -cne "succeeded") { $manifest.error = New-HarnessCliError -Category $(if ($RunStatus -ceq "needs_input") { "needs_human_input" } else { "validation_failed" }) -Message "set by the suite" }
        $manifest.request = [ordered]@{
            name = "demo"; mode = "requirements"; maxRevisions = $null; taskSha256 = ("a" * 64); taskFile = $null; include = @("src"); revision = 0
            overrides = [ordered]@{ model = $null; profile = $null }
            approval = [ordered]@{ file = [string]$approveManifest.request.approval.file; sha256 = [string]$approveManifest.request.approval.sha256; specFile = [string]$approveManifest.request.approval.specFile
                specRevision = [int]$approveManifest.request.approval.specRevision; specSha256 = [string]$approveManifest.request.approval.specSha256; mode = "requirements" }
        }
        $manifest.context = [ordered]@{ file = "inputs\context.txt"; sha256 = ("b" * 64); chars = 100; files = $context }
        $stages = @()
        foreach ($id in @("approval-check", "develop-generate", "proposal-parse")) {
            $kind = "deterministic"; $agent = $null
            if ($id -ceq "develop-generate") { $kind = "agent"; $agent = "developer" }
            $stage = New-HarnessCliStage -Id $id -Kind $kind -Agent $agent
            $stage.status = "succeeded"; $stage.startedAtUtc = Get-HarnessUtcTimestamp; $stage.durationMs = 5
            if ($RunStatus -cne "succeeded" -and $id -ceq "proposal-parse") { $stage.status = "failed" }
            $stages += , $stage
        }
        $manifest.stages = $stages
        $manifest.artifacts = @([ordered]@{ role = "proposal"; root = "run"; path = "proposal\proposal.json"; sha256 = [string]$written.sha256; trust = "untrusted-draft" })
        $manifest.proposal = [ordered]@{ status = [string]$document.status; file = "proposal\proposal.json"; sha256 = [string]$written.sha256; files = @($document.files).Count; changes = @($document.changes).Count; openQuestions = @($document.openQuestions).Count; parseErrors = @($document.parseErrors).Count; validationErrors = @($document.validationErrors).Count }
        $manifestPath = Join-Path $runDir "manifest.json"
        Write-HarnessManifest -Path $manifestPath -Manifest $manifest
        $check = Test-HarnessManifest -Manifest ([System.IO.File]::ReadAllText($manifestPath))
        if (-not $check.valid) { throw "setup: the develop manifest is not valid: $(@($check.errors) -join '; ')" }
        return [pscustomobject]@{ Target = $target; RunId = $runId; RunDir = $runDir; ManifestPath = $manifestPath; ApproveRunId = [string]$approveManifest.runId; Document = $document; Status = [string]$document.status }
    }

    # proposal check in process; asserts the AC-603 tripwire. Returns { ExitCode, Lines,
    # Manifest, ManifestText, Errors (ERROR lines) }.
    function Invoke-Check {
        param($Fixture, [hashtable]$Extra = @{}, [string]$TargetPath = "")
        $options = [ordered]@{ TargetPath = $Fixture.Target; RunId = $Fixture.RunId }
        if ($TargetPath -ne "") { $options.TargetPath = $TargetPath }
        foreach ($key in $Extra.Keys) { $options[$key] = $Extra[$key] }
        $targetBefore = Get-Listing $Fixture.Target
        $harnessBefore = Get-Listing $harnessRoot -Exclude @("runs", "logs")
        $result = @{}
        $lines = @(Invoke-HarnessCli -Command "proposal check" -Options $options -Result $result 6>$null | ForEach-Object { [string]$_ })
        Assert-Equal "AC-603 tripwire: every file and folder of the target (with .ai-harness and .git\index)" $targetBefore (Get-Listing $Fixture.Target)
        Assert-Equal "AC-603: nothing of the harness changed outside runs\ and logs\" $harnessBefore (Get-Listing $harnessRoot -Exclude @("runs", "logs"))
        $text = $null; $manifest = $null
        if ([System.IO.File]::Exists($Fixture.ManifestPath)) { $text = [System.IO.File]::ReadAllText($Fixture.ManifestPath); $manifest = $text | ConvertFrom-Json }
        return [pscustomobject]@{ ExitCode = $result.exitCode; Lines = $lines; Manifest = $manifest; ManifestText = $text; Errors = @($lines | Where-Object { $_.StartsWith("ERROR: ", [System.StringComparison]::Ordinal) }) }
    }

    # RUN_ID first, MANIFEST last, ERROR <category> just before it for a nonzero exit, the
    # develop manifest still schema-valid with its own status, exit code and stages.
    function Assert-Protocol {
        param($Check, $Fixture, [int]$ExitCode, [string]$Category = "")
        $lines = @($Check.Lines)
        Assert-Equal "exit code ($($lines -join ' | '))" $ExitCode $Check.ExitCode
        Assert-Equal "first line" ("RUN_ID: " + $Fixture.RunId) $lines[0]
        Assert-Equal "last line" ("MANIFEST: " + $Fixture.ManifestPath) $lines[$lines.Count - 1]
        if ($ExitCode -eq 0) { Assert-Equal "ERROR lines" 0 $Check.Errors.Count }
        else {
            Assert-Equal "ERROR lines" 1 $Check.Errors.Count
            Assert-True "ERROR: $($Category): just before MANIFEST ($($lines[$lines.Count - 2]))" ($lines[$lines.Count - 2].StartsWith("ERROR: $($Category): ", [System.StringComparison]::Ordinal))
        }
        $valid = Test-HarnessManifest -Manifest $Check.ManifestText
        Assert-True "manifest valid: $(@($valid.errors) -join '; ')" $valid.valid
        Assert-Equal "develop status unchanged" "succeeded" $Check.Manifest.status
        Assert-Equal "develop exitCode unchanged" 0 $Check.Manifest.exitCode
        Assert-Equal "develop stages unchanged" "approval-check/succeeded develop-generate/succeeded proposal-parse/succeeded" (@($Check.Manifest.stages | ForEach-Object { "$($_.id)/$($_.status)" }) -join " ")
        Assert-True "develop error unchanged (null)" ($null -eq $Check.Manifest.error)
    }

    # A refusal (FR-608 "nothing" rows): one ERROR line only, exit and category, nothing
    # written in the run folder.
    function Assert-Refusal {
        param($Fixture, [int]$ExitCode, [string]$Category, [hashtable]$Extra = @{}, [string]$TargetPath = "", [string]$RunId = "")
        $runBefore = Get-Listing $runsDirectory
        $local = $Fixture
        if ($RunId -ne "") { $local = [pscustomobject]@{ Target = $Fixture.Target; RunId = $RunId; ManifestPath = $Fixture.ManifestPath } }
        $check = Invoke-Check -Fixture $local -Extra $Extra -TargetPath $TargetPath
        Assert-Equal "exit code ($($check.Lines -join ' | '))" $ExitCode $check.ExitCode
        Assert-Equal "output lines" 1 @($check.Lines).Count
        Assert-True "only ERROR: $($Category): ($($check.Lines[0]))" ($check.Lines[0].StartsWith("ERROR: $($Category): ", [System.StringComparison]::Ordinal))
        Assert-Equal "nothing written under runs\" $runBefore (Get-Listing $runsDirectory)
        return $check
    }

    function Read-CheckResult {
        param($Fixture, [int]$Attempt)
        $path = Join-Path $Fixture.RunDir "application\check-$Attempt.json"
        Assert-True "check-$Attempt.json exists" ([System.IO.File]::Exists($path))
        $bytes = [System.IO.File]::ReadAllBytes($path)
        Assert-True "check-$Attempt.json has no BOM" (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB))
        return ($utf8NoBom.GetString($bytes) | ConvertFrom-Json)
    }

    function Get-Conflicts { param($Result) return (@($Result.conflicts | ForEach-Object { if ($null -ne $_.subCode) { "$($_.code)/$($_.subCode) $($_.path)" } else { "$($_.code) $($_.path)" } }) -join ";") }
    function Get-ConflictLines { param($Check) return (@($Check.Lines | Where-Object { $_.StartsWith("CONFLICT: ", [System.StringComparison]::Ordinal) }) -join ";") }
    function Get-WarningLines { param($Check) return (@($Check.Lines | Where-Object { $_.StartsWith("WARNING: ", [System.StringComparison]::Ordinal) }) -join ";") }

    # A conflict case (AC-601): exit 1, the CONFLICT lines, the ERROR line, no backup folder,
    # check-1.json with result conflicts, application.status check_failed.
    function Assert-ConflictCase {
        param($Fixture, [string[]]$Expected, [string]$First)
        $check = Invoke-Check -Fixture $Fixture
        Assert-Protocol $check $Fixture 1 "validation_failed"
        Assert-Equal "CONFLICT lines" (@($Expected | ForEach-Object { "CONFLICT: $_" }) -join ";") (Get-ConflictLines $check)
        Assert-Equal "ERROR line" ("ERROR: validation_failed: proposal check found " + $Expected.Count + " conflicts; first: " + $First) $check.Errors[0]
        Assert-True "no backup folder" (-not (Test-Path -LiteralPath (Join-Path $Fixture.RunDir "backup")))
        $result = Read-CheckResult $Fixture 1
        Assert-Equal "result" "conflicts" $result.result
        Assert-Equal "conflict list" ($Expected -join ";") (Get-Conflicts $result)
        Assert-True "backup null" ($null -eq $result.backup)
        Assert-Equal "application.status" "check_failed" $check.Manifest.application.status
        Assert-Equal "checks[0].result" "conflicts" $check.Manifest.application.checks[0].result
        Assert-Equal "checks[0].exitCode" 1 $check.Manifest.application.checks[0].exitCode
        return $check
    }

    function New-VerifyFile {
        param([string]$Text, [string]$Name = "")
        if ($Name -eq "") { $Name = "verify-" + [guid]::NewGuid().ToString("N").Substring(0, 8) + ".txt" }
        $path = Join-Path $tempRoot ("verify\" + $Name)
        Write-Text $path $Text
        return $path
    }

    # -----------------------------------------------------------------------
    # Pure functions (application.ps1)
    # -----------------------------------------------------------------------

    Test-Case "FR-602 items: the described file (a changes[] path equal to a files[] path, any case) is no change item; duplicate change items collapse into the first; NN is the changes[] index" {
        $document = [pscustomobject]@{
            files   = @([pscustomobject]@{ index = 1; path = "src/a.js"; action = "replace"; sha256 = ("1" * 64); currentSha256 = ("2" * 64) }, [pscustomobject]@{ index = 2; path = "src/b.js"; action = "create"; sha256 = ("3" * 64); currentSha256 = $null })
            changes = @([pscustomobject]@{ path = "SRC/A.js"; description = "x" }, [pscustomobject]@{ path = "src/c.js"; description = "y" }, [pscustomobject]@{ path = "Src/C.js"; description = "z" }, [pscustomobject]@{ path = "src/d.js"; description = "w" })
        }
        $items = @(Get-HarnessApplicationItems -Document $document)
        Assert-Equal "items" "file replace src/a.js F01.bin;file create src/b.js F02.bin;change change src/c.js C02.bin;change change src/d.js C04.bin" (@($items | ForEach-Object { "$($_.kind) $($_.action) $($_.path) $($_.backupName)" }) -join ";")
    }

    Test-Case "FR-602 conflict functions: replace missing, stale (also a directory), create exists, create_over_directory, change_is_directory; equal hashes pass" {
        Assert-Equal "replace, equal" "" (Get-HarnessApplicationFileConflict -Action "replace" -Exists $true -IsDirectory $false -Sha256 ("a" * 64) -CurrentSha256 ("a" * 64))
        Assert-Equal "replace, other hash" "stale" (Get-HarnessApplicationFileConflict -Action "replace" -Exists $true -IsDirectory $false -Sha256 ("b" * 64) -CurrentSha256 ("a" * 64))
        Assert-Equal "replace, gone" "missing" (Get-HarnessApplicationFileConflict -Action "replace" -Exists $false -IsDirectory $false -Sha256 $null -CurrentSha256 ("a" * 64))
        Assert-Equal "replace, a directory" "missing" (Get-HarnessApplicationFileConflict -Action "replace" -Exists $true -IsDirectory $true -Sha256 $null -CurrentSha256 ("a" * 64))
        Assert-Equal "create, free" "" (Get-HarnessApplicationFileConflict -Action "create" -Exists $false -IsDirectory $false -Sha256 $null -CurrentSha256 $null)
        Assert-Equal "create, a file" "exists" (Get-HarnessApplicationFileConflict -Action "create" -Exists $true -IsDirectory $false -Sha256 ("a" * 64) -CurrentSha256 $null)
        Assert-Equal "create, a directory" "create_over_directory" (Get-HarnessApplicationFileConflict -Action "create" -Exists $true -IsDirectory $true -Sha256 $null -CurrentSha256 $null)
        Assert-Equal "change, a directory" "change_is_directory" (Get-HarnessApplicationChangeConflict -Exists $true -IsDirectory $true)
        Assert-Equal "change, a file" "" (Get-HarnessApplicationChangeConflict -Exists $true -IsDirectory $false)
    }

    Test-Case "D-605 size function with literal sizes: 10,485,760 bytes pass and 10,485,761 is backup_too_large; the total of 52,428,800 passes and the first path that crosses it is named once" {
        $limit = 10485760
        Assert-Equal "at the per-path limit" "" (@(Get-HarnessApplicationSizeConflicts -Entries @([pscustomobject]@{ path = "a"; sizeBytes = $limit })) | ForEach-Object { $_.path }) -join ","
        Assert-Equal "one byte over" "backup_too_large a" (@(Get-HarnessApplicationSizeConflicts -Entries @([pscustomobject]@{ path = "a"; sizeBytes = ($limit + 1) }) | ForEach-Object { "$($_.code) $($_.path)" }) -join ",")
        $five = @(1..5 | ForEach-Object { [pscustomobject]@{ path = "p$_"; sizeBytes = $limit } })
        Assert-Equal "exactly 50 MB in total" "" (@(Get-HarnessApplicationSizeConflicts -Entries $five | ForEach-Object { $_.path }) -join ",")
        $crossing = @($five + @([pscustomobject]@{ path = "missing"; sizeBytes = $null }, [pscustomobject]@{ path = "p6"; sizeBytes = 1 }, [pscustomobject]@{ path = "p7"; sizeBytes = 1 }))
        Assert-Equal "the first path over 50 MB" "backup_too_large p6" (@(Get-HarnessApplicationSizeConflicts -Entries $crossing | ForEach-Object { "$($_.code) $($_.path)" }) -join ",")
        $both = @([pscustomobject]@{ path = "big"; sizeBytes = 40000000 }, [pscustomobject]@{ path = "huge"; sizeBytes = 20000000 })
        Assert-Equal "over the per-path limit and crossing the total: named once each" "big,huge" (@(Get-HarnessApplicationSizeConflicts -Entries $both | ForEach-Object { $_.path }) -join ",")
    }

    Test-Case "FR-602 line endings: Get-HarnessApplicationLineEndings equals the Phase 5 Get-HarnessProposalLineEndings on literal samples" {
        $samples = @(@(), @(65), @(65, 10, 66, 10), @(65, 13, 10, 66, 13, 10), @(65, 13, 10, 66, 10), @(65, 13, 66), @(13), @(10), @(13, 10), @(65, 13, 10, 13))
        $expected = @("none", "none", "lf", "crlf", "mixed", "mixed", "mixed", "lf", "crlf", "mixed")
        for ($k = 0; $k -lt $samples.Count; $k++) {
            $bytes = [byte[]]$samples[$k]
            Assert-Equal "sample $k" $expected[$k] (Get-HarnessApplicationLineEndings -Bytes $bytes)
            Assert-Equal "sample $k (Phase 5)" $expected[$k] (Get-HarnessProposalLineEndings -Bytes $bytes)
        }
    }

    Test-Case "D-613 -Verify text: two lines kept exactly (CRLF, a BOM, blank lines ignored); each broken rule refused with a line number and never the line text" {
        $ok = ConvertFrom-HarnessApplicationVerifyText -Text ([string][char]0xFEFF + ".|x test`r`n`r`nsrc|x lint --fix`n   `n")
        Assert-True "ok ($($ok.message))" $ok.ok
        Assert-Equal "lines" ".|x test;src|x lint --fix" (@($ok.lines | ForEach-Object { "$($_.workingDirectory)|$($_.command)" }) -join ";")
        $split = ConvertFrom-HarnessApplicationVerifyText -Text "src/a|echo a|b"
        Assert-Equal "split at the first |" "src/a" $split.lines[0].workingDirectory
        Assert-Equal "rest of the line is the command" "echo a|b" $split.lines[0].command
        $cases = [ordered]@{
            "no |"                        = "SECRET-TEXT x"
            "empty working directory"     = "|x"
            "empty command"               = ".|"
            "leading white space"         = " .|x"
            "trailing white space"        = ".|x "
            "space before the |"          = ". |x"
            "working directory ..\x"      = "..|x"
            "working directory ../x"      = "../x|x"
            "rooted working directory"    = "/x|x"
            "drive working directory"     = "C:/x|x"
            "a backslash"                 = "src\a|x"
            "a duplicate line"            = ".|x`n.|x"
            "a control character"         = ".|x" + [char]7
            "a bidi control"              = ".|x" + [char]0x202E
            "a lone CR"                   = ".|x`ry"
            "1,001 characters"            = ".|" + ("y" * 1001)
            "11 lines"                    = (@(1..11 | ForEach-Object { ".|x$_" }) -join "`n")
            "no line"                     = "`n  `n"
        }
        foreach ($label in $cases.Keys) {
            $parsed = ConvertFrom-HarnessApplicationVerifyText -Text $cases[$label]
            Assert-True "$label refused" (-not $parsed.ok)
            Assert-True "$label message without the line text ($($parsed.message))" (-not ([string]$parsed.message).Contains("SECRET"))
        }
        Assert-True "1,000 characters accepted" (ConvertFrom-HarnessApplicationVerifyText -Text (".|" + ("y" * 1000))).ok
        Assert-True "10 lines accepted" (ConvertFrom-HarnessApplicationVerifyText -Text (@(1..10 | ForEach-Object { ".|x$_" }) -join "`n")).ok
    }

    Test-Case "NFR-603 the new code (application.ps1 and the proposal check functions of cli.ps1) calls no Invoke-Expression, Add-Type, Start-Process, git or & on a variable, and uses no -f operator (AST)" {
        $forbidden = @("Invoke-Expression", "iex", "Add-Type", "Start-Process", "git", "git.exe", "Invoke-Command", "Invoke-Item")
        $names = @("New-HarnessCliCheckRefusal", "Get-HarnessCliOptionalMember", "Find-HarnessCliCompleteBackup", "Test-HarnessCliProposalCheckRun", "Set-HarnessCliCheckOutcome", "Add-HarnessCliCheckConflict", "Add-HarnessCliCheckWarning",
            "Format-HarnessCliCheckPath", "Get-HarnessCliNextNumber", "Invoke-HarnessCliApplyCheckSteps", "Invoke-HarnessCliRestoreCheckSteps", "Complete-HarnessCliProposalCheck", "Invoke-HarnessCliProposalCheckRun", "Invoke-HarnessCommandProposalCheck")
        $roots = New-Object 'System.Collections.Generic.List[object]'
        $tokens = $null; $errors = $null
        $roots.Add([System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scriptsDirectory "lib\application.ps1"), [ref]$tokens, [ref]$errors))
        Assert-Equal "application.ps1 parse errors" 0 @($errors).Count
        $cli = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scriptsDirectory "lib\cli.ps1"), [ref]$tokens, [ref]$errors)
        foreach ($name in $names) {
            $found = @($cli.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name }, $true))
            Assert-Equal "$name defined once" 1 $found.Count
            $roots.Add($found[0])
        }
        foreach ($root in $roots) {
            foreach ($command in @($root.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))) {
                $commandName = $command.GetCommandName()
                Assert-True "forbidden command $commandName" (-not ($forbidden -contains $commandName))
                Assert-True "& or . on a non-literal ($($command.Extent.Text))" ($null -ne $commandName -or $command.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Unknown)
            }
            $format = @($root.FindAll({ param($n) $n -is [System.Management.Automation.Language.BinaryExpressionAst] -and $n.Operator -eq [System.Management.Automation.Language.TokenKind]::Format }, $true))
            Assert-Equal "-f operators" 0 $format.Count
        }
    }

    # -----------------------------------------------------------------------
    # AC-610 (check part): parser, stages
    # -----------------------------------------------------------------------

    Test-Case "AC-610 D-608 parser: 'proposal check' is two tokens (any case) with -TargetPath, -RunId, -Verify, -RestoredFrom; 'proposal' alone, 'proposal foo', 'check' alone and the single token 'proposal check' are invalid_arguments" {
        $parsed = ConvertFrom-HarnessCliArguments -Arguments @("PROPOSAL", "Check", "-TargetPath", "t", "-RunId", "r", "-Verify", "v.txt")
        Assert-True "ok ($($parsed.message))" $parsed.ok
        Assert-Equal "command" "proposal check" $parsed.command
        Assert-Equal "options" "TargetPath=t;RunId=r;Verify=v.txt" (@($parsed.options.Keys | ForEach-Object { "$_=$($parsed.options[$_])" }) -join ";")
        $parsed = ConvertFrom-HarnessCliArguments -Arguments @("proposal", "check", "-TargetPath", "t", "-RunId", "r", "-RestoredFrom", "2")
        Assert-Equal "-RestoredFrom" "2" $parsed.options["RestoredFrom"]
        foreach ($arguments in @(@("proposal"), @("proposal", "foo"), @("proposal", "-TargetPath", "t"), @("check"), @("check", "-TargetPath", "t", "-RunId", "r"), @("proposal check", "-TargetPath", "t", "-RunId", "r"), @("proposal", "check", "extra"))) {
            $parsed = ConvertFrom-HarnessCliArguments -Arguments $arguments
            Assert-True "refused: $($arguments -join ' ')" (-not $parsed.ok)
        }
        Assert-True "-Verify is not an option of develop" (-not (ConvertFrom-HarnessCliArguments -Arguments @("develop", "-Verify", "x")).ok)
    }

    Test-Case "AC-610 value rules: -Verify with -RestoredFrom, -RestoredFrom 0, abc and -1, a missing -Verify file and a missing -RunId are invalid_arguments before any run" {
        $target = Join-Path $tempRoot "value-target"
        [void][System.IO.Directory]::CreateDirectory($target)
        $verify = New-VerifyFile ".|x"
        $runBefore = Get-Listing $runsDirectory
        foreach ($options in @(
                [ordered]@{ TargetPath = $target; RunId = "r1"; Verify = $verify; RestoredFrom = "1" },
                [ordered]@{ TargetPath = $target; RunId = "r1"; RestoredFrom = "0" },
                [ordered]@{ TargetPath = $target; RunId = "r1"; RestoredFrom = "abc" },
                [ordered]@{ TargetPath = $target; RunId = "r1"; RestoredFrom = "-1" },
                [ordered]@{ TargetPath = $target; RunId = "r1"; Verify = (Join-Path $tempRoot "no-such-verify.txt") },
                [ordered]@{ TargetPath = $target })) {
            $result = @{}
            $lines = @(Invoke-HarnessCli -Command "proposal check" -Options $options -Result $result)
            Assert-Equal "exit ($($lines -join ' | '))" 2 $result.exitCode
            Assert-Equal "one line" 1 $lines.Count
            Assert-True "ERROR: invalid_arguments ($($lines[0]))" $lines[0].StartsWith("ERROR: invalid_arguments: ", [System.StringComparison]::Ordinal)
        }
        Assert-Equal "nothing under runs\" $runBefore (Get-Listing $runsDirectory)
    }

    Test-Case "AC-610 stages -Json lists 'proposal check' supported with agent null and reason null; the four unsupported commands stay unsupported" {
        $result = @{}
        $lines = @(Invoke-HarnessCli -Command "stages" -Options ([ordered]@{ Json = $true }) -Result $result)
        Assert-Equal "exit" 0 $result.exitCode
        $document = $lines[0] | ConvertFrom-Json
        $entry = @($document.stages | Where-Object { $_.name -ceq "proposal check" })
        Assert-Equal "one entry" 1 $entry.Count
        Assert-True "supported" ($entry[0].supported -eq $true)
        Assert-True "agent null" ($null -eq $entry[0].agent)
        Assert-True "reason null" ($null -eq $entry[0].reason)
        Assert-Equal "unsupported" "architecture,plan,qa,code-review" (@($document.stages | Where-Object { -not $_.supported } | ForEach-Object { $_.name }) -join ",")
    }

    # -----------------------------------------------------------------------
    # AC-604: a passing check writes a complete, exact backup
    # -----------------------------------------------------------------------

    Test-Case "AC-604 base fixture with -Verify of two lines: exit 0; verify[] exact; backup\1 holds F01.bin (CRLF), C02.bin (BOM), C03.bin (binary) byte for byte and nothing for the described entry, the create path or the protected item; index.json with the Get-FileHash hashes; manifest schema-valid with checks[], the artifacts and develop's status, exitCode, stages" {
        $fixture = New-Fixture
        Assert-Equal "fixture proposal" "valid" $fixture.Status
        $verify = New-VerifyFile ".|x test`r`nsrc|x lint`r`n"
        $check = Invoke-Check -Fixture $fixture -Extra @{ Verify = $verify }
        Assert-Protocol $check $fixture 0
        Assert-Equal "lines" ("RUN_ID: " + $fixture.RunId + ";WARNING: change_protected .github/workflows/ci.yml;MANIFEST: " + $fixture.ManifestPath) ($check.Lines -join ";")
        $result = Read-CheckResult $fixture 1
        Assert-Equal "schemaVersion" 1 $result.schemaVersion
        Assert-Equal "runId" $fixture.RunId $result.runId
        Assert-Equal "attempt" 1 $result.attempt
        Assert-Equal "mode" "apply" $result.mode
        Assert-Equal "result" "passed" $result.result
        Assert-Equal "verify" ".|x test;src|x lint" (@($result.verify | ForEach-Object { "$($_.workingDirectory)|$($_.command)" }) -join ";")
        Assert-Equal "protectedChanges" ".github/workflows/ci.yml" (@($result.protectedChanges) -join ";")
        Assert-Equal "warnings" "change_protected .github/workflows/ci.yml" (@($result.warnings | ForEach-Object { "$($_.code) $($_.path)" }) -join ";")
        Assert-Equal "conflicts" 0 @($result.conflicts).Count
        $target = $fixture.Target
        $appSha = Get-Sha (Join-Path $target "src\app.js"); $utilSha = Get-Sha (Join-Path $target "src\util.js"); $dataSha = Get-Sha (Join-Path $target "src\data.json"); $ciSha = Get-Sha (Join-Path $target ".github\workflows\ci.yml")
        Assert-Equal "paths[]" ("src/app.js file replace False True $appSha 28 crlf;src/new.js file create False False  - -;src/util.js change change False True $utilSha 23 lf;src/data.json change change False True $dataSha 9 mixed;.github/workflows/ci.yml change change True True $ciSha 9 lf") (@($result.paths | ForEach-Object { "$($_.path) $($_.kind) $($_.action) $($_.protected) $($_.existed) $($_.sha256) $(if ($null -eq $_.sizeBytes) { '-' } else { $_.sizeBytes }) $(if ($null -eq $_.lineEndings) { '-' } else { $_.lineEndings })" }) -join ";")

        $setDirectory = Join-Path $fixture.RunDir "backup\1"
        Assert-Equal "backup\1 files" "C02.bin,C03.bin,F01.bin,index.json" (@(Get-ChildItem -LiteralPath $setDirectory -Force | ForEach-Object { $_.Name } | Sort-Object) -join ",")
        Assert-Equal "F01.bin = src/app.js (CRLF) byte for byte" ([System.BitConverter]::ToString($appBytes)) ([System.BitConverter]::ToString([System.IO.File]::ReadAllBytes((Join-Path $setDirectory "F01.bin"))))
        Assert-Equal "C02.bin = src/util.js (BOM) byte for byte" ([System.BitConverter]::ToString($utilBytes)) ([System.BitConverter]::ToString([System.IO.File]::ReadAllBytes((Join-Path $setDirectory "C02.bin"))))
        Assert-Equal "C03.bin = src/data.json (binary) byte for byte" ([System.BitConverter]::ToString($dataBytes)) ([System.BitConverter]::ToString([System.IO.File]::ReadAllBytes((Join-Path $setDirectory "C03.bin"))))
        $index = [System.IO.File]::ReadAllText((Join-Path $setDirectory "index.json")) | ConvertFrom-Json
        Assert-Equal "index entries" ("src/app.js file replace True $appSha 28 crlf F01.bin;src/new.js file create False - - - -;src/util.js change change True $utilSha 23 lf C02.bin;src/data.json change change True $dataSha 9 mixed C03.bin") (@($index.entries | ForEach-Object { "$($_.path) $($_.kind) $($_.action) $($_.existed) $(if ($null -eq $_.sha256) { '-' } else { $_.sha256 }) $(if ($null -eq $_.sizeBytes) { '-' } else { $_.sizeBytes }) $(if ($null -eq $_.lineEndings) { '-' } else { $_.lineEndings }) $(if ($null -eq $_.backupFile) { '-' } else { $_.backupFile })" }) -join ";")
        $indexSha = Get-Sha (Join-Path $setDirectory "index.json")
        Assert-Equal "result backup" "1 3 60 True $indexSha" "$($result.backup.set) $($result.backup.files) $($result.backup.bytes) $($result.backup.complete) $($result.backup.indexSha256)"

        $application = $check.Manifest.application
        Assert-Equal "application.status" "checked" $application.status
        Assert-Equal "records" 0 @($application.records).Count
        $entry = $application.checks[0]
        Assert-Equal "checks[0]" "1 apply 0 passed 0 1 2 application\check-1.json" "$($entry.attempt) $($entry.mode) $($entry.exitCode) $($entry.result) $($entry.conflicts) $($entry.warnings) $($entry.verifyLines) $($entry.file)"
        Assert-Equal "checks[0].sha256" (Get-Sha (Join-Path $fixture.RunDir "application\check-1.json")) $entry.sha256
        Assert-Equal "checks[0].backup.indexSha256" $indexSha $entry.backup.indexSha256
        Assert-True "checks[0].error null" ($null -eq $entry.error)
        $artifacts = @($check.Manifest.artifacts | ForEach-Object { "$($_.role) $($_.root) $($_.path) $($_.trust)" }) -join ";"
        Assert-Equal "artifacts" "proposal run proposal\proposal.json untrusted-draft;application-check run application\check-1.json deterministic-check;backup-index run backup\1\index.json deterministic-check" $artifacts
        Assert-Equal "backup-index sha256" $indexSha @($check.Manifest.artifacts)[2].sha256
        Assert-Equal "verification[] untouched" 0 @($check.Manifest.verification).Count

        # A second passing check: backup\2, backup\1 unchanged.
        $setOne = Get-Listing $setDirectory
        $second = Invoke-Check -Fixture $fixture
        Assert-Protocol $second $fixture 0
        Assert-Equal "backup\1 unchanged" $setOne (Get-Listing $setDirectory)
        Assert-True "backup\2 exists" (Test-Path -LiteralPath (Join-Path $fixture.RunDir "backup\2\index.json"))
        $result2 = Read-CheckResult $fixture 2
        Assert-Equal "second set" 2 $result2.backup.set
        Assert-Equal "second verify[] (no -Verify)" 0 @($result2.verify).Count
        Assert-Equal "checks" "1 1;2 2" (@($second.Manifest.application.checks | ForEach-Object { "$($_.attempt) $($_.backup.set)" }) -join ";")
        Assert-Equal "artifacts after two checks" 5 @($second.Manifest.artifacts).Count
    }

    Test-Case "AC-604 F-06 a backup failure forced on the write side (a file named backup in runs\<id>\): exit 2 stage_failed, backup.complete false, application.status check_failed" {
        $fixture = New-Fixture
        Write-Text (Join-Path $fixture.RunDir "backup") "not a folder"
        $check = Invoke-Check -Fixture $fixture
        Assert-Protocol $check $fixture 2 "stage_failed"
        $result = Read-CheckResult $fixture 1
        Assert-Equal "result" "error" $result.result
        Assert-Equal "backup" "1 0 False" "$($result.backup.set) $($result.backup.files) $($result.backup.complete)"
        Assert-True "indexSha256 null" ($null -eq $result.backup.indexSha256)
        Assert-Equal "manifest backup.complete" "False" "$($check.Manifest.application.checks[0].backup.complete)"
        Assert-Equal "application.status" "check_failed" $check.Manifest.application.status
        Assert-Equal "no backup-index artifact" 0 @($check.Manifest.artifacts | Where-Object { $_.role -ceq "backup-index" }).Count
        Assert-True "backup is still the file" ([System.IO.File]::Exists((Join-Path $fixture.RunDir "backup")))
    }

    # -----------------------------------------------------------------------
    # AC-601: a stale file blocks application
    # -----------------------------------------------------------------------

    Test-Case "AC-601 stale: a changed replace file gives exactly one CONFLICT: stale src/app.js and no change_context_changed for it; exit 1; no backup; result conflicts; check_failed" {
        $fixture = New-Fixture
        Write-Text (Join-Path $fixture.Target "src\app.js") "const a = 1;`r`nconst b = 5;`r`n"
        $check = Assert-ConflictCase $fixture @("stale src/app.js") "stale"
        Assert-True "no change_context_changed for src/app.js" (-not (Get-WarningLines $check).Contains("change_context_changed src/app.js"))
    }

    Test-Case "AC-601 missing: a deleted replace file gives CONFLICT: missing" {
        $fixture = New-Fixture
        Remove-Item -LiteralPath (Join-Path $fixture.Target "src\app.js") -Force
        [void](Assert-ConflictCase $fixture @("missing src/app.js") "missing")
    }

    Test-Case "AC-601 exists: a file at the create path gives CONFLICT: exists" {
        $fixture = New-Fixture
        Write-Text (Join-Path $fixture.Target "src\new.js") "x"
        [void](Assert-ConflictCase $fixture @("exists src/new.js") "exists")
    }

    Test-Case "AC-601 create_over_directory: a directory at the create path" {
        $fixture = New-Fixture
        [void][System.IO.Directory]::CreateDirectory((Join-Path $fixture.Target "src\new.js"))
        [void](Assert-ConflictCase $fixture @("create_over_directory src/new.js") "create_over_directory")
    }

    Test-Case "AC-601 change_is_directory: a directory at a change item's path (F-20)" {
        $fixture = New-Fixture
        Remove-Item -LiteralPath (Join-Path $fixture.Target "src\data.json") -Force
        [void][System.IO.Directory]::CreateDirectory((Join-Path $fixture.Target "src\data.json"))
        [void](Assert-ConflictCase $fixture @("change_is_directory src/data.json") "change_is_directory")
    }

    Test-Case "AC-601 backup_too_large: a sparse 11 MB file (SetLength) at a change item's path" {
        $fixture = New-Fixture
        $stream = New-Object System.IO.FileStream((Join-Path $fixture.Target "src\data.json"), [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
        try { $stream.SetLength(11534336) } finally { $stream.Dispose() }
        [void](Assert-ConflictCase $fixture @("backup_too_large src/data.json") "backup_too_large")
    }

    Test-Case "AC-601 path_rule: a junction on the way (src is a junction) gives path_rule/path_reparse_point for every path below it" {
        $fixture = New-Fixture
        $source = Join-Path $fixture.Target "src"
        $real = Join-Path $tempRoot ("junction-real-" + $script:fixtureIndex)
        [System.IO.Directory]::Move($source, $real)
        try { [void](New-Item -ItemType Junction -Path $source -Target $real -ErrorAction Stop) }
        catch { [System.IO.Directory]::Move($real, $source); $script:skipReason = "a junction cannot be made here"; return }
        try {
            [void](Assert-ConflictCase $fixture @("path_rule/path_reparse_point src/app.js", "path_rule/path_reparse_point src/new.js", "path_rule/path_reparse_point src/util.js", "path_rule/path_reparse_point src/data.json") "path_rule")
        }
        finally { [System.IO.Directory]::Delete($source) }
    }

    Test-Case "AC-601 a changed context file of a change item gives only WARNING: change_context_changed and exit 0 (with the backup); the protected item gives change_protected and is in protectedChanges[]" {
        $fixture = New-Fixture
        Write-Text (Join-Path $fixture.Target "src\util.js") "export const u = 2;`n"
        $check = Invoke-Check -Fixture $fixture
        Assert-Protocol $check $fixture 0
        Assert-Equal "CONFLICT lines" "" (Get-ConflictLines $check)
        Assert-Equal "WARNING lines" "WARNING: change_protected .github/workflows/ci.yml;WARNING: change_context_changed src/util.js" (Get-WarningLines $check)
        $result = Read-CheckResult $fixture 1
        Assert-Equal "protectedChanges" ".github/workflows/ci.yml" (@($result.protectedChanges) -join ";")
        Assert-True "backup complete" ($result.backup.complete -eq $true)
        Assert-Equal "C02.bin is the changed util.js" (Get-Sha (Join-Path $fixture.Target "src\util.js")) (Get-Sha (Join-Path $fixture.RunDir "backup\1\C02.bin"))
    }

    # -----------------------------------------------------------------------
    # AC-605: preconditions, integrity, approval
    # -----------------------------------------------------------------------

    Test-Case "AC-605 refusals that write nothing: an unknown run, a specify run, a failed develop run (proposal invalid), another -TargetPath, a needs_input run (exit 3, no RUN_ID line)" {
        $fixture = New-Fixture
        [void](Assert-Refusal -Fixture $fixture -ExitCode 2 -Category "invalid_arguments" -RunId "no-such-run")
        # A specify run: the develop manifest with another workflow.
        $specifyId = "spec-" + $script:fixtureIndex
        $specifyDir = Join-Path $runsDirectory $specifyId
        [void][System.IO.Directory]::CreateDirectory($specifyDir)
        $manifest = [System.IO.File]::ReadAllText($fixture.ManifestPath) | ConvertFrom-Json
        $manifest.runId = $specifyId; $manifest.workflow = "specify"
        Write-HarnessManifest -Path (Join-Path $specifyDir "manifest.json") -Manifest $manifest
        [void](Assert-Refusal -Fixture $fixture -ExitCode 2 -Category "invalid_arguments" -RunId $specifyId)
        $other = Join-Path $tempRoot ("other-target-" + $script:fixtureIndex)
        [void][System.IO.Directory]::CreateDirectory($other)
        [void](Assert-Refusal -Fixture $fixture -ExitCode 2 -Category "invalid_arguments" -TargetPath $other)

        $failed = New-Fixture -RunStatus "failed"
        $text = [System.IO.File]::ReadAllText($failed.ManifestPath).Replace('"status":  "valid"', '"status":  "invalid"')
        [System.IO.File]::WriteAllText($failed.ManifestPath, $text, $utf8NoBom)
        Assert-Equal "failed fixture proposal invalid" "invalid" ([System.IO.File]::ReadAllText($failed.ManifestPath) | ConvertFrom-Json).proposal.status
        [void](Assert-Refusal -Fixture $failed -ExitCode 2 -Category "invalid_arguments")

        $waiting = New-Fixture -RunStatus "needs_input"
        [void](Assert-Refusal -Fixture $waiting -ExitCode 3 -Category "needs_human_input")
    }

    Test-Case "AC-605 a reparse <target>\.ai-harness (a junction) is exit 2 invalid_arguments, one ERROR line, nothing written" {
        $fixture = New-Fixture
        $source = Join-Path $fixture.Target ".ai-harness"
        $real = Join-Path $tempRoot ("aiharness-real-" + $script:fixtureIndex)
        [System.IO.Directory]::Move($source, $real)
        try { [void](New-Item -ItemType Junction -Path $source -Target $real -ErrorAction Stop) }
        catch { [System.IO.Directory]::Move($real, $source); $script:skipReason = "a junction cannot be made here"; return }
        try {
            $check = Assert-Refusal -Fixture $fixture -ExitCode 2 -Category "invalid_arguments"
            Assert-True "message ($($check.Lines[0]))" $check.Lines[0].Contains("is a reparse point")
        }
        finally { [System.IO.Directory]::Delete($source) }
    }

    Test-Case "AC-605 a held lock (another thread holds the artifact mutex of target and name): exit 2 artifact_in_use, one ERROR line, nothing written" {
        $fixture = New-Fixture
        $name = Get-HarnessArtifactMutexName -TargetPath $fixture.Target -Name "demo"
        $ready = New-Object System.Threading.ManualResetEvent($false)
        $stop = New-Object System.Threading.ManualResetEvent($false)
        $holder = [powershell]::Create()
        [void]$holder.AddScript('param($n, $r, $s) $m = New-Object System.Threading.Mutex($false, $n); [void]$m.WaitOne(); [void]$r.Set(); [void]$s.WaitOne(30000); $m.ReleaseMutex(); $m.Dispose()').AddArgument($name).AddArgument($ready).AddArgument($stop)
        $handle = $holder.BeginInvoke()
        try {
            Assert-True "the holder took the mutex" $ready.WaitOne(10000)
            [void](Assert-Refusal -Fixture $fixture -ExitCode 2 -Category "artifact_in_use")
        }
        finally {
            [void]$stop.Set()
            [void]$holder.EndInvoke($handle)
            $holder.Dispose()
        }
        $after = Invoke-Check -Fixture $fixture
        Assert-Protocol $after $fixture 0
    }

    Test-Case "AC-605 -Verify refusals (exit 2 invalid_arguments, one ERROR line, nothing written): a line without |, a working directory outside the target, leading white space, a duplicate line, 11 lines, a missing working directory, a file inside the target, a file over 16 KB, invalid UTF-8; -Verify with -RestoredFrom" {
        $fixture = New-Fixture
        $bad = [ordered]@{
            "no |"                    = (New-VerifyFile "x test")
            "outside the target"      = (New-VerifyFile "../other|x")
            "leading white space"     = (New-VerifyFile " .|x")
            "duplicate line"          = (New-VerifyFile ".|x`n.|x")
            "11 lines"                = (New-VerifyFile (@(1..11 | ForEach-Object { ".|x$_" }) -join "`n"))
            "missing directory"       = (New-VerifyFile "no/such/dir|x")
            "a file as directory"     = (New-VerifyFile "README.md|x")
            "over 16 KB"              = (New-VerifyFile (".|" + ("y" * 16400)))
        }
        $inside = Join-Path $fixture.Target "verify.txt"
        $bad["inside the target"] = $inside
        $invalidUtf8 = Join-Path $tempRoot "verify\invalid-utf8.txt"
        Write-Bytes $invalidUtf8 ([byte[]](46, 124, 120, 0xC3, 0x28))
        $bad["invalid UTF-8"] = $invalidUtf8
        Write-Text $inside ".|x"
        foreach ($label in $bad.Keys) {
            [void](Assert-Refusal -Fixture $fixture -ExitCode 2 -Category "invalid_arguments" -Extra @{ Verify = $bad[$label] })
        }
        [void](Assert-Refusal -Fixture $fixture -ExitCode 2 -Category "invalid_arguments" -Extra @{ Verify = (New-VerifyFile ".|x"); RestoredFrom = "1" })
    }

    Test-Case "AC-605 -RestoredFrom 0 and a set that does not exist (5), and an incomplete set: invalid_arguments, nothing written" {
        $fixture = New-Fixture
        [void](Assert-Refusal -Fixture $fixture -ExitCode 2 -Category "invalid_arguments" -Extra @{ RestoredFrom = "0" })
        [void](Assert-Refusal -Fixture $fixture -ExitCode 2 -Category "invalid_arguments" -Extra @{ RestoredFrom = "5" })
        Write-Text (Join-Path $fixture.RunDir "backup") "not a folder"
        $failedBackup = Invoke-Check -Fixture $fixture
        Assert-Equal "failed backup exit" 2 $failedBackup.ExitCode
        [void](Assert-Refusal -Fixture $fixture -ExitCode 2 -Category "invalid_arguments" -Extra @{ RestoredFrom = "1" })
    }

    Test-Case "AC-605 integrity: proposal.json changed by one byte and files\01.txt changed by one byte are exit 2 stage_failed with a result file (result error) and no backup" {
        foreach ($file in @("proposal.json", "files\01.txt")) {
            $fixture = New-Fixture
            $path = Join-Path $fixture.RunDir ("proposal\" + $file)
            $bytes = [System.IO.File]::ReadAllBytes($path)
            $bytes[$bytes.Length - 1] = [byte](($bytes[$bytes.Length - 1] + 1) % 256)
            [System.IO.File]::WriteAllBytes($path, $bytes)
            $check = Invoke-Check -Fixture $fixture
            Assert-Protocol $check $fixture 2 "stage_failed"
            Assert-True "the message names $file ($($check.Errors[0]))" $check.Errors[0].Contains("proposal artifact changed since develop: " + [System.IO.Path]::GetFileName($file))
            $result = Read-CheckResult $fixture 1
            Assert-Equal "result" "error" $result.result
            Assert-True "no backup folder" (-not (Test-Path -LiteralPath (Join-Path $fixture.RunDir "backup")))
            Assert-Equal "application.status" "check_failed" $check.Manifest.application.status
        }
    }

    Test-Case "AC-605 F-06 a replace file held with FileShare.None: exit 2 stage_failed, result error, no backup" {
        $fixture = New-Fixture
        $held = New-Object System.IO.FileStream((Join-Path $fixture.Target "src\app.js"), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try {
            $targetBefore = Get-Listing (Join-Path $fixture.Target ".ai-harness")
            $result = @{}
            $lines = @(Invoke-HarnessCli -Command "proposal check" -Options ([ordered]@{ TargetPath = $fixture.Target; RunId = $fixture.RunId }) -Result $result 6>$null | ForEach-Object { [string]$_ })
            Assert-Equal "target .ai-harness unchanged" $targetBefore (Get-Listing (Join-Path $fixture.Target ".ai-harness"))
        }
        finally { $held.Dispose() }
        Assert-Equal "exit ($($lines -join ' | '))" 2 $result.exitCode
        Assert-True "ERROR: stage_failed" (@($lines | Where-Object { $_.StartsWith("ERROR: stage_failed: ", [System.StringComparison]::Ordinal) }).Count -eq 1)
        Assert-Equal "first line" ("RUN_ID: " + $fixture.RunId) $lines[0]
        $checkResult = Read-CheckResult $fixture 1
        Assert-Equal "result" "error" $checkResult.result
        Assert-True "no backup folder" (-not (Test-Path -LiteralPath (Join-Path $fixture.RunDir "backup")))
        Assert-Equal "app.js unchanged" ([System.BitConverter]::ToString($appBytes)) ([System.BitConverter]::ToString([System.IO.File]::ReadAllBytes((Join-Path $fixture.Target "src\app.js"))))
    }

    Test-Case "AC-605 approval: the approved spec edited after develop, an approve -Overwrite of revision 1 after develop, and the approval run folder deleted are exit 3 needs_human_input with a result file" {
        $edited = New-Fixture
        Write-Text (Join-Path $edited.Target ".ai-harness\specs\demo.md") ($specText + "Edited.`n")
        $check = Invoke-Check -Fixture $edited
        Assert-Protocol $check $edited 3 "needs_human_input"
        Assert-True "stale message ($($check.Errors[0]))" $check.Errors[0].Contains("Approval stale")
        Assert-Equal "result" "needs_input" (Read-CheckResult $edited 1).result

        $overwritten = New-Fixture -Revision1
        $approve = @{}
        [void]@(Invoke-HarnessCli -Command "approve" -Options ([ordered]@{ TargetPath = $overwritten.Target; Name = "demo"; Revision = "1"; ApprovedBy = "Owner Test"; Overwrite = $true }) -StageScripts $mockStages -Result $approve 6>$null)
        Assert-Equal "approve -Overwrite of revision 1" 0 $approve.exitCode
        $check = Invoke-Check -Fixture $overwritten
        Assert-Protocol $check $overwritten 3 "needs_human_input"
        Assert-True "changed message ($($check.Errors[0]))" $check.Errors[0].Contains("Approval changed")

        $unbound = New-Fixture
        Remove-Item -LiteralPath (Join-Path $runsDirectory $unbound.ApproveRunId) -Recurse -Force
        $check = Invoke-Check -Fixture $unbound
        Assert-Protocol $check $unbound 3 "needs_human_input"
        Assert-True "unbound message ($($check.Errors[0]))" $check.Errors[0].Contains("Approval not bound")
        Assert-Equal "application.status" "check_failed" $check.Manifest.application.status
    }

    # -----------------------------------------------------------------------
    # AC-614: a restore check confirms a rollback
    # -----------------------------------------------------------------------

    Test-Case "AC-614 restore check: after a simulated application it exits 1 with not_restored and not_removed; after the files are restored from backup\1 (and the spec is edited) it exits 0, mode restore, restoredFrom 1, no backup\2, restore_confirmed; a changed index.json is exit 2 stage_failed" {
        $fixture = New-Fixture
        $first = Invoke-Check -Fixture $fixture
        Assert-Protocol $first $fixture 0
        $target = $fixture.Target
        $setDirectory = Join-Path $fixture.RunDir "backup\1"

        # Simulated application (as Claude would write): files[] and one change item.
        Write-Bytes (Join-Path $target "src\app.js") ([System.IO.File]::ReadAllBytes((Join-Path $fixture.RunDir "proposal\files\01.txt")))
        Write-Bytes (Join-Path $target "src\new.js") ([System.IO.File]::ReadAllBytes((Join-Path $fixture.RunDir "proposal\files\02.txt")))
        Write-Text (Join-Path $target "src\util.js") "export const u = 1;`nexport const v = 2;`n"
        $check = Invoke-Check -Fixture $fixture -Extra @{ RestoredFrom = "1" }
        Assert-Protocol $check $fixture 1 "validation_failed"
        Assert-Equal "CONFLICT lines" "CONFLICT: not_restored src/app.js;CONFLICT: not_removed src/new.js;CONFLICT: not_restored src/util.js" (Get-ConflictLines $check)
        Assert-Equal "application.status" "restore_failed" $check.Manifest.application.status

        # The rollback from the backup, byte for byte, and the created file deleted.
        Copy-Item -LiteralPath (Join-Path $setDirectory "F01.bin") -Destination (Join-Path $target "src\app.js") -Force
        Copy-Item -LiteralPath (Join-Path $setDirectory "C02.bin") -Destination (Join-Path $target "src\util.js") -Force
        Remove-Item -LiteralPath (Join-Path $target "src\new.js") -Force
        Write-Text (Join-Path $target ".ai-harness\specs\demo.md") ($specText + "Edited after the application.`n")
        $check = Invoke-Check -Fixture $fixture -Extra @{ RestoredFrom = "1" }
        Assert-Protocol $check $fixture 0
        Assert-Equal "lines" ("RUN_ID: " + $fixture.RunId + ";MANIFEST: " + $fixture.ManifestPath) ($check.Lines -join ";")
        $result = Read-CheckResult $fixture 3
        Assert-Equal "mode" "restore" $result.mode
        Assert-Equal "restoredFrom" 1 $result.restoredFrom
        Assert-Equal "result" "passed" $result.result
        Assert-Equal "verify[]" 0 @($result.verify).Count
        Assert-True "backup null" ($null -eq $result.backup)
        Assert-True "no backup\2" (-not (Test-Path -LiteralPath (Join-Path $fixture.RunDir "backup\2")))
        Assert-Equal "application.status" "restore_confirmed" $check.Manifest.application.status
        Assert-Equal "checks" "1 apply passed;2 restore conflicts;3 restore passed" (@($check.Manifest.application.checks | ForEach-Object { "$($_.attempt) $($_.mode) $($_.result)" }) -join ";")
        Assert-Equal "restoredFrom in the manifest" "1" "$($check.Manifest.application.checks[2].restoredFrom)"

        $indexPath = Join-Path $setDirectory "index.json"
        $bytes = [System.IO.File]::ReadAllBytes($indexPath)
        $bytes[0] = [byte]32
        [System.IO.File]::WriteAllBytes($indexPath, $bytes)
        $check = Invoke-Check -Fixture $fixture -Extra @{ RestoredFrom = "1" }
        Assert-Protocol $check $fixture 2 "stage_failed"
        Assert-True "index message ($($check.Errors[0]))" $check.Errors[0].Contains("backup index changed")
    }

    # -----------------------------------------------------------------------
    # AC-603 (check part): status, list and stages after a check; harness.ps1 end to end
    # -----------------------------------------------------------------------

    Test-Case "AC-603 status, list and stages after a check leave the target byte-identical" {
        $fixture = New-Fixture
        $check = Invoke-Check -Fixture $fixture
        Assert-Protocol $check $fixture 0
        $before = Get-Listing $fixture.Target
        foreach ($call in @(@{ Command = "status"; Options = [ordered]@{ RunId = $fixture.RunId; Json = $true } }, @{ Command = "list"; Options = [ordered]@{ Json = $true } }, @{ Command = "stages"; Options = [ordered]@{} })) {
            $result = @{}
            [void]@(Invoke-HarnessCli -Command $call.Command -Options $call.Options -Result $result)
            Assert-Equal "$($call.Command) exit" 0 $result.exitCode
        }
        Assert-Equal "target unchanged" $before (Get-Listing $fixture.Target)
    }

    Test-Case "AC-610 harness.ps1 as a child process: 'proposal check -TargetPath <t> -RunId <id>' (two tokens through `$args) prints RUN_ID first and MANIFEST last, exit 0; 'proposal' alone exits 2 with one ERROR line" {
        $fixture = New-Fixture
        $script = Join-Path $harnessRoot "scripts\harness.ps1"
        $before = Get-Listing $fixture.Target
        $ErrorActionPreference = "Continue"
        try {
            $raw = @(& $powerShellExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script proposal check -TargetPath $fixture.Target -RunId $fixture.RunId 2>&1)
            $exitCode = $LASTEXITCODE
            $rawAlone = @(& $powerShellExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script proposal 2>&1)
            $exitAlone = $LASTEXITCODE
        }
        finally { $ErrorActionPreference = "Stop" }
        $lines = @($raw | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ })
        Assert-Equal "exit ($($lines -join ' | '))" 0 $exitCode
        Assert-Equal "first line" ("RUN_ID: " + $fixture.RunId) $lines[0]
        Assert-Equal "last line" ("MANIFEST: " + $fixture.ManifestPath) $lines[$lines.Count - 1]
        Assert-Equal "target unchanged" $before (Get-Listing $fixture.Target)
        $alone = @($rawAlone | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ })
        Assert-Equal "'proposal' alone exit" 2 $exitAlone
        Assert-Equal "'proposal' alone lines" 1 $alone.Count
        Assert-True "'proposal' alone ERROR ($($alone[0]))" $alone[0].StartsWith("ERROR: invalid_arguments: ", [System.StringComparison]::Ordinal)
    }
}
catch {
    $script:failed++
    Write-Host "[FAIL] suite setup or an unexpected error: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "       $($_.ScriptStackTrace)" -ForegroundColor Red
}
finally {
    $env:Path = $originalPath
    $env:AI_HARNESS_RUN_ID = $originalRunId
    if (Test-Path -LiteralPath $tempRoot) {
        try { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction Stop }
        catch { Write-Host "Could not remove the temporary folder $tempRoot : $($_.Exception.Message)" -ForegroundColor Yellow }
    }
}

Write-Host ""
Write-Host "======================================" -ForegroundColor Cyan
Write-Host "              TEST SUMMARY" -ForegroundColor Cyan
Write-Host "======================================" -ForegroundColor Cyan
Write-Host "Passed: $script:passed"
Write-Host "Failed: $script:failed"
if ($script:skipped.Count -gt 0) {
    Write-Host "Skipped: $($script:skipped.Count) (NOT verified)" -ForegroundColor Yellow
    foreach ($name in $script:skipped) { Write-Host "  SKIP: $name" -ForegroundColor Yellow }
}
Write-Host ""
if ($script:failed -eq 0 -and $script:passed -gt 0) {
    if ($script:skipped.Count -gt 0) { Write-Host "STATUS: PASS WITH SKIPS" -ForegroundColor Yellow }
    else { Write-Host "STATUS: PASS" -ForegroundColor Green }
    exit 0
}
Write-Host "STATUS: FAIL" -ForegroundColor Red
exit 1
