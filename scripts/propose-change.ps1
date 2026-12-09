<#
.SYNOPSIS
    Developer stage script of `harness develop` (Phase 5, package B; FR-506, D-508, D-509, D-514).

.DESCRIPTION
    Sends an approved specification, a task and an optional repository context to the
    developer agent and writes the raw Markdown answer to -OutputFile. It is built like
    run-agent.ps1: agent developer, the registry resolution of XR-02, the engine
    Invoke-AgentModel with telemetry. Differences:
      - the prompt comes from New-DeveloperProposalPrompt (approved specification as a data part);
      - the budget is ENFORCED for this call only (D-509): the engine gets a copy of the
        registry whose defaults.budgetMode is "enforce", so an estimate above C - R - S is
        refused before any request with context_budget_exceeded (one telemetry record,
        model_called false). The registry file and the shared registry object are unchanged;
      - the answer is never echoed to the console (it is untrusted model text, NFR-503):
        only its size and the output path are printed.
    Exit 0: the answer was written (UTF-8, no BOM). Exit 1: anything else, nothing written.
    The script applies nothing and writes nothing but -OutputFile and logs\.
#>
param(
    [Parameter(Mandatory = $true)][string]$SpecFile,
    [Parameter(Mandatory = $true)][string]$OutputFile,
    [string]$Task,
    [string]$TaskFile,
    [string]$ContextFile,
    [string]$Model,
    [string]$Profile,
    [string]$ResultFile
)

$ErrorActionPreference = "Stop"

# Any error ends with a clean message and the explicit exit code 1.
trap {
    Write-Host ""
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    if ($null -ne $agentStep -and -not $agentStep.Written) { try { Complete-AgentStep -Step $agentStep -Status 'error' -Execution $execution } catch { } }
    exit 1
}

. (Join-Path $PSScriptRoot "lib\config.ps1")
. (Join-Path $PSScriptRoot "lib\telemetry.ps1")
. (Join-Path $PSScriptRoot "lib\agent-exec.ps1")
. (Join-Path $PSScriptRoot "lib\providers.ps1")

$agentName = "developer"

# ---------- 1. Input validation (no config, no Ollama) ----------

$hasTask = -not [string]::IsNullOrWhiteSpace($Task)
$hasTaskFile = -not [string]::IsNullOrWhiteSpace($TaskFile)
if ($hasTask -and $hasTaskFile) {
    throw "Give -Task or -TaskFile, not both."
}
if (-not $hasTask -and -not $hasTaskFile) {
    throw "Task is required. Give -Task <text> or -TaskFile <file>."
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path -LiteralPath $SpecFile -PathType Leaf)) {
    throw "Specification file not found: $SpecFile"
}
$specContent = [System.IO.File]::ReadAllText($SpecFile, $utf8NoBom)
if ([string]::IsNullOrWhiteSpace($specContent)) {
    throw "Specification file is empty: $SpecFile"
}

if ($hasTaskFile) {
    if (-not (Test-Path -LiteralPath $TaskFile -PathType Leaf)) {
        throw "Task file not found: $TaskFile"
    }
    $Task = [System.IO.File]::ReadAllText($TaskFile, $utf8NoBom)
    if ([string]::IsNullOrWhiteSpace($Task)) {
        throw "Task file is empty: $TaskFile"
    }
}

# ---------- 2. Harness files ----------

$root             = Split-Path -Parent $PSScriptRoot
$agentFile        = Join-Path $root ".ai\agents\$agentName.md"
$rulesFile        = Join-Path $root ".ai\rules\agent-contract.md"
$instructionsFile = Join-Path $root "AGENTS.md"
$configFile       = Join-Path $root ".ai\config.json"

foreach ($required in @(
        @{ Path = $agentFile;        Label = "Agent" },
        @{ Path = $rulesFile;        Label = "Agent contract" },
        @{ Path = $instructionsFile; Label = "AGENTS.md" }
    )) {
    if (-not (Test-Path -LiteralPath $required.Path -PathType Leaf)) {
        throw "$($required.Label) not found: $($required.Path)"
    }
}

# ---------- 3. Configuration and model ----------

$config = Get-HarnessRegistry -ConfigPath $configFile

$executionArguments = @{ Agent = $agentName; Registry = $config }
if ($PSBoundParameters.ContainsKey('Model'))   { $executionArguments.Model = $Model }
if ($PSBoundParameters.ContainsKey('Profile')) { $executionArguments.Profile = $Profile }
$execution = Resolve-HarnessExecution @executionArguments

$Model = "$($execution.model)".Trim()
if ([string]::IsNullOrWhiteSpace($Model)) {
    throw "Model name cannot be empty."
}

# The engine and the availability check read the model from the execution record.
$execution.model = $Model

# Phase 7 package B (FR-708, FR-713 item 4): the step of a chain stage. Without
# -ResultFile there is no step context and no target root, so the script behaves as
# before and a profile on a remote provider is refused (egress_not_allowed).
$agentStep = Initialize-AgentStep -ResultFile $ResultFile -Registry $config -Execution $execution -HarnessRoot $root

# D-509: the budget is enforced for this stage only. The engine receives a copy of the
# registry (a shallow copy of the registry and of its defaults) with budgetMode "enforce";
# $config itself, and the file it came from, keep the configured mode.
$enforcedDefaults = $config.defaults.PSObject.Copy()
$enforcedDefaults.budgetMode = "enforce"
$enforcedRegistry = $config.PSObject.Copy()
$enforcedRegistry.defaults = $enforcedDefaults

$ollamaUrl = ([string]$config.ollama.url).TrimEnd('/')
$telemetryRoot = $root

Write-Host ""
Write-Host "=== Developer Proposal ===" -ForegroundColor Cyan
Write-Host "Agent : $agentName"
Write-Host "Model : $Model"
if ($null -eq $agentStep.Provider -or [string]$agentStep.Provider.type -ceq 'ollama') { Write-Host "Server: $ollamaUrl" }  # O-A1: no URL line for a remote step (AC-801)
Write-Host "Spec  : $SpecFile"
Write-Host ""

# ---------- 4. Check Ollama and the model ----------
# Test-OllamaModel prints nothing; this script prints the lines. A failed check writes
# the one telemetry record of the call (model_called false).

# Only the implicit ollama provider has this check; another provider's call checks itself.
$availability = [pscustomobject]@{ available = $true }
if ($agentStep.Implicit) {
    $availability = Test-OllamaModel `
        -Execution $execution `
        -Registry $config `
        -TelemetryRoot $telemetryRoot `
        -Agent $agentName
}

if (-not $availability.available) {
    Complete-AgentStep -Step $agentStep -Status 'error' -EngineCategory ([string]$availability.category) -Execution $execution
    if ($availability.category -ceq 'model_not_installed') {
        Write-Host "Model not found: $Model" -ForegroundColor Red
        Write-Host "Available models:" -ForegroundColor Yellow
        foreach ($m in @($availability.models)) { Write-Host "  - $m" }
        Write-Host "Category: $($availability.category)" -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($availability.hint)) { Write-Host "Hint: $($availability.hint)" -ForegroundColor Yellow }
        throw "The requested Ollama model is not installed. Try: ollama pull $Model"
    }

    Write-Host "Category: $($availability.category)" -ForegroundColor Red
    if (-not [string]::IsNullOrWhiteSpace($availability.hint)) { Write-Host "Hint: $($availability.hint)" -ForegroundColor Yellow }
    throw "Ollama is not reachable at $ollamaUrl. Make sure Ollama is running."
}

# ---------- 5. Build the prompt ----------

$agentInstructions   = [System.IO.File]::ReadAllText($agentFile, $utf8NoBom)
$agentContract       = [System.IO.File]::ReadAllText($rulesFile, $utf8NoBom)
$projectInstructions = [System.IO.File]::ReadAllText($instructionsFile, $utf8NoBom)

$promptArguments = @{
    ProjectInstructions = [string]$projectInstructions
    AgentContract       = [string]$agentContract
    AgentInstructions   = [string]$agentInstructions
    Specification       = [string]$specContent
    Task                = [string]$Task
}

if (-not [string]::IsNullOrWhiteSpace($ContextFile)) {
    if (-not (Test-Path -LiteralPath $ContextFile -PathType Leaf)) {
        throw "Context file not found: $ContextFile"
    }
    $repositoryContext = [System.IO.File]::ReadAllText($ContextFile, $utf8NoBom)
    if ([string]::IsNullOrWhiteSpace($repositoryContext)) {
        throw "Context file is empty: $ContextFile"
    }
    $promptArguments.RepositoryContext = [string]$repositoryContext
}

$built = New-DeveloperProposalPrompt @promptArguments

# ---------- 6. The call ----------

$consoleLines = Get-AgentStepConsoleLines -Step $agentStep
Write-Host $consoleLines.Sending -ForegroundColor Yellow
Write-Host ""

# One line before each retry wait, so that a retry never looks like a hang. The hook
# uses only its parameters (see the hook rule in lib\agent-exec.ps1).
$retryNotice = {
    param($NextAttempt, $MaxAttempts, $RetryCategory, $WaitSeconds)
    Write-Host "Retrying (attempt $NextAttempt of $MaxAttempts) after $RetryCategory, waiting $WaitSeconds s." -ForegroundColor Yellow
}

$call = Invoke-AgentModel `
    -Execution $execution `
    -Registry $enforcedRegistry `
    -System $built.system `
    -Prompt $built.prompt `
    -Parts $built.parts `
    -Agent $agentName `
    -TelemetryRoot $telemetryRoot `
    -OnRetry $retryNotice `
    -TargetRoot $agentStep.TargetRoot `
    -HarnessRoot $root

if ($call.status -ne 'ok') {
    Complete-AgentStep -Step $agentStep -Status 'error' -EngineCategory ([string]$call.error.category) -Call $call -Execution $execution -System $built.system -Prompt $built.prompt -Parts $built.parts
}

# budgetMode is enforce here, so budget_exceeded cannot occur on a sent request; the
# check stays so that the console never hides it if the mode ever changes.
if (@($call.meta.warnings) -ccontains 'budget_exceeded') {
    Write-Host "Warning: budget_exceeded (estimated $($call.meta.budget.estTokens) tokens, available $($call.meta.budget.available))." -ForegroundColor Yellow
}

# Prompt truncation (FR-316): the server may cut a prompt that does not fit the window
# with HTTP 200. Both rules are warnings only: the outcome of the call is not changed.
if (@($call.meta.warnings) -ccontains 'prompt_truncation_detected') {
    Write-Host "Warning: prompt_truncation_detected (the prompt of $($call.meta.promptChars) characters was evaluated as only $($call.meta.promptEvalCount) tokens: the server probably cut it, so the answer may ignore part of the input)." -ForegroundColor Yellow
}
if (@($call.meta.warnings) -ccontains 'possible_prompt_truncation') {
    Write-Host "Warning: possible_prompt_truncation (weak signal: the evaluated tokens, $($call.meta.promptEvalCount), reach the context window minus the reserved output tokens; it also fires on healthy prompts)." -ForegroundColor Yellow
}
# An answer cut at the window (output_truncated) prints no line, as in run-agent.ps1: the
# warning stays in the telemetry record, which the CLI reads, and the parser fails the
# answer (FR-501).

# ---------- 7. Result ----------

if ($call.status -ne 'ok') {
    $failure = $call.error

    if ($failure.category -ceq 'empty_response' -or $failure.category -ceq 'thinking_budget_exhausted') {
        Write-Host "Category: $($failure.category)" -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($failure.hint)) { Write-Host "Hint: $($failure.hint)" -ForegroundColor Yellow }
        throw "Agent returned an empty response."
    }

    if ($failure.category -ceq 'context_budget_exceeded') {
        Write-Host "Category: $($failure.category)" -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($failure.hint)) { Write-Host "Hint: $($failure.hint)" -ForegroundColor Yellow }
        Write-Host "Estimated $($call.meta.budget.estTokens) tokens, available $($call.meta.budget.available)." -ForegroundColor Yellow
        foreach ($section in @($call.meta.budget.sections)) {
            Write-Host "  $($section.name) ($($section.kind)): $($section.chars) characters, about $($section.estTokens) tokens" -ForegroundColor Yellow
        }
        throw "Agent execution failed."
    }

    Write-Host $consoleLines.ErrorStart -ForegroundColor Red

    if ($null -ne $failure.httpStatus) {
        Write-Host "Status: $([int]$failure.httpStatus)" -ForegroundColor Red
    }
    if (-not [string]::IsNullOrWhiteSpace($failure.detail)) {
        Write-Host $failure.detail -ForegroundColor Yellow
    }
    Write-Host "Category: $($failure.category)" -ForegroundColor Red
    if (-not [string]::IsNullOrWhiteSpace($failure.hint)) { Write-Host "Hint: $($failure.hint)" -ForegroundColor Yellow }

    Write-Host $consoleLines.ErrorEnd -ForegroundColor Red
    throw "Agent execution failed."
}

$result = [string]$call.text

$outputDirectory = Split-Path -Parent $OutputFile
if (-not [string]::IsNullOrWhiteSpace($outputDirectory) -and
    -not (Test-Path -LiteralPath $outputDirectory)) {
    New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
}

[System.IO.File]::WriteAllText($OutputFile, $result, $utf8NoBom)
Complete-AgentStep -Step $agentStep -Status 'ok' -Call $call -Execution $execution -System $built.system -Prompt $built.prompt -Parts $built.parts

Write-Host "=== Developer Answer ===" -ForegroundColor Green
Write-Host "Answer : $($result.Length) characters (not shown: untrusted draft)"
Write-Host "Output : $OutputFile" -ForegroundColor DarkGray
exit 0
