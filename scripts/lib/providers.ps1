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

# Package C (FR-716): what doctor shows of the opt-in file, without naming a target: its
# location, whether it exists, whether it parses (schemaVersion 1 and a targets array) and
# its entry count. The file is read, never written.
function Get-ProviderOptInSummary {
    param([AllowNull()][string]$ApplicationDataRoot)

    $path = Get-ProviderOptInPath -ApplicationDataRoot $ApplicationDataRoot
    $summary = [ordered]@{ path = $path; exists = $false; parses = $false; entries = $null }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return [pscustomobject]$summary }
    $summary.exists = $true
    try {
        $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString([System.IO.File]::ReadAllBytes($path))
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        $document = $text | ConvertFrom-Json
        if ($document -is [System.Management.Automation.PSCustomObject] -and $null -ne $document.PSObject.Properties['schemaVersion'] -and
            ($document.schemaVersion -is [int] -or $document.schemaVersion -is [long]) -and $document.schemaVersion -eq 1 -and
            $null -ne $document.PSObject.Properties['targets'] -and $document.targets -is [System.Array]) {
            $summary.parses = $true
            $summary.entries = @($document.targets).Count
        }
    }
    catch { $summary.parses = $false }
    return [pscustomobject]$summary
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

# Phase 8 F2 (F-1): a provider that reports far fewer input tokens than the engine's own
# estimate for the prompt probably cut it. Ollama's /v1 endpoint, for one, ignores the
# profile's contextWindow (openai-compatible sends no num_ctx) and cuts the prompt to its
# server default with HTTP 200. The ratio 0.5 is conservative: healthy text is 3.9 to 5.4
# characters per token (FR-316), so at charsPerToken 3.0 to 4.0 a whole prompt reports at
# least 0.55 of the estimate, while the live cut of package F (2050 tokens reported for an
# estimate of 7336) is 0.28.
$script:ProviderTruncationSuspectRatio = [decimal]0.5

# True when the reported input count (input + cache read + cache write tokens: Anthropic
# counts cached tokens apart) is below ProviderTruncationSuspectRatio x the estimate
# ceil(PromptChars / CharsPerToken). No count, a count of 0 or no estimate gives $false.
function Test-ProviderPromptTruncatedSuspected {
    param([AllowNull()]$Mapped, [long]$PromptChars, [AllowNull()]$CharsPerToken)

    if ($null -eq $Mapped -or $null -eq $Mapped.inputTokens -or $null -eq $CharsPerToken -or [decimal]$CharsPerToken -le 0) { return $false }
    $reported = [decimal]$Mapped.inputTokens
    foreach ($name in @('cacheReadTokens', 'cacheWriteTokens')) {
        if ($null -ne $Mapped.PSObject.Properties[$name] -and $null -ne $Mapped.$name) { $reported += [decimal]$Mapped.$name }
    }
    if ($reported -le 0) { return $false }
    $estimate = [math]::Ceiling([decimal]$PromptChars / [decimal]$CharsPerToken)
    if ($estimate -le 0) { return $false }
    return ($reported -lt $script:ProviderTruncationSuspectRatio * $estimate)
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
# Package C: spend limits and the spend ledger (FR-711)
# ---------------------------------------------------------------------------
# Only steps on a remote provider count (D-714). Before each HTTP attempt a reserve record
# is written and flushed under the telemetry lock, and only then is the attempt made;
# after it a settle record. The ledger is one append-only file per UTC day,
# logs\remote-spend\<yyyy-MM-dd>.jsonl, read only for the current UTC date; telemetry is
# never read for spend. Fail-closed: a ledger that cannot be written (or read) stops the
# run with spend_limit_exceeded. Amounts are [decimal], so a total exactly at a limit is
# not over it.

# The step of the CLI (set by Initialize-AgentStep): { Context, PriorUsd, PriorSteps }, or
# $null for a call outside a step (a direct call, a legacy script without -ResultFile).
$script:ProviderStepSpend = $null

# A USD amount for a message: at least two decimals, at most six, invariant culture.
function Format-ProviderUsd {
    param([Parameter(Mandatory = $true)][decimal]$Value)
    return $Value.ToString('0.00####', [System.Globalization.CultureInfo]::InvariantCulture)
}

# The owner's price table (D-715): <harness>\.ai\usage-report.json, read only. Returns
# { models (array), retrieved ([datetime] or $null) }; a file that is missing or does not
# parse gives no models, so every remote model is price_missing.
function Read-ProviderPriceTable {
    param([AllowNull()][string]$HarnessRoot)

    $table = [pscustomobject]@{ models = @(); retrieved = $null }
    if ([string]::IsNullOrWhiteSpace($HarnessRoot)) { return $table }
    $path = Join-Path $HarnessRoot '.ai\usage-report.json'
    if (-not [System.IO.File]::Exists($path)) { return $table }
    $parsed = $null
    try { $parsed = [System.IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding($false))).TrimStart([char]0xFEFF) | ConvertFrom-Json }
    catch { return $table }
    if ($null -eq $parsed -or $null -eq $parsed.PSObject.Properties['prices'] -or $null -eq $parsed.prices) { return $table }
    $prices = $parsed.prices
    if ($null -ne $prices.PSObject.Properties['models'] -and $null -ne $prices.models) {
        $table.models = @($prices.models | Where-Object { $null -ne $_ -and $null -ne $_.PSObject.Properties['match'] -and $_.match -is [string] })
    }
    if ($null -ne $prices.PSObject.Properties['retrieved'] -and $prices.retrieved -is [string]) {
        $day = [datetime]::MinValue
        if ([datetime]::TryParseExact([string]$prices.retrieved, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$day)) {
            $table.retrieved = $day.Date
        }
    }
    return $table
}

# The price entry of a model, with the usage report's rule (Find-PriceEntry of
# scripts\usage-report.ps1): an exact ordinal match first, then the longest prefix that
# ends in '*'. $null when none.
function Find-ProviderPrice {
    param([Parameter(Mandatory = $true)]$Table, [AllowNull()][string]$Model)

    if ([string]::IsNullOrEmpty($Model)) { return $null }
    foreach ($entry in @($Table.models)) {
        if ([string]$entry.match -ceq $Model) { return $entry }
    }
    $best = $null
    foreach ($entry in @($Table.models)) {
        $match = [string]$entry.match
        if ($match.EndsWith('*', [System.StringComparison]::Ordinal)) {
            $prefix = $match.Substring(0, $match.Length - 1)
            if ($Model.StartsWith($prefix, [System.StringComparison]::Ordinal)) {
                if ($null -eq $best -or $prefix.Length -gt (([string]$best.match).Length - 1)) { $best = $entry }
            }
        }
    }
    return $best
}

# A price field of an entry in USD per million tokens, or $null when absent or not a number.
function Get-ProviderPriceRate {
    param([AllowNull()]$Entry, [Parameter(Mandatory = $true)][string]$Name)

    if ($null -eq $Entry -or $null -eq $Entry.PSObject.Properties[$Name]) { return $null }
    $value = $Entry.$Name
    if ($value -is [int] -or $value -is [long] -or $value -is [double] -or $value -is [decimal]) { return [decimal]$value }
    return $null
}

# True when prices.retrieved is more than 30 days before the run's UTC date (D-715).
function Test-ProviderPriceTableStale {
    param([Parameter(Mandatory = $true)]$Table, [Parameter(Mandatory = $true)][datetime]$NowUtc)

    if ($null -eq $Table.retrieved) { return $false }
    return (($NowUtc.ToUniversalTime().Date - [datetime]$Table.retrieved).TotalDays -gt 30)
}

# The ledger file of a UTC day.
function Get-ProviderSpendLedgerPath {
    param([Parameter(Mandatory = $true)][string]$HarnessRoot, [Parameter(Mandatory = $true)][datetime]$NowUtc)
    return (Join-Path (Join-Path $HarnessRoot 'logs\remote-spend') ($NowUtc.ToUniversalTime().ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture) + '.jsonl'))
}

# A number of a ledger record as [decimal], or $null.
function ConvertTo-ProviderSpendAmount {
    param([AllowNull()]$Value)
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) { return [decimal]$Value }
    return $null
}

# Today's ledger (the caller holds the telemetry lock). Returns { ok; countedUsd;
# steps (the distinct run, stage, attempt and step keys of today's reserves) }. A missing
# file is an empty day; a file that cannot be read, or a line that is not a ledger
# record, gives ok $false (fail-closed). Only the file of the given UTC date is read.
function Read-ProviderSpendDay {
    param([Parameter(Mandatory = $true)][string]$Path)

    $day = [pscustomobject]@{ ok = $true; countedUsd = [decimal]0; steps = (New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)) }
    if ([System.IO.Directory]::Exists($Path)) { $day.ok = $false; return $day }
    if (-not [System.IO.File]::Exists($Path)) { return $day }
    $lines = $null
    try {
        $stream = New-Object System.IO.FileStream -ArgumentList $Path, ([System.IO.FileMode]::Open), ([System.IO.FileAccess]::Read), ([System.IO.FileShare]::ReadWrite)
        try {
            $reader = New-Object System.IO.StreamReader -ArgumentList $stream, (New-Object System.Text.UTF8Encoding($false)), $true
            try { $lines = $reader.ReadToEnd() -split "`n" } finally { $reader.Dispose() }
        }
        finally { $stream.Dispose() }
    }
    catch { $day.ok = $false; return $day }

    $reserves = New-Object 'System.Collections.Generic.Dictionary[string,decimal]' ([System.StringComparer]::Ordinal)
    $settled = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $counted = [decimal]0
    foreach ($raw in $lines) {
        $line = $raw.Trim().TrimStart([char]0xFEFF)
        if ($line.Length -eq 0) { continue }
        $record = $null
        try { $record = $line | ConvertFrom-Json } catch { $day.ok = $false; return $day }
        if ($null -eq $record -or $null -eq $record.PSObject.Properties['kind']) { $day.ok = $false; return $day }
        $stepKey = [string]$record.runId + [char]0 + [string]$record.stage + [char]0 + [string]$record.attempt + [char]0 + [string]$record.step
        $attemptKey = $stepKey + [char]0 + [string]$record.httpAttempt
        if ([string]$record.kind -ceq 'reserve') {
            $estimate = ConvertTo-ProviderSpendAmount $record.estimateUsd
            if ($null -eq $estimate) { $day.ok = $false; return $day }
            $reserves[$attemptKey] = $estimate
            [void]$day.steps.Add($stepKey)
        }
        elseif ([string]$record.kind -ceq 'settle') {
            $amount = ConvertTo-ProviderSpendAmount $record.countedUsd
            if ($null -eq $amount) { $day.ok = $false; return $day }
            $counted += $amount
            [void]$settled.Add($attemptKey)
        }
        else { $day.ok = $false; return $day }
    }
    # A reserve without a settle counts at its estimate.
    foreach ($key in $reserves.Keys) {
        if (-not $settled.Contains($key)) { $counted += $reserves[$key] }
    }
    $day.countedUsd = $counted
    return $day
}

# Appends one ledger record and flushes it to disk (the caller holds the telemetry lock).
# Returns $true when written; never throws.
function Add-ProviderSpendRecord {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)]$Record)

    try {
        $directory = [System.IO.Path]::GetDirectoryName($Path)
        if (-not [System.IO.Directory]::Exists($directory)) { [void][System.IO.Directory]::CreateDirectory($directory) }
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes((ConvertTo-Json -InputObject $Record -Compress -Depth 4) + "`n")
        $stream = New-Object System.IO.FileStream -ArgumentList $Path, ([System.IO.FileMode]::Append), ([System.IO.FileAccess]::Write), ([System.IO.FileShare]::Read)
        try {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        }
        finally { $stream.Dispose() }
        return $true
    }
    catch { return $false }
}

# The spend meter of one step (or one direct call). Inactive for a local provider. For a
# remote one: the price, the estimate of one attempt, the limits, the run's spend before
# this step, and the warnings price_table_stale and price_tier_not_modeled. A model
# without a price sets Stop (price_missing) and no attempt is made.
function New-ProviderSpendMeter {
    param(
        [Parameter(Mandatory = $true)]$Registry,
        [Parameter(Mandatory = $true)]$Provider,
        [Parameter(Mandatory = $true)]$Execution,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$System,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Prompt,
        [AllowNull()][string]$HarnessRoot,
        [AllowNull()]$NowUtc = $null,
        [AllowNull()][string]$CallId = $null
    )

    $now = [datetime]::UtcNow
    if ($null -ne $NowUtc) { $now = ([datetime]$NowUtc).ToUniversalTime() }
    $meter = [pscustomobject]@{
        Active       = ([string]$Provider.location -cne 'local')
        HarnessRoot  = $HarnessRoot
        NowUtc       = $now
        RunId        = $null
        Stage        = $null
        Attempt      = $null
        Step         = $null
        Provider     = [string]$Provider.name
        Model        = [string]$Execution.model
        Price        = $null
        EstimateUsd  = [decimal]0
        PerRunUsd    = [decimal]2.00
        PerDayUsd    = [decimal]10.00
        PerRunCalls  = 10
        PerDayCalls  = 40
        PriorUsd     = [decimal]0
        PriorSteps   = 0
        Attempts     = 0
        CountedUsd   = [decimal]0
        ReportedUsd  = $null
        CostUsd      = $null
        CostSource   = 'none'
        Warnings     = (New-Object 'System.Collections.Generic.List[string]')
        Stop         = $null
        LedgerBroken = $false
        RemainingUsd = $null
    }
    if (-not $meter.Active) { return $meter }

    if ($null -ne $Registry.PSObject.Properties['spend'] -and $null -ne $Registry.spend) {
        $spend = $Registry.spend
        if ($null -ne $spend.PSObject.Properties['perRunUsd'] -and $null -ne $spend.perRunUsd) { $meter.PerRunUsd = [decimal]$spend.perRunUsd }
        if ($null -ne $spend.PSObject.Properties['perDayUsd'] -and $null -ne $spend.perDayUsd) { $meter.PerDayUsd = [decimal]$spend.perDayUsd }
        if ($null -ne $spend.PSObject.Properties['perRunRemoteCalls'] -and $null -ne $spend.perRunRemoteCalls) { $meter.PerRunCalls = [int]$spend.perRunRemoteCalls }
        if ($null -ne $spend.PSObject.Properties['perDayRemoteCalls'] -and $null -ne $spend.perDayRemoteCalls) { $meter.PerDayCalls = [int]$spend.perDayRemoteCalls }
    }
    $stepSpend = $script:ProviderStepSpend
    if ($null -ne $stepSpend -and $null -ne $stepSpend.Context) {
        $meter.RunId = [string]$stepSpend.Context.runId
        $meter.Stage = [string]$stepSpend.Context.stage
        $meter.Attempt = [int]$stepSpend.Context.attempt
        $meter.Step = [int]$stepSpend.Context.step
        $meter.PriorUsd = [decimal]$stepSpend.PriorUsd
        $meter.PriorSteps = [int]$stepSpend.PriorSteps
    }
    if ([string]::IsNullOrEmpty($meter.RunId)) {
        $meter.RunId = [string]$env:AI_HARNESS_RUN_ID
        if ([string]::IsNullOrEmpty($meter.RunId)) { $meter.RunId = $CallId }
    }

    $table = Read-ProviderPriceTable -HarnessRoot $HarnessRoot
    if (Test-ProviderPriceTableStale -Table $table -NowUtc $now) { $meter.Warnings.Add('price_table_stale') }
    $meter.Price = Find-ProviderPrice -Table $table -Model $meter.Model
    $inputRate = Get-ProviderPriceRate -Entry $meter.Price -Name 'input'
    $outputRate = Get-ProviderPriceRate -Entry $meter.Price -Name 'output'
    if ($null -eq $meter.Price -or $null -eq $inputRate -or $null -eq $outputRate) {
        $meter.Price = $null
        $meter.Stop = [pscustomobject][ordered]@{ kind = $null; detail = 'price_missing'; message = ('price_missing: the model ' + $meter.Model + ' has no price in .ai\usage-report.json') }
        return $meter
    }

    # The estimate of one attempt (FR-711 item 4): the estimated input tokens (XR-03, with
    # the profile's charsPerToken) x input + reservedOutputTokens x output.
    $chars = $Registry.defaults.charsPerToken
    $profileMember = $null
    if ($null -ne $Execution.PSObject.Properties['parametersFrom'] -and -not [string]::IsNullOrWhiteSpace([string]$Execution.parametersFrom)) { $profileMember = $Registry.profiles.PSObject.Properties[[string]$Execution.parametersFrom] }
    if ($null -ne $profileMember -and $null -ne $profileMember.Value.PSObject.Properties['charsPerToken'] -and $null -ne $profileMember.Value.charsPerToken) { $chars = $profileMember.Value.charsPerToken }
    $estTokens = [math]::Ceiling([decimal]($System.Length + $Prompt.Length) / [decimal]$chars)
    $reserved = [decimal]0
    if ($null -ne $Execution.PSObject.Properties['reservedOutputTokens'] -and $null -ne $Execution.reservedOutputTokens) { $reserved = [decimal]$Execution.reservedOutputTokens }
    $meter.EstimateUsd = ($estTokens * $inputRate + $reserved * $outputRate) / [decimal]1000000
    if ($null -ne $meter.Price.PSObject.Properties['modeledUpToTokens'] -and $null -ne $meter.Price.modeledUpToTokens) {
        $modeled = ConvertTo-ProviderSpendAmount $meter.Price.modeledUpToTokens
        if ($null -ne $modeled -and $estTokens -gt $modeled) { $meter.Warnings.Add('price_tier_not_modeled') }
    }
    return $meter
}

# The check and the reserve record before one HTTP attempt (FR-711 items 4 and 5).
# Returns $true when the attempt may be made; else sets Meter.Stop. Under the telemetry
# lock: today's ledger is read, the limits are checked, the reserve is written.
# -CheckOnly: the check of the next attempt without a reserve (no attempt follows it).
function Request-ProviderSpendAttempt {
    param([Parameter(Mandatory = $true)]$Meter, [switch]$CheckOnly)

    if (-not $Meter.Active) { return $true }
    if ($null -ne $Meter.Stop) { return $false }
    $httpAttempt = $Meter.Attempts + 1
    $unwritable = {
        $Meter.LedgerBroken = $true
        $Meter.Stop = [pscustomobject][ordered]@{ kind = $null; detail = 'ledger_unwritable'; message = 'ledger_unwritable: the spend ledger logs\remote-spend cannot be written; no remote attempt is made' }
    }
    if ([string]::IsNullOrWhiteSpace($Meter.HarnessRoot)) { & $unwritable; return $false }
    $path = Get-ProviderSpendLedgerPath -HarnessRoot $Meter.HarnessRoot -NowUtc $Meter.NowUtc
    $lock = Enter-HarnessTelemetryLock -LogDir (Join-Path $Meter.HarnessRoot 'logs')
    try {
        if (-not $lock.Acquired) { & $unwritable; return $false }
        $day = Read-ProviderSpendDay -Path $path
        if (-not $day.ok) {
            $Meter.LedgerBroken = $true
            $Meter.Stop = [pscustomobject][ordered]@{ kind = $null; detail = 'ledger_unreadable'; message = ('ledger_unreadable: the spend ledger ' + [System.IO.Path]::GetFileName($path) + ' cannot be read; no remote attempt is made') }
            return $false
        }
        $runTotal = $Meter.PriorUsd + $Meter.CountedUsd
        $estimate = $Meter.EstimateUsd
        $stop = $null
        if ($runTotal + $estimate -gt $Meter.PerRunUsd) {
            $stop = [pscustomobject][ordered]@{ kind = 'run'; detail = $null; message = ('run spend limit ' + (Format-ProviderUsd $Meter.PerRunUsd) + ' USD; counted ' + (Format-ProviderUsd $runTotal) + ' USD; next attempt needs about ' + (Format-ProviderUsd $estimate) + ' USD') }
        }
        elseif ($day.countedUsd + $estimate -gt $Meter.PerDayUsd) {
            $stop = [pscustomobject][ordered]@{ kind = 'day'; detail = $null; message = ('day spend limit ' + (Format-ProviderUsd $Meter.PerDayUsd) + ' USD; counted ' + (Format-ProviderUsd $day.countedUsd) + ' USD; next attempt needs about ' + (Format-ProviderUsd $estimate) + ' USD') }
        }
        elseif ($httpAttempt -eq 1) {
            # The call limits count steps (D-714): the first attempt of a step only.
            $ownKey = [string]$Meter.RunId + [char]0 + [string]$Meter.Stage + [char]0 + [string]$Meter.Attempt + [char]0 + [string]$Meter.Step
            $daySteps = $day.steps.Count
            if ($day.steps.Contains($ownKey)) { $daySteps-- }
            if ($Meter.PriorSteps + 1 -gt $Meter.PerRunCalls) {
                $stop = [pscustomobject][ordered]@{ kind = 'run'; detail = $null; message = ('run remote call limit ' + $Meter.PerRunCalls + ' steps; counted ' + $Meter.PriorSteps + ' steps') }
            }
            elseif ($daySteps + 1 -gt $Meter.PerDayCalls) {
                $stop = [pscustomobject][ordered]@{ kind = 'day'; detail = $null; message = ('day remote call limit ' + $Meter.PerDayCalls + ' steps; counted ' + $daySteps + ' steps') }
            }
        }
        if ($null -ne $stop) { $Meter.Stop = $stop; return $false }
        # Package D (FR-705): the smaller of the run and day amounts left before this
        # attempt, the claude-cli --max-budget-usd backstop.
        $Meter.RemainingUsd = [math]::Min($Meter.PerRunUsd - $runTotal, $Meter.PerDayUsd - $day.countedUsd)
        if ($CheckOnly) { return $true }

        $reserve = [ordered]@{
            schemaVersion = 1
            kind          = 'reserve'
            runId         = $Meter.RunId
            stage         = $Meter.Stage
            attempt       = $Meter.Attempt
            step          = $Meter.Step
            httpAttempt   = $httpAttempt
            provider      = $Meter.Provider
            model         = $Meter.Model
            estimateUsd   = $estimate
            atUtc         = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
        }
        if (-not (Add-ProviderSpendRecord -Path $path -Record $reserve)) { & $unwritable; return $false }
        $Meter.Attempts = $httpAttempt
        return $true
    }
    finally { Exit-HarnessTelemetryLock -State $lock }
}

# The settle record after one HTTP attempt (FR-711 item 5). -Usage: the token counts of
# the response ({ inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens }) or
# $null; -ReportedUsd: a provider-reported cost or $null. countedUsd is the reported cost,
# else tokens x prices, else the estimate. A settle that cannot be written keeps the
# reservation counted and stops the run (ledger_unwritable). Adds spend_overrun when a
# total now passes a limit (FR-711 item 7).
function Complete-ProviderSpendAttempt {
    param([Parameter(Mandatory = $true)]$Meter, [AllowNull()]$Usage = $null, [AllowNull()]$ReportedUsd = $null)

    if (-not $Meter.Active -or $Meter.Attempts -lt 1) { return }
    $counted = $Meter.EstimateUsd
    $source = 'estimate'
    $reported = ConvertTo-ProviderSpendAmount $ReportedUsd
    if ($null -ne $reported) {
        $counted = $reported
        $source = 'provider-reported'
        if ($null -eq $Meter.ReportedUsd) { $Meter.ReportedUsd = [decimal]0 }
        $Meter.ReportedUsd += $reported
    }
    elseif ($null -ne $Usage -and ($null -ne $Usage.inputTokens -or $null -ne $Usage.outputTokens)) {
        $inputRate = Get-ProviderPriceRate -Entry $Meter.Price -Name 'input'
        $outputRate = Get-ProviderPriceRate -Entry $Meter.Price -Name 'output'
        $readRate = Get-ProviderPriceRate -Entry $Meter.Price -Name 'cache_read'
        if ($null -eq $readRate) { $readRate = $inputRate }
        $writeRate = Get-ProviderPriceRate -Entry $Meter.Price -Name 'cache_write_5m'
        if ($null -eq $writeRate) { $writeRate = $inputRate }
        $tokens = {
            param($Value)
            if ($null -eq $Value) { return [decimal]0 }
            return [decimal]$Value
        }
        $counted = ((& $tokens $Usage.inputTokens) * $inputRate + (& $tokens $Usage.outputTokens) * $outputRate +
            (& $tokens $Usage.cacheReadTokens) * $readRate + (& $tokens $Usage.cacheWriteTokens) * $writeRate) / [decimal]1000000
        $source = 'price-table'
    }
    $Meter.CountedUsd += $counted
    if ($source -cne 'estimate') {
        if ($null -eq $Meter.CostUsd) { $Meter.CostUsd = [decimal]0 }
        $Meter.CostUsd += $counted
        if ($Meter.CostSource -cne 'provider-reported') { $Meter.CostSource = $source }
    }

    $path = Get-ProviderSpendLedgerPath -HarnessRoot $Meter.HarnessRoot -NowUtc $Meter.NowUtc
    $settle = [ordered]@{
        kind        = 'settle'
        runId       = $Meter.RunId
        stage       = $Meter.Stage
        attempt     = $Meter.Attempt
        step        = $Meter.Step
        httpAttempt = $Meter.Attempts
        countedUsd  = $counted
        reportedUsd = $(if ($null -ne $reported) { $reported } else { $null })
        costSource  = $source
        atUtc       = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    $written = $false
    $dayTotal = $null
    $lock = Enter-HarnessTelemetryLock -LogDir (Join-Path $Meter.HarnessRoot 'logs')
    try {
        if ($lock.Acquired) {
            $written = Add-ProviderSpendRecord -Path $path -Record $settle
            if ($written) {
                $day = Read-ProviderSpendDay -Path $path
                if ($day.ok) { $dayTotal = $day.countedUsd }
            }
        }
    }
    finally { Exit-HarnessTelemetryLock -State $lock }
    if (-not $written) {
        # The reservation stays counted (it has no settle) and no further remote attempt
        # is made in the run.
        $Meter.CountedUsd += ($Meter.EstimateUsd - $counted)
        $Meter.LedgerBroken = $true
        $Meter.Stop = [pscustomobject][ordered]@{ kind = $null; detail = 'ledger_unwritable'; message = 'ledger_unwritable: the settle record of the spend ledger logs\remote-spend cannot be written; no further remote attempt is made' }
        return
    }
    $over = ($Meter.PriorUsd + $Meter.CountedUsd -gt $Meter.PerRunUsd) -or ($null -ne $dayTotal -and $dayTotal -gt $Meter.PerDayUsd)
    if ($over -and -not $Meter.Warnings.Contains('spend_overrun')) { $Meter.Warnings.Add('spend_overrun') }
}

# The spend part of a call's meta and of the step result (FR-709, FR-711): what this step
# counted, the cost and its source, and the stop (or $null).
function Get-ProviderSpendSummary {
    param([AllowNull()]$Meter, [AllowNull()][string]$Location = 'local')

    if ($null -eq $Meter -or -not $Meter.Active) {
        # A local step costs 0 (D-714); a remote step that never reached the meter (an
        # opt-in, credential or budget refusal) has no known cost.
        $cost = $null
        if ($Location -ceq 'local' -or [string]::IsNullOrEmpty($Location)) { $cost = 0 }
        return [pscustomobject][ordered]@{ countedUsd = 0; reportedUsd = $null; costUsd = $cost; costSource = 'none'; attempts = 0; stop = $null }
    }
    return [pscustomobject][ordered]@{
        countedUsd  = [double]$Meter.CountedUsd
        reportedUsd = $(if ($null -ne $Meter.ReportedUsd) { [double]$Meter.ReportedUsd } else { $null })
        costUsd     = $(if ($null -ne $Meter.CostUsd) { [double]$Meter.CostUsd } else { $null })
        costSource  = [string]$Meter.CostSource
        attempts    = [int]$Meter.Attempts
        stop        = $Meter.Stop
    }
}

# ---------------------------------------------------------------------------
# The claude-cli provider (FR-705, package D): one call is one claude.exe process with a
# fixed argument vector, a throwaway call folder outside every repository, a fixed
# settings literal and a controlled environment. Nothing the process returns is run.
# ---------------------------------------------------------------------------

# The settings literal of FR-705 (F-02, D-701): a constant; no config value and no model
# text enters it.
$script:ProviderCliSettingsLiteral = '{"disableAllHooks":true,"autoMemoryEnabled":false,"claudeMdExcludes":["**/CLAUDE.md","**/CLAUDE.local.md"]}'
# The model id rule of FR-705: the only config value that reaches the command line.
$script:ProviderCliModelPattern = '\A[A-Za-z0-9._:-]{1,100}\z'
# The documented stdin cap (DOC-01, A-701): a larger prompt is refused before the start.
$script:ProviderCliStdinCapBytes = 10000000
# The two variables the runner always sets to 1 (D-701, F-24).
$script:ProviderCliFixedEnvironment = @('CLAUDE_CODE_DISABLE_AUTO_MEMORY', 'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC')
# The run id of the call folder and of runs\<id>\cli\ (the status rule of cli.ps1).
$script:ProviderCliRunIdPattern = '\A[A-Za-z0-9][A-Za-z0-9._-]{0,68}\z'
# How long the runner waits for the tree to end after taskkill.exe, then after Kill().
$script:ProviderCliKillWaitMs = 5000

# The command of a claude-cli provider resolved to a file, without starting it (FR-705,
# F-15; also doctor, FR-716). An absolute path as is; 'claude' through PATH, each folder in
# order, each PATHEXT extension in order (applications only). Returns { path, isExe,
# detail }: detail command_not_found, or command_not_exe for a .cmd, .bat, .ps1 or any other
# file that is not a .exe.
function Resolve-ProviderCliCommand {
    param([AllowNull()][string]$Command)

    $name = $Command
    if ([string]::IsNullOrWhiteSpace($name)) { $name = 'claude' }
    $path = $null
    if ($name -ceq 'claude') {
        $extensions = @(([string]$env:PATHEXT).Split(';') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($extensions.Count -eq 0) { $extensions = @('.COM', '.EXE', '.BAT', '.CMD') }
        :search foreach ($folder in ([string]$env:Path).Split(';')) {
            if ([string]::IsNullOrWhiteSpace($folder)) { continue }
            $folderPath = $folder.Trim().Trim('"')
            if (-not [System.IO.Path]::IsPathRooted($folderPath)) { continue }
            foreach ($extension in $extensions) {
                $candidate = $null
                try { $candidate = [System.IO.Path]::Combine($folderPath, 'claude' + $extension.Trim()) } catch { $candidate = $null }
                if ($null -ne $candidate -and [System.IO.File]::Exists($candidate)) { $path = $candidate; break search }
            }
        }
    }
    elseif ([System.IO.File]::Exists($name)) { $path = $name }

    if ($null -eq $path) { return [pscustomobject][ordered]@{ path = $null; isExe = $false; detail = 'command_not_found' } }
    $isExe = [string]::Equals([System.IO.Path]::GetExtension($path), '.exe', [System.StringComparison]::OrdinalIgnoreCase)
    return [pscustomobject][ordered]@{ path = $path; isExe = $isExe; detail = $(if ($isExe) { $null } else { 'command_not_exe' }) }
}

# The call folder <LocalApplicationData>\ai-harness\cli\<runId>\<callId>\ (F-01): it must
# lie outside the harness root and the target root, with no .git above it. Returns
# { path, allowed }. -LocalApplicationDataRoot is a test seam.
function Get-ProviderCliCallFolder {
    param(
        [Parameter(Mandatory = $true)][string]$RunId,
        [Parameter(Mandatory = $true)][string]$CallId,
        [AllowNull()][string]$HarnessRoot,
        [AllowNull()][string]$TargetRoot,
        [AllowNull()][string]$LocalApplicationDataRoot
    )

    $base = $LocalApplicationDataRoot
    if ([string]::IsNullOrWhiteSpace($base)) { $base = [Environment]::GetFolderPath('LocalApplicationData') }
    $path = $null
    if (-not [string]::IsNullOrWhiteSpace($base)) { $path = ConvertTo-ProviderRootKey -Path ([System.IO.Path]::Combine($base, 'ai-harness', 'cli', $RunId, $CallId)) }
    if ($null -eq $path) { return [pscustomobject]@{ path = $null; allowed = $false } }
    $allowed = -not (Test-ProviderPathInside -Path $path -Root $HarnessRoot) -and
        -not (Test-ProviderPathInside -Path $path -Root $TargetRoot) -and
        -not (Test-ProviderGitAncestor -Directory $path)
    return [pscustomobject]@{ path = $path; allowed = $allowed }
}

# The --max-budget-usd value: fixed notation, invariant culture, cut (not rounded up) to
# six decimals (D-725).
function Format-ProviderCliBudget {
    param([Parameter(Mandatory = $true)][decimal]$Value)
    if ($Value -lt 0) { $Value = [decimal]0 }
    $cut = [decimal]::Floor($Value * [decimal]1000000) / [decimal]1000000
    return $cut.ToString('0.00####', [System.Globalization.CultureInfo]::InvariantCulture)
}

# The argument vector of FR-705, fixed and in this order. Only the model id (checked
# against the pattern), the system prompt file path (in the call folder) and the budget
# (a number) vary.
function New-ProviderCliArguments {
    param(
        [Parameter(Mandatory = $true)][string]$Model,
        [Parameter(Mandatory = $true)][string]$SystemPromptFile,
        [Parameter(Mandatory = $true)][string]$MaxBudgetUsd
    )

    return [string[]]@(
        '-p',
        '--output-format', 'json',
        '--model', $Model,
        '--system-prompt-file', $SystemPromptFile,
        '--settings', $script:ProviderCliSettingsLiteral,
        '--tools', '',
        '--disallowedTools', 'mcp__*',
        '--strict-mcp-config',
        '--disable-slash-commands',
        '--permission-mode', 'dontAsk',
        '--max-turns', '1',
        '--no-session-persistence',
        '--max-budget-usd', $MaxBudgetUsd
    )
}

# One argument quoted by the rules of CommandLineToArgvW and the Microsoft C runtime: an
# empty or blank argument, or one with a quote, becomes "..."; backslashes before a quote
# (and before the closing quote) are doubled; a quote is escaped as \".
function ConvertTo-ProviderCliQuotedArgument {
    param([AllowEmptyString()][string]$Argument)

    if ($Argument.Length -gt 0 -and $Argument.IndexOfAny([char[]]@(' ', "`t", "`n", [char]0x0B, '"')) -lt 0) { return $Argument }
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('"')
    $slashes = 0
    foreach ($character in $Argument.ToCharArray()) {
        if ($character -eq '\') { $slashes++; continue }
        if ($character -eq '"') {
            [void]$builder.Append('\', 2 * $slashes + 1)
            [void]$builder.Append('"')
        }
        else {
            if ($slashes -gt 0) { [void]$builder.Append('\', $slashes) }
            [void]$builder.Append($character)
        }
        $slashes = 0
    }
    if ($slashes -gt 0) { [void]$builder.Append('\', 2 * $slashes) }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function ConvertTo-ProviderCliCommandLine {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)
    return ((@($Arguments) | ForEach-Object { ConvertTo-ProviderCliQuotedArgument -Argument ([string]$_) }) -join ' ')
}

# The environment changes of FR-705 over a copy of the harness environment: an ordered map
# of name -> value, where $null removes the variable. ANTHROPIC_API_KEY is removed unless
# useApiKey is true (then it is the value of apiKeyEnv); every variable named by any
# registry provider's apiKeyEnv (-KeyVariables) is removed too (D-726), so the child never
# sees another provider's key; the two CLAUDE_CODE_* variables are set to 1. No other
# config value enters the environment.
function Get-ProviderCliEnvironmentChanges {
    param([Parameter(Mandatory = $true)]$Provider, [AllowNull()][string]$Secret, [AllowNull()][AllowEmptyCollection()][string[]]$KeyVariables = @())

    $changes = [ordered]@{}
    $useApiKey = ($null -ne $Provider.PSObject.Properties['useApiKey'] -and $Provider.useApiKey -eq $true)
    if ($useApiKey) { $changes['ANTHROPIC_API_KEY'] = $Secret } else { $changes['ANTHROPIC_API_KEY'] = $null }
    foreach ($name in @($KeyVariables)) {
        if ([string]::IsNullOrWhiteSpace([string]$name)) { continue }
        # D-726: the one exception is ANTHROPIC_API_KEY, already decided above.
        if ([string]::Equals([string]$name, 'ANTHROPIC_API_KEY', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($changes.Contains([string]$name)) { continue }
        $changes[[string]$name] = $null
    }
    foreach ($name in $script:ProviderCliFixedEnvironment) { $changes[$name] = '1' }
    return $changes
}

# D-726: the apiKeyEnv names of every provider of the registry (the implicit ollama
# provider has none).
function Get-ProviderKeyVariables {
    param([AllowNull()]$Registry)
    $names = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $Registry -or $null -eq $Registry.PSObject.Properties['providers'] -or $null -eq $Registry.providers) { return [string[]]@() }
    foreach ($member in @($Registry.providers.PSObject.Properties)) {
        $p = $member.Value
        if ($null -eq $p -or $null -eq $p.PSObject.Properties['apiKeyEnv']) { continue }
        $name = [string]$p.apiKeyEnv
        if (-not [string]::IsNullOrWhiteSpace($name) -and -not $names.Contains($name)) { $names.Add($name) }
    }
    return [string[]]$names.ToArray()
}

# The one function of this file that starts an operating-system process (NFR-703): the
# claude.exe of a call, or taskkill.exe with a numeric process id. Tests replace it with a
# tripwire. Returns a handle { Id, Process, StdinTask, StdoutTask, StderrTask }.
function Start-ProviderCliOsProcess {
    param([Parameter(Mandatory = $true)][hashtable]$Spec)

    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = [string]$Spec.FilePath
    $info.Arguments = [string]$Spec.CommandLine
    if (-not [string]::IsNullOrEmpty([string]$Spec.WorkingDirectory)) { $info.WorkingDirectory = [string]$Spec.WorkingDirectory }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $info.StandardErrorEncoding = New-Object System.Text.UTF8Encoding($false)
    if ($null -ne $Spec.Environment) {
        foreach ($name in @($Spec.Environment.Keys)) {
            if ($null -eq $Spec.Environment[$name]) { if ($info.EnvironmentVariables.ContainsKey($name)) { $info.EnvironmentVariables.Remove($name) } }
            else { $info.EnvironmentVariables[$name] = [string]$Spec.Environment[$name] }
        }
    }
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $info
    # .NET Framework writes the preamble of Console.InputEncoding to the child's stdin when
    # it creates the writer: a BOM-free UTF-8 encoding is set for the start only.
    $savedInput = $null
    try { $savedInput = [Console]::InputEncoding; [Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { $savedInput = $null }
    try { [void]$process.Start() }
    finally { if ($null -ne $savedInput) { try { [Console]::InputEncoding = $savedInput } catch { $null = $_ } } }
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    $bytes = [byte[]]@()
    if ($null -ne $Spec.StdinBytes) { $bytes = [byte[]]$Spec.StdinBytes }
    $stdin = $process.StandardInput.BaseStream.WriteAsync($bytes, 0, $bytes.Length)
    return [pscustomobject]@{ Id = [int]$process.Id; Process = $process; StdinTask = $stdin; StdoutTask = $stdout; StderrTask = $stderr }
}

# The default process host of the runner: the real process (Start-ProviderCliOsProcess) and
# its operations. A test passes its own host with the same members (NFR-705).
function New-ProviderCliProcessHost {
    return [pscustomobject]@{
        Start       = { param([hashtable]$Spec) Start-ProviderCliOsProcess -Spec $Spec }
        WaitStdin   = {
            param($Handle, [int]$Milliseconds)
            # A child that exits without reading stdin faults the write: the exit wait decides.
            $written = $true
            try { $written = $Handle.StdinTask.Wait($Milliseconds) } catch { $written = $true }
            if ($written) { try { $Handle.Process.StandardInput.Close() } catch { $null = $_ } }
            return $written
        }
        WaitExit    = { param($Handle, [int]$Milliseconds) return $Handle.Process.WaitForExit($Milliseconds) }
        HasExited   = { param($Handle) return $Handle.Process.HasExited }
        Kill        = { param($Handle) $Handle.Process.Kill() }
        ExitCode    = { param($Handle) return [int]$Handle.Process.ExitCode }
        ReadOutput  = {
            param($Handle, [int]$Milliseconds)
            $out = ''; $err = ''
            if ($Handle.StdoutTask.Wait($Milliseconds)) { $out = [string]$Handle.StdoutTask.Result }
            if ($Handle.StderrTask.Wait($Milliseconds)) { $err = [string]$Handle.StderrTask.Result }
            return [pscustomobject]@{ stdout = $out; stderr = $err }
        }
        TaskKill    = {
            param([int]$ProcessId)
            $taskkill = [System.IO.Path]::Combine([Environment]::GetFolderPath('Windows'), 'System32', 'taskkill.exe')
            $killer = Start-ProviderCliOsProcess -Spec @{ FilePath = $taskkill; CommandLine = ('/PID ' + $ProcessId.ToString([System.Globalization.CultureInfo]::InvariantCulture) + ' /T /F'); WorkingDirectory = $null; Environment = $null; StdinBytes = [byte[]]@() }
            [void]$killer.Process.WaitForExit(10000)
        }
        Dispose     = { param($Handle) if ($null -ne $Handle.Process) { $Handle.Process.Dispose() } }
    }
}

# One process with the deadline of the profile's timeoutSec: stdin is written (async) and
# closed, the process waited for; past the deadline the tree is ended with
# taskkill.exe /PID <n> /T /F, then Kill() on the root if it still runs (DOC-04). Returns
# { started, startError, timedOut, exitCode, stdout, stderr, durationMs }.
function Invoke-ProviderCliProcess {
    param([Parameter(Mandatory = $true)]$ProcessHost, [Parameter(Mandatory = $true)][hashtable]$Spec, [Parameter(Mandatory = $true)][int]$TimeoutSec)

    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $result = [ordered]@{ started = $false; startError = $null; timedOut = $false; exitCode = $null; stdout = ''; stderr = ''; durationMs = 0 }
    $handle = $null
    try { $handle = & $ProcessHost.Start $Spec }
    catch { $result.startError = $_.Exception.GetType().FullName; $handle = $null }
    if ($null -eq $handle) {
        $watch.Stop(); $result.durationMs = [long]$watch.ElapsedMilliseconds
        return [pscustomobject]$result
    }
    $result.started = $true
    try {
        $deadlineMs = [long]$TimeoutSec * 1000
        $remaining = { [int][math]::Max(0, [math]::Min([long][int]::MaxValue, $deadlineMs - $watch.ElapsedMilliseconds)) }
        $finished = [bool](& $ProcessHost.WaitStdin $handle (& $remaining))
        if ($finished) { $finished = [bool](& $ProcessHost.WaitExit $handle (& $remaining)) }
        if (-not $finished) {
            $result.timedOut = $true
            try { & $ProcessHost.TaskKill ([int]$handle.Id) } catch { $null = $_ }
            $ended = $false
            try { $ended = [bool](& $ProcessHost.WaitExit $handle $script:ProviderCliKillWaitMs) } catch { $ended = $false }
            if (-not $ended) {
                try { if (-not [bool](& $ProcessHost.HasExited $handle)) { & $ProcessHost.Kill $handle } } catch { $null = $_ }
                try { $null = & $ProcessHost.WaitExit $handle $script:ProviderCliKillWaitMs } catch { $null = $_ }
            }
        }
        else {
            $result.exitCode = [int](& $ProcessHost.ExitCode $handle)
        }
        $output = & $ProcessHost.ReadOutput $handle $script:ProviderCliKillWaitMs
        if ($null -ne $output) { $result.stdout = [string]$output.stdout; $result.stderr = [string]$output.stderr }
    }
    finally {
        try { & $ProcessHost.Dispose $handle } catch { $null = $_ }
        $watch.Stop()
        $result.durationMs = [long]$watch.ElapsedMilliseconds
    }
    return [pscustomobject]$result
}

# The stdout of a claude-cli call mapped to the engine (FR-705 Output, FR-702 table):
# { ok, text, isError, reason, costUsd, inputTokens, outputTokens, cacheReadTokens,
# cacheWriteTokens }. ok only for exit 0, one JSON object, a string result and is_error not
# true. Nothing in it is run.
function ConvertFrom-ProviderCliOutput {
    param([AllowNull()]$ExitCode, [AllowNull()][string]$Stdout)

    $mapped = [ordered]@{ ok = $false; text = ''; reason = $null; costUsd = $null; inputTokens = $null; outputTokens = $null; cacheReadTokens = $null; cacheWriteTokens = $null }
    $json = $null
    if (-not [string]::IsNullOrWhiteSpace($Stdout)) {
        try { $json = $Stdout | ConvertFrom-Json } catch { $json = $null }
    }
    if ($null -ne $json -and $json -isnot [System.Management.Automation.PSCustomObject]) { $json = $null }
    if ($null -ne $json) {
        $cost = Get-ProviderMember $json 'total_cost_usd'
        if ($cost -is [int] -or $cost -is [long] -or $cost -is [decimal] -or $cost -is [double]) { if ([double]$cost -ge 0) { $mapped.costUsd = [decimal]$cost } }
        $usage = Get-ProviderMember $json 'usage'
        $mapped.inputTokens = ConvertTo-ProviderCount (Get-ProviderMember $usage 'input_tokens')
        $mapped.outputTokens = ConvertTo-ProviderCount (Get-ProviderMember $usage 'output_tokens')
        $mapped.cacheReadTokens = ConvertTo-ProviderCount (Get-ProviderMember $usage 'cache_read_input_tokens')
        $mapped.cacheWriteTokens = ConvertTo-ProviderCount (Get-ProviderMember $usage 'cache_creation_input_tokens')
    }
    $result = $null
    if ($null -ne $json) { $result = Get-ProviderMember $json 'result' }
    if ($null -eq $ExitCode -or [int]$ExitCode -ne 0) { $mapped.reason = 'exit_code' }
    elseif ($null -eq $json) { $mapped.reason = 'stdout_not_json' }
    elseif ((Get-ProviderMember $json 'is_error') -eq $true) { $mapped.reason = 'is_error' }
    elseif ($result -isnot [string]) { $mapped.reason = 'result_missing' }
    else { $mapped.ok = $true; $mapped.text = $result }
    return [pscustomobject]$mapped
}

# The record of one call (FR-705): runs\<id>\cli\<callId>.json {argv, exitCode,
# durationMs, callFolder, stdoutSha256, stderrHead} and the redacted stdout in
# <callId>.stdout.json. No credential: the argv holds none, stdout and stderr are redacted
# before they are kept. Returns $true when both files were written.
function Write-ProviderCliCallRecord {
    param(
        [Parameter(Mandatory = $true)][string]$RunFolder,
        [Parameter(Mandatory = $true)][string]$CallId,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments,
        [AllowNull()]$ExitCode,
        [long]$DurationMs,
        [AllowNull()][string]$CallFolder,
        [AllowNull()][AllowEmptyString()][string]$Stdout,
        [AllowNull()][AllowEmptyString()][string]$Stderr,
        [AllowNull()][string]$Secret
    )

    $redactedStdout = Protect-ProviderText -Text ([string]$Stdout) -Secret $Secret
    $record = [ordered]@{
        argv         = @($Arguments)
        exitCode     = $(if ($null -ne $ExitCode) { [int]$ExitCode } else { $null })
        durationMs   = $DurationMs
        callFolder   = $CallFolder
        stdoutSha256 = (Get-ProviderTextSha256 -Text ([string]$Stdout))
        stderrHead   = (Get-ProviderDetailText -Text ([string]$Stderr) -Secret $Secret)
    }
    $encoding = New-Object System.Text.UTF8Encoding($false)
    try {
        $folder = [System.IO.Path]::Combine($RunFolder, 'cli')
        [void][System.IO.Directory]::CreateDirectory($folder)
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($folder, $CallId + '.json'), (ConvertTo-Json -InputObject $record -Depth 4), $encoding)
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($folder, $CallId + '.stdout.json'), $redactedStdout, $encoding)
        return $true
    }
    catch { return $false }
}

# One claude-cli call (FR-705) after the opt-in, the credential and the price: the run
# folder and the call folder are checked, the folder is made with the system prompt file
# only, the spend reserve is written (FR-711), the process runs, the record is written, the
# folder is deleted whatever the outcome, and the attempt is settled with the reported cost
# when there is one. Returns { attempts, modelCalled, isolation, warnings, failure
# ({category, detail} or $null), mapped (the FR-702 mapping of a success) }.
function Invoke-ProviderCliCall {
    param(
        [Parameter(Mandatory = $true)]$Provider,
        [Parameter(Mandatory = $true)][string]$Command,
        [Parameter(Mandatory = $true)][string]$Model,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$System,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Prompt,
        [AllowNull()][string]$Secret,
        [Parameter(Mandatory = $true)]$Meter,
        [Parameter(Mandatory = $true)][string]$CallId,
        [AllowNull()][string]$HarnessRoot,
        [AllowNull()][string]$TargetRoot,
        [AllowNull()][string]$LocalApplicationDataRoot,
        [int]$TimeoutSec = 600,
        [AllowNull()]$ProcessHost = $null,
        [bool]$StripThinking = $true,
        [AllowNull()][AllowEmptyCollection()][string[]]$KeyVariables = @()
    )

    $outcome = [ordered]@{ attempts = 0; modelCalled = $false; isolation = $null; warnings = @(); failure = $null; mapped = $null }
    $warnings = New-Object 'System.Collections.Generic.List[string]'
    $fail = {
        param($Category, $Detail)
        $outcome.failure = [pscustomobject]@{ category = $Category; detail = $Detail }
        $outcome.warnings = $warnings.ToArray()
        return [pscustomobject]$outcome
    }

    # The run folder of the call record: the step's run, else the CLI's run id.
    $runId = $null
    if ($null -ne $script:ProviderStepSpend -and $null -ne $script:ProviderStepSpend.Context) { $runId = [string]$script:ProviderStepSpend.Context.runId }
    if ([string]::IsNullOrEmpty($runId)) { $runId = [string]$env:AI_HARNESS_RUN_ID }
    if ([string]::IsNullOrWhiteSpace($HarnessRoot) -or $runId -cnotmatch $script:ProviderCliRunIdPattern) { return (& $fail 'provider_unavailable' 'run_folder_unknown') }
    $runFolder = [System.IO.Path]::Combine($HarnessRoot, 'runs', $runId)

    $folder = Get-ProviderCliCallFolder -RunId $runId -CallId $CallId -HarnessRoot $HarnessRoot -TargetRoot $TargetRoot -LocalApplicationDataRoot $LocalApplicationDataRoot
    if (-not $folder.allowed) { return (& $fail 'provider_unavailable' 'call_folder_in_repository') }
    $encoding = New-Object System.Text.UTF8Encoding($false)
    $systemFile = [System.IO.Path]::Combine($folder.path, 'system-prompt.txt')
    $environment = Get-ProviderCliEnvironmentChanges -Provider $Provider -Secret $Secret -KeyVariables $KeyVariables
    $envSet = @($environment.Keys | Where-Object { $null -ne $environment[$_] } | ForEach-Object { [string]$_ })
    $host_ = $ProcessHost
    if ($null -eq $host_) { $host_ = New-ProviderCliProcessHost }

    $run = $null
    $arguments = [string[]]@()
    $created = $false
    try {
        # A new empty folder that holds only the system prompt file.
        if ([System.IO.Directory]::Exists($folder.path)) { return (& $fail 'provider_unavailable' 'call_folder_in_repository') }
        try {
            [void][System.IO.Directory]::CreateDirectory($folder.path)
            $created = $true
            [System.IO.File]::WriteAllText($systemFile, $System, $encoding)
        }
        catch { return (& $fail 'provider_unavailable' 'call_folder_unwritable') }

        # The reserve record before the process (FR-711 item 5); it also gives the amount
        # left for --max-budget-usd.
        if (-not (Request-ProviderSpendAttempt -Meter $Meter)) { return (& $fail 'spend_limit_exceeded' ([string]$Meter.Stop.message)) }
        $outcome.attempts = 1
        $remaining = $Meter.RemainingUsd
        if ($null -eq $remaining) { $remaining = [decimal]0 }
        $arguments = New-ProviderCliArguments -Model $Model -SystemPromptFile $systemFile -MaxBudgetUsd (Format-ProviderCliBudget -Value ([decimal]$remaining))
        $outcome.isolation = [ordered]@{ settingsSha256 = (Get-ProviderTextSha256 -Text $script:ProviderCliSettingsLiteral); envSet = $envSet; callFolder = $folder.path }
        $outcome.modelCalled = $true
        $spec = @{
            FilePath         = $Command
            Arguments        = $arguments
            CommandLine      = (ConvertTo-ProviderCliCommandLine -Arguments $arguments)
            WorkingDirectory = $folder.path
            Environment      = $environment
            StdinBytes       = $encoding.GetBytes($Prompt)
        }
        $run = Invoke-ProviderCliProcess -ProcessHost $host_ -Spec $spec -TimeoutSec $TimeoutSec
    }
    finally {
        if ($created) {
            try { if ([System.IO.Directory]::Exists($folder.path)) { [System.IO.Directory]::Delete($folder.path, $true) } }
            catch { $warnings.Add('cli_call_folder_not_deleted') }
            # The run's folder too, once it is empty (non-recursive: a sibling call stays).
            try { [System.IO.Directory]::Delete([System.IO.Path]::GetDirectoryName($folder.path), $false) } catch { $null = $_ }
        }
    }

    $recorded = Write-ProviderCliCallRecord -RunFolder $runFolder -CallId $CallId -Arguments $arguments -ExitCode $run.exitCode -DurationMs $run.durationMs -CallFolder $folder.path -Stdout $run.stdout -Stderr $run.stderr -Secret $Secret
    if (-not $recorded) { $warnings.Add('cli_record_unwritable') }

    if (-not $run.started) {
        Complete-ProviderSpendAttempt -Meter $Meter -Usage $null
        return (& $fail 'provider_unavailable' ('start_failed: ' + [string]$run.startError))
    }
    if ($run.timedOut) {
        Complete-ProviderSpendAttempt -Meter $Meter -Usage $null
        return (& $fail 'timeout' ('no answer within ' + $TimeoutSec + ' s; the process tree was ended'))
    }
    $parsed = ConvertFrom-ProviderCliOutput -ExitCode $run.exitCode -Stdout $run.stdout
    Complete-ProviderSpendAttempt -Meter $Meter -Usage $parsed -ReportedUsd $parsed.costUsd
    if ($null -ne $Meter.Stop) { return (& $fail 'spend_limit_exceeded' ([string]$Meter.Stop.message)) }
    if (-not $parsed.ok) {
        $exitText = 'none'
        if ($null -ne $run.exitCode) { $exitText = ([int]$run.exitCode).ToString([System.Globalization.CultureInfo]::InvariantCulture) }
        return (& $fail 'provider_error' ('exit ' + $exitText + ', ' + $parsed.reason + '; stderr: ' + (Get-ProviderDetailText -Text ([string]$run.stderr) -Secret $Secret)))
    }

    $raw = [string]$parsed.text
    $thinking = 0
    if ($StripThinking) {
        $stripped = Remove-ProviderThinkBlocks -Text $raw
        $raw = $stripped.text
        $thinking = $stripped.thinkingChars
    }
    $outcome.mapped = [pscustomobject][ordered]@{
        text = $raw.Trim(); stopReason = ''; truncated = $false; refused = $false; toolUse = $false; contextExceeded = $false
        thinkingChars = $thinking; inputTokens = $parsed.inputTokens; outputTokens = $parsed.outputTokens; reasoningTokens = $null
        cacheReadTokens = $parsed.cacheReadTokens; cacheWriteTokens = $parsed.cacheWriteTokens
    }
    $outcome.warnings = $warnings.ToArray()
    return [pscustomobject]$outcome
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
        [AllowNull()]$NowUtc = $null,
        [AllowNull()][string]$LocalApplicationDataRoot = $null,
        [AllowNull()]$ProcessHost = $null
    )

    $providerType = [string]$Provider.type
    $cliIsolation = $null
    $callTransport = 'blocking'
    if ($providerType -ceq 'claude-cli') { $callTransport = 'process' }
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
    $meter = $null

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

        # 3. claude-cli (package D): the checks that start nothing come first (FR-705).
        $cliCommand = $null
        if ($providerType -ceq 'claude-cli') {
            $cliCommand = Resolve-ProviderCliCommand -Command $(if ($null -ne $Provider.PSObject.Properties['command']) { [string]$Provider.command } else { $null })
            if ($null -ne $cliCommand.detail) {
                $errorInfo = & $named 'provider_unavailable' ([string]$cliCommand.detail) $null 0
                break call
            }
            if ($model -cnotmatch $script:ProviderCliModelPattern) {
                $errorInfo = & $named 'provider_unavailable' 'model_id_invalid' $null 0
                break call
            }
            $stdinBytes = (New-Object System.Text.UTF8Encoding($false)).GetByteCount($Prompt)
            if ($stdinBytes -gt $script:ProviderCliStdinCapBytes) {
                $errorInfo = & $named 'context_budget_exceeded' ("prompt " + $stdinBytes + " bytes, stdin cap " + $script:ProviderCliStdinCapBytes + " bytes") $null 0
                break call
            }
        }

        # 4. The credential, at the moment of the call (FR-706 items 1 and 3).
        if ($credential.required) {
            if (-not $credential.present) {
                $errorInfo = & $named 'credential_missing' ("the environment variable " + [string]$credential.variable + " is not set") $null 0
                break call
            }
            $secret = (Get-ProviderCredential -Provider $Provider -IncludeValue).value
        }

        # 4b. Spend (FR-711, package C): the price and the estimate of a remote step; a
        #     remote model without a price is not called (price_missing).
        $meter = New-ProviderSpendMeter -Registry $Registry -Provider $Provider -Execution $Execution -System $System -Prompt $Prompt -HarnessRoot $HarnessRoot -NowUtc $NowUtc -CallId $callId
        if ($null -ne $meter.Stop) {
            $errorInfo = & $named 'spend_limit_exceeded' ([string]$meter.Stop.message) $null 0
            break call
        }

        # 4c. claude-cli: one process for the call (FR-705), no retry.
        if ($providerType -ceq 'claude-cli') {
            $cli = Invoke-ProviderCliCall -Provider $Provider -Command $cliCommand.path -Model $model -System $System -Prompt $Prompt -Secret $secret -Meter $meter -CallId $callId -HarnessRoot $HarnessRoot -TargetRoot $TargetRoot -LocalApplicationDataRoot $LocalApplicationDataRoot -TimeoutSec $(if ($null -ne $Execution.timeoutSec) { [int]$Execution.timeoutSec } else { 600 }) -ProcessHost $ProcessHost -StripThinking ([bool]$Registry.defaults.stripThinking) -KeyVariables (Get-ProviderKeyVariables -Registry $Registry)
            $attempts = $cli.attempts
            $modelCalled = $cli.modelCalled
            $cliIsolation = $cli.isolation
            foreach ($code in @($cli.warnings)) { if (-not $warnings.Contains([string]$code)) { $warnings.Add([string]$code) } }
            if ($null -ne $cli.failure) {
                $errorInfo = & $named $cli.failure.category ([string]$cli.failure.detail) $null $attempts
                break call
            }
            $mapped = $cli.mapped
        }
        else {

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
        #    Package C (FR-711): the spend check and the reserve record before each attempt,
        #    the settle record after it; a stop ends the call before the next request.
        $record = $null
        $classification = $null
        $spendStopped = $false
        while ($true) {
            if (-not (Request-ProviderSpendAttempt -Meter $meter)) { $spendStopped = $true; break }
            $attempts++
            $modelCalled = $true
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
            if ($record.ok) {
                $classification = $null
                $mapped = ConvertFrom-ProviderResponse -Type $providerType -Response $record.response -StripThinking ([bool]$Registry.defaults.stripThinking)
                Complete-ProviderSpendAttempt -Meter $meter -Usage $mapped
                if ($null -ne $meter.Stop) { $spendStopped = $true }
                break
            }
            Complete-ProviderSpendAttempt -Meter $meter -Usage $null
            $classification = Get-ProviderErrorClassification -Provider $Provider -Record $record -Secret $secret
            if ($null -ne $meter.Stop) { $spendStopped = $true; break }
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

        if ($spendStopped) {
            # FR-711 item 6: the hard stop, not a trigger; a response already received is
            # not used once the ledger could not settle it.
            $errorInfo = & $named 'spend_limit_exceeded' ([string]$meter.Stop.message) $null $attempts
            break call
        }
        if (-not $record.ok) {
            $httpStatus = $classification.httpStatus
            $errorInfo = & $named $classification.category $classification.detail $classification.httpStatus $attempts
            break call
        }
        }

        # 7. Interpretation (the mapping table of FR-702); $mapped was read in the loop.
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

    # Phase 8 F2 (F-1): a warning only, the outcome of the call is not changed. It reaches the
    # telemetry record below, so the CLI adds it to the stage and the run.
    if (Test-ProviderPromptTruncatedSuspected -Mapped $mapped -PromptChars $promptChars -CharsPerToken $chars) { $warnings.Add('prompt_truncated_suspected') }

    # The spend warnings (price_table_stale, price_tier_not_modeled, spend_overrun).
    $spendSummary = Get-ProviderSpendSummary -Meter $meter -Location $location
    if ($null -ne $meter) {
        foreach ($code in $meter.Warnings) { if (-not $warnings.Contains($code)) { $warnings.Add($code) } }
    }

    # 8. The one telemetry record of this call, with the existing fields (FR-216) and the
    # FR-712 fields (package C). No credential and no header value.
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
            Transport   = $callTransport
            ModelCalled = $modelCalled
            ThinkSent   = ''
            PromptChars = [long]$promptChars
            Warnings    = $warnings.ToArray()
            Provider     = $providerName
            ProviderType = $providerType
            Location     = $location
            CostSource   = [string]$spendSummary.costSource
            Egress       = ($location -cne 'local' -and $modelCalled)
        }
        if ($null -ne $meter -and $meter.Active -and $null -ne $spendSummary.costUsd) { $writerArguments.CostUsd = [double]$spendSummary.costUsd }
        if ($null -ne $mapped) {
            foreach ($pair in @(@('InputTokens', 'inputTokens'), @('OutputTokens', 'outputTokens'), @('CacheReadTokens', 'cacheReadTokens'), @('CacheWriteTokens', 'cacheWriteTokens'), @('ReasoningTokens', 'reasoningTokens'))) {
                if ($null -ne $mapped.($pair[1])) { $writerArguments[$pair[0]] = [long]$mapped.($pair[1]) }
            }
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
        transport            = $callTransport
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
        spend                = $spendSummary
        isolation            = $cliIsolation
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
    # Package C (FR-711): a remote Ollama server is a remote step. The price and the first
    # check come before the call; every generate request is reserved and settled by the
    # transport wrapper below (the variables are found by dynamic scope, so they have names
    # that Invoke-AgentModel does not use).
    $providerSpendMeter = $null
    $providerSpendInner = $null
    if ($Arguments.ContainsKey('Transport')) { $providerSpendInner = $Arguments.Transport }
    if ([string]$Provider.location -cne 'local') {
        $callId = [guid]::NewGuid().ToString()
        $providerSpendMeter = New-ProviderSpendMeter -Registry $Arguments.Registry -Provider $Provider -Execution $Arguments.Execution -System $Arguments.System -Prompt $Arguments.Prompt -HarnessRoot $Arguments.HarnessRoot -NowUtc $Arguments.NowUtc -CallId $callId
        if ($null -eq $providerSpendMeter.Stop) { [void](Request-ProviderSpendAttempt -Meter $providerSpendMeter -CheckOnly) }
        if ($null -ne $providerSpendMeter.Stop) {
            $info = Get-AgentErrorCategory -Category 'spend_limit_exceeded' -ProviderType 'ollama' -ProviderName ([string]$Provider.name)
            $codes = @(@($optIn.warnings) + @($providerSpendMeter.Warnings) | ForEach-Object { [string]$_ })
            return [pscustomobject][ordered]@{
                status = 'error'
                text   = ''
                meta   = [pscustomobject][ordered]@{ callId = $callId; model = [string]$Arguments.Execution.model; attempts = 0; modelCalled = $false; warnings = $codes; provider = [string]$Provider.name; providerType = 'ollama'; location = [string]$Provider.location; optInSha256 = $optIn.optInSha256; spend = (Get-ProviderSpendSummary -Meter $providerSpendMeter -Location ([string]$Provider.location)) }
                error  = [pscustomobject][ordered]@{ category = $info.category; httpStatus = $null; detail = [string]$providerSpendMeter.Stop.message; hint = $info.hint; retryable = $false; attempts = 0 }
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
    if ($null -ne $providerSpendMeter) {
        $forward.Transport = {
            param([hashtable]$Request)
            $metered = ([string]$Request.Purpose -ceq 'generate')
            if ($metered -and -not (Request-ProviderSpendAttempt -Meter $providerSpendMeter)) {
                return [pscustomobject][ordered]@{ ok = $false; response = $null; httpStatus = $null; failure = [pscustomobject][ordered]@{ exceptionType = 'spend_limit_exceeded'; webStatus = $null; body = $null } }
            }
            $returned = @(if ($null -eq $providerSpendInner) { Invoke-OllamaHttp -Request $Request } else { & $providerSpendInner -Request $Request })
            if ($metered) {
                $last = $null
                if ($returned.Count -gt 0) { $last = $returned[$returned.Count - 1] }
                $usage = $null
                if ($null -ne $last -and $null -ne $last.PSObject.Properties['ok'] -and $last.ok -and $null -ne $last.response) {
                    $usage = [pscustomobject]@{ inputTokens = (Get-ProviderMember $last.response 'prompt_eval_count'); outputTokens = (Get-ProviderMember $last.response 'eval_count'); cacheReadTokens = $null; cacheWriteTokens = $null }
                }
                Complete-ProviderSpendAttempt -Meter $providerSpendMeter -Usage $usage
                # The cost of the engine's telemetry record (FR-712), through the call context.
                if ($script:HarnessTelemetryCallContext -is [hashtable]) {
                    $script:HarnessTelemetryCallContext['CostUsd'] = $(if ($null -ne $providerSpendMeter.CostUsd) { [double]$providerSpendMeter.CostUsd } else { $null })
                    $script:HarnessTelemetryCallContext['CostSource'] = [string]$providerSpendMeter.CostSource
                }
                if ($null -ne $providerSpendMeter.Stop) {
                    return [pscustomobject][ordered]@{ ok = $false; response = $null; httpStatus = $null; failure = [pscustomobject][ordered]@{ exceptionType = 'spend_limit_exceeded'; webStatus = $null; body = $null } }
                }
            }
            return $returned
        }
    }
    $answer = Invoke-AgentModel @forward
    # Package B (FR-714): the hash of the opt-in file as read, for the egress record.
    if ($null -ne $optIn -and $null -ne $answer -and $null -ne $answer.meta) { $answer.meta | Add-Member -NotePropertyName 'optInSha256' -NotePropertyValue $optIn.optInSha256 -Force }
    if ($null -ne $providerSpendMeter -and $null -ne $answer -and $null -ne $answer.meta) {
        $answer.meta | Add-Member -NotePropertyName 'spend' -NotePropertyValue (Get-ProviderSpendSummary -Meter $providerSpendMeter -Location ([string]$Provider.location)) -Force
        $answer.meta | Add-Member -NotePropertyName 'modelCalled' -NotePropertyValue ($providerSpendMeter.Attempts -gt 0) -Force
        $codes = @(@($answer.meta.warnings) | ForEach-Object { [string]$_ })
        foreach ($code in $providerSpendMeter.Warnings) { if ($codes -cnotcontains $code) { $codes += $code } }
        $answer.meta | Add-Member -NotePropertyName 'warnings' -NotePropertyValue $codes -Force
        if ($null -ne $providerSpendMeter.Stop) {
            # FR-711 item 6: the hard stop replaces the engine's error of the refused attempt.
            $info = Get-AgentErrorCategory -Category 'spend_limit_exceeded' -ProviderType 'ollama' -ProviderName ([string]$Provider.name)
            $answer = [pscustomobject][ordered]@{
                status = 'error'
                text   = ''
                meta   = $answer.meta
                error  = [pscustomobject][ordered]@{ category = $info.category; httpStatus = $null; detail = [string]$providerSpendMeter.Stop.message; hint = $info.hint; retryable = $false; attempts = [int]$providerSpendMeter.Attempts }
            }
        }
    }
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
# Returns { path, stage, attempt, step, runId, targetRoot, spendCountedUsd, spendRemoteSteps };
# throws for a bad file name. Package C (FR-711): the run's counted spend and remote steps
# before this step come from the manifest's spend summary (0 when it has none).
function Get-AgentStepContext {
    param([Parameter(Mandatory = $true)][string]$ResultFile, [Parameter(Mandatory = $true)][string]$HarnessRoot)

    $full = [System.IO.Path]::GetFullPath($ResultFile)
    $match = [regex]::Match([System.IO.Path]::GetFileName($full), $script:ProviderStepResultPattern)
    if (-not $match.Success) { throw 'invalid_arguments: -ResultFile must be named <stage>-<attempt>.step<k>.json.' }
    $results = [System.IO.Path]::GetDirectoryName($full)
    $runPath = [System.IO.Path]::GetDirectoryName($results)
    $runId = $null
    $targetRoot = $null
    $spendCounted = [decimal]0
    $spendSteps = 0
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
                    if ($null -ne $manifest.PSObject.Properties['spend'] -and $null -ne $manifest.spend) {
                        $amount = ConvertTo-ProviderSpendAmount $manifest.spend.countedUsd
                        if ($null -ne $amount) { $spendCounted = $amount }
                        if ($null -ne $manifest.spend.PSObject.Properties['remoteSteps'] -and $null -ne $manifest.spend.remoteSteps) { $spendSteps = [int]$manifest.spend.remoteSteps }
                    }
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
        runId            = $runId
        targetRoot       = $targetRoot
        spendCountedUsd  = $spendCounted
        spendRemoteSteps = $spendSteps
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
    # Package C: the spend of the run before this step (FR-711) and the call context of the
    # telemetry record (FR-712).
    $script:ProviderStepSpend = $null
    if ($null -ne $context) { $script:ProviderStepSpend = [pscustomobject]@{ Context = $context; PriorUsd = $context.spendCountedUsd; PriorSteps = $context.spendRemoteSteps } }
    $callContext = @{ Provider = 'ollama'; ProviderType = 'ollama'; Location = 'local'; EscalationStep = $null }
    if ($null -ne $provider) { $callContext.Provider = [string]$provider.name; $callContext.ProviderType = [string]$provider.type; $callContext.Location = [string]$provider.location }
    if ($null -ne $context) { $callContext.EscalationStep = [long]$context.step }
    $script:HarnessTelemetryCallContext = $callContext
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

# The three console lines of a legacy script that name the provider of its step (Phase 7
# polish, QA m-3): "Sending task to ...", and the two lines that frame an error. The
# implicit ollama provider keeps its legacy lines byte for byte (FR-718); any other
# provider is named with its type and location, so the line printed when data leaves the
# machine says where it goes. Only the provider's own record is read: no content.
function Get-AgentStepConsoleLines {
    param([Parameter(Mandatory = $true)]$Step)

    if ($Step.Implicit -or $null -eq $Step.Provider) {
        return [pscustomobject][ordered]@{ Sending = 'Sending task to Ollama...'; ErrorStart = '=== OLLAMA ERROR ==='; ErrorEnd = '=== END OLLAMA ERROR ===' }
    }
    return [pscustomobject][ordered]@{
        Sending    = "Sending task to $([string]$Step.Provider.name) ($([string]$Step.Provider.type), $([string]$Step.Provider.location))..."
        ErrorStart = '=== PROVIDER ERROR ==='
        ErrorEnd   = '=== END PROVIDER ERROR ==='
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
        [AllowNull()]$Context = $null,
        [AllowNull()]$Isolation = $null
    )

    $type = [string]$Provider.type
    $endpointHost = 'claude-cli'
    if ($type -cne 'claude-cli') {
        $endpointHost = $null
        $uri = $null
        if ([System.Uri]::TryCreate([string]$Provider.endpoint, [System.UriKind]::Absolute, [ref]$uri)) { $endpointHost = $uri.Host }
    }
    # FR-714 parts[]: one entry per part name, in the order first sent, for the names that
    # hold text (as Get-ProviderPromptPartNames names them for the opt-in): the chars of the
    # name's text and its hash. The callers pass the builders' breakdown {name, kind, chars}
    # (see Test-AgentContextBudget), which holds no text: it covers System + Prompt in order,
    # so each part's text is its slice of that string. A part with Text (New-AgentPromptPart)
    # gives its text directly. A breakdown that does not cover System + Prompt exactly lists
    # no part rather than a wrong hash.
    $sent = $System + $Prompt
    $offset = 0
    $sliced = $false
    $covered = $true
    $order = New-Object 'System.Collections.Generic.List[string]'
    $texts = @{}
    foreach ($part in @($Parts)) {
        if ($null -eq $part) { continue }
        if ($null -ne $part.PSObject.Properties['Text']) { $partText = [string]$part.Text }
        else {
            $sliced = $true
            $length = [long]0
            if ($null -ne $part.PSObject.Properties['chars']) { $length = [long]$part.chars }
            if ($length -lt 0 -or $offset + $length -gt $sent.Length) { $covered = $false; break }
            $partText = $sent.Substring($offset, [int]$length)
        }
        $offset += $partText.Length
        $name = [string]$part.Name
        if ($partText.Length -eq 0 -or $name.Length -eq 0) { continue }
        if (-not $texts.ContainsKey($name)) { $order.Add($name); $texts[$name] = New-Object System.Text.StringBuilder }
        [void]$texts[$name].Append($partText)
    }
    if ($sliced -and $offset -ne $sent.Length) { $covered = $false }
    $partList = New-Object 'System.Collections.Generic.List[object]'
    if ($covered) {
        foreach ($name in $order) {
            $nameText = $texts[$name].ToString()
            $partList.Add([ordered]@{ name = $name; chars = [long]$nameText.Length; sha256 = (Get-ProviderTextSha256 -Text $nameText) })
        }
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
    # Package D (FR-714): a claude-cli entry also holds the isolation of the call: the hash
    # of the settings literal, the variable names the runner set, and the call folder.
    if ($type -ceq 'claude-cli') {
        $settingsSha = Get-ProviderTextSha256 -Text $script:ProviderCliSettingsLiteral
        $envSet = @($script:ProviderCliFixedEnvironment)
        $callFolder = $null
        if ($null -ne $Isolation) {
            if ($null -ne $Isolation.settingsSha256) { $settingsSha = [string]$Isolation.settingsSha256 }
            $envSet = @($Isolation.envSet | ForEach-Object { [string]$_ })
            $callFolder = [string]$Isolation.callFolder
        }
        $entry.isolation = [ordered]@{ settingsSha256 = $settingsSha; envSet = $envSet; callFolder = $callFolder }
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
        $egress = New-ProviderEgressEntry -Provider $provider -Model $model -System $System -Prompt $Prompt -Parts $Parts -OptInSha256 ([string](& $member $meta 'optInSha256')) -SentAtUtc $Step.StartedAt -Context $Step.Context -Isolation (& $member $meta 'isolation')
    }
    # Package C (FR-709, FR-711): what the step counted, its cost and the spend stop.
    $spend = & $member $meta 'spend'
    if ($null -eq $spend) { $spend = Get-ProviderSpendSummary -Meter $null -Location $location }
    $stop = $null
    if ($null -ne $spend.stop) { $stop = [ordered]@{ kind = $spend.stop.kind; detail = $spend.stop.detail; message = [string]$spend.stop.message } }
    $spendRecord = [ordered]@{
        countedUsd  = $spend.countedUsd
        reportedUsd = $spend.reportedUsd
        costUsd     = $spend.costUsd
        costSource  = [string]$spend.costSource
        attempts    = [int]$spend.attempts
        stop        = $stop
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
        spend          = $spendRecord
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
