<#
.SYNOPSIS
    Phase 7 provider library (package A): the openai-compatible and anthropic calls, the
    credential rule and redaction, and the per-target opt-in check (FR-702 to FR-704,
    FR-706, FR-713, FR-719).

.DESCRIPTION
    Dot-sourced after config.ps1 and agent-exec.ps1. Invoke-AgentModel (agent-exec.ps1)
    hands a profile whose provider is not the implicit ollama provider to
    Invoke-AgentProviderModel; the Ollama path itself is not changed.

    Every provider receives text and returns text: the request bodies are whitelists, no
    request carries a tool definition, and nothing a provider returns is run, evaluated or
    opened (NFR-703). This file starts no process and calls no HTTP cmdlet: a provider call
    goes through the injected -Transport or, with none, the default transport
    Invoke-OllamaHttp of agent-exec.ps1 (the extended contract of FR-702, Purpose
    provider-call with Headers; decision D-717).

    Credentials (FR-706): read from the environment variable named by apiKeyEnv at the
    moment of the call, held in a local variable only, sent only in the documented header,
    and replaced by [REDACTED] in every text kept from a provider before the 500-character
    cut. Header values are never logged or returned.

    Opt-in (FR-713): <ApplicationData>\ai-harness\remote-optin.json, read only, checked
    before any request of a remote provider.
#>

# The documented request paths, appended to the provider's baseUrl (FR-703, FR-704).
$script:ProviderRequestPaths = @{
    'openai-compatible' = '/chat/completions'
    'anthropic'         = '/v1/messages'
}

# The fixed redaction marker of FR-706 item 4.
$script:ProviderRedaction = '[REDACTED]'

# ---------------------------------------------------------------------------
# Credentials and redaction (FR-706)
# ---------------------------------------------------------------------------

# The credential rule of a provider record: whether a variable is required, its name, and
# whether it is set. The value is returned only with -IncludeValue (the transport's local
# variable); every other caller sees the name and the flag only.
function Get-ProviderCredential {
    param([Parameter(Mandatory = $true)]$Provider, [switch]$IncludeValue)

    $type = [string]$Provider.type
    $variable = $null
    if ($null -ne $Provider.PSObject.Properties['apiKeyEnv'] -and -not [string]::IsNullOrWhiteSpace([string]$Provider.apiKeyEnv)) { $variable = [string]$Provider.apiKeyEnv }
    $required = $false
    if ($type -ceq 'anthropic') { $required = $true }
    elseif ($type -ceq 'openai-compatible' -and $null -ne $variable) { $required = $true }
    elseif ($type -ceq 'claude-cli' -and $null -ne $Provider.PSObject.Properties['useApiKey'] -and $Provider.useApiKey -eq $true) { $required = $true }

    $value = $null
    if ($null -ne $variable) { $value = [Environment]::GetEnvironmentVariable($variable) }
    $present = -not [string]::IsNullOrWhiteSpace($value)
    $result = [ordered]@{ required = $required; variable = $variable; present = $present }
    if ($IncludeValue -and $present) { $result.value = $value }
    return [pscustomobject]$result
}

# Replaces every occurrence of the secret (ordinal) with [REDACTED]. A blank secret
# changes nothing.
function Protect-ProviderText {
    param([AllowNull()][AllowEmptyString()][string]$Text, [AllowNull()][AllowEmptyString()][string]$Secret)

    if ([string]::IsNullOrEmpty($Text)) { return [string]$Text }
    if ([string]::IsNullOrEmpty($Secret)) { return $Text }
    return $Text.Replace($Secret, $script:ProviderRedaction)
}

# The detail kept from a provider text: redacted FIRST, then cut at 500 characters (never
# inside a surrogate pair), so an echo of the key near the cut cannot leave a prefix of it.
function Get-ProviderDetailText {
    param([AllowNull()][AllowEmptyString()][string]$Text, [AllowNull()][AllowEmptyString()][string]$Secret, [int]$MaxLength = 500)

    $redacted = Protect-ProviderText -Text $Text -Secret $Secret
    if ($redacted.Length -le $MaxLength) { return $redacted }
    $cut = $MaxLength
    if ([char]::IsHighSurrogate($redacted[$cut - 1])) { $cut = $cut - 1 }
    return $redacted.Substring(0, $cut)
}

# ---------------------------------------------------------------------------
# Paths: the root comparison of FR-713 item 2 (also FR-705)
# ---------------------------------------------------------------------------

# GetFullPath, then trailing separators trimmed except after a drive root. $null when the
# path cannot be resolved (the caller fails closed).
function ConvertTo-ProviderRootKey {
    param([AllowNull()][AllowEmptyString()][string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    try { $full = [System.IO.Path]::GetFullPath($Path.Trim()) }
    catch { return $null }
    $full = $full.Replace('/', '\')
    while ($full.Length -gt 3 -and $full.EndsWith('\', [System.StringComparison]::Ordinal)) { $full = $full.Substring(0, $full.Length - 1) }
    return $full
}

# Equality of two roots after ConvertTo-ProviderRootKey, ordinal and ignoring case. A prefix
# never matches.
function Test-ProviderRootMatch {
    param([AllowNull()][string]$Left, [AllowNull()][string]$Right)

    $a = ConvertTo-ProviderRootKey -Path $Left
    $b = ConvertTo-ProviderRootKey -Path $Right
    if ($null -eq $a -or $null -eq $b) { return $false }
    return [string]::Equals($a, $b, [System.StringComparison]::OrdinalIgnoreCase)
}

# True when Path is Root itself or lies under it (ignoring case). Any doubt is $true: the
# callers use it to refuse a location.
function Test-ProviderPathInside {
    param([AllowNull()][string]$Path, [AllowNull()][string]$Root)

    if ([string]::IsNullOrWhiteSpace($Root)) { return $false }
    $p = ConvertTo-ProviderRootKey -Path $Path
    $r = ConvertTo-ProviderRootKey -Path $Root
    if ($null -eq $p -or $null -eq $r) { return $true }
    if ([string]::Equals($p, $r, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    $prefix = $r
    if (-not $prefix.EndsWith('\', [System.StringComparison]::Ordinal)) { $prefix = $prefix + '\' }
    return $p.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
}

# True when the folder or any of its ancestors holds a .git file or folder.
function Test-ProviderGitAncestor {
    param([Parameter(Mandatory = $true)][string]$Directory)

    $current = ConvertTo-ProviderRootKey -Path $Directory
    if ($null -eq $current) { return $true }
    while (-not [string]::IsNullOrEmpty($current)) {
        if (Test-Path -LiteralPath (Join-Path $current '.git')) { return $true }
        $parent = [System.IO.Path]::GetDirectoryName($current)
        if ([string]::IsNullOrEmpty($parent) -or [string]::Equals($parent, $current, [System.StringComparison]::OrdinalIgnoreCase)) { break }
        $current = $parent
    }
    return $false
}

# ---------------------------------------------------------------------------
# The opt-in (FR-713)
# ---------------------------------------------------------------------------

# <ApplicationData>\ai-harness\remote-optin.json. -ApplicationDataRoot is a test seam;
# without it the folder is [Environment]::GetFolderPath('ApplicationData').
function Get-ProviderOptInPath {
    param([AllowNull()][string]$ApplicationDataRoot)

    $base = $ApplicationDataRoot
    if ([string]::IsNullOrWhiteSpace($base)) { $base = [Environment]::GetFolderPath('ApplicationData') }
    return (Join-Path (Join-Path $base 'ai-harness') 'remote-optin.json')
}

# The prompt part names that hold text: every part with more than 0 characters. $null when
# the parts are unknown (the caller fails closed).
function Get-ProviderPromptPartNames {
    param([AllowNull()][object[]]$Parts)

    if ($null -eq $Parts) { return $null }
    $names = New-Object 'System.Collections.Generic.List[string]'
    foreach ($part in @($Parts)) {
        if ($null -eq $part) { continue }
        $chars = 0
        if ($null -ne $part.PSObject.Properties['chars']) { $chars = [long]$part.chars }
        elseif ($null -ne $part.PSObject.Properties['Text']) { $chars = ([string]$part.Text).Length }
        $name = [string]$part.Name
        if ($chars -gt 0 -and $name.Length -gt 0 -and -not $names.Contains($name)) { $names.Add($name) }
    }
    return , $names.ToArray()
}

# A UTC time of the opt-in file, or $null when it does not parse.
function ConvertTo-ProviderUtc {
    param($Value)

    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    if ($Value -isnot [string] -or [string]::IsNullOrWhiteSpace($Value)) { return $null }
    $parsed = [datetime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal
    if ([datetime]::TryParse($Value, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) { return $parsed }
    return $null
}

# The check of FR-713 item 3 for one remote step, before any request. Returns
# { allowed, detail, warnings[], optInSha256, path }. detail names the missing condition:
# no_target, optin_location_invalid, optin_missing, optin_unparsable, optin_invalid,
# optin_no_entry_for_target, optin_entry_invalid, optin_provider_not_listed, optin_expired,
# optin_parts_unknown, optin_part_not_listed:<name>. Copies of the file at the harness root,
# in <harness>\.ai\, at the target root or in <target>\.ai-harness\ are never read: each
# gives the warning optin_copy_ignored:<path>.
function Test-ProviderOptIn {
    param(
        [AllowNull()][string]$TargetRoot,
        [AllowNull()][string]$HarnessRoot,
        [Parameter(Mandatory = $true)][string]$ProviderName,
        [AllowNull()][object[]]$Parts,
        [AllowNull()][string]$ApplicationDataRoot,
        [AllowNull()]$NowUtc = $null
    )

    $warnings = New-Object 'System.Collections.Generic.List[string]'
    foreach ($folder in @($HarnessRoot, $(if ($HarnessRoot) { Join-Path $HarnessRoot '.ai' }), $TargetRoot, $(if ($TargetRoot) { Join-Path $TargetRoot '.ai-harness' }))) {
        if ([string]::IsNullOrWhiteSpace($folder) -or -not (Test-Path -LiteralPath $folder -PathType Container)) { continue }
        foreach ($copy in @(Get-ChildItem -LiteralPath $folder -File -Force -ErrorAction SilentlyContinue)) {
            if ($copy.Name.StartsWith('remote-optin', [System.StringComparison]::OrdinalIgnoreCase) -and $copy.Name.EndsWith('.json', [System.StringComparison]::OrdinalIgnoreCase)) {
                $warnings.Add('optin_copy_ignored:' + $copy.FullName)
            }
        }
    }

    $path = Get-ProviderOptInPath -ApplicationDataRoot $ApplicationDataRoot
    $result = [ordered]@{ allowed = $false; detail = ''; warnings = $null; optInSha256 = $null; path = $path }
    $finish = {
        param($Detail)
        $result.detail = $Detail
        $result.allowed = ($Detail -ceq '')
        $result.warnings = $warnings.ToArray()
        return [pscustomobject]$result
    }

    # FR-713 item 4: a remote step needs a CLI run with a target.
    if ([string]::IsNullOrWhiteSpace($TargetRoot)) { return (& $finish 'no_target') }

    # FR-713 item 1: the file must lie outside the harness, the target and any repository.
    if ((Test-ProviderPathInside -Path $path -Root $HarnessRoot) -or (Test-ProviderPathInside -Path $path -Root $TargetRoot) -or
        (Test-ProviderGitAncestor -Directory ([System.IO.Path]::GetDirectoryName($path)))) {
        return (& $finish 'optin_location_invalid')
    }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return (& $finish 'optin_missing') }

    try { $bytes = [System.IO.File]::ReadAllBytes($path) }
    catch { return (& $finish 'optin_unparsable') }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $result.optInSha256 = ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
    $document = $null
    try {
        $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes)
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        $document = $text | ConvertFrom-Json
    }
    catch { return (& $finish 'optin_unparsable') }
    if ($null -eq $document -or $document -isnot [System.Management.Automation.PSCustomObject]) { return (& $finish 'optin_unparsable') }
    $schema = $null
    if ($null -ne $document.PSObject.Properties['schemaVersion']) { $schema = $document.schemaVersion }
    if (-not ($schema -is [int] -or $schema -is [long]) -or $schema -ne 1 -or
        $null -eq $document.PSObject.Properties['targets'] -or $document.targets -isnot [System.Array]) {
        return (& $finish 'optin_invalid')
    }

    $now = [datetime]::UtcNow
    if ($null -ne $NowUtc) { $now = ([datetime]$NowUtc).ToUniversalTime() }

    $forTarget = @($document.targets | Where-Object {
            $_ -is [System.Management.Automation.PSCustomObject] -and $null -ne $_.PSObject.Properties['root'] -and $_.root -is [string] -and
            (Test-ProviderRootMatch -Left ([string]$_.root) -Right $TargetRoot)
        })
    if ($forTarget.Count -eq 0) { return (& $finish 'optin_no_entry_for_target') }

    $valid = @($forTarget | Where-Object {
            $null -ne $_.PSObject.Properties['providers'] -and $_.providers -is [System.Array] -and
            $null -ne $_.PSObject.Properties['parts'] -and $_.parts -is [System.Array] -and
            $null -ne $_.PSObject.Properties['approvedBy'] -and $_.approvedBy -is [string] -and -not [string]::IsNullOrWhiteSpace($_.approvedBy) -and
            $null -ne $_.PSObject.Properties['approvedAtUtc'] -and $null -ne (ConvertTo-ProviderUtc $_.approvedAtUtc) -and
            $null -ne $_.PSObject.Properties['expiresAtUtc'] -and ($null -eq $_.expiresAtUtc -or $null -ne (ConvertTo-ProviderUtc $_.expiresAtUtc))
        })
    if ($valid.Count -eq 0) { return (& $finish 'optin_entry_invalid') }

    $listed = @($valid | Where-Object { @($_.providers | ForEach-Object { [string]$_ }) -ccontains $ProviderName })
    if ($listed.Count -eq 0) { return (& $finish 'optin_provider_not_listed') }

    $current = @($listed | Where-Object { $null -eq $_.expiresAtUtc -or (ConvertTo-ProviderUtc $_.expiresAtUtc) -gt $now })
    if ($current.Count -eq 0) { return (& $finish 'optin_expired') }

    $needed = Get-ProviderPromptPartNames -Parts $Parts
    if ($null -eq $needed) { return (& $finish 'optin_parts_unknown') }
    $firstMissing = $null
    foreach ($entry in $current) {
        $allowedParts = @($entry.parts | ForEach-Object { [string]$_ })
        $missing = @($needed | Where-Object { $allowedParts -cnotcontains $_ })
        if ($missing.Count -eq 0) { return (& $finish '') }
        if ($null -eq $firstMissing) { $firstMissing = [string]$missing[0] }
    }
    return (& $finish ('optin_part_not_listed:' + $firstMissing))
}

# ---------------------------------------------------------------------------
# Requests (FR-702 whitelists, FR-703, FR-704)
# ---------------------------------------------------------------------------

# The request body of a provider call, built from a whitelist: only the keys of the
# FR-702 table, and only the whitelisted keys of the profile's own options.
function New-ProviderRequestPayload {
    param(
        [Parameter(Mandatory = $true)]$Provider,
        [Parameter(Mandatory = $true)]$Execution,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$System,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Prompt
    )

    $type = [string]$Provider.type
    $model = [string]$Execution.model
    $limit = $Execution.reservedOutputTokens
    if ($type -ceq 'openai-compatible') {
        $role = 'system'
        if ($null -ne $Provider.PSObject.Properties['systemRole'] -and [string]$Provider.systemRole -ceq 'developer') { $role = 'developer' }
        $payload = [ordered]@{
            model    = $model
            messages = @(
                [ordered]@{ role = $role; content = $System },
                [ordered]@{ role = 'user'; content = $Prompt }
            )
            stream   = $false
        }
        $field = 'max_tokens'
        if ($null -ne $Provider.PSObject.Properties['maxTokensField'] -and [string]$Provider.maxTokensField -ceq 'max_completion_tokens') { $field = 'max_completion_tokens' }
        if ($null -ne $limit) { $payload[$field] = [long]$limit }
        $whitelist = @(Get-HarnessProviderOptionWhitelist -Type $type)
        if ($null -ne $Execution.options) {
            foreach ($option in $Execution.options.PSObject.Properties) {
                if ($whitelist -ccontains $option.Name) { $payload[$option.Name] = $option.Value }
            }
        }
        return $payload
    }
    if ($type -ceq 'anthropic') {
        return [ordered]@{
            model      = $model
            system     = $System
            messages   = @([ordered]@{ role = 'user'; content = $Prompt })
            max_tokens = [long]$limit
        }
    }
    throw "invalid_arguments: no request body for provider type '$type'."
}

# The request record for the transport: Url, Method, Body (UTF-8 bytes), TimeoutSec,
# Purpose provider-call (the transport sets content-type application/json) and Headers.
function New-ProviderRequest {
    param(
        [Parameter(Mandatory = $true)]$Provider,
        [Parameter(Mandatory = $true)]$Execution,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$System,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Prompt,
        [AllowNull()][string]$Secret
    )

    $type = [string]$Provider.type
    $payload = New-ProviderRequestPayload -Provider $Provider -Execution $Execution -System $System -Prompt $Prompt
    $json = $payload | ConvertTo-Json -Depth 10
    $headers = [ordered]@{}
    if ($type -ceq 'openai-compatible') {
        if (-not [string]::IsNullOrEmpty($Secret)) { $headers['Authorization'] = 'Bearer ' + $Secret }
    }
    elseif ($type -ceq 'anthropic') {
        $headers['x-api-key'] = [string]$Secret
        $headers['anthropic-version'] = [string]$Provider.apiVersion
    }
    return @{
        Url        = ([string]$Provider.baseUrl).TrimEnd('/') + [string]$script:ProviderRequestPaths[$type]
        Method     = 'Post'
        Body       = (New-Object System.Text.UTF8Encoding($false)).GetBytes($json)
        TimeoutSec = [int]$Execution.timeoutSec
        Purpose    = 'provider-call'
        Headers    = $headers
    }
}

# ---------------------------------------------------------------------------
# Responses (the mapping table of FR-702)
# ---------------------------------------------------------------------------

# Removes <think>...</think> blocks and the white space after each, without a regular
# expression, and counts their inner characters (the rule of the Ollama path).
function Remove-ProviderThinkBlocks {
    param([AllowNull()][AllowEmptyString()][string]$Text)

    $open = '<think>'
    $close = '</think>'
    $builder = New-Object System.Text.StringBuilder
    $thinking = 0
    $position = 0
    $value = [string]$Text
    while ($position -lt $value.Length) {
        $start = $value.IndexOf($open, $position, [System.StringComparison]::Ordinal)
        if ($start -lt 0) { break }
        $end = $value.IndexOf($close, $start + $open.Length, [System.StringComparison]::Ordinal)
        if ($end -lt 0) { break }
        [void]$builder.Append($value, $position, $start - $position)
        $thinking += $end - ($start + $open.Length)
        $position = $end + $close.Length
        while ($position -lt $value.Length -and [char]::IsWhiteSpace($value[$position])) { $position++ }
    }
    if ($position -lt $value.Length) { [void]$builder.Append($value, $position, $value.Length - $position) }
    return [pscustomobject]@{ text = $builder.ToString(); thinkingChars = $thinking }
}

function Get-ProviderMember {
    param($Object, [string]$Name)
    if ($null -eq $Object -or $Object -isnot [System.Management.Automation.PSCustomObject]) { return $null }
    $member = $Object.PSObject.Properties[$Name]
    if ($null -eq $member -or $member.Name -cne $Name) { return $null }
    # The comma keeps an array (even of one element) whole when it is returned.
    return , $member.Value
}

function ConvertTo-ProviderCount {
    param($Value)
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [decimal] -or $Value -is [double]) {
        if ([double]$Value -ge 0 -and [double]$Value -le [double][long]::MaxValue) { return [long]$Value }
    }
    return $null
}

# Maps a 2xx answer to { text, stopReason, truncated, refused, toolUse, contextExceeded,
# thinkingChars, inputTokens, outputTokens, reasoningTokens, cacheReadTokens,
# cacheWriteTokens }. Nothing in the answer is run or opened.
function ConvertFrom-ProviderResponse {
    param([Parameter(Mandatory = $true)][string]$Type, [AllowNull()]$Response, [bool]$StripThinking = $true)

    $mapped = [ordered]@{
        text = ''; stopReason = ''; truncated = $false; refused = $false; toolUse = $false; contextExceeded = $false
        thinkingChars = 0; inputTokens = $null; outputTokens = $null; reasoningTokens = $null; cacheReadTokens = $null; cacheWriteTokens = $null
    }
    $raw = ''
    if ($Type -ceq 'openai-compatible') {
        $choices = Get-ProviderMember $Response 'choices'
        $choice = $null
        if ($choices -is [System.Array] -and $choices.Count -gt 0) { $choice = $choices[0] }
        $message = Get-ProviderMember $choice 'message'
        $content = Get-ProviderMember $message 'content'
        if ($content -is [string]) { $raw = $content }
        $reasoning = Get-ProviderMember $message 'reasoning_content'
        if ($reasoning -is [string]) { $mapped.thinkingChars += $reasoning.Length }
        $finish = Get-ProviderMember $choice 'finish_reason'
        if ($finish -is [string]) { $mapped.stopReason = $finish }
        if ($mapped.stopReason -ceq 'length') { $mapped.truncated = $true }
        if ($mapped.stopReason -ceq 'content_filter') { $mapped.refused = $true }
        if ($mapped.stopReason -ceq 'tool_calls' -or $mapped.stopReason -ceq 'function_call') { $mapped.toolUse = $true }
        $calls = Get-ProviderMember $message 'tool_calls'
        if ($calls -is [System.Array] -and $calls.Count -gt 0) { $mapped.toolUse = $true }
        if ($null -ne (Get-ProviderMember $message 'function_call')) { $mapped.toolUse = $true }
        $usage = Get-ProviderMember $Response 'usage'
        $mapped.inputTokens = ConvertTo-ProviderCount (Get-ProviderMember $usage 'prompt_tokens')
        $mapped.outputTokens = ConvertTo-ProviderCount (Get-ProviderMember $usage 'completion_tokens')
        $mapped.reasoningTokens = ConvertTo-ProviderCount (Get-ProviderMember (Get-ProviderMember $usage 'completion_tokens_details') 'reasoning_tokens')
    }
    elseif ($Type -ceq 'anthropic') {
        $blocks = Get-ProviderMember $Response 'content'
        $builder = New-Object System.Text.StringBuilder
        foreach ($block in @($blocks)) {
            $kind = Get-ProviderMember $block 'type'
            if ($kind -ceq 'text') {
                $blockText = Get-ProviderMember $block 'text'
                if ($blockText -is [string]) { [void]$builder.Append($blockText) }
            }
            elseif ($kind -ceq 'tool_use' -or $kind -ceq 'server_tool_use') { $mapped.toolUse = $true }
        }
        $raw = $builder.ToString()
        $stop = Get-ProviderMember $Response 'stop_reason'
        if ($stop -is [string]) { $mapped.stopReason = $stop }
        if ($mapped.stopReason -ceq 'max_tokens') { $mapped.truncated = $true }
        if ($mapped.stopReason -ceq 'refusal') { $mapped.refused = $true }
        if ($mapped.stopReason -ceq 'tool_use' -or $mapped.stopReason -ceq 'pause_turn') { $mapped.toolUse = $true }
        if ($mapped.stopReason -ceq 'model_context_window_exceeded') { $mapped.contextExceeded = $true }
        $usage = Get-ProviderMember $Response 'usage'
        $mapped.inputTokens = ConvertTo-ProviderCount (Get-ProviderMember $usage 'input_tokens')
        $mapped.outputTokens = ConvertTo-ProviderCount (Get-ProviderMember $usage 'output_tokens')
        $mapped.cacheReadTokens = ConvertTo-ProviderCount (Get-ProviderMember $usage 'cache_read_input_tokens')
        $mapped.cacheWriteTokens = ConvertTo-ProviderCount (Get-ProviderMember $usage 'cache_creation_input_tokens')
    }
    else { throw "invalid_arguments: no response mapping for provider type '$Type'." }

    if ($StripThinking) {
        $stripped = Remove-ProviderThinkBlocks -Text $raw
        $raw = $stripped.text
        $mapped.thinkingChars += $stripped.thinkingChars
    }
    $mapped.text = $raw.Trim()
    return [pscustomobject]$mapped
}

# ---------------------------------------------------------------------------
# Errors (FR-704 classification order, F-09 parsers, FR-719)
# ---------------------------------------------------------------------------

# The fields of an error body: { message, type, errorCode, requestId }. Anthropic:
# error.type, error.message, error.details.error_code, request_id; openai-compatible:
# error as a string, or an object with message, type and code (A-710). The values are
# display data, except errorCode, which decides provider_spend_limit for anthropic.
function Get-ProviderErrorFields {
    param([Parameter(Mandatory = $true)][string]$Type, [AllowNull()][string]$Body)

    $fields = [ordered]@{ message = $null; type = $null; errorCode = $null; requestId = $null }
    if ([string]::IsNullOrWhiteSpace($Body)) { return [pscustomobject]$fields }
    $json = $null
    try { $json = $Body | ConvertFrom-Json } catch { $json = $null }
    $errorValue = Get-ProviderMember $json 'error'
    if ($errorValue -is [string]) { $fields.message = $errorValue }
    elseif ($null -ne $errorValue) {
        $value = Get-ProviderMember $errorValue 'message'
        if ($value -is [string]) { $fields.message = $value }
        $value = Get-ProviderMember $errorValue 'type'
        if ($value -is [string]) { $fields.type = $value }
        if ($Type -ceq 'anthropic') {
            $value = Get-ProviderMember (Get-ProviderMember $errorValue 'details') 'error_code'
            if ($value -is [string]) { $fields.errorCode = $value }
        }
        else {
            $value = Get-ProviderMember $errorValue 'code'
            if ($value -is [string]) { $fields.errorCode = $value }
        }
    }
    $value = Get-ProviderMember $json 'request_id'
    if ($value -is [string]) { $fields.requestId = $value }
    return [pscustomobject]$fields
}

# A response header of the transport record (names in lower case), or $null.
function Get-ProviderResponseHeader {
    param($Record, [string]$Name)
    if ($null -eq $Record -or $null -eq $Record.PSObject.Properties['responseHeaders'] -or $null -eq $Record.responseHeaders) { return $null }
    $headers = $Record.responseHeaders
    if ($headers -is [System.Collections.IDictionary]) {
        foreach ($key in @($headers.Keys)) { if ([string]::Equals([string]$key, $Name, [System.StringComparison]::OrdinalIgnoreCase)) { return [string]$headers[$key] } }
        return $null
    }
    foreach ($property in $headers.PSObject.Properties) { if ([string]::Equals($property.Name, $Name, [System.StringComparison]::OrdinalIgnoreCase)) { return [string]$property.Value } }
    return $null
}

# Classifies a failed transport record of a provider call (FR-704 order; FR-703 uses items
# 2 to 5). Returns { category, retryable, detail, waitSec, httpStatus }. The category comes
# from the status, the transport fields and error_code only, never from message text
# (XR-05). detail is redacted and then cut at 500 characters.
function Get-ProviderErrorClassification {
    param([Parameter(Mandatory = $true)]$Provider, [Parameter(Mandatory = $true)]$Record, [AllowNull()][string]$Secret)

    $type = [string]$Provider.type
    $status = $null
    if ($Record.httpStatus -is [int] -or $Record.httpStatus -is [long]) { $status = [int]$Record.httpStatus }
    $body = $null
    if ($null -ne $Record.failure -and $null -ne $Record.failure.PSObject.Properties['body'] -and $Record.failure.body -is [string]) { $body = [string]$Record.failure.body }
    $fields = Get-ProviderErrorFields -Type $type -Body $body

    $category = $null
    $retryable = $false
    if ($null -eq $status) {
        # No HTTP status: the transport categories of the engine (timeout, unreachable,
        # reset, other), from exceptionType and webStatus only.
        $transportOnly = [pscustomobject]@{ exceptionType = $Record.failure.exceptionType; webStatus = $Record.failure.webStatus; body = $null }
        $engine = Get-AgentErrorCategory -Failure $transportOnly -HttpStatus $null -ProviderType $type
        $category = [string]$engine.category
        $retryable = [bool]$engine.retryable
    }
    elseif ($type -ceq 'anthropic' -and ($fields.errorCode -ceq 'enforced_spend_limit_reached' -or $status -eq 402)) { $category = 'provider_spend_limit' }
    elseif ($status -eq 401 -or $status -eq 403) { $category = 'auth_failed' }
    elseif ($status -eq 429) { $category = 'rate_limited'; $retryable = $true }
    elseif ($status -ge 500 -and $status -le 599) { $category = 'http_5xx'; $retryable = $true }
    elseif ($status -ge 400 -and $status -le 499) { $category = 'http_4xx' }
    else { $category = 'transport_other' }

    $shouldRetry = Get-ProviderResponseHeader -Record $Record -Name 'x-should-retry'
    if ($null -ne $shouldRetry -and [string]::Equals($shouldRetry.Trim(), 'false', [System.StringComparison]::OrdinalIgnoreCase)) { $retryable = $false }

    $waitSec = $null
    if ($category -ceq 'rate_limited') {
        $after = Get-ProviderResponseHeader -Record $Record -Name 'retry-after'
        $parsed = 0
        if ($null -ne $after -and [int]::TryParse($after.Trim(), [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed) -and $parsed -ge 0 -and $parsed -le 60) { $waitSec = $parsed }
    }

    $detailSource = $fields.message
    if ([string]::IsNullOrEmpty($detailSource)) { $detailSource = $fields.type }
    if ([string]::IsNullOrEmpty($detailSource)) { $detailSource = $body }
    if ([string]::IsNullOrEmpty($detailSource)) {
        $parts = @()
        if ($null -ne $status) { $parts += "HTTP $status" }
        if (-not [string]::IsNullOrEmpty([string]$Record.failure.exceptionType)) { $parts += [string]$Record.failure.exceptionType }
        if (-not [string]::IsNullOrEmpty([string]$Record.failure.webStatus)) { $parts += [string]$Record.failure.webStatus }
        if ($parts.Count -eq 0) { $parts += 'unknown' }
        $detailSource = $parts -join ' '
    }
    return [pscustomobject][ordered]@{
        category   = $category
        retryable  = $retryable
        detail     = (Get-ProviderDetailText -Text $detailSource -Secret $Secret)
        waitSec    = $waitSec
        httpStatus = $status
    }
}

# ---------------------------------------------------------------------------
# One provider call (FR-702), called by Invoke-AgentModel for a profile whose provider is
# not the implicit ollama provider. Same result shape as the engine: { status, text, meta,
# error }; it never throws for a provider, budget, opt-in or credential failure.
# ---------------------------------------------------------------------------
function Invoke-AgentProviderModel {
    param(
        [Parameter(Mandatory = $true)]$Execution,
        [Parameter(Mandatory = $true)]$Registry,
        [Parameter(Mandatory = $true)]$Provider,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$System,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Prompt,
        [AllowNull()][object[]]$Parts = $null,
        [string]$Agent,
        [string]$TelemetryRoot,
        [AllowNull()][scriptblock]$ResponseCheck = $null,
        [AllowNull()]$Transport = $null,
        [AllowNull()][scriptblock]$Sleep = $null,
        [AllowNull()][scriptblock]$OnRetry = $null,
        [AllowNull()][string]$TargetRoot = $null,
        [AllowNull()][string]$HarnessRoot = $null,
        [AllowNull()][string]$ApplicationDataRoot = $null,
        [AllowNull()]$NowUtc = $null
    )

    $providerType = [string]$Provider.type
    $providerName = [string]$Provider.name
    $location = [string]$Provider.location
    $writeRecord = -not [string]::IsNullOrWhiteSpace($TelemetryRoot)

    $startedAt = [datetime]::UtcNow
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $callId = [guid]::NewGuid().ToString()
    $model = [string]$Execution.model
    $promptChars = $System.Length + $Prompt.Length
    $warnings = New-Object 'System.Collections.Generic.List[string]'
    $credential = Get-ProviderCredential -Provider $Provider
    $secret = $null
    $budget = $null
    $modelCalled = $false
    $attempts = 0
    $errorInfo = $null
    $text = ''
    $httpStatus = $null
    $stopReason = ''
    $mapped = $null
    $optIn = $null

    $named = {
        param($Name, $Detail, $Status, $Tries)
        $info = Get-AgentErrorCategory -Category $Name -ProviderType $providerType -ProviderName $providerName -CredentialVariable ([string]$credential.variable)
        return [pscustomobject][ordered]@{
            category   = $info.category
            httpStatus = $Status
            detail     = $Detail
            hint       = $info.hint
            retryable  = $info.retryable
            attempts   = $Tries
        }
    }

    :call do {
        # 1. Budget (FR-209) with the profile's own charsPerToken (FR-701 item 3).
        $chars = $Registry.defaults.charsPerToken
        $profileMember = $null
        if (-not [string]::IsNullOrWhiteSpace([string]$Execution.parametersFrom)) { $profileMember = $Registry.profiles.PSObject.Properties[[string]$Execution.parametersFrom] }
        if ($null -ne $profileMember -and $null -ne $profileMember.Value.PSObject.Properties['charsPerToken'] -and $null -ne $profileMember.Value.charsPerToken) { $chars = $profileMember.Value.charsPerToken }
        $budgetRegistry = [pscustomobject]@{ defaults = [pscustomobject]@{ safetyMarginRatio = $Registry.defaults.safetyMarginRatio; charsPerToken = $chars } }
        $budget = Test-AgentContextBudget -Execution $Execution -Registry $budgetRegistry -System $System -Prompt $Prompt -Parts $Parts
        if ($budget.status -ceq 'exceeded') {
            if ([string]$Registry.defaults.budgetMode -ceq 'enforce') {
                $errorInfo = & $named 'context_budget_exceeded' "estimated $($budget.estTokens) tokens, available $($budget.available)" $null 0
                break call
            }
            $warnings.Add('budget_exceeded')
        }

        # 2. The opt-in of a remote step, before any request (FR-713).
        if ($location -cne 'local') {
            $optIn = Test-ProviderOptIn -TargetRoot $TargetRoot -HarnessRoot $HarnessRoot -ProviderName $providerName -Parts $Parts -ApplicationDataRoot $ApplicationDataRoot -NowUtc $NowUtc
            foreach ($warning in @($optIn.warnings)) { $warnings.Add([string]$warning) }
            if (-not $optIn.allowed) {
                $errorInfo = & $named 'egress_not_allowed' ([string]$optIn.detail) $null 0
                break call
            }
        }

        # 3. claude-cli is package D: nothing is started in package A.
        if ($providerType -ceq 'claude-cli') {
            $errorInfo = & $named 'provider_unavailable' 'claude_cli_runner_not_available' $null 0
            break call
        }

        # 4. The credential, at the moment of the call (FR-706 items 1 and 3).
        if ($credential.required) {
            if (-not $credential.present) {
                $errorInfo = & $named 'credential_missing' ("the environment variable " + [string]$credential.variable + " is not set") $null 0
                break call
            }
            $secret = (Get-ProviderCredential -Provider $Provider -IncludeValue).value
        }

        # 5. The default transport (D-717): Invoke-OllamaHttp, which sends -Headers only for
        #    Purpose provider-call.
        $send = $Transport
        if ($null -eq $send) { $send = { param([hashtable]$Request) Invoke-OllamaHttp -Request $Request } }

        $request = New-ProviderRequest -Provider $Provider -Execution $Execution -System $System -Prompt $Prompt -Secret $secret
        $maxAttempts = 2
        if ($null -ne $Provider.PSObject.Properties['maxAttempts'] -and $null -ne $Provider.maxAttempts) { $maxAttempts = [math]::Max(1, [int]$Provider.maxAttempts) }
        $backoffSec = 5
        if ($null -ne $Provider.PSObject.Properties['retryBackoffSec'] -and $null -ne $Provider.retryBackoffSec) { $backoffSec = [math]::Max(0, [int]$Provider.retryBackoffSec) }

        # 6. Attempts with the retry rule (FR-704 items 3 and 4, x-should-retry, retry-after).
        $modelCalled = $true
        $record = $null
        $classification = $null
        while ($true) {
            $attempts++
            $record = $null
            $completed = $false
            foreach ($once in 1) {
                try {
                    $returned = @(& $send -Request $request)
                    if ($returned.Count -gt 0) { $record = $returned[$returned.Count - 1] }
                    $completed = $true
                }
                catch {
                    $record = [pscustomobject][ordered]@{ ok = $false; response = $null; httpStatus = $null; failure = [pscustomobject][ordered]@{ exceptionType = $_.Exception.GetType().FullName; webStatus = $null; body = $null } }
                    $completed = $true
                }
            }
            if (-not $completed -or $null -eq $record -or $null -eq $record.PSObject.Properties['ok']) {
                $record = [pscustomobject][ordered]@{ ok = $false; response = $null; httpStatus = $null; failure = [pscustomobject][ordered]@{ exceptionType = 'invalid_transport_result'; webStatus = $null; body = $null } }
            }
            if ($record.ok) { $classification = $null; break }
            $classification = Get-ProviderErrorClassification -Provider $Provider -Record $record -Secret $secret
            if (-not ($classification.retryable -and $attempts -lt $maxAttempts)) { break }
            $wait = $classification.waitSec
            if ($null -eq $wait) { $wait = Get-AgentRetryDelaySec -Attempt $attempts -BackoffSec $backoffSec }
            if ($null -ne $OnRetry) {
                foreach ($once in 1) { try { $null = & $OnRetry ($attempts + 1) $maxAttempts $classification.category $wait } catch { $null = $_ } }
            }
            if ($wait -gt 0) {
                foreach ($once in 1) {
                    try { if ($null -ne $Sleep) { $null = & $Sleep $wait } else { Start-Sleep -Seconds $wait } }
                    catch { $null = $_ }
                }
            }
        }

        if (-not $record.ok) {
            $httpStatus = $classification.httpStatus
            $errorInfo = & $named $classification.category $classification.detail $classification.httpStatus $attempts
            break call
        }

        # 7. Interpretation (the mapping table of FR-702).
        $mapped = ConvertFrom-ProviderResponse -Type $providerType -Response $record.response -StripThinking ([bool]$Registry.defaults.stripThinking)
        $stopReason = [string]$mapped.stopReason
        $text = Protect-ProviderText -Text $mapped.text -Secret $secret
        $failureName = $null
        $failureDetail = ''
        if ($mapped.toolUse) { $failureName = 'format_invalid'; $failureDetail = 'tool_use_returned'; $text = '' }
        elseif ($mapped.refused) { $failureName = 'provider_refused'; $failureDetail = $stopReason; $text = '' }
        elseif ($mapped.contextExceeded) { $failureName = 'context_budget_exceeded'; $failureDetail = $stopReason; $text = '' }
        elseif ($text.Length -eq 0) {
            if ($mapped.truncated) { $failureName = 'thinking_budget_exhausted' } else { $failureName = 'empty_response' }
        }
        else {
            if ($mapped.truncated) { $warnings.Add('output_truncated') }
            if ($null -ne $ResponseCheck) {
                $code = $null
                $checkCompleted = $false
                foreach ($once in 1) {
                    try {
                        $checked = @(& $ResponseCheck $text)
                        $rejections = @($checked | Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace([string]$_) })
                        if ($rejections.Count -gt 0) { $code = [string]$rejections[0] }
                        $checkCompleted = $true
                    }
                    catch { $null = $_ }
                }
                if (-not $checkCompleted) { $code = 'response_check_error' }
                if (-not [string]::IsNullOrWhiteSpace($code)) { $failureName = 'format_invalid'; $failureDetail = $code }
            }
        }
        if ($null -ne $failureName) { $errorInfo = & $named $failureName $failureDetail $null $attempts }
    } while ($false)

    # 8. The one telemetry record of this call, with the existing fields (FR-216); the
    # Phase 7 fields are appended by package C. No credential and no header value.
    if ($writeRecord) {
        $telemetryAgent = $Agent
        if ([string]::IsNullOrWhiteSpace($telemetryAgent) -and $null -ne $Execution.PSObject.Properties['agent']) { $telemetryAgent = [string]$Execution.agent }
        $writerArguments = @{
            Root        = $TelemetryRoot
            Agent       = $telemetryAgent
            Model       = $model
            StartedAt   = $startedAt
            CallId      = $callId
            Status      = $(if ($null -eq $errorInfo) { 'success' } else { 'error' })
            Profile     = [string]$Execution.profile
            ModelSource = [string]$Execution.modelSource
            Transport   = 'blocking'
            ModelCalled = $modelCalled
            ThinkSent   = ''
            PromptChars = [long]$promptChars
            Warnings    = $warnings.ToArray()
        }
        if ($null -ne $Execution.timeoutSec) { $writerArguments.TimeoutSec = [long]$Execution.timeoutSec }
        if ($attempts -gt 0) { $writerArguments.Attempts = [long]$attempts }
        if ($null -ne $httpStatus) { $writerArguments.HttpStatus = [long]$httpStatus }
        if ($stopReason.Length -gt 0) { $writerArguments.DoneReason = $stopReason }
        if ($null -ne $mapped) { $writerArguments.ThinkingChars = [long]$mapped.thinkingChars }
        if ($null -ne $budget -and $budget.status -cne 'skipped') {
            $writerArguments.ContextWindow = [long]$budget.contextWindow
            $writerArguments.EstPromptTokens = [long]$budget.estTokens
        }
        if ($null -ne $errorInfo) {
            $writerArguments.ErrorCategory = $errorInfo.category
            $writerArguments.ErrorMessage = $errorInfo.detail
        }
        $null = Write-HarnessModelTelemetry @writerArguments
    }

    $stopwatch.Stop()
    $meta = [pscustomobject][ordered]@{
        callId               = $callId
        model                = $model
        profile              = [string]$Execution.profile
        modelSource          = [string]$Execution.modelSource
        attempts             = $attempts
        transport            = 'blocking'
        modelCalled          = $modelCalled
        thinkSent            = ''
        doneReason           = $stopReason
        evalCount            = $null
        promptEvalCount      = $null
        totalDurationNs      = $null
        loadDurationNs       = $null
        promptEvalDurationNs = $null
        evalDurationNs       = $null
        thinkingChars        = $(if ($null -ne $mapped) { $mapped.thinkingChars } else { $null })
        promptChars          = $promptChars
        estPromptTokens      = $(if ($null -ne $budget -and $budget.status -cne 'skipped') { $budget.estTokens } else { $null })
        budget               = $budget
        warmup               = $null
        warnings             = $warnings.ToArray()
        elapsedMs            = [long]$stopwatch.ElapsedMilliseconds
        provider             = $providerName
        providerType         = $providerType
        location             = $location
        inputTokens          = $(if ($null -ne $mapped) { $mapped.inputTokens } else { $null })
        outputTokens         = $(if ($null -ne $mapped) { $mapped.outputTokens } else { $null })
        reasoningTokens      = $(if ($null -ne $mapped) { $mapped.reasoningTokens } else { $null })
        cacheReadTokens      = $(if ($null -ne $mapped) { $mapped.cacheReadTokens } else { $null })
        cacheWriteTokens     = $(if ($null -ne $mapped) { $mapped.cacheWriteTokens } else { $null })
        optInSha256          = $(if ($null -ne $optIn) { $optIn.optInSha256 } else { $null })
    }
    return [pscustomobject][ordered]@{
        status = $(if ($null -eq $errorInfo) { 'ok' } else { 'error' })
        text   = $text
        meta   = $meta
        error  = $errorInfo
    }
}

# An explicit provider of type ollama (a second Ollama server, FR-701 item 4): the Ollama
# path of Invoke-AgentModel with that provider's URL, after the opt-in when it is remote.
function Invoke-AgentProviderOllama {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Arguments,
        [Parameter(Mandatory = $true)]$Provider
    )

    $optIn = $null
    if ([string]$Provider.location -cne 'local') {
        $optIn = Test-ProviderOptIn -TargetRoot $Arguments.TargetRoot -HarnessRoot $Arguments.HarnessRoot -ProviderName ([string]$Provider.name) -Parts $Arguments.Parts -ApplicationDataRoot $Arguments.ApplicationDataRoot -NowUtc $Arguments.NowUtc
        if (-not $optIn.allowed) {
            $info = Get-AgentErrorCategory -Category 'egress_not_allowed' -ProviderType 'ollama' -ProviderName ([string]$Provider.name)
            return [pscustomobject][ordered]@{
                status = 'error'
                text   = ''
                meta   = [pscustomobject][ordered]@{ callId = [guid]::NewGuid().ToString(); model = [string]$Arguments.Execution.model; attempts = 0; modelCalled = $false; warnings = @($optIn.warnings); provider = [string]$Provider.name; providerType = 'ollama'; location = [string]$Provider.location }
                error  = [pscustomobject][ordered]@{ category = $info.category; httpStatus = $null; detail = [string]$optIn.detail; hint = $info.hint; retryable = $false; attempts = 0 }
            }
        }
    }
    $registry = $Arguments.Registry.PSObject.Copy()
    $registry.PSObject.Properties.Remove('providers')
    $ollama = $Arguments.Registry.ollama.PSObject.Copy()
    $ollama.url = [string]$Provider.url
    $registry.ollama = $ollama
    $forward = @{}
    foreach ($key in @('Execution', 'System', 'Prompt', 'Parts', 'Agent', 'TelemetryRoot', 'ResponseCheck', 'Transport', 'Sleep', 'OnRetry')) {
        if ($Arguments.ContainsKey($key)) { $forward[$key] = $Arguments[$key] }
    }
    $forward.Registry = $registry
    $answer = Invoke-AgentModel @forward
    # Package B (FR-714): the hash of the opt-in file as read, for the egress record.
    if ($null -ne $optIn -and $null -ne $answer -and $null -ne $answer.meta) { $answer.meta | Add-Member -NotePropertyName 'optInSha256' -NotePropertyValue $optIn.optInSha256 -Force }
    return $answer
}

# ---------------------------------------------------------------------------
# Package B: the structured step result (FR-708) and the egress record (FR-714)
# ---------------------------------------------------------------------------

# The name of a step result file: runs\<id>\results\<stage>-<attempt>.step<k>.json.
$script:ProviderStepResultPattern = '\A(?<stage>[a-z][a-z0-9-]{0,63})-(?<attempt>[1-9][0-9]{0,5})\.step(?<step>[1-4])\.json\z'

# The FR-714 notCovered list per provider type: empty for the HTTP types.
$script:ProviderEgressNotCovered = @{ 'claude-cli' = @('managed-policy-instructions', 'cli-own-traffic') }

function Get-ProviderTextSha256 {
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ($null -eq $Text) { $Text = '' }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([System.BitConverter]::ToString($sha.ComputeHash((New-Object System.Text.UTF8Encoding($false)).GetBytes($Text)))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

# The step that a -ResultFile names (FR-708). The target root of the step comes from the
# run's manifest (target.root), and only when the file lies in runs\<id>\results\ of this
# harness and <id> is the run id that the CLI set (AI_HARNESS_RUN_ID). Otherwise the step
# has no target, so a remote profile is refused with egress_not_allowed (FR-713 item 4).
# Returns { path, stage, attempt, step, runId, targetRoot }; throws for a bad file name.
function Get-AgentStepContext {
    param([Parameter(Mandatory = $true)][string]$ResultFile, [Parameter(Mandatory = $true)][string]$HarnessRoot)

    $full = [System.IO.Path]::GetFullPath($ResultFile)
    $match = [regex]::Match([System.IO.Path]::GetFileName($full), $script:ProviderStepResultPattern)
    if (-not $match.Success) { throw 'invalid_arguments: -ResultFile must be named <stage>-<attempt>.step<k>.json.' }
    $results = [System.IO.Path]::GetDirectoryName($full)
    $runPath = [System.IO.Path]::GetDirectoryName($results)
    $runId = $null
    $targetRoot = $null
    if ($null -ne $runPath) {
        $runId = [System.IO.Path]::GetFileName($runPath)
        $runs = [System.IO.Path]::GetDirectoryName($runPath)
        $expected = [System.IO.Path]::GetFullPath((Join-Path $HarnessRoot 'runs')).TrimEnd('\')
        if ([System.IO.Path]::GetFileName($results) -ceq 'results' -and $null -ne $runs -and
            [string]::Equals($runs.TrimEnd('\'), $expected, [System.StringComparison]::OrdinalIgnoreCase) -and
            -not [string]::IsNullOrEmpty($runId) -and [string]$env:AI_HARNESS_RUN_ID -ceq $runId) {
            $manifestPath = Join-Path $runPath 'manifest.json'
            if ([System.IO.File]::Exists($manifestPath)) {
                try {
                    $manifest = [System.IO.File]::ReadAllText($manifestPath, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
                    if ($null -ne $manifest.target -and -not [string]::IsNullOrWhiteSpace([string]$manifest.target.root)) { $targetRoot = [string]$manifest.target.root }
                }
                catch { $targetRoot = $null }
            }
        }
    }
    return [pscustomobject][ordered]@{
        path       = $full
        stage      = $match.Groups['stage'].Value
        attempt    = [int]$match.Groups['attempt'].Value
        step       = [int]$match.Groups['step'].Value
        runId      = $runId
        targetRoot = $targetRoot
    }
}

# The step of a legacy script: the -ResultFile context (or $null), the provider of the
# resolved profile and whether it is the implicit ollama provider (the Ollama path, with
# its availability check). Without -ResultFile the script behaves as before, and its
# target root is $null.
function Initialize-AgentStep {
    param(
        [AllowNull()][AllowEmptyString()][string]$ResultFile,
        [Parameter(Mandatory = $true)]$Registry,
        [Parameter(Mandatory = $true)]$Execution,
        [Parameter(Mandatory = $true)][string]$HarnessRoot
    )

    $context = $null
    if (-not [string]::IsNullOrWhiteSpace($ResultFile)) { $context = Get-AgentStepContext -ResultFile $ResultFile -HarnessRoot $HarnessRoot }
    $profileRecord = $null
    if ($null -ne $Execution.PSObject.Properties['parametersFrom'] -and -not [string]::IsNullOrWhiteSpace([string]$Execution.parametersFrom)) {
        $member = $Registry.profiles.PSObject.Properties[[string]$Execution.parametersFrom]
        if ($null -ne $member) { $profileRecord = $member.Value }
    }
    $provider = Get-HarnessProfileProvider -Registry $Registry -Profile $profileRecord
    $implicit = ($null -eq $provider -or [string]$provider.name -ceq 'ollama')
    $targetRoot = $null
    if ($null -ne $context) { $targetRoot = $context.targetRoot }
    return [pscustomobject]@{
        Context    = $context
        TargetRoot = $targetRoot
        Provider   = $provider
        Implicit   = $implicit
        StartedAt  = [datetime]::UtcNow
        Watch      = [System.Diagnostics.Stopwatch]::StartNew()
        Written    = $false
    }
}

# One FR-714 egress entry of a remote step. No content and no credential: hashes, sizes,
# the part names and the opt-in hash. contextFiles is filled by the CLI, which knows the
# run's context files.
function New-ProviderEgressEntry {
    param(
        [Parameter(Mandatory = $true)]$Provider,
        [Parameter(Mandatory = $true)][string]$Model,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$System,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Prompt,
        [AllowNull()][object[]]$Parts = $null,
        [AllowNull()][string]$OptInSha256 = $null,
        [Parameter(Mandatory = $true)][datetime]$SentAtUtc,
        [AllowNull()]$Context = $null
    )

    $type = [string]$Provider.type
    $endpointHost = 'claude-cli'
    if ($type -cne 'claude-cli') {
        $endpointHost = $null
        $uri = $null
        if ([System.Uri]::TryCreate([string]$Provider.endpoint, [System.UriKind]::Absolute, [ref]$uri)) { $endpointHost = $uri.Host }
    }
    $partList = New-Object 'System.Collections.Generic.List[object]'
    foreach ($part in @($Parts)) {
        if ($null -eq $part) { continue }
        $partText = [string]$part.Text
        $partList.Add([ordered]@{ name = [string]$part.Name; chars = [long]$partText.Length; sha256 = (Get-ProviderTextSha256 -Text $partText) })
    }
    $notCovered = @()
    if ($script:ProviderEgressNotCovered.ContainsKey($type)) { $notCovered = @($script:ProviderEgressNotCovered[$type]) }
    $encoding = New-Object System.Text.UTF8Encoding($false)
    $entry = [ordered]@{
        stage         = $(if ($null -ne $Context) { [string]$Context.stage } else { $null })
        attempt       = $(if ($null -ne $Context) { [int]$Context.attempt } else { $null })
        step          = $(if ($null -ne $Context) { [int]$Context.step } else { $null })
        provider      = [string]$Provider.name
        providerType  = $type
        endpointHost  = $endpointHost
        model         = $Model
        sentAtUtc     = $SentAtUtc.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
        systemSha256  = (Get-ProviderTextSha256 -Text $System)
        promptSha256  = (Get-ProviderTextSha256 -Text $Prompt)
        bytes         = [long]($encoding.GetByteCount($System) + $encoding.GetByteCount($Prompt))
        parts         = @($partList.ToArray())
        contextFiles  = @()
        optInSha256   = $(if ([string]::IsNullOrEmpty($OptInSha256)) { $null } else { $OptInSha256 })
        notCovered    = $notCovered
    }
    return $entry
}

# Writes the step result of FR-708 (schema version 1) and the fields the CLI records in
# the step (FR-709): never content, never a credential. The file is written whole (a
# temporary file, then moved), so a reader sees the old file, none, or the new one.
function Complete-AgentStep {
    param(
        [AllowNull()]$Step,
        [Parameter(Mandatory = $true)][ValidateSet('ok', 'error')][string]$Status,
        [AllowNull()][string]$EngineCategory = $null,
        [AllowNull()]$Call = $null,
        [AllowNull()]$Execution = $null,
        [AllowNull()][string]$System = $null,
        [AllowNull()][string]$Prompt = $null,
        [AllowNull()][object[]]$Parts = $null
    )

    if ($null -eq $Step -or $null -eq $Step.Context) { return }
    $meta = $null
    if ($null -ne $Call) { $meta = $Call.meta }
    $provider = $Step.Provider
    $providerType = 'ollama'
    $providerName = 'ollama'
    $location = 'local'
    if ($null -ne $provider) { $providerType = [string]$provider.type; $providerName = [string]$provider.name; $location = [string]$provider.location }
    $model = $null
    if ($null -ne $Execution) { $model = [string]$Execution.model }
    $httpStatus = $null
    if ($null -ne $Call -and $null -ne $Call.error -and $null -ne $Call.error.httpStatus) { $httpStatus = [int]$Call.error.httpStatus }
    $member = {
        param($Object, [string]$Name)
        if ($null -eq $Object -or $null -eq $Object.PSObject.Properties[$Name]) { return $null }
        return $Object.$Name
    }
    $tokensIn = & $member $meta 'inputTokens'
    $tokensOut = & $member $meta 'outputTokens'
    if ($providerType -ceq 'ollama') {
        if ($null -eq $tokensIn) { $tokensIn = & $member $meta 'promptEvalCount' }
        if ($null -eq $tokensOut) { $tokensOut = & $member $meta 'evalCount' }
    }
    $egress = $null
    if ($location -cne 'local' -and $null -ne $meta -and (& $member $meta 'modelCalled') -eq $true -and $null -ne $Execution -and $null -ne $System -and $null -ne $Prompt) {
        $egress = New-ProviderEgressEntry -Provider $provider -Model $model -System $System -Prompt $Prompt -Parts $Parts -OptInSha256 ([string](& $member $meta 'optInSha256')) -SentAtUtc $Step.StartedAt -Context $Step.Context
    }
    $Step.Watch.Stop()
    $warnings = @()
    if ($null -ne $meta -and $null -ne (& $member $meta 'warnings')) { $warnings = @($meta.warnings | ForEach-Object { [string]$_ }) }
    $result = [ordered]@{
        schemaVersion  = 1
        stage          = [string]$Step.Context.stage
        attempt        = [int]$Step.Context.attempt
        step           = [int]$Step.Context.step
        status         = $Status
        engineCategory = $(if ([string]::IsNullOrEmpty($EngineCategory)) { $null } else { $EngineCategory })
        callId         = $(if ($null -ne $meta) { [string](& $member $meta 'callId') } else { $null })
        httpStatus     = $httpStatus
        providerType   = $providerType
        provider       = $providerName
        location       = $location
        profile        = $(if ($null -ne $Execution) { [string]$Execution.profile } else { $null })
        model          = $model
        startedAtUtc   = $Step.StartedAt.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
        durationMs     = [long]$Step.Watch.ElapsedMilliseconds
        httpAttempts   = $(if ($null -ne $meta -and $null -ne (& $member $meta 'attempts')) { [int]$meta.attempts } else { 0 })
        modelCalled    = $(if ($null -ne $meta) { [bool](& $member $meta 'modelCalled') } else { $false })
        tokensIn       = $(if ($null -ne $tokensIn) { [long]$tokensIn } else { $null })
        tokensOut      = $(if ($null -ne $tokensOut) { [long]$tokensOut } else { $null })
        warnings       = $warnings
        egress         = $egress
    }
    $path = [string]$Step.Context.path
    $directory = [System.IO.Path]::GetDirectoryName($path)
    if (-not [System.IO.Directory]::Exists($directory)) { [void][System.IO.Directory]::CreateDirectory($directory) }
    $temporary = $path + '.tmp'
    [System.IO.File]::WriteAllText($temporary, ($result | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    if ([System.IO.File]::Exists($path)) { [System.IO.File]::Delete($path) }
    [System.IO.File]::Move($temporary, $path)
    $Step.Written = $true
}
