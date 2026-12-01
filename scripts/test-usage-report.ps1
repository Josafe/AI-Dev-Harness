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
        "local\root-model-calls.jsonl", "local\wt1-model-calls.jsonl", "config.test.json", "expected-summary.json")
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
    foreach ($name in @("default", "include_other_project", "share_cases")) { Assert-True "golden has $name" (Test-HasProp $golden $name) }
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
    Assert-Equal "exit codes" "0,0" "$($first.ExitCode),$($second.ExitCode)"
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
