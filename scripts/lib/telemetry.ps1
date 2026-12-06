# Telemetry writer (Phase 0 14 columns; Phase 2 WP-2B2: version 2, 31 columns, FR-216).
#
# Every record has the 14 legacy columns in the same order, then, appended in this
# order: schema_version, call_id, profile, model_source, transport, model_called,
# attempts, error_category, http_status, done_reason, thinking_chars, think_sent,
# timeout_sec, context_window, prompt_chars, est_prompt_tokens, warnings.
#
# All parameters after -Status are optional, so the legacy call
#   Write-HarnessModelTelemetry -Root -Agent -Model -StartedAt -Status
# still works and writes a version 2 record with the defaults below.
#   Not measured numbers (attempts, http_status, thinking_chars, timeout_sec,
#   context_window, prompt_chars, est_prompt_tokens): written as an empty string.
#   Strings not given: empty. model_called: true unless -ModelCalled $false.
#   transport: blocking unless given. warnings: codes joined by ';'.
# error column: "<category>: <detail>" when -ErrorCategory is given (the detail is
#   -ErrorMessage), else -ErrorMessage alone. CR and LF are each replaced by a space
#   and the text is cut at 500 characters (a surrogate pair is never split). The
#   writer never reads Exception.Message: the caller passes the detail.
# call_id is a new GUID unless -CallId is given (the engine passes its own, so that
# meta.callId equals call_id); it is never the run id. run_id is AI_HARNESS_RUN_ID or a GUID.
#
# Phase 7 package C (FR-712): schema_version 3. Appended after warnings, in this order:
# provider, provider_type, location, input_tokens, output_tokens, cache_read_tokens,
# cache_write_tokens, reasoning_tokens, cost_usd, cost_source, escalation_step, egress.
# Every v2 field keeps its name, order and value. Not given: provider, provider_type and
# location come from the call context of the step ($script:HarnessTelemetryCallContext), else
# ollama / ollama / local; for an ollama provider input_tokens and output_tokens are
# prompt_eval_count and eval_count; cost_usd is 0 for a local call and null otherwise;
# cost_source none; escalation_step the step of the context or null; egress true only
# for a remote call that was made. A number not known is null. No credential and no
# header value is ever a field (FR-706).
#
# Files: JSONL always gets the new keys. CSV (FR-712, F-16): v3 rows go only to
# logs\model-calls.v3.csv: created with the version 3 header when missing, appended when
# its first line equals that header (a leading BOM ignored), else the row is skipped
# with a warning. logs\model-calls.csv (v1) and logs\model-calls.v2.csv (v2) are never
# written again. A telemetry failure never fails a call: it is a warning.

# The provider and the escalation step of the calls of one step (FR-712): a hashtable
# { Provider, ProviderType, Location, EscalationStep } that Initialize-AgentStep
# (lib\providers.ps1) sets in the child script, plus CostUsd and CostSource that the
# spend meter of a remote Ollama server adds after its settle; $null outside a step.
$script:HarnessTelemetryCallContext = $null

# ---------------------------------------------------------------------------
# Phase 3 A1 (FR-311 c, FR-307 reader, D-308): one named mutex around the whole file
# section, one FileStream append per file, a locked reader. Bytes written equal what
# Add-Content -Encoding UTF8 wrote (BOM only when the file is empty, CRLF).
# Phase 3 B6 (FR-311 c option (a), gate findings 3, 7, 8): one deadline per writer call,
# FileSystemRights.AppendData for the append, a short CSV retry then a skipped row.
# ---------------------------------------------------------------------------

# The resolved long path of a directory: absolute, 8.3 components expanded,
# trailing separators trimmed (the root keeps its one).
function Get-HarnessLongPath {
    param([Parameter(Mandatory = $true)][string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path)
    $rootPart = [System.IO.Path]::GetPathRoot($full)
    $rest = $full.Substring($rootPart.Length).Trim([char]'\', [char]'/')
    $current = $rootPart
    if ($rest.Length -eq 0) { return $current }
    foreach ($component in ($rest -split "[\\/]")) {
        if ($component.Length -eq 0) { continue }
        $long = $component
        try {
            $found = @([System.IO.Directory]::GetFileSystemEntries($current, $component))
            if ($found.Count -ge 1) { $long = [System.IO.Path]::GetFileName([string]$found[0]) }
        }
        catch { $long = $component }
        $current = Join-Path $current $long
    }
    return $current
}

# Global\AiHarnessTelemetry-<first 16 hex of SHA-256 of the lower-cased resolved log directory>.
function Get-HarnessTelemetryMutexName {
    param([Parameter(Mandatory = $true)][string]$LogDir)

    $key = (Get-HarnessLongPath -Path $LogDir).ToLowerInvariant()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($key)) }
    finally { $sha.Dispose() }
    $hex = [System.BitConverter]::ToString($hash).Replace("-", "").ToLowerInvariant()
    return "Global\AiHarnessTelemetry-" + $hex.Substring(0, 16)
}

# Takes the telemetry mutex, waiting up to WaitMs. Acquired is true also for an
# abandoned mutex; Unavailable is true when the name is refused or the wait is spent.
# No Local\ fallback.
function Enter-HarnessTelemetryLock {
    param([Parameter(Mandatory = $true)][string]$LogDir, [int]$WaitMs = 10000)

    $state = [pscustomobject]@{ Mutex = $null; Acquired = $false; Unavailable = $false }
    try {
        $state.Mutex = New-Object System.Threading.Mutex -ArgumentList $false, (Get-HarnessTelemetryMutexName -LogDir $LogDir)
    }
    catch {
        $state.Unavailable = $true
        return $state
    }
    try {
        $state.Acquired = $state.Mutex.WaitOne([Math]::Max(0, $WaitMs))
    }
    catch [System.Threading.AbandonedMutexException] {
        $state.Acquired = $true
    }
    if (-not $state.Acquired) {
        $state.Unavailable = $true
        $state.Mutex.Dispose()
        $state.Mutex = $null
    }
    return $state
}

function Exit-HarnessTelemetryLock {
    param($State)

    if ($null -ne $State -and $null -ne $State.Mutex) {
        try { if ($State.Acquired) { $State.Mutex.ReleaseMutex() } } catch { }
        $State.Mutex.Dispose()
        $State.Mutex = $null
        $State.Acquired = $false
    }
}

# Appends the lines as UTF-8 with CRLF line ends through one FileStream (Append,
# FileSystemRights.AppendData, FileShare.ReadWrite) in a single write; the BOM is added
# only when the file is empty or new. AppendData without WriteData makes the OS put every
# write at the end of the file, also when another writer appends without the mutex (B6,
# gate finding 7). An IOException is retried every 25 ms until RetryMs is spent; there is
# always one attempt (RetryMs 0 or less: exactly one).
function Add-HarnessTelemetryText {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string[]]$Lines,
        [string]$Prefix = "",
        [int]$RetryMs = 10000
    )

    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            $stream = New-Object System.IO.FileStream -ArgumentList $Path, ([System.IO.FileMode]::Append), ([System.Security.AccessControl.FileSystemRights]::AppendData), ([System.IO.FileShare]::ReadWrite), 4096, ([System.IO.FileOptions]::None)
            try {
                $text = $Prefix + ((@($Lines) | ForEach-Object { "$_`r`n" }) -join "")
                $bytes = $utf8.GetBytes($text)
                if ($stream.Length -eq 0) { $bytes = [byte[]](@(0xEF, 0xBB, 0xBF) + $bytes) }
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush()
            }
            finally { $stream.Dispose() }
            return
        }
        catch {
            # B6: the constructor's IOException arrives wrapped (MethodInvocationException).
            # Typed catch clauses stop telling the wrapped types apart once PowerShell
            # compiles this loop (after about 16 passes a sharing violation matched
            # PathTooLongException, so the retry ended after about 0.6 s whatever RetryMs
            # was); the chain of inner exceptions is searched instead.
            $ioError = $_.Exception
            while ($null -ne $ioError -and -not ($ioError -is [System.IO.IOException])) { $ioError = $ioError.InnerException }
            if ($null -eq $ioError -or $ioError -is [System.IO.DirectoryNotFoundException] -or $ioError -is [System.IO.PathTooLongException]) { throw }
            if ($watch.ElapsedMilliseconds -ge $RetryMs) { throw }
            [System.Threading.Thread]::Sleep(25)
        }
    }
}

# FR-307 reader. Reads logs\model-calls.jsonl from byte FromOffset under the telemetry
# mutex (FileShare.ReadWrite, IOException retried), drops a leading BOM and returns
# { Exists, Length, Lines, LockTimedOut }. Length is the file length that was read, the
# next FromOffset. -LengthOnly returns the length without reading the bytes. When the
# lock cannot be taken it reads unlocked and sets LockTimedOut (the caller adds the
# warning telemetry_lock_timeout).
function Read-HarnessModelTelemetry {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [long]$FromOffset = 0,
        [switch]$LengthOnly,
        [int]$LockWaitMs = 10000
    )

    $logDir = Join-Path $Root "logs"
    $path = Join-Path $logDir "model-calls.jsonl"
    $result = [pscustomobject]@{ Exists = $false; Length = 0L; Lines = @(); LockTimedOut = $false }
    if (-not (Test-Path -LiteralPath $logDir)) { return $result }

    $lock = Enter-HarnessTelemetryLock -LogDir $logDir -WaitMs $LockWaitMs
    try {
        $result.LockTimedOut = [bool]$lock.Unavailable
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        while ($true) {
            try {
                if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $result }
                $stream = New-Object System.IO.FileStream -ArgumentList $path, ([System.IO.FileMode]::Open), ([System.IO.FileAccess]::Read), ([System.IO.FileShare]::ReadWrite)
                try {
                    $length = $stream.Length
                    $start = [Math]::Min([Math]::Max($FromOffset, 0L), $length)
                    $bytes = New-Object byte[] $(if ($LengthOnly) { 0 } else { $length - $start })
                    if (-not $LengthOnly -and $bytes.Length -gt 0) {
                        [void]$stream.Seek($start, [System.IO.SeekOrigin]::Begin)
                        $got = 0
                        while ($got -lt $bytes.Length) {
                            $n = $stream.Read($bytes, $got, $bytes.Length - $got)
                            if ($n -le 0) { break }
                            $got += $n
                        }
                    }
                }
                finally { $stream.Dispose() }
                $skip = 0
                if ($start -eq 0 -and $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $skip = 3 }
                $result.Exists = $true
                $result.Length = [long]$length
                if (-not $LengthOnly) {
                    $text = (New-Object System.Text.UTF8Encoding($false)).GetString($bytes, $skip, $bytes.Length - $skip)
                    $result.Lines = @($text -split "\r?\n" | Where-Object { $_.Length -gt 0 })
                }
                return $result
            }
            catch {
                # B7: as in Add-HarnessTelemetryText (B6). The IOException of the FileStream
                # constructor arrives wrapped, and typed catch clauses misfire once PowerShell
                # compiles this loop (after about 16 passes a sharing violation matched a
                # not-found clause and the reader returned Exists = false after about 0.6 s,
                # whatever -LockWaitMs was). The chain of inner exceptions is searched instead.
                $ioError = $_.Exception
                while ($null -ne $ioError -and -not ($ioError -is [System.IO.IOException])) { $ioError = $ioError.InnerException }
                if ($null -eq $ioError) { throw }
                if ($ioError -is [System.IO.FileNotFoundException] -or $ioError -is [System.IO.DirectoryNotFoundException]) { return $result }
                if ($watch.ElapsedMilliseconds -ge $LockWaitMs) { throw }
                [System.Threading.Thread]::Sleep(25)
            }
        }
    }
    finally { Exit-HarnessTelemetryLock -State $lock }
}

function Write-HarnessModelTelemetry {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Agent,
        [Parameter(Mandatory = $true)][string]$Model,
        [Parameter(Mandatory = $true)][datetime]$StartedAt,
        [Parameter(Mandatory = $true)][string]$Status,
        $Response = $null,
        [string]$ErrorMessage = "",
        [string]$Profile = "",
        [string]$ModelSource = "",
        [string]$Transport = "blocking",
        [bool]$ModelCalled = $true,
        [Nullable[long]]$Attempts = $null,
        [string]$ErrorCategory = "",
        [Nullable[long]]$HttpStatus = $null,
        [string]$DoneReason = "",
        [Nullable[long]]$ThinkingChars = $null,
        [string]$ThinkSent = "",
        [Nullable[long]]$TimeoutSec = $null,
        [Nullable[long]]$ContextWindow = $null,
        [Nullable[long]]$PromptChars = $null,
        [Nullable[long]]$EstPromptTokens = $null,
        [string[]]$Warnings = @(),
        [string]$CallId = "",
        [int]$LockWaitMs = 10000,
        [string]$Provider = "",
        [string]$ProviderType = "",
        [string]$Location = "",
        [Nullable[long]]$InputTokens = $null,
        [Nullable[long]]$OutputTokens = $null,
        [Nullable[long]]$CacheReadTokens = $null,
        [Nullable[long]]$CacheWriteTokens = $null,
        [Nullable[long]]$ReasoningTokens = $null,
        [Nullable[double]]$CostUsd = $null,
        [string]$CostSource = "",
        [Nullable[long]]$EscalationStep = $null,
        [Nullable[bool]]$Egress = $null
    )

    try {
        $logDir = Join-Path $Root "logs"

        if (-not (Test-Path $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force |
                Out-Null
        }

        $endedAt = [datetime]::UtcNow
        $durationMs = [long][math]::Round(
            ($endedAt - $StartedAt.ToUniversalTime()).TotalMilliseconds, 0
        )

        $runId = if (-not [string]::IsNullOrWhiteSpace($env:AI_HARNESS_RUN_ID)) {
            $env:AI_HARNESS_RUN_ID
        }
        else {
            [guid]::NewGuid().ToString()
        }

        # error column
        $errorText = [string]$ErrorMessage
        if ($ErrorCategory.Length -gt 0) {
            $errorText = if ($errorText.Length -gt 0) { "${ErrorCategory}: $errorText" } else { $ErrorCategory }
        }
        $errorText = $errorText -replace "[\r\n]", " "
        if ($errorText.Length -gt 500) {
            $cut = 500
            if ([char]::IsHighSurrogate($errorText[$cut - 1])) { $cut = 499 }
            $errorText = $errorText.Substring(0, $cut)
        }

        if ($DoneReason.Length -eq 0 -and $null -ne $Response -and $null -ne $Response.PSObject.Properties["done_reason"] -and $null -ne $Response.done_reason) {
            $DoneReason = [string]$Response.done_reason
        }

        # FR-712: the appended fields, from the parameters, then the step's call context.
        $context = $script:HarnessTelemetryCallContext
        $fromContext = {
            param([string]$Given, [string]$Name, [string]$Default)
            if ($Given.Length -gt 0) { return $Given }
            if ($null -ne $context -and -not [string]::IsNullOrEmpty([string]$context[$Name])) { return [string]$context[$Name] }
            return $Default
        }
        $providerValue = & $fromContext $Provider 'Provider' 'ollama'
        $providerTypeValue = & $fromContext $ProviderType 'ProviderType' 'ollama'
        $locationValue = & $fromContext $Location 'Location' 'local'
        $inputValue = $InputTokens
        $outputValue = $OutputTokens
        if ($providerTypeValue -ceq 'ollama' -and $null -eq $inputValue) { $inputValue = $Response.prompt_eval_count }
        if ($providerTypeValue -ceq 'ollama' -and $null -eq $outputValue) { $outputValue = $Response.eval_count }
        $costValue = $CostUsd
        if ($null -eq $costValue -and $null -ne $context -and $null -ne $context['CostUsd']) { $costValue = [double]$context['CostUsd'] }
        if ($null -eq $costValue -and $locationValue -ceq 'local') { $costValue = 0 }
        $costSourceValue = & $fromContext $CostSource 'CostSource' 'none'
        $stepValue = $EscalationStep
        if ($null -eq $stepValue -and $null -ne $context -and $null -ne $context['EscalationStep']) { $stepValue = [long]$context['EscalationStep'] }
        $egressValue = $Egress
        if ($null -eq $egressValue) { $egressValue = ($locationValue -ceq 'remote' -and $ModelCalled) }

        $record = [pscustomobject][ordered]@{
            timestamp_utc           = $endedAt.ToString("o")
            run_id                  = $runId
            agent                   = $Agent
            model                   = $Model
            status                  = $Status
            started_at_utc          = $StartedAt.ToUniversalTime().ToString("o")
            duration_ms             = $durationMs
            total_duration_ns       = $Response.total_duration
            load_duration_ns        = $Response.load_duration
            prompt_eval_count       = $Response.prompt_eval_count
            prompt_eval_duration_ns = $Response.prompt_eval_duration
            eval_count              = $Response.eval_count
            eval_duration_ns        = $Response.eval_duration
            error                   = $errorText
            schema_version          = 3
            call_id                 = $(if ([string]::IsNullOrWhiteSpace($CallId)) { [guid]::NewGuid().ToString() } else { $CallId })
            profile                 = $Profile
            model_source            = $ModelSource
            transport               = $Transport
            model_called            = $ModelCalled
            attempts                = $(if ($null -eq $Attempts) { "" } else { [long]$Attempts })
            error_category          = $ErrorCategory
            http_status             = $(if ($null -eq $HttpStatus) { "" } else { [long]$HttpStatus })
            done_reason             = $DoneReason
            thinking_chars          = $(if ($null -eq $ThinkingChars) { "" } else { [long]$ThinkingChars })
            think_sent              = $ThinkSent
            timeout_sec             = $(if ($null -eq $TimeoutSec) { "" } else { [long]$TimeoutSec })
            context_window          = $(if ($null -eq $ContextWindow) { "" } else { [long]$ContextWindow })
            prompt_chars            = $(if ($null -eq $PromptChars) { "" } else { [long]$PromptChars })
            est_prompt_tokens       = $(if ($null -eq $EstPromptTokens) { "" } else { [long]$EstPromptTokens })
            warnings                = (@($Warnings | Where-Object { $_ -ne $null -and "$_".Length -gt 0 }) -join ";")
            provider                = $providerValue
            provider_type           = $providerTypeValue
            location                = $locationValue
            input_tokens            = $inputValue
            output_tokens           = $outputValue
            cache_read_tokens       = $CacheReadTokens
            cache_write_tokens      = $CacheWriteTokens
            reasoning_tokens        = $ReasoningTokens
            cost_usd                = $costValue
            cost_source             = $costSourceValue
            escalation_step         = $stepValue
            egress                  = [bool]$egressValue
        }

        $jsonlPath = Join-Path $logDir "model-calls.jsonl"
        $csvV3Path = Join-Path $logDir "model-calls.v3.csv"

        # CSV copy: booleans as true/false (ConvertTo-Csv would write True/False).
        $csvFields = [ordered]@{}
        foreach ($property in $record.PSObject.Properties) {
            $value = $property.Value
            if ($value -is [bool]) { $value = $value.ToString().ToLowerInvariant() }
            # D-725: a cost in fixed decimal notation with the invariant culture (0.00003), never 3E-05.
            elseif ($property.Name -ceq 'cost_usd' -and ($value -is [double] -or $value -is [single] -or $value -is [decimal])) {
                $value = ([decimal]$value).ToString([System.Globalization.CultureInfo]::InvariantCulture)
            }
            $csvFields[$property.Name] = $value
        }
        $csvLines = @(([pscustomobject]$csvFields) | ConvertTo-Csv -NoTypeInformation)
        $v3Header = [string]$csvLines[0]

        # First line of an existing CSV, a leading BOM ignored. Shared read (FileShare
        # ReadWrite), so a program that holds the file open for writing does not block it.
        $readHeader = {
            param([string]$Path)
            $file = New-Object System.IO.FileStream -ArgumentList $Path, ([System.IO.FileMode]::Open), ([System.IO.FileAccess]::Read), ([System.IO.FileShare]::ReadWrite)
            try {
                $reader = New-Object System.IO.StreamReader -ArgumentList $file, $true
                $line = $reader.ReadLine()
                if ($null -eq $line) { return "" }
                return $line.TrimStart([char]0xFEFF)
            }
            finally { $file.Dispose() }
        }

        # File section under the named mutex (FR-311 c): JSONL append, CSV header
        # decision, CSV append. A refused name or a spent wait warns and writes anyway;
        # the FileStream retry covers the overlap.
        # B6 (owner decision, gate 3A option (a)): ONE deadline per call. -LockWaitMs covers
        # the mutex wait and the file writes together: the JSONL gets what the wait left
        # (at least one attempt), the CSV a short retry of at most 1 s within the same
        # deadline, after which its row is skipped with a warning (a CSV that another
        # program holds open denying write sharing never stalls the JSONL or fails the call).
        $deadline = [System.Diagnostics.Stopwatch]::StartNew()
        $lock = Enter-HarnessTelemetryLock -LogDir $logDir -WaitMs $LockWaitMs
        try {
            if ($lock.Unavailable) {
                Write-Warning "Telemetry lock not taken (name refused or wait spent); writing without it."
            }

            $jsonlRetryMs = [int][Math]::Max(0, $LockWaitMs - $deadline.ElapsedMilliseconds)
            Add-HarnessTelemetryText -Path $jsonlPath -Lines @($record | ConvertTo-Json -Depth 5 -Compress) -RetryMs $jsonlRetryMs

            $csvRetryMs = [int][Math]::Min(1000, [Math]::Max(0, $LockWaitMs - $deadline.ElapsedMilliseconds))
            $csvWatch = [System.Diagnostics.Stopwatch]::StartNew()
            while ($true) {
                try {
                    $target = $null
                    if (-not (Test-Path -LiteralPath $csvV3Path)) {
                        $target = $csvV3Path
                    }
                    elseif ((& $readHeader $csvV3Path) -ceq $v3Header) {
                        $target = $csvV3Path
                    }
                    else {
                        Write-Warning "Telemetry CSV row skipped: model-calls.v3.csv does not have the version 3 header."
                    }

                    if ($null -ne $target) {
                        if (Test-Path -LiteralPath $target) {
                            # A file without a final newline (edited by hand, or cut by a crash) would
                            # have the new row joined to its last row (final QA N-10): the last byte
                            # is read and a line end is put in front of the row, in the same single
                            # write, when it is missing. A last byte of 0 is a UTF-16 file, which is
                            # left as it is (as before).
                            $lastByte = -1
                            $tail = [System.IO.File]::Open($target, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                            try {
                                if ($tail.Length -gt 0) {
                                    [void]$tail.Seek(-1, [System.IO.SeekOrigin]::End)
                                    $lastByte = $tail.ReadByte()
                                }
                            }
                            finally { $tail.Dispose() }
                            $lineEnd = ""
                            if ($lastByte -gt 0 -and $lastByte -ne 10) {
                                $lineEnd = if ($lastByte -eq 13) { "`n" } else { "`r`n" }
                            }
                            Add-HarnessTelemetryText -Path $target -Lines @($csvLines | Select-Object -Skip 1) -Prefix $lineEnd -RetryMs 0
                        }
                        else {
                            Add-HarnessTelemetryText -Path $target -Lines @($csvLines) -RetryMs 0
                        }
                    }
                    break
                }
                catch {
                    # As in Add-HarnessTelemetryText: the IOException arrives wrapped and typed
                    # catch clauses misfire once the loop is compiled, so the chain of inner
                    # exceptions is searched.
                    $ioError = $_.Exception
                    while ($null -ne $ioError -and -not ($ioError -is [System.IO.IOException])) { $ioError = $ioError.InnerException }
                    if ($null -eq $ioError -or $ioError -is [System.IO.DirectoryNotFoundException] -or $ioError -is [System.IO.PathTooLongException]) { throw }
                    if ($csvWatch.ElapsedMilliseconds -ge $csvRetryMs) {
                        Write-Warning "Telemetry CSV row skipped: the CSV file stayed locked (another program holds it open); the JSONL record was written."
                        break
                    }
                    [System.Threading.Thread]::Sleep(25)
                }
            }
        }
        finally { Exit-HarnessTelemetryLock -State $lock }
    }
    catch {
        Write-Warning "Telemetry logging failed: $($_.Exception.Message)"
    }
}
