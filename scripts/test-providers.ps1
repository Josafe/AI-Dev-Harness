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
    "fast": { "model": "qwen3.5:9b", "contextWindow": 16384, "timeoutSec": 900, "reservedOutputTokens": 4096, "think": "default" },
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
        @{ Label = "shipped"; Config = (Get-ShippedConfigForFakeHost); Model = "qwen3.6:35b" },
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
        @{ Name = "a chain with 5 entries"; Code = "agent_chain"; Edit = { param($c) Set-Member $c.profiles "fast2" ([pscustomobject]@{ model = "qwen3.5:9b"; contextWindow = 16384; timeoutSec = 900; reservedOutputTokens = 4096 }); $c.agents.developer.chain = @("fast", "local-oa", "cloud", "plan", "fast2") } },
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
}
finally {
    Restore-EngineSuite
    $env:Path = $originalPath
}

Write-EngineSuiteSummary
if ($script:failed -eq 0 -and $script:passed -gt 0) { exit 0 }
exit 1
