<#
.SYNOPSIS
    Offline suite of Phase 7 package B: chains, the escalation triggers and the step loop,
    the step records in the manifest, trust and producedBy, the egress record, the legacy
    refusal of a remote profile (AC-705, AC-706, the package B part of AC-708).

.DESCRIPTION
    Every case runs in process against a temporary copy of the harness (New-TempHarness of
    tests\lib\engine-fake-host.ps1, its guards, dot-sourced and not edited). The CLI is the
    copied lib\cli.ps1, called through Invoke-HarnessCli.

    Two kinds of agent stage:
      - mock agent scripts (-StageScripts) driven by a literal behaviour per profile: they
        write the FR-708 step result and the output, and no telemetry at all, so every
        escalation in these rows is decided by the step result file alone;
      - the real propose-change.ps1 with an in-process fake of Invoke-RestMethod (the only
        HTTP call of the default transport): an Ollama step whose model is not installed,
        then an anthropic step with a generated fake key and a temporary opt-in.

    The opt-in file lives under ApplicationData and has no override (FR-713, D-705). The
    temporary copy of lib\providers.ps1 gets one line changed, the base folder of
    Get-ProviderOptInPath, so that the suite never reads or writes the real
    %APPDATA%\ai-harness\remote-optin.json. The tracked file is not changed.

    Phase 8 package A adds the AC-801 cases: static checks of the README items and of the
    console lines of propose-change.ps1 and run-agent.ps1 (each with its mutations), and a
    remote anthropic step of the real run-agent.ps1 through specify on the fake transport.

    -Only <text> runs only the cases whose name contains the text (mutation proofs).
#>
param([string]$Only = "")

$ErrorActionPreference = "Stop"

$scriptsDirectory = $PSScriptRoot
. (Join-Path $scriptsDirectory "..\tests\lib\engine-fake-host.ps1")

$fixturesDirectory = Join-Path $root "tests\fixtures"
$proposalFixtures = Join-Path $fixturesDirectory "proposals"

function Test-Escalation {
    param([string]$Name, [scriptblock]$Body)
    if ($Only -ne "" -and -not $Name.Contains($Only)) { return }
    Test-Case $Name $Body
}

function Get-TextSha {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([System.BitConverter]::ToString($sha.ComputeHash($utf8NoBom.GetBytes($Text)))).Replace("-", "").ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-FileSha {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes($Path)))).Replace("-", "").ToLowerInvariant() }
    finally { $sha.Dispose() }
}

# ---------------------------------------------------------------------------
# The registry of the suite: two local profiles on the implicit ollama provider, a remote
# anthropic profile and a remote openai-compatible profile; chains on the three agents
# that may have one (D-706).
# ---------------------------------------------------------------------------

$script:keyVariable = "AI_HARNESS_P7B_TEST_KEY"
$script:oaKeyVariable = "AI_HARNESS_P7B_TEST_OA_KEY"

function Get-SuiteConfigText {
    param(
        [string]$SpecAgent = '{ "profile": "p1", "chain": ["p1", "p2"] }',
        [string]$ReviewerAgent = '{ "profile": "p1" }',
        [string]$ReviserAgent = '{ "profile": "p1", "chain": ["p1", "p2"] }',
        [string]$DeveloperAgent = '{ "profile": "p1", "chain": ["p1", "p2"] }',
        [string]$Spend = '{ "perRunUsd": 1.0, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }'
    )
    return @"
{
  "schemaVersion": 2,
  "ollama": { "url": "$fakeUrl", "healthTimeoutSec": 15, "maxAttempts": 1, "retryBackoffSec": 0, "warmup": false },
  "defaults": { "profile": "p1", "options": { "temperature": 0.2 }, "safetyMarginRatio": 0.10, "charsPerToken": 4.0, "stripThinking": true },
  "providers": {
    "claude-api": { "type": "anthropic", "apiKeyEnv": "$($script:keyVariable)", "apiVersion": "2026-10-21", "maxAttempts": 1, "retryBackoffSec": 0 },
    "remote-oa": { "type": "openai-compatible", "baseUrl": "https://api.example.test/v1", "apiKeyEnv": "$($script:oaKeyVariable)", "maxAttempts": 1, "retryBackoffSec": 0 }
  },
  "profiles": {
    "p1": { "model": "test-model-one", "contextWindow": 32768, "timeoutSec": 900, "reservedOutputTokens": 4096, "think": "default" },
    "p2": { "model": "test-model-two", "contextWindow": 32768, "timeoutSec": 900, "reservedOutputTokens": 4096, "think": "default" },
    "cloud": { "provider": "claude-api", "model": "claude-test-model", "contextWindow": 200000, "timeoutSec": 600, "reservedOutputTokens": 8192, "charsPerToken": 3.5 },
    "oa": { "provider": "remote-oa", "model": "oa-test-model", "contextWindow": 100000, "timeoutSec": 600, "reservedOutputTokens": 4096, "charsPerToken": 4.0 }
  },
  "agents": {
    "spec": $SpecAgent,
    "spec-reviewer": $ReviewerAgent,
    "spec-reviser": $ReviserAgent,
    "developer": $DeveloperAgent
  },
  "spend": $Spend
}
"@
}

# Package C (FR-711): the price table of the temp harness (literal prices in USD per
# million tokens). -Retrieved defaults to today's UTC date, so no price_table_stale.
function Set-SuitePriceTable {
    param([string]$Retrieved = ([datetime]::UtcNow.ToString("yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture)), [string]$Models = $null)
    if ([string]::IsNullOrEmpty($Models)) {
        $Models = '{ "match": "claude-test-model", "input": 1, "output": 5, "cache_read": 0.1, "cache_write_5m": 1.25 }, { "match": "oa-test-model", "input": 0.5, "output": 2 }'
    }
    $path = Join-Path $harnessRoot ".ai\usage-report.json"
    [System.IO.File]::WriteAllText($path, ('{ "prices": { "retrieved": "' + $Retrieved + '", "currency": "USD", "models": [ ' + $Models + ' ] } }'), $utf8NoBom)
}

# The spend ledger folder of the temp harness, emptied.
function Clear-SuiteLedger {
    $folder = Join-Path $harnessRoot "logs\remote-spend"
    if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force }
}

function Set-SuiteConfig {
    param([string]$Text)
    [System.IO.File]::WriteAllText($harnessConfig, $Text, $utf8NoBom)
    # Guard 1 before every run: the Ollama URL of the temporary harness is the fake URL.
    if (-not (Test-TempHarnessConfig -Path $harnessConfig)) { Stop-Suite "guard 1 rejected the suite configuration" }
}

# ---------------------------------------------------------------------------
# Targets
# ---------------------------------------------------------------------------

$script:targetIndex = 0
$script:specText = $null
$reviewPass = "# Specification Review`r`n`r`n## Status`r`n`r`nPASS`r`n`r`n## Summary`r`n`r`nMock review.`r`n"
$reviewFail = "# Specification Review`r`n`r`n## Status`r`n`r`nFAIL`r`n`r`n## Summary`r`n`r`nMock review.`r`n"

function New-SuiteTarget {
    $script:targetIndex++
    $path = Join-Path $tempRoot ("targets\t" + $script:targetIndex)
    foreach ($directory in @(".ai-harness\specs", "src", ".git")) { [void][System.IO.Directory]::CreateDirectory((Join-Path $path $directory)) }
    [System.IO.File]::WriteAllText((Join-Path $path ".ai-harness\specs\demo.md"), $script:specText, $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $path ".ai-harness\specs\demo.review.md"), $reviewFail, $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $path "src\app.js"), "export function add(a, b) {`n  return a + b;`n}`n", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $path "README.md"), "# Target`n", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $path ".git\HEAD"), "ref: refs/heads/main`n", $utf8NoBom)
    return $path
}

# The hashes of every target file outside .ai-harness (AC-706: the target is unchanged).
function Get-TargetState {
    param([string]$Target)
    $lines = @()
    foreach ($file in [System.IO.Directory]::GetFiles($Target, "*", [System.IO.SearchOption]::AllDirectories)) {
        $relative = $file.Substring($Target.Length + 1)
        if ($relative.StartsWith(".ai-harness\", [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $lines += ($relative + "=" + (Get-FileSha $file))
    }
    return (($lines | Sort-Object) -join "`n")
}

# ---------------------------------------------------------------------------
# The mock agent and validator (in process; -StageScripts)
# ---------------------------------------------------------------------------

$mockAgentSource = @'
param([string]$Agent, [string]$Task, [string]$TaskFile, [string]$Model, [string]$OutputFile, [string]$ContextFile,
    [string]$Profile, [string]$ResultFile, [string]$SpecFile, [string]$ReviewFile, [string]$Mode)

$key = $Profile
if ([string]::IsNullOrEmpty($key)) { $key = "(none)" }
$global:EscalationCalls.Add($key + "|" + [string]$Model + "|" + ([string](-not [string]::IsNullOrEmpty($ResultFile))))
$behaviour = $global:EscalationMock[$key]
if ($null -eq $behaviour) { $behaviour = @{ Output = "MOCK OUTPUT" } }
# Touch: a target file the owner edits while the step runs (stale_context).
if ($behaviour.Touch) { [System.IO.File]::AppendAllText([string]$behaviour.Touch, "// edited`n") }
if ($behaviour.Throw -eq "cancel") { throw (New-Object System.OperationCanceledException "cancelled by the test") }
$status = "ok"
if ($behaviour.Status) { $status = [string]$behaviour.Status }
$utf8 = New-Object System.Text.UTF8Encoding($false)
if (-not [string]::IsNullOrEmpty($ResultFile)) {
    $match = [regex]::Match([System.IO.Path]::GetFileName($ResultFile), '^(?<stage>.+)-(?<attempt>[0-9]+)\.step(?<step>[0-9]+)\.json$')
    $mode = "write"
    if ($behaviour.Result) { $mode = [string]$behaviour.Result }
    if ($mode -eq "garbage") { [System.IO.File]::WriteAllText($ResultFile, "{ not json", $utf8) }
    elseif ($mode -ne "missing") {
        $category = $null
        if ($behaviour.Category) { $category = [string]$behaviour.Category }
        if ($mode -eq "unknown") { $category = "made_up_category" }
        $type = "ollama"; $provider = "ollama"; $location = "local"
        if ($behaviour.ProviderType) { $type = [string]$behaviour.ProviderType; $provider = [string]$behaviour.Provider; $location = [string]$behaviour.Location }
        $warnings = @()
        if ($behaviour.Warnings) { $warnings = @($behaviour.Warnings) }
        $result = [ordered]@{
            schemaVersion = 1; stage = $match.Groups["stage"].Value; attempt = [int]$match.Groups["attempt"].Value; step = [int]$match.Groups["step"].Value
            status = $status; engineCategory = $category; callId = [guid]::NewGuid().ToString(); httpStatus = $null; providerType = $type
            provider = $provider; location = $location; profile = $Profile; model = ("model-of-" + $key); startedAtUtc = "2026-12-05T10:00:00.000Z"
            durationMs = 5; httpAttempts = 1; modelCalled = $true; tokensIn = 10; tokensOut = 5; warnings = $warnings; egress = $null
        }
        [System.IO.File]::WriteAllText($ResultFile, ($result | ConvertTo-Json -Depth 5), $utf8)
    }
}
if ($status -eq "ok") {
    if (-not [string]::IsNullOrEmpty($OutputFile)) { [System.IO.File]::WriteAllText($OutputFile, [string]$behaviour.Output, $utf8) }
    $code = 0
    if ($null -ne $behaviour.Exit) { $code = [int]$behaviour.Exit }
    exit $code
}
if ($behaviour.Throw -eq "error") { throw "mock agent failure" }
exit 1
'@

$mockValidatorSource = @'
param([string]$SpecFile, [string]$Mode)
$global:EscalationValidatorCalls++
$text = [System.IO.File]::ReadAllText($SpecFile)
if ($text.Contains("VALIDATE-EXIT:1")) { exit 1 }
if ($text.Contains("VALIDATE-EXIT:3")) { exit 3 }
exit 0
'@

# ---------------------------------------------------------------------------
# The in-process fake of Invoke-RestMethod (the real children's only HTTP call)
# ---------------------------------------------------------------------------

$global:EscalationHttp = [pscustomobject]@{
    Requests   = New-Object 'System.Collections.Generic.List[object]'
    Tags       = @()
    Anthropic  = $null
    Violations = 0
}

function global:Invoke-RestMethod {
    param($Uri, $Method, $TimeoutSec, $ContentType, $Body, $Headers)
    $state = $global:EscalationHttp
    $headerNames = @()
    if ($null -ne $Headers) { $headerNames = @($Headers.Keys | ForEach-Object { [string]$_ }) }
    $bodyText = $null
    if ($Body -is [byte[]]) { $bodyText = (New-Object System.Text.UTF8Encoding($false)).GetString($Body) }
    $state.Requests.Add([pscustomobject]@{ Uri = [string]$Uri; Method = [string]$Method; HeaderNames = ($headerNames -join ","); BodyText = $bodyText })
    if ([string]$Uri -ceq "http://127.0.0.1:9/api/tags") {
        return [pscustomobject]@{ models = @($state.Tags | ForEach-Object { [pscustomobject]@{ name = [string]$_ } }) }
    }
    if ([string]$Uri -ceq "https://api.anthropic.com/v1/messages" -and $null -ne $state.Anthropic) {
        return ($state.Anthropic | ConvertFrom-Json)
    }
    $state.Violations++
    throw "fake Invoke-RestMethod: no answer for $Uri"
}

# ---------------------------------------------------------------------------
# Running the CLI
# ---------------------------------------------------------------------------

$script:runIndex = 0

function Reset-Mock {
    param([hashtable]$Behaviour = @{})
    $global:EscalationMock = $Behaviour
    $global:EscalationCalls = New-Object 'System.Collections.Generic.List[string]'
    $global:EscalationValidatorCalls = 0
}

function Invoke-SuiteCli {
    param([string]$Command, [System.Collections.Specialized.OrderedDictionary]$Options, [hashtable]$Scripts = $null)
    if (-not (Test-TempHarnessConfig -Path $harnessConfig)) { Stop-Suite "guard 1 rejected the configuration before a run" }
    $result = @{}
    $lines = @(Invoke-HarnessCli -Command $Command -Options $Options -StageScripts $Scripts -Result $result 6>&1 | ForEach-Object { [string]$_ })
    $manifest = $null
    $runDir = $null
    if ($Options.Contains("RunId") -and $Command -cne "proposal check") {
        $runDir = Join-Path $harnessRoot ("runs\" + [string]$Options["RunId"])
        $manifestPath = Join-Path $runDir "manifest.json"
        if ([System.IO.File]::Exists($manifestPath)) { $manifest = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json }
    }
    return [pscustomobject]@{ ExitCode = $result.exitCode; Lines = $lines; Manifest = $manifest; RunDir = $runDir }
}

function New-RunId {
    param([string]$Label)
    $script:runIndex++
    return ("b-" + $script:runIndex + "-" + $Label)
}

function Get-Stages {
    param($Manifest, [string]$Id)
    return @(@($Manifest.stages) | Where-Object { [string]$_.id -ceq $Id })
}

function Get-Steps {
    param($Manifest, [string]$Id)
    $stage = @(Get-Stages $Manifest $Id)[0]
    if ($null -eq $stage -or $null -eq $stage.PSObject.Properties["escalation"] -or $null -eq $stage.escalation) { return @() }
    return @($stage.escalation.steps)
}

function Get-ErrorLine {
    param($Run)
    return [string](@($Run.Lines | Where-Object { $_.StartsWith("ERROR: ") }) | Select-Object -First 1)
}

$script:approvedTarget = $null

function New-ApprovedTarget {
    $target = New-SuiteTarget
    $approve = Invoke-SuiteCli -Command "approve" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Revision = "0"; ApprovedBy = "Owner Test"; RunId = (New-RunId "approve") }) -Scripts @{ validator = $script:mockValidator }
    if ($approve.ExitCode -ne 0) { throw "setup: approve exited $($approve.ExitCode): $($approve.Lines -join ' | ')" }
    return $target
}

function Get-ApprovedTarget {
    if ($null -eq $script:approvedTarget) { $script:approvedTarget = New-ApprovedTarget }
    return $script:approvedTarget
}

function Invoke-MockDevelop {
    param([hashtable]$Behaviour, [string]$Label, [hashtable]$Extra = @{})
    Reset-Mock $Behaviour
    $options = [ordered]@{ TargetPath = (Get-ApprovedTarget); Name = "demo"; Task = "Implement the slug helper."; RunId = (New-RunId $Label) }
    foreach ($key in $Extra.Keys) { $options[$key] = $Extra[$key] }
    return (Invoke-SuiteCli -Command "develop" -Options $options -Scripts @{ developer = $script:mockAgent; validator = $script:mockValidator })
}

function Invoke-MockSpecify {
    param([hashtable]$Behaviour, [string]$Label, [hashtable]$Extra = @{})
    Reset-Mock $Behaviour
    $options = [ordered]@{ TargetPath = (New-SuiteTarget); Name = "fresh"; Task = "Specify the slug helper."; Mode = "requirements"; RunId = (New-RunId $Label) }
    foreach ($key in $Extra.Keys) { $options[$key] = $Extra[$key] }
    return (Invoke-SuiteCli -Command "specify" -Options $options -Scripts @{ runner = $script:mockAgent; validator = $script:mockValidator; reviewer = $script:mockAgent; reviser = $script:mockAgent })
}

function Invoke-MockRevise {
    param([hashtable]$Behaviour, [string]$Label, [hashtable]$Extra = @{})
    Reset-Mock $Behaviour
    $options = [ordered]@{ TargetPath = (New-SuiteTarget); Name = "demo"; Revision = "1"; Task = "Revise the slug helper."; Mode = "requirements"; RunId = (New-RunId $Label) }
    foreach ($key in $Extra.Keys) { $options[$key] = $Extra[$key] }
    return (Invoke-SuiteCli -Command "revise" -Options $options -Scripts @{ reviser = $script:mockAgent; validator = $script:mockValidator })
}

# ---------------------------------------------------------------------------
# The suite
# ---------------------------------------------------------------------------

$savedKeys = @{}
foreach ($variable in @($script:keyVariable, $script:oaKeyVariable)) { $savedKeys[$variable] = [Environment]::GetEnvironmentVariable($variable) }

try {
    Initialize-EngineSuite
    foreach ($name in @("validate-spec.ps1", "propose-change.ps1", "scan-repository.ps1", "build-context.ps1")) {
        Copy-Item -LiteralPath (Join-Path $scriptsDirectory $name) -Destination (Join-Path $harnessRoot "scripts\$name")
    }
    Copy-Item -LiteralPath (Join-Path $scriptsDirectory "lib\run-manifest.schema.json") -Destination (Join-Path $harnessRoot "scripts\lib\run-manifest.schema.json")

    # The opt-in base folder of the copy only (see the description).
    $script:appData = Join-Path $tempRoot "appdata"
    [void][System.IO.Directory]::CreateDirectory($script:appData)
    $providersCopy = Join-Path $harnessRoot "scripts\lib\providers.ps1"
    $providersText = [System.IO.File]::ReadAllText($providersCopy)
    $baseLine = "if ([string]::IsNullOrWhiteSpace(`$base)) { `$base = [Environment]::GetFolderPath('ApplicationData') }"
    if (([regex]::Matches($providersText, [regex]::Escape($baseLine))).Count -ne 1) { Stop-Suite "the opt-in base line of providers.ps1 was not found exactly once" }
    [System.IO.File]::WriteAllText($providersCopy, $providersText.Replace($baseLine, "if ([string]::IsNullOrWhiteSpace(`$base)) { `$base = '" + $script:appData + "' }"), $utf8NoBom)
    # D-727: the default process host of the claude-cli runner in the copy only, replaced by
    # the suite's fake ($global:EscalationCliHost), under the D-721 rules: one line, exactly
    # one match, no test-only parameter. With no fake set, a claude-cli call starts nothing.
    $providersText = [System.IO.File]::ReadAllText($providersCopy)
    $hostLine = "if (`$null -eq `$host_) { `$host_ = New-ProviderCliProcessHost }"
    if (([regex]::Matches($providersText, [regex]::Escape($hostLine))).Count -ne 1) { Stop-Suite "the default process host line of providers.ps1 was not found exactly once (D-727)" }
    [System.IO.File]::WriteAllText($providersCopy, $providersText.Replace($hostLine, "if (`$null -eq `$host_) { `$host_ = `$global:EscalationCliHost }"), $utf8NoBom)
    $global:EscalationCliHost = $null

    $routes = Get-ForbiddenRoutes
    if ($routes.Found.Count -gt 0) { Stop-Suite "guard 4 after the copies: found: $($routes.Found -join ', ')" }
    if (@($routes.RestCalls | Where-Object { $_ -cne "agent-exec.ps1:Invoke-OllamaHttp" }).Count -gt 0) { Stop-Suite "guard 4: Invoke-RestMethod is called from: $($routes.RestCalls -join ', ')" }
    Write-Host "[PASS] guard 4 after the copies: no other HTTP route; Invoke-RestMethod only in the transport" -ForegroundColor Green
    $script:passed++

    $script:mockAgent = Join-Path $tempRoot "mock-agent.ps1"
    $script:mockValidator = Join-Path $tempRoot "mock-validator.ps1"
    [System.IO.File]::WriteAllText($script:mockAgent, $mockAgentSource, $utf8NoBom)
    [System.IO.File]::WriteAllText($script:mockValidator, $mockValidatorSource, $utf8NoBom)
    $script:specText = Read-Utf8 (Join-Path $fixturesDirectory "minimal-valid-spec.md")

    . (Join-Path $harnessRoot "scripts\lib\cli.ps1")
    Set-SuiteConfig (Get-SuiteConfigText)
    Set-SuitePriceTable

    $fixture = @{}
    foreach ($name in @("valid-create.md", "sections-missing.md", "nonascii-path.md", "open-questions.md", "valid-replace.md")) { $fixture[$name] = Read-Utf8 (Join-Path $proposalFixtures $name) }
    $goodSpec = $script:specText
    $invalidSpec = $script:specText + "`r`nVALIDATE-EXIT:1`r`n"
    $questionSpec = $script:specText + "`r`nVALIDATE-EXIT:3`r`n"

    # -----------------------------------------------------------------------
    # AC-705: the trigger table. Step 1 (profile p1) fails with the signal; step 2 is
    # made with the next profile (p2), and succeeds.
    # -----------------------------------------------------------------------

    $engineRows = @(
        @{ Category = "format_invalid"; Trigger = "parse_failure" },
        @{ Category = "timeout"; Trigger = "timeout" },
        @{ Category = "model_not_installed"; Trigger = "load_error" },
        @{ Category = "model_load_failed"; Trigger = "load_error" },
        @{ Category = "transport_unreachable"; Trigger = "load_error" },
        @{ Category = "empty_response"; Trigger = "empty_answer" },
        @{ Category = "thinking_budget_exhausted"; Trigger = "empty_answer" },
        @{ Category = "auth_failed"; Trigger = "provider_error" },
        @{ Category = "rate_limited"; Trigger = "provider_error" },
        @{ Category = "provider_spend_limit"; Trigger = "provider_error" },
        @{ Category = "provider_error"; Trigger = "provider_error" },
        @{ Category = "provider_unavailable"; Trigger = "provider_error" },
        @{ Category = "provider_refused"; Trigger = "provider_error" },
        @{ Category = "http_4xx"; Trigger = "provider_error" },
        @{ Category = "http_5xx"; Trigger = "provider_error" },
        @{ Category = "transport_reset"; Trigger = "provider_error" },
        @{ Category = "transport_other"; Trigger = "provider_error" },
        @{ Category = "context_budget_exceeded"; Trigger = "context_budget" }
    )

    function Assert-Escalated {
        param($Run, [string]$StageId, [string]$Trigger, [string]$Category, [int]$Exit = 0)
        Assert-Equal "exit code ($($Run.Lines | Where-Object { $_.StartsWith('ERROR') }))" $Exit $Run.ExitCode
        $steps = @(Get-Steps $Run.Manifest $StageId)
        Assert-Equal "steps" 2 $steps.Count
        Assert-Equal "step 1" "1|p1|failed|$Trigger|$Category" ("$($steps[0].step)|$($steps[0].profile)|$($steps[0].outcome)|$($steps[0].trigger)|$($steps[0].engineCategory)")
        Assert-Equal "step 2" "2|p2|succeeded|" ("$($steps[1].step)|$($steps[1].profile)|$($steps[1].outcome)|$($steps[1].trigger)")
        Assert-Equal "one stage record" 1 @(Get-Stages $Run.Manifest $StageId).Count
        $calls = @($global:EscalationCalls | Where-Object { $_.StartsWith("p1|") -or $_.StartsWith("p2|") })
        Assert-Equal "calls in chain order" "p1||True,p2||True" ($calls -join ",")
    }

    foreach ($row in $engineRows) {
        Test-Escalation "AC-705 develop-generate: engine $($row.Category) is $($row.Trigger); the second step is made with p2" {
            $run = Invoke-MockDevelop -Label ("eng-" + $row.Category) -Behaviour @{ p1 = @{ Status = "error"; Category = $row.Category }; p2 = @{ Output = $fixture["valid-create.md"] } }
            Assert-Escalated $run "develop-generate" $row.Trigger $row.Category
        }
    }

    Test-Escalation "AC-705 develop-generate: a proposal with a parse error is parse_failure; the second step is made" {
        $run = Invoke-MockDevelop -Label "parse" -Behaviour @{ p1 = @{ Output = $fixture["sections-missing.md"] }; p2 = @{ Output = $fixture["valid-create.md"] } }
        Assert-Escalated $run "develop-generate" "parse_failure" ""
    }

    Test-Escalation "AC-705 develop-generate: a proposal with validation errors only is invalid; the second step is made" {
        $run = Invoke-MockDevelop -Label "invalid" -Behaviour @{ p1 = @{ Output = $fixture["nonascii-path.md"] }; p2 = @{ Output = $fixture["valid-create.md"] } }
        Assert-Escalated $run "develop-generate" "invalid" ""
    }

    $specRows = @(
        @{ Name = "format_invalid"; P1 = @{ Status = "error"; Category = "format_invalid" }; Trigger = "parse_failure"; Category = "format_invalid" },
        @{ Name = "validator exit 1"; P1 = @{ Output = $invalidSpec }; Trigger = "invalid"; Category = "" },
        @{ Name = "timeout"; P1 = @{ Status = "error"; Category = "timeout" }; Trigger = "timeout"; Category = "timeout" },
        @{ Name = "model_not_installed"; P1 = @{ Status = "error"; Category = "model_not_installed" }; Trigger = "load_error"; Category = "model_not_installed" },
        @{ Name = "empty_response"; P1 = @{ Status = "error"; Category = "empty_response" }; Trigger = "empty_answer"; Category = "empty_response" },
        @{ Name = "http_5xx"; P1 = @{ Status = "error"; Category = "http_5xx" }; Trigger = "provider_error"; Category = "http_5xx" },
        @{ Name = "context_budget_exceeded"; P1 = @{ Status = "error"; Category = "context_budget_exceeded" }; Trigger = "context_budget"; Category = "context_budget_exceeded" }
    )
    foreach ($row in $specRows) {
        Test-Escalation "AC-705 spec-generate: $($row.Name) is $($row.Trigger); the second step is made with p2" {
            $run = Invoke-MockSpecify -Label ("spec-" + $row.Trigger) -Behaviour @{ p1 = $row.P1; p2 = @{ Output = $goodSpec }; "(none)" = @{ Output = $reviewPass } }
            Assert-Escalated $run "spec-generate" $row.Trigger $row.Category
            $validate = @(Get-Stages $run.Manifest "spec-validate")
            Assert-Equal "one spec-validate record, exit 0 (the kept step)" "1|0" ("$($validate.Count)|$($validate[0].exitCode)")
        }
        Test-Escalation "AC-705 spec-revise: $($row.Name) is $($row.Trigger); the second step is made with p2" {
            # The reviser fails by throwing (revise-spec.ps1): the mock throws after its result.
            $p1 = @{}
            foreach ($key in $row.P1.Keys) { $p1[$key] = $row.P1[$key] }
            if ($p1.Status -eq "error") { $p1.Throw = "error" }
            $run = Invoke-MockRevise -Label ("rev-" + $row.Trigger) -Behaviour @{ p1 = $p1; p2 = @{ Output = $goodSpec } }
            Assert-Escalated $run "spec-revise" $row.Trigger $row.Category
            $validate = @(Get-Stages $run.Manifest "revised-validate")
            Assert-Equal "one revised-validate record, exit 0 (the kept step)" "1|0" ("$($validate.Count)|$($validate[0].exitCode)")
        }
    }

    Test-Escalation "AC-705 the check runs once per step: a two-step spec-generate calls the validator twice, not three times" {
        $run = Invoke-MockSpecify -Label "validator-count" -Behaviour @{ p1 = @{ Output = $invalidSpec }; p2 = @{ Output = $goodSpec }; "(none)" = @{ Output = $reviewPass } }
        Assert-Equal "exit" 0 $run.ExitCode
        Assert-Equal "validator calls" 2 $global:EscalationValidatorCalls
        $steps = @(Get-Steps $run.Manifest "spec-generate")
        Assert-Equal "checks" "spec-validate|1|failed;spec-validate|0|passed" ((@($steps | ForEach-Object { "$($_.check.kind)|$($_.check.exitCode)|$($_.check.outcome)" })) -join ";")
    }

    # -----------------------------------------------------------------------
    # AC-705: no second step
    # -----------------------------------------------------------------------

    Test-Escalation "AC-705 no second step: a valid proposal" {
        $run = Invoke-MockDevelop -Label "no-valid" -Behaviour @{ p1 = @{ Output = $fixture["valid-create.md"] } }
        Assert-Equal "exit" 0 $run.ExitCode
        Assert-Equal "steps" "1|succeeded" ("$(@(Get-Steps $run.Manifest 'develop-generate').Count)|$((Get-Steps $run.Manifest 'develop-generate')[0].outcome)")
        Assert-Equal "calls" 1 $global:EscalationCalls.Count
    }

    Test-Escalation "AC-705 no second step: a proposal needs_input (exit 3)" {
        $run = Invoke-MockDevelop -Label "no-question" -Behaviour @{ p1 = @{ Output = $fixture["open-questions.md"] } }
        Assert-Equal "exit" 3 $run.ExitCode
        Assert-Equal "calls" 1 $global:EscalationCalls.Count
    }

    Test-Escalation "AC-705 no second step: spec-validate needs_input (exit 3)" {
        $run = Invoke-MockSpecify -Label "no-spec-question" -Behaviour @{ p1 = @{ Output = $questionSpec } }
        Assert-Equal "exit" 3 $run.ExitCode
        Assert-Equal "steps" 1 @(Get-Steps $run.Manifest "spec-generate").Count
        Assert-Equal "runner calls" 1 @($global:EscalationCalls | Where-Object { $_.StartsWith("p") }).Count
    }

    Test-Escalation "AC-705 no second step: a proposal invalid with a target-state error (replace_without_full_context) stops the stage" {
        $run = Invoke-MockDevelop -Label "no-target-state" -Behaviour @{ p1 = @{ Output = $fixture["valid-replace.md"] }; p2 = @{ Output = $fixture["valid-create.md"] } }
        Assert-Equal "exit" 1 $run.ExitCode
        Assert-Equal "error" "validation_failed" $run.Manifest.error.category
        Assert-Equal "calls" 1 $global:EscalationCalls.Count
        $steps = @(Get-Steps $run.Manifest "develop-generate")
        Assert-Equal "step 1" "failed||invalid" ("$($steps[0].outcome)|$($steps[0].trigger)|$($steps[0].check.outcome)")
    }

    Test-Escalation "AC-705 no second step: a proposal invalid with stale_context (the file changed after the context was built) stops the stage" {
        $target = New-ApprovedTarget
        Reset-Mock @{ p1 = @{ Output = $fixture["valid-replace.md"]; Touch = (Join-Path $target "src\app.js") }; p2 = @{ Output = $fixture["valid-create.md"] } }
        $run = Invoke-SuiteCli -Command "develop" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Task = "Rename the parameters."; Include = "src/app.js"; RunId = (New-RunId "no-stale") }) -Scripts @{ developer = $script:mockAgent; validator = $script:mockValidator }
        Assert-Equal "exit ($(Get-ErrorLine $run))" 1 $run.ExitCode
        Assert-Equal "calls" 1 $global:EscalationCalls.Count
        $document = [System.IO.File]::ReadAllText((Join-Path $run.RunDir "proposal\proposal.json")) | ConvertFrom-Json
        Assert-Equal "validation codes" "stale_context" ((@($document.validationErrors) | ForEach-Object { $_.code }) -join ",")
        $steps = @(Get-Steps $run.Manifest "develop-generate")
        Assert-Equal "step 1" "1|failed||invalid" ("$($steps.Count)|$($steps[0].outcome)|$($steps[0].trigger)|$($steps[0].check.outcome)")
    }

    Test-Escalation "AC-705 no second step: context_budget_exceeded as a warning (warn mode) is an ok result" {
        $run = Invoke-MockDevelop -Label "no-budget-warn" -Behaviour @{ p1 = @{ Output = $fixture["valid-create.md"]; Warnings = @("budget_exceeded") }; p2 = @{ Output = $fixture["valid-create.md"] } }
        Assert-Equal "exit" 0 $run.ExitCode
        Assert-Equal "calls" 1 $global:EscalationCalls.Count
    }

    Test-Escalation "AC-705 no second step: a cancelled stage" {
        $run = Invoke-MockDevelop -Label "no-cancel" -Behaviour @{ p1 = @{ Throw = "cancel" }; p2 = @{ Output = $fixture["valid-create.md"] } }
        Assert-Equal "exit" 2 $run.ExitCode
        Assert-Equal "calls" 1 $global:EscalationCalls.Count
    }

    foreach ($mode in @("missing", "garbage", "unknown")) {
        Test-Escalation "AC-705 no second step: a step result that is $mode ends the stage as stage_failed, step_result_unknown" {
            $run = Invoke-MockDevelop -Label ("no-result-" + $mode) -Behaviour @{ p1 = @{ Status = "error"; Category = "timeout"; Result = $mode }; p2 = @{ Output = $fixture["valid-create.md"] } }
            Assert-Equal "exit" 2 $run.ExitCode
            Assert-Equal "calls" 1 $global:EscalationCalls.Count
            Assert-Equal "category" "stage_failed" $run.Manifest.error.category
            Assert-True "message names step_result_unknown: $($run.Manifest.error.message)" ([string]$run.Manifest.error.message).Contains("step_result_unknown")
            $stage = @(Get-Stages $run.Manifest "develop-generate")[0]
            Assert-Equal "stage" "failed|stage_failed" ("$($stage.status)|$($stage.error.category)")
        }
    }

    Test-Escalation "AC-705 no telemetry record at all (the mock writes none): the step result file alone decides, and escalates" {
        $logs = Join-Path $harnessRoot "logs"
        $before = @()
        if ([System.IO.Directory]::Exists($logs)) { $before = @([System.IO.Directory]::GetFiles($logs, "*", [System.IO.SearchOption]::AllDirectories) | ForEach-Object { $_ + "=" + (Get-FileSha $_) }) }
        $run = Invoke-MockDevelop -Label "no-telemetry" -Behaviour @{ p1 = @{ Status = "error"; Category = "timeout" }; p2 = @{ Output = $fixture["valid-create.md"] } }
        Assert-Escalated $run "develop-generate" "timeout" "timeout"
        $after = @()
        if ([System.IO.Directory]::Exists($logs)) { $after = @([System.IO.Directory]::GetFiles($logs, "*", [System.IO.SearchOption]::AllDirectories) | ForEach-Object { $_ + "=" + (Get-FileSha $_) }) }
        Assert-Equal "telemetry unchanged by the run" ($before -join ";") ($after -join ";")
    }

    Test-Escalation "AC-705 every step fails: the stage fails with the last step's category, and the message names the steps tried" {
        $run = Invoke-MockDevelop -Label "all-fail" -Behaviour @{ p1 = @{ Status = "error"; Category = "timeout" }; p2 = @{ Status = "error"; Category = "http_5xx" } }
        Assert-Equal "exit" 2 $run.ExitCode
        Assert-Equal "category" "http_error" $run.Manifest.error.category
        Assert-Equal "engine category" "http_5xx" $run.Manifest.error.engineCategory
        Assert-True "message: $($run.Manifest.error.message)" ([string]$run.Manifest.error.message).EndsWith("(2 steps tried)")
        Assert-Equal "steps" "failed|timeout;failed|provider_error" ((@(Get-Steps $run.Manifest "develop-generate") | ForEach-Object { "$($_.outcome)|$($_.trigger)" }) -join ";")
        Assert-Equal "summary" "True||2|0" ("$($run.Manifest.escalation.enabled)|$($run.Manifest.escalation.disabledBy)|$($run.Manifest.escalation.steps)|$($run.Manifest.escalation.remoteSteps)")
    }

    Test-Escalation "AC-705 a stop category (egress_not_allowed) is no trigger: the step is skipped and the run stops with exit 2" {
        $run = Invoke-MockDevelop -Label "stop" -Behaviour @{ p1 = @{ Status = "error"; Category = "egress_not_allowed" }; p2 = @{ Output = $fixture["valid-create.md"] } }
        Assert-Equal "exit" 2 $run.ExitCode
        Assert-Equal "category" "egress_not_allowed" $run.Manifest.error.category
        Assert-Equal "calls" 1 $global:EscalationCalls.Count
        Assert-Equal "step" "skipped|" ("$((Get-Steps $run.Manifest 'develop-generate')[0].outcome)|$((Get-Steps $run.Manifest 'develop-generate')[0].trigger)")
    }

    foreach ($override in @(
            @{ Name = "-NoEscalation"; Extra = @{ NoEscalation = $true }; Key = "(none)"; DisabledBy = "switch" },
            @{ Name = "-Profile p2"; Extra = @{ Profile = "p2" }; Key = "p2"; DisabledBy = "override" },
            @{ Name = "-Model"; Extra = @{ Model = "test-model-two" }; Key = "(none)"; DisabledBy = "override" })) {
        Test-Escalation "AC-705 $($override.Name) makes one step and the warning escalation_disabled_by_override" {
            $behaviour = @{}
            $behaviour[$override.Key] = @{ Status = "error"; Category = "timeout" }
            $run = Invoke-MockDevelop -Label ("override-" + $override.DisabledBy + $script:runIndex) -Behaviour $behaviour -Extra $override.Extra
            Assert-Equal "exit" 2 $run.ExitCode
            Assert-Equal "calls (no -ResultFile: no plan for a local provider)" 1 $global:EscalationCalls.Count
            Assert-True "warning" (@($run.Manifest.warnings) -ccontains "escalation_disabled_by_override")
            Assert-Equal "summary" "False|$($override.DisabledBy)|0" ("$($run.Manifest.escalation.enabled)|$($run.Manifest.escalation.disabledBy)|$($run.Manifest.escalation.steps)")
            Assert-Equal "category (as before: telemetry has none, so stage_failed)" "stage_failed" $run.Manifest.error.category
        }
    }

    Test-Escalation "AC-705 AI_HARNESS_MODEL turns escalation off too (override)" {
        $env:AI_HARNESS_MODEL = "test-model-two"
        try { $run = Invoke-MockDevelop -Label "override-env" -Behaviour @{ "(none)" = @{ Output = $fixture["valid-create.md"] } } }
        finally { $env:AI_HARNESS_MODEL = $null }
        Assert-Equal "exit" 0 $run.ExitCode
        Assert-Equal "calls" 1 $global:EscalationCalls.Count
        Assert-Equal "summary" "False|override" ("$($run.Manifest.escalation.enabled)|$($run.Manifest.escalation.disabledBy)")
    }

    Test-Escalation "FR-707 -Model and AI_HARNESS_MODEL without -Profile on a non-ollama provider are refused before any call (invalid_arguments, model_override_remote)" {
        Set-SuiteConfig (Get-SuiteConfigText -DeveloperAgent '{ "profile": "cloud" }')
        try {
            $run = Invoke-MockDevelop -Label "override-remote" -Behaviour @{} -Extra @{ Model = "other-model" }
            Assert-Equal "exit" 2 $run.ExitCode
            Assert-True "ERROR line: $(Get-ErrorLine $run)" (Get-ErrorLine $run).StartsWith("ERROR: invalid_arguments: model_override_remote: ")
            Assert-Equal "calls" 0 $global:EscalationCalls.Count
            $env:AI_HARNESS_MODEL = "other-model"
            try { $run = Invoke-MockDevelop -Label "override-remote-env" -Behaviour @{} }
            finally { $env:AI_HARNESS_MODEL = $null }
            Assert-Equal "exit (env)" 2 $run.ExitCode
            Assert-True "ERROR line (env)" (Get-ErrorLine $run).StartsWith("ERROR: invalid_arguments: model_override_remote: ")
            Assert-Equal "calls (env)" 0 $global:EscalationCalls.Count
        }
        finally { Set-SuiteConfig (Get-SuiteConfigText) }
    }

    Test-Escalation "NFR-704 no chain and only the implicit ollama provider: no plan, no -ResultFile, escalation off by no-chain, egress empty" {
        Set-SuiteConfig (Get-SuiteConfigText -DeveloperAgent '{ "profile": "p1" }')
        try {
            $run = Invoke-MockDevelop -Label "no-chain" -Behaviour @{ "(none)" = @{ Output = $fixture["valid-create.md"] } }
            Assert-Equal "exit" 0 $run.ExitCode
            Assert-Equal "calls" "(none)||False" ($global:EscalationCalls -join ",")
            Assert-Equal "summary" "False|no-chain|0|0" ("$($run.Manifest.escalation.enabled)|$($run.Manifest.escalation.disabledBy)|$($run.Manifest.escalation.steps)|$($run.Manifest.escalation.remoteSteps)")
            Assert-Equal "egress" 0 @($run.Manifest.egress).Count
            $stage = @(Get-Stages $run.Manifest "develop-generate")[0]
            Assert-True "no stage escalation" ($null -eq $stage.PSObject.Properties["escalation"])
            Assert-True "no results folder" (-not (Test-Path -LiteralPath (Join-Path $run.RunDir "results")))
            Assert-True "no step folder" (-not (Test-Path -LiteralPath (Join-Path $run.RunDir "proposal\step1")))
            Assert-True "no warning" (-not (@($run.Manifest.warnings) -ccontains "escalation_disabled_by_override"))
        }
        finally { Set-SuiteConfig (Get-SuiteConfigText) }
    }

    # -----------------------------------------------------------------------
    # AC-705: the two-step develop
    # -----------------------------------------------------------------------

    Test-Escalation "AC-705 two-step develop: one develop-generate and one proposal-parse record; proposal\ holds step 2 only; step folders and files exist; proposal check reads proposal\ only" {
        $run = Invoke-MockDevelop -Label "two-step" -Behaviour @{ p1 = @{ Output = $fixture["sections-missing.md"] }; p2 = @{ Output = $fixture["valid-create.md"] } }
        Assert-Equal "exit" 0 $run.ExitCode
        Assert-Equal "develop-generate records" 1 @(Get-Stages $run.Manifest "develop-generate").Count
        Assert-Equal "proposal-parse records" 1 @(Get-Stages $run.Manifest "proposal-parse").Count
        $steps = @(Get-Steps $run.Manifest "develop-generate")
        Assert-Equal "checks" "proposal-parse|invalid;proposal-parse|valid" ((@($steps | ForEach-Object { "$($_.check.kind)|$($_.check.outcome)" })) -join ";")
        foreach ($step in $steps) {
            Assert-Equal "step $($step.step) fields" "ollama|ollama|local|model-of-p$($step.step)" ("$($step.provider)|$($step.providerType)|$($step.location)|$($step.model)")
            $output = Join-Path $run.RunDir ("outputs\develop-generate-1.step" + $step.step + ".raw.md")
            Assert-Equal "step $($step.step) output path" ("outputs\develop-generate-1.step" + $step.step + ".raw.md") $step.output.path
            Assert-Equal "step $($step.step) output hash" (Get-FileSha $output) $step.output.sha256
            Assert-True "step $($step.step) result file" (Test-Path -LiteralPath (Join-Path $run.RunDir ("results\develop-generate-1.step" + $step.step + ".json")))
            Assert-True "proposal\step$($step.step)\proposal.json" (Test-Path -LiteralPath (Join-Path $run.RunDir ("proposal\step" + $step.step + "\proposal.json")))
        }
        Assert-Equal "step 1 output is the step 1 answer" (Get-TextSha $fixture["sections-missing.md"]) $steps[0].output.sha256
        Assert-Equal "proposal\raw.md is step 2" (Get-FileSha (Join-Path $run.RunDir "proposal\step2\raw.md")) (Get-FileSha (Join-Path $run.RunDir "proposal\raw.md"))
        Assert-Equal "proposal\proposal.json is step 2" (Get-FileSha (Join-Path $run.RunDir "proposal\step2\proposal.json")) (Get-FileSha (Join-Path $run.RunDir "proposal\proposal.json"))
        Assert-Equal "manifest proposal" "valid|$(Get-FileSha (Join-Path $run.RunDir 'proposal\proposal.json'))" ("$($run.Manifest.proposal.status)|$($run.Manifest.proposal.sha256)")
        $files = @([System.IO.Directory]::GetFiles((Join-Path $run.RunDir "proposal\files")) | ForEach-Object { [System.IO.Path]::GetFileName($_) + "=" + (Get-FileSha $_) })
        $stepFiles = @([System.IO.Directory]::GetFiles((Join-Path $run.RunDir "proposal\step2\files")) | ForEach-Object { [System.IO.Path]::GetFileName($_) + "=" + (Get-FileSha $_) })
        Assert-Equal "proposal\files are step 2's" ($stepFiles -join ";") ($files -join ";")

        # The step folders are never read: break them, then the preview still passes.
        foreach ($k in @(1, 2)) { [System.IO.File]::WriteAllText((Join-Path $run.RunDir ("proposal\step" + $k + "\proposal.json")), "{ broken", $utf8NoBom) }
        $check = Invoke-SuiteCli -Command "proposal check" -Options ([ordered]@{ TargetPath = (Get-ApprovedTarget); RunId = [string]$run.Manifest.runId })
        Assert-Equal "proposal check exit ($(Get-ErrorLine $check))" 0 $check.ExitCode
    }

    # -----------------------------------------------------------------------
    # AC-706 (mock part): a FAIL verdict is a succeeded step, never a trigger; trust and
    # producedBy for kept steps of every type.
    # -----------------------------------------------------------------------

    Test-Escalation "AC-705 a FAIL review verdict is no trigger: the reviewer's one remote step is succeeded with no trigger" {
        Set-SuiteConfig (Get-SuiteConfigText -ReviewerAgent '{ "profile": "oa" }')
        try {
            # A one-step plan (no chain) passes no -Profile: the mock's key is (none).
            Reset-Mock @{ "(none)" = @{ Output = $reviewFail; Exit = 1; ProviderType = "openai-compatible"; Provider = "remote-oa"; Location = "remote" } }
            $target = New-SuiteTarget
            [System.IO.File]::Delete((Join-Path $target ".ai-harness\specs\demo.review.md"))
            $run = Invoke-SuiteCli -Command "review" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Task = "Review."; Mode = "requirements"; RunId = (New-RunId "review-fail") }) -Scripts @{ reviewer = $script:mockAgent }
            Assert-Equal "exit (FAIL verdict)" 1 $run.ExitCode
            $steps = @(Get-Steps $run.Manifest "spec-review")
            Assert-Equal "one step" 1 $steps.Count
            Assert-Equal "step" "oa|remote-oa|openai-compatible|remote|succeeded|" ("$($steps[0].profile)|$($steps[0].provider)|$($steps[0].providerType)|$($steps[0].location)|$($steps[0].outcome)|$($steps[0].trigger)")
            Assert-Equal "verdict" "FAIL" (@(Get-Stages $run.Manifest "spec-review")[0].verdict)
            Assert-Equal "calls" 1 $global:EscalationCalls.Count
        }
        finally { Set-SuiteConfig (Get-SuiteConfigText) }
    }

    foreach ($kept in @(
            @{ Type = "ollama"; Provider = "ollama"; Location = "local" },
            @{ Type = "openai-compatible"; Provider = "remote-oa"; Location = "remote" },
            @{ Type = "claude-cli"; Provider = "claude-plan"; Location = "remote" })) {
        Test-Escalation "AC-706 kept step $($kept.Type): every model artifact and the proposal document are untrusted-draft with the right producedBy; verification[] is empty" {
            $p2 = @{ Output = $fixture["valid-create.md"] }
            if ($kept.Type -cne "ollama") { $p2.ProviderType = $kept.Type; $p2.Provider = $kept.Provider; $p2.Location = $kept.Location }
            $run = Invoke-MockDevelop -Label ("trust-" + $kept.Type) -Behaviour @{ p1 = @{ Status = "error"; Category = "timeout" }; p2 = $p2 }
            Assert-Equal "exit" 0 $run.ExitCode
            $expected = "$($kept.Provider)|$($kept.Type)|$($kept.Location)|model-of-p2|2"
            foreach ($artifact in @($run.Manifest.artifacts)) {
                Assert-Equal "$($artifact.role) trust" "untrusted-draft" $artifact.trust
                Assert-Equal "$($artifact.role) producedBy" $expected ("$($artifact.producedBy.provider)|$($artifact.producedBy.providerType)|$($artifact.producedBy.location)|$($artifact.producedBy.model)|$($artifact.producedBy.step)")
            }
            Assert-Equal "artifact roles" "proposal-raw,proposal" ((@($run.Manifest.artifacts) | ForEach-Object { $_.role }) -join ",")
            $document = [System.IO.File]::ReadAllText((Join-Path $run.RunDir "proposal\proposal.json")) | ConvertFrom-Json
            Assert-Equal "document trust" "untrusted-draft" $document.trust
            Assert-Equal "document producedBy" $expected ("$($document.producedBy.provider)|$($document.producedBy.providerType)|$($document.producedBy.location)|$($document.producedBy.model)|$($document.producedBy.step)")
            Assert-Equal "verification" 0 @($run.Manifest.verification).Count
        }
    }

    Test-Escalation "AC-706 specify: the spec artifact of a chain run is untrusted-draft with the kept step's producedBy" {
        $run = Invoke-MockSpecify -Label "trust-spec" -Behaviour @{ p1 = @{ Status = "error"; Category = "timeout" }; p2 = @{ Output = $goodSpec; ProviderType = "openai-compatible"; Provider = "remote-oa"; Location = "remote" }; "(none)" = @{ Output = $reviewPass } }
        Assert-Equal "exit" 0 $run.ExitCode
        $spec = @(@($run.Manifest.artifacts) | Where-Object { $_.role -ceq "spec" })[0]
        Assert-Equal "spec" "untrusted-draft|remote-oa|openai-compatible|remote|2" ("$($spec.trust)|$($spec.producedBy.provider)|$($spec.producedBy.providerType)|$($spec.producedBy.location)|$($spec.producedBy.step)")
        $review = @(@($run.Manifest.artifacts) | Where-Object { $_.role -ceq "review" })[0]
        Assert-Equal "review (no plan: the implicit ollama provider)" "untrusted-draft|ollama|ollama|local|1" ("$($review.trust)|$($review.producedBy.provider)|$($review.producedBy.providerType)|$($review.producedBy.location)|$($review.producedBy.step)")
    }

    Test-Escalation "AC-706 static: no assignment of trust reads a provider, a location, a model or a step" {
        $files = @([System.IO.Directory]::GetFiles((Join-Path $scriptsDirectory "lib"), "*.ps1")) + @([System.IO.Directory]::GetFiles($scriptsDirectory, "*.ps1") | Where-Object { -not [System.IO.Path]::GetFileName($_).StartsWith("test-") })
        $found = 0
        $bad = @()
        foreach ($file in $files) {
            $tokens = $null; $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
            $values = @()
            foreach ($table in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true)) {
                foreach ($pair in $table.KeyValuePairs) {
                    if ($pair.Item1 -is [System.Management.Automation.Language.StringConstantExpressionAst] -and [string]$pair.Item1.Value -ceq "trust") { $values += $pair.Item2.Extent.Text }
                }
            }
            foreach ($assignment in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)) {
                if ($assignment.Left.Extent.Text -match '(?i)(\.|\$)trust$') { $values += $assignment.Right.Extent.Text }
            }
            foreach ($value in $values) {
                $found++
                if ($value -match '(?i)provider|location|model|step|producedBy|remote|local') { $bad += ([System.IO.Path]::GetFileName($file) + ": " + $value) }
            }
        }
        Assert-True "trust assignments found ($found)" ($found -ge 10)
        Assert-Equal "trust assignments that read a provider, location, model or step" "" ($bad -join " | ")
    }

    # -----------------------------------------------------------------------
    # AC-706 and AC-708 with the real propose-change.ps1: an Ollama step whose model is
    # not installed (load_error), then a remote anthropic step with the opt-in.
    # -----------------------------------------------------------------------

    Test-Escalation "AC-706/AC-708 real children: local step load_error, then the anthropic step is made with the opt-in; egress[] holds the FR-714 fields and no content" {
        Set-SuiteConfig (Get-SuiteConfigText -DeveloperAgent '{ "profile": "p1", "chain": ["p1", "cloud"] }')
        $key = "fake-" + [guid]::NewGuid().ToString("N")
        [Environment]::SetEnvironmentVariable($script:keyVariable, $key)
        try {
            $target = New-SuiteTarget
            $approve = Invoke-SuiteCli -Command "approve" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Revision = "0"; ApprovedBy = "Owner Test"; RunId = (New-RunId "approve-real") }) -Scripts @{ validator = $script:mockValidator }
            Assert-Equal "approve" 0 $approve.ExitCode
            $optInPath = Join-Path $script:appData "ai-harness\remote-optin.json"
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($optInPath))
            $optIn = [ordered]@{ schemaVersion = 1; targets = @([ordered]@{ root = $target; providers = @("claude-api"); parts = @("template", "project-instructions", "agent-contract", "agent-role", "approved-specification", "repository-context", "task"); approvedBy = "Owner Test"; approvedAtUtc = "2026-12-01T10:00:00Z"; expiresAtUtc = "2099-01-01T00:00:00Z" }) }
            [System.IO.File]::WriteAllText($optInPath, (ConvertTo-Json -InputObject $optIn -Depth 6), $utf8NoBom)
            $optInSha = Get-FileSha $optInPath

            $global:EscalationHttp.Requests.Clear()
            $global:EscalationHttp.Violations = 0
            $global:EscalationHttp.Tags = @("some-other-model")
            $answer = [ordered]@{ id = "msg_1"; type = "message"; role = "assistant"; content = @([ordered]@{ type = "text"; text = $fixture["valid-create.md"] }); stop_reason = "end_turn"; usage = [ordered]@{ input_tokens = 120; output_tokens = 40 } }
            $global:EscalationHttp.Anthropic = ConvertTo-Json -InputObject $answer -Depth 6
            $stateBefore = Get-TargetState $target
            $task = "Implement the slug helper of the approved specification."
            $runId = New-RunId "real"
            $run = Invoke-SuiteCli -Command "develop" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Task = $task; RunId = $runId })
            Assert-Equal "exit ($(Get-ErrorLine $run))" 0 $run.ExitCode
            Assert-Equal "fake violations" 0 $global:EscalationHttp.Violations
            Assert-Equal "requests" "http://127.0.0.1:9/api/tags,https://api.anthropic.com/v1/messages" (($global:EscalationHttp.Requests.ToArray() | ForEach-Object { $_.Uri }) -join ",")

            $steps = @(Get-Steps $run.Manifest "develop-generate")
            Assert-Equal "step 1" "p1|ollama|ollama|local|test-model-one|failed|load_error|model_not_installed|False" ("$($steps[0].profile)|$($steps[0].provider)|$($steps[0].providerType)|$($steps[0].location)|$($steps[0].model)|$($steps[0].outcome)|$($steps[0].trigger)|$($steps[0].engineCategory)|$($steps[0].egress)")
            Assert-Equal "step 2" "cloud|claude-api|anthropic|remote|claude-test-model|succeeded||True" ("$($steps[1].profile)|$($steps[1].provider)|$($steps[1].providerType)|$($steps[1].location)|$($steps[1].model)|$($steps[1].outcome)|$($steps[1].trigger)|$($steps[1].egress)")
            # Package C (FR-711): 120 x 1 + 40 x 5 USD per million tokens = 0.00032 USD.
            Assert-Equal "step 2 tokens and cost" "120|40|0.00032|price-table|0.00032" ("$($steps[1].tokensIn)|$($steps[1].tokensOut)|$($steps[1].costUsd)|$($steps[1].costSource)|$($steps[1].countedUsd)")
            Assert-Equal "step 1 output" "" ([string]$steps[0].output)
            Assert-Equal "step 2 output hash is the copied output's" (Get-FileSha (Join-Path $run.RunDir ([string]$steps[1].output.path))) $steps[1].output.sha256
            Assert-Equal "step 2 output is proposal\raw.md" (Get-FileSha (Join-Path $run.RunDir "proposal\raw.md")) $steps[1].output.sha256
            Assert-Equal "summary" "True||2|1" ("$($run.Manifest.escalation.enabled)|$($run.Manifest.escalation.disabledBy)|$($run.Manifest.escalation.steps)|$($run.Manifest.escalation.remoteSteps)")

            # FR-714: the egress entry, with literal hashes of what the fake received.
            Assert-Equal "egress entries" 1 @($run.Manifest.egress).Count
            $entry = @($run.Manifest.egress)[0]
            $names = @($entry.PSObject.Properties | ForEach-Object { $_.Name }) -join ","
            Assert-Equal "egress keys" "stage,attempt,step,provider,providerType,endpointHost,model,sentAtUtc,systemSha256,promptSha256,bytes,parts,contextFiles,optInSha256,notCovered" $names
            Assert-Equal "egress head" "develop-generate|1|2|claude-api|anthropic|api.anthropic.com|claude-test-model" ("$($entry.stage)|$($entry.attempt)|$($entry.step)|$($entry.provider)|$($entry.providerType)|$($entry.endpointHost)|$($entry.model)")
            $request = $global:EscalationHttp.Requests.ToArray()[1]
            $body = $request.BodyText | ConvertFrom-Json
            $sentPrompt = [string]@($body.messages)[0].content
            if ($sentPrompt -eq "") { $sentPrompt = [string](@(@($body.messages)[0].content)[0].text) }
            Assert-Equal "systemSha256 is the hash of the sent system text" (Get-TextSha ([string]$body.system)) $entry.systemSha256
            Assert-Equal "promptSha256 is the hash of the sent prompt" (Get-TextSha $sentPrompt) $entry.promptSha256
            Assert-Equal "bytes" ($utf8NoBom.GetByteCount([string]$body.system) + $utf8NoBom.GetByteCount($sentPrompt)) $entry.bytes
            # Phase 7 polish (QA m-5): literal values for this fixed fixture (the suite's fixture
            # inputs, the approved minimal spec, the task above and the developer prompt template),
            # so that a wrong hash function or a changed prompt cannot pass by comparing the code
            # with itself. They change only when the template or a fixture changes.
            Assert-Equal "systemSha256 (literal)" "f17c202d782eb006a5cc484d6afbd7b8f71fc0fa0c57a74188e6fe2034c325bc" $entry.systemSha256
            Assert-Equal "promptSha256 (literal)" "40de4581b290ffb317ba5828336971ef784a27edea3c7fb58de103027ac18bca" $entry.promptSha256
            Assert-Equal "bytes (literal)" 1668 $entry.bytes
            Assert-Equal "optInSha256" $optInSha $entry.optInSha256
            Assert-Equal "notCovered (HTTP type)" 0 @($entry.notCovered).Count
            Assert-Equal "contextFiles (no context in this run)" 0 @($entry.contextFiles).Count
            Assert-True "parts listed" (@($entry.parts).Count -ge 3)
            foreach ($part in @($entry.parts)) { Assert-True "part $($part.name) has a hash" ([string]$part.sha256 -match '^[0-9a-f]{64}$') }
            Assert-True "the task part is listed" (@(@($entry.parts) | Where-Object { $_.name -ceq "task" }).Count -eq 1)
            Assert-Equal "header names only, the key in x-api-key" "x-api-key,anthropic-version" (@($request.HeaderNames.Split(",") | Where-Object { $_ -ne "" -and $_ -ne "content-type" }) -join ",")
            $manifestText = [System.IO.File]::ReadAllText((Join-Path $run.RunDir "manifest.json"))
            Assert-True "no content in the manifest (task text)" (-not $manifestText.Contains($task))
            Assert-True "no key in the manifest" (-not $manifestText.Contains($key))
            foreach ($file in [System.IO.Directory]::GetFiles($run.RunDir, "*", [System.IO.SearchOption]::AllDirectories)) {
                Assert-True "no key in $file" (-not ([System.IO.File]::ReadAllText($file)).Contains($key))
            }

            # AC-706: trust and producedBy, the target unchanged, no verification.
            $expected = "claude-api|anthropic|remote|claude-test-model|2"
            foreach ($artifact in @($run.Manifest.artifacts)) {
                Assert-Equal "$($artifact.role) trust" "untrusted-draft" $artifact.trust
                Assert-Equal "$($artifact.role) producedBy" $expected ("$($artifact.producedBy.provider)|$($artifact.producedBy.providerType)|$($artifact.producedBy.location)|$($artifact.producedBy.model)|$($artifact.producedBy.step)")
            }
            $document = [System.IO.File]::ReadAllText((Join-Path $run.RunDir "proposal\proposal.json")) | ConvertFrom-Json
            Assert-Equal "document" "untrusted-draft|$expected" ("$($document.trust)|$($document.producedBy.provider)|$($document.producedBy.providerType)|$($document.producedBy.location)|$($document.producedBy.model)|$($document.producedBy.step)")
            Assert-Equal "verification" 0 @($run.Manifest.verification).Count
            Assert-Equal "target unchanged outside .ai-harness" $stateBefore (Get-TargetState $target)

            # FR-709: status -Json and the text line.
            $status = Invoke-SuiteCli -Command "status" -Options ([ordered]@{ RunId = $runId; Json = $true })
            $summary = ($status.Lines -join "`n") | ConvertFrom-Json
            Assert-Equal "status -Json" "True|2|1|1" ("$($summary.escalation.enabled)|$($summary.escalation.steps)|$($summary.escalation.remoteSteps)|$($summary.egress)")
            Assert-True "status -Json spend key" ($null -ne $summary.PSObject.Properties["spend"])
            Assert-Equal "status -Json spend" "0.00032||1|1|5" ("$($summary.spend.countedUsd)|$($summary.spend.reportedUsd)|$($summary.spend.remoteSteps)|$($summary.spend.perRunUsd)|$($summary.spend.perDayUsd)")
            $text = Invoke-SuiteCli -Command "status" -Options ([ordered]@{ RunId = $runId })
            Assert-True "text line" (@($text.Lines) -ccontains "escalation: 2 steps, 1 remote, 0.00032 USD counted")

            # AC-707 breadth (Phase 7 polish, QA m-1): the key, in plain text and in Base64, is
            # also absent from every run file, from status (-Json and text) and from doctor
            # (-Json and text), the commands a person reads after a remote step.
            $keyBase64 = [System.Convert]::ToBase64String($utf8NoBom.GetBytes($key))
            $savedPath = $env:Path
            $emptyBin = Join-Path $tempRoot "empty-bin"
            [void][System.IO.Directory]::CreateDirectory($emptyBin)
            try {
                $env:Path = $emptyBin
                $doctorJson = Invoke-SuiteCli -Command "doctor" -Options ([ordered]@{ Json = $true })
                $doctorText = Invoke-SuiteCli -Command "doctor" -Options ([ordered]@{})
            }
            finally {
                $env:Path = $savedPath
                $global:EscalationHttp.Violations = 0
                # doctor caches /api/tags per process: a later case with other tags must not see this one's.
                Reset-AgentExecState
            }
            # 1 is the doctor's "a model is missing" (the fake lists another model); 2 would be a broken registry or server.
            Assert-True "doctor -Json exit is 0 or 1 (got $($doctorJson.ExitCode))" (@(0, 1) -contains $doctorJson.ExitCode)
            $outputs = [ordered]@{
                "status -Json" = ($status.Lines -join "`n")
                "status"       = ($text.Lines -join "`n")
                "doctor -Json" = ($doctorJson.Lines -join "`n")
                "doctor"       = ($doctorText.Lines -join "`n")
                "manifest"     = $manifestText
            }
            foreach ($file in [System.IO.Directory]::GetFiles($run.RunDir, "*", [System.IO.SearchOption]::AllDirectories)) { $outputs[$file] = [System.IO.File]::ReadAllText($file) }
            foreach ($name in $outputs.Keys) {
                Assert-True "no plain key in $name" ($outputs[$name].IndexOf($key, [System.StringComparison]::Ordinal) -lt 0)
                Assert-True "no Base64 key in $name" ($outputs[$name].IndexOf($keyBase64, [System.StringComparison]::Ordinal) -lt 0)
            }
            Assert-True "status -Json is searched (not empty)" ($outputs["status -Json"].Length -gt 20)
            Assert-True "doctor -Json is searched (not empty)" ($outputs["doctor -Json"].Length -gt 20)
        }
        finally {
            [Environment]::SetEnvironmentVariable($script:keyVariable, $savedKeys[$script:keyVariable])
            $global:EscalationHttp.Anthropic = $null
            Set-SuiteConfig (Get-SuiteConfigText)
        }
    }

    Test-Escalation "AC-708 a remote step without the opt-in entry is not made: egress_not_allowed, exit 2, no request, no egress entry" {
        Set-SuiteConfig (Get-SuiteConfigText -DeveloperAgent '{ "profile": "cloud" }')
        [Environment]::SetEnvironmentVariable($script:keyVariable, ("fake-" + [guid]::NewGuid().ToString("N")))
        try {
            $optInPath = Join-Path $script:appData "ai-harness\remote-optin.json"
            if (Test-Path -LiteralPath $optInPath) { Remove-Item -LiteralPath $optInPath -Force }
            $global:EscalationHttp.Requests.Clear()
            $run = Invoke-SuiteCli -Command "develop" -Options ([ordered]@{ TargetPath = (Get-ApprovedTarget); Name = "demo"; Task = "Implement."; RunId = (New-RunId "no-optin") })
            Assert-Equal "exit" 2 $run.ExitCode
            Assert-Equal "category" "egress_not_allowed" $run.Manifest.error.category
            Assert-Equal "requests" 0 $global:EscalationHttp.Requests.Count
            Assert-Equal "egress" 0 @($run.Manifest.egress).Count
            $steps = @(Get-Steps $run.Manifest "develop-generate")
            Assert-Equal "one skipped step" "1|skipped|False" ("$($steps.Count)|$($steps[0].outcome)|$($steps[0].egress)")
            Assert-Equal "remote steps made" 0 $run.Manifest.escalation.remoteSteps
        }
        finally {
            [Environment]::SetEnvironmentVariable($script:keyVariable, $savedKeys[$script:keyVariable])
            Set-SuiteConfig (Get-SuiteConfigText)
        }
    }

    Test-Escalation "AC-708 a legacy script called directly with a remote profile refuses it (egress_not_allowed), no request" {
        Set-SuiteConfig (Get-SuiteConfigText)
        [Environment]::SetEnvironmentVariable($script:keyVariable, ("fake-" + [guid]::NewGuid().ToString("N")))
        try {
            $global:EscalationHttp.Requests.Clear()
            $output = Join-Path $tempRoot "legacy-out.md"
            foreach ($case in @(
                    @{ Script = "propose-change.ps1"; Arguments = @{ SpecFile = (Join-Path (Get-ApprovedTarget) ".ai-harness\specs\demo.md"); OutputFile = $output; Task = "Implement."; Profile = "cloud" } },
                    @{ Script = "run-agent.ps1"; Arguments = @{ Agent = "spec"; Task = "Specify."; OutputFile = $output; Profile = "cloud" } })) {
                $arguments = $case.Arguments
                $global:LASTEXITCODE = $null
                $lines = @(& (Join-Path $harnessRoot ("scripts\" + $case.Script)) @arguments 6>&1 | ForEach-Object { [string]$_ })
                Assert-Equal "$($case.Script) exit" 1 $global:LASTEXITCODE
                Assert-True "$($case.Script) category line" (@($lines) -ccontains "Category: egress_not_allowed")
                Assert-True "$($case.Script) no output" (-not (Test-Path -LiteralPath $output))
            }
            Assert-Equal "requests" 0 $global:EscalationHttp.Requests.Count
        }
        finally { [Environment]::SetEnvironmentVariable($script:keyVariable, $savedKeys[$script:keyVariable]) }
    }

    # -----------------------------------------------------------------------
    # AC-709 and AC-712 (package C) through the CLI with the real propose-change.ps1:
    # exit 5 and the ERROR line, the day from the ledger, price_missing, the fail-closed
    # ledger, a stop in the middle of a chain, the run total across steps. Literal prices:
    # claude-test-model 0 USD input and 5 USD output per million tokens with 8192 reserved
    # output tokens (0.04096 USD per attempt); oa-test-model 0 and 2 with 4096 (0.008192).
    # -----------------------------------------------------------------------

    $script:spendModels = '{ "match": "claude-test-model", "input": 0, "output": 5 }, { "match": "oa-test-model", "input": 0, "output": 2 }'

    function Write-SuiteOptIn {
        param([string]$Target, [string[]]$Providers = @("claude-api", "remote-oa"))
        $path = Get-ProviderOptInPath -ApplicationDataRoot $null
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        $document = [ordered]@{ schemaVersion = 1; targets = @([ordered]@{ root = $Target; providers = @($Providers); parts = @("template", "project-instructions", "agent-contract", "agent-role", "approved-specification", "repository-context", "task"); approvedBy = "Owner Test"; approvedAtUtc = "2026-12-01T10:00:00Z"; expiresAtUtc = "2099-01-01T00:00:00Z" }) }
        [System.IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $document -Depth 6), $utf8NoBom)
    }

    function Write-SuiteLedger {
        param([string[]]$Lines)
        $folder = Join-Path $harnessRoot "logs\remote-spend"
        [void][System.IO.Directory]::CreateDirectory($folder)
        $path = Join-Path $folder ([datetime]::UtcNow.ToString("yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture) + ".jsonl")
        [System.IO.File]::WriteAllText($path, (($Lines -join "`n") + "`n"), $utf8NoBom)
    }

    # One develop run with the real children and the spend fixture. -Spend is the config's
    # spend section; -Anthropic the fake's answer ($null: the fake throws, a provider error).
    function Invoke-SpendDevelop {
        param([string]$Label, [string]$Developer = '{ "profile": "cloud" }', [string]$Spend, [string]$Models = $script:spendModels, [switch]$KeepLedger, $Anthropic = "ok")
        Set-SuiteConfig (Get-SuiteConfigText -DeveloperAgent $Developer -Spend $Spend)
        Set-SuitePriceTable -Models $Models
        if (-not $KeepLedger) { Clear-SuiteLedger }
        $target = Get-ApprovedTarget
        Write-SuiteOptIn -Target $target
        $global:EscalationHttp.Requests.Clear()
        $global:EscalationHttp.Tags = @("some-other-model")
        $global:EscalationHttp.Anthropic = $null
        if ($Anthropic -ceq "ok") {
            $answer = [ordered]@{ id = "msg_1"; type = "message"; role = "assistant"; content = @([ordered]@{ type = "text"; text = $fixture["valid-create.md"] }); stop_reason = "end_turn"; usage = [ordered]@{ input_tokens = 120; output_tokens = 40 } }
            $global:EscalationHttp.Anthropic = ConvertTo-Json -InputObject $answer -Depth 6
        }
        return (Invoke-SuiteCli -Command "develop" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Task = "Implement the slug helper."; RunId = (New-RunId $Label) }))
    }

    function Get-AnthropicRequests {
        return @($global:EscalationHttp.Requests.ToArray() | Where-Object { $_.Uri -ceq "https://api.anthropic.com/v1/messages" }).Count
    }

    # The CLI's protocol ERROR line; a stage script's own console line ("ERROR: Agent
    # execution failed.", an Ollama message) is not one.
    function Get-ProtocolErrorLine {
        param($Run)
        return [string](@($Run.Lines | Where-Object { $_ -cmatch '\AERROR: [a-z_]+: ' }) | Select-Object -First 1)
    }

    function Assert-SpendStop {
        param($Run, [string]$Line)
        Assert-Equal "exit ($(Get-ProtocolErrorLine $Run))" 5 $Run.ExitCode
        Assert-Equal "ERROR line" $Line (Get-ProtocolErrorLine $Run)
        Assert-True "MANIFEST: last" ([string]$Run.Lines[-1]).StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal)
        Assert-Equal "manifest" "failed|5|spend_limit_exceeded" ("$($Run.Manifest.status)|$($Run.Manifest.exitCode)|$($Run.Manifest.error.category)")
        $check = Test-HarnessManifest -Manifest $Run.Manifest
        Assert-True "the manifest validates ($(@($check.errors) -join ', '))" $check.valid
    }

    $savedSpendKeys = @{ $script:keyVariable = [Environment]::GetEnvironmentVariable($script:keyVariable); $script:oaKeyVariable = [Environment]::GetEnvironmentVariable($script:oaKeyVariable) }
    [Environment]::SetEnvironmentVariable($script:keyVariable, ("fake-" + [guid]::NewGuid().ToString("N")))
    [Environment]::SetEnvironmentVariable($script:oaKeyVariable, ("fake-" + [guid]::NewGuid().ToString("N")))
    try {
        Test-Escalation "AC-709 CLI: an estimate that passes perRunUsd by 0.01 USD is not made: exit 5, the ERROR line names run, MANIFEST last, no request" {
            $run = Invoke-SpendDevelop -Label "spend-run" -Spend '{ "perRunUsd": 0.03096, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }'
            Assert-SpendStop $run "ERROR: spend_limit_exceeded: run spend limit 0.03096 USD; counted 0.00 USD; next attempt needs about 0.04096 USD"
            Assert-Equal "anthropic requests" 0 (Get-AnthropicRequests)
            $steps = @(Get-Steps $run.Manifest "develop-generate")
            Assert-Equal "one skipped step" "1|skipped|spend_limit_exceeded|0|none|False" ("$($steps.Count)|$($steps[0].outcome)|$($steps[0].engineCategory)|$($steps[0].countedUsd)|$($steps[0].costSource)|$($steps[0].egress)")
            Assert-Equal "run spend" "0||0|0.03096|5" ("$($run.Manifest.spend.countedUsd)|$($run.Manifest.spend.reportedUsd)|$($run.Manifest.spend.remoteSteps)|$($run.Manifest.spend.perRunUsd)|$($run.Manifest.spend.perDayUsd)")
            Assert-Equal "egress" 0 @($run.Manifest.egress).Count
        }

        Test-Escalation "AC-709 CLI: an attempt exactly at perRunUsd is made: exit 0, the step's cost from the price table, the run spend summary" {
            $run = Invoke-SpendDevelop -Label "spend-exact" -Spend '{ "perRunUsd": 0.04096, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }'
            Assert-Equal "exit ($(Get-ErrorLine $run))" 0 $run.ExitCode
            Assert-Equal "anthropic requests" 1 (Get-AnthropicRequests)
            $steps = @(Get-Steps $run.Manifest "develop-generate")
            # 40 output tokens x 5 USD per million.
            Assert-Equal "step cost" "0.0002|price-table|0.0002" ("$($steps[0].costUsd)|$($steps[0].costSource)|$($steps[0].countedUsd)")
            Assert-Equal "run spend" "0.0002|1|0" ("$($run.Manifest.spend.countedUsd)|$($run.Manifest.spend.remoteSteps)|$($run.Manifest.spend.dayCountedUsdAtStart)")
        }

        Test-Escalation "AC-709 CLI: the day from today's ledger: exit 5 naming day; dayCountedUsdAtStart is the ledger's total" {
            Clear-SuiteLedger
            Write-SuiteLedger -Lines @('{"kind":"settle","runId":"earlier","stage":"develop-generate","attempt":1,"step":1,"httpAttempt":1,"countedUsd":4.97,"reportedUsd":null,"costSource":"price-table","atUtc":"2026-12-06T00:00:00.000Z"}')
            $run = Invoke-SpendDevelop -Label "spend-day" -Spend '{ "perRunUsd": 1.0, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }' -KeepLedger
            Assert-SpendStop $run "ERROR: spend_limit_exceeded: day spend limit 5.00 USD; counted 4.97 USD; next attempt needs about 0.04096 USD"
            Assert-Equal "dayCountedUsdAtStart" "4.97" "$($run.Manifest.spend.dayCountedUsdAtStart)"
            Assert-Equal "anthropic requests" 0 (Get-AnthropicRequests)
            Clear-SuiteLedger
        }

        Test-Escalation "AC-709 CLI: a remote model without a price: exit 5 with price_missing, no request" {
            $run = Invoke-SpendDevelop -Label "spend-price" -Spend '{ "perRunUsd": 1.0, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }' -Models '{ "match": "oa-test-model", "input": 0, "output": 2 }'
            Assert-SpendStop $run "ERROR: spend_limit_exceeded: price_missing: the model claude-test-model has no price in .ai\usage-report.json"
            Assert-Equal "anthropic requests" 0 (Get-AnthropicRequests)
        }

        Test-Escalation "AC-709 CLI fail-closed: a ledger folder that cannot be written makes no request and exits 5 (ledger_unwritable)" {
            Clear-SuiteLedger
            $folder = Join-Path $harnessRoot "logs\remote-spend"
            [void][System.IO.Directory]::CreateDirectory((Join-Path $harnessRoot "logs"))
            [System.IO.File]::WriteAllText($folder, "not a folder", $utf8NoBom)
            try {
                $run = Invoke-SpendDevelop -Label "spend-ledger" -Spend '{ "perRunUsd": 1.0, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }' -KeepLedger
                Assert-Equal "exit" 5 $run.ExitCode
                Assert-True "ERROR line ($(Get-ProtocolErrorLine $run))" (Get-ProtocolErrorLine $run).StartsWith("ERROR: spend_limit_exceeded: ledger_", [System.StringComparison]::Ordinal)
                Assert-Equal "anthropic requests" 0 (Get-AnthropicRequests)
                Assert-Equal "dayCountedUsdAtStart (no ledger file exists, so nothing is counted today)" "0" "$($run.Manifest.spend.dayCountedUsdAtStart)"
            }
            finally { Remove-Item -LiteralPath $folder -Force }
        }

        Test-Escalation "AC-709 CLI: the spend runs out in the middle of a chain: the local step is recorded, the remote step is not made, exit 5" {
            $run = Invoke-SpendDevelop -Label "spend-chain" -Developer '{ "profile": "p1", "chain": ["p1", "cloud"] }' -Spend '{ "perRunUsd": 0.01, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }'
            Assert-SpendStop $run "ERROR: spend_limit_exceeded: run spend limit 0.01 USD; counted 0.00 USD; next attempt needs about 0.04096 USD"
            $steps = @(Get-Steps $run.Manifest "develop-generate")
            Assert-Equal "steps" "p1:failed:load_error:0|cloud:skipped::0" (($steps | ForEach-Object { "$($_.profile):$($_.outcome):$($_.trigger):$($_.countedUsd)" }) -join "|")
            Assert-Equal "anthropic requests" 0 (Get-AnthropicRequests)
        }

        Test-Escalation "AC-709 CLI: the run total crosses steps: a failed anthropic attempt counts at its estimate (0.04096), so the next remote step (0.008192) passes perRunUsd 0.045" {
            $run = Invoke-SpendDevelop -Label "spend-cross" -Developer '{ "profile": "cloud", "chain": ["cloud", "oa"] }' -Spend '{ "perRunUsd": 0.045, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }' -Anthropic $null
            Assert-SpendStop $run "ERROR: spend_limit_exceeded: run spend limit 0.045 USD; counted 0.04096 USD; next attempt needs about 0.008192 USD"
            $steps = @(Get-Steps $run.Manifest "develop-generate")
            Assert-Equal "steps" "cloud:failed:0.04096:none|oa:skipped:0:none" (($steps | ForEach-Object { "$($_.profile):$($_.outcome):$($_.countedUsd):$($_.costSource)" }) -join "|")
            Assert-Equal "run spend" "0.04096|1" ("$($run.Manifest.spend.countedUsd)|$($run.Manifest.spend.remoteSteps)")
            Assert-Equal "anthropic requests" 1 (Get-AnthropicRequests)
            $global:EscalationHttp.Violations = 0
        }

        # Phase 7 polish (QA m-3, FR-718): the console of a remote step names the provider, its
        # type and its location, and never "Ollama".
        Test-Escalation "m-3 the console of a remote step names the provider (type, location) in the sending line, and not Ollama" {
            $run = Invoke-SpendDevelop -Label "console-ok" -Spend '{ "perRunUsd": 1.0, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }'
            Assert-Equal "exit ($(Get-ErrorLine $run))" 0 $run.ExitCode
            Assert-Equal "anthropic requests" 1 (Get-AnthropicRequests)
            Assert-True "the sending line names claude-api (anthropic, remote)" (@($run.Lines) -ccontains "Sending task to claude-api (anthropic, remote)...")
            Assert-Equal "lines that name Ollama as the destination" "" ((@($run.Lines | Where-Object { $_ -cmatch 'Sending task to Ollama|OLLAMA ERROR' })) -join " | ")
        }

        Test-Escalation "m-3 the error frame of a failed remote step says PROVIDER ERROR, and not OLLAMA ERROR" {
            $run = Invoke-SpendDevelop -Label "console-err" -Spend '{ "perRunUsd": 1.0, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }' -Anthropic $null
            Assert-True "the sending line names claude-api" (@($run.Lines) -ccontains "Sending task to claude-api (anthropic, remote)...")
            Assert-True "frame start" (@($run.Lines) -ccontains "=== PROVIDER ERROR ===")
            Assert-True "frame end" (@($run.Lines) -ccontains "=== END PROVIDER ERROR ===")
            Assert-Equal "lines that name Ollama as the destination" "" ((@($run.Lines | Where-Object { $_ -cmatch 'Sending task to Ollama|OLLAMA ERROR' })) -join " | ")
            $global:EscalationHttp.Violations = 0
        }

        # Phase 8 package A (AC-801): run-agent.ps1 with a remote step. Called directly, the
        # script has no step context and Invoke-AgentModel refuses the remote profile
        # (egress_not_allowed, the AC-708 case above). Through the CLI it gets -ResultFile, so
        # the spec-generate step of specify is a real run-agent.ps1 step on the fake transport.
        Test-Escalation "AC-801 run-agent.ps1 through specify: a remote anthropic step prints the provider name, type and remote; no Ollama line, no remote URL, no key name or key" {
            Set-SuiteConfig (Get-SuiteConfigText -SpecAgent '{ "profile": "cloud" }')
            Set-SuitePriceTable
            Clear-SuiteLedger
            Reset-Mock @{ "(none)" = @{ Output = $reviewPass } }
            $target = New-SuiteTarget
            Write-SuiteOptIn -Target $target
            $global:EscalationHttp.Requests.Clear()
            $global:EscalationHttp.Violations = 0
            $answer = [ordered]@{ id = "msg_1"; type = "message"; role = "assistant"; content = @([ordered]@{ type = "text"; text = $goodSpec }); stop_reason = "end_turn"; usage = [ordered]@{ input_tokens = 120; output_tokens = 40 } }
            $global:EscalationHttp.Anthropic = ConvertTo-Json -InputObject $answer -Depth 6
            $key = [Environment]::GetEnvironmentVariable($script:keyVariable)
            try {
                $run = Invoke-SuiteCli -Command "specify" -Options ([ordered]@{ TargetPath = $target; Name = "fresh"; Task = "Specify the slug helper."; Mode = "requirements"; RunId = (New-RunId "console-spec") }) -Scripts @{ validator = $script:mockValidator; reviewer = $script:mockAgent; reviser = $script:mockAgent }
                Assert-Equal "exit ($(Get-ErrorLine $run))" 0 $run.ExitCode
                Assert-Equal "fake violations" 0 $global:EscalationHttp.Violations
                Assert-Equal "anthropic requests" 1 (Get-AnthropicRequests)
                $steps = @(Get-Steps $run.Manifest "spec-generate")
                Assert-Equal "the spec-generate step is the remote one" "1|cloud|claude-api|anthropic|remote|succeeded|True" ("$($steps.Count)|$($steps[0].profile)|$($steps[0].provider)|$($steps[0].providerType)|$($steps[0].location)|$($steps[0].outcome)|$($steps[0].egress)")
                Assert-True "the sending line names claude-api (anthropic, remote)" (@($run.Lines) -ccontains "Sending task to claude-api (anthropic, remote)...")
                Assert-Equal "lines that name Ollama" "" ((@($run.Lines | Where-Object { $_ -cmatch 'Ollama|OLLAMA' })) -join " | ")
                Assert-Equal "lines with the remote endpoint" "" ((@($run.Lines | Where-Object { $_.Contains("https://") -or $_.Contains("api.anthropic.com") })) -join " | ")
                Assert-Equal "lines with the key variable's name" "" ((@($run.Lines | Where-Object { $_.Contains($script:keyVariable) -or $_.Contains("apiKeyEnv") })) -join " | ")
                Assert-Equal "lines with the key" "" ((@($run.Lines | Where-Object { $_.Contains($key) })) -join " | ")
                # O-A1 (owner decision, package A2): the legacy "Server:" line is printed only
                # for an ollama step, so a remote step prints no such line and no URL at all.
                Assert-Equal "lines that start with Server:" "" ((@($run.Lines | Where-Object { $_ -cmatch '^Server:' })) -join " | ")
                Assert-Equal "lines with any URL" "" ((@($run.Lines | Where-Object { $_ -cmatch '[A-Za-z][A-Za-z0-9+.-]*://' })) -join " | ")
            }
            finally {
                $global:EscalationHttp.Anthropic = $null
                $global:EscalationHttp.Violations = 0
                Set-SuiteConfig (Get-SuiteConfigText)
            }
        }

        # Phase 8 package A (AC-801): static checks of the README items of FR-801 item 1.
        # Expected values are literal; a text is passed in, so the mutations below use the
        # same function.
        function Get-Ac801ReadmeFindings {
            param([string]$Text)
            $found = New-Object 'System.Collections.Generic.List[string]'
            $lines = @($Text -split "\r?\n")
            # The lines of the section that starts with the heading line $Heading, up to the next
            # heading of the same or a higher level.
            $section = {
                param([string]$Heading)
                $level = ($Heading -split ' ')[0].Length
                $start = [array]::IndexOf($lines, $Heading)
                if ($start -lt 0) { return $null }
                $out = New-Object 'System.Collections.Generic.List[string]'
                for ($i = $start + 1; $i -lt $lines.Count; $i++) {
                    if ($lines[$i] -match '^(#+) ' -and $Matches[1].Length -le $level) { break }
                    $out.Add($lines[$i])
                }
                return @($out.ToArray())
            }
            $commands = & $section "### Commands"
            if ($null -eq $commands) { $found.Add("README has no section '### Commands'") }
            else {
                foreach ($command in @("specify", "revise", "develop")) {
                    $rows = @($commands | Where-Object { $_.StartsWith("| ``$command`` |", [System.StringComparison]::Ordinal) })
                    if ($rows.Count -ne 1) { $found.Add("Commands table: $($rows.Count) rows for $command") }
                    elseif (-not $rows[0].Contains("-NoEscalation")) { $found.Add("Commands table: the $command row lacks -NoEscalation") }
                }
                $switches = @($lines | Where-Object { $_ -cmatch '^An option is ' -and $_.Contains(" are switches.") })
                if ($switches.Count -ne 1 -or -not $switches[0].Contains("``-NoEscalation``")) { $found.Add("the switch sentence lacks -NoEscalation") }
            }
            $exits = & $section "### Exit codes, categories and output lines"
            if ($null -eq $exits) { $found.Add("README has no section '### Exit codes, categories and output lines'") }
            else {
                $list = @($exits | Where-Object { $_.StartsWith("``manifest.exitCode`` equals the process exit code. A failure has one category", [System.StringComparison]::Ordinal) })
                if ($list.Count -ne 1) { $found.Add("the category list paragraph was found $($list.Count) times") }
                else {
                    foreach ($category in @("auth_failed", "rate_limited", "provider_spend_limit", "provider_refused", "provider_error", "provider_unavailable", "provider_unreachable", "credential_missing", "egress_not_allowed", "spend_limit_exceeded")) {
                        if (-not $list[0].Contains("``$category``")) { $found.Add("the category list lacks $category") }
                    }
                    if (-not $list[0].Contains("Phase 7 adds ten")) { $found.Add("the category list lacks 'Phase 7 adds ten'") }
                }
            }
            $usage = & $section "## Usage report"
            if ($null -eq $usage) { $found.Add("README has no section '## Usage report'") }
            else {
                $remote = @($usage | Where-Object { $_.StartsWith("**Remote via harness (Phase 7).**", [System.StringComparison]::Ordinal) })
                if ($remote.Count -ne 1) { $found.Add("Usage report: the paragraph 'Remote via harness (Phase 7)' was found $($remote.Count) times") }
                elseif (-not ($remote[0].Contains("``location`` ``remote``") -and $remote[0].Contains("remote via harness"))) { $found.Add("Usage report: the remote paragraph does not name location remote and the source 'remote via harness'") }
            }
            return @($found.ToArray())
        }

        Test-Escalation "AC-801 static: the README has -NoEscalation in the Commands table, the ten Phase 7 categories, the remote source in Usage report; five mutations are found" {
            $readme = [System.IO.File]::ReadAllText((Join-Path $root "README.md"))
            Assert-Equal "README findings" "" ((Get-Ac801ReadmeFindings $readme) -join " | ")
            $mutations = [ordered]@{
                "develop row without -NoEscalation" = { param($t) $t.Replace("``-Include -Model -Profile -RunId -NoEscalation``", "``-Include -Model -Profile -RunId``") }
                "switch sentence without it"        = { param($t) $t.Replace("and ``-NoEscalation`` are switches", "are switches") }
                "a category dropped"                = { param($t) $t.Replace("``provider_unreachable`` (the", "(the") }
                "remote paragraph renamed"          = { param($t) $t.Replace("**Remote via harness (Phase 7).**", "**Remote (Phase 7).**") }
                "Usage report heading renamed"      = { param($t) $t.Replace("## Usage report", "## Usage") }
            }
            foreach ($name in $mutations.Keys) {
                $mutant = & $mutations[$name] $readme
                Assert-True "mutation '$name' changes the text" ($mutant -cne $readme)
                Assert-True "mutation '$name' is found" (@(Get-Ac801ReadmeFindings $mutant).Count -gt 0)
            }
        }

        # Phase 8 package A (AC-801): neither legacy script prints a fixed "Ollama" line for a
        # step whose provider is not of type ollama. Parsed, not grepped, so comments do not
        # count: no string holds a fixed sending or error-frame line; the three console lines
        # come from Get-AgentStepConsoleLines -Step $agentStep; and every Write-Host or throw
        # that names Ollama lies in the block "if (-not $availability.available)", whose only
        # failing value comes from Test-OllamaModel inside "if ($agentStep.Implicit)".
        function Get-Ac801ConsoleFindings {
            param([string]$Name, [string]$Text)
            $found = New-Object 'System.Collections.Generic.List[string]'
            $tokens = $null; $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$errors)
            if (@($errors).Count -gt 0) { $found.Add("$Name does not parse"); return @($found.ToArray()) }
            # True when $Node lies in the body of an if clause whose condition text is $Condition.
            $inClause = {
                param($Node, [string]$Condition)
                for ($p = $Node.Parent; $null -ne $p; $p = $p.Parent) {
                    if ($p -is [System.Management.Automation.Language.IfStatementAst]) {
                        foreach ($clause in $p.Clauses) {
                            if ($clause.Item1.Extent.Text -ceq $Condition -and $Node.Extent.StartOffset -ge $clause.Item2.Extent.StartOffset -and $Node.Extent.EndOffset -le $clause.Item2.Extent.EndOffset) { return $true }
                        }
                    }
                }
                return $false
            }
            $strings = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst] }, $true)
            foreach ($s in $strings) {
                if ([string]$s.Value -cmatch 'Sending task to Ollama|OLLAMA ERROR') { $found.Add("$Name line $($s.Extent.StartLineNumber): a fixed Ollama console line") }
            }
            $assign = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -ceq '$consoleLines' }, $true))
            if ($assign.Count -ne 1 -or $assign[0].Right.Extent.Text -cne 'Get-AgentStepConsoleLines -Step $agentStep') { $found.Add("$Name does not take its console lines from Get-AgentStepConsoleLines -Step `$agentStep once") }
            $writes = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -ceq 'Write-Host' }, $true))
            foreach ($line in @('Sending', 'ErrorStart', 'ErrorEnd')) {
                $count = @($writes | Where-Object { $_.CommandElements.Count -ge 2 -and $_.CommandElements[1].Extent.Text -ceq "`$consoleLines.$line" }).Count
                if ($count -ne 1) { $found.Add("$Name prints `$consoleLines.$line $count times") }
            }
            $throws = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.ThrowStatementAst] }, $true))
            foreach ($node in @($writes) + @($throws)) {
                if ($node.Extent.Text -cmatch 'Ollama|OLLAMA' -and -not (& $inClause $node '-not $availability.available')) { $found.Add("$Name line $($node.Extent.StartLineNumber): names Ollama outside the failed availability check") }
            }
            $availability = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -ceq '$availability' }, $true))
            $check = @($availability | Where-Object { $_.Right.Extent.Text -cmatch '^Test-OllamaModel\b' })
            $default = @($availability | Where-Object { $_.Right.Extent.Text -ceq '[pscustomobject]@{ available = $true }' })
            if ($availability.Count -ne 2 -or $check.Count -ne 1 -or $default.Count -ne 1) { $found.Add("$Name assigns `$availability otherwise than the default (available) and one Test-OllamaModel call") }
            elseif (-not (& $inClause $check[0] '$agentStep.Implicit')) { $found.Add("$Name calls Test-OllamaModel outside 'if (`$agentStep.Implicit)'") }
            return @($found.ToArray())
        }

        Test-Escalation "AC-801 static: propose-change.ps1 and run-agent.ps1 print no fixed Ollama line for a non-ollama step; four mutations are found" {
            foreach ($scriptName in @("propose-change.ps1", "run-agent.ps1")) {
                $text = [System.IO.File]::ReadAllText((Join-Path $root "scripts\$scriptName"))
                Assert-Equal "$scriptName findings" "" ((Get-Ac801ConsoleFindings $scriptName $text) -join " | ")
                $sending = 'Write-Host $consoleLines.Sending -ForegroundColor Yellow'
                Assert-True "$scriptName has the sending line once" (([regex]::Matches($text, [regex]::Escape($sending))).Count -eq 1)
                $mutations = [ordered]@{
                    "a fixed sending line"             = $text.Replace($sending, 'Write-Host "Sending task to Ollama..." -ForegroundColor Yellow')
                    "an Ollama line outside the check" = $text.Replace($sending, ($sending + "`r`nWrite-Host ""Ollama answered."""))
                    "the check for every provider"     = $text.Replace('if ($agentStep.Implicit) {', 'if ($true) {')
                    "a second sending line"            = $text.Replace($sending, ($sending + "`r`n" + $sending))
                }
                foreach ($name in $mutations.Keys) {
                    Assert-True "$scriptName mutation '$name' changes the text" ($mutations[$name] -cne $text)
                    Assert-True "$scriptName mutation '$name' is found" (@(Get-Ac801ConsoleFindings $scriptName $mutations[$name]).Count -gt 0)
                }
            }
            # The three non-ollama provider types: the lines name the provider, type and location.
            foreach ($type in @(@("anthropic", "remote"), @("openai-compatible", "remote"), @("claude-cli", "remote"))) {
                $step = [pscustomobject]@{ Implicit = $false; Provider = [pscustomobject]@{ name = "p-x"; type = $type[0]; location = $type[1] } }
                $consoleLines = Get-AgentStepConsoleLines -Step $step
                Assert-Equal "$($type[0]) lines" "Sending task to p-x ($($type[0]), $($type[1]))...|=== PROVIDER ERROR ===|=== END PROVIDER ERROR ===" ("$($consoleLines.Sending)|$($consoleLines.ErrorStart)|$($consoleLines.ErrorEnd)")
            }
        }

        Test-Escalation "AC-712 stages -Json shows chain per agent stage; config -Json and text show providers, chains and spend without a credential value" {
            Set-SuiteConfig (Get-SuiteConfigText -DeveloperAgent '{ "profile": "p1", "chain": ["p1", "cloud"] }')
            $key = [Environment]::GetEnvironmentVariable($script:keyVariable)
            $stagesRun = Invoke-SuiteCli -Command "stages" -Options ([ordered]@{ Json = $true })
            Assert-Equal "stages exit" 0 $stagesRun.ExitCode
            $stages = (($stagesRun.Lines -join "`n") | ConvertFrom-Json).stages
            Assert-Equal "chains" "specify=p1,p2|review=p1|revise=p1,p2|develop=p1,cloud" ((@($stages | Where-Object { $null -ne $_.agent }) | ForEach-Object { "$($_.name)=$(@($_.chain) -join ',')" }) -join "|")
            Assert-Equal "no chain key without an agent" 0 @($stages | Where-Object { $null -eq $_.agent -and $null -ne $_.PSObject.Properties["chain"] }).Count

            $configRun = Invoke-SuiteCli -Command "config" -Options ([ordered]@{ Json = $true })
            Assert-Equal "config exit" 0 $configRun.ExitCode
            $configText = $configRun.Lines -join "`n"
            Assert-True "no key value in config -Json" (-not $configText.Contains($key))
            $document = $configText | ConvertFrom-Json
            Assert-Equal "providers" "ollama:ollama:local,claude-api:anthropic:remote,remote-oa:openai-compatible:remote" ((@($document.providers) | ForEach-Object { "$($_.name):$($_.type):$($_.location)" }) -join ",")
            $claude = @($document.providers | Where-Object { $_.name -ceq "claude-api" })[0]
            Assert-Equal "credential name and flag" "$($script:keyVariable)|True|https://api.anthropic.com" ("$($claude.credentialVariable)|$($claude.credentialSet)|$($claude.endpoint)")
            Assert-Equal "spend" "1|5|4|20" ("$($document.spend.perRunUsd)|$($document.spend.perDayUsd)|$($document.spend.perRunRemoteCalls)|$($document.spend.perDayRemoteCalls)")
            Assert-Equal "developer chain" "p1,cloud" (@(@($document.agents | Where-Object { $_.agent -ceq "developer" })[0].chain) -join ",")

            $textRun = Invoke-SuiteCli -Command "config" -Options ([ordered]@{})
            Assert-True "no key value in config" (-not (($textRun.Lines -join "`n").Contains($key)))
            Assert-True "provider line" (@($textRun.Lines) -ccontains "provider: claude-api | type: anthropic | location: remote | endpoint: https://api.anthropic.com | credential $($script:keyVariable): set")
            Assert-True "spend line" (@($textRun.Lines) -ccontains "spend: perRunUsd 1.00 | perDayUsd 5.00 | perRunRemoteCalls 4 | perDayRemoteCalls 20")
            Assert-True "chain line" (@($textRun.Lines) -ccontains "chain: developer | p1 -> cloud")
        }

        Test-Escalation "AC-712 doctor shows the providers, the opt-in location, whether it parses and its entry count, today's spend and price_table_stale; never a key value, no remote request" {
            Set-SuiteConfig (Get-SuiteConfigText -DeveloperAgent '{ "profile": "p1", "chain": ["p1", "cloud"] }')
            $day = [datetime]::UtcNow.Date
            Set-SuitePriceTable -Retrieved ($day.AddDays(-31).ToString("yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture))
            Clear-SuiteLedger
            Write-SuiteLedger -Lines @('{"kind":"settle","runId":"earlier","stage":"develop-generate","attempt":1,"step":1,"httpAttempt":1,"countedUsd":0.25,"reportedUsd":null,"costSource":"price-table","atUtc":"2026-12-06T00:00:00.000Z"}')
            Write-SuiteOptIn -Target (Get-ApprovedTarget)
            $key = [Environment]::GetEnvironmentVariable($script:keyVariable)
            $global:EscalationHttp.Requests.Clear()
            $global:EscalationHttp.Tags = @("test-model-one", "test-model-two")
            $savedPath = $env:Path
            $emptyBin = Join-Path $tempRoot "empty-bin"
            [void][System.IO.Directory]::CreateDirectory($emptyBin)
            try {
                $env:Path = $emptyBin
                $json = Invoke-SuiteCli -Command "doctor" -Options ([ordered]@{ Json = $true })
                $text = Invoke-SuiteCli -Command "doctor" -Options ([ordered]@{})
            }
            finally { $env:Path = $savedPath; $global:EscalationHttp.Violations = 0 }
            Assert-Equal "exit" 0 $json.ExitCode
            $jsonText = $json.Lines -join "`n"
            Assert-True "no key value in doctor -Json" (-not $jsonText.Contains($key))
            Assert-True "no key value in doctor" (-not (($text.Lines -join "`n").Contains($key)))
            $document = $jsonText | ConvertFrom-Json
            Assert-Equal "models asked of Ollama (the ollama profiles only)" "test-model-one,test-model-two" ((@($document.models) | ForEach-Object { $_.model }) -join ",")
            Assert-Equal "providers" "ollama,claude-api,remote-oa" ((@($document.providers) | ForEach-Object { $_.name }) -join ",")
            Assert-Equal "opt-in" "$(Get-ProviderOptInPath -ApplicationDataRoot $null)|True|True|1" ("$($document.optIn.path)|$($document.optIn.exists)|$($document.optIn.parses)|$($document.optIn.entries)")
            Assert-Equal "spend today" "0.25|5" ("$($document.spendToday.countedUsd)|$($document.spendToday.perDayUsd)")
            Assert-Equal "price_table_stale finding" 1 @($document.findings | Where-Object { $_.code -ceq "price_table_stale" }).Count
            Assert-Equal "no remote request" 0 @($global:EscalationHttp.Requests.ToArray() | Where-Object { -not $_.Uri.StartsWith("http://127.0.0.1:9/", [System.StringComparison]::Ordinal) }).Count
            Assert-True "text: spend line" (@($text.Lines | Where-Object { $_.StartsWith("Spend today (", [System.StringComparison]::Ordinal) -and $_.EndsWith("UTC): 0.25 USD of perDayUsd 5.00 USD", [System.StringComparison]::Ordinal) }).Count -eq 1)
            Assert-True "text: opt-in line" (@($text.Lines | Where-Object { $_.StartsWith("Opt-in file: ", [System.StringComparison]::Ordinal) -and $_.EndsWith(": parses, 1 entry", [System.StringComparison]::Ordinal) }).Count -eq 1)
            Set-SuitePriceTable
            Clear-SuiteLedger
        }

        # -------------------------------------------------------------------
        # D-727: one claude-cli step end to end through the CLI (the real
        # propose-change.ps1), with the fake process host of the patched copy.
        # -------------------------------------------------------------------

        Test-Escalation "D-727 claude-cli through the CLI: one step with the fake process host; egress[] holds isolation {settingsSha256, envSet, callFolder}; the manifest validates against the schema" {
            $binFolder = Join-Path $tempRoot "cli-bin"
            [void][System.IO.Directory]::CreateDirectory($binFolder)
            $cliExe = Join-Path $binFolder "claude.exe"
            # An empty file: the runner only resolves it; the fake host starts nothing.
            [System.IO.File]::WriteAllBytes($cliExe, [byte[]]@())
            $configText = (Get-SuiteConfigText -DeveloperAgent '{ "profile": "plan" }')
            $configText = $configText.Replace('"providers": {', '"providers": {' + "`n" + '    "claude-plan": { "type": "claude-cli", "command": ' + (ConvertTo-Json -InputObject $cliExe) + ' },')
            $configText = $configText.Replace('"profiles": {', '"profiles": {' + "`n" + '    "plan": { "provider": "claude-plan", "model": "claude-cli-test-model", "contextWindow": 200000, "timeoutSec": 600, "reservedOutputTokens": 8192, "charsPerToken": 3.5 },')
            Set-SuiteConfig $configText
            Set-SuitePriceTable -Models ($script:spendModels + ', { "match": "claude-cli-test-model", "input": 1, "output": 5 }')
            Clear-SuiteLedger
            # The egress fix (2026-12-08): a known fixture prompt, so that parts[] is asserted
            # against literals. The three harness inputs of the copy hold literal texts for this
            # case (restored below) and the target's spec is the fixture with LF line ends, so
            # the literals do not depend on the checkout's line endings.
            $fixtureInputs = [ordered]@{
                "AGENTS.md"                  = "# Fixture project instructions`n"
                ".ai\rules\agent-contract.md" = "# Fixture agent contract`n"
                ".ai\agents\developer.md"    = "# Fixture developer role`n"
            }
            $savedInputs = @{}
            foreach ($relative in @($fixtureInputs.Keys)) {
                $inputPath = Join-Path $harnessRoot $relative
                $savedInputs[$relative] = [System.IO.File]::ReadAllBytes($inputPath)
                [System.IO.File]::WriteAllText($inputPath, $fixtureInputs[$relative], $utf8NoBom)
            }
            $savedSpecText = $script:specText
            $script:specText = $savedSpecText.Replace("`r`n", "`n")
            try { $target = New-ApprovedTarget }
            finally { $script:specText = $savedSpecText }
            Write-SuiteOptIn -Target $target -Providers @("claude-plan")
            $global:EscalationHttp.Requests.Clear()

            $stdout = ConvertTo-Json -Compress -InputObject ([ordered]@{ type = "result"; subtype = "success"; is_error = $false; result = $fixture["valid-create.md"]; session_id = "s1"; total_cost_usd = 0.0123; usage = [ordered]@{ input_tokens = 20; output_tokens = 5 } })
            $state = [pscustomobject]@{ Starts = 0; Spec = $null; FolderSeen = $null }
            $global:EscalationCliHost = [pscustomobject]@{
                Start      = { param([hashtable]$Spec) $state.Starts++; $state.Spec = $Spec; $state.FolderSeen = [System.IO.Directory]::Exists([string]$Spec.WorkingDirectory); return [pscustomobject]@{ Id = 4242 } }.GetNewClosure()
                WaitStdin  = { param($Handle, [int]$Milliseconds) return $true }
                WaitExit   = { param($Handle, [int]$Milliseconds) return $true }
                HasExited  = { param($Handle) return $true }
                Kill       = { param($Handle) }
                ExitCode   = { param($Handle) return 0 }
                ReadOutput = { param($Handle, [int]$Milliseconds) return [pscustomobject]@{ stdout = $stdout; stderr = "" } }.GetNewClosure()
                TaskKill   = { param([int]$ProcessId) }
                Dispose    = { param($Handle) }
            }
            try {
                $run = Invoke-SuiteCli -Command "develop" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Task = "Implement the slug helper."; RunId = (New-RunId "cli-d727") })
            }
            finally {
                $global:EscalationCliHost = $null
                foreach ($relative in @($savedInputs.Keys)) { [System.IO.File]::WriteAllBytes((Join-Path $harnessRoot $relative), $savedInputs[$relative]) }
            }
            Assert-Equal "exit ($(Get-ProtocolErrorLine $run))" 0 $run.ExitCode
            Assert-Equal "one start of the fake host" 1 $state.Starts
            Assert-Equal "the resolved command" $cliExe ([string]$state.Spec.FilePath)
            Assert-True "the call folder existed during the call" ([bool]$state.FolderSeen)
            Assert-Equal "no HTTP request" 0 $global:EscalationHttp.Requests.Count
            # D-726 through the CLI: the other providers' key variables are dropped.
            foreach ($name in @($script:keyVariable, $script:oaKeyVariable, "ANTHROPIC_API_KEY")) {
                Assert-True "the child environment drops $name" ($state.Spec.Environment.Contains($name) -and $null -eq $state.Spec.Environment[$name])
            }
            $steps = @(Get-Steps $run.Manifest "develop-generate")
            Assert-Equal "one step on claude-cli" "1|plan|claude-plan|claude-cli|remote|succeeded|True" ("$($steps[0].step)|$($steps[0].profile)|$($steps[0].provider)|$($steps[0].providerType)|$($steps[0].location)|$($steps[0].outcome)|$($steps[0].egress)")
            $egress = @($run.Manifest.egress)
            Assert-Equal "one egress entry" 1 $egress.Count
            Assert-Equal "egress type and host" "develop-generate|claude-cli|claude-cli" ("$($egress[0].stage)|$($egress[0].providerType)|$($egress[0].endpointHost)")
            Assert-True "egress has isolation" ($null -ne $egress[0].PSObject.Properties["isolation"] -and $null -ne $egress[0].isolation)
            $literal = '{"disableAllHooks":true,"autoMemoryEnabled":false,"claudeMdExcludes":["**/CLAUDE.md","**/CLAUDE.local.md"]}'
            Assert-Equal "isolation.settingsSha256" (Get-TextSha $literal) ([string]$egress[0].isolation.settingsSha256)
            Assert-Equal "isolation.envSet" "CLAUDE_CODE_DISABLE_AUTO_MEMORY,CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" (@($egress[0].isolation.envSet) -join ",")
            Assert-Equal "isolation.callFolder is the folder of the call" ([string]$state.Spec.WorkingDirectory) ([string]$egress[0].isolation.callFolder)
            Assert-True "the call folder is deleted" (-not [System.IO.Directory]::Exists([string]$egress[0].isolation.callFolder))
            Assert-Equal "notCovered" "managed-policy-instructions,cli-own-traffic" (@($egress[0].notCovered) -join ",")
            # FR-714 parts[] of the fixture prompt: one entry per part name in the order sent
            # (template once, its text merged), the real chars and the hash of the part text.
            $expectedParts = @(
                "template|511|284e02bbafb141c885e14609df533d488b390553aa2cd4432ff90803ce2f4de4",
                "project-instructions|31|9e9e4468774f11b7d98aacf318eb8a607a121e06c0992a419e3336cebf299f24",
                "agent-contract|25|1e8424561512d5abf6b03b7ed5cdcdb92c5ddeea646991a7589a455d6288602d",
                "agent-role|25|96336cb7366ba5e969ec42607904ccc3b63dbf6c083b26a48621abaf80531a86",
                "approved-specification|619|df738032caa3061b76f240bf69e45f16ad683894ce676f50e750eb0e485ed93a",
                "task|26|2988697aa851c3cf12e587b06b26bc31ecbd66df8132428edc790514b72f8d0f"
            )
            Assert-Equal "egress parts (name|chars|sha256)" ($expectedParts -join ";") ((@($egress[0].parts) | ForEach-Object { "$($_.name)|$($_.chars)|$($_.sha256)" }) -join ";")
            Assert-Equal "egress part keys" "name,chars,sha256" ((@(@($egress[0].parts)[0].PSObject.Properties) | ForEach-Object { $_.Name }) -join ",")
            $manifestText = [System.IO.File]::ReadAllText((Join-Path $run.RunDir "manifest.json"))
            foreach ($text in @($fixtureInputs.Values) + @("Implement the slug helper.")) { Assert-True "no content in the manifest: $($text.Trim())" (-not $manifestText.Contains($text.Trim())) }
            $check = Test-HarnessManifest -Manifest $run.Manifest
            Assert-True "the manifest validates against the schema ($(@($check.errors) -join ', '))" $check.valid
            Set-SuiteConfig (Get-SuiteConfigText)
            Set-SuitePriceTable
            Clear-SuiteLedger
        }
    }
    finally {
        foreach ($variable in @($savedSpendKeys.Keys)) { [Environment]::SetEnvironmentVariable($variable, $savedSpendKeys[$variable]) }
        $global:EscalationHttp.Anthropic = $null
        Set-SuiteConfig (Get-SuiteConfigText)
        Set-SuitePriceTable
        Clear-SuiteLedger
    }

    # -----------------------------------------------------------------------
    # AC-711 (FR-715): the standalone flow from a plain PowerShell process with no Claude
    # Code variable: approve, develop, proposal check -Verify, the files copied by the
    # suite as a human would, record -Executor human. Each command is one child
    # powershell.exe that runs the copied harness.ps1 through the engine fake host (the
    # fake Ollama of tests\lib\engine-fake-host.ps1), with every CLAUDE* variable removed.
    # -----------------------------------------------------------------------

    $standaloneDriverSource = @'
param([string]$FakeHost, [string]$ScenarioFile)
$names = @(Get-ChildItem Env: | Where-Object { $_.Name -like 'CLAUDE*' } | ForEach-Object { $_.Name })
Write-Output ("STANDALONE-CLAUDE-VARIABLES: " + $names.Count)
& $FakeHost -ScenarioFile $ScenarioFile
exit $LASTEXITCODE
'@

    function Invoke-StandaloneCommand {
        param([string]$Label, [string[]]$Arguments, [string]$Answer = "")
        $scenarioFile = Join-Path $casesDirectory "standalone-$Label.scenario.json"
        $generateSteps = @()
        if ($Answer -ne "") { $generateSteps = @([ordered]@{ kind = "ok"; response = $Answer }) }
        $scenario = [ordered]@{
            script          = (Join-Path $harnessRoot "scripts\harness.ps1")
            arguments       = [ordered]@{}
            argumentList    = @($Arguments)
            taskFile        = ""
            callLog         = (Join-Path $casesDirectory "standalone-$Label.calls.jsonl")
            typedExceptions = $false
            runId           = ""
            webResponseMock = (Join-Path $tempRoot "mocks\fake-web-response.ps1")
            fakeSleep       = $false
            sleepLog        = (Join-Path $casesDirectory "standalone-$Label.sleeps.txt")
            tags            = [ordered]@{ repeatLast = $true; steps = @([ordered]@{ kind = "ok"; models = @("test-model-one", "test-model-two") }) }
            generate        = [ordered]@{ repeatLast = $false; steps = @($generateSteps) }
            version         = [ordered]@{ repeatLast = $false; steps = @() }
        }
        [System.IO.File]::WriteAllText($scenarioFile, (ConvertTo-Json -InputObject $scenario -Depth 8), $utf8NoBom)
        if (-not (Test-TempHarnessConfig -Path $harnessConfig)) { Stop-Suite "guard 1 rejected the configuration before a standalone command" }

        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $powerShellExe
        $info.Arguments = (@("-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", $script:standaloneDriver, "-FakeHost", $fakeHost, "-ScenarioFile", $scenarioFile) | ForEach-Object { ConvertTo-WindowsArgument ([string]$_) }) -join " "
        $info.UseShellExecute = $false
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.CreateNoWindow = $true
        $info.StandardOutputEncoding = $utf8NoBom
        $info.WorkingDirectory = $harnessRoot
        # No Claude Code variable in the child (StringDictionary keys are lower case).
        foreach ($name in @($info.EnvironmentVariables.Keys | ForEach-Object { [string]$_ })) {
            if ($name -like 'claude*') { $info.EnvironmentVariables.Remove($name) }
        }
        $process = [System.Diagnostics.Process]::Start($info)
        try {
            $outTask = $process.StandardOutput.ReadToEndAsync()
            $errTask = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(300000)) { try { $process.Kill() } catch { $null = $_ }; throw "standalone $Label timed out" }
            $process.WaitForExit()
            [void]$outTask.Wait(10000); [void]$errTask.Wait(10000)
            return [pscustomobject]@{ ExitCode = [int]$process.ExitCode; Lines = @(([string]$outTask.Result) -split "`r?`n" | Where-Object { $_ -ne "" }) }
        }
        finally { $process.Dispose() }
    }

    Test-Escalation "AC-711 standalone flow from a plain PowerShell process with no CLAUDE* variable: approve, develop, proposal check -Verify, a copy by hand, record -Executor human; the record says executor human" {
        $script:standaloneDriver = Join-Path $tempRoot "standalone-driver.ps1"
        [System.IO.File]::WriteAllText($script:standaloneDriver, $standaloneDriverSource, $utf8NoBom)
        Copy-Item -LiteralPath (Join-Path $scriptsDirectory "harness.ps1") -Destination (Join-Path $harnessRoot "scripts\harness.ps1") -Force
        Set-SuiteConfig (Get-SuiteConfigText -DeveloperAgent '{ "profile": "p1" }')
        $target = New-SuiteTarget
        $developRun = New-RunId "standalone-develop"

        $approve = Invoke-StandaloneCommand -Label "approve" -Arguments @("approve", "-TargetPath", $target, "-Name", "demo", "-Revision", "0", "-ApprovedBy", "Owner Test", "-RunId", (New-RunId "standalone-approve"))
        $develop = Invoke-StandaloneCommand -Label "develop" -Arguments @("develop", "-TargetPath", $target, "-Name", "demo", "-Task", "Implement the slug helper.", "-RunId", $developRun) -Answer $fixture["valid-create.md"]
        Assert-Equal "approve exit ($($approve.Lines -join ' | '))" 0 $approve.ExitCode
        Assert-Equal "develop exit ($(@($develop.Lines | Where-Object { $_.StartsWith('ERROR') }) -join ' | '))" 0 $develop.ExitCode

        $verifyFile = Join-Path $tempRoot "standalone-verify.txt"
        $commandFile = Join-Path $tempRoot "standalone-command.txt"
        [System.IO.File]::WriteAllText($verifyFile, ".|node --test`n", $utf8NoBom)
        [System.IO.File]::WriteAllText($commandFile, "node --test`n", $utf8NoBom)
        $check = Invoke-StandaloneCommand -Label "check" -Arguments @("proposal", "check", "-TargetPath", $target, "-RunId", $developRun, "-Verify", $verifyFile)
        Assert-Equal "proposal check -Verify exit ($($check.Lines -join ' | '))" 0 $check.ExitCode

        # The human's copy: one Copy-Item -LiteralPath per files[] path (FR-715 step 5).
        $proposalFolder = Join-Path $harnessRoot "runs\$developRun\proposal"
        $document = [System.IO.File]::ReadAllText((Join-Path $proposalFolder "proposal.json")) | ConvertFrom-Json
        $applied = @()
        foreach ($file in @($document.files)) {
            $destination = Join-Path $target ([string]$file.path).Replace("/", "\")
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($destination))
            Copy-Item -LiteralPath (Join-Path $proposalFolder ("files\" + (Get-HarnessProposalContentFileName -Index ([int]$file.index)))) -Destination $destination
            $applied += [string]$file.path
        }
        Assert-Equal "the copied paths" "src/slug.js,tests/slug.test.js" ($applied -join ",")

        $record = Invoke-StandaloneCommand -Label "record" -Arguments @("record", "-TargetPath", $target, "-RunId", $developRun, "-Applied", ($applied -join ","), "-ApprovedBy", "Owner Test", "-Executor", "human", "-CommandFile", $commandFile, "-ExitCode", "0", "-WorkingDirectory", ".")
        Assert-Equal "record exit ($($record.Lines -join ' | '))" 0 $record.ExitCode

        foreach ($step in @($approve, $develop, $check, $record)) {
            Assert-True "the child saw no CLAUDE* variable" (@($step.Lines) -ccontains "STANDALONE-CLAUDE-VARIABLES: 0")
            Assert-True "the child ran with the fake Ollama" (@($step.Lines) -ccontains "FAKE-HOST: fake Invoke-RestMethod active")
        }
        $changes = [System.IO.File]::ReadAllText((Join-Path $target ".ai-harness\changes\$developRun.json")) | ConvertFrom-Json
        Assert-Equal "the application record: executor" "human" ([string]@($changes.applications)[0].executor)
        Assert-Equal "the application record: verification" "verified reported-by-executor" ("$(@($changes.applications)[0].verification.status) $(@($changes.applications)[0].verification.basis)")
        $manifest = [System.IO.File]::ReadAllText((Join-Path $harnessRoot "runs\$developRun\manifest.json")) | ConvertFrom-Json
        Assert-Equal "verification[] executor" "human" ((@($manifest.verification) | ForEach-Object { $_.executor }) -join ",")
        $valid = Test-HarnessManifest -Manifest $manifest
        Assert-True "the develop manifest validates ($(@($valid.errors) -join ', '))" $valid.valid
        Set-SuiteConfig (Get-SuiteConfigText)
    }

    Test-Escalation "AC-711 the README part 'Using the harness without Claude Code' names each step and each Claude Code addition of FR-715" {
        $readme = [System.IO.File]::ReadAllText((Join-Path $root "README.md"))
        $start = $readme.IndexOf("`n## Using the harness without Claude Code")
        Assert-True "the part exists" ($start -ge 0)
        $end = $readme.IndexOf("`n## ", $start + 5)
        if ($end -lt 0) { $end = $readme.Length }
        $part = $readme.Substring($start, $end - $start)
        foreach ($word in @("specify", "review", "revise", "[UNTRUSTED DRAFT]", "approve -TargetPath", "-ApprovedBy", "develop", "proposal.json", "files\NN.txt",
                "proposal check", "-Verify", "Copy-Item -LiteralPath", "files[]", "verification command", "record", "-Executor human", "-CommandFile", "-ExitCode", "-NotVerified",
                "git", "backup", "-RestoredFrom",
                "-Include", "[CLAUDE REVIEW]", "harness-reviewer", "changes[]", "``ask``", "``deny``", "PreToolUse", "[CHECKED]", "FR-603", "chain", "remote providers", "spend left",
                "opt-in file", "``spend``", "RUN_ID:", "MANIFEST:", "exit codes 0 to 5", "status -RunId", "AGENTS.md")) {
            Assert-True "the part names '$word'" $part.Contains($word)
        }
    }

    Test-Escalation "every manifest of the suite validates against the schema" {
        $bad = @()
        foreach ($directory in [System.IO.Directory]::GetDirectories((Join-Path $harnessRoot "runs"))) {
            $path = Join-Path $directory "manifest.json"
            if (-not [System.IO.File]::Exists($path)) { continue }
            $check = Test-HarnessManifest -Manifest ([System.IO.File]::ReadAllText($path) | ConvertFrom-Json)
            if (-not $check.valid) { $bad += ([System.IO.Path]::GetFileName($directory) + ": " + (@($check.errors) -join ", ")) }
        }
        Assert-Equal "invalid manifests" "" ($bad -join " | ")
    }
}
finally {
    foreach ($variable in @($savedKeys.Keys)) { [Environment]::SetEnvironmentVariable($variable, $savedKeys[$variable]) }
    Remove-Item -Path Function:\Invoke-RestMethod -ErrorAction SilentlyContinue
    Remove-Variable -Name EscalationHttp, EscalationMock, EscalationCalls, EscalationValidatorCalls, EscalationCliHost -Scope Global -ErrorAction SilentlyContinue
    Restore-EngineSuite
}

Write-EngineSuiteSummary
if ($script:failed -eq 0 -and $script:passed -gt 0) { exit 0 }
exit 1
