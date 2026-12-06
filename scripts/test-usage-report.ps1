<#
.SYNOPSIS
    Offline suite of the usage report (specs\harness-usage-report.md, package A).

.DESCRIPTION
    Checks scripts\usage-report.ps1 against fixed fixtures (tests\fixtures\usage\), without
    Ollama, Claude Code or network:
      - AC-U01 fixtures and golden: present, below 20 KB each, sentinels really in them;
      - AC-U02 local telemetry totals and counters equal the golden (BOM, malformed line, error
        record, synthetic-test, model_called false, duplicate call_id across worktree logs);
      - AC-U03 de-duplication, snapshots, missing fields, unknown types, truncated line,
        format_unrecognized; mutations: no de-duplication doubles the totals;
      - AC-U04 scope (harness key, worktree key, -IncludeProject, excludeKeys wins, a sibling key
        that only starts like the harness key) and privacy (sentinels never printed); mutations:
        echoing cwd or the branch is found by the sentinel scan;
      - AC-U05 prices, cost and equivalent (exact beats prefix, 1 hour cache write, n/a never 0,
        rows left out of the totals), the shipped config, no price or model name in the script;
      - AC-U06 shares: golden values and the four edge cases;
      - AC-U08 read-only: file hashes before and after, -OutFile rules, static scan;
      - AC-U09 forms and exit codes: JSON fields, text caveats, exit 2 cases.
    Package B (fixtures claude-periods and local-periods, records on every period boundary):
      - AC-U07 -Since (inclusive) and -Until (exclusive) on records exactly at the bound; -GroupBy
        day, week (Monday first) and month; -ByPhase with "at" times and with git tags (a temporary
        repository, SKIPPED without git), an unknown tag, phases that add up to the total; the
        de-duplication happens before the window;
      - -BySession: session and run rows, ranking, kind, project label, no content (sentinels);
      - AC-U11 in offline form: the second method (non-empty lines, Measure-Object -Sum, distinct
        message ids read with another JSON reader) equals the report on the fixtures;
      - mutations of the window, the phase bound, the week start, the order of window and
        de-duplication, and the session id fallback; AC-U12 README section.
    Expected values are literal numbers worked out by hand in tests\fixtures\usage\expected-summary.json,
    never computed with the script. Mutations run a changed COPY of the script in TEMP.
    Everything is written under TEMP only. The file is ASCII only.
    AC-U10 (large input) and the real-data checks are manual and are not part of this suite.
#>
param()

$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
$fixtures = Join-Path $root "tests\fixtures\usage"
$reportScript = Join-Path $root "scripts\usage-report.ps1"
$shippedConfig = Join-Path $root ".ai\usage-report.json"
$powerShellExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"

$script:passed = 0
$script:failed = 0
$script:skippedIds = New-Object 'System.Collections.Generic.List[string]'

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host "       $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Assert-True {
    param([string]$Message, $Condition)
    if (-not $Condition) { throw "assertion failed: $Message" }
}

function Assert-Equal {
    param([string]$Message, $Expected, $Actual)
    if ("$Expected" -cne "$Actual") { throw "$Message : expected [$Expected] but got [$Actual]" }
}

# A number (or $null) against its golden value; Tolerance 0 means exactly equal.
function Assert-Number {
    param([string]$Message, $Expected, $Actual, [double]$Tolerance = 0)
    if ($null -eq $Expected) {
        if ($null -ne $Actual) { throw "$Message : expected null but got [$Actual]" }
        return
    }
    if ($null -eq $Actual) { throw "$Message : expected [$Expected] but got null" }
    if ([math]::Abs([double]$Expected - [double]$Actual) -gt $Tolerance) { throw "$Message : expected [$Expected] but got [$Actual]" }
}

function Get-Prop {
    param($Object, [string]$Name)
    if ($null -eq $Object) { throw "cannot read '$Name' of null" }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { throw "missing property '$Name'" }
    return $property.Value
}

function Test-HasProp {
    param($Object, [string]$Name)
    return ($null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name])
}

# ---------------------------------------------------------------------------
# Workspace: a temporary harness root, its Claude folder and variants
# ---------------------------------------------------------------------------

$work = Join-Path ([System.IO.Path]::GetTempPath()) ("usage-report-test-" + [guid]::NewGuid().ToString("N"))

function Get-ProjectKeyOf {
    param([string]$Path)
    return (([System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')) -replace '[^A-Za-z0-9]', '-')
}

# Copies a fixture tree; the folder name part HARNESS_KEY becomes the key of the temporary root.
function Copy-FixtureTree {
    param([string]$Source, [string]$Destination, [string]$Key)
    [void][System.IO.Directory]::CreateDirectory($Destination)
    $prefix = $Source.TrimEnd('\') + '\'
    foreach ($file in [System.IO.Directory]::GetFiles($Source, "*", [System.IO.SearchOption]::AllDirectories)) {
        $relative = $file.Substring($prefix.Length).Replace("HARNESS_KEY", $Key)
        $target = Join-Path $Destination $relative
        [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $target))
        [System.IO.File]::Copy($file, $target, $false)
    }
}

function New-HarnessRoot {
    param([string]$Name, [bool]$WithLogs)
    $path = Join-Path $work $Name
    [void][System.IO.Directory]::CreateDirectory((Join-Path $path "runs"))
    if ($WithLogs) {
        [void][System.IO.Directory]::CreateDirectory((Join-Path $path "logs"))
        [System.IO.File]::Copy((Join-Path $fixtures "local\root-model-calls.jsonl"), (Join-Path $path "logs\model-calls.jsonl"), $false)
        $wt1 = Join-Path $path ".claude\worktrees\wt1\logs"
        [void][System.IO.Directory]::CreateDirectory($wt1)
        [System.IO.File]::Copy((Join-Path $fixtures "local\wt1-model-calls.jsonl"), (Join-Path $wt1 "model-calls.jsonl"), $false)
        [void][System.IO.Directory]::CreateDirectory((Join-Path $path ".claude\worktrees\wt2"))
    }
    return $path
}

[void][System.IO.Directory]::CreateDirectory($work)
$rootA = New-HarnessRoot "rootA" $true
$keyA = Get-ProjectKeyOf $rootA
$claudeA = Join-Path $work "claudeA"
Copy-FixtureTree (Join-Path $fixtures "claude") $claudeA $keyA

$rootNoLogs = New-HarnessRoot "rootNoLogs" $false
$claudeNoLogs = Join-Path $work "claudeNoLogs"
Copy-FixtureTree (Join-Path $fixtures "claude") $claudeNoLogs (Get-ProjectKeyOf $rootNoLogs)

$claudeEmptyDir = Join-Path $work "claudeEmpty"
[void][System.IO.Directory]::CreateDirectory($claudeEmptyDir)

$rootNeither = New-HarnessRoot "rootNeither" $false
[void][System.IO.Directory]::CreateDirectory((Join-Path $rootNeither "logs"))
[System.IO.File]::WriteAllText((Join-Path $rootNeither "logs\model-calls.jsonl"),
    '{"timestamp_utc":"2026-06-01T08:00:00.0000000Z","run_id":"r","agent":"t","model":"synthetic-test","status":"error","duration_ms":1,"call_id":"x1"}' + "`r`n")
$claudeNeither = Join-Path $work "claudeNeither"
[void][System.IO.Directory]::CreateDirectory((Join-Path $claudeNeither (Get-ProjectKeyOf $rootNeither)))
[System.IO.File]::WriteAllBytes((Join-Path $claudeNeither ((Get-ProjectKeyOf $rootNeither) + "\empty.jsonl")), [byte[]]@())

$rootNoSource = New-HarnessRoot "rootNoSource" $false
$claudeNoUsage = Join-Path $work "claudeNoUsage"
Copy-FixtureTree (Join-Path $fixtures "claude-nousage") $claudeNoUsage $keyA

# Package B: a root whose records sit on period and phase boundaries (claude-periods, local-periods)
function New-PeriodRoot {
    param([string]$Name)
    $path = New-HarnessRoot $Name $false
    [void][System.IO.Directory]::CreateDirectory((Join-Path $path "logs"))
    [System.IO.File]::Copy((Join-Path $fixtures "local-periods\model-calls.jsonl"), (Join-Path $path "logs\model-calls.jsonl"), $false)
    return $path
}
$rootP = New-PeriodRoot "rootP"
$keyP = Get-ProjectKeyOf $rootP
$claudeP = Join-Path $work "claudeP"
Copy-FixtureTree (Join-Path $fixtures "claude-periods") $claudeP $keyP

$testConfig = Join-Path $fixtures "config.test.json"
$testConfigText = [System.IO.File]::ReadAllText($testConfig)

function Write-WorkFile {
    param([string]$Name, [string]$Text)
    $path = Join-Path $work $Name
    [System.IO.File]::WriteAllText($path, $Text)
    return $path
}

$configNoReference = Write-WorkFile "config-noref.json" ($testConfigText -replace '"referenceModel"\s*:\s*"[^"]*"\s*,', '')
$configBadJson = Write-WorkFile "config-bad.json" "{ this is not json"
$configBadPrice = Write-WorkFile "config-badprice.json" ($testConfigText -replace '"input": 10,', '"input": "ten",')
$configNoExclusion = Write-WorkFile "config-noexclusion.json" ($testConfigText -replace '"excludeLocalModels"\s*:\s*\[[^\]]*\]', '"excludeLocalModels": []')

$golden = [System.IO.File]::ReadAllText((Join-Path $fixtures "expected-summary.json")) | ConvertFrom-Json

$scriptText = [System.IO.File]::ReadAllText($reportScript)

# A changed COPY of the script in TEMP, for the mutation proofs: the text Find must exist exactly where intended.
function New-MutatedScript {
    param([string]$Name, [string]$Find, [string]$Replace)
    if (-not $scriptText.Contains($Find)) { throw "mutation anchor not found in the script: $Name" }
    $index = $scriptText.IndexOf($Find)
    $changed = $scriptText.Substring(0, $index) + $Replace + $scriptText.Substring($index + $Find.Length)
    $directory = Join-Path $work ("mutation-" + $Name)
    [void][System.IO.Directory]::CreateDirectory($directory)
    $path = Join-Path $directory "usage-report.ps1"
    [System.IO.File]::WriteAllText($path, $changed)
    return $path
}

# ---------------------------------------------------------------------------
# Running the script
# ---------------------------------------------------------------------------

function Invoke-Report {
    param([string[]]$ReportArguments, [string]$ScriptPath = $reportScript)
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($a in $ReportArguments) {
        if ($a -match '^-[A-Za-z]+$') { $parts.Add($a) } else { $parts.Add('"' + $a.Replace('"', '\"') + '"') }
    }
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $powerShellExe
    $startInfo.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $ScriptPath + '" ' + ($parts -join ' ')
    $startInfo.WorkingDirectory = $work
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $process.StandardInput.Close()
        $outTask = $process.StandardOutput.ReadToEndAsync()
        $errTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(240000)) {
            try { $process.Kill() } catch { }
            throw "the report script timed out"
        }
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Out = $outTask.Result; Err = $errTask.Result }
    }
    finally { $process.Dispose() }
}

function Get-StdArgs {
    param([string]$RootPath, [string]$ClaudePath, [string]$ConfigPath)
    return @("-HarnessRoot", $RootPath, "-ClaudeDir", $ClaudePath, "-Config", $ConfigPath)
}

function Get-JsonReport {
    param([string[]]$ReportArguments, [string]$ScriptPath = $reportScript)
    $run = Invoke-Report ($ReportArguments + @("-Json")) $ScriptPath
    if ($run.ExitCode -ne 0) { throw "exit code $($run.ExitCode); output starts: " + ($run.Out -split "\r?\n" | Select-Object -First 1) }
    return ($run.Out | ConvertFrom-Json)
}

function Find-Row {
    param($Report, [string]$Source, [string]$Model)
    $found = @($Report.rows | Where-Object { $_.source -ceq $Source -and $_.model -ceq $Model })
    if ($found.Count -ne 1) { throw "expected exactly one row for $Source|$Model, found $($found.Count)" }
    return $found[0]
}

$moneyTolerance = 1e-9

# Compares a report with a golden scenario; only what the scenario lists is compared.
function Assert-Scenario {
    param($Report, $Expected, [string]$Name, [bool]$ExactRows = $false)

    if (Test-HasProp $Expected "rows") {
        $count = 0
        foreach ($entry in $Expected.rows.PSObject.Properties) {
            $count++
            $separator = $entry.Name.IndexOf('|')
            $row = Find-Row $Report $entry.Name.Substring(0, $separator) $entry.Name.Substring($separator + 1)
            foreach ($field in $entry.Value.PSObject.Properties) {
                $tolerance = 0
                if ($field.Name -ceq "cost") { $tolerance = $moneyTolerance }
                Assert-Number "$Name row $($entry.Name) $($field.Name)" $field.Value (Get-Prop $row $field.Name) $tolerance
            }
        }
        if ($ExactRows) { Assert-Equal "$Name number of rows" $count @($Report.rows).Count }
    }
    if (Test-HasProp $Expected "totals") {
        foreach ($side in $Expected.totals.PSObject.Properties) {
            $actualSide = Get-Prop $Report.totals $side.Name
            foreach ($field in $side.Value.PSObject.Properties) {
                $tolerance = 0
                if ($field.Name -ceq "cost" -or $field.Name -ceq "equivalent") { $tolerance = $moneyTolerance }
                Assert-Number "$Name totals $($side.Name) $($field.Name)" $field.Value (Get-Prop $actualSide $field.Name) $tolerance
            }
        }
    }
    if (Test-HasProp $Expected "shares") {
        foreach ($field in $Expected.shares.PSObject.Properties) {
            $actual = Get-Prop $Report.shares $field.Name
            if ($null -ne $actual) { $actual = [math]::Round([double]$actual, 1, [System.MidpointRounding]::AwayFromZero) }
            Assert-Number "$Name share $($field.Name)" $field.Value $actual 1e-9
        }
    }
    if (Test-HasProp $Expected "counters") {
        foreach ($side in $Expected.counters.PSObject.Properties) {
            $actualSide = Get-Prop $Report.counters $side.Name
            foreach ($field in $side.Value.PSObject.Properties) {
                Assert-Number "$Name counters $($side.Name) $($field.Name)" $field.Value (Get-Prop $actualSide $field.Name)
            }
        }
    }
    if (Test-HasProp $Expected "range") {
        foreach ($side in $Expected.range.PSObject.Properties) {
            $actualSide = Get-Prop $Report.range $side.Name
            foreach ($field in $side.Value.PSObject.Properties) {
                Assert-Equal "$Name range $($side.Name) $($field.Name)" $field.Value (Get-Prop $actualSide $field.Name)
            }
        }
    }
    if (Test-HasProp $Expected "versions") {
        Assert-Equal "$Name versions" (@($Expected.versions) -join ",") (@($Report.scope.versions) -join ",")
    }
    if (Test-HasProp $Expected "warning_counts") {
        $actual = @{}
        foreach ($w in @($Report.warnings)) { $actual[[string]$w.code] = 1 + [int]$actual[[string]$w.code] }
        foreach ($field in $Expected.warning_counts.PSObject.Properties) {
            Assert-Equal "$Name warning $($field.Name)" $field.Value ([int]$actual[$field.Name])
        }
        Assert-Equal "$Name number of warning codes" @($Expected.warning_counts.PSObject.Properties).Count $actual.Count
    }
}

# The strings that must never reach the output (AC-U04): sentinels of the fixtures, the harness key,
# the temporary path, a drive path, the key of an excluded or an unrelated folder.
function Get-PrivacyFindings {
    param([string]$Text, [string[]]$ExtraForbidden = @())
    $found = New-Object 'System.Collections.Generic.List[string]'
    $forbidden = @("SENTINEL", "fakeuser", "C--fake-excluded", "fake-excluded", $keyA, $work, ([System.IO.Path]::GetTempPath().TrimEnd('\'))) + $ExtraForbidden
    foreach ($needle in $forbidden) {
        if ([string]::IsNullOrEmpty($needle)) { continue }
        if ($Text.IndexOf($needle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $found.Add("contains '$needle'") }
    }
    if ($Text -match '[A-Za-z]:\\') { $found.Add("contains a drive path") }
    return @($found.ToArray())
}

$defaultArgs = Get-StdArgs $rootA $claudeA $testConfig

# ===========================================================================
Write-Host ""
Write-Host "=== AC-U01: fixtures and golden ===" -ForegroundColor Cyan

Test-Case "AC-U01 the fixture files exist, each is below 20 KB, and they are ASCII text (except the BOM of the local log)" {
    $expectedFiles = @(
        "claude\HARNESS_KEY\s-main.jsonl", "claude\HARNESS_KEY\s-extra-SENTINEL-FILE.jsonl", "claude\HARNESS_KEY\s-main\subagents\agent-x1.jsonl",
        "claude\HARNESS_KEY--claude-worktrees-wt1-abc123\w1.jsonl", "claude\HARNESS_KEY-sibling\z.jsonl",
        "claude\C--fake-excluded\e1.jsonl", "claude\C--fake-other-project\o1.jsonl", "claude-nousage\HARNESS_KEY\n1.jsonl",
        "claude-periods\HARNESS_KEY\p1.jsonl", "claude-periods\HARNESS_KEY\p-SENTINEL-NOSESSION.jsonl", "claude-periods\HARNESS_KEY\sess-a\subagents\agent-1.jsonl",
        "local\root-model-calls.jsonl", "local\wt1-model-calls.jsonl", "local-periods\model-calls.jsonl", "config.test.json", "expected-summary.json")
    foreach ($relative in $expectedFiles) {
        $path = Join-Path $fixtures $relative
        Assert-True "$relative exists" (Test-Path -LiteralPath $path -PathType Leaf)
        $bytes = [System.IO.File]::ReadAllBytes($path)
        Assert-True "$relative is below 20 KB ($($bytes.Length))" ($bytes.Length -lt 20480)
        $start = 0
        if ($relative -eq "local\root-model-calls.jsonl") { $start = 3 }
        for ($i = $start; $i -lt $bytes.Length; $i++) {
            if ($bytes[$i] -gt 127) { throw "$relative has a non-ASCII byte at $i" }
        }
    }
}

Test-Case "AC-U01 the local log starts with a BOM, and the golden parses with the scenarios of the suite" {
    $head = [System.IO.File]::ReadAllBytes((Join-Path $fixtures "local\root-model-calls.jsonl"))
    Assert-True "BOM bytes" ($head[0] -eq 0xEF -and $head[1] -eq 0xBB -and $head[2] -eq 0xBF)
    foreach ($name in @("default", "include_other_project", "share_cases", "periods_all", "window_since_until", "default_window_until", "default_window_after_duplicates",
            "group_day", "group_week", "group_month", "group_phase", "group_phase_git", "sessions_periods", "sessions_default")) { Assert-True "golden has $name" (Test-HasProp $golden $name) }
}

Test-Case "AC-U01 the sentinels really are in the fixtures (so the privacy checks can fail)" {
    $all = ""
    foreach ($file in [System.IO.Directory]::GetFiles($fixtures, "*", [System.IO.SearchOption]::AllDirectories)) {
        $all += [System.IO.Path]::GetFileName($file) + "`n" + [System.IO.File]::ReadAllText($file) + "`n"
    }
    foreach ($needle in @("SENTINEL-CONTENT", "SENTINEL-BRANCH", "SENTINEL-DRIVE", "fakeuser-SENTINEL", "SENTINEL-FILE", "SENTINEL-ERROR")) {
        Assert-True "fixtures contain $needle" ($all.Contains($needle))
    }
}

# ===========================================================================
Write-Host ""
Write-Host "=== AC-U02, AC-U03, AC-U05, AC-U06: the golden scenarios ===" -ForegroundColor Cyan

$defaultReport = $null
Test-Case "AC-U02 AC-U03 AC-U05 AC-U06 the default scenario equals the golden: local totals, de-duplication, prices, shares, counters, warnings, range" {
    $script:defaultReport = Get-JsonReport $defaultArgs
    Assert-Scenario $script:defaultReport $golden.default "default" $true
}

Test-Case "AC-U05 a model without a match and a model with a null price are n/a, listed in the warnings, left out of the totals (counted), never 0" {
    $report = $script:defaultReport
    foreach ($model in @("claude-unknown-9", "claude-nullprice-1")) {
        $row = Find-Row $report "claude" $model
        Assert-True "$model cost is null" ($null -eq $row.cost)
        $matching = @($report.warnings | Where-Object { $_.code -ceq "price_missing" -and $_.text.Contains($model) })
        Assert-Equal "warnings for $model" 1 $matching.Count
    }
    Assert-Equal "claude rows left out" 2 $report.totals.claude.rows_left_out
    $text = (Invoke-Report $defaultArgs).Out
    foreach ($model in @("claude-unknown-9", "claude-nullprice-1")) {
        $line = @($text -split "\r?\n" | Where-Object { $_.Contains($model) -and $_.StartsWith("claude") })
        Assert-Equal "text rows for $model" 1 $line.Count
        Assert-True "the text row of $model says n/a" ($line[0].Contains("n/a"))
        Assert-True "the text row of $model does not show a zero cost" (-not $line[0].Contains('$0.00'))
    }
}

Test-Case "AC-U05 the exact entry beats a prefix entry, a prefix entry prices a family, the 1 hour cache write has its own price" {
    $opus = Find-Row $script:defaultReport "claude" "claude-opus-test"
    Assert-Number "opus cost with the exact entry (the prefix entry would give 0.9...)" 0.01106 $opus.cost $moneyTolerance
    $sonnet = Find-Row $script:defaultReport "claude" "claude-sonnet-test"
    Assert-True "the sonnet row has 1 hour cache writes" ($sonnet.cache_write_1h -gt 0)
    Assert-Number "sonnet cost by the prefix entry including 1 hour writes" 0.01196 $sonnet.cost $moneyTolerance
}

Test-Case "AC-U03 counting every record doubles the totals: the mutated script (no de-duplication) differs from the golden" {
    $mutated = New-MutatedScript "nodedup" 'if ($claudeSeen.ContainsKey($key)) {' 'if ($false) {'
    $report = Get-JsonReport $defaultArgs $mutated
    Assert-True "claude records counted grew" ($report.counters.claude.records_counted -gt 11)
    Assert-True "claude output tokens grew" ($report.totals.claude.out -gt 856)
}

Test-Case "AC-U02 removing the synthetic-test exclusion changes the call count (config without the exclusion, and the mutated script)" {
    $report = Get-JsonReport (Get-StdArgs $rootA $claudeA $configNoExclusion)
    Assert-Equal "local calls without the exclusion" 8 $report.totals.local.calls
    $mutated = New-MutatedScript "noexclusion" 'if ($excludeLocal -ccontains $model) {' 'if ($false) {'
    $report2 = Get-JsonReport $defaultArgs $mutated
    Assert-Equal "local calls with the mutated script" 8 $report2.totals.local.calls
}

Test-Case "AC-U03 a fixture whose every assistant record lacks usage gives the warning format_unrecognized naming the version" {
    $report = Get-JsonReport (Get-StdArgs $rootA $claudeNoUsage $testConfig)
    $matching = @($report.warnings | Where-Object { $_.code -ceq "format_unrecognized" })
    Assert-Equal "format_unrecognized warnings" 1 $matching.Count
    Assert-True "the warning names the version 7.7.7" ($matching[0].text.Contains("7.7.7"))
    Assert-Equal "claude rows" 0 @($report.rows | Where-Object { $_.source -ceq "claude" }).Count
}

Test-Case "AC-U06 the share cases: no local calls 0.0, no Claude rows 100.0, neither n/a, unknown cost n/a" {
    $cases = $golden.share_cases
    $noLocal = Get-JsonReport (Get-StdArgs $rootNoLogs $claudeNoLogs $testConfig)
    Assert-Scenario $noLocal ([pscustomobject]@{ shares = $cases.no_local_calls }) "no local calls"
    Assert-Equal "no local rows" 0 @($noLocal.rows | Where-Object { $_.source -ceq "local" }).Count
    $noClaude = Get-JsonReport (Get-StdArgs $rootA $claudeEmptyDir $testConfig)
    Assert-Scenario $noClaude ([pscustomobject]@{ shares = $cases.no_claude_rows }) "no Claude rows"
    $neither = Get-JsonReport (Get-StdArgs $rootNeither $claudeNeither $testConfig)
    Assert-Scenario $neither ([pscustomobject]@{ shares = $cases.neither }) "neither"
    $unknown = Get-JsonReport (Get-StdArgs $rootA $claudeA $configNoReference)
    Assert-Scenario $unknown ([pscustomobject]@{ shares = $cases.unknown_cost }) "unknown cost (no reference model)"
    Assert-True "local equivalent is null without a reference model" ($null -eq $unknown.totals.local.equivalent)
    $missing = Get-JsonReport (Get-StdArgs $rootA $claudeA (Join-Path $work "does-not-exist.json"))
    Assert-Scenario $missing ([pscustomobject]@{ shares = $cases.unknown_cost }) "unknown cost (no config file)"
    Assert-True "a missing config is a warning" (@($missing.warnings | Where-Object { $_.code -ceq "config_missing" }).Count -eq 1)
    Assert-True "no price is invented for a missing config" ($null -eq (Find-Row $missing "claude" "claude-sonnet-test").cost)
}

Test-Case "AC-U05 the default config path <root>\.ai\usage-report.json is read when -Config is not given" {
    $configDir = Join-Path $rootA ".ai"
    [void][System.IO.Directory]::CreateDirectory($configDir)
    [System.IO.File]::Copy($testConfig, (Join-Path $configDir "usage-report.json"), $true)
    $report = Get-JsonReport @("-HarnessRoot", $rootA, "-ClaudeDir", $claudeA)
    Assert-Number "claude cost by the default config" 0.02302 $report.totals.claude.cost $moneyTolerance
    Remove-Item -LiteralPath (Join-Path $configDir "usage-report.json") -Force
    Remove-Item -LiteralPath $configDir -Force
}

# ===========================================================================
Write-Host ""
Write-Host "=== AC-U04: scope and privacy ===" -ForegroundColor Cyan

Test-Case "AC-U04 the default scope counts the harness key and its worktree keys only: not the sibling, the excluded or the unrelated folder" {
    Assert-Equal "claude records in the default scope" 11 $script:defaultReport.counters.claude.records_counted
    Assert-Equal "claude files read" 4 $script:defaultReport.counters.claude.files_read
    $projects = @($script:defaultReport.scope.claude_projects) -join "|"
    Assert-True "the harness and the worktree are listed" ($projects.Contains("harness") -and $projects.Contains("worktree:wt1-abc123"))
    Assert-True "the unrelated and excluded folders are not listed" (-not $projects.Contains("other-project") -and -not $projects.Contains("excluded") -and -not $projects.Contains("sibling"))
}

Test-Case "AC-U04 -IncludeProject adds the unrelated folder's totals; excludeKeys wins over -IncludeProject" {
    $included = Get-JsonReport ($defaultArgs + @("-IncludeProject", "C:\fake\other-project"))
    Assert-Scenario $included $golden.include_other_project "include other project"
    Assert-True "the included project is listed by its last segment" (@($included.scope.claude_projects) -join "|").Contains("other-project")
    $excluded = Get-JsonReport ($defaultArgs + @("-IncludeProject", "C:\fake\excluded"))
    Assert-Equal "records with an excluded key included" 11 $excluded.counters.claude.records_counted
    Assert-Equal "claude out with an excluded key included" 856 $excluded.totals.claude.out
}

Test-Case "AC-U04 no sentinel, user name, path or excluded key appears in the text output or the JSON output" {
    $runs = @{
        "text default" = (Invoke-Report $defaultArgs).Out
        "json default" = (Invoke-Report ($defaultArgs + @("-Json"))).Out
        "text include" = (Invoke-Report ($defaultArgs + @("-IncludeProject", "C:\fake\other-project"))).Out
        "json include" = (Invoke-Report ($defaultArgs + @("-IncludeProject", "C:\fake\other-project", "-Json"))).Out
        "text excluded-included" = (Invoke-Report ($defaultArgs + @("-IncludeProject", "C:\fake\excluded"))).Out
        "text no usage" = (Invoke-Report (Get-StdArgs $rootA $claudeNoUsage $testConfig)).Out
    }
    foreach ($name in $runs.Keys) {
        Assert-True "$name has output" ($runs[$name].Length -gt 200)
        Assert-Equal "privacy findings of $name" "" ((Get-PrivacyFindings $runs[$name]) -join "; ")
    }
    Assert-Equal "the key of the unrelated folder is not in the include output" "" ((Get-PrivacyFindings $runs["text include"] @("C--fake-other-project")) -join "; ")
    Assert-True "the unrelated key is not in the default output" (-not $runs["text default"].Contains("fake-other-project") -and -not $runs["text default"].Contains("other-project"))
}

Test-Case "AC-U04 the sentinel scan is not vacuous: a changed script that echoes cwd or the branch is found" {
    $echoCwd = New-MutatedScript "echocwd" '# MUT-ANCHOR: record-parsed' 'Add-Warning "mut" ([string](Get-Node $rec @("cwd")))'
    $findings = Get-PrivacyFindings (Invoke-Report ($defaultArgs) $echoCwd).Out
    Assert-True "echoing cwd is found" ($findings.Count -ge 1)
    $echoBranch = New-MutatedScript "echobranch" '# MUT-ANCHOR: record-parsed' 'Add-Warning "mut" ([string](Get-Node $rec @("gitBranch")))'
    Assert-True "echoing the branch is found" ((Get-PrivacyFindings (Invoke-Report ($defaultArgs) $echoBranch).Out).Count -ge 1)
    $echoContent = New-MutatedScript "echocontent" '# MUT-ANCHOR: record-parsed' 'Add-Warning "mut" ((Get-Node $rec @("message", "content") | ConvertTo-Json -Depth 4 -Compress))'
    Assert-True "echoing the message content is found" ((Get-PrivacyFindings (Invoke-Report ($defaultArgs) $echoContent).Out).Count -ge 1)
}

# ===========================================================================
Write-Host ""
Write-Host "=== AC-U05: the shipped config and the script text ===" -ForegroundColor Cyan

Test-Case "AC-U05 the shipped .ai\usage-report.json is well formed: numeric or null prices, source and date given for any price, the reference model has an entry" {
    Assert-True "the config exists" (Test-Path -LiteralPath $shippedConfig -PathType Leaf)
    $config = [System.IO.File]::ReadAllText($shippedConfig) | ConvertFrom-Json
    Assert-True "source_url is given" (-not [string]::IsNullOrWhiteSpace($config.prices.source_url))
    Assert-True "retrieved is a date" ($config.prices.retrieved -match '^\d{4}-\d{2}-\d{2}$')
    Assert-Equal "currency" "USD" $config.prices.currency
    $seenMatch = @{}
    foreach ($entry in @($config.prices.models)) {
        Assert-True "match is text" ($entry.match -is [string] -and $entry.match.Length -gt 0)
        Assert-True "match is unique: $($entry.match)" (-not $seenMatch.ContainsKey($entry.match))
        $seenMatch[$entry.match] = $true
        foreach ($field in @("input", "output", "cache_write_5m", "cache_write_1h", "cache_read")) {
            Assert-True "$($entry.match) has the field $field" (Test-HasProp $entry $field)
            $value = $entry.$field
            Assert-True "$($entry.match) $field is a number or null" ($null -eq $value -or $value -is [int] -or $value -is [double] -or $value -is [long] -or $value -is [decimal])
            Assert-True "$($entry.match) $field is not negative" ($null -eq $value -or $value -ge 0)
        }
    }
    Assert-True "the reference model has an entry" ($seenMatch.ContainsKey([string]$config.referenceModel))
    Assert-True "excludeLocalModels lists synthetic-test" (@($config.excludeLocalModels) -contains "synthetic-test")
    Assert-True "excludeKeys is a list" (Test-HasProp $config "excludeKeys")
    Assert-True "knownVersions is a list" (@($config.knownVersions).Count -ge 1)
    # package B: the ordered phases of the shipped config
    $phaseNames = @{}
    foreach ($phase in @($config.phases)) {
        Assert-True "a phase has a name" ($phase.name -is [string] -and $phase.name -match '^[A-Za-z0-9._:+-]{1,40}$')
        Assert-True "phase name is unique: $($phase.name)" (-not $phaseNames.ContainsKey($phase.name))
        $phaseNames[$phase.name] = $true
        Assert-True "phase $($phase.name) has a tag or an at time" ((Test-HasProp $phase "tag") -or (Test-HasProp $phase "at"))
    }
    Assert-True "the shipped config lists at least 2 phases" ($phaseNames.Count -ge 2)
}

Test-Case "AC-U05 the shipped config runs: the reference model prices the local tokens (a run against the fixtures)" {
    $report = Get-JsonReport (Get-StdArgs $rootA $claudeA $shippedConfig)
    Assert-True "the local equivalent is a number" ($null -ne $report.totals.local.equivalent)
    Assert-True "the models of the fixtures are not in the shipped config, so they are n/a" ($report.totals.claude.rows_left_out -ge 1)
}

Test-Case "AC-U05 NFR-U01 a static scan finds no price, no model name and no URL in scripts\usage-report.ps1, and the file is ASCII" {
    $findings = New-Object 'System.Collections.Generic.List[string]'
    foreach ($rule in @(
            @{ Re = '\$\s?\d'; What = "a dollar amount" },
            @{ Re = '\b\d+\.\d{2,}\b'; What = "a decimal number of 2 or more places" },
            @{ Re = 'claude-(opus|sonnet|haiku|fable|mythos)'; What = "a Claude model name" },
            @{ Re = 'https?://'; What = "a URL" },
            @{ Re = '/\s*MTok'; What = "a per-MTok price" })) {
        $m = [regex]::Match($scriptText, $rule.Re)
        if ($m.Success) { $findings.Add("$($rule.What): '$($m.Value)'") }
    }
    foreach ($ch in $scriptText.ToCharArray()) { if ([int]$ch -gt 127) { $findings.Add("non-ASCII character"); break } }
    Assert-Equal "findings" "" ($findings -join "; ")
}

# ===========================================================================
Write-Host ""
Write-Host "=== AC-U08: read-only ===" -ForegroundColor Cyan

function Get-TreeFingerprint {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $lines = New-Object 'System.Collections.Generic.List[string]'
        $prefix = $Path.TrimEnd('\') + '\'
        foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($Path, "*", [System.IO.SearchOption]::AllDirectories)) {
            $relative = $entry.Substring($prefix.Length)
            if ([System.IO.Directory]::Exists($entry)) { $lines.Add("dir|" + $relative); continue }
            $stream = [System.IO.File]::Open($entry, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            try { $lines.Add("file|" + $relative + "|" + [System.BitConverter]::ToString($sha.ComputeHash($stream))) }
            finally { $stream.Dispose() }
        }
        return (($lines | Sort-Object) -join "`n")
    }
    finally { $sha.Dispose() }
}

Test-Case "AC-U08 a run changes no fixture, no tracked script or config, no temporary root, and creates nothing in runs\" {
    $before = @{
        fixtures = Get-TreeFingerprint $fixtures
        scripts  = Get-TreeFingerprint (Join-Path $root "scripts")
        ai       = Get-TreeFingerprint (Join-Path $root ".ai")
        work     = Get-TreeFingerprint $work
    }
    $first = Invoke-Report ($defaultArgs + @("-IncludeProject", "C:\fake\other-project"))
    $second = Invoke-Report ($defaultArgs + @("-Json"))
    $third = Invoke-Report ($defaultArgs + @("-ByPhase", "-BySession", "-Since", "2026-03-01", "-Until", "2026-04-01"))
    $fourth = Invoke-Report ($defaultArgs + @("-GroupBy", "week", "-BySession", "-Json"))
    Assert-Equal "exit codes" "0,0,0,0" "$($first.ExitCode),$($second.ExitCode),$($third.ExitCode),$($fourth.ExitCode)"
    foreach ($name in @("fixtures", "scripts", "ai", "work")) {
        $path = $fixtures
        if ($name -eq "scripts") { $path = Join-Path $root "scripts" }
        if ($name -eq "ai") { $path = Join-Path $root ".ai" }
        if ($name -eq "work") { $path = $work }
        Assert-True "$name is unchanged" ((Get-TreeFingerprint $path) -ceq $before[$name])
    }
    Assert-Equal "entries in runs\" 0 @(Get-ChildItem -LiteralPath (Join-Path $rootA "runs") -Force).Count
}

Test-Case "AC-U08 -OutFile: a new file under <root>\runs\ is written; outside runs\ exits 2 and creates nothing; an existing file is not overwritten" {
    $target = Join-Path $rootA "runs\usage.json"
    $run = Invoke-Report ($defaultArgs + @("-Json", "-OutFile", $target))
    Assert-Equal "exit code" 0 $run.ExitCode
    Assert-True "the file exists" (Test-Path -LiteralPath $target -PathType Leaf)
    $written = [System.IO.File]::ReadAllText($target) | ConvertFrom-Json
    Assert-Equal "the file holds the JSON report" 11 $written.counters.claude.records_counted
    Assert-Equal "privacy findings of the written file" "" ((Get-PrivacyFindings ([System.IO.File]::ReadAllText($target))) -join "; ")
    Assert-Equal "privacy findings of stdout" "" ((Get-PrivacyFindings $run.Out) -join "; ")

    $hashBefore = Get-TreeFingerprint (Join-Path $rootA "runs")
    $again = Invoke-Report ($defaultArgs + @("-Json", "-OutFile", $target))
    Assert-Equal "exit code for an existing file" 2 $again.ExitCode
    Assert-True "ERROR first" ($again.Out.StartsWith("ERROR: invalid_arguments:"))
    Assert-True "the existing file is unchanged" ((Get-TreeFingerprint (Join-Path $rootA "runs")) -ceq $hashBefore)

    foreach ($outside in @((Join-Path $work "outside.json"), (Join-Path $rootA "outside.json"), (Join-Path $rootA "runs\..\outside.json"), (Join-Path $rootA "runs\nofolder\x.json"))) {
        $bad = Invoke-Report ($defaultArgs + @("-OutFile", $outside))
        Assert-Equal "exit code for $outside" 2 $bad.ExitCode
        Assert-True "ERROR first for $outside" ($bad.Out.StartsWith("ERROR: invalid_arguments:"))
    }
    Assert-True "nothing was created outside runs\" (-not (Test-Path -LiteralPath (Join-Path $work "outside.json")) -and -not (Test-Path -LiteralPath (Join-Path $rootA "outside.json")))
    Assert-Equal "files in runs\" 1 @(Get-ChildItem -LiteralPath (Join-Path $rootA "runs") -Force).Count
}

Test-Case "AC-U08 a static scan finds no writing, deleting, network or process command in the script outside the -OutFile function" {
    $body = [regex]::Replace($scriptText, '(?s)function Write-ReportFile\s*\{.*?\r?\n    \}', '')
    Assert-True "the -OutFile function was found and removed" ($body.Length -lt $scriptText.Length)
    $findings = New-Object 'System.Collections.Generic.List[string]'
    foreach ($word in @("Set-Content", "Out-File", "Add-Content", "Remove-Item", "Invoke-WebRequest", "Invoke-RestMethod", "Start-Process", "New-Item", "Copy-Item",
            "Move-Item", "Rename-Item", "Clear-Content", "Export-Csv", "Export-Clixml", "Tee-Object", "Invoke-Expression", "WebClient", "HttpClient", "Net.Sockets")) {
        if ($body.Contains($word)) { $findings.Add($word) }
    }
    foreach ($re in @('\[System\.IO\.File\]::(Write|Create|Delete|Copy|Move|Append|Replace|Open)', '\[System\.IO\.Directory\]::(Create|Delete|Move)', 'FileMode\]::(Create|CreateNew|Append|Truncate|OpenOrCreate)', 'FileAccess\]::(Write|ReadWrite)', '\|\s*(iex|sc|ac)\b')) {
        $m = [regex]::Match($body, $re)
        if ($m.Success) { $findings.Add($m.Value) }
    }
    Assert-Equal "findings" "" ($findings -join "; ")
    Assert-True "files are opened with FileShare.ReadWrite" ($scriptText.Contains("FileShare]::ReadWrite"))
    # the only other program the script runs is the read-only git of -ByPhase (FR-U07, FR-U09)
    Assert-Equal "processes started" 1 ([regex]::Matches($scriptText, 'Process\]::Start')).Count
    Assert-Equal "the one program is git" 1 ([regex]::Matches($scriptText, 'FileName = "git"')).Count
    Assert-Equal "git subcommands" 1 ([regex]::Matches($scriptText, '--no-optional-locks for-each-ref')).Count
    foreach ($word in @(" commit ", " tag ", " fetch ", " pull ", " push ", " checkout ", " reset ", " clean ", " gc ")) {
        Assert-True "the git call does not use '$($word.Trim())'" (-not [regex]::IsMatch($scriptText, '(?m)Arguments = .*' + [regex]::Escape($word)))
    }
}

# ===========================================================================
Write-Host ""
Write-Host "=== AC-U09: forms and exit codes ===" -ForegroundColor Cyan

Test-Case "AC-U09 -Json holds the fields of FR-U08 with the golden values" {
    $r = $script:defaultReport
    foreach ($field in @("schema_version", "range", "prices", "rows", "totals", "shares", "counters", "warnings")) { Assert-True "field $field" (Test-HasProp $r $field) }
    Assert-Equal "schema_version" 1 $r.schema_version
    Assert-Equal "prices source" "https://example.invalid/test-pricing" $r.prices.source_url
    Assert-Equal "prices date" "2026-01-01" $r.prices.retrieved
    Assert-Equal "reference model" "claude-sonnet-ref" $r.prices.reference_model
    Assert-True "the rows hold the columns of FR-U05" ((Test-HasProp $r.rows[0] "in") -and (Test-HasProp $r.rows[0] "out") -and (Test-HasProp $r.rows[0] "cache_read") -and (Test-HasProp $r.rows[0] "thinking"))
    foreach ($key in @($golden.default.rows.PSObject.Properties.Name | Where-Object { $_.StartsWith("local|") })) {
        Assert-True "the thinking of the local row $key is empty (not measured)" ($null -eq (Find-Row $r "local" $key.Substring(6)).thinking)
    }
    $sonnetCost = [double](Find-Row $r "claude" "claude-sonnet-test").cost
    Assert-True "money is not rounded to cents in the JSON ($sonnetCost)" ([math]::Abs($sonnetCost - 0.01196) -lt 1e-9 -and $sonnetCost -ne 0.01)
}

Test-Case "AC-U09 the text output holds the caveats (price date, reference model, not a bill) and the three shares" {
    $run = Invoke-Report $defaultArgs
    Assert-Equal "exit code" 0 $run.ExitCode
    foreach ($token in @("not a bill", "2026-01-01", "claude-sonnet-ref", "https://example.invalid/test-pricing", "57.5%", "51.8%", "37.8%", "cache reads", "quality")) {
        Assert-True "the text holds '$token'" ($run.Out.Contains($token))
    }
    foreach ($key in @($golden.default.rows.PSObject.Properties.Name)) {
        Assert-True "the text holds the model of the golden row $key" ($run.Out.Contains($key.Substring($key.IndexOf('|') + 1)))
    }
    Assert-True "money is rounded to cents in the text" ($run.Out.Contains('$0.01') -and -not $run.Out.Contains("0.01196"))
}

Test-Case "AC-U09 a bad argument, an unreadable config, a bad price, a bad root and no readable source exit 2 with ERROR first" {
    $cases = @(
        @{ Name = "unknown argument"; Args = ($defaultArgs + @("-NoSuchOption")); Category = "invalid_arguments" },
        @{ Name = "root does not exist"; Args = (Get-StdArgs (Join-Path $work "nope") $claudeA $testConfig); Category = "invalid_arguments" },
        @{ Name = "config is not JSON"; Args = (Get-StdArgs $rootA $claudeA $configBadJson); Category = "config_unreadable" },
        @{ Name = "price is text"; Args = (Get-StdArgs $rootA $claudeA $configBadPrice); Category = "config_unreadable" },
        @{ Name = "no readable source"; Args = (Get-StdArgs $rootNoSource (Join-Path $work "no-claude-dir") $testConfig); Category = "no_source" })
    foreach ($case in $cases) {
        $run = Invoke-Report $case.Args
        Assert-Equal "exit code of '$($case.Name)'" 2 $run.ExitCode
        $first = @($run.Out -split "\r?\n")[0]
        Assert-True "first line of '$($case.Name)' starts with ERROR: $($case.Category): (got '$first')" ($first.StartsWith("ERROR: " + $case.Category + ":"))
    }
}

Test-Case "AC-U09 a missing local log and a missing price file are warnings with exit 0" {
    $run = Invoke-Report (Get-StdArgs $rootNoLogs $claudeNoLogs (Join-Path $work "no-such-config.json"))
    Assert-Equal "exit code" 0 $run.ExitCode
    Assert-True "the missing local log is a warning" ($run.Out.Contains("WARNING local_log_missing"))
    Assert-True "the missing config is a warning" ($run.Out.Contains("WARNING config_missing"))
    $worktreeOnly = Get-JsonReport $defaultArgs
    $warning = @($worktreeOnly.warnings | Where-Object { $_.code -ceq "local_log_missing" })
    Assert-True "a worktree without a log is named by a short label" ($warning.Count -eq 1 -and $warning[0].text.Contains("worktree:wt2"))
}

Test-Case "AC-U09 the script obeys the suite contract: it parses, has no mandatory parameter and an explicit exit" {
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($reportScript, [ref]$tokens, [ref]$errors)
    Assert-Equal "parse errors" 0 @($errors).Count
    $mandatory = 0
    foreach ($parameter in $ast.ParamBlock.Parameters) {
        foreach ($attribute in $parameter.Attributes) {
            if ($attribute -isnot [System.Management.Automation.Language.AttributeAst]) { continue }
            if ($attribute.TypeName.Name -ne "Parameter") { continue }
            foreach ($named in $attribute.NamedArguments) { if ($named.ArgumentName -eq "Mandatory") { $mandatory++ } }
        }
    }
    Assert-Equal "mandatory parameters" 0 $mandatory
    $exits = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.ExitStatementAst] }, $true))
    Assert-True "an explicit exit" ($exits.Count -ge 1)
    $last = $ast.EndBlock.Statements[$ast.EndBlock.Statements.Count - 1]
    Assert-True "the script ends with an exit statement" ($last -is [System.Management.Automation.Language.ExitStatementAst])
}

# ===========================================================================
# Package B: periods, phases, sessions
# ===========================================================================

$periodArgs = Get-StdArgs $rootP $claudeP $testConfig

# Compares the periods[] of a report with a golden list: labels in order, then the fields the golden lists.
function Assert-Periods {
    param($Periods, $Expected, [string]$Name)
    $actual = @($Periods)
    $wanted = @($Expected)
    Assert-Equal "$Name number of periods" $wanted.Count $actual.Count
    for ($i = 0; $i -lt $wanted.Count; $i++) {
        $e = $wanted[$i]
        $p = $actual[$i]
        Assert-Equal "$Name label $i" $e.label $p.label
        foreach ($side in @("claude", "local")) {
            foreach ($field in $e.$side.PSObject.Properties) {
                $tolerance = 0
                if ($field.Name -ceq "cost" -or $field.Name -ceq "equivalent") { $tolerance = $moneyTolerance }
                Assert-Number "$Name $($e.label) $side $($field.Name)" $field.Value (Get-Prop (Get-Prop $p.totals $side) $field.Name) $tolerance
            }
        }
        if (Test-HasProp $e "share") {
            foreach ($shareName in @("out_share", "cost_share", "all_tokens_share")) {
                $value = Get-Prop $p.shares $shareName
                if ($null -ne $value) { $value = [math]::Round([double]$value, 1, [System.MidpointRounding]::AwayFromZero) }
                Assert-Number "$Name $($e.label) $shareName" $e.share $value 1e-9
            }
        }
    }
}

# Compares the sessions of one source with a golden list: same order, then the listed fields.
function Assert-Sessions {
    param($Sessions, $Expected, [string]$Source, [string]$Name)
    $actual = @($Sessions | Where-Object { $_.source -ceq $Source })
    $wanted = @($Expected)
    Assert-Equal "$Name number of $Source sessions" $wanted.Count $actual.Count
    for ($i = 0; $i -lt $wanted.Count; $i++) {
        $e = $wanted[$i]
        $s = $actual[$i]
        foreach ($field in $e.PSObject.Properties) {
            if ($field.Value -is [string]) { Assert-Equal "$Name $Source session $i $($field.Name)" $field.Value (Get-Prop $s $field.Name) }
            else {
                $tolerance = 0
                if ($field.Name -ceq "cost") { $tolerance = $moneyTolerance }
                Assert-Number "$Name $Source session $i $($field.Name)" $field.Value (Get-Prop $s $field.Name) $tolerance
            }
        }
    }
}

function Skip-Case {
    param([string]$Id)
    $script:skippedIds.Add($Id)
    Write-Host "[SKIP] $Id" -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "=== AC-U07: -Since, -Until, -GroupBy ===" -ForegroundColor Cyan

Test-Case "AC-U07 without a window the period fixtures add up to the golden (so the window cases compare with known totals)" {
    $report = Get-JsonReport $periodArgs
    Assert-Scenario $report $golden.periods_all "periods fixtures" $false
    Assert-Equal "no periods without grouping" 0 @($report.periods).Count
    Assert-Equal "no sessions without -BySession" 0 @($report.sessions).Count
}

Test-Case "AC-U07 -Since is inclusive and -Until is exclusive: records exactly on a bound (Claude and local)" {
    $both = Get-JsonReport ($periodArgs + @("-Since", "2026-03-01", "-Until", "2026-04-01"))
    Assert-Scenario $both $golden.window_since_until "since and until"
    Assert-Equal "filter since" "2026-03-01T00:00:00Z" $both.filter.since
    Assert-Equal "filter until" "2026-04-01T00:00:00Z" $both.filter.until
    $sinceOnly = Get-JsonReport ($periodArgs + @("-Since", "2026-03-02"))
    Assert-Scenario $sinceOnly $golden.window_since_only "since only"
    $untilOnly = Get-JsonReport ($periodArgs + @("-Until", "2026-03-02"))
    Assert-Scenario $untilOnly $golden.window_until_only "until only"
    $timed = Get-JsonReport ($periodArgs + @("-Since", "2026-03-01T23:59:59Z", "-Until", "2026-03-02T00:00:00Z"))
    Assert-Equal "a time window of one second holds the record at 23:59:59" 1 $timed.totals.claude.calls
    Assert-Equal "and no local record" 0 $timed.totals.local.calls
}

Test-Case "AC-U07 a window on the default fixtures: records of one day, and a window after every first sight keeps the duplicates out (de-duplication first)" {
    $until = Get-JsonReport ($defaultArgs + @("-Until", "2026-03-02"))
    Assert-Scenario $until $golden.default_window_until "default until"
    $after = Get-JsonReport ($defaultArgs + @("-Since", "2026-03-05"))
    Assert-Scenario $after $golden.default_window_after_duplicates "default since after"
    Assert-Equal "no rows" 0 @($after.rows).Count
}

Test-Case "AC-U07 -GroupBy day: 23:59:59Z and 00:00:00Z of the next day are different days (golden)" {
    $report = Get-JsonReport ($periodArgs + @("-GroupBy", "day"))
    Assert-Periods $report.periods $golden.group_day "day"
    Assert-Equal "period kind" "day" $report.periods[0].kind
    Assert-Equal "the totals still hold the whole selection" 8 $report.totals.claude.calls
}

Test-Case "AC-U07 -GroupBy week: weeks start on Monday, a Sunday and the next Monday are different weeks (golden)" {
    $report = Get-JsonReport ($periodArgs + @("-GroupBy", "week"))
    Assert-Periods $report.periods $golden.group_week "week"
    Assert-Equal "period kind" "week" $report.periods[0].kind
}

Test-Case "AC-U07 -GroupBy month: months in UTC (golden)" {
    $report = Get-JsonReport ($periodArgs + @("-GroupBy", "month"))
    Assert-Periods $report.periods $golden.group_month "month"
}

Test-Case "AC-U07 the periods of every grouping add up to the all-time total" {
    foreach ($mode in @("day", "week", "month")) {
        $report = Get-JsonReport ($periodArgs + @("-GroupBy", $mode))
        $calls = 0; $out = 0L; $cost = 0.0; $localCalls = 0; $localOut = 0L; $equivalent = 0.0
        foreach ($p in @($report.periods)) {
            $calls += $p.totals.claude.calls; $out += $p.totals.claude.out; $cost += [double]$p.totals.claude.cost
            $localCalls += $p.totals.local.calls; $localOut += $p.totals.local.out; $equivalent += [double]$p.totals.local.equivalent
        }
        Assert-Equal "$mode claude calls" 8 $calls
        Assert-Equal "$mode claude out" 25500 $out
        Assert-Number "$mode claude cost" 0.765 $cost 1e-9
        Assert-Equal "$mode local calls" 5 $localCalls
        Assert-Equal "$mode local out" 3100 $localOut
        Assert-Number "$mode local equivalent" 0.093 $equivalent 1e-9
    }
}

Test-Case "AC-U07 -GroupBy and -Since together: only the window is grouped; -GroupBy none and a missing value are the default" {
    $report = Get-JsonReport ($periodArgs + @("-GroupBy", "month", "-Since", "2026-04-01"))
    Assert-Equal "periods" 1 @($report.periods).Count
    Assert-Equal "label" "2026-04" $report.periods[0].label
    Assert-Equal "calls" 2 $report.periods[0].totals.claude.calls
    $none = Get-JsonReport ($periodArgs + @("-GroupBy", "none"))
    Assert-Equal "none gives no periods" 0 @($none.periods).Count
}

Test-Case "AC-U07 the text report shows one block per period, the window and the grouping" {
    $text = (Invoke-Report ($periodArgs + @("-GroupBy", "week", "-Since", "2026-02-01", "-Until", "2026-06-01"))).Out
    foreach ($token in @("Week of 2026-02-23", "Week of 2026-03-02", "Week of 2026-03-09", "Week of 2026-03-30", "Window (UTC): since 2026-02-01T00:00:00Z (inclusive), until 2026-06-01T00:00:00Z (exclusive)", "Shares: output")) {
        Assert-True "the text holds '$token'" ($text.Contains($token))
    }
}

# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "=== AC-U07: -ByPhase ===" -ForegroundColor Cyan

Test-Case "AC-U07 -ByPhase with at times: phase windows are (previous bound, own bound]; every record is in exactly one phase (golden)" {
    $report = Get-JsonReport ($periodArgs + @("-ByPhase"))
    Assert-Periods $report.periods $golden.group_phase "phase"
    Assert-Equal "kind" "phase" $report.periods[0].kind
    Assert-Equal "the windows are marked approximate" "True" ([string]$report.periods[0].approximate)
    Assert-Equal "interval" "start_exclusive_end_inclusive" $report.periods[1].interval
    Assert-Equal "alpha start" "" ([string]$report.periods[0].start)
    Assert-Equal "beta start is the end of alpha" "2026-02-28T23:59:59Z" $report.periods[1].start
    Assert-Equal "beta end" "2026-03-31T23:59:59Z" $report.periods[1].end
    Assert-Equal "after:gamma has no end" "" ([string]$report.periods[3].end)
    Assert-Equal "filter by_phase" "True" ([string]$report.filter.by_phase)
    Assert-Equal "claude calls add up" 8 (@($report.periods | ForEach-Object { $_.totals.claude.calls } | Measure-Object -Sum).Sum)
    Assert-Equal "local calls add up" 5 (@($report.periods | ForEach-Object { $_.totals.local.calls } | Measure-Object -Sum).Sum)
}

Test-Case "AC-U07 -ByPhase and -GroupBy together: the phases are the rows and a warning says the periods are not shown" {
    $report = Get-JsonReport ($periodArgs + @("-ByPhase", "-GroupBy", "day"))
    Assert-Periods $report.periods $golden.group_phase "phase with group"
    Assert-Equal "group_by_ignored warnings" 1 @($report.warnings | Where-Object { $_.code -ceq "group_by_ignored" }).Count
}

Test-Case "AC-U07 the text report marks the phase windows as approximate" {
    $text = (Invoke-Report ($periodArgs + @("-ByPhase"))).Out
    foreach ($token in @("APPROXIMATE", "Phase alpha", "Phase beta", "Phase gamma", "Phase after:gamma", "tag date is when the tag was set")) {
        Assert-True "the text holds '$token'" ($text.Contains($token))
    }
}

Test-Case "AC-U07 an unknown tag is a warning and its window merges into the next phase" {
    $merged = Write-WorkFile "config-ghost.json" ([regex]::Replace($testConfigText, '"phases"\s*:\s*\[[^\]]*\]',
            '"phases": [ { "name": "first", "at": "2026-02-28T23:59:59Z" }, { "name": "ghost", "tag": "no-such-tag-anywhere" }, { "name": "last", "at": "2026-04-01T00:00:00Z" } ]'))
    $report = Get-JsonReport ((Get-StdArgs $rootP $claudeP $merged) + @("-ByPhase"))
    $labels = @($report.periods | ForEach-Object { $_.label }) -join ","
    Assert-Equal "labels (ghost is gone)" "first,last,after:last" $labels
    Assert-Equal "warnings for the unknown tag" 1 @($report.warnings | Where-Object { $_.code -ceq "phase_unresolved" -and $_.text.Contains("ghost") }).Count
    # first = alpha; last = (02-28T23:59:59, 04-01T00:00:00] = beta + gamma; after = the record of 04-02
    Assert-Equal "first claude calls" 1 $report.periods[0].totals.claude.calls
    Assert-Equal "merged claude calls" 6 $report.periods[1].totals.claude.calls
    Assert-Equal "merged claude out" 19000 $report.periods[1].totals.claude.out
    Assert-Equal "merged local out" 3000 $report.periods[1].totals.local.out
    Assert-Equal "after claude calls" 1 $report.periods[2].totals.claude.calls
}

Test-Case "AC-U07 -ByPhase without any usable phase: a warning and an ungrouped report; a config with a broken phase exits 2" {
    $none = Write-WorkFile "config-nophases.json" ([regex]::Replace($testConfigText, '"phases"\s*:\s*\[[^\]]*\]', '"phases": [ ]'))
    $report = Get-JsonReport ((Get-StdArgs $rootP $claudeP $none) + @("-ByPhase"))
    Assert-Equal "no_phases warnings" 1 @($report.warnings | Where-Object { $_.code -ceq "no_phases" }).Count
    Assert-Equal "periods" 0 @($report.periods).Count
    Assert-Equal "the totals are still there" 8 $report.totals.claude.calls
    $bad = @{
        "no tag and no at" = '"phases": [ { "name": "x" } ]'
        "bad at time"      = '"phases": [ { "name": "x", "at": "not a time" } ]'
        "bad tag"          = '"phases": [ { "name": "x", "tag": "-bad tag" } ]'
        "no name"          = '"phases": [ { "tag": "t" } ]'
        "not a list"       = '"phases": 5'
    }
    foreach ($key in $bad.Keys) {
        $path = Write-WorkFile ("config-phase-" + ($key -replace '\W', "") + ".json") ([regex]::Replace($testConfigText, '"phases"\s*:\s*\[[^\]]*\]', $bad[$key]))
        $run = Invoke-Report ((Get-StdArgs $rootP $claudeP $path) + @("-ByPhase"))
        Assert-Equal "exit code of '$key'" 2 $run.ExitCode
        Assert-True "first line of '$key' starts with ERROR: config_unreadable:" (@($run.Out -split "\r?\n")[0].StartsWith("ERROR: config_unreadable:"))
    }
}

# A temporary git repository with two tags: a lightweight one and an annotated one, at fixed dates.
$gitCommand = Get-Command git -ErrorAction SilentlyContinue
function Invoke-GitFixture {
    param([string]$Directory, [string[]]$GitArguments, [string]$When)
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = "git"
    $startInfo.Arguments = '-C "' + $Directory + '" -c user.name=tester -c user.email=tester@example.invalid -c commit.gpgsign=false -c tag.gpgsign=false ' + ($GitArguments -join ' ')
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    if ($When) {
        $startInfo.EnvironmentVariables["GIT_AUTHOR_DATE"] = $When
        $startInfo.EnvironmentVariables["GIT_COMMITTER_DATE"] = $When
    }
    $process = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $process.StandardInput.Close()
        $outTask = $process.StandardOutput.ReadToEndAsync()
        $errTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(60000)) { try { $process.Kill() } catch { }; throw "git timed out" }
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "git failed with exit code $($process.ExitCode)" }
    }
    finally { $process.Dispose() }
}

if ($null -ne $gitCommand) {
    Test-Case "AC-U07 a tag without an at time is read from git (creator date, UTC): lightweight and annotated tags, an unknown tag in the middle (golden)" {
        $rootG = New-PeriodRoot "rootG"
        $claudeG = Join-Path $work "claudeG"
        Copy-FixtureTree (Join-Path $fixtures "claude-periods") $claudeG (Get-ProjectKeyOf $rootG)
        Invoke-GitFixture $rootG @("init", "--quiet") $null
        Invoke-GitFixture $rootG @("commit", "--quiet", "--allow-empty", "-m", "one") "2026-03-01 12:00:00 +0000"
        Invoke-GitFixture $rootG @("tag", "t-early") $null
        Invoke-GitFixture $rootG @("commit", "--quiet", "--allow-empty", "-m", "two") "2026-03-31 12:00:00 +0000"
        Invoke-GitFixture $rootG @("tag", "-a", "t-late", "-m", "late") "2026-03-31 12:00:00 +0000"
        $configGit = Write-WorkFile "config-git.json" ([regex]::Replace($testConfigText, '"phases"\s*:\s*\[[^\]]*\]',
                '"phases": [ { "name": "early", "tag": "t-early" }, { "name": "missing", "tag": "no-such-tag" }, { "name": "late", "tag": "t-late" } ]'))
        $before = Get-TreeFingerprint (Join-Path $rootG ".git")
        $report = Get-JsonReport ((Get-StdArgs $rootG $claudeG $configGit) + @("-ByPhase"))
        Assert-Equal "the repository is unchanged by the report" $before (Get-TreeFingerprint (Join-Path $rootG ".git"))
        $expected = @($golden.group_phase_git.phases)
        Assert-Equal "number of phases" $expected.Count @($report.periods).Count
        for ($i = 0; $i -lt $expected.Count; $i++) {
            Assert-Equal "label $i" $expected[$i].label $report.periods[$i].label
            Assert-Equal "claude calls of $($expected[$i].label)" $expected[$i].claude.calls $report.periods[$i].totals.claude.calls
            Assert-Equal "claude out of $($expected[$i].label)" $expected[$i].claude.out $report.periods[$i].totals.claude.out
            Assert-Equal "local calls of $($expected[$i].label)" $expected[$i].local.calls $report.periods[$i].totals.local.calls
            Assert-Equal "local out of $($expected[$i].label)" $expected[$i].local.out $report.periods[$i].totals.local.out
        }
        Assert-Equal "early ends at the creator date of the tag" "2026-03-01T12:00:00Z" $report.periods[0].end
        Assert-Equal "late ends at the tagger date" "2026-03-31T12:00:00Z" $report.periods[1].end
        Assert-Equal "warnings for the unknown tag" 1 @($report.warnings | Where-Object { $_.code -ceq "phase_unresolved" -and $_.text.Contains("missing") }).Count
    }
}
else {
    Skip-Case "AC-U07 git tags (git is not installed)"
}

# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "=== AC-U07: -Since, -Until, -GroupBy, -ByPhase: bad arguments ===" -ForegroundColor Cyan

Test-Case "AC-U07 AC-U09 a bad -GroupBy, -Since or -Until exits 2 with ERROR: invalid_arguments: first" {
    $cases = @(
        @{ Name = "GroupBy year"; Args = @("-GroupBy", "year") },
        @{ Name = "Since text"; Args = @("-Since", "yesterday") },
        @{ Name = "Until local format"; Args = @("-Until", "03/04/2026") },
        @{ Name = "Since after Until"; Args = @("-Since", "2026-04-01", "-Until", "2026-03-01") },
        @{ Name = "Since equals Until"; Args = @("-Since", "2026-03-01", "-Until", "2026-03-01") })
    foreach ($case in $cases) {
        $run = Invoke-Report ($periodArgs + $case.Args)
        Assert-Equal "exit code of '$($case.Name)'" 2 $run.ExitCode
        Assert-True "first line of '$($case.Name)' starts with ERROR: invalid_arguments: (got '$(@($run.Out -split "\r?\n")[0])')" (@($run.Out -split "\r?\n")[0].StartsWith("ERROR: invalid_arguments:"))
    }
    $ok = Invoke-Report ($periodArgs + @("-GroupBy", "Week", "-Since", "2026-03-01T00:00:00Z", "-Until", "2026-03-02"))
    Assert-Equal "a capital letter and the time form are accepted" 0 $ok.ExitCode
}

# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "=== -BySession ===" -ForegroundColor Cyan

Test-Case "AC-U07 -BySession: one row per Claude session id and kind, one per local run id, ranked by cost, with counts only (golden)" {
    $report = Get-JsonReport ($periodArgs + @("-BySession"))
    Assert-Sessions $report.sessions $golden.sessions_periods.claude "claude" "periods"
    Assert-Sessions $report.sessions $golden.sessions_periods.local "local" "periods"
    foreach ($s in @($report.sessions)) {
        $names = @($s.PSObject.Properties.Name) -join ","
        Assert-Equal "the fields of a session row" "source,session_id,short_id,kind,project,models,calls,in,cache_write,cache_read,out,cost,cost_kind,rows_left_out" $names
    }
    Assert-Equal "short id of sess-a" "sess-a" (@($report.sessions | Where-Object { $_.session_id -ceq "sess-a" })[0].short_id)
    Assert-Equal "claude sessions first" "claude" $report.sessions[0].source
    Assert-Equal "local sessions last" "local" $report.sessions[@($report.sessions).Count - 1].source
    Assert-Equal "by_session in the filter" "True" ([string]$report.filter.by_session)
}

Test-Case "AC-U07 -BySession on the default fixtures: subagent and main are separate rows, a worktree is a short label, an unpriced model is left out and counted" {
    $report = Get-JsonReport ($defaultArgs + @("-BySession"))
    Assert-Sessions $report.sessions $golden.sessions_default.claude "claude" "default"
    Assert-Sessions $report.sessions $golden.sessions_default.local "local" "default"
    $ids = @($report.sessions | ForEach-Object { $_.session_id })
    Assert-True "the sessions of the sibling, excluded and unrelated folders are not listed" (-not ($ids -contains "s-other"))
    $with = Get-JsonReport ($defaultArgs + @("-BySession", "-IncludeProject", "C:\fake\other-project"))
    Assert-True "-IncludeProject adds the session of the other project" (@($with.sessions | ForEach-Object { $_.session_id }) -contains "s-other")
    $other = @($with.sessions | Where-Object { $_.session_id -ceq "s-other" })[0]
    Assert-Equal "its project label is the last path segment" "other-project" $other.project
}

Test-Case "AC-U07 -BySession: the sessions of a run add up to the totals, and a window applies to them" {
    $report = Get-JsonReport ($periodArgs + @("-BySession"))
    $claudeSessions = @($report.sessions | Where-Object { $_.source -ceq "claude" })
    Assert-Equal "claude calls add up" $report.totals.claude.calls (($claudeSessions | Measure-Object -Property calls -Sum).Sum)
    Assert-Equal "claude out adds up" $report.totals.claude.out (($claudeSessions | Measure-Object -Property out -Sum).Sum)
    $localSessions = @($report.sessions | Where-Object { $_.source -ceq "local" })
    Assert-Equal "local calls add up" $report.totals.local.calls (($localSessions | Measure-Object -Property calls -Sum).Sum)
    $window = Get-JsonReport ($periodArgs + @("-BySession", "-Since", "2026-03-02", "-Until", "2026-03-31"))
    Assert-Equal "one claude session in the window" 1 @($window.sessions | Where-Object { $_.source -ceq "claude" }).Count
    Assert-Equal "it is sess-b" "sess-b" (@($window.sessions | Where-Object { $_.source -ceq "claude" })[0].session_id)
    Assert-Equal "with the one call at 00:00:00 on 03-02" 1 (@($window.sessions | Where-Object { $_.source -ceq "claude" })[0].calls)
}

Test-Case "AC-U07 AC-U04 the text of -BySession shows the short id, the kind and the project label, and says that ids are not content" {
    $text = (Invoke-Report ($periodArgs + @("-BySession"))).Out
    foreach ($token in @("Sessions (counts and cost only", "sess-a", "sess-b", "subagent", "harness", "run-b", "(no run)", "(none)")) {
        Assert-True "the text holds '$token'" ($text.Contains($token))
    }
}

Test-Case "AC-U04 -BySession, -GroupBy and -ByPhase never print a sentinel, a user name, a path, the file name or the key (text and JSON)" {
    $runs = @{
        "periods text sessions" = (Invoke-Report ($periodArgs + @("-BySession"))).Out
        "periods json sessions" = (Invoke-Report ($periodArgs + @("-BySession", "-Json"))).Out
        "periods text phase"    = (Invoke-Report ($periodArgs + @("-ByPhase", "-BySession"))).Out
        "periods json week"     = (Invoke-Report ($periodArgs + @("-GroupBy", "week", "-BySession", "-Json"))).Out
        "default text sessions" = (Invoke-Report ($defaultArgs + @("-BySession"))).Out
        "default json sessions" = (Invoke-Report ($defaultArgs + @("-BySession", "-Json", "-IncludeProject", "C:\fake\other-project"))).Out
    }
    foreach ($name in $runs.Keys) {
        Assert-True "$name has output" ($runs[$name].Length -gt 200)
        Assert-Equal "privacy findings of $name" "" ((Get-PrivacyFindings $runs[$name] @($keyP, "NOSESSION", "agent-1", "p-SENTINEL", "fake-other-project")) -join "; ")
    }
}

Test-Case "AC-U04 a session id that is not id-like is not echoed (the id field never carries text)" {
    $dir = Join-Path $work "claude-badid"
    $keyB = Get-ProjectKeyOf $rootP
    $folder = Join-Path $dir $keyB
    [void][System.IO.Directory]::CreateDirectory($folder)
    $line = '{"type":"assistant","uuid":"b1","timestamp":"2026-03-01T10:00:00.000Z","sessionId":"SENTINEL-CONTENT with spaces and C:\\fake\\path","isSidechain":false,"version":"1.0.0","requestId":"r","message":{"id":"m","model":"claude-sonnet-test","usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}'
    [System.IO.File]::WriteAllText((Join-Path $folder "b.jsonl"), $line + "`r`n")
    $run = Invoke-Report ((Get-StdArgs $rootP $dir $testConfig) + @("-BySession"))
    Assert-Equal "exit code" 0 $run.ExitCode
    Assert-Equal "privacy findings" "" ((Get-PrivacyFindings $run.Out @($keyP)) -join "; ")
    Assert-True "the row is listed under (none)" ($run.Out.Contains("(none)"))
}

# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "=== AC-U11 (offline form): a second method on the fixtures ===" -ForegroundColor Cyan

Test-Case "AC-U11 the second method (non-empty lines, Measure-Object -Sum, distinct message ids read with another JSON reader) equals the report on the period fixtures" {
    $report = Get-JsonReport $periodArgs
    # local: lines of the log minus the excluded, sums of the two fields
    $logLines = @([System.IO.File]::ReadAllLines((Join-Path $rootP "logs\model-calls.jsonl")) | Where-Object { $_.Trim().Length -gt 0 })
    $records = @($logLines | ForEach-Object { $_ | ConvertFrom-Json })
    $real = @($records | Where-Object { $_.model -cne "synthetic-test" })
    Assert-Equal "local calls = non-empty lines minus the excluded" $real.Count $report.totals.local.calls
    Assert-Equal "local in = Measure-Object -Sum" ($real | Measure-Object -Property prompt_eval_count -Sum).Sum $report.totals.local.in
    Assert-Equal "local out = Measure-Object -Sum" ($real | Measure-Object -Property eval_count -Sum).Sum $report.totals.local.out
    # Claude: distinct message ids over all transcript files, ConvertFrom-Json instead of the script's reader
    $seen = @{}
    $inSum = 0L; $outSum = 0L
    foreach ($file in [System.IO.Directory]::GetFiles($claudeP, "*.jsonl", [System.IO.SearchOption]::AllDirectories)) {
        foreach ($line in [System.IO.File]::ReadAllLines($file)) {
            if ($line.Trim().Length -eq 0) { continue }
            $record = $line | ConvertFrom-Json
            if ($record.type -cne "assistant" -or $null -eq $record.message.usage) { continue }
            $id = [string]$record.message.id + "|" + [string]$record.requestId
            if ($seen.ContainsKey($id)) { continue }
            $seen[$id] = $true
            $inSum += [long]$record.message.usage.input_tokens
            $outSum += [long]$record.message.usage.output_tokens
        }
    }
    Assert-Equal "claude calls = distinct message ids" $seen.Count $report.totals.claude.calls
    Assert-Equal "claude in" $inSum $report.totals.claude.in
    Assert-Equal "claude out" $outSum $report.totals.claude.out
}

# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "=== AC-U07: mutations (changed copies of the script must fail the golden) ===" -ForegroundColor Cyan

Test-Case "AC-U07 mutation: an inclusive -Until (the record exactly at the bound is counted) differs from the golden" {
    $mutated = New-MutatedScript "untilinclusive" '$Time -ge $script:UntilTime' '$Time -gt $script:UntilTime'
    $report = Get-JsonReport ($periodArgs + @("-Since", "2026-03-01", "-Until", "2026-04-01")) $mutated
    Assert-Equal "the mutated Claude calls (the golden is 5)" 6 $report.totals.claude.calls
    Assert-Equal "the mutated local calls (the golden is 3)" 4 $report.totals.local.calls
}

Test-Case "AC-U07 mutation: an exclusive -Since (the record exactly at the bound is lost) differs from the golden" {
    $mutated = New-MutatedScript "sinceexclusive" '$Time -lt $script:SinceTime' '$Time -le $script:SinceTime'
    $report = Get-JsonReport ($periodArgs + @("-Since", "2026-03-01", "-Until", "2026-04-01")) $mutated
    Assert-Equal "the mutated Claude calls (the golden is 5)" 4 $report.totals.claude.calls
    Assert-Equal "the mutated local calls (the golden is 3)" 2 $report.totals.local.calls
}

Test-Case "AC-U07 mutation: a phase that excludes its own end (the tag instant) moves the boundary records" {
    $mutated = New-MutatedScript "phaseend" '$Time -le $phases[$i].Bound' '$Time -lt $phases[$i].Bound'
    $report = Get-JsonReport ($periodArgs + @("-ByPhase")) $mutated
    Assert-Equal "alpha claude calls (the golden is 1)" 0 $report.periods[0].totals.claude.calls
}

Test-Case "AC-U07 mutation: weeks that start on Sunday change the week labels" {
    $mutated = New-MutatedScript "weeksunday" '$day.AddDays(-(([int]$day.DayOfWeek + 6) % 7))' '$day.AddDays(-([int]$day.DayOfWeek))'
    $report = Get-JsonReport ($periodArgs + @("-GroupBy", "week")) $mutated
    Assert-True "the first label is no longer the Monday 2026-02-23 (got $($report.periods[0].label))" ($report.periods[0].label -cne "2026-02-23")
}

Test-Case "AC-U07 mutation: filtering before the de-duplication counts a duplicate of a message that began before the window" {
    $mutated = New-MutatedScript "filterfirst" '$claudeSeen[$key] = [pscustomobject]@{ Targets = $null; Vector = $null }' '$null = 0'
    $report = Get-JsonReport ($defaultArgs + @("-Since", "2026-03-05")) $mutated
    Assert-Equal "the mutated Claude calls (the golden is 0)" 2 $report.totals.claude.calls
}

Test-Case "AC-U04 mutation: a session id that falls back to the file name is found by the sentinel scan" {
    $mutated = New-MutatedScript "sessionfile" '(Get-Node $rec @("sessionId")) "(none)"' '(Get-Node $rec @("sessionId")) ([System.IO.Path]::GetFileName($Path))'
    $run = Invoke-Report ($periodArgs + @("-BySession", "-Json")) $mutated
    Assert-True "the file name reached the output" ((Get-PrivacyFindings $run.Out @($keyP)).Count -ge 1)
}

# ---------------------------------------------------------------------------
# Phase 7 package C (FR-712, AC-710): the remote source "remote via harness"
# ---------------------------------------------------------------------------

Write-Host "=== AC-710 (Phase 7): schema 3 records and the remote source ===" -ForegroundColor Cyan

# One schema 2 local record, two schema 3 local records (ollama and a local openai-compatible
# server without prompt_eval_count), three schema 3 remote records of two providers.
$rootR = New-HarnessRoot "rootR" $false
[void][System.IO.Directory]::CreateDirectory((Join-Path $rootR "logs"))
$remoteLog = @(
    '{"timestamp_utc":"2026-12-01T08:00:00.0000000Z","run_id":"run-r","agent":"spec","model":"loc-a","status":"success","duration_ms":1000,"prompt_eval_count":1000,"eval_count":100,"error":"","schema_version":2,"call_id":"r1","profile":"fast","model_called":true}',
    '{"timestamp_utc":"2026-12-01T08:01:00.0000000Z","run_id":"run-r","agent":"spec","model":"loc-a","status":"success","duration_ms":1000,"prompt_eval_count":2000,"eval_count":200,"error":"","schema_version":3,"call_id":"r2","profile":"fast","model_called":true,"provider":"ollama","provider_type":"ollama","location":"local","input_tokens":2000,"output_tokens":200,"cache_read_tokens":null,"cache_write_tokens":null,"reasoning_tokens":null,"cost_usd":0,"cost_source":"none","escalation_step":null,"egress":false}',
    '{"timestamp_utc":"2026-12-01T08:02:00.0000000Z","run_id":"run-r","agent":"developer","model":"loc-b","status":"success","duration_ms":500,"prompt_eval_count":null,"eval_count":null,"error":"","schema_version":3,"call_id":"r3","profile":"p1","model_called":true,"provider":"local-oa","provider_type":"openai-compatible","location":"local","input_tokens":500,"output_tokens":50,"cache_read_tokens":null,"cache_write_tokens":null,"reasoning_tokens":null,"cost_usd":0,"cost_source":"none","escalation_step":1,"egress":false}',
    '{"timestamp_utc":"2026-12-01T08:03:00.0000000Z","run_id":"run-r","agent":"developer","model":"claude-test-model","status":"success","duration_ms":700,"prompt_eval_count":null,"eval_count":null,"error":"","schema_version":3,"call_id":"r4","profile":"cloud","model_called":true,"provider":"cloud","provider_type":"anthropic","location":"remote","input_tokens":1000,"output_tokens":400,"cache_read_tokens":100,"cache_write_tokens":50,"reasoning_tokens":null,"cost_usd":0.005,"cost_source":"price-table","escalation_step":2,"egress":true}',
    '{"timestamp_utc":"2026-12-01T08:04:00.0000000Z","run_id":"run-r","agent":"developer","model":"claude-test-model","status":"error","duration_ms":700,"prompt_eval_count":null,"eval_count":null,"error":"rate_limited","schema_version":3,"call_id":"r5","profile":"cloud","model_called":true,"provider":"cloud","provider_type":"anthropic","location":"remote","input_tokens":2000,"output_tokens":600,"cache_read_tokens":null,"cache_write_tokens":null,"reasoning_tokens":null,"cost_usd":0.007,"cost_source":"price-table","escalation_step":2,"egress":true}',
    '{"timestamp_utc":"2026-12-01T08:05:00.0000000Z","run_id":"run-r","agent":"developer","model":"oa-test-model","status":"success","duration_ms":300,"prompt_eval_count":null,"eval_count":null,"error":"","schema_version":3,"call_id":"r6","profile":"remote-oa","model_called":true,"provider":"remote-oa","provider_type":"openai-compatible","location":"remote","input_tokens":300,"output_tokens":30,"cache_read_tokens":null,"cache_write_tokens":null,"reasoning_tokens":null,"cost_usd":0.0003,"cost_source":"price-table","escalation_step":3,"egress":true}'
)
[System.IO.File]::WriteAllText((Join-Path $rootR "logs\model-calls.jsonl"), (($remoteLog -join "`r`n") + "`r`n"))
$remoteArgs = Get-StdArgs $rootR $claudeEmptyDir $testConfig

# Literal expected values. Local: in 1000+2000+500 = 3500, out 100+200+50 = 350; the local
# equivalent at the reference model (2 and 10 USD per million) is 0.009 + 0.0015 = 0.0105.
# Remote: out 400+600+30 = 1030; in, cache write and cache read 3000+50+100+300 = 3450;
# cost 0.005+0.007+0.0003 = 0.0123.
# out share = 100 * 350 / (350 + 1030); cost share = 100 * 0.0105 / (0.0105 + 0.0123);
# all tokens = 100 * 3850 / (3850 + 3450 + 1030).
$expectedRemoteOutShare = 25.36231884057971
$expectedRemoteCostShare = 46.05263157894737
$expectedRemoteAllShare = 46.21848739495798

Test-Case "AC-710 schema 2 and 3 records: remote records are 'remote via harness' rows, never local; the local share is the literal value; per-provider calls, tokens and cost match" {
    $report = Get-JsonReport $remoteArgs
    Assert-Equal "local rows" "loc-a|2|3000|300,loc-b|1|500|50" ((@($report.rows | Where-Object { $_.source -ceq "local" } | Sort-Object model | ForEach-Object { "$($_.model)|$($_.calls)|$($_.in)|$($_.out)" })) -join ",")
    Assert-Equal "no remote model among the local rows" 0 @($report.rows | Where-Object { $_.source -ceq "local" -and ($_.model -like "*test-model*") }).Count
    $cloud = Find-Row $report "remote" "cloud/claude-test-model"
    Assert-Equal "cloud row" "2|1|3000|1000|50|0|remote_cost" "$($cloud.calls)|$($cloud.failed_calls)|$($cloud.in)|$($cloud.out)|$($cloud.cache_write_5m)|$($cloud.cache_write_1h)|$($cloud.cost_kind)"
    Assert-Equal "cloud cache read" 100 $cloud.cache_read
    Assert-Number "cloud cost" 0.012 $cloud.cost $moneyTolerance
    $oa = Find-Row $report "remote" "remote-oa/oa-test-model"
    Assert-Equal "remote-oa row" "1|0|300|30|0|remote_cost" "$($oa.calls)|$($oa.failed_calls)|$($oa.in)|$($oa.out)|$($oa.cache_read)|$($oa.cost_kind)"
    Assert-Number "remote-oa cost" 0.0003 $oa.cost $moneyTolerance
    Assert-Equal "local totals" "3|3500|350" "$($report.totals.local.calls)|$($report.totals.local.in)|$($report.totals.local.out)"
    Assert-Number "local equivalent" 0.0105 $report.totals.local.equivalent $moneyTolerance
    Assert-Equal "remote totals" "3|1|3300|50|100|1030|0" "$($report.totals.remote.calls)|$($report.totals.remote.failed_calls)|$($report.totals.remote.in)|$($report.totals.remote.cache_write)|$($report.totals.remote.cache_read)|$($report.totals.remote.out)|$($report.totals.remote.rows_left_out)"
    Assert-Number "remote cost" 0.0123 $report.totals.remote.cost $moneyTolerance
    Assert-Number "out share" $expectedRemoteOutShare $report.shares.out_share $moneyTolerance
    Assert-Number "cost share" $expectedRemoteCostShare $report.shares.cost_share $moneyTolerance
    Assert-Number "all tokens share" $expectedRemoteAllShare $report.shares.all_tokens_share $moneyTolerance
    Assert-Equal "counters" "6|3" "$($report.counters.local.records_counted)|$($report.counters.local.remote_records)"
    Assert-Equal "no price_missing warning" 0 @($report.warnings | Where-Object { $_.code -ceq "price_missing" }).Count
}

Test-Case "AC-710 the text report names the remote source and keeps the headline share" {
    $run = Invoke-Report $remoteArgs
    Assert-Equal "exit" 0 $run.ExitCode
    Assert-True "Remote via harness totals line" ($run.Out.Contains("  Remote via harness: 3 calls (1 failed), in 3,300, cache write 50, cache read 100, out 1,030, cost "))
    Assert-True "the remote side note" ($run.Out.Contains("Remote calls made by the harness count on the non-local side, with Claude Code."))
    Assert-True "headline output share 25.4%" ($run.Out.Contains("  Output tokens (headline): 25.4%"))
    Assert-True "a remote table row" ($run.Out -match '(?m)^remote cloud/claude-test-model\s+2 ')
    Assert-True "counters name the remote records" ($run.Out.Contains(", remote via harness 3"))
}

Test-Case "AC-710 a record without cost_usd makes its remote row n/a (left out, warned), never 0; a log without remote records has no remote totals" {
    $rootR2 = New-HarnessRoot "rootR2" $false
    [void][System.IO.Directory]::CreateDirectory((Join-Path $rootR2 "logs"))
    $noCost = $remoteLog[5].Replace('"cost_usd":0.0003', '"cost_usd":null')
    [System.IO.File]::WriteAllText((Join-Path $rootR2 "logs\model-calls.jsonl"), (($remoteLog[0], $remoteLog[3], $noCost) -join "`r`n") + "`r`n")
    $report = Get-JsonReport (Get-StdArgs $rootR2 $claudeEmptyDir $testConfig)
    Assert-True "the row without cost is n/a" ($null -eq (Find-Row $report "remote" "remote-oa/oa-test-model").cost)
    Assert-Number "the priced remote row still counts" 0.005 (Find-Row $report "remote" "cloud/claude-test-model").cost $moneyTolerance
    Assert-Equal "rows left out" 1 $report.totals.remote.rows_left_out
    Assert-True "price_missing names the row" (@($report.warnings | Where-Object { $_.code -ceq "price_missing" -and $_.text -like "remote-oa/oa-test-model*" }).Count -eq 1)
    $plain = Get-JsonReport (Get-StdArgs $rootA $claudeEmptyDir $testConfig)
    Assert-True "no remote totals without remote records" (-not (Test-HasProp $plain.totals "remote"))
}

Test-Case "AC-710 mutation: a report that counts remote records as local fails the literal share" {
    $mutated = New-MutatedScript "remote-as-local" '$isRemote = ($location -is [string] -and $location -ceq "remote")' '$isRemote = $false'
    $report = Get-JsonReport $remoteArgs $mutated
    Assert-Equal "the mutated report has no remote row" 0 @($report.rows | Where-Object { $_.source -ceq "remote" }).Count
    Assert-True "the mutated out share differs from the literal value" ([math]::Abs([double]$report.shares.out_share - $expectedRemoteOutShare) -gt 1)
}

# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "=== AC-U12: README ===" -ForegroundColor Cyan

Test-Case "AC-U12 FR-U10 the README has a Usage report section: the command, the parameters, what the shares mean, the caveats, the price table maintenance" {
    $readme = [System.IO.File]::ReadAllText((Join-Path $root "README.md"))
    $start = $readme.IndexOf("## Usage report")
    Assert-True "the section heading exists" ($start -ge 0)
    $rest = $readme.Substring($start + 5)
    $next = $rest.IndexOf("`n## ")
    $section = $rest
    if ($next -ge 0) { $section = $rest.Substring(0, $next) }
    foreach ($token in @("scripts\usage-report.ps1", "-Since", "-Until", "-GroupBy", "-ByPhase", "-BySession", "-IncludeProject", "-Json", "-OutFile",
            "output tokens", "cost", "all tokens", "cache reads", "list price", "not a bill", "approximate", ".ai\usage-report.json", "source_url", "retrieved", "referenceModel", "excludeKeys", "logs\")) {
        Assert-True "the section holds '$token'" ($section.Contains($token))
    }
}

# ---------------------------------------------------------------------------
# Cleanup and summary
# ---------------------------------------------------------------------------

try {
    $tempBase = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd('\')
    $fullWork = [System.IO.Path]::GetFullPath($work).TrimEnd('\')
    if ((Split-Path -Parent $fullWork) -ieq $tempBase -and (Split-Path -Leaf $fullWork) -like "usage-report-test-*" -and (Test-Path -LiteralPath $fullWork)) {
        Remove-Item -LiteralPath $fullWork -Recurse -Force
    }
}
catch { Write-Host "cleanup warning: the temporary folder could not be removed" -ForegroundColor Yellow }

Write-Host ""
Write-Host ("Passed: {0}" -f $script:passed)
Write-Host ("Failed: {0}" -f $script:failed)
if ($script:skippedIds.Count -gt 0) { Write-Host ("SKIPPED_TESTS: " + ($script:skippedIds -join ", ")) }
if ($script:failed -eq 0) {
    Write-Host "STATUS: PASS" -ForegroundColor Green
    exit 0
}
Write-Host "STATUS: FAIL" -ForegroundColor Red
exit 1
