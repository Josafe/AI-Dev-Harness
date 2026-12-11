param(
    [Parameter(Mandatory = $true)][string]$Task,
    [Parameter(Mandatory = $true)][string]$SpecFile,
    [Parameter(Mandatory = $true)][string]$ReviewFile,
    [ValidateSet("requirements", "baseline", "documentation")]
    [string]$Mode = "requirements",
    [string]$Model,
    [string]$OutputFile,
    [string]$Profile,
    [string]$ContextFile,
    [string]$ResultFile
)

$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot

$agentFile        = Join-Path $root ".ai\agents\spec-reviser.md"
$contractFile     = Join-Path $root ".ai\rules\agent-contract.md"
$instructionsFile = Join-Path $root "AGENTS.md"
$configFile       = Join-Path $root ".ai\config.json"

foreach ($required in @(
    @{ Path = $SpecFile;         Label = "Specification file" },
    @{ Path = $ReviewFile;       Label = "Review file" },
    @{ Path = $agentFile;        Label = "Specification reviser agent" },
    @{ Path = $contractFile;     Label = "Agent contract" },
    @{ Path = $instructionsFile; Label = "AGENTS.md" }
)) {
    if (-not (Test-Path $required.Path -PathType Leaf)) {
        throw "$($required.Label) not found: $($required.Path)"
    }
}

. (Join-Path $PSScriptRoot "lib\config.ps1")
. (Join-Path $PSScriptRoot "lib\telemetry.ps1")
. (Join-Path $PSScriptRoot "lib\agent-exec.ps1")
. (Join-Path $PSScriptRoot "lib\providers.ps1")

$config = Get-HarnessRegistry -ConfigPath $configFile

$executionArguments = @{ Agent = "spec-reviser"; Registry = $config }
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
# before and a profile on a remote provider is refused (egress_not_allowed). This script
# fails by throwing, so its step result is written before each throw.
$agentStep = Initialize-AgentStep -ResultFile $ResultFile -Registry $config -Execution $execution -HarnessRoot $root

$specContent         = Get-Content $SpecFile -Raw -Encoding UTF8
$reviewContent       = Get-Content $ReviewFile -Raw -Encoding UTF8
$agentInstructions   = Get-Content $agentFile -Raw -Encoding UTF8
$agentContract       = Get-Content $contractFile -Raw -Encoding UTF8
$projectInstructions = Get-Content $instructionsFile -Raw -Encoding UTF8

if ([string]::IsNullOrWhiteSpace($specContent))   { throw "Specification file is empty." }
if ([string]::IsNullOrWhiteSpace($reviewContent)) { throw "Review file is empty." }

# FR-313: an optional repository context, one data part after the task part. The file is
# read as run-agent.ps1 reads it; without -ContextFile nothing changes.
$repositoryContext = $null
if (-not [string]::IsNullOrWhiteSpace($ContextFile)) {
    if (-not (Test-Path $ContextFile -PathType Leaf)) {
        throw "Context file not found: $ContextFile"
    }
    $repositoryContext = Get-Content $ContextFile -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($repositoryContext)) {
        throw "Context file is empty: $ContextFile"
    }
}

Write-Host ""
Write-Host "=== Specification Reviser ===" -ForegroundColor Cyan
Write-Host "Model : $Model"
Write-Host "Mode  : $Mode"
Write-Host "Spec  : $SpecFile"
Write-Host "Review: $ReviewFile"
Write-Host ""

$promptArguments = @{
    ProjectInstructions = [string]$projectInstructions
    AgentContract       = [string]$agentContract
    AgentInstructions   = [string]$agentInstructions
    Mode                = [string]$Mode
    Task                = [string]$Task
    Specification       = [string]$specContent
    Review              = [string]$reviewContent
}
if ($null -ne $repositoryContext) { $promptArguments.RepositoryContext = [string]$repositoryContext }

$built = New-SpecRevisePrompt @promptArguments

$ollamaUrl = ([string]$config.ollama.url).TrimEnd('/')

# FR-010: no generation request unless Ollama is reachable and the model installed.
# Test-OllamaModel prints nothing; this script prints the legacy lines. A failed
# check writes the one telemetry record of the call (model_called false).
# Only the implicit ollama provider has this check; another provider's call checks itself.
$availability = [pscustomobject]@{ available = $true }
if ($agentStep.Implicit) {
    $availability = Test-OllamaModel `
        -Execution $execution `
        -Registry $config `
        -TelemetryRoot $root `
        -Agent "spec-reviser"
}

if (-not $availability.available) {
    Complete-AgentStep -Step $agentStep -Status 'error' -EngineCategory ([string]$availability.category) -Execution $execution
    if ($availability.category -ceq 'model_not_installed') {
        Write-Host "Model not found: $Model" -ForegroundColor Red
        Write-Host "Available models:" -ForegroundColor Yellow
        foreach ($m in @($availability.models)) { Write-Host "  - $m" }
        $availabilityProblem = "The requested Ollama model is not installed. Try: ollama pull $Model"
    }
    else {
        # Any failure of /api/tags (timeout, refused, 5xx...) keeps the legacy line.
        $availabilityProblem = "Ollama is not reachable at $ollamaUrl. Make sure Ollama is running."
        Write-Host $availabilityProblem -ForegroundColor Red
    }
    Write-Host "Category: $($availability.category)" -ForegroundColor Red
    if (-not [string]::IsNullOrWhiteSpace($availability.hint)) { Write-Host "Hint: $($availability.hint)" -ForegroundColor Yellow }
    throw $availabilityProblem
}

Write-Host "Sending specification to reviser..." -ForegroundColor Yellow
Write-Host ""

# One line before each retry wait, so that a retry never looks like a hang. The
# hook uses only its parameters (see the hook rule in lib\agent-exec.ps1).
$retryNotice = {
    param($NextAttempt, $MaxAttempts, $RetryCategory, $WaitSeconds)
    Write-Host "Retrying (attempt $NextAttempt of $MaxAttempts) after $RetryCategory, waiting $WaitSeconds s." -ForegroundColor Yellow
}

$call = Invoke-AgentModel `
    -Execution $execution `
    -Registry $config `
    -System $built.system `
    -Prompt $built.prompt `
    -Parts $built.parts `
    -Agent "spec-reviser" `
    -TelemetryRoot $root `
    -OnRetry $retryNotice `
    -TargetRoot $agentStep.TargetRoot `
    -HarnessRoot $root

# budgetMode warn (the default): the prompt was sent, the overflow is not silent.
if (@($call.meta.warnings) -ccontains 'budget_exceeded') {
    Write-Host "Warning: budget_exceeded (estimated $($call.meta.budget.estTokens) tokens, available $($call.meta.budget.available))." -ForegroundColor Yellow
}

# Prompt truncation (FR-316): the server may cut a prompt that does not fit the window
# with HTTP 200. The strong rule is printed first; the old rule is weak. Both are
# warnings only: the outcome of the call is not changed.
if (@($call.meta.warnings) -ccontains 'prompt_truncation_detected') {
    Write-Host "Warning: prompt_truncation_detected (the prompt of $($call.meta.promptChars) characters was evaluated as only $($call.meta.promptEvalCount) tokens: the server probably cut it, so the answer may ignore part of the input)." -ForegroundColor Yellow
}
if (@($call.meta.warnings) -ccontains 'possible_prompt_truncation') {
    Write-Host "Warning: possible_prompt_truncation (weak signal: the evaluated tokens, $($call.meta.promptEvalCount), reach the context window minus the reserved output tokens; it also fires on healthy prompts)." -ForegroundColor Yellow
}

if ($call.status -ne 'ok') {
    Complete-AgentStep -Step $agentStep -Status 'error' -EngineCategory ([string]$call.error.category) -Call $call -Execution $execution -System $built.system -Prompt $built.prompt -Parts $built.parts
    $failure = $call.error

    if ($failure.category -ceq 'empty_response' -or $failure.category -ceq 'thinking_budget_exhausted') {
        Write-Host "Category: $($failure.category)" -ForegroundColor Red
        if (-not [string]::IsNullOrWhiteSpace($failure.hint)) { Write-Host "Hint: $($failure.hint)" -ForegroundColor Yellow }
        throw "Reviser returned an empty response."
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

    Write-Host "Category: $($failure.category)" -ForegroundColor Red
    if (-not [string]::IsNullOrWhiteSpace($failure.hint)) { Write-Host "Hint: $($failure.hint)" -ForegroundColor Yellow }
    # Phase 8 Revision 2: as review-spec.ps1 (F2, F-4), the label names Ollama only for the
    # implicit ollama provider (byte for byte as before); any other provider gets the
    # provider-neutral label.
    $requestFailedLabel = 'Ollama request failed'
    if (-not ($agentStep.Implicit -or $null -eq $agentStep.Provider)) { $requestFailedLabel = 'Provider request failed' }
    throw "$($requestFailedLabel): $($failure.category): $($failure.detail)"
}

$revision = $call.text

if (-not [string]::IsNullOrWhiteSpace($OutputFile)) {
    [System.IO.File]::WriteAllText(
        $OutputFile, $revision, (New-Object System.Text.UTF8Encoding($false)))
}
Complete-AgentStep -Step $agentStep -Status 'ok' -Call $call -Execution $execution -System $built.system -Prompt $built.prompt -Parts $built.parts

Write-Host "=== Revised Specification ===" -ForegroundColor Green
Write-Host ""

$revision
exit 0
