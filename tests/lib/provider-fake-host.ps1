<#
.SYNOPSIS
    Phase 7 fake host (FR-702, NFR-705): an injected -Transport for the provider calls of
    scripts\lib\providers.ps1, dot-sourced by scripts\test-providers.ps1.

.DESCRIPTION
    Reset-ProviderFake takes a literal list of answers. $script:ProviderFakeTransport is the
    script block given to Invoke-AgentModel -Transport: each call records the request and
    returns the next answer as a transport record { ok, response, httpStatus, failure,
    responseHeaders }, as the real transport would (a 2xx answer has no httpStatus).

    What is recorded of a request: Url, Method, Purpose, TimeoutSec, the header names in
    order, the body text (UTF-8) and the parsed body. Header values are never recorded:
    only, per header, whether its value contains the canary set by Reset-ProviderFake
    (AC-707: the fake transport saw the canary in exactly the documented header).

    Answer items (hashtables):
      @{ Status = 200; Json = '<literal JSON text>'; Headers = @{ 'retry-after' = '3' } }
      @{ Unreachable = $true }      a connection failure (webStatus ConnectFailure)
      @{ Timeout = $true }          a timeout (webStatus Timeout)
      @{ Throw = $true }            the transport throws
    When the list is used up, the call counts as a violation and gets a failure record.

    Tripwire: Invoke-RestMethod is shadowed by a function that counts the call and throws,
    so a provider path that reached a real HTTP call would be counted
    ($script:ProviderFakeTripwire) and the suite fails on it. The D-717 tests reach it on
    purpose through the default transport and take their own count back.
#>

$script:ProviderFake = $null
$script:ProviderFakeTripwire = 0
$script:ProviderFakeViolationsTotal = 0

function Reset-ProviderFake {
    param([object[]]$Answers = @(), [string]$Canary = "")

    $queue = New-Object 'System.Collections.Generic.Queue[object]'
    foreach ($answer in @($Answers)) { if ($null -ne $answer) { $queue.Enqueue($answer) } }
    $script:ProviderFake = [pscustomobject]@{
        Requests   = New-Object 'System.Collections.Generic.List[object]'
        Answers    = $queue
        Sleeps     = New-Object 'System.Collections.Generic.List[int]'
        Retries    = New-Object 'System.Collections.Generic.List[string]'
        Violations = 0
        Canary     = $Canary
    }
}

function Invoke-ProviderFakeTransport {
    param([hashtable]$Request)

    $state = $script:ProviderFake
    $headerNames = New-Object 'System.Collections.Generic.List[string]'
    $canaryHeaders = New-Object 'System.Collections.Generic.List[string]'
    if ($null -ne $Request.Headers) {
        foreach ($name in @($Request.Headers.Keys)) {
            $headerNames.Add([string]$name)
            $value = [string]$Request.Headers[$name]
            if ($state.Canary.Length -gt 0 -and $value.IndexOf($state.Canary, [System.StringComparison]::Ordinal) -ge 0) { $canaryHeaders.Add([string]$name) }
        }
    }
    $bodyText = $null
    $body = $null
    if ($Request.Body -is [byte[]]) {
        $bodyText = (New-Object System.Text.UTF8Encoding($false)).GetString($Request.Body)
        try { $body = $bodyText | ConvertFrom-Json } catch { $body = $null }
    }
    $state.Requests.Add([pscustomobject]@{
            Url           = [string]$Request.Url
            Method        = [string]$Request.Method
            Purpose       = [string]$Request.Purpose
            TimeoutSec    = $Request.TimeoutSec
            HeaderNames   = $headerNames.ToArray()
            CanaryHeaders = $canaryHeaders.ToArray()
            BodyText      = $bodyText
            Body          = $body
            RequestKeys   = (@($Request.Keys | ForEach-Object { [string]$_ }) | Sort-Object) -join ","
        })

    if ($state.Answers.Count -eq 0) {
        $state.Violations++
        $script:ProviderFakeViolationsTotal++
        return [pscustomobject][ordered]@{ ok = $false; response = $null; httpStatus = $null; failure = [pscustomobject][ordered]@{ exceptionType = "fake_answers_used_up"; webStatus = $null; body = $null }; responseHeaders = [ordered]@{} }
    }
    $answer = $state.Answers.Dequeue()
    if ($answer.ContainsKey("Throw")) { throw "fake transport failure" }
    $headers = [ordered]@{}
    if ($answer.ContainsKey("Headers")) { foreach ($key in $answer.Headers.Keys) { $headers[([string]$key).ToLowerInvariant()] = [string]$answer.Headers[$key] } }
    if ($answer.ContainsKey("Unreachable")) {
        return [pscustomobject][ordered]@{ ok = $false; response = $null; httpStatus = $null; failure = [pscustomobject][ordered]@{ exceptionType = "System.Net.WebException"; webStatus = "ConnectFailure"; body = $null }; responseHeaders = $headers }
    }
    if ($answer.ContainsKey("Timeout")) {
        return [pscustomobject][ordered]@{ ok = $false; response = $null; httpStatus = $null; failure = [pscustomobject][ordered]@{ exceptionType = "System.Net.WebException"; webStatus = "Timeout"; body = $null }; responseHeaders = $headers }
    }
    $status = [int]$answer.Status
    $json = $null
    if ($answer.ContainsKey("Json")) { $json = [string]$answer.Json }
    if ($status -ge 200 -and $status -le 299) {
        return [pscustomobject][ordered]@{ ok = $true; response = ($json | ConvertFrom-Json); httpStatus = $null; failure = $null; responseHeaders = $headers }
    }
    return [pscustomobject][ordered]@{ ok = $false; response = $null; httpStatus = $status; failure = [pscustomobject][ordered]@{ exceptionType = "System.Net.WebException"; webStatus = "ProtocolError"; body = $json }; responseHeaders = $headers }
}

$script:ProviderFakeTransport = { param([hashtable]$Request) Invoke-ProviderFakeTransport -Request $Request }
$script:ProviderFakeSleep = { param($Seconds) $script:ProviderFake.Sleeps.Add([int]$Seconds) }
$script:ProviderFakeOnRetry = { param($NextAttempt, $Limit, $Category, $Wait) $script:ProviderFake.Retries.Add("$NextAttempt/$Limit $Category $Wait") }

# The tripwire: a real HTTP call from the provider path is counted and refused. It keeps
# the names of the parameters it was given and the header names, never a value (D-717).
$script:ProviderFakeTripwireCalls = New-Object 'System.Collections.Generic.List[object]'
function Invoke-RestMethod {
    param($Uri, $Method, $TimeoutSec, $ContentType, $Body, $Headers,
        [Parameter(ValueFromRemainingArguments = $true)]$Rest)
    $script:ProviderFakeTripwire++
    $headerNames = @()
    if ($null -ne $Headers) { $headerNames = @($Headers.Keys | ForEach-Object { [string]$_ }) }
    $script:ProviderFakeTripwireCalls.Add([pscustomobject]@{
            Bound       = (@($PSBoundParameters.Keys | ForEach-Object { [string]$_ }) | Sort-Object) -join ","
            ContentType = [string]$ContentType
            HeaderNames = $headerNames -join ","
        })
    throw "tripwire: the real Invoke-RestMethod was reached"
}
