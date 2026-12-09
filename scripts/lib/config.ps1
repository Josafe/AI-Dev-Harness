function Get-HarnessConfig {
    param([Parameter(Mandatory = $true)][string]$ConfigPath)

    if (-not (Test-Path $ConfigPath -PathType Leaf)) {
        return [pscustomobject]@{}
    }

    try {
        return Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        throw "Invalid JSON in config file: $ConfigPath. $($_.Exception.Message)"
    }
}

function Get-ConfigValue {
    param($Object, [string]$Name, $Default)

    if ($null -ne $Object -and $Object.PSObject.Properties[$Name] -and
        $null -ne $Object.$Name) {
        return $Object.$Name
    }
    return $Default
}

function Test-HarnessInteger {
    param($Value)
    return ($Value -is [int] -or $Value -is [long])
}

function Test-HarnessNumber {
    param($Value)
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal])
}

function Test-HarnessObject {
    param($Value)
    return ($Value -is [System.Management.Automation.PSCustomObject])
}

function Get-HarnessMember {
    param($Object, [string]$Name)

    if ($null -eq $Object) { return $null }
    $member = $Object.PSObject.Properties[$Name]
    if ($null -eq $member) { return $null }
    return $member
}

# Adds a v1 model as the synthetic profile "legacy:<model>" and returns its name.
# Models are told apart exactly (case included), so the v1 model string survives.
function Add-HarnessLegacyProfile {
    param($Profiles, $ByModel, [string]$Model)

    if ($ByModel.ContainsKey($Model)) { return $ByModel[$Model] }

    $name = "legacy:$Model"
    $n = 1
    while ($Profiles.Contains($name)) {
        $n++
        $name = "legacy:$Model#$n"
    }
    $Profiles[$name] = [pscustomobject]@{ model = $Model }
    $ByModel[$Model] = $name
    return $name
}

# v1 -> raw v2-shaped object. Never validates and never throws: a v1 file is
# accepted whatever its values.
function ConvertFrom-HarnessV1Config {
    param($Config)

    $profiles = [ordered]@{}
    $agents = [ordered]@{}
    $byModel = New-Object 'System.Collections.Generic.Dictionary[string,string]'

    $agentModels = Get-ConfigValue $Config "agentModels" $null
    if (Test-HarnessObject $agentModels) {
        foreach ($entry in $agentModels.PSObject.Properties) {
            $profileName = Add-HarnessLegacyProfile -Profiles $profiles -ByModel $byModel -Model ([string]$entry.Value)
            $agents[$entry.Name] = [pscustomobject]@{ profile = $profileName }
        }
    }

    $defaults = [ordered]@{}
    $defaultModel = Get-ConfigValue $Config "defaultModel" $null
    if ($defaultModel) {
        $defaults["profile"] = Add-HarnessLegacyProfile -Profiles $profiles -ByModel $byModel -Model ([string]$defaultModel)
    }
    foreach ($pair in @(@("options", "options"), @("timeoutSec", "timeoutSec"), @("stripThinking", "stripThinking"))) {
        $value = Get-ConfigValue $Config $pair[0] $null
        if ($null -ne $value) { $defaults[$pair[1]] = $value }
    }

    $ollama = [ordered]@{}
    $url = Get-ConfigValue $Config "ollamaUrl" $null
    if ($null -ne $url) { $ollama["url"] = $url }

    return [pscustomobject]@{
        schemaVersion = 2
        ollama        = [pscustomobject]$ollama
        defaults      = [pscustomobject]$defaults
        profiles      = [pscustomobject]$profiles
        agents        = [pscustomobject]$agents
    }
}

function Add-HarnessUnknownKeys {
    param($Object, [string[]]$Known, [string]$Path, $Warnings)

    if (-not (Test-HarnessObject $Object)) { return }
    foreach ($member in $Object.PSObject.Properties) {
        if ($Known -notcontains $member.Name) {
            $where = $member.Name
            if ($Path) { $where = "$Path.$($member.Name)" }
            $Warnings.Add("unknown_key:$where")
        }
    }
}

# ---------------------------------------------------------------------------
# Phase 7 package A: providers, chains, spend (FR-701, FR-706, FR-707, FR-711)
# ---------------------------------------------------------------------------

# The four provider types (D-701) and, per type, the profile option keys that are sent
# (FR-702). The ollama type sends its options as today and is not listed here.
function Get-HarnessProviderTypes { return @("ollama", "openai-compatible", "anthropic", "claude-cli") }

function Get-HarnessProviderOptionWhitelist {
    param([string]$Type)
    if ($Type -ceq "openai-compatible") { return @("temperature", "top_p", "seed") }
    return @()
}

# The agents that may have a chain (D-706): those of spec-generate, spec-revise and
# develop-generate, under their shipped names. Never the reviewer.
function Get-HarnessChainAgents { return @("spec", "spec-reviser", "developer") }

# FR-706 item 2: key names that are never allowed anywhere in the registry (ignoring case).
function Get-HarnessCredentialKeyNames { return @("apikey", "key", "token", "secret", "password", "authorization", "headers", "env") }

# Walks the whole registry document. A key whose name equals a credential key name
# (ignoring case) is registry_invalid, whatever its value; the value is never printed.
function Assert-HarnessNoCredentialKeys {
    param($Value, [string]$Path)

    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        foreach ($member in $Value.PSObject.Properties) {
            $where = $member.Name
            if ($Path) { $where = "$Path.$($member.Name)" }
            if ((Get-HarnessCredentialKeyNames) -ccontains $member.Name.ToLowerInvariant()) {
                throw "registry_invalid: credential_in_config (${where}: the registry never holds a credential; name an environment variable in apiKeyEnv)"
            }
            Assert-HarnessNoCredentialKeys -Value $member.Value -Path $where
        }
    }
    elseif ($Value -is [System.Array]) {
        foreach ($item in $Value) { Assert-HarnessNoCredentialKeys -Value $item -Path "$Path[]" }
    }
}

# True when the URL's host is loopback: localhost, 127.0.0.1 or ::1 (the rule of the
# non_loopback_ollama_url warning). Anything unparsable is not loopback.
function Test-HarnessLoopbackUrl {
    param([string]$Url)

    $uri = $null
    if (-not [System.Uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri)) { return $false }
    $address = $null
    if ($uri.DnsSafeHost -ieq "localhost") { return $true }
    if ([System.Net.IPAddress]::TryParse($uri.DnsSafeHost, [ref]$address)) {
        return ($address.Equals([System.Net.IPAddress]::Loopback) -or $address.Equals([System.Net.IPAddress]::IPv6Loopback))
    }
    return $false
}

# The endpoint shown for a URL: scheme, host, port and path, never user info, query or
# fragment (FR-701 item 6). $null when the URL does not parse.
function Get-HarnessUrlEndpoint {
    param([string]$Url)

    $uri = $null
    if (-not [System.Uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri)) { return $null }
    return ($uri.Scheme + "://" + $uri.Authority + $uri.AbsolutePath).TrimEnd("/")
}

# A provider base URL (FR-703, FR-704): http or https, no user info (credential_in_config,
# F-14), no query and no fragment.
function Assert-HarnessProviderUrl {
    param($Url, [string]$Where)

    if ($Url -isnot [string] -or [string]::IsNullOrWhiteSpace($Url)) {
        throw "registry_invalid: provider_base_url ($Where must be a non-blank string)"
    }
    $uri = $null
    if (-not [System.Uri]::TryCreate($Url, [System.UriKind]::Absolute, [ref]$uri) -or
        -not ($uri.Scheme -ceq "http" -or $uri.Scheme -ceq "https")) {
        throw "registry_invalid: provider_base_url ($Where must be an absolute http or https URL)"
    }
    if (-not [string]::IsNullOrEmpty($uri.UserInfo)) {
        throw "registry_invalid: credential_in_config ($Where holds user info; the registry never holds a credential)"
    }
    if ($Url.IndexOf("?") -ge 0 -or $Url.IndexOf("#") -ge 0) {
        throw "registry_invalid: provider_base_url ($Where must have no query and no fragment)"
    }
}

# location of a provider (FR-701 item 4): the implicit ollama provider is always local
# (D-712); an explicit ollama or openai-compatible provider is local when its URL host is
# loopback; anthropic and claude-cli are always remote.
function Get-HarnessProviderLocation {
    param([string]$Name, [string]$Type, [string]$Url)

    if ($Name -ceq "ollama") { return "local" }
    if ($Type -ceq "ollama" -or $Type -ceq "openai-compatible") {
        if (Test-HarnessLoopbackUrl -Url $Url) { return "local" }
    }
    return "remote"
}

function Assert-HarnessOptionalInteger {
    param($Value, [int]$Min, [int]$Max, [string]$Code, [string]$Where)
    if ($null -ne $Value -and (-not (Test-HarnessInteger $Value) -or $Value -lt $Min -or $Value -gt $Max)) {
        throw "registry_invalid: $Code ($Where must be an integer from $Min to $Max)"
    }
}

# Validates the providers section and returns name -> @{ type; location } for every
# provider, the implicit ollama provider included. Adds the warnings of the section.
function Assert-HarnessProviders {
    param($Providers, $OllamaUrl, $Warnings)

    $info = [ordered]@{}
    $info["ollama"] = @{ type = "ollama"; location = "local" }
    if ($null -eq $Providers) { return $info }

    foreach ($entry in $Providers.PSObject.Properties) {
        $name = $entry.Name
        $p = $entry.Value
        $where = "providers.$name"
        if ($name -ceq "ollama") {
            throw "registry_invalid: provider_name_reserved (${where}: the name ollama is the implicit provider of the ollama section)"
        }
        if ($name -cnotmatch '^[a-z][a-z0-9-]{0,31}$') {
            throw "registry_invalid: provider_name (${where}: a provider name matches ^[a-z][a-z0-9-]{0,31}$)"
        }
        if (-not (Test-HarnessObject $p)) { throw "registry_invalid: structure ($where must be an object)" }

        $type = Get-ConfigValue $p "type" $null
        if ($type -isnot [string] -or (Get-HarnessProviderTypes) -cnotcontains $type) {
            throw "registry_invalid: provider_type ($where.type must be ollama, openai-compatible, anthropic or claude-cli)"
        }

        $url = $null
        $known = @("type")
        switch ($type) {
            "ollama" {
                $url = Get-ConfigValue $p "url" $null
                Assert-HarnessProviderUrl -Url $url -Where "$where.url"
                $known = @("type", "url")
            }
            "openai-compatible" {
                $url = Get-ConfigValue $p "baseUrl" $null
                Assert-HarnessProviderUrl -Url $url -Where "$where.baseUrl"
                $field = Get-ConfigValue $p "maxTokensField" $null
                if ($null -ne $field -and -not ($field -ceq "max_tokens" -or $field -ceq "max_completion_tokens")) {
                    throw "registry_invalid: provider_field ($where.maxTokensField must be max_tokens or max_completion_tokens)"
                }
                $role = Get-ConfigValue $p "systemRole" $null
                if ($null -ne $role -and -not ($role -ceq "system" -or $role -ceq "developer")) {
                    throw "registry_invalid: provider_field ($where.systemRole must be system or developer)"
                }
                Assert-HarnessOptionalInteger (Get-ConfigValue $p "healthTimeoutSec" $null) 1 600 "provider_field" "$where.healthTimeoutSec"
                Assert-HarnessOptionalInteger (Get-ConfigValue $p "maxAttempts" $null) 1 5 "provider_field" "$where.maxAttempts"
                Assert-HarnessOptionalInteger (Get-ConfigValue $p "retryBackoffSec" $null) 0 60 "provider_field" "$where.retryBackoffSec"
                $known = @("type", "baseUrl", "apiKeyEnv", "maxTokensField", "systemRole", "healthTimeoutSec", "maxAttempts", "retryBackoffSec")
            }
            "anthropic" {
                $url = Get-ConfigValue $p "baseUrl" "https://api.anthropic.com"
                Assert-HarnessProviderUrl -Url $url -Where "$where.baseUrl"
                $version = Get-ConfigValue $p "apiVersion" $null
                if ($version -isnot [string] -or [string]::IsNullOrWhiteSpace($version) -or $version -cnotmatch '^[A-Za-z0-9._-]{1,64}$') {
                    throw "registry_invalid: provider_field ($where.apiVersion is required: the anthropic-version header value)"
                }
                Assert-HarnessOptionalInteger (Get-ConfigValue $p "maxAttempts" $null) 1 5 "provider_field" "$where.maxAttempts"
                Assert-HarnessOptionalInteger (Get-ConfigValue $p "retryBackoffSec" $null) 0 60 "provider_field" "$where.retryBackoffSec"
                $known = @("type", "baseUrl", "apiKeyEnv", "apiVersion", "maxAttempts", "retryBackoffSec")
            }
            "claude-cli" {
                $command = Get-ConfigValue $p "command" "claude"
                $commandValid = ($command -is [string]) -and -not [string]::IsNullOrWhiteSpace($command)
                if ($commandValid -and -not ($command -ceq "claude")) {
                    # An absolute path, no arguments, no shell metacharacters (FR-705).
                    $rooted = ($command -match '^[A-Za-z]:\\' -or $command.StartsWith("\\", [System.StringComparison]::Ordinal))
                    $commandValid = $rooted -and ($command -notmatch '[&|;<>^"''`$%()!*?\r\n\t]') -and ($command -notmatch '\s-')
                }
                if (-not $commandValid) {
                    throw "registry_invalid: provider_command ($where.command must be claude or an absolute path, with no arguments and no shell metacharacters)"
                }
                $turns = Get-ConfigValue $p "maxTurns" $null
                if ($null -ne $turns -and (-not (Test-HarnessInteger $turns) -or $turns -ne 1)) {
                    throw "registry_invalid: provider_field ($where.maxTurns is fixed at 1)"
                }
                $useKey = Get-ConfigValue $p "useApiKey" $null
                if ($null -ne $useKey -and $useKey -isnot [bool]) {
                    throw "registry_invalid: provider_field ($where.useApiKey must be true or false)"
                }
                $known = @("type", "command", "maxTurns", "useApiKey", "apiKeyEnv")
            }
        }

        $location = Get-HarnessProviderLocation -Name $name -Type $type -Url ([string]$url)

        $keyEnv = Get-ConfigValue $p "apiKeyEnv" $null
        if ($null -ne $keyEnv -and ($keyEnv -isnot [string] -or $keyEnv -cnotmatch '^[A-Z_][A-Z0-9_]{0,63}$')) {
            throw "registry_invalid: provider_api_key_env ($where.apiKeyEnv must match ^[A-Z_][A-Z0-9_]{0,63}$)"
        }
        $keyRequired = $false
        if ($type -ceq "anthropic") { $keyRequired = $true }
        if ($type -ceq "openai-compatible" -and $location -ceq "remote") { $keyRequired = $true }
        if ($type -ceq "claude-cli" -and (Get-ConfigValue $p "useApiKey" $false) -eq $true) { $keyRequired = $true }
        if ($keyRequired -and $null -eq $keyEnv) {
            throw "registry_invalid: provider_api_key_env ($where.apiKeyEnv is required for this provider)"
        }

        if ($null -ne $p.PSObject.Properties["location"]) { $Warnings.Add("location_ignored:$where.location") }
        Add-HarnessUnknownKeys -Object $p -Known ($known + @("location")) -Path $where -Warnings $Warnings
        $info[$name] = @{ type = $type; location = $location }
    }
    return $info
}

# The spend section (FR-711 item 1): every field optional; a negative or non-numeric
# value is registry_invalid.
function Assert-HarnessSpend {
    param($Spend, $Warnings)

    if ($null -eq $Spend) { return }
    foreach ($field in @("perRunUsd", "perDayUsd")) {
        $value = Get-ConfigValue $Spend $field $null
        if ($null -ne $value) {
            $valid = $false
            if (Test-HarnessNumber $value) { $valid = ([double]$value -ge 0 -and -not [double]::IsInfinity([double]$value)) }
            if (-not $valid) { throw "registry_invalid: spend (spend.$field must be a number >= 0)" }
        }
    }
    foreach ($field in @("perRunRemoteCalls", "perDayRemoteCalls")) {
        $value = Get-ConfigValue $Spend $field $null
        if ($null -ne $value -and (-not (Test-HarnessInteger $value) -or $value -lt 0)) {
            throw "registry_invalid: spend (spend.$field must be an integer >= 0)"
        }
    }
    Add-HarnessUnknownKeys -Object $Spend -Known @("perRunUsd", "perDayUsd", "perRunRemoteCalls", "perDayRemoteCalls") -Path "spend" -Warnings $Warnings
}

# Phase 8 FR-808: the context and proposal limits. The defaults are today's (D-502, the
# defaults of build-context.ps1); the maxima bound what the owner may raise them to.
function Get-HarnessDefaultLimits {
    return [pscustomobject][ordered]@{
        context  = [pscustomobject][ordered]@{ maxTotalChars = 24000; maxFileBytes = 20000 }
        proposal = [pscustomobject][ordered]@{ maxFiles = 5; maxFileBytes = 20000; maxTotalChars = 24000 }
    }
}

function Get-HarnessLimitMaxima {
    return @{
        context  = [ordered]@{ maxTotalChars = 120000; maxFileBytes = 60000 }
        proposal = [ordered]@{ maxFiles = 10; maxFileBytes = 60000; maxTotalChars = 120000 }
    }
}

# The effective limits of a raw limits section ($null: the defaults). Validates nothing.
function ConvertTo-HarnessLimits {
    param($Raw)

    $defaults = Get-HarnessDefaultLimits
    $result = [ordered]@{}
    foreach ($group in @("context", "proposal")) {
        $rawGroup = Get-ConfigValue $Raw $group $null
        $values = [ordered]@{}
        foreach ($member in $defaults.$group.PSObject.Properties) {
            $values[$member.Name] = [int](Get-ConfigValue $rawGroup $member.Name $member.Value)
        }
        $result[$group] = [pscustomobject]$values
    }
    return [pscustomobject]$result
}

# The limits section (FR-808 items 1 and 2): every value optional, an integer from 1 to its
# maximum; a proposal file may not be larger than a context file (limits_inconsistent).
function Assert-HarnessLimits {
    param($Limits, $Warnings)

    if ($null -eq $Limits) { return }
    $maxima = Get-HarnessLimitMaxima
    foreach ($group in @("context", "proposal")) {
        $rawGroup = Get-ConfigValue $Limits $group $null
        if ($null -eq $rawGroup) { continue }
        if (-not (Test-HarnessObject $rawGroup)) { throw "registry_invalid: structure (limits.$group must be an object)" }
        foreach ($name in @($maxima[$group].Keys)) {
            Assert-HarnessOptionalInteger -Value (Get-ConfigValue $rawGroup $name $null) -Min 1 -Max $maxima[$group][$name] -Code "limits" -Where "limits.$group.$name"
        }
        Add-HarnessUnknownKeys -Object $rawGroup -Known @($maxima[$group].Keys) -Path "limits.$group" -Warnings $Warnings
    }
    $effective = ConvertTo-HarnessLimits -Raw $Limits
    if ($effective.proposal.maxFileBytes -gt $effective.context.maxFileBytes) {
        throw ("registry_invalid: limits_inconsistent (limits.proposal.maxFileBytes " + $effective.proposal.maxFileBytes + " must not be larger than limits.context.maxFileBytes " + $effective.context.maxFileBytes + ": a file that cannot be in the context cannot be replaced)")
    }
    Add-HarnessUnknownKeys -Object $Limits -Known @("context", "proposal") -Path "limits" -Warnings $Warnings
}

# Validates a v2 object. Throws "registry_invalid: <rule> (<name>)..." on the
# first violated rule (FR-103) and adds warning codes to $Warnings.
function Assert-HarnessRegistryV2 {
    param($Config, $Warnings)

    $schema = $Config.schemaVersion
    if (-not (Test-HarnessInteger $schema) -or $schema -ne 2) {
        throw "registry_invalid: schemaVersion (schemaVersion=$schema, expected 2)"
    }

    # FR-706 item 2: before any other rule, so a credential is never processed further.
    Assert-HarnessNoCredentialKeys -Value $Config -Path ""

    foreach ($section in @("ollama", "defaults", "profiles", "agents", "providers", "spend", "limits")) {
        $value = Get-ConfigValue $Config $section $null
        if ($null -ne $value -and -not (Test-HarnessObject $value)) {
            throw "registry_invalid: structure ($section must be an object)"
        }
    }

    $ollama = Get-ConfigValue $Config "ollama" $null
    $defaults = Get-ConfigValue $Config "defaults" $null
    $profiles = Get-ConfigValue $Config "profiles" $null
    $agents = Get-ConfigValue $Config "agents" $null

    $defaultOptions = Get-ConfigValue $defaults "options" $null
    if ($null -ne $defaultOptions -and -not (Test-HarnessObject $defaultOptions)) {
        throw "registry_invalid: structure (defaults.options must be an object)"
    }

    $ratio = Get-ConfigValue $defaults "safetyMarginRatio" 0.10
    if (-not (Test-HarnessNumber $ratio) -or $ratio -lt 0) {
        throw "registry_invalid: safetyMarginRatio (defaults.safetyMarginRatio must be a number >= 0)"
    }

    $healthTimeout = Get-ConfigValue $ollama "healthTimeoutSec" $null
    if ($null -ne $healthTimeout -and
        (-not (Test-HarnessInteger $healthTimeout) -or $healthTimeout -lt 1 -or $healthTimeout -gt 600)) {
        throw "registry_invalid: ollama.healthTimeoutSec (ollama.healthTimeoutSec must be an integer from 1 to 600)"
    }

    $ollamaUrl = Get-ConfigValue $ollama "url" $null
    if ($null -ne $ollamaUrl -and ($ollamaUrl -isnot [string] -or [string]::IsNullOrWhiteSpace($ollamaUrl))) {
        throw "registry_invalid: ollama.url (ollama.url must be a non-blank string)"
    }

    # Phase 2 engine fields (FR-217). All optional; the defaults are applied in
    # ConvertTo-HarnessRegistry.
    $maxAttempts = Get-ConfigValue $ollama "maxAttempts" $null
    if ($null -ne $maxAttempts -and
        (-not (Test-HarnessInteger $maxAttempts) -or $maxAttempts -lt 1 -or $maxAttempts -gt 5)) {
        throw "registry_invalid: ollama.maxAttempts (ollama.maxAttempts must be an integer from 1 to 5)"
    }

    $retryBackoff = Get-ConfigValue $ollama "retryBackoffSec" $null
    if ($null -ne $retryBackoff -and
        (-not (Test-HarnessInteger $retryBackoff) -or $retryBackoff -lt 0 -or $retryBackoff -gt 60)) {
        throw "registry_invalid: ollama.retryBackoffSec (ollama.retryBackoffSec must be an integer from 0 to 60)"
    }

    $warmup = Get-ConfigValue $ollama "warmup" $null
    if ($null -ne $warmup -and $warmup -isnot [bool]) {
        throw "registry_invalid: ollama.warmup (ollama.warmup must be true or false)"
    }

    # The range is checked as [double]: a [decimal] cast of a huge value (1e30) throws
    # a localized conversion error without the token (final QA N-8), and a value
    # below 0.01 could overflow the decimal arithmetic of the budget (N-9). The
    # comparison is written so that NaN is rejected too.
    $charsPerToken = Get-ConfigValue $defaults "charsPerToken" $null
    if ($null -ne $charsPerToken) {
        $charsPerTokenValid = $false
        if (Test-HarnessNumber $charsPerToken) {
            $charsPerTokenValue = [double]$charsPerToken
            $charsPerTokenValid = ($charsPerTokenValue -ge 0.01 -and $charsPerTokenValue -le 10)
        }
        if (-not $charsPerTokenValid) {
            throw "registry_invalid: defaults.charsPerToken (defaults.charsPerToken must be a number from 0.01 to 10)"
        }
    }

    $budgetMode = Get-ConfigValue $defaults "budgetMode" $null
    if ($null -ne $budgetMode -and
        -not (($budgetMode -is [string]) -and (($budgetMode -ceq "enforce") -or ($budgetMode -ceq "warn")))) {
        throw "registry_invalid: defaults.budgetMode (defaults.budgetMode must be `"enforce`" or `"warn`")"
    }

    $defaultTimeout = Get-ConfigValue $defaults "timeoutSec" $null
    if ($null -ne $defaultTimeout -and
        (-not (Test-HarnessInteger $defaultTimeout) -or $defaultTimeout -lt 30 -or $defaultTimeout -gt 14400)) {
        throw "registry_invalid: timeoutSec (defaults.timeoutSec must be an integer from 30 to 14400)"
    }

    $providerInfo = Assert-HarnessProviders -Providers (Get-ConfigValue $Config "providers" $null) -OllamaUrl (Get-ConfigValue $ollama "url" $null) -Warnings $Warnings
    Assert-HarnessSpend -Spend (Get-ConfigValue $Config "spend" $null) -Warnings $Warnings
    Assert-HarnessLimits -Limits (Get-ConfigValue $Config "limits" $null) -Warnings $Warnings
    $usedProviders = New-Object 'System.Collections.Generic.HashSet[string]'

    if ($profiles) {
        foreach ($entry in $profiles.PSObject.Properties) {
            $name = $entry.Name
            $p = $entry.Value
            $where = "profiles.$name"

            if (-not (Test-HarnessObject $p)) {
                throw "registry_invalid: structure ($where must be an object)"
            }

            $model = Get-ConfigValue $p "model" $null
            if ($model -isnot [string] -or [string]::IsNullOrWhiteSpace($model)) {
                throw "registry_invalid: profile_model ($where.model must be a non-blank string)"
            }

            # FR-701 item 3: the profile's provider (default ollama) must exist.
            $providerName = Get-ConfigValue $p "provider" "ollama"
            if ($providerName -isnot [string] -or @($providerInfo.Keys) -cnotcontains $providerName) {
                throw "registry_invalid: profile_provider ($where.provider '$providerName' is not a provider)"
            }
            [void]$usedProviders.Add($providerName)
            $providerType = [string]$providerInfo[$providerName].type
            $remote = ([string]$providerInfo[$providerName].location -ceq "remote")

            $timeout = Get-ConfigValue $p "timeoutSec" $null
            if ($remote) {
                # D-713: every remote call is non-streaming (D-716), so at most 600 seconds,
                # whether the value is the profile's or the default.
                $effectiveTimeout = $timeout
                if ($null -eq $effectiveTimeout) { $effectiveTimeout = Get-ConfigValue $defaults "timeoutSec" 600 }
                if (-not (Test-HarnessInteger $effectiveTimeout) -or $effectiveTimeout -lt 1 -or $effectiveTimeout -gt 600) {
                    throw "registry_invalid: remote_timeout ($where.timeoutSec must be an integer from 1 to 600 for a remote provider)"
                }
            }
            elseif ($null -ne $timeout -and
                (-not (Test-HarnessInteger $timeout) -or $timeout -lt 30 -or $timeout -gt 14400)) {
                throw "registry_invalid: timeoutSec ($where.timeoutSec must be an integer from 30 to 14400)"
            }

            $profileChars = Get-ConfigValue $p "charsPerToken" $null
            if ($null -ne $profileChars) {
                $profileCharsValid = $false
                if (Test-HarnessNumber $profileChars) {
                    $profileCharsValue = [double]$profileChars
                    $profileCharsValid = ($profileCharsValue -ge 0.01 -and $profileCharsValue -le 10)
                }
                if (-not $profileCharsValid) {
                    throw "registry_invalid: charsPerToken ($where.charsPerToken must be a number from 0.01 to 10)"
                }
            }

            if ($remote) {
                # D-713: no value from defaults and no Ollama-tuned default for a remote profile.
                foreach ($required in @("reservedOutputTokens", "contextWindow", "charsPerToken")) {
                    if ($null -eq (Get-ConfigValue $p $required $null)) {
                        throw "registry_invalid: remote_profile_incomplete ($where.$required must be set on a profile of a remote provider)"
                    }
                }
            }

            $window = Get-ConfigValue $p "contextWindow" $null
            if ($null -ne $window -and (-not (Test-HarnessInteger $window) -or $window -le 0)) {
                throw "registry_invalid: contextWindow ($where.contextWindow must be a positive integer)"
            }

            $reserved = Get-ConfigValue $p "reservedOutputTokens" $null
            if ($null -ne $reserved -and (-not (Test-HarnessInteger $reserved) -or $reserved -le 0)) {
                throw "registry_invalid: reservedOutputTokens ($where.reservedOutputTokens must be a positive integer)"
            }

            if ($null -ne $window -and $null -ne $reserved) {
                $margin = [math]::Ceiling([decimal]$ratio * [decimal]$window)
                if ([decimal]$window -le ([decimal]$reserved + $margin)) {
                    throw "registry_invalid: context_margin ($where.contextWindow must be greater than reservedOutputTokens plus the safety margin)"
                }
            }

            $profileOptions = Get-ConfigValue $p "options" $null
            if ($null -ne $profileOptions -and -not (Test-HarnessObject $profileOptions)) {
                throw "registry_invalid: structure ($where.options must be an object)"
            }

            # num_ctx belongs to the ollama type only (F-03): defaults.options and the injected
            # num_ctx never reach another type, so the rule is not checked there.
            if ($null -ne $window -and $providerType -ceq "ollama") {
                foreach ($source in @(@("defaults.options", $defaultOptions), @("$where.options", $profileOptions))) {
                    $numCtx = Get-HarnessMember $source[1] "num_ctx"
                    if ($null -ne $numCtx -and $null -ne $numCtx.Value -and
                        (-not (Test-HarnessNumber $numCtx.Value) -or [decimal]$numCtx.Value -ne [decimal]$window)) {
                        throw "registry_invalid: num_ctx ($($source[0]).num_ctx must equal $where.contextWindow)"
                    }
                }
            }

            $think = Get-ConfigValue $p "think" "default"
            if (-not (($think -is [bool]) -or (($think -is [string]) -and ($think -ceq "default")))) {
                throw "registry_invalid: think ($where.think must be true, false or `"default`")"
            }
            if ($providerType -cne "ollama" -and -not (($think -is [string]) -and ($think -ceq "default"))) {
                throw "registry_invalid: think ($where.think must be `"default`" for a provider of type $providerType)"
            }

            # FR-701 item 3 (F-03): for another type, only the profile's own option keys that
            # the type's whitelist names are sent; any other own key is reported, never sent.
            if ($providerType -cne "ollama" -and (Test-HarnessObject $profileOptions)) {
                $whitelist = Get-HarnessProviderOptionWhitelist -Type $providerType
                foreach ($option in $profileOptions.PSObject.Properties) {
                    if ($whitelist -cnotcontains $option.Name) { $Warnings.Add("option_not_sent:$where.options.$($option.Name)") }
                }
            }

            Add-HarnessUnknownKeys -Object $p -Known @("model", "contextWindow", "timeoutSec", "reservedOutputTokens", "think", "options", "provider", "charsPerToken") -Path $where -Warnings $Warnings
        }
    }

    $defaultProfile = Get-ConfigValue $defaults "profile" $null
    if ($null -ne $defaultProfile) {
        if ($defaultProfile -isnot [string] -or $null -eq (Get-HarnessMember $profiles $defaultProfile)) {
            throw "registry_invalid: defaults_profile (defaults.profile '$defaultProfile' is not a profile)"
        }
    }

    if ($agents) {
        foreach ($entry in $agents.PSObject.Properties) {
            $where = "agents.$($entry.Name)"
            if (-not (Test-HarnessObject $entry.Value)) {
                throw "registry_invalid: structure ($where must be an object)"
            }
            $agentProfile = Get-ConfigValue $entry.Value "profile" $null
            if ($agentProfile -isnot [string] -or $null -eq (Get-HarnessMember $profiles $agentProfile)) {
                throw "registry_invalid: agent_profile ($where.profile '$agentProfile' is not a profile)"
            }

            # FR-707 (D-706): an optional chain of 2 to 4 distinct profiles, the first one the
            # agent's profile; allowed only on the agents of the three chain stages.
            $chainMember = $entry.Value.PSObject.Properties["chain"]
            if ($null -ne $chainMember -and $null -ne $chainMember.Value) {
                if ((Get-HarnessChainAgents) -cnotcontains $entry.Name) {
                    throw "registry_invalid: agent_chain_not_allowed ($where.chain: a chain is allowed only on the agents spec, spec-reviser and developer; the reviewer never escalates)"
                }
                $chain = @($chainMember.Value)
                if ($chainMember.Value -isnot [System.Array] -or $chain.Count -lt 2 -or $chain.Count -gt 4) {
                    throw "registry_invalid: agent_chain ($where.chain must be a list of 2 to 4 profile names)"
                }
                $seenChain = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
                foreach ($link in $chain) {
                    if ($link -isnot [string] -or $null -eq (Get-HarnessMember $profiles $link) -or
                        (Get-HarnessMember $profiles $link).Name -cne $link) {
                        throw "registry_invalid: agent_chain ($where.chain names '$link', which is not a profile)"
                    }
                    if (-not $seenChain.Add($link)) {
                        throw "registry_invalid: agent_chain ($where.chain names '$link' twice)"
                    }
                }
                if ([string]$chain[0] -cne [string]$agentProfile) {
                    throw "registry_invalid: agent_chain ($where.chain must start with the agent's profile '$agentProfile')"
                }
            }
            Add-HarnessUnknownKeys -Object $entry.Value -Known @("profile", "chain") -Path $where -Warnings $Warnings
        }
    }

    # FR-701 item 1: a provider that no profile uses is a warning, not an error.
    foreach ($providerName in @($providerInfo.Keys)) {
        if ($providerName -cne "ollama" -and -not $usedProviders.Contains($providerName)) { $Warnings.Add("provider_unused:providers.$providerName") }
    }

    $url = Get-ConfigValue $ollama "url" $null
    if ($null -ne $url) {
        $uri = $null
        $loopback = $false
        if ([System.Uri]::TryCreate([string]$url, [System.UriKind]::Absolute, [ref]$uri)) {
            $address = $null
            if ($uri.DnsSafeHost -ieq "localhost") { $loopback = $true }
            elseif ([System.Net.IPAddress]::TryParse($uri.DnsSafeHost, [ref]$address)) {
                $loopback = ($address.Equals([System.Net.IPAddress]::Loopback) -or $address.Equals([System.Net.IPAddress]::IPv6Loopback))
            }
        }
        if (-not $loopback) { $Warnings.Add("non_loopback_ollama_url") }
    }

    Add-HarnessUnknownKeys -Object $Config -Known @("schemaVersion", "ollama", "defaults", "profiles", "agents", "providers", "spend", "limits") -Path "" -Warnings $Warnings
    Add-HarnessUnknownKeys -Object $ollama -Known @("url", "healthTimeoutSec", "maxAttempts", "retryBackoffSec", "warmup") -Path "ollama" -Warnings $Warnings
    Add-HarnessUnknownKeys -Object $defaults -Known @("profile", "options", "timeoutSec", "safetyMarginRatio", "stripThinking", "charsPerToken", "budgetMode") -Path "defaults" -Warnings $Warnings
}

# Normalized provider records (FR-701): the implicit ollama provider first, then each
# provider of the section with every default filled in. A record never holds a credential:
# only the name of its variable (apiKeyEnv).
function ConvertTo-HarnessProviderRecords {
    param($Raw, $Ollama)

    $records = [ordered]@{}
    $records["ollama"] = [pscustomobject][ordered]@{
        name             = "ollama"
        type             = "ollama"
        location         = "local"
        endpoint         = (Get-HarnessUrlEndpoint -Url ([string]$Ollama.url))
        url              = [string]$Ollama.url
        apiKeyEnv        = $null
        healthTimeoutSec = $Ollama.healthTimeoutSec
        maxAttempts      = $Ollama.maxAttempts
        retryBackoffSec  = $Ollama.retryBackoffSec
    }
    if ($null -eq $Raw) { return [pscustomobject]$records }

    foreach ($entry in $Raw.PSObject.Properties) {
        $p = $entry.Value
        $type = [string]$p.type
        $record = [ordered]@{ name = $entry.Name; type = $type }
        switch ($type) {
            "ollama" {
                $url = [string]$p.url
                $record.location = Get-HarnessProviderLocation -Name $entry.Name -Type $type -Url $url
                $record.endpoint = Get-HarnessUrlEndpoint -Url $url
                $record.url = $url
                $record.apiKeyEnv = $null
                $record.healthTimeoutSec = $Ollama.healthTimeoutSec
                $record.maxAttempts = $Ollama.maxAttempts
                $record.retryBackoffSec = $Ollama.retryBackoffSec
            }
            "openai-compatible" {
                $url = [string]$p.baseUrl
                $location = Get-HarnessProviderLocation -Name $entry.Name -Type $type -Url $url
                # D-714: a remote provider retries twice with 5 s; a local one as the ollama section.
                $attempts = 2; $backoff = 5
                if ($location -ceq "local") { $attempts = $Ollama.maxAttempts; $backoff = $Ollama.retryBackoffSec }
                $record.location = $location
                $record.endpoint = Get-HarnessUrlEndpoint -Url $url
                $record.baseUrl = $url
                $record.apiKeyEnv = Get-ConfigValue $p "apiKeyEnv" $null
                $record.maxTokensField = Get-ConfigValue $p "maxTokensField" "max_tokens"
                $record.systemRole = Get-ConfigValue $p "systemRole" "system"
                $record.healthTimeoutSec = Get-ConfigValue $p "healthTimeoutSec" 15
                $record.maxAttempts = Get-ConfigValue $p "maxAttempts" $attempts
                $record.retryBackoffSec = Get-ConfigValue $p "retryBackoffSec" $backoff
            }
            "anthropic" {
                $url = [string](Get-ConfigValue $p "baseUrl" "https://api.anthropic.com")
                $record.location = "remote"
                $record.endpoint = Get-HarnessUrlEndpoint -Url $url
                $record.baseUrl = $url
                $record.apiKeyEnv = Get-ConfigValue $p "apiKeyEnv" $null
                $record.apiVersion = [string]$p.apiVersion
                $record.maxAttempts = Get-ConfigValue $p "maxAttempts" 2
                $record.retryBackoffSec = Get-ConfigValue $p "retryBackoffSec" 5
            }
            "claude-cli" {
                $record.location = "remote"
                $record.endpoint = $null
                $record.command = [string](Get-ConfigValue $p "command" "claude")
                $record.maxTurns = 1
                $record.useApiKey = [bool](Get-ConfigValue $p "useApiKey" $false)
                $record.apiKeyEnv = Get-ConfigValue $p "apiKeyEnv" $null
            }
        }
        $records[$entry.Name] = [pscustomobject]$record
    }
    return [pscustomobject]$records
}

# The provider record of a normalized profile: the registry's record of the profile's
# provider, or the implicit ollama provider when the registry or the profile has none
# (a registry built before Phase 7 or by hand). $null when the named provider is missing.
function Get-HarnessProfileProvider {
    param($Registry, $Profile)

    $name = "ollama"
    if ($null -ne $Profile -and $null -ne $Profile.PSObject.Properties["provider"] -and -not [string]::IsNullOrWhiteSpace([string]$Profile.provider)) {
        $name = [string]$Profile.provider
    }
    $providers = $null
    if ($null -ne $Registry -and $null -ne $Registry.PSObject.Properties["providers"]) { $providers = $Registry.providers }
    if ($null -ne $providers) {
        $member = $providers.PSObject.Properties[$name]
        if ($null -ne $member -and $member.Name -ceq $name) { return $member.Value }
    }
    if ($name -ceq "ollama") {
        $url = $null
        if ($null -ne $Registry -and $null -ne $Registry.ollama) { $url = [string]$Registry.ollama.url }
        return [pscustomobject][ordered]@{ name = "ollama"; type = "ollama"; location = "local"; endpoint = (Get-HarnessUrlEndpoint -Url $url); url = $url; apiKeyEnv = $null }
    }
    return $null
}

# Config object (v1 or v2, as returned by Get-HarnessConfig; $null counts as an
# empty v1 file) -> normalized v2 registry with every default filled in.
function ConvertTo-HarnessRegistry {
    param($Config)

    # An already normalized registry is returned as it is.
    if ($null -ne $Config -and $Config.PSObject.TypeNames -contains "Harness.Registry") { return $Config }

    $warnings = New-Object 'System.Collections.Generic.List[string]'

    if ($null -ne (Get-HarnessMember $Config "schemaVersion")) {
        Assert-HarnessRegistryV2 -Config $Config -Warnings $warnings
        $raw = $Config
    }
    else {
        $raw = ConvertFrom-HarnessV1Config -Config $Config
    }

    $ollama = Get-ConfigValue $raw "ollama" $null
    $defaults = Get-ConfigValue $raw "defaults" $null

    $profiles = [ordered]@{}
    $rawProfiles = Get-ConfigValue $raw "profiles" $null
    if ($rawProfiles) {
        foreach ($entry in $rawProfiles.PSObject.Properties) {
            $p = $entry.Value
            $profileOptions = Get-ConfigValue $p "options" $null
            if (-not (Test-HarnessObject $profileOptions)) { $profileOptions = [pscustomobject]@{} }
            $profiles[$entry.Name] = [pscustomobject]@{
                model                = $p.model
                contextWindow        = Get-ConfigValue $p "contextWindow" $null
                timeoutSec           = Get-ConfigValue $p "timeoutSec" $null
                reservedOutputTokens = Get-ConfigValue $p "reservedOutputTokens" $null
                think                = Get-ConfigValue $p "think" "default"
                options              = $profileOptions
                provider             = Get-ConfigValue $p "provider" "ollama"
                charsPerToken        = Get-ConfigValue $p "charsPerToken" $null
            }
        }
    }

    $agents = [ordered]@{}
    $rawAgents = Get-ConfigValue $raw "agents" $null
    if ($rawAgents) {
        foreach ($entry in $rawAgents.PSObject.Properties) {
            $chain = $null
            $chainMember = $entry.Value.PSObject.Properties["chain"]
            if ($null -ne $chainMember -and $null -ne $chainMember.Value) { $chain = @($chainMember.Value | ForEach-Object { [string]$_ }) }
            $agents[$entry.Name] = [pscustomobject]@{ profile = $entry.Value.profile; chain = $chain }
        }
    }

    $defaultOptions = Get-ConfigValue $defaults "options" $null
    if (-not (Test-HarnessObject $defaultOptions)) { $defaultOptions = [pscustomobject]@{} }

    $ollamaRecord = [pscustomobject]@{
        url              = Get-ConfigValue $ollama "url" "http://localhost:11434"
        healthTimeoutSec = Get-ConfigValue $ollama "healthTimeoutSec" 15
        maxAttempts      = Get-ConfigValue $ollama "maxAttempts" 2
        retryBackoffSec  = Get-ConfigValue $ollama "retryBackoffSec" 5
        warmup           = Get-ConfigValue $ollama "warmup" $false
    }

    $spendRaw = Get-ConfigValue $raw "spend" $null
    $spend = [pscustomobject][ordered]@{
        perRunUsd         = [double](Get-ConfigValue $spendRaw "perRunUsd" 2.00)
        perDayUsd         = [double](Get-ConfigValue $spendRaw "perDayUsd" 10.00)
        perRunRemoteCalls = [int](Get-ConfigValue $spendRaw "perRunRemoteCalls" 10)
        perDayRemoteCalls = [int](Get-ConfigValue $spendRaw "perDayRemoteCalls" 40)
    }

    $registry = [pscustomobject]@{
        schemaVersion = 2
        ollama        = $ollamaRecord
        defaults      = [pscustomobject]@{
            profile           = Get-ConfigValue $defaults "profile" $null
            options           = $defaultOptions
            timeoutSec        = Get-ConfigValue $defaults "timeoutSec" 600
            safetyMarginRatio = Get-ConfigValue $defaults "safetyMarginRatio" 0.10
            stripThinking     = Get-ConfigValue $defaults "stripThinking" $true
            charsPerToken     = Get-ConfigValue $defaults "charsPerToken" 3.5
            budgetMode        = Get-ConfigValue $defaults "budgetMode" "warn"
        }
        profiles      = [pscustomobject]$profiles
        agents        = [pscustomobject]$agents
        providers     = (ConvertTo-HarnessProviderRecords -Raw (Get-ConfigValue $raw "providers" $null) -Ollama $ollamaRecord)
        spend         = $spend
        limits        = (ConvertTo-HarnessLimits -Raw (Get-ConfigValue $raw "limits" $null))
        warnings      = $warnings.ToArray()
    }
    $registry.PSObject.TypeNames.Insert(0, "Harness.Registry")
    return $registry
}

# Reads the configuration file (v1 or v2) and returns the normalized v2 registry.
function Get-HarnessRegistry {
    param([Parameter(Mandatory = $true)][string]$ConfigPath)

    return ConvertTo-HarnessRegistry -Config (Get-HarnessConfig -ConfigPath $ConfigPath)
}

# Distinct profile models, in profile order (case-insensitive). Callers wrap the
# call in @() so that zero or one model still gives an array.
function Get-HarnessRegistryModels {
    param([Parameter(Mandatory = $true)]$Registry)

    $seen = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    $models = New-Object 'System.Collections.Generic.List[string]'
    foreach ($entry in $Registry.profiles.PSObject.Properties) {
        $model = [string]$entry.Value.model
        if (-not [string]::IsNullOrWhiteSpace($model) -and $seen.Add($model)) { $models.Add($model) }
    }
    return $models.ToArray()
}

# defaults.options, then the profile's options, then num_ctx = contextWindow. For a profile
# of a provider of another type than ollama (F-03, FR-701 item 3): only the profile's own
# option keys that the type's whitelist names, and no num_ctx.
function Get-HarnessEffectiveOptions {
    param($Registry, $Profile)

    $provider = Get-HarnessProfileProvider -Registry $Registry -Profile $Profile
    if ($null -ne $Profile -and $null -ne $provider -and [string]$provider.type -cne "ollama") {
        $sent = [ordered]@{}
        $whitelist = Get-HarnessProviderOptionWhitelist -Type ([string]$provider.type)
        if (Test-HarnessObject $Profile.options) {
            foreach ($entry in $Profile.options.PSObject.Properties) {
                if ($whitelist -ccontains $entry.Name) { $sent[$entry.Name] = $entry.Value }
            }
        }
        return [pscustomobject]$sent
    }

    $merged = [ordered]@{}
    $sources = @($Registry.defaults.options)
    if ($null -ne $Profile) { $sources += $Profile.options }
    foreach ($source in $sources) {
        if (-not (Test-HarnessObject $source)) { continue }
        foreach ($entry in $source.PSObject.Properties) { $merged[$entry.Name] = $entry.Value }
    }
    if ($null -ne $Profile -and $null -ne $Profile.contextWindow) { $merged["num_ctx"] = $Profile.contextWindow }
    return [pscustomobject]$merged
}

# Resolves the model and its parameters (XR-02, FR-104). Sends nothing.
function Resolve-HarnessExecution {
    param(
        [Parameter(Mandatory = $true)][string]$Agent,
        [Parameter(Mandatory = $true)]$Registry,
        [string]$Model,
        [string]$Profile
    )

    $modelBound = $PSBoundParameters.ContainsKey('Model')
    $profileBound = $PSBoundParameters.ContainsKey('Profile')

    if ($modelBound -and $profileBound) {
        throw "invalid_arguments: -Model and -Profile cannot be used together."
    }

    $warnings = New-Object 'System.Collections.Generic.List[string]'
    $profileName = ""
    $parametersFrom = ""
    $source = ""
    $resolvedModel = $null

    $override = $null
    if ($modelBound) {
        $override = @{ Model = $Model; Source = "explicit-model" }
    }
    elseif (-not $profileBound -and -not [string]::IsNullOrWhiteSpace($env:AI_HARNESS_MODEL)) {
        $override = @{ Model = $env:AI_HARNESS_MODEL; Source = "env" }
    }

    $agentEntry = Get-HarnessMember $Registry.agents $Agent
    $agentProfile = ""
    if ($agentEntry) { $agentProfile = [string]$agentEntry.Value.profile }
    $defaultProfile = [string]$Registry.defaults.profile

    if ($profileBound) {
        if ($null -eq (Get-HarnessMember $Registry.profiles $Profile)) {
            throw "registry_invalid: unknown_profile (-Profile '$Profile' is not a profile)"
        }
        $profileName = (Get-HarnessMember $Registry.profiles $Profile).Name
        $parametersFrom = $profileName
        $source = "explicit-profile"
    }
    elseif ($null -ne $override) {
        $resolvedModel = $override.Model
        $source = $override.Source

        $sameModel = @()
        if (-not [string]::IsNullOrWhiteSpace($resolvedModel)) {
            $sameModel = @($Registry.profiles.PSObject.Properties | Where-Object { [string]$_.Value.model -ieq $resolvedModel })
        }

        if ($sameModel.Count -eq 1) {
            $profileName = $sameModel[0].Name
            $parametersFrom = $profileName
        }
        else {
            if ($sameModel.Count -eq 0) { $warnings.Add("unregistered_model_override") }
            foreach ($candidate in @($agentProfile, $defaultProfile)) {
                if ($candidate -and $null -ne (Get-HarnessMember $Registry.profiles $candidate)) {
                    $parametersFrom = (Get-HarnessMember $Registry.profiles $candidate).Name
                    break
                }
            }
        }
    }
    elseif ($agentProfile) {
        if ($null -eq (Get-HarnessMember $Registry.profiles $agentProfile)) {
            throw "registry_invalid: agent_profile (agents.$Agent.profile '$agentProfile' is not a profile)"
        }
        $profileName = (Get-HarnessMember $Registry.profiles $agentProfile).Name
        $parametersFrom = $profileName
        $source = "agent"
    }
    elseif ($defaultProfile) {
        if ($null -eq (Get-HarnessMember $Registry.profiles $defaultProfile)) {
            throw "registry_invalid: defaults_profile (defaults.profile '$defaultProfile' is not a profile)"
        }
        $profileName = (Get-HarnessMember $Registry.profiles $defaultProfile).Name
        $parametersFrom = $profileName
        $source = "default"
    }
    else {
        throw "No model configured. Use -Model, set AI_HARNESS_MODEL, or define defaultModel in .ai\config.json."
    }

    $parameters = $null
    if ($parametersFrom) { $parameters = $Registry.profiles.$parametersFrom }
    if ($null -eq $override) { $resolvedModel = [string]$parameters.model }

    $timeoutSec = $Registry.defaults.timeoutSec
    if ($null -ne $parameters -and $null -ne $parameters.timeoutSec) { $timeoutSec = $parameters.timeoutSec }

    $think = "default"
    if ($null -ne $parameters) { $think = $parameters.think }

    return [pscustomobject][ordered]@{
        agent                = $Agent
        profile              = $profileName
        model                = $resolvedModel
        modelSource          = $source
        parametersFrom       = $parametersFrom
        contextWindow        = $(if ($null -ne $parameters) { $parameters.contextWindow } else { $null })
        timeoutSec           = $timeoutSec
        reservedOutputTokens = $(if ($null -ne $parameters) { $parameters.reservedOutputTokens } else { $null })
        options              = (Get-HarnessEffectiveOptions -Registry $Registry -Profile $parameters)
        think                = $think
        warnings             = $warnings.ToArray()
    }
}

# Compatibility wrapper: same parameters and behavior as before the registry.
# -Config is the object returned by Get-HarnessConfig (v1 or v2).
function Resolve-HarnessModel {
    param(
        [Parameter(Mandatory = $true)][string]$Agent,
        [bool]$ModelWasProvided,
        [string]$ExplicitModel,
        $Config
    )

    # An explicit model is returned unchanged, even when blank: callers validate it.
    if ($ModelWasProvided) { return $ExplicitModel }

    $registry = ConvertTo-HarnessRegistry -Config $Config
    return [string](Resolve-HarnessExecution -Agent $Agent -Registry $registry).model
}
