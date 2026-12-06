<#
.SYNOPSIS
    Offline suite of Phase 7 package A: providers in the registry, the openai-compatible and
    anthropic transports, credentials and redaction, the FR-719 categories, the opt-in check
    and the hook refusal (AC-701, AC-702, AC-703, AC-707 HTTP part, AC-708 check part,
    AC-713 hook and deny part).

.DESCRIPTION
    AC-701 runs one fake-transport 'develop' end to end in the engine fake host
    (tests\lib\engine-fake-host.ps1, its four guards, dot-sourced and not edited) and
    compares the normalized manifest with the golden tests\golden\phase7-develop-manifest.json,
    which was stored from the code at phase7-base before any other change of package A.
    -WriteGolden writes that file instead of comparing (used once, at phase7-base).

    The other cases run in process against the library, with the Phase 7 fake host
    (tests\lib\provider-fake-host.ps1): an injected -Transport that records every request
    and answers from a literal table. A tripwire fails the suite when the real transport
    is reached. No network, no Ollama, no key: credentials are generated canary values.

    -Only <text> runs only the cases whose name contains the text (mutation proofs).
#>
param([string]$Only = "", [switch]$WriteGolden)

$ErrorActionPreference = "Stop"

$scriptsDirectory = $PSScriptRoot
. (Join-Path $scriptsDirectory "..\tests\lib\engine-fake-host.ps1")

$goldenManifestPath = Join-Path $goldenDirectory "phase7-develop-manifest.json"
$fixturesDirectory = Join-Path $root "tests\fixtures"
$proposalFixtures = Join-Path $fixturesDirectory "proposals"
$shippedConfigPath = Join-Path $root ".ai\config.json"

function Test-Provider {
    param([string]$Name, [scriptblock]$Body)
    if ($Only -ne "" -and -not $Name.Contains($Only)) { return }
    Test-Case $Name $Body
}

# ---------------------------------------------------------------------------
# AC-701 helpers: the develop run and the normalization of its manifest
# ---------------------------------------------------------------------------

# The keys that Phase 7 adds to a manifest as new optional keys (FR-709, FR-710, FR-714):
# AC-701 compares apart from them.
$phase7ManifestKeys = @("escalation", "spend", "egress", "producedBy")

# Walks a parsed JSON value and returns a normalized copy (ordered dictionaries, arrays):
# every *Utc value, *durationMs, the process id, callId and the harness git fields are
# replaced by a placeholder; in strings the run id and the temp root become <runId> and <temp>; the
# hashes listed in -VolatileHashes become <volatile-sha256>; the Phase 7 keys are dropped.
function ConvertTo-NormalizedManifestValue {
    param($Value, [string]$Key, [string]$Path, [string]$RunId, [string]$TempRoot, [string[]]$VolatileHashes)

    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $result = [ordered]@{}
        foreach ($property in $Value.PSObject.Properties) {
            if ($phase7ManifestKeys -ccontains $property.Name) { continue }
            $childPath = "$Path.$($property.Name)"
            $result[$property.Name] = ConvertTo-NormalizedManifestValue -Value $property.Value -Key $property.Name -Path $childPath -RunId $RunId -TempRoot $TempRoot -VolatileHashes $VolatileHashes
        }
        return $result
    }
    if ($Value -is [System.Array]) {
        $items = New-Object 'System.Collections.Generic.List[object]'
        foreach ($item in $Value) { $items.Add((ConvertTo-NormalizedManifestValue -Value $item -Key $Key -Path "$Path[]" -RunId $RunId -TempRoot $TempRoot -VolatileHashes $VolatileHashes)) }
        return , $items.ToArray()
    }
    # *AtUtc and durationMs (the spec's list) plus the other volatile values the manifest
    # holds: process.pid, process.processStartUtc and a stage's callDurationMs.
    if ($Key.EndsWith("Utc", [System.StringComparison]::Ordinal)) { return "<utc>" }
    if ($Key.EndsWith("urationMs", [System.StringComparison]::Ordinal) -or $Key -ceq "elapsedMs") { return 0 }
    if ($Path -ceq ".process.pid") { return 0 }
    if ($Key -ceq "callId") { return "<callId>" }
    if ($Path.StartsWith(".harness.git", [System.StringComparison]::Ordinal)) { return "<git>" }
    if ($Value -is [string]) {
        $text = [string]$Value
        if ($VolatileHashes -ccontains $text) { return "<volatile-sha256>" }
        $text = [regex]::Replace($text, [regex]::Escape($TempRoot), "<temp>", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $text = $text.Replace($RunId, "<runId>")
        return $text
    }
    return $Value
}

# SHA-256 (lower case hex) of every file under a folder whose bytes contain the run id,
# the temp root or a UTC time stamp of today: their hashes change from run to run.
function Get-VolatileFileHashes {
    param([string[]]$Folders, [string]$RunId, [string]$TempRoot)
    $hashes = New-Object 'System.Collections.Generic.List[string]'
    $today = [datetime]::UtcNow.ToString("yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture)
    $tempJson = $TempRoot.Replace("\", "\\")
    foreach ($folder in $Folders) {
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $folder -Recurse -File -Force)) {
            $text = [System.IO.File]::ReadAllText($file.FullName)
            if ($text.Contains($RunId) -or $text.IndexOf($TempRoot, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                $text.IndexOf($tempJson, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or $text.Contains($today)) {
                $hashes.Add((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant())
            }
        }
    }
    return $hashes.ToArray()
}

function ConvertTo-CanonicalJson {
    param($Value)
    return (ConvertTo-Json -InputObject $Value -Depth 60)
}

# A target with the spec family 'demo' (revision 0 and a PASS review) and one source file.
function New-GoldenTarget {
    param([string]$Name)
    $path = Join-Path $tempRoot ("targets\" + $Name)
    foreach ($directory in @(".ai-harness\specs", "src", ".git")) { [void][System.IO.Directory]::CreateDirectory((Join-Path $path $directory)) }
    $specText = Read-Utf8 (Join-Path $fixturesDirectory "minimal-valid-spec.md")
    [System.IO.File]::WriteAllText((Join-Path $path ".ai-harness\specs\demo.md"), $specText, $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $path ".ai-harness\specs\demo.review.md"), "# Specification Review`r`n`r`n## Status`r`n`r`nPASS`r`n", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $path "src\app.js"), "export function add(a, b) {`n  return a + b;`n}`n", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $path "README.md"), "# Target`n", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $path ".git\HEAD"), "ref: refs/heads/main`n", $utf8NoBom)
    return $path
}

# The shipped .ai\config.json with only ollama.url replaced by the fake URL (guard 1).
function Get-ShippedConfigForFakeHost {
    $text = [System.IO.File]::ReadAllText($shippedConfigPath)
    $replaced = $text.Replace('"url": "http://localhost:11434"', ('"url": "' + $fakeUrl + '"'))
    if ($replaced -ceq $text) { throw "the shipped config no longer holds the expected ollama.url line" }
    return $replaced
}

# The model of the shipped developer profile, read from .ai\config.json (AC-107: no model
# name is written in a file under scripts\).
function Get-ShippedDeveloperModel {
    $shipped = [System.IO.File]::ReadAllText($shippedConfigPath) | ConvertFrom-Json
    return [string]$shipped.profiles.([string]$shipped.agents.developer.profile).model
}

# approve in process (mock validator: exit 0), then develop end to end in the fake host
# with the real propose-change.ps1. Returns { Run, Manifest, Normalized }.
function Invoke-GoldenDevelop {
    param([string]$Label, [string]$ConfigText, [string]$Model)
    $runId = "p7-golden-$Label"
    $target = New-GoldenTarget -Name $Label
    [System.IO.File]::WriteAllText($harnessConfig, $ConfigText, $utf8NoBom)
    $approveResult = @{}
    $null = @(Invoke-HarnessCli -Command "approve" -Options ([ordered]@{ TargetPath = $target; Name = "demo"; Revision = "0"; ApprovedBy = "Owner Test" }) -StageScripts @{ validator = $script:goldenValidator } -Result $approveResult 6>&1)
    if ($approveResult.exitCode -ne 0) { throw "setup: approve exited $($approveResult.exitCode)" }

    $answer = Read-Utf8 (Join-Path $proposalFixtures "valid-create.md")
    $tags = @((New-Step "ok" @{ models = @($Model) }))
    $run = Invoke-Case -Name "golden-$Label" -ConfigText $ConfigText -Script "harness.ps1" -ArgumentList @("develop", "-TargetPath", $target, "-Name", "demo", "-Task", "Implement the slug helper of the approved specification.", "-RunId", $runId) -TagsSteps $tags -GenerateSteps @((& $okReply $answer))
    Assert-Guards $run
    $manifestPath = Join-Path $harnessRoot "runs\$runId\manifest.json"
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw "no manifest for $Label (exit $($run.ExitCode)): $($run.Lines -join ' | ')" }
    $manifest = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
    $volatile = Get-VolatileFileHashes -Folders @((Join-Path $harnessRoot "runs\$runId"), (Join-Path $target ".ai-harness")) -RunId $runId -TempRoot $tempRoot
    $normalized = ConvertTo-NormalizedManifestValue -Value $manifest -Key "" -Path "" -RunId $runId -TempRoot $tempRoot -VolatileHashes $volatile
    return [pscustomobject]@{ Run = $run; Manifest = $manifest; Normalized = $normalized }
}

# ---------------------------------------------------------------------------
# The base fixture of the spec (Acceptance Criteria): one profile per provider type, the
# shipped defaults (options.temperature 0.2), a chain over all four for developer, spend.
# ---------------------------------------------------------------------------

$script:anthropicKeyVariable = "AI_HARNESS_P7_TEST_ANTHROPIC_KEY"
$script:openAiKeyVariable = "AI_HARNESS_P7_TEST_OPENAI_KEY"

function Get-BaseFixtureText {
    return @"
{
  "schemaVersion": 2,
  "ollama": { "url": "$fakeUrl", "healthTimeoutSec": 15, "maxAttempts": 2, "retryBackoffSec": 5, "warmup": false },
  "defaults": { "profile": "fast", "options": { "temperature": 0.2 }, "safetyMarginRatio": 0.10, "charsPerToken": 4.0, "stripThinking": true },
  "providers": {
    "lmstudio": { "type": "openai-compatible", "baseUrl": "http://127.0.0.1:1234/v1" },
    "claude-api": { "type": "anthropic", "apiKeyEnv": "$($script:anthropicKeyVariable)", "apiVersion": "2026-10-21" },
    "claude-plan": { "type": "claude-cli" }
  },
  "profiles": {
    "fast": { "model": "test-model-fast", "contextWindow": 16384, "timeoutSec": 900, "reservedOutputTokens": 4096, "think": "default" },
    "local-oa": { "provider": "lmstudio", "model": "local-model", "contextWindow": 16384, "timeoutSec": 900, "reservedOutputTokens": 4096, "options": { "temperature": 0.3, "seed": 7 } },
    "cloud": { "provider": "claude-api", "model": "claude-sonnet-5-5", "contextWindow": 200000, "timeoutSec": 600, "reservedOutputTokens": 8192, "charsPerToken": 3.5 },
    "plan": { "provider": "claude-plan", "model": "claude-sonnet-5-5", "contextWindow": 200000, "timeoutSec": 600, "reservedOutputTokens": 8192, "charsPerToken": 3.5 }
  },
  "agents": {
    "spec": { "profile": "fast" },
    "spec-reviewer": { "profile": "fast" },
    "spec-reviser": { "profile": "fast" },
    "developer": { "profile": "fast", "chain": ["fast", "local-oa", "cloud", "plan"] }
  },
  "spend": { "perRunUsd": 1.0, "perDayUsd": 5.0, "perRunRemoteCalls": 4, "perDayRemoteCalls": 20 }
}
"@
}

function Get-BaseFixture { return ((Get-BaseFixtureText) | ConvertFrom-Json) }

# The registry_invalid code of a config object ("" when it loads). The message must never
# hold the canary text a row put into a value.
function Get-RegistryCode {
    param($Config, [string]$Canary = "")
    try { $null = ConvertTo-HarnessRegistry -Config $Config; return "" }
    catch {
        $message = $_.Exception.Message
        if ($Canary -ne "" -and $message.Contains($Canary)) { return "LEAK: $message" }
        if ($message -cmatch '^registry_invalid: ([a-z_]+) \(') { return $Matches[1] }
        return "OTHER: $message"
    }
}

function Set-Member {
    param($Object, [string]$Name, $Value)
    if ($null -ne $Object.PSObject.Properties[$Name]) { $Object.$Name = $Value }
    else { $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
}

$v1DevelopConfig = "{ ""ollamaUrl"": ""$fakeUrl"", ""defaultModel"": ""test-model-a"", ""options"": { ""temperature"": 0.3, ""num_ctx"": 4096 }, ""timeoutSec"": 444 }"

$originalPath = $env:Path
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

    $script:goldenValidator = Join-Path $tempRoot "golden-validator.ps1"
    [System.IO.File]::WriteAllText($script:goldenValidator, "param([string]`$SpecFile, [string]`$Mode)`r`nexit 0`r`n", $utf8NoBom)

    . (Join-Path $harnessRoot "scripts\lib\cli.ps1")

    # -----------------------------------------------------------------------
    # AC-701: an Ollama-only config is unchanged (the golden develop manifest)
    # -----------------------------------------------------------------------

    $goldenCases = @(
        @{ Label = "shipped"; Config = (Get-ShippedConfigForFakeHost); Model = (Get-ShippedDeveloperModel) },
        @{ Label = "v1"; Config = $v1DevelopConfig; Model = "test-model-a" }
    )

    if ($WriteGolden) {
        $document = [ordered]@{
            note      = "AC-701 golden (Phase 7 package A): the normalized manifests of a fake-transport develop run, stored from the code at phase7-base. Written by scripts\test-providers.ps1 -WriteGolden."
            manifests = [ordered]@{}
        }
        foreach ($case in $goldenCases) {
            $result = Invoke-GoldenDevelop -Label $case.Label -ConfigText $case.Config -Model $case.Model
            Assert-Equal "golden $($case.Label) exit" 0 $result.Run.ExitCode
            $document.manifests[$case.Label] = $result.Normalized
        }
        [System.IO.File]::WriteAllText($goldenManifestPath, ((ConvertTo-CanonicalJson $document) + "`n"), $utf8NoBom)
        Write-Host "GOLDEN WRITTEN: $goldenManifestPath"
    }
    else {
        $golden = [System.IO.File]::ReadAllText($goldenManifestPath) | ConvertFrom-Json
        foreach ($case in $goldenCases) {
            Test-Provider "AC-701 a fake-transport develop run with the $($case.Label) config gives the golden manifest (normalized; Phase 7 optional keys apart), exit 0 and no new warning" {
                $result = Invoke-GoldenDevelop -Label $case.Label -ConfigText $case.Config -Model $case.Model
                Assert-Equal "exit" 0 $result.Run.ExitCode
                $expected = ConvertTo-NormalizedManifestValue -Value $golden.manifests.($case.Label) -Key "" -Path "" -RunId "<none>" -TempRoot "<none>" -VolatileHashes @()
                Assert-Equal "normalized manifest" (ConvertTo-CanonicalJson $expected) (ConvertTo-CanonicalJson $result.Normalized)
            }
        }
    }

    # -----------------------------------------------------------------------
    # AC-702: registry validation of providers, chains and spend (in process: the loader
    # has no transport, so every row is decided before any network call)
    # -----------------------------------------------------------------------

    Test-Provider "AC-702 the base fixture loads: four provider types, the chain, spend, no option_not_sent for the shipped defaults.options" {
        $registry = ConvertTo-HarnessRegistry -Config (Get-BaseFixture)
        Assert-Equal "provider names" "ollama,lmstudio,claude-api,claude-plan" ((@($registry.providers.PSObject.Properties) | ForEach-Object { $_.Name }) -join ",")
        Assert-Equal "types" "ollama,openai-compatible,anthropic,claude-cli" ((@($registry.providers.PSObject.Properties) | ForEach-Object { $_.Value.type }) -join ",")
        Assert-Equal "locations" "local,local,remote,remote" ((@($registry.providers.PSObject.Properties) | ForEach-Object { $_.Value.location }) -join ",")
        Assert-Equal "developer chain" "fast,local-oa,cloud,plan" ($registry.agents.developer.chain -join ",")
        Assert-Equal "spec chain" $true ($null -eq $registry.agents.spec.chain)
        Assert-Equal "spend" "1,5,4,20" ("{0},{1},{2},{3}" -f $registry.spend.perRunUsd, $registry.spend.perDayUsd, $registry.spend.perRunRemoteCalls, $registry.spend.perDayRemoteCalls)
        Assert-Equal "cloud provider" "claude-api" $registry.profiles.cloud.provider
        Assert-Equal "fast provider (default)" "ollama" $registry.profiles.fast.provider
        Assert-Equal "warnings" "" ($registry.warnings -join ",")
    }

    Test-Provider "AC-702 spend defaults when the section is absent: 2.00, 10.00, 10, 40" {
        $config = Get-BaseFixture
        $config.PSObject.Properties.Remove("spend")
        $registry = ConvertTo-HarnessRegistry -Config $config
        Assert-Equal "spend" "2,10,10,40" ("{0},{1},{2},{3}" -f $registry.spend.perRunUsd, $registry.spend.perDayUsd, $registry.spend.perRunRemoteCalls, $registry.spend.perDayRemoteCalls)
    }

    # One row per rule of AC-702: the edit of the base fixture and the expected code.
    $registryRows = @(
        @{ Name = "an unknown type"; Code = "provider_type"; Edit = { param($c) $c.providers.lmstudio.type = "openai" } },
        @{ Name = "a provider named ollama"; Code = "provider_name_reserved"; Edit = { param($c) Set-Member $c.providers "ollama" ([pscustomobject]@{ type = "ollama"; url = "http://localhost:11434" }) } },
        @{ Name = "a profile naming a missing provider"; Code = "profile_provider"; Edit = { param($c) Set-Member $c.profiles."local-oa" "provider" "missing-provider" } },
        @{ Name = "a baseUrl with user info"; Code = "credential_in_config"; Canary = "p7userinfocanary"; Edit = { param($c) $c.providers.lmstudio.baseUrl = "http://user:p7userinfocanary@127.0.0.1:1234/v1" } },
        @{ Name = "an anthropic baseUrl with user info"; Code = "credential_in_config"; Canary = "p7userinfocanary"; Edit = { param($c) Set-Member $c.providers."claude-api" "baseUrl" "https://p7userinfocanary@api.anthropic.com" } },
        @{ Name = "a baseUrl with a query"; Code = "provider_base_url"; Edit = { param($c) $c.providers.lmstudio.baseUrl = "http://127.0.0.1:1234/v1?x=1" } },
        @{ Name = "an apiKeyEnv of lower-case"; Code = "provider_api_key_env"; Edit = { param($c) $c.providers."claude-api".apiKeyEnv = "lower-case" } },
        @{ Name = "an anthropic provider without apiKeyEnv"; Code = "provider_api_key_env"; Edit = { param($c) $c.providers."claude-api".PSObject.Properties.Remove("apiKeyEnv") } },
        @{ Name = "a remote openai-compatible provider without apiKeyEnv"; Code = "provider_api_key_env"; Edit = { param($c) $c.providers.lmstudio.baseUrl = "https://api.openai.com/v1" } },
        @{ Name = "a claude-cli useApiKey provider without apiKeyEnv"; Code = "provider_api_key_env"; Edit = { param($c) Set-Member $c.providers."claude-plan" "useApiKey" $true } },
        @{ Name = "a claude-cli command with a space-separated argument"; Code = "provider_command"; Edit = { param($c) Set-Member $c.providers."claude-plan" "command" "C:\Tools\claude.exe -p" } },
        @{ Name = "a claude-cli command claude with an argument"; Code = "provider_command"; Edit = { param($c) Set-Member $c.providers."claude-plan" "command" "claude -p" } },
        @{ Name = "a remote profile without reservedOutputTokens"; Code = "remote_profile_incomplete"; Edit = { param($c) $c.profiles.cloud.PSObject.Properties.Remove("reservedOutputTokens") } },
        @{ Name = "a remote profile without contextWindow"; Code = "remote_profile_incomplete"; Edit = { param($c) $c.profiles.cloud.PSObject.Properties.Remove("contextWindow") } },
        @{ Name = "a remote profile without charsPerToken"; Code = "remote_profile_incomplete"; Edit = { param($c) $c.profiles.plan.PSObject.Properties.Remove("charsPerToken") } },
        @{ Name = "a remote profile with timeoutSec 601"; Code = "remote_timeout"; Edit = { param($c) $c.profiles.cloud.timeoutSec = 601 } },
        @{ Name = "a remote profile without timeoutSec and defaults.timeoutSec 900"; Code = "remote_timeout"; Edit = { param($c) $c.profiles.cloud.PSObject.Properties.Remove("timeoutSec"); Set-Member $c.defaults "timeoutSec" 900 } },
        @{ Name = "a chain with an unknown profile"; Code = "agent_chain"; Edit = { param($c) $c.agents.developer.chain = @("fast", "missing-profile") } },
        @{ Name = "a chain with a profile in another letter case"; Code = "agent_chain"; Edit = { param($c) $c.agents.developer.chain = @("fast", "CLOUD") } },
        @{ Name = "a chain with a repeated profile"; Code = "agent_chain"; Edit = { param($c) $c.agents.developer.chain = @("fast", "cloud", "cloud") } },
        @{ Name = "a chain with 5 entries"; Code = "agent_chain"; Edit = { param($c) Set-Member $c.profiles "fast2" ([pscustomobject]@{ model = "test-model-fast"; contextWindow = 16384; timeoutSec = 900; reservedOutputTokens = 4096 }); $c.agents.developer.chain = @("fast", "local-oa", "cloud", "plan", "fast2") } },
        @{ Name = "a chain with 1 entry"; Code = "agent_chain"; Edit = { param($c) $c.agents.developer.chain = @("fast") } },
        @{ Name = "a chain whose first entry is not the profile"; Code = "agent_chain"; Edit = { param($c) $c.agents.developer.chain = @("local-oa", "fast") } },
        @{ Name = "a chain on spec-reviewer"; Code = "agent_chain_not_allowed"; Edit = { param($c) Set-Member $c.agents."spec-reviewer" "chain" @("fast", "local-oa") } },
        @{ Name = "a negative spend.perRunUsd"; Code = "spend"; Edit = { param($c) $c.spend.perRunUsd = -0.01 } },
        @{ Name = "a negative spend.perDayRemoteCalls"; Code = "spend"; Edit = { param($c) $c.spend.perDayRemoteCalls = -1 } }
    )
    foreach ($row in $registryRows) {
        Test-Provider "AC-702 registry_invalid $($row.Code): $($row.Name)" {
            $config = Get-BaseFixture
            & $row.Edit $config
            $canary = ""
            if ($row.ContainsKey("Canary")) { $canary = $row.Canary }
            Assert-Equal "code" $row.Code (Get-RegistryCode -Config $config -Canary $canary)
        }
    }

    Test-Provider "AC-702 registry_invalid credential_in_config: each FR-706 key in a provider, defaults, defaults.options, a profile's options, spend and agents, in three letter cases; the value is never in the message" {
        $failures = New-Object 'System.Collections.Generic.List[string]'
        $count = 0
        foreach ($keyName in @("apiKey", "key", "token", "secret", "password", "authorization", "headers", "env")) {
            foreach ($spelling in @($keyName, $keyName.ToUpperInvariant(), ($keyName.Substring(0, 1).ToUpperInvariant() + $keyName.Substring(1).ToLowerInvariant()))) {
                foreach ($place in @("providers.lmstudio", "providers.claude-api", "defaults", "defaults.options", "profiles.cloud.options", "profiles.fast.options", "spend", "agents.developer", "ollama", "")) {
                    $config = Get-BaseFixture
                    if ($null -eq $config.profiles.cloud.PSObject.Properties["options"]) { Set-Member $config.profiles.cloud "options" ([pscustomobject]@{}) }
                    if ($null -eq $config.profiles.fast.PSObject.Properties["options"]) { Set-Member $config.profiles.fast "options" ([pscustomobject]@{}) }
                    $holder = $config
                    if ($place -ne "") { foreach ($part in $place.Split(".")) { $holder = $holder.$part } }
                    $canary = "p7cred" + [guid]::NewGuid().ToString("N")
                    Set-Member $holder $spelling $canary
                    $code = Get-RegistryCode -Config $config -Canary $canary
                    $count++
                    if ($code -cne "credential_in_config") { $failures.Add("$place.$spelling -> $code") }
                }
            }
        }
        Assert-Equal "rows checked" 240 $count
        Assert-Equal "failures" "" ($failures -join "; ")
    }

    Test-Provider "AC-702 location: 127.0.0.1 is local, api.openai.com is remote, the implicit ollama with a non-loopback URL is local with non_loopback_ollama_url" {
        $local = ConvertTo-HarnessRegistry -Config (Get-BaseFixture)
        Assert-Equal "127.0.0.1" "local" $local.providers.lmstudio.location

        $config = Get-BaseFixture
        $config.providers.lmstudio.baseUrl = "https://api.openai.com/v1"
        Set-Member $config.providers.lmstudio "apiKeyEnv" $script:openAiKeyVariable
        $config.profiles."local-oa".timeoutSec = 600
        Set-Member $config.profiles."local-oa" "charsPerToken" 4.0
        $remote = ConvertTo-HarnessRegistry -Config $config
        Assert-Equal "api.openai.com" "remote" $remote.providers.lmstudio.location
        Assert-Equal "remote endpoint" "https://api.openai.com/v1" $remote.providers.lmstudio.endpoint
        Assert-Equal "remote retries (D-714)" "2,5" ("{0},{1}" -f $remote.providers.lmstudio.maxAttempts, $remote.providers.lmstudio.retryBackoffSec)

        $config = Get-BaseFixture
        $config.ollama.url = "http://10.20.30.40:11434"
        $lan = ConvertTo-HarnessRegistry -Config $config
        Assert-Equal "implicit ollama" "local" $lan.providers.ollama.location
        Assert-Equal "warning" $true (@($lan.warnings) -ccontains "non_loopback_ollama_url")
    }

    Test-Provider "AC-702 a location key in the config is ignored with a warning" {
        $config = Get-BaseFixture
        Set-Member $config.providers.lmstudio "location" "remote"
        Set-Member $config.providers."claude-api" "location" "local"
        $registry = ConvertTo-HarnessRegistry -Config $config
        Assert-Equal "lmstudio stays local" "local" $registry.providers.lmstudio.location
        Assert-Equal "claude-api stays remote" "remote" $registry.providers."claude-api".location
        Assert-Equal "warnings" "location_ignored:providers.lmstudio.location,location_ignored:providers.claude-api.location" ($registry.warnings -join ",")
    }

    Test-Provider "AC-702 own options outside the whitelist give option_not_sent; defaults.options never do; non-ollama options keep only the whitelist" {
        $config = Get-BaseFixture
        Set-Member $config.profiles.cloud "options" ([pscustomobject]@{ temperature = 0.5 })
        $config.profiles."local-oa".options = [pscustomobject]@{ temperature = 0.3; top_k = 40; num_ctx = 16384 }
        $registry = ConvertTo-HarnessRegistry -Config $config
        Assert-Equal "warnings" "option_not_sent:profiles.local-oa.options.top_k,option_not_sent:profiles.local-oa.options.num_ctx,option_not_sent:profiles.cloud.options.temperature" ($registry.warnings -join ",")
        $openAiOptions = Get-HarnessEffectiveOptions -Registry $registry -Profile $registry.profiles."local-oa"
        Assert-Equal "openai-compatible effective options" "temperature" ((@($openAiOptions.PSObject.Properties) | ForEach-Object { $_.Name }) -join ",")
        $anthropicOptions = Get-HarnessEffectiveOptions -Registry $registry -Profile $registry.profiles.cloud
        Assert-Equal "anthropic effective options" "" ((@($anthropicOptions.PSObject.Properties) | ForEach-Object { $_.Name }) -join ",")
        $ollamaOptions = Get-HarnessEffectiveOptions -Registry $registry -Profile $registry.profiles.fast
        Assert-Equal "ollama effective options (unchanged rule)" "temperature,num_ctx" ((@($ollamaOptions.PSObject.Properties) | ForEach-Object { $_.Name }) -join ",")
    }

    # -----------------------------------------------------------------------
    # The provider calls, in process: providers.ps1 from this checkout (the mutation proofs
    # edit it), the Phase 7 fake host, generated canary keys, a temp ApplicationData.
    # -----------------------------------------------------------------------

    . (Join-Path $scriptsDirectory "lib\providers.ps1")
    . (Join-Path $root "tests\lib\provider-fake-host.ps1")

    $script:canary = "p7canary-" + [guid]::NewGuid().ToString("N")
    $script:canaryBase64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($script:canary))
    $savedKeys = @{}
    foreach ($variable in @($script:anthropicKeyVariable, $script:openAiKeyVariable)) {
        $savedKeys[$variable] = [Environment]::GetEnvironmentVariable($variable)
        [Environment]::SetEnvironmentVariable($variable, $script:canary)
    }

    $script:p7AppData = Join-Path $tempRoot "appdata"
    $script:p7Target = Join-Path $tempRoot "p7\t"
    $script:p7TargetTwo = Join-Path $tempRoot "p7\t2"
    $script:p7Logs = Join-Path $tempRoot "p7-telemetry"
    foreach ($folder in @($script:p7AppData, $script:p7Target, $script:p7TargetTwo, $script:p7Logs)) { [void][System.IO.Directory]::CreateDirectory($folder) }
    $script:optInPath = Join-Path $script:p7AppData "ai-harness\remote-optin.json"
    # Package C (FR-711): the price table of the temp harness, literal prices in USD per
    # million tokens, retrieved today (so no price_table_stale); each call starts with an
    # empty spend ledger unless -KeepLedger.
    $script:priceTablePath = Join-Path $harnessRoot ".ai\usage-report.json"
    $script:priceTableToday = [datetime]::UtcNow.ToString("yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture)
    [System.IO.File]::WriteAllText($script:priceTablePath, ('{ "prices": { "retrieved": "' + $script:priceTableToday + '", "currency": "USD", "models": [ { "match": "claude-sonnet-5-5", "input": 2, "output": 10, "cache_read": 0.1, "cache_write_5m": 2.5 }, { "match": "gpt-test", "input": 1, "output": 4 } ] } }'), $utf8NoBom)
    $script:ledgerFolder = Join-Path $harnessRoot "logs\remote-spend"
    $allParts = @("template", "project-instructions", "agent-contract", "agent-role", "approved-specification", "repository-context", "task")

    function Write-OptIn {
        param([object[]]$Entries, [string]$Path = $script:optInPath, [string]$Raw = $null)
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        $text = $Raw
        if ($null -eq $Raw -or $Raw -eq "") { $text = ConvertTo-Json -InputObject ([ordered]@{ schemaVersion = 1; targets = @($Entries) }) -Depth 6 }
        [System.IO.File]::WriteAllText($Path, $text, $utf8NoBom)
    }

    function New-OptInEntry {
        param([string]$Root = $script:p7Target, [string[]]$Providers = @("claude-api", "remote-oa"), [string[]]$Parts = $allParts, $ExpiresAtUtc = "2099-01-01T00:00:00Z")
        return [ordered]@{ root = $Root; providers = @($Providers); parts = @($Parts); approvedBy = "Owner Test"; approvedAtUtc = "2026-12-01T10:00:00Z"; expiresAtUtc = $ExpiresAtUtc }
    }

    function Clear-OptInFiles {
        foreach ($path in @($script:optInPath, (Join-Path $harnessRoot "remote-optin.json"), (Join-Path $harnessRoot ".ai\remote-optin.json"),
                (Join-Path $script:p7Target "remote-optin.json"), (Join-Path $script:p7Target ".ai-harness\remote-optin.json"))) {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        }
    }

    # The base fixture plus a remote openai-compatible provider (remote-oa) and its profile.
    function Get-ProviderRegistry {
        param([scriptblock]$Edit = $null)
        $config = Get-BaseFixture
        Set-Member $config.providers "remote-oa" ([pscustomobject]@{ type = "openai-compatible"; baseUrl = "https://api.openai.com/v1"; apiKeyEnv = $script:openAiKeyVariable })
        Set-Member $config.profiles "remote" ([pscustomobject]@{ provider = "remote-oa"; model = "gpt-test"; contextWindow = 100000; timeoutSec = 600; reservedOutputTokens = 2048; charsPerToken = 4.0; options = [pscustomobject]@{ temperature = 0.1; top_p = 0.9; seed = 3; top_k = 40 } })
        if ($null -ne $Edit) { & $Edit $config }
        return (ConvertTo-HarnessRegistry -Config $config)
    }

    function Get-PartList {
        param([string[]]$Names = @("template", "task"))
        return @($Names | ForEach-Object { [pscustomobject]@{ Name = $_; Kind = "test"; chars = 10 } })
    }

    # One call through Invoke-AgentModel with the fake host. Returns the engine result.
    function Invoke-ProviderCall {
        param(
            [string]$Profile, [object[]]$Answers = @(), $Registry = $null, [object[]]$Parts = (Get-PartList),
            [string]$Target = $script:p7Target, [string]$AppData = $script:p7AppData, [switch]$NoTransport, [switch]$NoTarget,
            $Execution = $null, [scriptblock]$ResponseCheck = $null, [switch]$Telemetry, [switch]$KeepLedger,
            [scriptblock]$Transport = $null, [string]$TelemetryAt = $null
        )
        Reset-ProviderFake -Answers $Answers -Canary $script:canary
        if (-not $KeepLedger -and (Test-Path -LiteralPath $script:ledgerFolder)) { Remove-Item -LiteralPath $script:ledgerFolder -Recurse -Force }
        if ($null -eq $Registry) { $Registry = Get-ProviderRegistry }
        if ($null -eq $Execution) { $Execution = Resolve-HarnessExecution -Agent "developer" -Registry $Registry -Profile $Profile }
        $arguments = @{
            Execution = $Execution; Registry = $Registry; System = "SYSTEM TEXT"; Prompt = "PROMPT TEXT"; Parts = $Parts
            Agent = "developer"; Sleep = $script:ProviderFakeSleep; OnRetry = $script:ProviderFakeOnRetry
            HarnessRoot = $harnessRoot; ApplicationDataRoot = $AppData
        }
        if ($null -ne $Transport) { $arguments.Transport = $Transport }
        elseif (-not $NoTransport) { $arguments.Transport = $script:ProviderFakeTransport }
        if (-not $NoTarget) { $arguments.TargetRoot = $Target }
        if ($null -ne $ResponseCheck) { $arguments.ResponseCheck = $ResponseCheck }
        if ($Telemetry) { $arguments.TelemetryRoot = $script:p7Logs }
        if (-not [string]::IsNullOrEmpty($TelemetryAt)) { $arguments.TelemetryRoot = $TelemetryAt }
        return (Invoke-AgentModel @arguments)
    }

    $openAiOk = '{"id":"c1","choices":[{"index":0,"message":{"role":"assistant","content":"OPENAI ANSWER"},"finish_reason":"stop"}],"usage":{"prompt_tokens":11,"completion_tokens":3,"completion_tokens_details":{"reasoning_tokens":2}}}'
    $anthropicOk = '{"id":"msg_1","type":"message","role":"assistant","content":[{"type":"text","text":"CLAUDE "},{"type":"text","text":"ANSWER"}],"stop_reason":"end_turn","usage":{"input_tokens":12,"output_tokens":4,"cache_read_input_tokens":5,"cache_creation_input_tokens":6}}'

    Clear-OptInFiles
    Write-OptIn -Entries @((New-OptInEntry))

    # -----------------------------------------------------------------------
    # AC-703: requests
    # -----------------------------------------------------------------------

    Test-Provider "AC-703 request: the body keys equal the whitelist of each type (literal table), the URL is the documented path, the header names are the documented ones" {
        $rows = @(
            @{ Profile = "local-oa"; Answer = $openAiOk; Keys = "model,messages,stream,max_tokens,temperature,seed"; Url = "http://127.0.0.1:1234/v1/chat/completions"; Headers = ""; Canary = ""; Roles = "system,user" },
            @{ Profile = "remote"; Answer = $openAiOk; Keys = "model,messages,stream,max_tokens,temperature,top_p,seed"; Url = "https://api.openai.com/v1/chat/completions"; Headers = "Authorization"; Canary = "Authorization"; Roles = "system,user" },
            @{ Profile = "cloud"; Answer = $anthropicOk; Keys = "model,system,messages,max_tokens"; Url = "https://api.anthropic.com/v1/messages"; Headers = "x-api-key,anthropic-version"; Canary = "x-api-key"; Roles = "user" }
        )
        foreach ($row in $rows) {
            $result = Invoke-ProviderCall -Profile $row.Profile -Answers @(@{ Status = 200; Json = $row.Answer })
            Assert-Equal "$($row.Profile) status" "ok" $result.status
            Assert-Equal "$($row.Profile) requests" 1 $script:ProviderFake.Requests.Count
            $request = $script:ProviderFake.Requests[0]
            Assert-Equal "$($row.Profile) body keys" $row.Keys ((@($request.Body.PSObject.Properties) | ForEach-Object { $_.Name }) -join ",")
            Assert-Equal "$($row.Profile) url" $row.Url $request.Url
            Assert-Equal "$($row.Profile) method" "Post" $request.Method
            Assert-Equal "$($row.Profile) purpose" "provider-call" $request.Purpose
            Assert-Equal "$($row.Profile) request members" "Body,Headers,Method,Purpose,TimeoutSec,Url" $request.RequestKeys
            Assert-Equal "$($row.Profile) header names" $row.Headers ($request.HeaderNames -join ",")
            Assert-Equal "$($row.Profile) the canary only in the documented header" $row.Canary ($request.CanaryHeaders -join ",")
            Assert-Equal "$($row.Profile) message roles" $row.Roles ((@($request.Body.messages) | ForEach-Object { $_.role }) -join ",")
            Assert-Equal "$($row.Profile) model" (Resolve-HarnessExecution -Agent "developer" -Registry (Get-ProviderRegistry) -Profile $row.Profile).model $request.Body.model
            foreach ($forbidden in @('"tools"', '"functions"', '"tool_choice"', '"mcp_servers"', '"function_call"', '"num_ctx"', '"top_k"', '"options"')) {
                Assert-True "$($row.Profile) body has no $forbidden" ($request.BodyText.IndexOf($forbidden, [System.StringComparison]::Ordinal) -lt 0)
            }
        }
    }

    Test-Provider "AC-703 request: the system text and the prompt are sent unchanged; stream false; the token limit is reservedOutputTokens; anthropic-version is apiVersion" {
        $null = Invoke-ProviderCall -Profile "remote" -Answers @(@{ Status = 200; Json = $openAiOk })
        $body = $script:ProviderFake.Requests[0].Body
        Assert-Equal "system content" "SYSTEM TEXT" $body.messages[0].content
        Assert-Equal "user content" "PROMPT TEXT" $body.messages[1].content
        Assert-Equal "stream" "False" ([string]$body.stream)
        Assert-Equal "max_tokens" 2048 $body.max_tokens
        Assert-Equal "timeout" 600 $script:ProviderFake.Requests[0].TimeoutSec
        $null = Invoke-ProviderCall -Profile "cloud" -Answers @(@{ Status = 200; Json = $anthropicOk })
        $body = $script:ProviderFake.Requests[0].Body
        Assert-Equal "anthropic system" "SYSTEM TEXT" $body.system
        Assert-Equal "anthropic user" "PROMPT TEXT" $body.messages[0].content
        Assert-Equal "anthropic max_tokens" 8192 $body.max_tokens
    }

    Test-Provider "AC-703 request: systemRole developer gives a developer message and maxTokensField max_completion_tokens is the limit field" {
        $registry = Get-ProviderRegistry -Edit { param($c) Set-Member $c.providers."remote-oa" "systemRole" "developer"; Set-Member $c.providers."remote-oa" "maxTokensField" "max_completion_tokens" }
        $null = Invoke-ProviderCall -Profile "remote" -Registry $registry -Answers @(@{ Status = 200; Json = $openAiOk })
        $body = $script:ProviderFake.Requests[0].Body
        Assert-Equal "roles" "developer,user" ((@($body.messages) | ForEach-Object { $_.role }) -join ",")
        Assert-Equal "keys" "model,messages,stream,max_completion_tokens,temperature,top_p,seed" ((@($body.PSObject.Properties) | ForEach-Object { $_.Name }) -join ",")
    }

    Test-Provider "AC-703 request: the anthropic body from the base fixture (shipped defaults.options temperature 0.2) has no temperature, top_p, top_k or num_ctx, and the load gives no option_not_sent for them" {
        $registry = ConvertTo-HarnessRegistry -Config (Get-BaseFixture)
        Assert-Equal "load warnings" "" (@($registry.warnings | Where-Object { $_.StartsWith("option_not_sent", [System.StringComparison]::Ordinal) }) -join ",")
        $null = Invoke-ProviderCall -Profile "cloud" -Registry $registry -Answers @(@{ Status = 200; Json = $anthropicOk })
        $text = $script:ProviderFake.Requests[0].BodyText
        foreach ($key in @("temperature", "top_p", "top_k", "num_ctx")) { Assert-True "no $key" ($text.IndexOf('"' + $key + '"', [System.StringComparison]::Ordinal) -lt 0) }
    }

    Test-Provider "AC-703 request (mutation target): an execution whose options hold keys outside the whitelist sends only the whitelist" {
        $registry = Get-ProviderRegistry
        foreach ($profileName in @("remote", "cloud")) {
            $execution = Resolve-HarnessExecution -Agent "developer" -Registry $registry -Profile $profileName
            $execution.options = [pscustomobject][ordered]@{ temperature = 0.2; top_k = 40; num_ctx = 16384; tools = "x"; stop = "y" }
            $answer = $openAiOk
            if ($profileName -ceq "cloud") { $answer = $anthropicOk }
            $null = Invoke-ProviderCall -Profile $profileName -Registry $registry -Execution $execution -Answers @(@{ Status = 200; Json = $answer })
            $expected = "model,messages,stream,max_tokens,temperature"
            if ($profileName -ceq "cloud") { $expected = "model,system,messages,max_tokens" }
            Assert-Equal "$profileName body keys" $expected ((@($script:ProviderFake.Requests[0].Body.PSObject.Properties) | ForEach-Object { $_.Name }) -join ",")
        }
    }

    # -----------------------------------------------------------------------
    # AC-703: responses (literal fixtures, one row per line of the FR-702 table)
    # -----------------------------------------------------------------------

    $responseRows = @(
        @{ Name = "openai stop"; Profile = "remote"; Json = $openAiOk; Status = "ok"; Text = "OPENAI ANSWER"; Category = ""; Detail = ""; Warnings = ""; Thinking = 0 },
        @{ Name = "openai length with text"; Profile = "remote"; Json = '{"choices":[{"message":{"content":"PART"},"finish_reason":"length"}]}'; Status = "ok"; Text = "PART"; Category = ""; Detail = ""; Warnings = "output_truncated"; Thinking = 0 },
        @{ Name = "openai length with null content"; Profile = "remote"; Json = '{"choices":[{"message":{"content":null},"finish_reason":"length"}]}'; Status = "error"; Text = ""; Category = "thinking_budget_exhausted"; Detail = ""; Warnings = ""; Thinking = 0 },
        @{ Name = "openai content_filter"; Profile = "remote"; Json = '{"choices":[{"message":{"content":"x"},"finish_reason":"content_filter"}]}'; Status = "error"; Text = ""; Category = "provider_refused"; Detail = "content_filter"; Warnings = ""; Thinking = 0 },
        @{ Name = "openai finish tool_calls"; Profile = "remote"; Json = '{"choices":[{"message":{"content":"x"},"finish_reason":"tool_calls"}]}'; Status = "error"; Text = ""; Category = "format_invalid"; Detail = "tool_use_returned"; Warnings = ""; Thinking = 0 },
        @{ Name = "openai finish function_call"; Profile = "remote"; Json = '{"choices":[{"message":{"content":"x"},"finish_reason":"function_call"}]}'; Status = "error"; Text = ""; Category = "format_invalid"; Detail = "tool_use_returned"; Warnings = ""; Thinking = 0 },
        @{ Name = "openai a tool_calls array with stop"; Profile = "remote"; Json = '{"choices":[{"message":{"content":"x","tool_calls":[{"id":"1","type":"function","function":{"name":"run","arguments":"{}"}}]},"finish_reason":"stop"}]}'; Status = "error"; Text = ""; Category = "format_invalid"; Detail = "tool_use_returned"; Warnings = ""; Thinking = 0 },
        @{ Name = "openai null content with stop"; Profile = "remote"; Json = '{"choices":[{"message":{"content":null},"finish_reason":"stop"}]}'; Status = "error"; Text = ""; Category = "empty_response"; Detail = ""; Warnings = ""; Thinking = 0 },
        @{ Name = "openai think blocks"; Profile = "local-oa"; Json = '{"choices":[{"message":{"content":"<think>abc</think>\n  ANSWER"},"finish_reason":"stop"}]}'; Status = "ok"; Text = "ANSWER"; Category = ""; Detail = ""; Warnings = ""; Thinking = 3 },
        @{ Name = "openai reasoning_content"; Profile = "remote"; Json = '{"choices":[{"message":{"content":"ANSWER","reasoning_content":"xyz12"},"finish_reason":"stop"}]}'; Status = "ok"; Text = "ANSWER"; Category = ""; Detail = ""; Warnings = ""; Thinking = 5 },
        @{ Name = "anthropic text blocks"; Profile = "cloud"; Json = $anthropicOk; Status = "ok"; Text = "CLAUDE ANSWER"; Category = ""; Detail = ""; Warnings = ""; Thinking = 0 },
        @{ Name = "anthropic refusal"; Profile = "cloud"; Json = '{"content":[{"type":"text","text":"no"}],"stop_reason":"refusal"}'; Status = "error"; Text = ""; Category = "provider_refused"; Detail = "refusal"; Warnings = ""; Thinking = 0 },
        @{ Name = "anthropic tool_use block"; Profile = "cloud"; Json = '{"content":[{"type":"text","text":"x"},{"type":"tool_use","id":"t1","name":"run","input":{}}],"stop_reason":"end_turn"}'; Status = "error"; Text = ""; Category = "format_invalid"; Detail = "tool_use_returned"; Warnings = ""; Thinking = 0 },
        @{ Name = "anthropic stop tool_use"; Profile = "cloud"; Json = '{"content":[{"type":"text","text":"x"}],"stop_reason":"tool_use"}'; Status = "error"; Text = ""; Category = "format_invalid"; Detail = "tool_use_returned"; Warnings = ""; Thinking = 0 },
        @{ Name = "anthropic pause_turn"; Profile = "cloud"; Json = '{"content":[{"type":"text","text":"x"}],"stop_reason":"pause_turn"}'; Status = "error"; Text = ""; Category = "format_invalid"; Detail = "tool_use_returned"; Warnings = ""; Thinking = 0 },
        @{ Name = "anthropic max_tokens with no text"; Profile = "cloud"; Json = '{"content":[],"stop_reason":"max_tokens"}'; Status = "error"; Text = ""; Category = "thinking_budget_exhausted"; Detail = ""; Warnings = ""; Thinking = 0 },
        @{ Name = "anthropic max_tokens with text"; Profile = "cloud"; Json = '{"content":[{"type":"text","text":"PART"}],"stop_reason":"max_tokens"}'; Status = "ok"; Text = "PART"; Category = ""; Detail = ""; Warnings = "output_truncated"; Thinking = 0 },
        @{ Name = "anthropic model_context_window_exceeded"; Profile = "cloud"; Json = '{"content":[{"type":"text","text":"x"}],"stop_reason":"model_context_window_exceeded"}'; Status = "error"; Text = ""; Category = "context_budget_exceeded"; Detail = "model_context_window_exceeded"; Warnings = ""; Thinking = 0 }
    )
    foreach ($row in $responseRows) {
        Test-Provider "AC-703 response: $($row.Name) gives $($row.Status) $($row.Category)" {
            $result = Invoke-ProviderCall -Profile $row.Profile -Answers @(@{ Status = 200; Json = $row.Json })
            Assert-Equal "status" $row.Status $result.status
            Assert-Equal "text" $row.Text $result.text
            $category = ""; $detail = ""
            if ($null -ne $result.error) { $category = $result.error.category; $detail = $result.error.detail }
            Assert-Equal "category" $row.Category $category
            Assert-Equal "detail" $row.Detail $detail
            Assert-Equal "warnings" $row.Warnings ($result.meta.warnings -join ",")
            Assert-Equal "thinking characters" $row.Thinking $result.meta.thinkingChars
            Assert-Equal "one request" 1 $script:ProviderFake.Requests.Count
        }
    }

    Test-Provider "AC-703 response: the -ResponseCheck hook runs for a provider type; usage maps to the token fields" {
        $result = Invoke-ProviderCall -Profile "cloud" -Answers @(@{ Status = 200; Json = $anthropicOk }) -ResponseCheck { param($Text) if ($Text -cne "OTHER") { "format_invalid" } }
        Assert-Equal "category" "format_invalid" $result.error.category
        Assert-Equal "detail" "format_invalid" $result.error.detail
        $result = Invoke-ProviderCall -Profile "cloud" -Answers @(@{ Status = 200; Json = $anthropicOk })
        Assert-Equal "anthropic tokens" "12,4,5,6" ("{0},{1},{2},{3}" -f $result.meta.inputTokens, $result.meta.outputTokens, $result.meta.cacheReadTokens, $result.meta.cacheWriteTokens)
        Assert-Equal "provider fields" "claude-api,anthropic,remote" ("{0},{1},{2}" -f $result.meta.provider, $result.meta.providerType, $result.meta.location)
        $result = Invoke-ProviderCall -Profile "remote" -Answers @(@{ Status = 200; Json = $openAiOk })
        Assert-Equal "openai tokens" "11,3,2" ("{0},{1},{2}" -f $result.meta.inputTokens, $result.meta.outputTokens, $result.meta.reasoningTokens)
    }

    # -----------------------------------------------------------------------
    # AC-703: errors (FR-704 order; FR-703 items 2 to 5)
    # -----------------------------------------------------------------------

    $spendBody = '{"type":"error","error":{"type":"rate_limit_error","message":"spend limit","details":{"error_code":"enforced_spend_limit_reached"}},"request_id":"req_1"}'
    $errorRows = @(
        @{ Name = "anthropic 401"; Profile = "cloud"; Answers = @(@{ Status = 401; Json = '{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}' }); Category = "auth_failed"; Requests = 1; Sleeps = ""; Detail = "invalid x-api-key"; Http = 401 },
        @{ Name = "anthropic 403"; Profile = "cloud"; Answers = @(@{ Status = 403; Json = '{"type":"error","error":{"type":"permission_error","message":"no"}}' }); Category = "auth_failed"; Requests = 1; Sleeps = ""; Detail = "no"; Http = 403 },
        @{ Name = "anthropic 402"; Profile = "cloud"; Answers = @(@{ Status = 402; Json = '{"type":"error","error":{"type":"billing_error","message":"pay"}}' }); Category = "provider_spend_limit"; Requests = 1; Sleeps = ""; Detail = "pay"; Http = 402 },
        @{ Name = "anthropic enforced_spend_limit_reached on 400"; Profile = "cloud"; Answers = @(@{ Status = 400; Json = $spendBody }, @{ Status = 200; Json = $anthropicOk }); Category = "provider_spend_limit"; Requests = 1; Sleeps = ""; Detail = "spend limit"; Http = 400 },
        @{ Name = "anthropic enforced_spend_limit_reached on 429"; Profile = "cloud"; Answers = @(@{ Status = 429; Json = $spendBody; Headers = @{ "retry-after" = "1" } }, @{ Status = 200; Json = $anthropicOk }); Category = "provider_spend_limit"; Requests = 1; Sleeps = ""; Detail = "spend limit"; Http = 429 },
        @{ Name = "anthropic 400 workspace limit without error_code (A-711)"; Profile = "cloud"; Answers = @(@{ Status = 400; Json = '{"type":"error","error":{"type":"invalid_request_error","message":"workspace limit"}}' }); Category = "http_4xx"; Requests = 1; Sleeps = ""; Detail = "workspace limit"; Http = 400 },
        @{ Name = "anthropic 429 retry-after 3, then ok"; Profile = "cloud"; Answers = @(@{ Status = 429; Json = '{"type":"error","error":{"type":"rate_limit_error","message":"slow"}}'; Headers = @{ "Retry-After" = "3" } }, @{ Status = 200; Json = $anthropicOk }); Category = ""; Requests = 2; Sleeps = "3"; Detail = ""; Http = "" },
        @{ Name = "anthropic 429 retry-after 61 uses the backoff"; Profile = "cloud"; Answers = @(@{ Status = 429; Json = '{}'; Headers = @{ "retry-after" = "61" } }, @{ Status = 429; Json = '{}' }); Category = "rate_limited"; Requests = 2; Sleeps = "5"; Detail = "{}"; Http = 429 },
        @{ Name = "anthropic 429 x-should-retry false"; Profile = "cloud"; Answers = @(@{ Status = 429; Json = '{}'; Headers = @{ "x-should-retry" = "false" } }, @{ Status = 200; Json = $anthropicOk }); Category = "rate_limited"; Requests = 1; Sleeps = ""; Detail = "{}"; Http = 429 },
        @{ Name = "anthropic 503 x-should-retry false"; Profile = "cloud"; Answers = @(@{ Status = 503; Json = '{}'; Headers = @{ "x-should-retry" = "false" } }, @{ Status = 200; Json = $anthropicOk }); Category = "http_5xx"; Requests = 1; Sleeps = ""; Detail = "{}"; Http = 503 },
        @{ Name = "anthropic 401 x-should-retry true is still not retried"; Profile = "cloud"; Answers = @(@{ Status = 401; Json = '{}'; Headers = @{ "x-should-retry" = "true" } }, @{ Status = 200; Json = $anthropicOk }); Category = "auth_failed"; Requests = 1; Sleeps = ""; Detail = "{}"; Http = 401 },
        @{ Name = "anthropic 504 is retried, then ok"; Profile = "cloud"; Answers = @(@{ Status = 504; Json = '{"type":"error","error":{"type":"timeout_error","message":"t"}}' }, @{ Status = 200; Json = $anthropicOk }); Category = ""; Requests = 2; Sleeps = "5"; Detail = ""; Http = "" },
        @{ Name = "anthropic 529 twice is http_5xx after maxAttempts 2"; Profile = "cloud"; Answers = @(@{ Status = 529; Json = '{"type":"error","error":{"type":"overloaded_error","message":"busy"}}' }, @{ Status = 529; Json = '{"type":"error","error":{"type":"overloaded_error","message":"busy"}}' }); Category = "http_5xx"; Requests = 2; Sleeps = "5"; Detail = "busy"; Http = 529 },
        @{ Name = "anthropic 404"; Profile = "cloud"; Answers = @(@{ Status = 404; Json = '{"type":"error","error":{"type":"not_found_error","message":"model"}}' }); Category = "http_4xx"; Requests = 1; Sleeps = ""; Detail = "model"; Http = 404 },
        @{ Name = "openai 401"; Profile = "remote"; Answers = @(@{ Status = 401; Json = '{"error":{"message":"bad key","type":"invalid_request_error","code":"invalid_api_key"}}' }); Category = "auth_failed"; Requests = 1; Sleeps = ""; Detail = "bad key"; Http = 401 },
        @{ Name = "openai 402 is http_4xx (FR-703: items 2 to 5)"; Profile = "remote"; Answers = @(@{ Status = 402; Json = '{"error":{"message":"quota","code":"enforced_spend_limit_reached"}}' }); Category = "http_4xx"; Requests = 1; Sleeps = ""; Detail = "quota"; Http = 402 },
        @{ Name = "openai error as a string"; Profile = "local-oa"; Answers = @(@{ Status = 400; Json = '{"error":"model not loaded"}' }); Category = "http_4xx"; Requests = 1; Sleeps = ""; Detail = "model not loaded"; Http = 400 },
        @{ Name = "openai 429 retry-after 0, then ok"; Profile = "remote"; Answers = @(@{ Status = 429; Json = '{}'; Headers = @{ "retry-after" = "0" } }, @{ Status = 200; Json = $openAiOk }); Category = ""; Requests = 2; Sleeps = ""; Detail = ""; Http = "" },
        @{ Name = "anthropic unreachable"; Profile = "cloud"; Answers = @(@{ Unreachable = $true }); Category = "transport_unreachable"; Requests = 1; Sleeps = ""; Detail = "System.Net.WebException ConnectFailure"; Http = "" },
        @{ Name = "anthropic timeout"; Profile = "cloud"; Answers = @(@{ Timeout = $true }); Category = "timeout"; Requests = 1; Sleeps = ""; Detail = "System.Net.WebException Timeout"; Http = "" }
    )
    foreach ($row in $errorRows) {
        Test-Provider "AC-703 error: $($row.Name) gives '$($row.Category)'" {
            $result = Invoke-ProviderCall -Profile $row.Profile -Answers $row.Answers
            $category = ""; $detail = ""; $http = ""
            if ($null -ne $result.error) { $category = $result.error.category; $detail = $result.error.detail; $http = $result.error.httpStatus }
            Assert-Equal "category" $row.Category $category
            Assert-Equal "requests" $row.Requests $script:ProviderFake.Requests.Count
            Assert-Equal "sleeps" $row.Sleeps ($script:ProviderFake.Sleeps -join ",")
            Assert-Equal "detail" $row.Detail $detail
            Assert-Equal "httpStatus" $row.Http $http
            Assert-Equal "attempts" $row.Requests $result.meta.attempts
            if ($null -ne $result.error) { Assert-True "hint names no Ollama: $($result.error.hint)" ($result.error.hint.IndexOf("Ollama", [System.StringComparison]::OrdinalIgnoreCase) -lt 0) }
        }
    }

    # -----------------------------------------------------------------------
    # AC-703: the FR-719 table (engine name, run category, hint)
    # -----------------------------------------------------------------------

    $categoryRows = @(
        @{ Name = "auth_failed"; Run = "auth_failed"; Hint = "The provider claude-api refused the key in AI_HARNESS_P7_TEST_ANTHROPIC_KEY." },
        @{ Name = "rate_limited"; Run = "rate_limited"; Hint = "The provider claude-api limited the request rate." },
        @{ Name = "provider_spend_limit"; Run = "provider_spend_limit"; Hint = "The provider claude-api reports a spend or billing limit." },
        @{ Name = "provider_refused"; Run = "provider_refused"; Hint = "The model refused the request." },
        @{ Name = "provider_error"; Run = "provider_error"; Hint = "claude -p failed (exit <n>)." },
        @{ Name = "provider_unavailable"; Run = "provider_unavailable"; Hint = "The provider claude-api cannot be called by this harness version." },
        @{ Name = "credential_missing"; Run = "credential_missing"; Hint = "Set the environment variable AI_HARNESS_P7_TEST_ANTHROPIC_KEY." },
        @{ Name = "egress_not_allowed"; Run = "egress_not_allowed"; Hint = "Add an opt-in entry for this target and provider in <ApplicationData>\ai-harness\remote-optin.json." },
        @{ Name = "spend_limit_exceeded"; Run = "spend_limit_exceeded"; Hint = "Raise spend in .ai/config.json or wait for the next UTC day." }
    )
    Test-Provider "AC-703 FR-719: each new engine name has its run category and its hint; transport_unreachable is provider_unreachable for every type but ollama" {
        foreach ($row in $categoryRows) {
            $info = Get-AgentErrorCategory -Category $row.Name -ProviderType "anthropic" -ProviderName "claude-api" -CredentialVariable $script:anthropicKeyVariable
            Assert-Equal "$($row.Name) hint" $row.Hint $info.hint
            Assert-Equal "$($row.Name) run category" $row.Run (ConvertTo-HarnessCliCategory -EngineCategory $row.Name)
            Assert-Equal "$($row.Name) retryable" ([string]($row.Name -ceq "rate_limited")) ([string]$info.retryable)
        }
        Assert-Equal "claude-cli provider_unavailable" "<command> was not found, is not a .exe, or the call folder is in a repository." (Get-AgentErrorCategory -Category "provider_unavailable" -ProviderType "claude-cli").hint
        foreach ($type in @("openai-compatible", "anthropic", "claude-cli")) { Assert-Equal "$type unreachable" "provider_unreachable" (ConvertTo-HarnessCliCategory -EngineCategory "transport_unreachable" -ProviderType $type) }
        Assert-Equal "ollama unreachable" "ollama_unreachable" (ConvertTo-HarnessCliCategory -EngineCategory "transport_unreachable" -ProviderType "ollama")
        Assert-Equal "default unreachable" "ollama_unreachable" (ConvertTo-HarnessCliCategory -EngineCategory "transport_unreachable")
    }

    Test-Provider "AC-703 FR-719: no hint for a non-Ollama type names Ollama; every hint for type ollama is unchanged" {
        $names = @("http_5xx", "http_4xx", "timeout", "transport_unreachable", "transport_reset", "transport_other", "context_budget_exceeded", "thinking_budget_exhausted", "empty_response", "format_invalid", "model_not_installed", "model_load_failed") + @($categoryRows | ForEach-Object { $_.Name })
        Assert-Equal "names" 21 $names.Count
        foreach ($name in $names) {
            foreach ($type in @("openai-compatible", "anthropic", "claude-cli")) {
                $hint = (Get-AgentErrorCategory -Category $name -ProviderType $type -ProviderName "p" -CredentialVariable "V").hint
                Assert-True "$type $name hint is not blank" ($hint.Trim().Length -gt 0)
                Assert-True "$type $name hint names no Ollama: $hint" ($hint.IndexOf("Ollama", [System.StringComparison]::OrdinalIgnoreCase) -lt 0 -and $hint.IndexOf("ollama.", [System.StringComparison]::OrdinalIgnoreCase) -lt 0)
            }
            Assert-Equal "$name ollama hint unchanged" (Get-AgentErrorCategory -Category $name).hint (Get-AgentErrorCategory -Category $name -ProviderType "ollama").hint
        }
        $failure = [pscustomobject]@{ exceptionType = "System.Net.WebException"; webStatus = "ProtocolError"; body = '{"error":"llama-server process has terminated"}' }
        Assert-Equal "ollama 5xx load text" "model_load_failed" (Get-AgentErrorCategory -Failure $failure -HttpStatus 500).category
        Assert-Equal "anthropic 5xx never reads the Ollama load text" "http_5xx" (Get-AgentErrorCategory -Failure $failure -HttpStatus 500 -ProviderType "anthropic").category
    }

    # D-717: with no injected -Transport the provider call goes through Invoke-OllamaHttp,
    # which reaches the tripwire (offline). These tests take their own tripwire count back.
    Test-Provider "D-717 default transport for a provider call: Invoke-OllamaHttp with -ContentType application/json, -Body and -Headers (names only kept), no secret in the result" {
        $tripwireBefore = $script:ProviderFakeTripwire
        $script:ProviderFakeTripwireCalls.Clear()
        try {
            $result = Invoke-ProviderCall -Profile "cloud" -NoTransport
            $reached = $script:ProviderFakeTripwire - $tripwireBefore
        }
        finally { $script:ProviderFakeTripwire = $tripwireBefore }
        Assert-True "the default transport was reached" ($reached -ge 1)
        Assert-Equal "one tripwire call per attempt" $result.meta.attempts $reached
        Assert-Equal "fake transport not used" 0 $script:ProviderFake.Requests.Count
        foreach ($call in $script:ProviderFakeTripwireCalls) {
            Assert-Equal "bound parameters" "Body,ContentType,Headers,Method,TimeoutSec,Uri" $call.Bound
            Assert-Equal "content type" "application/json" $call.ContentType
            Assert-Equal "header names" "anthropic-version,x-api-key" ((@($call.HeaderNames -split ",") | Sort-Object) -join ",")
        }
        Assert-Equal "category" "transport_other" $result.error.category
        Assert-Equal "model called" "True" ([string]$result.meta.modelCalled)
        $resultText = ($result | ConvertTo-Json -Depth 8 -Compress)
        Assert-True "the canary is not in the result" ($resultText.IndexOf($script:canary, [System.StringComparison]::Ordinal) -lt 0)
    }

    Test-Provider "D-717 Invoke-OllamaHttp sends -Headers only for Purpose provider-call with a non-empty map; the Ollama purposes never do" {
        $tripwireBefore = $script:ProviderFakeTripwire
        $script:ProviderFakeTripwireCalls.Clear()
        $headers = [ordered]@{ "x-api-key" = "not-a-key" }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes('{}')
        try {
            $generate = Invoke-OllamaHttp -Request @{ Url = "http://127.0.0.1:9/api/generate"; Method = "Post"; Body = $bytes; TimeoutSec = 5; Purpose = "generate"; Headers = $headers }
            $null = Invoke-OllamaHttp -Request @{ Url = "http://127.0.0.1:9/api/generate"; Method = "Post"; Body = $bytes; TimeoutSec = 5; Purpose = "warmup"; Headers = $headers }
            $null = Invoke-OllamaHttp -Request @{ Url = "http://127.0.0.1:9/api/tags"; Method = "Get"; Body = $null; TimeoutSec = 5; Purpose = "tags"; Headers = $headers }
            $null = Invoke-OllamaHttp -Request @{ Url = "http://127.0.0.1:9/v1"; Method = "Post"; Body = $bytes; TimeoutSec = 5; Purpose = "provider-call"; Headers = [ordered]@{} }
            $provider = Invoke-OllamaHttp -Request @{ Url = "http://127.0.0.1:9/v1"; Method = "Post"; Body = $bytes; TimeoutSec = 5; Purpose = "provider-call"; Headers = $headers }
        }
        finally { $script:ProviderFakeTripwire = $tripwireBefore }
        $bound = @($script:ProviderFakeTripwireCalls | ForEach-Object { $_.Bound })
        Assert-Equal "generate" "Body,ContentType,Method,TimeoutSec,Uri" $bound[0]
        Assert-Equal "warmup" "Body,ContentType,Method,TimeoutSec,Uri" $bound[1]
        Assert-Equal "tags" "Method,TimeoutSec,Uri" $bound[2]
        Assert-Equal "provider-call, empty Headers" "Body,ContentType,Method,TimeoutSec,Uri" $bound[3]
        Assert-Equal "provider-call" "Body,ContentType,Headers,Method,TimeoutSec,Uri" $bound[4]
        Assert-Equal "provider-call header names" "x-api-key" $script:ProviderFakeTripwireCalls[4].HeaderNames
        Assert-Equal "the Ollama record is unchanged (no responseHeaders)" "failure,httpStatus,ok,response" ((@($generate.PSObject.Properties.Name) | Sort-Object) -join ",")
        Assert-Equal "the provider record has responseHeaders" "failure,httpStatus,ok,response,responseHeaders" ((@($provider.PSObject.Properties.Name) | Sort-Object) -join ",")
    }

    Test-Provider "AC-703 claude-cli is not started in package A: provider_unavailable after the opt-in, nothing sent" {
        $config = Get-BaseFixture
        $registry = ConvertTo-HarnessRegistry -Config $config
        $optInBefore = [System.IO.File]::ReadAllText($script:optInPath)
        Write-OptIn -Entries @((New-OptInEntry -Providers @("claude-plan")))
        try {
            $result = Invoke-ProviderCall -Profile "plan" -Registry $registry
            Assert-Equal "category" "provider_unavailable" $result.error.category
            Assert-Equal "detail" "claude_cli_runner_not_available" $result.error.detail
            Assert-Equal "requests" 0 $script:ProviderFake.Requests.Count
        }
        finally { Write-OptIn -Raw $optInBefore }
    }

    # -----------------------------------------------------------------------
    # AC-707 (HTTP part): no credential leaks
    # -----------------------------------------------------------------------

    Test-Provider "AC-707 the canary never leaves the documented header: success, a 401 echoing the key, an echo after 490 characters, a non-JSON echo; telemetry, results and their Base64 form hold no canary; [REDACTED] stands where the echo was" {
        if (Test-Path -LiteralPath $script:p7Logs) { Remove-Item -LiteralPath $script:p7Logs -Recurse -Force }
        $echo490 = ("a" * 490) + $script:canary + " tail"
        $cases = @(
            @{ Profile = "cloud"; Answers = @(@{ Status = 200; Json = $anthropicOk }); Detail = $null },
            @{ Profile = "remote"; Answers = @(@{ Status = 200; Json = $openAiOk }); Detail = $null },
            @{ Profile = "cloud"; Answers = @(@{ Status = 401; Json = ('{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key ' + $script:canary + '"}}') }); Detail = "invalid x-api-key [REDACTED]" },
            @{ Profile = "remote"; Answers = @(@{ Status = 401; Json = ('{"error":{"message":"Incorrect API key provided: ' + $script:canary + '","type":"invalid_request_error"}}') }); Detail = "Incorrect API key provided: [REDACTED]" },
            @{ Profile = "cloud"; Answers = @(@{ Status = 400; Json = ('{"type":"error","error":{"type":"invalid_request_error","message":"' + $echo490 + '"}}') }); Detail = (("a" * 490) + "[REDACTED]") },
            @{ Profile = "remote"; Answers = @(@{ Status = 400; Json = ('key=' + $script:canary + ' not json') }); Detail = "key=[REDACTED] not json" },
            @{ Profile = "cloud"; Answers = @(@{ Status = 200; Json = ('{"content":[{"type":"text","text":"echo ' + $script:canary + '"}],"stop_reason":"end_turn"}') }); Detail = $null }
        )
        $results = New-Object 'System.Collections.Generic.List[object]'
        foreach ($case in $cases) {
            $result = Invoke-ProviderCall -Profile $case.Profile -Answers $case.Answers -Telemetry
            $results.Add($result)
            $request = $script:ProviderFake.Requests[0]
            $expectedHeader = "x-api-key"
            if ($case.Profile -ceq "remote") { $expectedHeader = "Authorization" }
            Assert-Equal "$($case.Profile) canary header" $expectedHeader ($request.CanaryHeaders -join ",")
            Assert-True "$($case.Profile) body holds no canary" ($request.BodyText.IndexOf($script:canary, [System.StringComparison]::Ordinal) -lt 0)
            if ($null -ne $case.Detail) { Assert-Equal "$($case.Profile) redacted detail" $case.Detail $result.error.detail }
        }
        Assert-Equal "the echo in an answer text is redacted" "echo [REDACTED]" $results[6].text
        $dump = ConvertTo-Json -InputObject $results.ToArray() -Depth 12
        foreach ($file in @(Get-ChildItem -LiteralPath $script:p7Logs -Recurse -File)) { $dump += [System.IO.File]::ReadAllText($file.FullName) }
        Assert-True "telemetry was written" (@(Get-ChildItem -LiteralPath $script:p7Logs -Recurse -File).Count -gt 0)
        Assert-True "no canary in results and telemetry" ($dump.IndexOf($script:canary, [System.StringComparison]::Ordinal) -lt 0)
        Assert-True "no Base64 canary" ($dump.IndexOf($script:canaryBase64, [System.StringComparison]::Ordinal) -lt 0)
        Assert-True "[REDACTED] is in the telemetry" ($dump.IndexOf("[REDACTED]", [System.StringComparison]::Ordinal) -ge 0)
    }

    Test-Provider "AC-707 a missing or blank credential variable gives credential_missing with no request" {
        foreach ($value in @($null, "  ")) {
            [Environment]::SetEnvironmentVariable($script:anthropicKeyVariable, $value)
            try {
                $result = Invoke-ProviderCall -Profile "cloud" -Answers @(@{ Status = 200; Json = $anthropicOk })
                Assert-Equal "category" "credential_missing" $result.error.category
                Assert-Equal "requests" 0 $script:ProviderFake.Requests.Count
                Assert-Equal "model called" "False" ([string]$result.meta.modelCalled)
                Assert-Equal "detail names the variable" "the environment variable $($script:anthropicKeyVariable) is not set" $result.error.detail
            }
            finally { [Environment]::SetEnvironmentVariable($script:anthropicKeyVariable, $script:canary) }
        }
        $credential = Get-ProviderCredential -Provider (Get-ProviderRegistry).providers."claude-api"
        Assert-Equal "the credential record holds no value" "required,variable,present" ((@($credential.PSObject.Properties) | ForEach-Object { $_.Name }) -join ",")
    }

    Test-Provider "AC-707 redaction comes before the 500-character cut (literal rows)" {
        Assert-Equal "echo at 490" (("b" * 490) + "[REDACTED]") (Get-ProviderDetailText -Text (("b" * 490) + "SECRET-VALUE-123") -Secret "SECRET-VALUE-123")
        Assert-Equal "two echoes" "x [REDACTED] y [REDACTED]" (Get-ProviderDetailText -Text "x SECRET-VALUE-123 y SECRET-VALUE-123" -Secret "SECRET-VALUE-123")
        Assert-Equal "no secret" "plain" (Get-ProviderDetailText -Text "plain" -Secret "")
        Assert-Equal "cut" 500 (Get-ProviderDetailText -Text ("c" * 900) -Secret "zz").Length
    }

    # -----------------------------------------------------------------------
    # AC-708 (check part): the opt-in is enforced before any request
    # -----------------------------------------------------------------------

    $optInRows = @(
        @{ Name = "no opt-in file"; Setup = { }; Detail = "optin_missing"; Warning = "" },
        @{ Name = "an unparsable file"; Setup = { Write-OptIn -Raw "{ not json" }; Detail = "optin_unparsable"; Warning = "" },
        @{ Name = "schemaVersion 2"; Setup = { Write-OptIn -Raw '{"schemaVersion":2,"targets":[]}' }; Detail = "optin_invalid"; Warning = "" },
        @{ Name = "an entry for another root"; Setup = { Write-OptIn -Entries @((New-OptInEntry -Root $script:p7TargetTwo)) }; Detail = "optin_no_entry_for_target"; Warning = "" },
        @{ Name = "an entry for another provider"; Setup = { Write-OptIn -Entries @((New-OptInEntry -Providers @("remote-oa"))) }; Detail = "optin_provider_not_listed"; Warning = "" },
        @{ Name = "an expired entry"; Setup = { Write-OptIn -Entries @((New-OptInEntry -ExpiresAtUtc "2020-01-01T00:00:00Z")) }; Detail = "optin_expired"; Warning = "" },
        @{ Name = "an entry without approvedBy"; Setup = { $entry = New-OptInEntry; $entry.approvedBy = " "; Write-OptIn -Entries @($entry) }; Detail = "optin_entry_invalid"; Warning = "" },
        @{ Name = "an entry without repository-context while the prompt holds context files"; Setup = { Write-OptIn -Entries @((New-OptInEntry -Parts @("template", "task"))) }; Parts = @("template", "task", "repository-context"); Detail = "optin_part_not_listed:repository-context"; Warning = "" },
        @{ Name = "a file only in <target>\.ai-harness"; Setup = { Write-OptIn -Entries @((New-OptInEntry)) -Path (Join-Path $script:p7Target ".ai-harness\remote-optin.json") }; Detail = "optin_missing"; Warning = (Join-Path $script:p7Target ".ai-harness\remote-optin.json") },
        @{ Name = "a file only at the target root"; Setup = { Write-OptIn -Entries @((New-OptInEntry)) -Path (Join-Path $script:p7Target "remote-optin.json") }; Detail = "optin_missing"; Warning = (Join-Path $script:p7Target "remote-optin.json") },
        @{ Name = "a file only in <harness>\.ai"; Setup = { Write-OptIn -Entries @((New-OptInEntry)) -Path (Join-Path $harnessRoot ".ai\remote-optin.json") }; Detail = "optin_missing"; Warning = (Join-Path $harnessRoot ".ai\remote-optin.json") },
        @{ Name = "a file only at the harness root"; Setup = { Write-OptIn -Entries @((New-OptInEntry)) -Path (Join-Path $harnessRoot "remote-optin.json") }; Detail = "optin_missing"; Warning = (Join-Path $harnessRoot "remote-optin.json") },
        @{ Name = "ApplicationData inside the harness root"; AppData = (Join-Path $harnessRoot "appdata"); Setup = { Write-OptIn -Entries @((New-OptInEntry)) -Path (Join-Path $harnessRoot "appdata\ai-harness\remote-optin.json") }; Detail = "optin_location_invalid"; Warning = "" },
        @{ Name = "ApplicationData inside the target root"; AppData = (Join-Path $script:p7Target "appdata"); Setup = { Write-OptIn -Entries @((New-OptInEntry)) -Path (Join-Path $script:p7Target "appdata\ai-harness\remote-optin.json") }; Detail = "optin_location_invalid"; Warning = "" },
        @{ Name = "ApplicationData under a .git ancestor"; AppData = (Join-Path $tempRoot "repo\appdata"); Setup = { [void][System.IO.Directory]::CreateDirectory((Join-Path $tempRoot "repo\.git")); Write-OptIn -Entries @((New-OptInEntry)) -Path (Join-Path $tempRoot "repo\appdata\ai-harness\remote-optin.json") }; Detail = "optin_location_invalid"; Warning = "" },
        @{ Name = "a legacy call with no target"; NoTarget = $true; Setup = { Write-OptIn -Entries @((New-OptInEntry)) }; Detail = "no_target"; Warning = "" },
        @{ Name = "C:\t does not admit C:\t2"; Target = $script:p7TargetTwo; Setup = { Write-OptIn -Entries @((New-OptInEntry -Root $script:p7Target)) }; Detail = "optin_no_entry_for_target"; Warning = "" }
    )
    foreach ($row in $optInRows) {
        Test-Provider "AC-708 a remote step is refused with egress_not_allowed and no request: $($row.Name)" {
            Clear-OptInFiles
            try {
                & $row.Setup
                $callArguments = @{ Profile = "cloud"; Answers = @(@{ Status = 200; Json = $anthropicOk }) }
                if ($row.ContainsKey("AppData")) { $callArguments.AppData = $row.AppData }
                if ($row.ContainsKey("Target")) { $callArguments.Target = $row.Target }
                if ($row.ContainsKey("NoTarget")) { $callArguments.NoTarget = $true }
                if ($row.ContainsKey("Parts")) { $callArguments.Parts = (Get-PartList -Names $row.Parts) }
                $result = Invoke-ProviderCall @callArguments
                Assert-Equal "category" "egress_not_allowed" $result.error.category
                Assert-Equal "detail" $row.Detail $result.error.detail
                Assert-Equal "requests" 0 $script:ProviderFake.Requests.Count
                Assert-Equal "model called" "False" ([string]$result.meta.modelCalled)
                $copyWarnings = @($result.meta.warnings | Where-Object { $_.StartsWith("optin_copy_ignored:", [System.StringComparison]::Ordinal) })
                if ($row.Warning -ne "") { Assert-Equal "copy warning" ("optin_copy_ignored:" + $row.Warning) ($copyWarnings -join ",") }
                else { Assert-Equal "no copy warning" "" ($copyWarnings -join ",") }
            }
            finally {
                Clear-OptInFiles
                if (Test-Path -LiteralPath (Join-Path $tempRoot "repo")) { Remove-Item -LiteralPath (Join-Path $tempRoot "repo") -Recurse -Force }
                Write-OptIn -Entries @((New-OptInEntry))
            }
        }
    }

    Test-Provider "AC-708 a valid entry admits the step (one request); the same root with a trailing separator and in another letter case matches; a run without context files may proceed without repository-context" {
        $rows = @(
            @{ Root = $script:p7Target; Parts = $allParts; PromptParts = @("template", "task", "repository-context") },
            @{ Root = ($script:p7Target.ToUpperInvariant() + "\"); Parts = $allParts; PromptParts = @("template", "task") },
            @{ Root = ($script:p7Target.ToLowerInvariant() + "\\"); Parts = @("template", "task"); PromptParts = @("template", "task") }
        )
        foreach ($row in $rows) {
            Write-OptIn -Entries @((New-OptInEntry -Root $row.Root -Parts $row.Parts))
            $result = Invoke-ProviderCall -Profile "cloud" -Answers @(@{ Status = 200; Json = $anthropicOk }) -Parts (Get-PartList -Names $row.PromptParts)
            Assert-Equal "$($row.Root) status" "ok" $result.status
            Assert-Equal "$($row.Root) requests" 1 $script:ProviderFake.Requests.Count
            Assert-Equal "$($row.Root) opt-in hash" ((Get-FileHash -LiteralPath $script:optInPath -Algorithm SHA256).Hash.ToLowerInvariant()) $result.meta.optInSha256
        }
        Write-OptIn -Entries @((New-OptInEntry))
    }

    Test-Provider "AC-708 a local step needs no opt-in" {
        Clear-OptInFiles
        try {
            $result = Invoke-ProviderCall -Profile "local-oa" -Answers @(@{ Status = 200; Json = $openAiOk })
            Assert-Equal "status" "ok" $result.status
            Assert-Equal "requests" 1 $script:ProviderFake.Requests.Count
        }
        finally { Write-OptIn -Entries @((New-OptInEntry)) }
    }

    Test-Provider "AC-708 root comparison rows (literal): equal after GetFullPath, trailing separators and letter case; never a prefix" {
        Assert-True "same" (Test-ProviderRootMatch -Left "C:\t" -Right "C:\t")
        Assert-True "trailing separator" (Test-ProviderRootMatch -Left "C:\t\" -Right "C:\t")
        Assert-True "letter case" (Test-ProviderRootMatch -Left "c:\T" -Right "C:\t")
        Assert-True "forward slashes" (Test-ProviderRootMatch -Left "C:/t/" -Right "C:\t")
        Assert-True "drive root kept" (Test-ProviderRootMatch -Left "C:\" -Right "C:\\")
        Assert-True "C:\t does not admit C:\t2" (-not (Test-ProviderRootMatch -Left "C:\t" -Right "C:\t2"))
        Assert-True "C:\t2 does not admit C:\t" (-not (Test-ProviderRootMatch -Left "C:\t2" -Right "C:\t"))
        Assert-True "a parent never matches a child" (-not (Test-ProviderRootMatch -Left "C:\t" -Right "C:\t\sub"))
        Assert-True "blank never matches" (-not (Test-ProviderRootMatch -Left "" -Right "C:\t"))
    }

    # -----------------------------------------------------------------------
    # AC-709 (package C): the spend stop and the ledger, in process. Literal prices: the
    # remote profile's model gpt-test costs 0 USD input and 10 USD output per million
    # tokens and reserves 10000 output tokens, so one attempt is estimated at exactly
    # 0.10 USD. The ledger is the temp harness's logs\remote-spend\<UTC day>.jsonl.
    # -----------------------------------------------------------------------

    $script:spendModels = '{ "match": "gpt-test", "input": 0, "output": 10 }, { "match": "claude-sonnet-5-5", "input": 2, "output": 10, "cache_read": 0.1, "cache_write_5m": 2.5 }'

    function Set-PriceTable {
        param([string]$Models = $script:spendModels, [string]$Retrieved = $script:priceTableToday)
        [System.IO.File]::WriteAllText($script:priceTablePath, ('{ "prices": { "retrieved": "' + $Retrieved + '", "currency": "USD", "models": [ ' + $Models + ' ] } }'), $utf8NoBom)
    }

    function Get-SpendRegistry {
        param([double]$PerRunUsd = 1.0, [double]$PerDayUsd = 5.0, [int]$PerRunCalls = 4, [int]$PerDayCalls = 20, [string]$Model = "gpt-test")
        return (Get-ProviderRegistry -Edit {
                param($c)
                $c.profiles.remote.reservedOutputTokens = 10000
                $c.profiles.remote.model = $Model
                $c.spend = [pscustomobject]@{ perRunUsd = $PerRunUsd; perDayUsd = $PerDayUsd; perRunRemoteCalls = $PerRunCalls; perDayRemoteCalls = $PerDayCalls }
            }.GetNewClosure())
    }

    function Get-LedgerDayPath {
        param([int]$DaysAgo = 0)
        return (Join-Path $script:ledgerFolder ([datetime]::UtcNow.AddDays(-$DaysAgo).ToString("yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture) + ".jsonl"))
    }

    function Write-LedgerLines {
        param([string[]]$Lines, [int]$DaysAgo = 0)
        [void][System.IO.Directory]::CreateDirectory($script:ledgerFolder)
        [System.IO.File]::WriteAllText((Get-LedgerDayPath -DaysAgo $DaysAgo), (($Lines -join "`n") + "`n"), $utf8NoBom)
    }

    function Get-LedgerRecords {
        $path = Get-LedgerDayPath
        if (-not (Test-Path -LiteralPath $path)) { return @() }
        return @([System.IO.File]::ReadAllLines($path) | Where-Object { $_.Trim() -ne "" } | ForEach-Object { $_ | ConvertFrom-Json })
    }

    function New-SettleLine {
        param([string]$RunId, [int]$Step = 1, [int]$HttpAttempt = 1, [double]$Usd)
        return ('{"kind":"settle","runId":"' + $RunId + '","stage":"develop-generate","attempt":1,"step":' + $Step + ',"httpAttempt":' + $HttpAttempt + ',"countedUsd":' + $Usd.ToString([System.Globalization.CultureInfo]::InvariantCulture) + ',"reportedUsd":null,"costSource":"price-table","atUtc":"2026-12-06T00:00:00.000Z"}')
    }

    function New-ReserveLine {
        param([string]$RunId, [int]$Step = 1, [int]$HttpAttempt = 1, [double]$Usd)
        return ('{"schemaVersion":1,"kind":"reserve","runId":"' + $RunId + '","stage":"develop-generate","attempt":1,"step":' + $Step + ',"httpAttempt":' + $HttpAttempt + ',"provider":"remote-oa","model":"gpt-test","estimateUsd":' + $Usd.ToString([System.Globalization.CultureInfo]::InvariantCulture) + ',"atUtc":"2026-12-06T00:00:00.000Z"}')
    }

    Set-PriceTable

    Test-Provider "AC-709 an attempt exactly at perRunUsd is made: one request, one reserve and one settle; countedUsd is the price-table cost" {
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -PerRunUsd 0.10) -Answers @(@{ Status = 200; Json = $openAiOk })
        Assert-Equal "status ($($result.error.detail))" "ok" $result.status
        Assert-Equal "requests" 1 $script:ProviderFake.Requests.Count
        $records = @(Get-LedgerRecords)
        Assert-Equal "ledger kinds" "reserve,settle" (($records | ForEach-Object { $_.kind }) -join ",")
        Assert-Equal "reserve" "1|1|remote-oa|gpt-test|0.1" ("$($records[0].schemaVersion)|$($records[0].httpAttempt)|$($records[0].provider)|$($records[0].model)|$($records[0].estimateUsd)")
        Assert-Equal "reserve keys" "schemaVersion,kind,runId,stage,attempt,step,httpAttempt,provider,model,estimateUsd,atUtc" (@($records[0].PSObject.Properties | ForEach-Object { $_.Name }) -join ",")
        Assert-Equal "settle keys" "kind,runId,stage,attempt,step,httpAttempt,countedUsd,reportedUsd,costSource,atUtc" (@($records[1].PSObject.Properties | ForEach-Object { $_.Name }) -join ",")
        # 3 completion tokens x 10 USD per million.
        Assert-Equal "settle" "0.00003|price-table|" ("$($records[1].countedUsd)|$($records[1].costSource)|$($records[1].reportedUsd)")
        Assert-Equal "meta spend" "3E-05|3E-05|price-table|1|" ("$($result.meta.spend.countedUsd)|$($result.meta.spend.costUsd)|$($result.meta.spend.costSource)|$($result.meta.spend.attempts)|$($result.meta.spend.stop)")
    }

    Test-Provider "AC-709 an attempt whose estimate passes perRunUsd by 0.01 USD is not made: spend_limit_exceeded naming run, no request, nothing in the ledger" {
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -PerRunUsd 0.09) -Answers @(@{ Status = 200; Json = $openAiOk })
        Assert-Equal "category" "spend_limit_exceeded" $result.error.category
        Assert-Equal "detail" "run spend limit 0.09 USD; counted 0.00 USD; next attempt needs about 0.10 USD" $result.error.detail
        Assert-Equal "requests" 0 $script:ProviderFake.Requests.Count
        Assert-Equal "ledger records" 0 @(Get-LedgerRecords).Count
        Assert-Equal "model called" "False|0" ("$($result.meta.modelCalled)|$($result.meta.attempts)")
        Assert-Equal "stop" "run|" ("$($result.meta.spend.stop.kind)|$($result.meta.spend.stop.detail)")
    }

    Test-Provider "AC-709 the run total includes the run's earlier steps (the step context): 0.95 counted + 0.10 > 1.00 is refused; 4 earlier remote steps reach perRunRemoteCalls 4" {
        try {
            $script:ProviderStepSpend = [pscustomobject]@{ Context = [pscustomobject]@{ runId = "ctx-run"; stage = "develop-generate"; attempt = 1; step = 2 }; PriorUsd = [decimal]0.95; PriorSteps = 1 }
            $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -PerRunUsd 1.0) -Answers @(@{ Status = 200; Json = $openAiOk })
            Assert-Equal "detail" "run spend limit 1.00 USD; counted 0.95 USD; next attempt needs about 0.10 USD" $result.error.detail
            $script:ProviderStepSpend = [pscustomobject]@{ Context = [pscustomobject]@{ runId = "ctx-run"; stage = "develop-generate"; attempt = 1; step = 2 }; PriorUsd = [decimal]0; PriorSteps = 4 }
            $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -PerRunCalls 4) -Answers @(@{ Status = 200; Json = $openAiOk })
            Assert-Equal "call limit" "spend_limit_exceeded|run remote call limit 4 steps; counted 4 steps" ("$($result.error.category)|$($result.error.detail)")
            Assert-Equal "requests" 0 $script:ProviderFake.Requests.Count
            $script:ProviderStepSpend = [pscustomobject]@{ Context = [pscustomobject]@{ runId = "ctx-run"; stage = "develop-generate"; attempt = 1; step = 2 }; PriorUsd = [decimal]0; PriorSteps = 3 }
            $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -PerRunCalls 4) -Answers @(@{ Status = 200; Json = $openAiOk })
            Assert-Equal "3 earlier steps: made" "ok" $result.status
            $reserve = @(Get-LedgerRecords)[0]
            Assert-Equal "reserve key from the context" "ctx-run|develop-generate|1|2" ("$($reserve.runId)|$($reserve.stage)|$($reserve.attempt)|$($reserve.step)")
        }
        finally { $script:ProviderStepSpend = $null }
    }

    Test-Provider "AC-709 the day: only today's ledger file counts (yesterday's is not read); a settle of 4.95 refuses, 4.90 plus 0.10 is exactly perDayUsd 5.00 and is made" {
        Write-LedgerLines -DaysAgo 1 -Lines @((New-SettleLine -RunId "yesterday" -Usd 100))
        Write-LedgerLines -Lines @((New-ReserveLine -RunId "today" -Usd 0.5), (New-SettleLine -RunId "today" -Usd 4.95))
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $openAiOk }) -KeepLedger
        Assert-Equal "day stop" "spend_limit_exceeded|day spend limit 5.00 USD; counted 4.95 USD; next attempt needs about 0.10 USD" ("$($result.error.category)|$($result.error.detail)")
        Assert-Equal "requests" 0 $script:ProviderFake.Requests.Count
        Write-LedgerLines -Lines @((New-ReserveLine -RunId "today" -Usd 0.5), (New-SettleLine -RunId "today" -Usd 4.9))
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $openAiOk }) -KeepLedger
        Assert-Equal "at the day limit, yesterday's 100 USD not counted ($($result.error.detail))" "ok" $result.status
        Assert-Equal "today's file got the reserve and the settle" 4 @(Get-LedgerRecords).Count
        if (Test-Path -LiteralPath $script:ledgerFolder) { Remove-Item -LiteralPath $script:ledgerFolder -Recurse -Force }
    }

    Test-Provider "AC-709 a reserve without a settle counts at its estimate; with its settle the settle counts" {
        Write-LedgerLines -Lines @((New-ReserveLine -RunId "crashed" -Usd 4.95))
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $openAiOk }) -KeepLedger
        Assert-Equal "unsettled reserve" "day spend limit 5.00 USD; counted 4.95 USD; next attempt needs about 0.10 USD" $result.error.detail
        Write-LedgerLines -Lines @((New-ReserveLine -RunId "settled" -Usd 4.95), (New-SettleLine -RunId "settled" -Usd 0.01))
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $openAiOk }) -KeepLedger
        Assert-Equal "settled reserve ($($result.error.detail))" "ok" $result.status
        if (Test-Path -LiteralPath $script:ledgerFolder) { Remove-Item -LiteralPath $script:ledgerFolder -Recurse -Force }
    }

    Test-Provider "AC-709 the call limits count steps: two steps in today's ledger reach perDayRemoteCalls 2; two HTTP attempts of one step do not; a retried 429 is one step and two amounts" {
        Write-LedgerLines -Lines @((New-ReserveLine -RunId "a" -Usd 0.01), (New-ReserveLine -RunId "b" -Usd 0.01))
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -PerDayCalls 2) -Answers @(@{ Status = 200; Json = $openAiOk }) -KeepLedger
        Assert-Equal "two steps" "spend_limit_exceeded|day remote call limit 2 steps; counted 2 steps" ("$($result.error.category)|$($result.error.detail)")
        Write-LedgerLines -Lines @((New-ReserveLine -RunId "a" -HttpAttempt 1 -Usd 0.01), (New-ReserveLine -RunId "a" -HttpAttempt 2 -Usd 0.01))
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -PerDayCalls 2) -Answers @(@{ Status = 200; Json = $openAiOk }) -KeepLedger
        Assert-Equal "one step with two attempts ($($result.error.detail))" "ok" $result.status

        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 429; Json = '{}'; Headers = @{ "retry-after" = "0" } }, @{ Status = 200; Json = $openAiOk })
        Assert-Equal "429 then ok ($($result.error.detail))" "ok|2" ("$($result.status)|$($script:ProviderFake.Requests.Count)")
        $records = @(Get-LedgerRecords)
        Assert-Equal "ledger" "reserve:1,settle:1:estimate:0.1,reserve:2,settle:2:price-table:0.00003" (($records | ForEach-Object { if ($_.kind -ceq "reserve") { "reserve:$($_.httpAttempt)" } else { "settle:$($_.httpAttempt):$($_.costSource):$($_.countedUsd)" } }) -join ",")
        Assert-Equal "one step" 1 @($records | ForEach-Object { "$($_.runId)|$($_.stage)|$($_.attempt)|$($_.step)" } | Select-Object -Unique).Count
        Assert-Equal "counted twice in USD" "0.10003|2" ("$($result.meta.spend.countedUsd)|$($result.meta.spend.attempts)")
    }

    Test-Provider "AC-709 a remote model without a price is not called: spend_limit_exceeded, price_missing, no request, no ledger" {
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -Model "gpt-unpriced") -Answers @(@{ Status = 200; Json = $openAiOk })
        Assert-Equal "category" "spend_limit_exceeded" $result.error.category
        Assert-Equal "detail" "price_missing: the model gpt-unpriced has no price in .ai\usage-report.json" $result.error.detail
        Assert-Equal "stop detail" "price_missing" $result.meta.spend.stop.detail
        Assert-Equal "requests" 0 $script:ProviderFake.Requests.Count
        Assert-True "no ledger" (-not (Test-Path -LiteralPath $script:ledgerFolder))
    }

    Test-Provider "AC-709 local steps never stop on spend: limits 0 and no price, the local step is made, cost 0, no ledger" {
        $registry = Get-SpendRegistry -PerRunUsd 0 -PerDayUsd 0 -PerRunCalls 0 -PerDayCalls 0
        $result = Invoke-ProviderCall -Profile "local-oa" -Registry $registry -Answers @(@{ Status = 200; Json = $openAiOk })
        Assert-Equal "status ($($result.error.detail))" "ok" $result.status
        Assert-Equal "spend" "0|0|none|0" ("$($result.meta.spend.countedUsd)|$($result.meta.spend.costUsd)|$($result.meta.spend.costSource)|$($result.meta.spend.attempts)")
        Assert-True "no ledger" (-not (Test-Path -LiteralPath $script:ledgerFolder))
    }

    Test-Provider "AC-709 fail-closed: a ledger folder that cannot be written makes no request (ledger_unwritable)" {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($script:ledgerFolder))
        [System.IO.File]::WriteAllText($script:ledgerFolder, "not a folder", $utf8NoBom)
        try {
            $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $openAiOk }) -KeepLedger
            Assert-Equal "category" "spend_limit_exceeded" $result.error.category
            Assert-True "detail ($($result.error.detail))" ([string]$result.error.detail).StartsWith("ledger_unwritable:", [System.StringComparison]::Ordinal)
            Assert-Equal "requests" 0 $script:ProviderFake.Requests.Count
        }
        finally { Remove-Item -LiteralPath $script:ledgerFolder -Force }
    }

    Test-Provider "AC-709 fail-closed: a settle that cannot be written stops the step (spend_limit_exceeded, ledger_unwritable) and the step loop makes no next step; the reservation stays counted" {
        $breaking = {
            param([hashtable]$Request)
            $record = & $script:ProviderFakeTransport -Request $Request
            Remove-Item -LiteralPath $script:ledgerFolder -Recurse -Force
            [System.IO.File]::WriteAllText($script:ledgerFolder, "not a folder", $utf8NoBom)
            return $record
        }
        try {
            $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $openAiOk }) -Transport $breaking
            Assert-Equal "requests" 1 $script:ProviderFake.Requests.Count
            Assert-Equal "category" "spend_limit_exceeded" $result.error.category
            Assert-True "detail ($($result.error.detail))" ([string]$result.error.detail).StartsWith("ledger_unwritable:", [System.StringComparison]::Ordinal)
            Assert-Equal "no text kept" "" $result.text
            Assert-Equal "counted at the estimate" "0.1|ledger_unwritable" ("$($result.meta.spend.countedUsd)|$($result.meta.spend.stop.detail)")
            $decision = Get-HarnessStepDecision -StepResult ([pscustomobject]@{ status = "error"; engineCategory = $result.error.category }) -ExitCode 1 -OutputOk $false -Check $null
            Assert-Equal "the step loop stops" "skipped|False" ("$($decision.outcome)|$($decision.next)")
        }
        finally { if (Test-Path -LiteralPath $script:ledgerFolder) { Remove-Item -LiteralPath $script:ledgerFolder -Force } }
    }

    Test-Provider "AC-709 with telemetry unwritable and the ledger fine, the limits still hold" {
        $badTelemetry = Join-Path $tempRoot "p7-telemetry-broken"
        [void][System.IO.Directory]::CreateDirectory($badTelemetry)
        [System.IO.File]::WriteAllText((Join-Path $badTelemetry "logs"), "not a folder", $utf8NoBom)
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -PerRunUsd 0.09) -Answers @(@{ Status = 200; Json = $openAiOk }) -TelemetryAt $badTelemetry
        Assert-Equal "refused" "spend_limit_exceeded|0" ("$($result.error.category)|$($script:ProviderFake.Requests.Count)")
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -PerRunUsd 0.10) -Answers @(@{ Status = 200; Json = $openAiOk }) -TelemetryAt $badTelemetry
        Assert-Equal "made ($($result.error.detail))" "ok|1" ("$($result.status)|$($script:ProviderFake.Requests.Count)")
        Assert-Equal "ledger" "reserve,settle" ((@(Get-LedgerRecords) | ForEach-Object { $_.kind }) -join ",")
    }

    Test-Provider "AC-709 warnings: price_table_stale with retrieved 31 days before the run date and not with 30; price_tier_not_modeled when modeledUpToTokens is below the estimated input tokens (6)" {
        try {
            $day = [datetime]::UtcNow.Date
            Set-PriceTable -Retrieved ($day.AddDays(-31).ToString("yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture))
            $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $openAiOk })
            Assert-True "31 days: stale ($(@($result.meta.warnings) -join ','))" (@($result.meta.warnings) -ccontains "price_table_stale")
            Set-PriceTable -Retrieved ($day.AddDays(-30).ToString("yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture))
            $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $openAiOk })
            Assert-True "30 days: not stale" (-not (@($result.meta.warnings) -ccontains "price_table_stale"))
            Set-PriceTable -Models '{ "match": "gpt-test", "input": 0, "output": 10, "modeledUpToTokens": 5 }'
            $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $openAiOk })
            Assert-True "modeledUpToTokens 5 < 6" (@($result.meta.warnings) -ccontains "price_tier_not_modeled")
            Set-PriceTable -Models '{ "match": "gpt-test", "input": 0, "output": 10, "modeledUpToTokens": 6 }'
            $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $openAiOk })
            Assert-True "modeledUpToTokens 6 = 6" (-not (@($result.meta.warnings) -ccontains "price_tier_not_modeled"))
        }
        finally { Set-PriceTable }
    }

    Test-Provider "AC-709 spend_overrun: a response that costs more than its estimate passes the limit after the settle" {
        $costly = '{"id":"c2","choices":[{"index":0,"message":{"role":"assistant","content":"LONG"},"finish_reason":"stop"}],"usage":{"prompt_tokens":11,"completion_tokens":20000}}'
        $result = Invoke-ProviderCall -Profile "remote" -Registry (Get-SpendRegistry -PerRunUsd 0.10) -Answers @(@{ Status = 200; Json = $costly })
        Assert-Equal "status" "ok" $result.status
        Assert-Equal "counted" "0.2" "$($result.meta.spend.countedUsd)"
        Assert-True "spend_overrun" (@($result.meta.warnings) -ccontains "spend_overrun")
    }

    # -----------------------------------------------------------------------
    # AC-710 (package C): the telemetry record of each HTTP type: schema_version 3, the
    # appended fields with literal values, the existing fields in their order; the CSV
    # row in model-calls.v3.csv only.
    # -----------------------------------------------------------------------

    Test-Provider "AC-710 telemetry per type: local openai-compatible, remote openai-compatible and anthropic records carry the FR-712 fields with literal values" {
        if (Test-Path -LiteralPath (Join-Path $script:p7Logs "logs")) { Remove-Item -LiteralPath (Join-Path $script:p7Logs "logs") -Recurse -Force }
        $rows = @(
            @{ Profile = "local-oa"; Answer = $openAiOk; Expected = "lmstudio|openai-compatible|local|11|3|||2|0|none||False" },
            @{ Profile = "remote"; Answer = $openAiOk; Expected = "remote-oa|openai-compatible|remote|11|3|||2|3E-05|price-table||True" },
            # 12 x 2 + 4 x 10 + 5 x 0.1 + 6 x 2.5 = 79.5 USD per million tokens.
            @{ Profile = "cloud"; Answer = $anthropicOk; Expected = "claude-api|anthropic|remote|12|4|5|6||7.95E-05|price-table||True" }
        )
        foreach ($row in $rows) {
            $result = Invoke-ProviderCall -Profile $row.Profile -Registry (Get-SpendRegistry) -Answers @(@{ Status = 200; Json = $row.Answer }) -Telemetry
            Assert-Equal "$($row.Profile) status ($($result.error.detail))" "ok" $result.status
            $record = @([System.IO.File]::ReadAllLines((Join-Path $script:p7Logs "logs\model-calls.jsonl")) | Where-Object { $_.Trim() -ne "" } | ForEach-Object { $_ | ConvertFrom-Json })[-1]
            Assert-Equal "$($row.Profile) schema_version" "3" "$($record.schema_version)"
            Assert-Equal "$($row.Profile) appended fields" $row.Expected ("$($record.provider)|$($record.provider_type)|$($record.location)|$($record.input_tokens)|$($record.output_tokens)|$($record.cache_read_tokens)|$($record.cache_write_tokens)|$($record.reasoning_tokens)|$($record.cost_usd)|$($record.cost_source)|$($record.escalation_step)|$($record.egress)")
            $names = @($record.PSObject.Properties | ForEach-Object { $_.Name })
            Assert-Equal "$($row.Profile) the last 13 keys" "warnings,provider,provider_type,location,input_tokens,output_tokens,cache_read_tokens,cache_write_tokens,reasoning_tokens,cost_usd,cost_source,escalation_step,egress" (($names | Select-Object -Last 13) -join ",")
            Assert-Equal "$($row.Profile) the first keys" "timestamp_utc,run_id,agent,model,status" (($names | Select-Object -First 5) -join ",")
        }
        Assert-True "v3 CSV" (Test-Path -LiteralPath (Join-Path $script:p7Logs "logs\model-calls.v3.csv"))
        Assert-Equal "v3 CSV rows" 3 (@([System.IO.File]::ReadAllLines((Join-Path $script:p7Logs "logs\model-calls.v3.csv"))).Count - 1)
        # D-725: small costs in fixed decimal notation, invariant culture, never exponent notation.
        $csvText = [System.IO.File]::ReadAllText((Join-Path $script:p7Logs "logs\model-calls.v3.csv"))
        Assert-Equal "v3 CSV cost_usd" "0|0.00003|0.0000795" ((@($csvText | ConvertFrom-Csv) | ForEach-Object { $_.cost_usd }) -join "|")
        Assert-True "no exponent in the v3 CSV" (-not ($csvText -cmatch '\dE-\d'))
        Assert-True "no v2 CSV" (-not (Test-Path -LiteralPath (Join-Path $script:p7Logs "logs\model-calls.v2.csv")))
        Assert-True "no v1 CSV" (-not (Test-Path -LiteralPath (Join-Path $script:p7Logs "logs\model-calls.csv")))
    }

    Set-PriceTable -Models '{ "match": "claude-sonnet-5-5", "input": 2, "output": 10, "cache_read": 0.1, "cache_write_5m": 2.5 }, { "match": "gpt-test", "input": 1, "output": 4 }'
    if (Test-Path -LiteralPath $script:ledgerFolder) { Remove-Item -LiteralPath $script:ledgerFolder -Recurse -Force }

    # -----------------------------------------------------------------------
    # NFR-703 / FR-702 static: providers.ps1 runs nothing a provider returns
    # -----------------------------------------------------------------------

    Test-Provider "NFR-703 static: providers.ps1 holds no evaluation, no process start, no HTTP cmdlet and no tool member in a body" {
        $path = Join-Path $scriptsDirectory "lib\providers.ps1"
        $text = [System.IO.File]::ReadAllText($path)
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        Assert-Equal "parse errors" 0 $errors.Count
        foreach ($literal in @("Invoke-Expression", "[scriptblock]::Create", "Add-Type", "Start-Job", "ExpandString", "Start-Process", "Invoke-RestMethod", "Invoke-WebRequest", "HttpWebRequest", "HttpClient", "WebClient", "TcpClient")) {
            Assert-True "no $literal" ($text.IndexOf($literal, [System.StringComparison]::OrdinalIgnoreCase) -lt 0)
        }
        $commands = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { [string]$_.GetCommandName() })
        foreach ($name in @("iex", "irm", "iwr", "Start-Process", "Invoke-Expression")) { Assert-Equal "calls to $name" 0 @($commands | Where-Object { $_ -ieq $name }).Count }
        $strings = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value })
        foreach ($name in @("tools", "functions", "tool_choice", "mcp_servers", "parallel_tool_calls", "response_format", "metadata", "container")) {
            Assert-Equal "string constant $name" 0 @($strings | Where-Object { $_ -ceq $name }).Count
        }
        Assert-Equal "regex replacement" 0 ([regex]::Matches($text, '\[regex\]::Replace|-replace\b')).Count
    }

    Test-Provider "NFR-705 the tripwire stayed untouched and the fake host saw no extra call" {
        Assert-Equal "tripwire" 0 $script:ProviderFakeTripwire
        Assert-Equal "violations (calls after the answers ran out, the whole suite)" 0 $script:ProviderFakeViolationsTotal
    }

    foreach ($variable in @($savedKeys.Keys)) { [Environment]::SetEnvironmentVariable($variable, $savedKeys[$variable]) }
}
finally {
    Restore-EngineSuite
    $env:Path = $originalPath
}

Write-EngineSuiteSummary
if ($script:failed -eq 0 -and $script:passed -gt 0) { exit 0 }
exit 1
