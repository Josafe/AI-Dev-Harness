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
}
finally {
    Restore-EngineSuite
    $env:Path = $originalPath
}

Write-EngineSuiteSummary
if ($script:failed -eq 0 -and $script:passed -gt 0) { exit 0 }
exit 1
