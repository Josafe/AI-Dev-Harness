<#
.SYNOPSIS
    Offline suite for the repository context commands (Phase 3 work package B8: AC-319 and
    AC-320, the B8 half of AC-321; FR-313 with scan, context and -Include).

.DESCRIPTION
    One temporary harness from the engine fake host (tests\lib\engine-fake-host.ps1, its
    four guards) with harness.ps1, validate-spec.ps1, the manifest schema and the real
    scan-repository.ps1 and build-context.ps1 added. Four parts:
      - scan-repository.ps1 itself: a top-level .ai-harness\ is left out; for a tree without
        it the output equals the output of the frozen phase2-calibrated script (a fixture
        copy of it) byte for byte after scannedAtUtc and rootPath are replaced; a target
        that equals or contains the harness root is refused, runs\ is never scanned;
      - the CLI in process (Invoke-HarnessCli with mock agent stages and recording scan and
        context mocks that run the REAL scripts): 'scan' and 'context' alone leave scan.json
        (and context.txt) in the run directory, write only under runs\<id>\ and never take
        the artifact lock; 'specify -Include' takes the lock, then scan, then context, then
        the agent stages (the recorded order), with -ContextFile and contextSha256 on every
        agent stage and the hashes of the files in the manifest;
      - every rejection of AC-320 exits 2 context_invalid with stage 'context' failed, later
        stages skipped and no agent stage called, for specify and for context;
      - harness.ps1 with the real scripts in the engine fake host: each request holds the
        file text; a rejected include sends no request at all.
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
        (Join-Path $scriptsDirectory "scan-repository.ps1"),
        (Join-Path $scriptsDirectory "build-context.ps1"),
        (Join-Path $scriptsDirectory "lib\run-manifest.schema.json"),
        (Join-Path $fixturesDirectory "minimal-valid-spec.md"),
        (Join-Path $fixturesDirectory "scan-repository-phase2-calibrated.ps1"),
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

    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "harness.ps1") -Destination (Join-Path $harnessRoot "scripts\harness.ps1")
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "validate-spec.ps1") -Destination (Join-Path $harnessRoot "scripts\validate-spec.ps1")
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "scan-repository.ps1") -Destination (Join-Path $harnessRoot "scripts\scan-repository.ps1")
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "build-context.ps1") -Destination (Join-Path $harnessRoot "scripts\build-context.ps1")
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "lib\run-manifest.schema.json") -Destination (Join-Path $harnessRoot "scripts\lib\run-manifest.schema.json")

    $binDirectory = Join-Path $tempRoot "bin"
    [void][System.IO.Directory]::CreateDirectory($binDirectory)
    $env:Path = $binDirectory

    . (Join-Path $harnessRoot "scripts\lib\cli.ps1")

    $baseConfig = New-V2Config
    [System.IO.File]::WriteAllText($harnessConfig, $baseConfig, $utf8NoBom)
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
    $script:caseIndex = 0

    # The artifact lock, observed: every call is counted and recorded in the stage record
    # file ("lock|Name=<name>") so the order against the stage calls is visible. The real
    # function still runs.
    $script:enterLockOriginal = ${function:Enter-HarnessArtifactLock}
    $script:lockCalls = 0
    function Enter-HarnessArtifactLock {
        param([Parameter(Mandatory = $true)][string]$TargetPath, [Parameter(Mandatory = $true)][string]$Name)
        $script:lockCalls++
        if (-not [string]::IsNullOrWhiteSpace($env:AI_HARNESS_TEST_RECORD_FILE)) {
            [System.IO.File]::AppendAllText($env:AI_HARNESS_TEST_RECORD_FILE, "lock|Name=$Name`r`n", $utf8NoBom)
        }
        return (& $script:enterLockOriginal -TargetPath $TargetPath -Name $Name)
    }

    # -----------------------------------------------------------------------
    # Helpers
    # -----------------------------------------------------------------------

    function Get-Sha {
        param([string]$Path)
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    function Write-Bytes {
        param([string]$Path, [string]$Text)
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text, $utf8NoBom)
    }

    # A target repository with a fixed set of files (every file is created below the target).
    function New-IncludeTarget {
        param([switch]$Junction)
        $script:caseIndex++
        $path = Join-Path $tempRoot ("targets\t" + $script:caseIndex)
        [void][System.IO.Directory]::CreateDirectory($path)
        Write-Bytes (Join-Path $path "a.md") "# Alpha`r`nALPHA-FILE-TEXT first file.`r`n"
        Write-Bytes (Join-Path $path "b.md") "# Beta`r`nBETA-FILE-TEXT second file.`r`n"
        Write-Bytes (Join-Path $path "sub\c.txt") "gamma text GAMMA-FILE-TEXT`r`n"
        Write-Bytes (Join-Path $path "big.txt") ("x" * 20001)
        Write-Bytes (Join-Path $path "nine1.md") ("1" * 9000)
        Write-Bytes (Join-Path $path "nine2.md") ("2" * 9000)
        Write-Bytes (Join-Path $path "nine3.md") ("3" * 9000)
        Write-Bytes (Join-Path $path "data.bin") "binary-ish"
        Write-Bytes (Join-Path $path "x,y.md") "a file whose name has a comma`r`n"
        Write-Bytes (Join-Path $path ".env") "SECRET=1`r`n"
        Write-Bytes (Join-Path $path "server.pem") "-----BEGIN CERTIFICATE-----`r`n"
        Write-Bytes (Join-Path $path ".ai-harness\specs\s.md") "an earlier output`r`n"
        if ($Junction) {
            $outside = Join-Path $tempRoot ("junction-target-" + $script:caseIndex)
            Write-Bytes (Join-Path $outside "x.md") "reachable through the junction`r`n"
            try { [void](New-Item -ItemType Junction -Path (Join-Path $path "link") -Target $outside -ErrorAction Stop) }
            catch { return $null }
            if (-not (Test-Path -LiteralPath (Join-Path $path "link\x.md"))) { return $null }
        }
        return $path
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

    function Get-RecordOrder {
        param($Run)
        return (@($Run.Record | ForEach-Object { $_.Split('|')[0] }) -join " ")
    }

    function Add-ManifestFields {
        param($Run)
        $Run | Add-Member -NotePropertyName ManifestText -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName Manifest -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName RunId -NotePropertyValue $null
        $Run | Add-Member -NotePropertyName RunPath -NotePropertyValue $null
        $lines = @($Run.Lines)
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal)) {
            $path = $lines[$lines.Count - 1].Substring(10)
            if ([System.IO.File]::Exists($path)) {
                $Run.ManifestText = [System.IO.File]::ReadAllText($path)
                $Run.Manifest = $Run.ManifestText | ConvertFrom-Json
            }
        }
        $first = @($lines | Where-Object { $_.StartsWith("RUN_ID: ", [System.StringComparison]::Ordinal) })
        if ($first.Count -gt 0) {
            $Run.RunId = $first[0].Substring(8)
            $Run.RunPath = Join-Path $runsDirectory $Run.RunId
        }
    }

    # One command in process. The command runs against the recorded mock stages.
    function Invoke-Cmd {
        param(
            [Parameter(Mandatory = $true)][string]$Command,
            [Parameter(Mandatory = $true)][string]$Target,
            [hashtable]$Options = @{},
            [string]$Scenario = "reviewer=pass"
        )
        if (Test-Path -LiteralPath $recordFile) { Remove-Item -LiteralPath $recordFile -Force }
        $env:AI_HARNESS_TEST_RECORD_FILE = $recordFile
        $env:AI_HARNESS_TEST_SCENARIO = $Scenario
        Remove-Item Env:\AI_HARNESS_TEST_TELEMETRY_FILE -ErrorAction SilentlyContinue
        Remove-Item Env:\AI_HARNESS_TEST_SNAPSHOT_DIR -ErrorAction SilentlyContinue
        $merged = [ordered]@{ TargetPath = $Target }
        if ($Command -ceq "specify") { $merged["Name"] = "demo"; $merged["Task"] = $task }
        foreach ($key in $Options.Keys) { $merged[$key] = $Options[$key] }
        $script:lockCalls = 0
        $result = @{}
        $lines = @(Invoke-HarnessCli -Command $Command -Options $merged -StageScripts $cliStages -Result $result 6>$null 3>$null)
        $run = [pscustomobject]@{ ExitCode = $result.exitCode; Lines = @($lines | ForEach-Object { [string]$_ }); Record = @(Read-RecordLines); LockCalls = $script:lockCalls }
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

    function Get-StageSummary {
        param($Manifest)
        return (@($Manifest.stages | ForEach-Object { "$($_.id)/$($_.attempt)/$($_.status)" }) -join " ")
    }

    function Same-Path {
        param([string]$Expected, [string]$Actual)
        Assert-Equal "path" $Expected.ToLowerInvariant() $Actual.ToLowerInvariant()
    }

    # A sorted "relative path|sha256" listing of every file below a folder (junctions in the
    # folder are not followed: the cases that listen to a tree never create one).
    function Get-TreeListing {
        param([string]$Path, [string[]]$SkipTopLevel = @())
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

    function Get-RunFiles {
        param([string]$RunPath)
        $prefix = $RunPath.TrimEnd('\') + '\'
        $names = @(Get-ChildItem -LiteralPath $RunPath -Recurse -Force -File | ForEach-Object { $_.FullName.Substring($prefix.Length) })
        [Array]::Sort($names, [System.StringComparer]::Ordinal)
        return ($names -join " ")
    }

    # -----------------------------------------------------------------------
    # Part 1: scan-repository.ps1 (FR-313, AC-320)
    # -----------------------------------------------------------------------

    Write-Host ""
    Write-Host "=== AC-320: scan-repository.ps1 leaves .ai-harness\ out and keeps the phase2-calibrated output ===" -ForegroundColor Cyan

    $scanScript = Join-Path $scriptsDirectory "scan-repository.ps1"
    $frozenScanScript = Join-Path $fixturesDirectory "scan-repository-phase2-calibrated.ps1"

    # Output of one scanner run with rootPath and scannedAtUtc replaced by placeholders.
    function Invoke-Scanner {
        param([string]$Script, [string]$RootPath, [string]$OutputFile)
        & $Script -RootPath $RootPath -OutputFile $OutputFile 6>$null | Out-Null
        $text = [System.IO.File]::ReadAllText($OutputFile, $utf8NoBom)
        $text = [regex]::Replace($text, '("rootPath":\s*)"[^"]*"', '$1"<ROOT>"')
        $text = [regex]::Replace($text, '("scannedAtUtc":\s*)"[^"]*"', '$1"<TIME>"')
        return $text
    }

    function New-ScanTree {
        param([string]$Name, [switch]$WithHarnessFolder)
        $path = Join-Path $tempRoot ("scantrees\" + $Name)
        [void][System.IO.Directory]::CreateDirectory($path)
        Write-Bytes (Join-Path $path "README.md") "# Demo`r`n"
        Write-Bytes (Join-Path $path "src\app.ts") "export const a = 1;`n"
        Write-Bytes (Join-Path $path "docs\guide.md") "guide`r`n"
        Write-Bytes (Join-Path $path ".gitignore") "node_modules/`n"
        Write-Bytes (Join-Path $path "node_modules\dep\index.js") "x"
        Write-Bytes (Join-Path $path "logs\old.txt") "old"
        Write-Bytes (Join-Path $path ".env") "SECRET=1"
        Write-Bytes (Join-Path $path "empty.txt") ""
        [void][System.IO.Directory]::CreateDirectory((Join-Path $path "emptydir"))
        if ($WithHarnessFolder) {
            Write-Bytes (Join-Path $path ".ai-harness\specs\demo.md") "# Spec`r`n"
            Write-Bytes (Join-Path $path ".AI-HARNESS\notes\n.md") "# Notes`r`n"
        }
        return $path
    }

    Test-Case "AC-320 a tree with a top-level .ai-harness\ (any case of the name): the scan lists none of its files and counts none of its folders; the same tree without it gives the same output" {
        $plain = New-ScanTree "plain"
        $withHarness = New-ScanTree "with-harness" -WithHarnessFolder
        $outputs = Join-Path $tempRoot "scan-outputs"
        [void][System.IO.Directory]::CreateDirectory($outputs)
        $expected = Invoke-Scanner $scanScript $plain (Join-Path $outputs "plain.json")
        $actual = Invoke-Scanner $scanScript $withHarness (Join-Path $outputs "with-harness.json")
        Assert-True "no .ai-harness path in the output" (-not $actual.ToLowerInvariant().Contains(".ai-harness"))
        if (-not [string]::Equals($actual, $expected, [System.StringComparison]::Ordinal)) { throw "the scan of the tree with .ai-harness\ differs from the scan of the tree without it" }
        $scan = $actual | ConvertFrom-Json
        $listed = [string[]]@($scan.files | ForEach-Object { $_.relativePath })
        [Array]::Sort($listed, [System.StringComparer]::Ordinal)
        Assert-Equal "files" ".gitignore README.md docs/guide.md empty.txt src/app.ts" ($listed -join " ")
        Assert-Equal "directories scanned" 4 $scan.summary.directoriesScanned
        # the frozen script lists the folder: the case can fail
        $frozenOutput = Invoke-Scanner $frozenScanScript $withHarness (Join-Path $outputs "frozen-with-harness.json")
        Assert-True "the phase2-calibrated script does list .ai-harness\" ($frozenOutput.ToLowerInvariant().Contains(".ai-harness"))
    }

    Test-Case "AC-320 only the top-level folder is left out: a nested .ai-harness\ folder is still scanned" {
        $path = New-ScanTree "nested"
        Write-Bytes (Join-Path $path "docs\.ai-harness\inner.md") "inner`r`n"
        $scan = (Invoke-Scanner $scanScript $path (Join-Path $tempRoot "scan-outputs\nested.json")) | ConvertFrom-Json
        Assert-True "the nested file is listed" (@($scan.files | Where-Object { $_.relativePath -ceq "docs/.ai-harness/inner.md" }).Count -eq 1)
    }

    Test-Case "AC-320 for a tree without .ai-harness\ the output equals the output of the phase2-calibrated script byte for byte (scannedAtUtc and rootPath replaced)" {
        $path = New-ScanTree "frozen"
        $outputs = Join-Path $tempRoot "scan-outputs"
        [void][System.IO.Directory]::CreateDirectory($outputs)
        $frozen = Invoke-Scanner $frozenScanScript $path (Join-Path $outputs "frozen.json")
        $current = Invoke-Scanner $scanScript $path (Join-Path $outputs "current.json")
        Assert-True "the placeholders are in place" ($frozen.Contains('"<ROOT>"') -and $frozen.Contains('"<TIME>"'))
        if (-not [string]::Equals($current, $frozen, [System.StringComparison]::Ordinal)) { throw "the output differs from the frozen output (lengths $($current.Length) and $($frozen.Length))" }
        $scan = $current | ConvertFrom-Json
        Assert-Equal "filesScanned" 5 $scan.summary.filesScanned
        Assert-Equal "totalSizeBytes" 49 $scan.summary.totalSizeBytes
    }

    # A copy of the scanner in a harness-shaped folder: <fake>\scripts\scan-repository.ps1.
    $fakeHarness = Join-Path $tempRoot "fake-harness"
    [void][System.IO.Directory]::CreateDirectory((Join-Path $fakeHarness "scripts"))
    [void][System.IO.Directory]::CreateDirectory((Join-Path $fakeHarness "runs\r1"))
    Write-Bytes (Join-Path $fakeHarness "runs\r1\manifest.json") "{}"
    Copy-Item -LiteralPath $scanScript -Destination (Join-Path $fakeHarness "scripts\scan-repository.ps1")
    # Phase 8 FR-804: the scanner takes its lists from lib\file-policy.ps1 beside it.
    [void][System.IO.Directory]::CreateDirectory((Join-Path $fakeHarness "scripts\lib"))
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "lib\file-policy.ps1") -Destination (Join-Path $fakeHarness "scripts\lib\file-policy.ps1")
    $fakeScanner = Join-Path $fakeHarness "scripts\scan-repository.ps1"

    function Invoke-FakeScan {
        param([string]$RootPath)
        $output = Join-Path $tempRoot ("scan-outputs\fake-" + [guid]::NewGuid().ToString("N").Substring(0, 8) + ".json")
        [void][System.IO.Directory]::CreateDirectory((Join-Path $tempRoot "scan-outputs"))
        $threw = $false
        $text = ""
        try { & $fakeScanner -RootPath $RootPath -OutputFile $output 6>$null | Out-Null }
        catch { $threw = $true; $text = "$_" }
        return [pscustomobject]@{ Threw = $threw; Text = $text; Output = $output; Written = (Test-Path -LiteralPath $output) }
    }

    Test-Case "AC-320 a target that equals the harness root, or contains it, is refused before anything is written; runs\ is never scanned" {
        $equal = Invoke-FakeScan $fakeHarness
        Assert-True "the harness root is refused" $equal.Threw
        Assert-True "the message names the harness root" ($equal.Text.Contains("harness root"))
        Assert-True "no output file" (-not $equal.Written)
        foreach ($spelling in @(($fakeHarness + "\"), $fakeHarness.ToUpperInvariant(), (Join-Path $fakeHarness "scripts\..\"))) {
            $again = Invoke-FakeScan $spelling
            Assert-True "'$spelling' is refused" $again.Threw
            Assert-True "'$spelling': no output file" (-not $again.Written)
        }
        $parent = Invoke-FakeScan $tempRoot
        Assert-True "the parent of the harness root is refused" $parent.Threw
        Assert-True "the parent: no output file" (-not $parent.Written)
    }

    # B9 (B8 leftover a): an 8.3 spelling of the target, or of the scanner's own folder,
    # does not get past the harness-root rule. Where the volume has no 8.3 names the case
    # reports a skip (a NOTE) and passes without asserting.
    function Get-ShortPathOrNull {
        param([string]$Path)
        $short = $null
        try { $short = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($Path).ShortPath } catch { $short = $null }
        if ([string]::IsNullOrEmpty($short) -or $short -ceq $Path) { return $null }
        return $short
    }

    Test-Case "AC-320 (B9) a short (8.3) spelling of the target that equals or contains the harness root, or of the scanner's own folder, is refused like the long spelling; skipped where the volume has no 8.3 names" {
        $container = Join-Path $tempRoot "container-with-a-long-name"
        $innerHarness = Join-Path $container "inner-harness-with-a-long-name"
        [void][System.IO.Directory]::CreateDirectory((Join-Path $innerHarness "scripts"))
        Copy-Item -LiteralPath $scanScript -Destination (Join-Path $innerHarness "scripts\scan-repository.ps1")
        [void][System.IO.Directory]::CreateDirectory((Join-Path $innerHarness "scripts\lib"))
        Copy-Item -LiteralPath (Join-Path $scriptsDirectory "lib\file-policy.ps1") -Destination (Join-Path $innerHarness "scripts\lib\file-policy.ps1")
        $innerScanner = Join-Path $innerHarness "scripts\scan-repository.ps1"
        $shortInner = Get-ShortPathOrNull $innerHarness
        $shortContainer = Get-ShortPathOrNull $container
        if ($null -eq $shortInner -or $null -eq $shortContainer) {
            Write-Host "       [SKIP] 8.3 names are not available on this volume: the short spelling was not exercised" -ForegroundColor Yellow
            return
        }
        $scannerThrew = {
            param([string]$Script, [string]$Root)
            $output = Join-Path $tempRoot ("scan-outputs\short-" + [guid]::NewGuid().ToString("N").Substring(0, 8) + ".json")
            [void][System.IO.Directory]::CreateDirectory((Join-Path $tempRoot "scan-outputs"))
            $threw = $false
            $text = ""
            try { & $Script -RootPath $Root -OutputFile $output 6>$null | Out-Null }
            catch { $threw = $true; $text = "$_" }
            return [pscustomobject]@{ Threw = $threw; Text = $text; Written = (Test-Path -LiteralPath $output) }
        }
        $longEqual = & $scannerThrew $innerScanner $innerHarness
        Assert-True "the long spelling of the harness root is refused" $longEqual.Threw
        $equal = & $scannerThrew $innerScanner $shortInner
        Assert-True "the short spelling of the harness root is refused" $equal.Threw
        Assert-True "the short spelling: the message names the harness root" ($equal.Text.Contains("harness root"))
        Assert-True "the short spelling: no output file" (-not $equal.Written)
        $parent = & $scannerThrew $innerScanner $shortContainer
        Assert-True "the short spelling of a folder that contains the harness root is refused" $parent.Threw
        Assert-True "the short parent: no output file" (-not $parent.Written)
        $shortScripts = Get-ShortPathOrNull (Join-Path $innerHarness "scripts")
        if ($null -ne $shortScripts) {
            $viaShortScript = & $scannerThrew (Join-Path $shortScripts "scan-repository.ps1") $innerHarness
            Assert-True "the scanner started from its short folder spelling refuses the long spelling of the harness root" $viaShortScript.Threw
        }
        $inside = & $scannerThrew $innerScanner (Join-Path $shortInner "scripts")
        Assert-True "a short spelling of a folder inside the harness root is still scanned" (-not $inside.Threw)
    }

    Test-Case "AC-320 a folder inside the harness root, or beside it, is not refused by the harness-root rule (only an equal or a containing target is)" {
        $inside = Invoke-FakeScan (Join-Path $fakeHarness "scripts")
        Assert-True "the scripts folder of the harness is scanned" (-not $inside.Threw)
        $beside = Invoke-FakeScan (Join-Path $tempRoot "scantrees\plain")
        Assert-True "a sibling folder is scanned" (-not $beside.Threw)
        $scan = [System.IO.File]::ReadAllText($beside.Output, $utf8NoBom) | ConvertFrom-Json
        Assert-True "the sibling scan lists README.md" (@($scan.files | Where-Object { $_.relativePath -ceq "README.md" }).Count -eq 1)
    }

    # -----------------------------------------------------------------------
    # Part 2: scan and context alone; specify -Include
    # -----------------------------------------------------------------------

    Write-Host ""
    Write-Host "=== AC-319 / FR-313: scan and context write only under runs\<id>\ and never take the artifact lock ===" -ForegroundColor Cyan

    Test-Case "AC-319 scan alone: exit 0, stage scan succeeded, scan.json in the run directory with the files of the target (without .ai-harness\), no context.txt, no lock, the target and the rest of the harness root unchanged" {
        $target = New-IncludeTarget
        $targetBefore = Get-TreeListing $target
        $harnessBefore = Get-TreeListing $harnessRoot -SkipTopLevel @("runs")
        $run = Invoke-Cmd "scan" -Target $target
        Assert-Protocol $run 0
        Assert-Equal "lock calls" 0 $run.LockCalls
        Assert-Equal "stage calls" "scan" (Get-RecordOrder $run)
        Assert-Equal "workflow" "scan" $run.Manifest.workflow
        Assert-Equal "stages" "scan/1/succeeded" (Get-StageSummary $run.Manifest)
        Assert-Equal "scan kind" "deterministic" (Get-Stage $run.Manifest "scan").kind
        Assert-True "scan exit code is null (no exit code)" ($null -eq (Get-Stage $run.Manifest "scan").exitCode)
        Assert-True "manifest.context is null" ($null -eq $run.Manifest.context)
        Assert-Equal "run files" ".claim inputs\scan.json manifest.json" (Get-RunFiles $run.RunPath)
        $call = @(Get-RecordsOf $run "scan")[0]
        Same-Path $target $call.RootPath
        Same-Path (Join-Path $run.RunPath "inputs\scan.json") $call.OutputFile
        $scan = [System.IO.File]::ReadAllText((Join-Path $run.RunPath "inputs\scan.json"), $utf8NoBom) | ConvertFrom-Json
        Assert-Equal "scan root" $target.ToLowerInvariant() ([string]$scan.rootPath).ToLowerInvariant()
        $paths = @($scan.files | ForEach-Object { $_.relativePath })
        Assert-True "a.md is in the scan" ($paths -ccontains "a.md")
        Assert-True "sub/c.txt is in the scan" ($paths -ccontains "sub/c.txt")
        Assert-True "no .ai-harness file in the scan" (@($paths | Where-Object { $_.ToLowerInvariant().StartsWith(".ai-harness") }).Count -eq 0)
        Assert-True "the stage output hash is the file hash" ((Get-Stage $run.Manifest "scan").output.sha256 -ceq (Get-Sha (Join-Path $run.RunPath "inputs\scan.json")))
        Assert-Equal "target unchanged" $targetBefore (Get-TreeListing $target)
        Assert-Equal "harness root unchanged outside runs\" $harnessBefore (Get-TreeListing $harnessRoot -SkipTopLevel @("runs"))
    }

    Test-Case "AC-319 context alone: exit 0, stages scan then context succeeded, scan.json and context.txt in the run directory, hashes equal Get-FileHash, files in the manifest, no lock, nothing written outside runs\<id>\" {
        $target = New-IncludeTarget
        $targetBefore = Get-TreeListing $target
        $harnessBefore = Get-TreeListing $harnessRoot -SkipTopLevel @("runs")
        $run = Invoke-Cmd "context" -Target $target -Options @{ Include = "a.md,sub/c.txt" }
        Assert-Protocol $run 0
        Assert-Equal "lock calls" 0 $run.LockCalls
        Assert-Equal "stage calls in order" "scan context" (Get-RecordOrder $run)
        Assert-Equal "stages" "scan/1/succeeded context/1/succeeded" (Get-StageSummary $run.Manifest)
        Assert-Equal "run files" ".claim inputs\context.txt inputs\scan.json manifest.json" (Get-RunFiles $run.RunPath)
        $contextPath = Join-Path $run.RunPath "inputs\context.txt"
        $call = @(Get-RecordsOf $run "context")[0]
        Same-Path (Join-Path $run.RunPath "inputs\scan.json") $call.ManifestFile
        Same-Path $contextPath $call.OutputFile
        Assert-Equal "include argument" "a.md,sub/c.txt" $call.Include
        Assert-True "default limits: no MaxTotalChars" (-not $call.ContainsKey("MaxTotalChars"))
        Assert-True "default limits: no MaxFileBytes" (-not $call.ContainsKey("MaxFileBytes"))
        Assert-Equal "context.file" "inputs\context.txt" $run.Manifest.context.file
        Assert-Equal "context.sha256" (Get-Sha $contextPath) $run.Manifest.context.sha256
        Assert-Equal "context.chars" ([System.IO.File]::ReadAllText($contextPath, $utf8NoBom)).Length $run.Manifest.context.chars
        Assert-Equal "request.include" "a.md,sub/c.txt" (@($run.Manifest.request.include) -join ",")
        $files = @($run.Manifest.context.files)
        Assert-Equal "files" 2 $files.Count
        Assert-Equal "file 0 path" "a.md" $files[0].path
        Assert-Equal "file 0 sha256" (Get-Sha (Join-Path $target "a.md")) $files[0].sha256
        Assert-Equal "file 0 sizeBytes" (Get-Item -LiteralPath (Join-Path $target "a.md")).Length $files[0].sizeBytes
        Assert-Equal "file 1 path" "sub/c.txt" $files[1].path
        Assert-Equal "file 1 sha256" (Get-Sha (Join-Path $target "sub\c.txt")) $files[1].sha256
        Assert-Equal "file 1 sizeBytes" (Get-Item -LiteralPath (Join-Path $target "sub\c.txt")).Length $files[1].sizeBytes
        $contextText = [System.IO.File]::ReadAllText($contextPath, $utf8NoBom)
        Assert-True "the context holds the first file" ($contextText.Contains("ALPHA-FILE-TEXT"))
        Assert-True "the context holds the second file" ($contextText.Contains("GAMMA-FILE-TEXT"))
        Assert-True "the context holds no other file" (-not $contextText.Contains("BETA-FILE-TEXT"))
        foreach ($stage in @($run.Manifest.stages)) { Assert-True "$($stage.id) is not an agent stage: no contextSha256" ($null -eq $stage.contextSha256) }
        Assert-Equal "target unchanged" $targetBefore (Get-TreeListing $target)
        Assert-Equal "harness root unchanged outside runs\" $harnessBefore (Get-TreeListing $harnessRoot -SkipTopLevel @("runs"))
    }

    Test-Case "RN-11 static: no function of scan, context or the include stages names the artifact lock; the lock is entered only by the specify and single-run functions" {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $scriptsDirectory "lib\cli.ps1"), [ref]$tokens, [ref]$parseErrors)
        Assert-Equal "parse errors" 0 @($parseErrors).Count
        foreach ($name in @("Invoke-HarnessCommandScan", "Invoke-HarnessCommandContext", "Invoke-HarnessCliScanCommand", "Invoke-HarnessCliScanRun", "Invoke-HarnessCliIncludeStages", "Stop-HarnessCliStageRun", "Get-HarnessCliIncludeEntries")) {
            $function = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name }, $true))
            Assert-Equal "$name defined once" 1 $function.Count
            Assert-True "$name does not reference the artifact lock" ($function[0].Extent.Text.IndexOf("ArtifactLock", [System.StringComparison]::Ordinal) -lt 0)
        }
        $enters = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -ceq "Enter-HarnessArtifactLock" }, $true))
        Assert-Equal "Enter calls (Phase 6 FR-611: proposal check and record add one each)" 6 $enters.Count
    }

    Write-Host ""
    Write-Host "=== AC-319: specify -Include runs scan and context after the lock and before any agent stage ===" -ForegroundColor Cyan

    Test-Case "AC-319 specify -Include a.md,b.md with one FAIL review: the recorded order is lock, scan, context, runner, validator, reviewer, reviser, validator, reviewer; every agent stage gets -ContextFile runs\<id>\inputs\context.txt and contextSha256; the hashes equal Get-FileHash" {
        $target = New-IncludeTarget
        $run = Invoke-Cmd "specify" -Target $target -Options @{ Include = "a.md,b.md" } -Scenario "reviewer=fail,pass"
        Assert-Protocol $run 0
        Assert-Equal "lock calls" 1 $run.LockCalls
        Assert-Equal "recorded order" "lock scan context runner validator reviewer reviser validator reviewer" (Get-RecordOrder $run)
        Assert-Equal "stages" "scan/1/succeeded context/1/succeeded spec-generate/1/succeeded spec-validate/1/succeeded spec-review/1/succeeded spec-revise/1/succeeded revised-validate/1/succeeded spec-review/2/succeeded" (Get-StageSummary $run.Manifest)
        $contextPath = Join-Path $run.RunPath "inputs\context.txt"
        Assert-True "inputs\context.txt exists" ([System.IO.File]::Exists($contextPath))
        Assert-True "inputs\scan.json exists" ([System.IO.File]::Exists((Join-Path $run.RunPath "inputs\scan.json")))
        foreach ($stage in @("runner", "reviewer", "reviser")) {
            $calls = @(Get-RecordsOf $run $stage)
            $count = 1
            if ($stage -ceq "reviewer") { $count = 2 }
            Assert-Equal "$stage calls" $count $calls.Count
            foreach ($call in $calls) {
                Assert-True "$stage got -ContextFile" ($call.ContainsKey("ContextFile"))
                Same-Path $contextPath $call.ContextFile
            }
        }
        foreach ($call in @(Get-RecordsOf $run "validator")) { Assert-True "the validator got no -ContextFile" (-not $call.ContainsKey("ContextFile")) }
        $sha = Get-Sha $contextPath
        Assert-Equal "context.sha256" $sha $run.Manifest.context.sha256
        Assert-Equal "context.file" "inputs\context.txt" $run.Manifest.context.file
        Assert-Equal "request.include" "a.md,b.md" (@($run.Manifest.request.include) -join ",")
        $files = @($run.Manifest.context.files)
        Assert-Equal "file paths" "a.md b.md" (@($files | ForEach-Object { $_.path }) -join " ")
        foreach ($file in $files) {
            Assert-Equal "$($file.path) sha256" (Get-Sha (Join-Path $target $file.path)) $file.sha256
            Assert-Equal "$($file.path) sizeBytes" (Get-Item -LiteralPath (Join-Path $target $file.path)).Length $file.sizeBytes
        }
        foreach ($pair in @(@("spec-generate", 1), @("spec-review", 1), @("spec-revise", 1), @("spec-review", 2))) {
            Assert-Equal "$($pair[0])/$($pair[1]) contextSha256" $sha (Get-Stage $run.Manifest $pair[0] $pair[1]).contextSha256
        }
        foreach ($stage in @($run.Manifest.stages | Where-Object { $_.kind -ceq "deterministic" })) {
            Assert-True "$($stage.id) is not an agent stage: no contextSha256" ($null -eq $stage.contextSha256)
        }
        $scanCall = @(Get-RecordsOf $run "scan")[0]
        Same-Path (Join-Path $run.RunPath "inputs\scan.json") $scanCall.OutputFile
        $contextCall = @(Get-RecordsOf $run "context")[0]
        Assert-Equal "include argument" "a.md,b.md" $contextCall.Include
    }

    Test-Case "AC-319 without -Include no context stage runs and no -ContextFile is passed: no scan, no context in the record or in the manifest, manifest.context null" {
        $run = Invoke-Cmd "specify" -Target (New-IncludeTarget) -Scenario "reviewer=fail,pass"
        Assert-Protocol $run 0
        Assert-Equal "recorded order" "lock runner validator reviewer reviser validator reviewer" (Get-RecordOrder $run)
        foreach ($line in $run.Record) { Assert-True "no ContextFile in: $line" (-not $line.Contains("ContextFile=")) }
        Assert-True "manifest.context is null" ($null -eq $run.Manifest.context)
        Assert-Equal "request.include" 0 @($run.Manifest.request.include).Count
        Assert-True "no scan stage" (@($run.Manifest.stages | Where-Object { $_.id -ceq "scan" -or $_.id -ceq "context" }).Count -eq 0)
        Assert-True "no inputs\scan.json" (-not (Test-Path -LiteralPath (Join-Path $run.RunPath "inputs\scan.json")))
        Assert-True "no inputs\context.txt" (-not (Test-Path -LiteralPath (Join-Path $run.RunPath "inputs\context.txt")))
    }

    Test-Case "AC-319 specify -Include with the target and the harness checked by a tripwire: the target outside .ai-harness\ is byte-identical and the harness root changes only in runs\<id>\" {
        $target = New-IncludeTarget
        $targetBefore = Get-TreeListing $target -SkipTopLevel @(".ai-harness")
        $harnessBefore = Get-TreeListing $harnessRoot -SkipTopLevel @("runs", "logs")
        $run = Invoke-Cmd "specify" -Target $target -Options @{ Include = "a.md" } -Scenario "reviewer=pass"
        Assert-Protocol $run 0
        Assert-Equal "target unchanged outside .ai-harness" $targetBefore (Get-TreeListing $target -SkipTopLevel @(".ai-harness"))
        Assert-Equal "harness root unchanged outside runs and logs" $harnessBefore (Get-TreeListing $harnessRoot -SkipTopLevel @("runs", "logs"))
    }

    Test-Case "AC-319 specify -Include with a registry that cannot be resolved stops before scan: stages skipped 'not reached: registry_invalid', no scan or context call" {
        $target = New-IncludeTarget
        $before = [System.IO.File]::ReadAllText($harnessConfig)
        try {
            [System.IO.File]::WriteAllText($harnessConfig, "{ ""schemaVersion"": 2 }", $utf8NoBom)
            $run = Invoke-Cmd "specify" -Target $target -Options @{ Include = "a.md" }
            Assert-Protocol $run 2 "registry_invalid"
            Assert-Equal "recorded order" "lock" (Get-RecordOrder $run)
            foreach ($stage in @($run.Manifest.stages)) {
                Assert-Equal "$($stage.id) status" "skipped" $stage.status
                Assert-Equal "$($stage.id) reason" "not reached: registry_invalid" $stage.reason
            }
            Assert-True "scan and context are planned" (@($run.Manifest.stages | Where-Object { $_.id -ceq "scan" -or $_.id -ceq "context" }).Count -eq 2)
        }
        finally { [System.IO.File]::WriteAllText($harnessConfig, $before, $utf8NoBom) }
    }

    # -----------------------------------------------------------------------
    # Phase 8 AC-806 (FR-808 item 3): the context stage takes the registry's limits
    # -----------------------------------------------------------------------

    # The base config with a limits section ($null: the base config as it is).
    function Set-LimitsConfig {
        param($Limits)
        $config = $baseConfig | ConvertFrom-Json
        if ($null -ne $Limits) { $config | Add-Member -NotePropertyName limits -NotePropertyValue $Limits }
        [System.IO.File]::WriteAllText($harnessConfig, (ConvertTo-Json -InputObject $config -Depth 30), $utf8NoBom)
    }

    function Get-LimitsText {
        param($Stage)
        $c = $Stage.limits.context; $p = $Stage.limits.proposal
        return ("{0},{1}|{2},{3},{4}" -f $c.maxTotalChars, $c.maxFileBytes, $p.maxFiles, $p.maxFileBytes, $p.maxTotalChars)
    }

    # Three files of 10000 characters: a context of more than 30000 characters.
    function New-WideTarget {
        $path = New-IncludeTarget
        foreach ($n in 1..3) { Write-Bytes (Join-Path $path "wide$n.md") ([string]$n * 10000) }
        return $path
    }

    Test-Case "AC-806 a 30,000-character context: refused with the default limits (context_invalid, no MaxTotalChars passed, the stage records 24000/20000), accepted with limits.context.maxTotalChars 40000 (passed to build-context.ps1, recorded on the stage)" {
        $target = New-WideTarget
        try {
            Set-LimitsConfig $null
            $refused = Invoke-Cmd "context" -Target $target -Options @{ Include = "wide1.md,wide2.md,wide3.md" }
            Assert-Protocol $refused 2 "context_invalid"
            Assert-True "the guard of build-context.ps1 refused it" ([string]$refused.Manifest.error.message).Contains("Context exceeds MaxTotalChars (24000)")
            $call = @(Get-RecordsOf $refused "context")[0]
            Assert-True "default: no MaxTotalChars" (-not $call.ContainsKey("MaxTotalChars"))
            Assert-True "default: no MaxFileBytes" (-not $call.ContainsKey("MaxFileBytes"))
            Assert-Equal "default limits on the stage" "24000,20000|5,20000,24000" (Get-LimitsText (Get-Stage $refused.Manifest "context"))

            Set-LimitsConfig ([pscustomobject]@{ context = [pscustomobject]@{ maxTotalChars = 40000 }; proposal = [pscustomobject]@{ maxFiles = 7; maxTotalChars = 40000 } })
            $accepted = Invoke-Cmd "context" -Target $target -Options @{ Include = "wide1.md,wide2.md,wide3.md" }
            Assert-Protocol $accepted 0
            Assert-Equal "stages" "scan/1/succeeded context/1/succeeded" (Get-StageSummary $accepted.Manifest)
            $call = @(Get-RecordsOf $accepted "context")[0]
            Assert-Equal "MaxTotalChars passed" "40000" $call.MaxTotalChars
            Assert-True "MaxFileBytes keeps its default: not passed" (-not $call.ContainsKey("MaxFileBytes"))
            Assert-True "context.chars over 30000" ([int]$accepted.Manifest.context.chars -gt 30000)
            Assert-Equal "effective limits on the stage" "40000,20000|7,20000,40000" (Get-LimitsText (Get-Stage $accepted.Manifest "context"))
            Assert-True "the scan stage has no limits" ($null -eq (Get-Stage $accepted.Manifest "scan").PSObject.Properties["limits"])
        }
        finally { [System.IO.File]::WriteAllText($harnessConfig, $baseConfig, $utf8NoBom) }
    }

    Test-Case "AC-806 limits.context.maxFileBytes 30000 admits a 20001-byte file that the default refuses; the value is passed to build-context.ps1" {
        $target = New-IncludeTarget
        try {
            Set-LimitsConfig $null
            $refused = Invoke-Cmd "context" -Target $target -Options @{ Include = "big.txt" }
            Assert-Protocol $refused 2 "context_invalid"
            Assert-True "the guard of build-context.ps1 refused it" ([string]$refused.Manifest.error.message).Contains("File exceeds MaxFileBytes (20000)")
            Set-LimitsConfig ([pscustomobject]@{ context = [pscustomobject]@{ maxFileBytes = 30000 } })
            $accepted = Invoke-Cmd "context" -Target $target -Options @{ Include = "big.txt" }
            Assert-Protocol $accepted 0
            $call = @(Get-RecordsOf $accepted "context")[0]
            Assert-Equal "MaxFileBytes passed" "30000" $call.MaxFileBytes
            Assert-True "MaxTotalChars keeps its default: not passed" (-not $call.ContainsKey("MaxTotalChars"))
            Assert-Equal "effective limits on the stage" "24000,30000|5,20000,24000" (Get-LimitsText (Get-Stage $accepted.Manifest "context"))
        }
        finally { [System.IO.File]::WriteAllText($harnessConfig, $baseConfig, $utf8NoBom) }
    }

    Test-Case "AC-806 context with an out-of-range or inconsistent limit: registry_invalid with the key's path, exit 2, no scan or context call" {
        $target = New-IncludeTarget
        try {
            $rows = @(
                @{ Limits = [pscustomobject]@{ context = [pscustomobject]@{ maxTotalChars = 120001 } }; Text = "limits (limits.context.maxTotalChars must be an integer from 1 to 120000)" },
                @{ Limits = [pscustomobject]@{ proposal = [pscustomobject]@{ maxFiles = 11 } }; Text = "limits (limits.proposal.maxFiles must be an integer from 1 to 10)" },
                @{ Limits = [pscustomobject]@{ proposal = [pscustomobject]@{ maxFileBytes = 25000 } }; Text = "limits_inconsistent (limits.proposal.maxFileBytes 25000 must not be larger than limits.context.maxFileBytes 20000" }
            )
            foreach ($row in $rows) {
                Set-LimitsConfig $row.Limits
                $run = Invoke-Cmd "context" -Target $target -Options @{ Include = "a.md" }
                Assert-Protocol $run 2 "registry_invalid"
                Assert-True "message names the key ($($run.Manifest.error.message))" ([string]$run.Manifest.error.message).StartsWith($row.Text, [System.StringComparison]::Ordinal)
                Assert-Equal "no stage call" "" (Get-RecordOrder $run)
                Assert-Equal "stages" "scan/1/skipped context/1/skipped" (Get-StageSummary $run.Manifest)
            }
        }
        finally { [System.IO.File]::WriteAllText($harnessConfig, $baseConfig, $utf8NoBom) }
    }

    # -----------------------------------------------------------------------
    # Part 3: rejections (AC-320)
    # -----------------------------------------------------------------------

    Write-Host ""
    Write-Host "=== AC-320: every rejected -Include is context_invalid before any agent stage ===" -ForegroundColor Cyan

    # [label, include value (a scriptblock gets the target), expected: the 'context' script is called]
    $rejections = @(
        @{ Label = "an absolute path"; Include = { param($t) (Join-Path $t "a.md") }; Called = $true },
        @{ Label = "a drive-qualified path"; Include = { param($t) "C:a.md" }; Called = $true },
        @{ Label = "a rooted path (forward slash)"; Include = { param($t) "/a.md" }; Called = $true },
        @{ Label = "a rooted path (backslash)"; Include = { param($t) "\a.md" }; Called = $true },
        @{ Label = ".."; Include = { param($t) "../a.md" }; Called = $true },
        @{ Label = ".. below a folder"; Include = { param($t) "sub/../../a.md" }; Called = $true },
        @{ Label = "a duplicate"; Include = { param($t) "a.md,a.md" }; Called = $true },
        @{ Label = "a duplicate with the other separator"; Include = { param($t) "sub/c.txt,sub\c.txt" }; Called = $true },
        @{ Label = "a file not in the scan"; Include = { param($t) "missing.md" }; Called = $true },
        @{ Label = ".env"; Include = { param($t) ".env" }; Called = $true },
        @{ Label = "a .pem file"; Include = { param($t) "server.pem" }; Called = $true },
        @{ Label = "an unsupported extension"; Include = { param($t) "data.bin" }; Called = $true },
        @{ Label = "a file over 20000 bytes"; Include = { param($t) "big.txt" }; Called = $true },
        @{ Label = "a set over 24000 characters"; Include = { param($t) "nine1.md,nine2.md,nine3.md" }; Called = $true },
        @{ Label = "a file below .ai-harness\"; Include = { param($t) ".ai-harness/specs/s.md" }; Called = $true },
        @{ Label = "a path with a comma (x,y.md is split at the comma)"; Include = { param($t) "x,y.md" }; Called = $true },
        @{ Label = "an empty entry in the middle"; Include = { param($t) "a.md,,b.md" }; Called = $false },
        @{ Label = "a trailing comma"; Include = { param($t) "a.md," }; Called = $false },
        @{ Label = "a leading comma"; Include = { param($t) ",a.md" }; Called = $false },
        @{ Label = "a blank entry"; Include = { param($t) "a.md, ,b.md" }; Called = $false },
        @{ Label = "only a comma"; Include = { param($t) "," }; Called = $false },
        @{ Label = "a good file followed by a rejected one"; Include = { param($t) "a.md,missing.md" }; Called = $true }
    )

    foreach ($rejection in $rejections) {
        Test-Case "AC-320 specify -Include: $($rejection.Label) exits 2 context_invalid, stage context failed, scan succeeded, later stages skipped, no agent stage called, no context file, manifest.context null" {
            $target = New-IncludeTarget
            $include = & $rejection.Include $target
            $run = Invoke-Cmd "specify" -Target $target -Options @{ Include = $include } -Scenario "reviewer=pass"
            Assert-Protocol $run 2 "context_invalid"
            $expectedOrder = "lock scan"
            if ($rejection.Called) { $expectedOrder = "lock scan context" }
            Assert-Equal "recorded order (no runner, validator, reviewer or reviser)" $expectedOrder (Get-RecordOrder $run)
            Assert-Equal "stages" "scan/1/succeeded context/1/failed spec-generate/1/skipped spec-validate/1/skipped spec-review/1/skipped" (Get-StageSummary $run.Manifest)
            $contextStage = Get-Stage $run.Manifest "context"
            Assert-Equal "context stage error category" "context_invalid" $contextStage.error.category
            Assert-True "context stage has a reason" (-not [string]::IsNullOrWhiteSpace([string]$contextStage.reason))
            Assert-Equal "run error message is the stage reason" ([string]$contextStage.reason) ([string]$run.Manifest.error.message)
            foreach ($id in @("spec-generate", "spec-validate", "spec-review")) {
                Assert-Equal "$id reason" "dependency failed: context" (Get-Stage $run.Manifest $id).reason
            }
            Assert-True "no inputs\context.txt" (-not (Test-Path -LiteralPath (Join-Path $run.RunPath "inputs\context.txt")))
            Assert-True "manifest.context is null" ($null -eq $run.Manifest.context)
            Assert-Equal "artifacts" 0 @($run.Manifest.artifacts).Count
            Assert-True "no spec file was written" (-not (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\demo.md")))
        }
    }

    Test-Case "AC-320 specify -Include naming a file below a junction: exits 2 context_invalid before any agent stage (skipped when the junction cannot be created)" {
        $target = New-IncludeTarget -Junction
        if ($null -eq $target) { Write-Host "        junction could not be created; the case is not applicable" -ForegroundColor Yellow; return }
        try {
            $scan = Invoke-Cmd "scan" -Target $target
            Assert-Protocol $scan 0
            $scanText = [System.IO.File]::ReadAllText((Join-Path $scan.RunPath "inputs\scan.json"), $utf8NoBom)
            Assert-True "the scan does not follow the junction" (-not $scanText.Contains("link/x.md"))
            $run = Invoke-Cmd "specify" -Target $target -Options @{ Include = "link/x.md" }
            Assert-Protocol $run 2 "context_invalid"
            Assert-Equal "recorded order" "lock scan context" (Get-RecordOrder $run)
            Assert-Equal "context stage" "failed" (Get-Stage $run.Manifest "context").status
        }
        finally {
            $junction = Join-Path $target "link"
            if (Test-Path -LiteralPath $junction) { [System.IO.Directory]::Delete($junction, $false) }
        }
    }

    Test-Case "AC-320 an -Include of only whitespace is an argument error before any run (the parser rule of option values), not a context run" {
        $target = New-IncludeTarget
        $before = @(Get-ChildItem -LiteralPath $runsDirectory -Directory -Force).Count
        $run = Invoke-Cmd "specify" -Target $target -Options @{ Include = "  " }
        Assert-Equal "exit" 2 $run.ExitCode
        Assert-Equal "runs" $before @(Get-ChildItem -LiteralPath $runsDirectory -Directory -Force).Count
        Assert-Equal "stage calls" 0 $run.Record.Count
    }

    foreach ($case in @(
            @{ Label = "a file not in the scan"; Include = "missing.md" },
            @{ Label = "an empty entry"; Include = "a.md,,b.md" },
            @{ Label = ".env"; Include = ".env" },
            @{ Label = "a file below .ai-harness\"; Include = ".ai-harness/specs/s.md" })) {
        Test-Case "AC-321 (B8 half) context -Include: $($case.Label) is a failed context stage after a succeeded scan stage: exit 2 context_invalid, no context.txt, no lock, run files are .claim, scan.json and manifest.json" {
            $run = Invoke-Cmd "context" -Target (New-IncludeTarget) -Options @{ Include = $case.Include }
            Assert-Protocol $run 2 "context_invalid"
            Assert-Equal "lock calls" 0 $run.LockCalls
            Assert-Equal "stages" "scan/1/succeeded context/1/failed" (Get-StageSummary $run.Manifest)
            Assert-Equal "run files" ".claim inputs\scan.json manifest.json" (Get-RunFiles $run.RunPath)
            Assert-True "manifest.context is null" ($null -eq $run.Manifest.context)
        }
    }

    Test-Case "AC-321 (B8 half) a scan that fails is a failed scan stage (stage_failed, exit 2), the context stage is skipped, and no context script is called" {
        $target = New-IncludeTarget
        $failingScan = Join-Path $tempRoot "failing-scan.ps1"
        [System.IO.File]::WriteAllText($failingScan, "param([string]`$RootPath, [string]`$OutputFile)`r`nthrow 'scan failure of the mock'`r`n", $utf8NoBom)
        $stages = @{}
        foreach ($key in $cliStages.Keys) { $stages[$key] = $cliStages[$key] }
        $stages.scan = $failingScan
        if (Test-Path -LiteralPath $recordFile) { Remove-Item -LiteralPath $recordFile -Force }
        $env:AI_HARNESS_TEST_RECORD_FILE = $recordFile
        $result = @{}
        $lines = @(Invoke-HarnessCli -Command "context" -Options ([ordered]@{ TargetPath = $target; Include = "a.md" }) -StageScripts $stages -Result $result 6>$null 3>$null)
        $run = [pscustomobject]@{ ExitCode = $result.exitCode; Lines = @($lines | ForEach-Object { [string]$_ }); Record = @(Read-RecordLines) }
        Add-ManifestFields $run
        Assert-Protocol $run 2 "stage_failed"
        Assert-Equal "stages" "scan/1/failed context/1/skipped" (Get-StageSummary $run.Manifest)
        Assert-Equal "context reason" "dependency failed: scan" (Get-Stage $run.Manifest "context").reason
        Assert-Equal "context calls" 0 @(Get-RecordsOf $run "context").Count
    }

    Test-Case "AC-320 scan and context refuse a target that contains the harness root before any run exists (the harness root is not scanned, runs\ is not scanned)" {
        $before = @(Get-ChildItem -LiteralPath $runsDirectory -Directory -Force).Count
        foreach ($command in @("scan", "context")) {
            $options = @{}
            if ($command -ceq "context") { $options["Include"] = "a.md" }
            foreach ($target in @($harnessRoot, $tempRoot)) {
                $run = Invoke-Cmd $command -Target $target -Options $options
                Assert-Equal "$command exit" 2 $run.ExitCode
                Assert-Equal "$command lines" 1 $run.Lines.Count
                Assert-True "$command ERROR line" ($run.Lines[0].StartsWith("ERROR: invalid_arguments: ", [System.StringComparison]::Ordinal))
                Assert-Equal "$command stage calls" 0 $run.Record.Count
            }
        }
        Assert-Equal "runs" $before @(Get-ChildItem -LiteralPath $runsDirectory -Directory -Force).Count
    }

    # -----------------------------------------------------------------------
    # Part 4: harness.ps1 with the real scripts in the engine fake host
    # -----------------------------------------------------------------------

    Write-Host ""
    Write-Host "=== AC-319 / AC-320 with the real scripts in the engine fake host ===" -ForegroundColor Cyan

    $tagsOk = New-Step "ok" @{ models = @("test-model-alpha") }
    $harnessScript = Join-Path $harnessRoot "scripts\harness.ps1"

    Test-Case "AC-319 harness specify -Include with the real scripts: every request prompt holds the text of both files; scan and context come first in the manifest; the context hash equals the file; no other route than the fake host" {
        $target = New-IncludeTarget
        $case = Invoke-Case -Name "b8-real-include" -ConfigText $baseConfig -Script "harness.ps1" -ArgumentList @("specify", "-TargetPath", $target, "-Name", "feature", "-Task", $task, "-Include", "a.md,sub/c.txt") `
            -TagsSteps @($tagsOk, $tagsOk, $tagsOk, $tagsOk) -GenerateSteps @((& $okReply $validSpecText), (& $okReply $reviewFail), (& $okReply $validSpecText), (& $okReply $reviewPass)) -TypedExceptions
        Assert-Guards $case
        Assert-True "only fake routes" (@($case.Calls | Where-Object { -not ([string]$_.uri).StartsWith("http://127.0.0.1:9/", [System.StringComparison]::Ordinal) }).Count -eq 0)
        $run = [pscustomobject]@{ ExitCode = $case.ExitCode; Lines = @($case.Lines | Where-Object { -not $_.StartsWith("FAKE-HOST:", [System.StringComparison]::Ordinal) }) }
        Add-ManifestFields $run
        Assert-Protocol $run 0
        Assert-Equal "stages" "scan/1/succeeded context/1/succeeded spec-generate/1/succeeded spec-validate/1/succeeded spec-review/1/succeeded spec-revise/1/succeeded revised-validate/1/succeeded spec-review/2/succeeded" (Get-StageSummary $run.Manifest)
        $generations = @(Get-Generations $case)
        Assert-Equal "generate requests" 4 $generations.Count
        foreach ($generation in $generations) {
            $text = (ConvertFrom-Base64Utf8 $generation.systemB64) + (ConvertFrom-Base64Utf8 $generation.promptB64)
            Assert-True "the request holds ALPHA-FILE-TEXT" ($text.Contains("ALPHA-FILE-TEXT"))
            Assert-True "the request holds GAMMA-FILE-TEXT" ($text.Contains("GAMMA-FILE-TEXT"))
            Assert-True "the request holds no file that was not included" (-not $text.Contains("BETA-FILE-TEXT"))
        }
        $contextPath = Join-Path $run.RunPath "inputs\context.txt"
        Assert-Equal "context.sha256" (Get-Sha $contextPath) $run.Manifest.context.sha256
        foreach ($stage in @($run.Manifest.stages | Where-Object { $_.kind -ceq "agent" })) { Assert-Equal "$($stage.id)/$($stage.attempt) contextSha256" (Get-Sha $contextPath) $stage.contextSha256 }
    }

    foreach ($rejectedInclude in @("missing.md", "a.md,,b.md", ".env", "../a.md", "big.txt")) {
        Test-Case "AC-320 harness specify -Include '$rejectedInclude' with the real scripts: exit 2 context_invalid and no request at all reaches the model (no generate, no tags)" {
            $target = New-IncludeTarget
            $case = Invoke-Case -Name "b8-real-reject" -ConfigText $baseConfig -Script "harness.ps1" -ArgumentList @("specify", "-TargetPath", $target, "-Name", "feature", "-Task", $task, "-Include", $rejectedInclude) `
                -TagsSteps @($tagsOk) -GenerateSteps @((& $okReply $validSpecText)) -TypedExceptions
            Assert-Guards $case
            $run = [pscustomobject]@{ ExitCode = $case.ExitCode; Lines = @($case.Lines | Where-Object { -not $_.StartsWith("FAKE-HOST:", [System.StringComparison]::Ordinal) }) }
            Add-ManifestFields $run
            Assert-Protocol $run 2 "context_invalid"
            Assert-Equal "requests" 0 $case.Calls.Count
            Assert-Equal "stages" "scan/1/succeeded context/1/failed spec-generate/1/skipped spec-validate/1/skipped spec-review/1/skipped" (Get-StageSummary $run.Manifest)
            Assert-Equal "telemetry records" 0 $case.Telemetry.Count
            Assert-True "no spec file" (-not (Test-Path -LiteralPath (Join-Path $target ".ai-harness\specs\feature.md")))
        }
    }

    Test-Case "B8 in-process cases never reached the network (Invoke-RestMethod shadow)" {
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
