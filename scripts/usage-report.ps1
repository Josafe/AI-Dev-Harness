<#
.SYNOPSIS
    Read-only usage report: how much of the work the local Ollama models do compared
    with Claude Code (specs\harness-usage-report.md, package A).

.DESCRIPTION
    Reads two local sources and changes nothing:
      - the local model telemetry  <root>\logs\model-calls.jsonl  (and the same file of
        every <root>\.claude\worktrees\<name>\logs\), de-duplicated by call_id;
      - the Claude Code transcripts under -ClaudeDir (default %USERPROFILE%\.claude\projects),
        only the folders of the harness key, its worktree keys and the -IncludeProject keys.

    It de-duplicates the transcript records (one API message appears in several records),
    totals tokens per source and model, prices them from the editable config
    (.ai\usage-report.json; prices are never in this script), and prints a text report or,
    with -Json, one JSON document. The headline shares are the share of OUTPUT tokens and
    the share of COST (cloud-equivalent of the local tokens). The share of all tokens is
    printed too, labelled: it is dominated by Claude's cache reads.

    Package B adds time and grouping views (FR-U07, FR-U08):
      - -Since / -Until select records by UTC time (since inclusive, until exclusive);
      - -GroupBy day|week|month adds one block per period (week starts Monday);
      - -ByPhase adds one block per phase of the config (phases[]: name and tag, or an "at"
        time that overrides the tag); the windows are APPROXIMATE: a tag date is the day it
        was set, not the day the work was done;
      - -BySession adds one row per Claude session id and kind, and one per local run id,
        with counts only (a short id and the project label; never any message content).
    The record is de-duplicated first and placed in a window by the time of its first
    sight, so a window never changes which message is a duplicate.

    PRIVACY (FR-U09): the output holds only counts, model names, dates, versions, session
    ids, run ids and short project labels. It never holds message or tool content, cwd, a git
    branch, an absolute path or the user name. Files are opened for reading only
    (FileShare.ReadWrite). The only other program run is the read-only git of -ByPhase.

    Only this script creates a file, and only with -OutFile under <root>\runs\ (never
    overwriting). Windows PowerShell 5.1 and .NET Framework only; no network, no other program.

    Exit codes: 0 report printed (warnings allowed); 2 error. Errors print a first line
    "ERROR: <category>: <text>" (invalid_arguments, config_unreadable, no_source).

.PARAMETER HarnessRoot
    Harness root. Default: the parent of the folder that holds this script.
.PARAMETER ClaudeDir
    Folder of the Claude Code project folders. Default: %USERPROFILE%\.claude\projects.
.PARAMETER Config
    Price and options file. Default: <root>\.ai\usage-report.json.
.PARAMETER IncludeProject
    Paths of other projects whose Claude transcripts are added (their key is derived from the path).
.PARAMETER Since
    UTC start (inclusive): a date (yyyy-MM-dd) or a time (yyyy-MM-ddTHH:mm:ssZ). Default: all time.
.PARAMETER Until
    UTC end (exclusive), same forms. Default: all time.
.PARAMETER GroupBy
    none (default), day, week (UTC, Monday first) or month: one block per period.
.PARAMETER ByPhase
    One block per phase of the config (approximate windows). With -GroupBy, phases win.
.PARAMETER BySession
    Add one row per Claude session id and kind, and one per local run id (counts only).
.PARAMETER Json
    Print one JSON document instead of the text report.
.PARAMETER OutFile
    Write the report to this new file instead of stdout; it must resolve under <root>\runs\.
#>
param(
    [string]$HarnessRoot,
    [string]$ClaudeDir,
    [string]$Config,
    [string[]]$IncludeProject,
    [string]$Since,
    [string]$Until,
    [string]$GroupBy,
    [switch]$ByPhase,
    [switch]$BySession,
    [switch]$Json,
    [string]$OutFile
)

$ErrorActionPreference = "Stop"

$script:LineLimit = 16777216      # a single line over this many characters is skipped (NFR-U02)
$script:Invariant = [System.Globalization.CultureInfo]::InvariantCulture

# ---------------------------------------------------------------------------
# Bounded line reader: one line in memory, a line over the limit is skipped
# ---------------------------------------------------------------------------

class LineSource {
    [System.IO.StreamReader] $Reader
    [char[]] $Buf
    [string] $Chunk = ""
    [int] $Pos = 0
    [int] $Max
    [bool] $Overflowed = $false
    [bool] $Done = $false

    LineSource([System.IO.StreamReader] $reader, [int] $max) {
        $this.Reader = $reader
        $this.Max = $max
        $this.Buf = New-Object char[] 262144
    }

    # Returns the next line, "" with Overflowed = $true for a line over the limit, $null at the end.
    # The newline search is String.IndexOf (native); a line is built only from the chunk pieces.
    [object] Next() {
        $this.Overflowed = $false
        if ($this.Done) { return $null }
        $sb = $null
        $over = $false
        $total = 0
        while ($true) {
            if ($this.Pos -ge $this.Chunk.Length) {
                $read = $this.Reader.Read($this.Buf, 0, $this.Buf.Length)
                $this.Pos = 0
                if ($read -le 0) {
                    $this.Done = $true
                    $this.Chunk = ""
                    if ($over) { $this.Overflowed = $true; return "" }
                    if ($null -eq $sb) { return $null }
                    return $sb.ToString()
                }
                $this.Chunk = New-Object System.String($this.Buf, 0, $read)
            }
            $idx = $this.Chunk.IndexOf([char]10, $this.Pos)
            $end = $this.Chunk.Length
            if ($idx -ge 0) { $end = $idx }
            $count = $end - $this.Pos
            if ($idx -ge 0 -and $null -eq $sb -and -not $over) {
                # the common case: the whole line lies inside this chunk
                $text = $this.Chunk.Substring($this.Pos, $count)
                $this.Pos = $idx + 1
                if ($count -gt $this.Max) { $this.Overflowed = $true; return "" }
                if ($text.EndsWith("`r")) { $text = $text.Substring(0, $text.Length - 1) }
                return $text
            }
            if (-not $over) {
                if ($null -eq $sb) { $sb = New-Object System.Text.StringBuilder }
                if (($total + $count) -gt $this.Max) { $over = $true; $sb = $null }
                else { [void]$sb.Append($this.Chunk, $this.Pos, $count); $total += $count }
            }
            if ($idx -ge 0) {
                $this.Pos = $idx + 1
                if ($over) { $this.Overflowed = $true; return "" }
                $text = $sb.ToString()
                if ($text.EndsWith("`r")) { $text = $text.Substring(0, $text.Length - 1) }
                return $text
            }
            $this.Pos = $this.Chunk.Length
        }
        return $null
    }
}

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

function Stop-Report {
    param([string]$Category, [string]$Text)
    Write-Output ("ERROR: " + $Category + ": " + $Text)
    exit 2
}

function Add-Warning {
    param([string]$Code, [string]$Text)
    $script:Warnings.Add([ordered]@{ code = $Code; text = $Text })
}

# Safe traversal of the dictionaries the JSON reader returns; $null for anything missing.
function Get-Node {
    param($Object, [string[]]$Path)
    $current = $Object
    foreach ($name in $Path) {
        if ($null -eq $current) { return $null }
        if ($current -isnot [System.Collections.Generic.Dictionary[string, object]]) { return $null }
        $next = $null
        if (-not $current.TryGetValue($name, [ref]$next)) { return $null }
        $current = $next
    }
    return $current
}

# A token count from a JSON value: $null when missing, empty or not a number.
function ConvertTo-TokenCount {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [bool]) { return $null }
    if ($Value -is [string]) {
        $trimmed = $Value.Trim()
        if ($trimmed.Length -eq 0) { return $null }
        $parsed = 0L
        if ([long]::TryParse($trimmed, [System.Globalization.NumberStyles]::Integer, $script:Invariant, [ref]$parsed)) { return $parsed }
        return $null
    }
    if ($Value -is [int] -or $Value -is [long]) { return [long]$Value }
    if ($Value -is [double] -or $Value -is [decimal]) { return [long][math]::Round([double]$Value) }
    return $null
}

function ConvertTo-UtcTime {
    param($Value)
    if ($Value -isnot [string]) { return $null }
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParse($Value, $script:Invariant,
            ([System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal), [ref]$parsed)) {
        return $parsed
    }
    return $null
}

function Update-Range {
    param([string]$Source, $Time)
    if ($null -eq $Time) { return }
    $range = $script:Ranges[$Source]
    if ($null -eq $range.first -or $Time -lt $range.first) { $range.first = $Time }
    if ($null -eq $range.last -or $Time -gt $range.last) { $range.last = $Time }
}

function Format-Utc {
    param($Time)
    if ($null -eq $Time) { return $null }
    return $Time.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", $script:Invariant)
}

# The Claude Code project key of a path: every non-alphanumeric character becomes "-".
function Get-ProjectKey {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
    return ($full -replace '[^A-Za-z0-9]', '-')
}

function New-RowObject {
    param([string]$Source, [string]$Model)
    $thinking = $null
    if ($Source -eq "claude") { $thinking = 0L }
    $row = [pscustomobject]@{
        source = $Source; model = $Model; calls = 0L; failed_calls = 0L; calls_without_counts = 0L
        t_in = 0L; t_cw5 = 0L; t_cw1 = 0L; t_cr = 0L; t_out = 0L; t_think = $thinking; wall_ms = 0L
    }
    # Phase 7 (FR-712): a remote row sums the records' cost_usd and counts the records without one.
    if ($Source -eq "remote") {
        $row | Add-Member -NotePropertyName cost_usd -NotePropertyValue 0.0
        $row | Add-Member -NotePropertyName cost_missing -NotePropertyValue 0L
    }
    return $row
}

# The row of one source and model inside one bucket (a period, a phase, or "" when there is no grouping).
function Get-Row {
    param([string]$Bucket, [string]$Source, [string]$Model)
    if (-not $script:BucketRows.Contains($Bucket)) { $script:BucketRows[$Bucket] = [ordered]@{} }
    $rows = $script:BucketRows[$Bucket]
    $key = $Source + "|" + $Model
    if (-not $rows.Contains($key)) { $rows[$key] = New-RowObject $Source $Model }
    return $rows[$key]
}

# The row of one session (Claude) or run (local), one model: used by -BySession only.
function Get-SessionRow {
    param([string]$Source, [string]$SessionId, [string]$Kind, [string]$Project, [string]$Model)
    $key = $Source + "|" + $Project + "|" + $Kind + "|" + $SessionId + "|" + $Model
    if (-not $script:SessionRows.Contains($key)) {
        $row = New-RowObject $Source $Model
        $row | Add-Member -NotePropertyName session_id -NotePropertyValue $SessionId
        $row | Add-Member -NotePropertyName kind -NotePropertyValue $Kind
        $row | Add-Member -NotePropertyName project -NotePropertyValue $Project
        $script:SessionRows[$key] = $row
    }
    return $script:SessionRows[$key]
}

# An id that is printed (session id, run id) must look like an id; anything else is not echoed.
function ConvertTo-SafeId {
    param($Value, [string]$Fallback)
    if ($Value -isnot [string]) { return $Fallback }
    if ($Value -notmatch '^[A-Za-z0-9._-]{1,64}$') { return $Fallback }
    return $Value
}

# -Since inclusive, -Until exclusive. A record without a usable time is outside any window.
function Test-InWindow {
    param($Time)
    if ($null -eq $script:SinceTime -and $null -eq $script:UntilTime) { return $true }
    if ($null -eq $Time) { return $false }
    if ($null -ne $script:SinceTime -and $Time -lt $script:SinceTime) { return $false }
    if ($null -ne $script:UntilTime -and $Time -ge $script:UntilTime) { return $false }
    return $true
}

# The bucket of phase number $Index (0 based); $Index = the number of phases is "after:<last name>".
function Get-PhaseBucket {
    param([int]$Index)
    $phases = $script:Phases
    $start = $null
    $end = $null
    if ($Index -lt $phases.Count) { $label = $phases[$Index].Name; $end = $phases[$Index].Bound }
    else { $label = "after:" + $phases[$phases.Count - 1].Name }
    if ($Index -gt 0) { $start = $phases[$Index - 1].Bound }
    if (-not $script:BucketInfo.ContainsKey($label)) {
        $script:BucketInfo[$label] = [pscustomobject]@{
            Label = $label; Kind = "phase"; Start = $start; End = $end; Order = $Index.ToString("D4", $script:Invariant)
        }
    }
    return $script:BucketInfo[$label]
}

# The bucket (period or phase) of a time. A period is [start, end); a phase is (previous bound, own bound]
# (FR-U07), and the records after the last phase fall in "after:<last name>".
function Get-Bucket {
    param($Time)
    $mode = $script:GroupMode
    $label = ""
    $kind = "all"
    $start = $null
    $end = $null
    $order = ""
    $interval = ""
    if ($mode -ne "none") {
        if ($null -eq $Time) { $label = "(no time)"; $kind = $mode; $order = "~" }
        elseif ($mode -eq "day") {
            $start = $Time.Date; $end = $start.AddDays(1); $kind = "day"
            $label = $start.ToString("yyyy-MM-dd", $script:Invariant); $order = $label
        }
        elseif ($mode -eq "week") {
            $day = $Time.Date
            $start = $day.AddDays(-(([int]$day.DayOfWeek + 6) % 7)); $end = $start.AddDays(7); $kind = "week"
            $label = $start.ToString("yyyy-MM-dd", $script:Invariant); $order = $label
        }
        elseif ($mode -eq "month") {
            $start = New-Object System.DateTime($Time.Year, $Time.Month, 1, 0, 0, 0, [System.DateTimeKind]::Utc)
            $end = $start.AddMonths(1); $kind = "month"
            $label = $start.ToString("yyyy-MM", $script:Invariant); $order = $label
        }
        else {
            if ($null -eq $Time) { $label = "(no time)"; $kind = "phase"; $order = "~" }
            else {
                $phases = $script:Phases
                $index = $phases.Count
                for ($i = 0; $i -lt $phases.Count; $i++) { if ($Time -le $phases[$i].Bound) { $index = $i; break } }
                return (Get-PhaseBucket $index)
            }
        }
    }
    if (-not $script:BucketInfo.ContainsKey($label)) {
        $script:BucketInfo[$label] = [pscustomobject]@{ Label = $label; Kind = $kind; Start = $start; End = $end; Order = $order }
    }
    return $script:BucketInfo[$label]
}

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------

$script:Warnings = New-Object 'System.Collections.Generic.List[object]'
$script:BucketRows = [ordered]@{}     # bucket label -> ("source|model" -> row); "" when there is no grouping
$script:BucketInfo = @{}              # bucket label -> window information
$script:SessionRows = [ordered]@{}    # -BySession only
$script:SinceTime = $null
$script:UntilTime = $null
$script:GroupMode = "none"            # none, day, week, month or phase
$script:Phases = @()                  # resolved phases: Name, Bound (the end of the window, inclusive)
$script:Ranges = @{
    local  = [pscustomobject]@{ first = $null; last = $null }
    claude = [pscustomobject]@{ first = $null; last = $null }
}
$script:Versions = @{}
$script:Counters = [ordered]@{
    local = [ordered]@{
        files_read = 0; records_counted = 0; failed_calls = 0; calls_without_counts = 0
        skipped_lines = 0; excluded_records = 0; no_call_records = 0; duplicates_dropped = 0; out_of_range = 0
        remote_records = 0
    }
    claude = [ordered]@{
        files_read = 0; records_counted = 0; duplicates_dropped = 0; snapshots_replaced = 0
        records_with_missing_fields = 0; cache_write_unsplit_records = 0; skipped_lines = 0
        skipped_synthetic_or_zero = 0; records_without_version = 0; lines_over_limit = 0; out_of_range = 0
    }
}

try {
    if ($args.Count -gt 0) {
        Stop-Report "invalid_arguments" ("unknown or unexpected argument: " + [string]$args[0])
    }

    if ([string]::IsNullOrWhiteSpace($HarnessRoot)) { $HarnessRoot = Split-Path -Parent $PSScriptRoot }
    if (-not (Test-Path -LiteralPath $HarnessRoot -PathType Container)) {
        Stop-Report "invalid_arguments" "-HarnessRoot is not an existing folder"
    }
    $root = [System.IO.Path]::GetFullPath($HarnessRoot).TrimEnd('\', '/')

    if ([string]::IsNullOrWhiteSpace($ClaudeDir)) {
        $profileDir = [Environment]::GetFolderPath("UserProfile")
        if ([string]::IsNullOrWhiteSpace($profileDir)) { $profileDir = $env:USERPROFILE }
        $ClaudeDir = Join-Path $profileDir ".claude\projects"
    }
    $claudeRoot = [System.IO.Path]::GetFullPath($ClaudeDir)

    $configExplicit = -not [string]::IsNullOrWhiteSpace($Config)
    if (-not $configExplicit) { $Config = Join-Path $root ".ai\usage-report.json" }
    $configPath = [System.IO.Path]::GetFullPath($Config)

    $includePaths = @()
    foreach ($item in @($IncludeProject)) {
        if ([string]::IsNullOrWhiteSpace($item)) { continue }
        $includePaths += [string]$item
    }

    # -GroupBy, -Since, -Until (FR-U07): strict forms; a bad value is invalid_arguments.
    $groupMode = "none"
    if (-not [string]::IsNullOrWhiteSpace($GroupBy)) {
        $groupMode = $GroupBy.Trim().ToLowerInvariant()
        if (@("none", "day", "week", "month") -notcontains $groupMode) {
            Stop-Report "invalid_arguments" "-GroupBy must be none, day, week or month"
        }
    }
    $rangeFormats = [string[]]@("yyyy-MM-dd", "yyyy-MM-dd'T'HH:mm:ss'Z'", "yyyy-MM-dd'T'HH:mm'Z'")
    $rangeStyles = [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal
    foreach ($bound in @(@{ Name = "Since"; Text = $Since }, @{ Name = "Until"; Text = $Until })) {
        if ([string]::IsNullOrWhiteSpace($bound.Text)) { continue }
        $parsedBound = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($bound.Text.Trim(), $rangeFormats, $script:Invariant, $rangeStyles, [ref]$parsedBound)) {
            Stop-Report "invalid_arguments" ("-" + $bound.Name + " must be a UTC date yyyy-MM-dd or a time yyyy-MM-ddTHH:mm:ssZ")
        }
        if ($bound.Name -eq "Since") { $script:SinceTime = $parsedBound } else { $script:UntilTime = $parsedBound }
    }
    if ($null -ne $script:SinceTime -and $null -ne $script:UntilTime -and $script:SinceTime -ge $script:UntilTime) {
        Stop-Report "invalid_arguments" "-Since must be earlier than -Until"
    }
    $script:GroupMode = $groupMode
    $groupIgnored = ($ByPhase -and $groupMode -ne "none")

    # -OutFile: a new file under <root>\runs\ only (FR-U09). Checked before any work is done.
    $outFull = $null
    if (-not [string]::IsNullOrWhiteSpace($OutFile)) {
        $outFull = [System.IO.Path]::GetFullPath($OutFile)
        $runsPrefix = $root + "\runs\"
        if (-not $outFull.StartsWith($runsPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            Stop-Report "invalid_arguments" "-OutFile must resolve under <root>\runs\"
        }
        $outParent = Split-Path -Parent $outFull
        if (-not (Test-Path -LiteralPath $outParent -PathType Container)) {
            Stop-Report "invalid_arguments" "the folder of -OutFile does not exist"
        }
        foreach ($folder in @(($root + "\runs"), $outParent)) {
            if (([System.IO.File]::GetAttributes($folder) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                Stop-Report "invalid_arguments" "-OutFile must not go through a link"
            }
        }
        if (Test-Path -LiteralPath $outFull) {
            Stop-Report "invalid_arguments" "-OutFile exists and is never overwritten"
        }
    }

    # -----------------------------------------------------------------------
    # Config
    # -----------------------------------------------------------------------

    # JSON reader (System.Web.Extensions, part of .NET Framework): also reads the phases of the config,
    # because ConvertFrom-Json would turn the "at" strings into local DateTime values.
    Add-Type -AssemblyName System.Web.Extensions
    $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $serializer.MaxJsonLength = [int]::MaxValue
    $serializer.RecursionLimit = 1000

    $cfg = [ordered]@{
        source_url = ""; retrieved = ""; currency = ""; models = @(); referenceModel = $null
        excludeKeys = @(); excludeLocalModels = @("synthetic-test"); knownVersions = $null; phases = @()
    }
    $priceFields = @("input", "output", "cache_write_5m", "cache_write_1h", "cache_read")
    $configLoaded = $false

    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $rawConfig = [System.IO.File]::ReadAllText($configPath)
            $parsedConfig = $rawConfig | ConvertFrom-Json
        }
        catch { Stop-Report "config_unreadable" "the config file is not valid JSON" }
        if ($null -eq $parsedConfig) { Stop-Report "config_unreadable" "the config file is empty" }

        $isNumber = { param($v) ($v -is [int]) -or ($v -is [long]) -or ($v -is [double]) -or ($v -is [decimal]) }
        $stringList = {
            param($value, $name)
            $list = @()
            foreach ($entry in @($value)) {
                if ($null -eq $entry) { continue }
                if ($entry -isnot [string]) { Stop-Report "config_unreadable" ("$name must be a list of strings") }
                $list += [string]$entry
            }
            return , $list
        }

        $pricesNode = $parsedConfig.PSObject.Properties["prices"]
        if ($null -ne $pricesNode -and $null -ne $pricesNode.Value) {
            $prices = $pricesNode.Value
            foreach ($field in @("source_url", "retrieved", "currency")) {
                $p = $prices.PSObject.Properties[$field]
                if ($null -ne $p -and $null -ne $p.Value) { $cfg[$field] = [string]$p.Value }
            }
            $modelsNode = $prices.PSObject.Properties["models"]
            if ($null -ne $modelsNode -and $null -ne $modelsNode.Value) {
                $entries = @()
                foreach ($entry in @($modelsNode.Value)) {
                    $matchProp = $entry.PSObject.Properties["match"]
                    if ($null -eq $matchProp -or $matchProp.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($matchProp.Value)) {
                        Stop-Report "config_unreadable" "every prices.models entry needs a text match"
                    }
                    $item = [ordered]@{ match = [string]$matchProp.Value }
                    foreach ($field in $priceFields) {
                        $fp = $entry.PSObject.Properties[$field]
                        $value = $null
                        if ($null -ne $fp -and $null -ne $fp.Value) {
                            if (-not (& $isNumber $fp.Value) -or [double]$fp.Value -lt 0) {
                                Stop-Report "config_unreadable" ("the price " + $field + " of " + [string]$matchProp.Value + " must be a number or null")
                            }
                            $value = [double]$fp.Value
                        }
                        $item[$field] = $value
                    }
                    $entries += , $item
                }
                $cfg.models = $entries
            }
        }
        $refProp = $parsedConfig.PSObject.Properties["referenceModel"]
        if ($null -ne $refProp -and $refProp.Value -is [string] -and -not [string]::IsNullOrWhiteSpace($refProp.Value)) { $cfg.referenceModel = [string]$refProp.Value }
        $p = $parsedConfig.PSObject.Properties["excludeKeys"]
        if ($null -ne $p) { $cfg.excludeKeys = & $stringList $p.Value "excludeKeys" }
        $p = $parsedConfig.PSObject.Properties["excludeLocalModels"]
        if ($null -ne $p) { $cfg.excludeLocalModels = & $stringList $p.Value "excludeLocalModels" }
        $p = $parsedConfig.PSObject.Properties["knownVersions"]
        if ($null -ne $p) { $cfg.knownVersions = & $stringList $p.Value "knownVersions" }

        # phases[]: ordered; name, and a tag or an "at" time (ISO UTC) that overrides the tag
        $rawTree = $null
        try { $rawTree = $serializer.DeserializeObject($rawConfig) } catch { $rawTree = $null }
        $phaseNode = Get-Node $rawTree @("phases")
        if ($null -ne $phaseNode) {
            if ($phaseNode -isnot [System.Collections.IList]) { Stop-Report "config_unreadable" "phases must be a list" }
            $definitions = @()
            foreach ($entry in $phaseNode) {
                if ($entry -isnot [System.Collections.IDictionary]) { Stop-Report "config_unreadable" "every phases entry must be an object" }
                $phaseName = Get-Node $entry @("name")
                if ($phaseName -isnot [string] -or $phaseName -notmatch '^[A-Za-z0-9._:+-]{1,40}$') {
                    Stop-Report "config_unreadable" "every phases entry needs a short name (letters, digits and . _ : + -)"
                }
                $phaseTag = Get-Node $entry @("tag")
                if ($null -ne $phaseTag -and ($phaseTag -isnot [string] -or $phaseTag -notmatch '^[A-Za-z0-9._][A-Za-z0-9._/-]{0,99}$')) {
                    Stop-Report "config_unreadable" ("the tag of phase " + $phaseName + " is not a valid tag name")
                }
                $phaseAt = $null
                $atText = Get-Node $entry @("at")
                if ($null -ne $atText) {
                    $phaseAt = ConvertTo-UtcTime $atText
                    if ($null -eq $phaseAt) { Stop-Report "config_unreadable" ("the at time of phase " + $phaseName + " is not a valid UTC time") }
                }
                if ($null -eq $phaseTag -and $null -eq $phaseAt) { Stop-Report "config_unreadable" ("phase " + $phaseName + " needs a tag or an at time") }
                $definitions += [pscustomobject]@{ Name = $phaseName; Tag = $phaseTag; At = $phaseAt }
            }
            $cfg.phases = $definitions
        }
        $configLoaded = $true
    }
    else {
        Add-Warning "config_missing" "the config file was not found: no prices, every cost is n/a (defaults: exclude the model synthetic-test)"
    }

    # The matching price entry of a model name: exact first, then the longest prefix ending in "*".
    function Find-PriceEntry {
        param([string]$Model)
        if ([string]::IsNullOrEmpty($Model)) { return $null }
        foreach ($entry in $cfg.models) {
            if ($entry.match -ceq $Model) { return $entry }
        }
        $best = $null
        foreach ($entry in $cfg.models) {
            if ($entry.match.EndsWith("*")) {
                $prefix = $entry.match.Substring(0, $entry.match.Length - 1)
                if ($Model.StartsWith($prefix, [System.StringComparison]::Ordinal)) {
                    if ($null -eq $best -or $prefix.Length -gt ($best.match.Length - 1)) { $best = $entry }
                }
            }
        }
        return $best
    }

    # -----------------------------------------------------------------------
    # Phases (FR-U07): windows from the "at" times and the creator dates of git tags (read-only git)
    # -----------------------------------------------------------------------

    $script:GitUnavailableWarned = $false

    # The creator date (UTC) of a tag, or $null. The only other program the script runs: a read-only
    # git of the harness root; never a command that changes anything.
    function Get-TagTime {
        param([string]$Tag)
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = "git"
        $startInfo.Arguments = '-C "' + $root + '" --no-optional-locks for-each-ref --format=%(creatordate:unix) refs/tags/' + $Tag
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardInput = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $process = $null
        try { $process = [System.Diagnostics.Process]::Start($startInfo) }
        catch {
            if (-not $script:GitUnavailableWarned) {
                $script:GitUnavailableWarned = $true
                Add-Warning "git_unavailable" "git could not be started: the tags of the phases cannot be resolved"
            }
            return $null
        }
        try {
            $process.StandardInput.Close()
            $outTask = $process.StandardOutput.ReadToEndAsync()
            $errTask = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(20000)) {
                try { $process.Kill() } catch { }
                return $null
            }
            $process.WaitForExit()
            if ($process.ExitCode -ne 0) { return $null }
            $lines = @($outTask.Result -split "\r?\n" | Where-Object { $_.Trim().Length -gt 0 })
            if ($lines.Count -ne 1) { return $null }
            $seconds = 0L
            if (-not [long]::TryParse($lines[0].Trim(), [System.Globalization.NumberStyles]::Integer, $script:Invariant, [ref]$seconds)) { return $null }
            return [System.DateTimeOffset]::FromUnixTimeSeconds($seconds).UtcDateTime
        }
        finally { $process.Dispose() }
    }

    # A phase whose tag cannot be resolved is a warning and its window merges into the next phase.
    if ($ByPhase) {
        $resolved = New-Object System.Collections.Generic.List[object]
        $previousBound = $null
        foreach ($definition in @($cfg.phases)) {
            $bound = $definition.At
            if ($null -eq $bound -and $null -ne $definition.Tag) { $bound = Get-TagTime $definition.Tag }
            if ($null -eq $bound) {
                Add-Warning "phase_unresolved" ("phase " + $definition.Name + ": its tag was not found; its window is merged into the next phase")
                continue
            }
            if ($null -ne $previousBound -and $bound -lt $previousBound) {
                Add-Warning "phase_order" ("phase " + $definition.Name + " is dated before the phase above it; its window is empty")
                $bound = $previousBound
            }
            $resolved.Add([pscustomobject]@{ Name = $definition.Name; Bound = $bound })
            $previousBound = $bound
        }
        if ($resolved.Count -gt 0) {
            $script:Phases = $resolved.ToArray()
            $script:GroupMode = "phase"
            # every phase has a block, also an empty one, in the order of the config
            for ($i = 0; $i -le $script:Phases.Count; $i++) {
                $phaseBucket = Get-PhaseBucket $i
                if (-not $script:BucketRows.Contains($phaseBucket.Label)) { $script:BucketRows[$phaseBucket.Label] = [ordered]@{} }
            }
        }
        else {
            Add-Warning "no_phases" "no phase window could be built: the report is not grouped"
        }
    }
    if ($groupIgnored) {
        Add-Warning "group_by_ignored" "-GroupBy is ignored: with -ByPhase the phases are the rows"
    }

    function Open-ReadOnly {
        param([string]$Path)
        $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $encoding = New-Object System.Text.UTF8Encoding($false)
        $reader = New-Object System.IO.StreamReader($stream, $encoding, $true, 65536)
        return [pscustomobject]@{ Stream = $stream; Reader = $reader }
    }

    # -----------------------------------------------------------------------
    # Local telemetry (FR-U03)
    # -----------------------------------------------------------------------

    $localSeen = New-Object 'System.Collections.Generic.HashSet[string]'
    $excludeLocal = @($cfg.excludeLocalModels)

    function Read-LocalLog {
        param([string]$Path, [string]$Label)
        $handle = $null
        try { $handle = Open-ReadOnly $Path }
        catch { Add-Warning "file_unreadable" ("the local log of " + $Label + " could not be opened"); return }
        $c = $script:Counters.local
        $c.files_read++
        try {
            $source = New-Object LineSource($handle.Reader, $script:LineLimit)
            $first = $true
            while ($true) {
                $line = $source.Next()
                if ($null -eq $line) { break }
                if ($first) { $first = $false; $line = $line.TrimStart([char]0xFEFF) }
                if ($source.Overflowed) { $c.skipped_lines++; continue }
                if ($line.Trim().Length -eq 0) { continue }
                $rec = $null
                try { $rec = $serializer.DeserializeObject($line) } catch { $rec = $null }
                if ($rec -isnot [System.Collections.IDictionary]) { $c.skipped_lines++; continue }
                $model = Get-Node $rec @("model")
                $stamp = Get-Node $rec @("timestamp_utc")
                if ($model -isnot [string] -or [string]::IsNullOrWhiteSpace($model) -or $stamp -isnot [string] -or [string]::IsNullOrWhiteSpace($stamp)) {
                    $c.skipped_lines++; continue
                }
                if ($excludeLocal -ccontains $model) { $c.excluded_records++; continue }
                $callId = Get-Node $rec @("call_id")
                if ($callId -is [string] -and $callId.Length -gt 0) { $key = "id:" + $callId }
                else { $key = "tm:" + $stamp + "|" + $model + "|" + [string](Get-Node $rec @("run_id")) }
                if (-not $localSeen.Add($key)) { $c.duplicates_dropped++; continue }
                $called = Get-Node $rec @("model_called")
                if ($called -is [bool] -and -not $called) { $c.no_call_records++; continue }

                # the window and the bucket use the time of the first sight, after the de-duplication
                $time = ConvertTo-UtcTime $stamp
                if (-not (Test-InWindow $time)) { $c.out_of_range++; continue }
                $bucket = Get-Bucket $time

                # Phase 7 (FR-712): a schema 3 record with location "remote" is a third source,
                # "remote via harness", one row per provider and model; never local work. A
                # record without location (schema 1 and 2) is local, as before.
                $location = Get-Node $rec @("location")
                $isRemote = ($location -is [string] -and $location -ceq "remote")
                $rowSource = "local"
                $rowModel = $model
                if ($isRemote) {
                    $rowSource = "remote"
                    $provider = Get-Node $rec @("provider")
                    if ($provider -isnot [string] -or [string]::IsNullOrWhiteSpace($provider)) { $provider = "(unknown)" }
                    $rowModel = $provider + "/" + $model
                    $c.remote_records++
                }
                $targets = @((Get-Row $bucket.Label $rowSource $rowModel))
                if ($BySession) {
                    $runId = ConvertTo-SafeId (Get-Node $rec @("run_id")) "(no run)"
                    $targets += Get-SessionRow $rowSource $runId $rowSource $Label $rowModel
                }
                $c.records_counted++
                $status = Get-Node $rec @("status")
                $failed = ($status -isnot [string] -or $status -cne "success")
                if ($failed) { $c.failed_calls++ }
                $promptCount = ConvertTo-TokenCount (Get-Node $rec @("prompt_eval_count"))
                $evalCount = ConvertTo-TokenCount (Get-Node $rec @("eval_count"))
                # A schema 3 record of another type than ollama has input_tokens and output_tokens only.
                if ($null -eq $promptCount) { $promptCount = ConvertTo-TokenCount (Get-Node $rec @("input_tokens")) }
                if ($null -eq $evalCount) { $evalCount = ConvertTo-TokenCount (Get-Node $rec @("output_tokens")) }
                $noCounts = ($null -eq $promptCount -or $null -eq $evalCount)
                if ($noCounts) { $c.calls_without_counts++ }
                $duration = ConvertTo-TokenCount (Get-Node $rec @("duration_ms"))
                $cacheRead = $null
                $cacheWrite = $null
                $costValue = $null
                if ($isRemote) {
                    $cacheRead = ConvertTo-TokenCount (Get-Node $rec @("cache_read_tokens"))
                    $cacheWrite = ConvertTo-TokenCount (Get-Node $rec @("cache_write_tokens"))
                    $rawCost = Get-Node $rec @("cost_usd")
                    if ($rawCost -is [int] -or $rawCost -is [long] -or $rawCost -is [double] -or $rawCost -is [decimal]) { $costValue = [double]$rawCost }
                }
                foreach ($row in $targets) {
                    $row.calls++
                    if ($failed) { $row.failed_calls++ }
                    if ($noCounts) { $row.calls_without_counts++ }
                    if ($null -ne $promptCount) { $row.t_in += $promptCount }
                    if ($null -ne $evalCount) { $row.t_out += $evalCount }
                    if ($null -ne $duration) { $row.wall_ms += $duration }
                    if ($isRemote) {
                        if ($null -ne $cacheRead) { $row.t_cr += $cacheRead }
                        if ($null -ne $cacheWrite) { $row.t_cw5 += $cacheWrite }
                        if ($null -ne $costValue) { $row.cost_usd += $costValue } else { $row.cost_missing++ }
                    }
                }
                Update-Range "local" $time
            }
        }
        finally { $handle.Reader.Dispose(); $handle.Stream.Dispose() }
    }

    $localFiles = New-Object System.Collections.Generic.List[object]
    $rootLog = Join-Path $root "logs\model-calls.jsonl"
    if (Test-Path -LiteralPath $rootLog -PathType Leaf) { $localFiles.Add([pscustomobject]@{ Path = $rootLog; Label = "harness" }) }
    else { Add-Warning "local_log_missing" "the local log of the harness root was not found" }

    $worktreesDir = Join-Path $root ".claude\worktrees"
    $missingWorktrees = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $worktreesDir -PathType Container) {
        foreach ($dir in @([System.IO.Directory]::GetDirectories($worktreesDir) | Sort-Object)) {
            $name = [System.IO.Path]::GetFileName($dir)
            $log = Join-Path $dir "logs\model-calls.jsonl"
            if (Test-Path -LiteralPath $log -PathType Leaf) { $localFiles.Add([pscustomobject]@{ Path = $log; Label = "worktree:" + $name }) }
            else { $missingWorktrees.Add("worktree:" + $name) }
        }
    }
    if ($missingWorktrees.Count -gt 0) {
        $shown = @($missingWorktrees | Select-Object -First 5) -join ", "
        if ($missingWorktrees.Count -gt 5) { $shown += " (+" + ($missingWorktrees.Count - 5) + " more)" }
        Add-Warning "local_log_missing" ("no local log for " + $missingWorktrees.Count + " worktree(s): " + $shown)
    }
    foreach ($file in $localFiles) { Read-LocalLog $file.Path $file.Label }

    # -----------------------------------------------------------------------
    # Claude Code transcripts (FR-U02, FR-U04)
    # -----------------------------------------------------------------------

    $claudeSeen = @{}            # "message id|request id" -> usage numbers only, never the record
    $harnessKey = Get-ProjectKey $root
    $worktreePrefix = $harnessKey + "--claude-worktrees-"
    $excludeKeys = @($cfg.excludeKeys)
    $includeKeys = @{}
    foreach ($path in $includePaths) {
        $leaf = Split-Path -Leaf ([System.IO.Path]::GetFullPath($path).TrimEnd('\', '/'))
        if ([string]::IsNullOrEmpty($leaf)) { $leaf = "project" }
        $includeKeys[(Get-ProjectKey $path)] = $leaf
    }

    function Test-KeyExcluded {
        param([string]$Key)
        foreach ($excluded in $excludeKeys) {
            if ([string]::Equals($excluded, $Key, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
        return $false
    }

    function Add-ClaudeUsage {
        param($Row, [long[]]$Vector, [int]$Sign)
        $Row.t_in += $Sign * $Vector[0]
        $Row.t_cw5 += $Sign * $Vector[1]
        $Row.t_cw1 += $Sign * $Vector[2]
        $Row.t_cr += $Sign * $Vector[3]
        $Row.t_out += $Sign * $Vector[4]
        $Row.t_think += $Sign * $Vector[5]
    }

    function Read-ClaudeFile {
        param([string]$Path, [string]$Label, [bool]$InSubagents)
        $handle = $null
        try { $handle = Open-ReadOnly $Path }
        catch { Add-Warning "file_unreadable" ("a transcript of " + $Label + " could not be opened"); return }
        $c = $script:Counters.claude
        $c.files_read++
        $assistantWithUsage = 0
        $assistantWithoutUsage = 0
        $fileVersion = "unknown"
        try {
            $source = New-Object LineSource($handle.Reader, $script:LineLimit)
            while ($true) {
                $line = $source.Next()
                if ($null -eq $line) { break }
                if ($source.Overflowed) { $c.lines_over_limit++; $c.skipped_lines++; continue }
                if ($line.Length -eq 0) { continue }
                $hasAssistant = ($line.IndexOf('"assistant"', [System.StringComparison]::Ordinal) -ge 0)
                if ($line.IndexOf('"usage"', [System.StringComparison]::Ordinal) -lt 0) {
                    # Cheap text test first (NFR-U02): no parse. Only counted, to detect a format change.
                    if ($hasAssistant -and ($line -match '"type"\s*:\s*"assistant"')) {
                        $assistantWithoutUsage++
                        if ($fileVersion -eq "unknown") {
                            $vm = [regex]::Match($line, '"version"\s*:\s*"([0-9A-Za-z._-]{1,32})"')
                            if ($vm.Success) { $fileVersion = $vm.Groups[1].Value }
                        }
                    }
                    continue
                }
                if (-not $hasAssistant) { continue }
                $rec = $null
                try { $rec = $serializer.DeserializeObject($line) } catch { $rec = $null }
                if ($rec -isnot [System.Collections.IDictionary]) { $c.skipped_lines++; continue }
                if ((Get-Node $rec @("type")) -cne "assistant") { continue }
                # MUT-ANCHOR: record-parsed
                $usage = Get-Node $rec @("message", "usage")
                if ($usage -isnot [System.Collections.IDictionary]) {
                    $assistantWithoutUsage++
                    continue
                }
                $assistantWithUsage++

                $messageId = Get-Node $rec @("message", "id")
                $requestId = Get-Node $rec @("requestId")
                $idText = ""
                if ($messageId -is [string] -and $messageId.Length -gt 0) { $idText = $messageId }
                else {
                    $uuid = Get-Node $rec @("uuid")
                    if ($uuid -is [string] -and $uuid.Length -gt 0) { $idText = "uuid:" + $uuid }
                }
                if ($idText.Length -eq 0) { $c.skipped_lines++; continue }
                $requestText = ""
                if ($requestId -is [string]) { $requestText = $requestId }
                $key = $idText + "|" + $requestText

                $model = Get-Node $rec @("message", "model")
                if ($model -isnot [string] -or [string]::IsNullOrWhiteSpace($model)) { $model = "(no model)" }

                $inTokens = ConvertTo-TokenCount (Get-Node $usage @("input_tokens"))
                $outTokens = ConvertTo-TokenCount (Get-Node $usage @("output_tokens"))
                $readTokens = ConvertTo-TokenCount (Get-Node $usage @("cache_read_input_tokens"))
                $createTotal = ConvertTo-TokenCount (Get-Node $usage @("cache_creation_input_tokens"))
                $missing = ($null -eq $inTokens -or $null -eq $outTokens -or $null -eq $readTokens -or $null -eq $createTotal)
                $write5 = ConvertTo-TokenCount (Get-Node $usage @("cache_creation", "ephemeral_5m_input_tokens"))
                $write1 = ConvertTo-TokenCount (Get-Node $usage @("cache_creation", "ephemeral_1h_input_tokens"))
                $unsplit = $false
                if ($null -eq $write5 -and $null -eq $write1 -and $null -ne $createTotal -and $createTotal -gt 0) {
                    # Spec gap: the total without a 5 minute / 1 hour split is counted as 5 minute writes and flagged.
                    $write5 = $createTotal
                    $unsplit = $true
                }
                $think = ConvertTo-TokenCount (Get-Node $usage @("output_tokens_details", "thinking_tokens"))
                [long[]]$vector = @(
                    [long]$inTokens, [long]$write5, [long]$write1, [long]$readTokens, [long]$outTokens, [long]$think
                )
                $time = ConvertTo-UtcTime (Get-Node $rec @("timestamp"))
                $inWindow = Test-InWindow $time
                if (($vector[0] + $vector[1] + $vector[2] + $vector[3] + $vector[4]) -eq 0 -or $model -ceq "<synthetic>") {
                    if ($inWindow) { $c.skipped_synthetic_or_zero++ }
                    continue
                }

                if ($claudeSeen.ContainsKey($key)) {
                    # De-duplication comes first: the window decides by the time of the FIRST sight.
                    $stored = $claudeSeen[$key]
                    if ($null -eq $stored.Targets) { continue }     # the first sight was outside the window
                    if ($vector[4] -gt $stored.Vector[4]) {
                        # A later snapshot of the same message with more output: keep the larger.
                        foreach ($target in $stored.Targets) {
                            Add-ClaudeUsage $target $stored.Vector -1
                            Add-ClaudeUsage $target $vector 1
                        }
                        $stored.Vector = $vector
                        $c.snapshots_replaced++
                    }
                    else { $c.duplicates_dropped++ }
                    continue
                }
                if (-not $inWindow) {
                    $claudeSeen[$key] = [pscustomobject]@{ Targets = $null; Vector = $null }
                    $c.out_of_range++
                    continue
                }

                $bucket = Get-Bucket $time
                $row = Get-Row $bucket.Label "claude" $model
                $targets = @($row)
                if ($BySession) {
                    $kind = "main"
                    if ($InSubagents -or (Get-Node $rec @("isSidechain")) -eq $true) { $kind = "subagent" }
                    $sessionId = ConvertTo-SafeId (Get-Node $rec @("sessionId")) "(none)"
                    $targets += Get-SessionRow "claude" $sessionId $kind $Label $model
                }
                foreach ($target in $targets) {
                    $target.calls++
                    Add-ClaudeUsage $target $vector 1
                }
                $claudeSeen[$key] = [pscustomobject]@{ Targets = $targets; Vector = $vector }
                $c.records_counted++
                if ($missing) { $c.records_with_missing_fields++ }
                if ($unsplit) { $c.cache_write_unsplit_records++ }
                $version = Get-Node $rec @("version")
                if ($version -is [string] -and $version.Length -gt 0) {
                    if ($script:Versions.ContainsKey($version)) { $script:Versions[$version]++ } else { $script:Versions[$version] = 1 }
                }
                else { $c.records_without_version++ }
                Update-Range "claude" $time
            }
        }
        finally { $handle.Reader.Dispose(); $handle.Stream.Dispose() }

        if ($assistantWithoutUsage -gt 0 -and $assistantWithUsage -eq 0) {
            Add-Warning "format_unrecognized" ("a transcript of " + $Label + " (version " + $fileVersion + ") has assistant records but none with a readable usage object: its usage is not counted")
        }
    }

    $claudeProjects = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $claudeRoot -PathType Container) {
        foreach ($dir in @([System.IO.Directory]::GetDirectories($claudeRoot) | Sort-Object)) {
            $name = [System.IO.Path]::GetFileName($dir)
            if (Test-KeyExcluded $name) { continue }
            $label = $null
            if ([string]::Equals($name, $harnessKey, [System.StringComparison]::OrdinalIgnoreCase)) { $label = "harness" }
            elseif ($name.StartsWith($worktreePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                $label = "worktree:" + $name.Substring($worktreePrefix.Length)
            }
            else {
                foreach ($includeKey in $includeKeys.Keys) {
                    if ([string]::Equals($name, $includeKey, [System.StringComparison]::OrdinalIgnoreCase)) { $label = $includeKeys[$includeKey] }
                }
            }
            if ($null -eq $label) { continue }

            if (([System.IO.File]::GetAttributes($dir) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            $files = New-Object System.Collections.Generic.List[object]
            foreach ($f in [System.IO.Directory]::GetFiles($dir, "*.jsonl")) { $files.Add([pscustomobject]@{ Path = $f; Sub = $false }) }
            foreach ($sub in [System.IO.Directory]::GetDirectories($dir)) {
                $agents = Join-Path $sub "subagents"
                if (Test-Path -LiteralPath $agents -PathType Container) {
                    foreach ($f in [System.IO.Directory]::GetFiles($agents, "*.jsonl")) { $files.Add([pscustomobject]@{ Path = $f; Sub = $true }) }
                }
            }
            $claudeProjects.Add($label + " (" + $files.Count + " files)")
            foreach ($f in @($files | Sort-Object -Property Path)) { Read-ClaudeFile $f.Path $label $f.Sub }
        }
    }
    else {
        Add-Warning "claude_dir_missing" "the Claude transcripts folder was not found"
    }

    if (($script:Counters.local.files_read + $script:Counters.claude.files_read) -eq 0) {
        Stop-Report "no_source" "no local telemetry file and no Claude transcript could be read"
    }

    # -----------------------------------------------------------------------
    # Prices and costs (FR-U06)
    # -----------------------------------------------------------------------

    $columnPrice = @(
        @{ Field = "t_in"; Price = "input" }, @{ Field = "t_cw5"; Price = "cache_write_5m" },
        @{ Field = "t_cw1"; Price = "cache_write_1h" }, @{ Field = "t_cr"; Price = "cache_read" },
        @{ Field = "t_out"; Price = "output" }
    )
    $perMillion = 1000000.0

    $referenceEntry = $null
    if ($null -ne $cfg.referenceModel) {
        $referenceEntry = Find-PriceEntry $cfg.referenceModel
        if ($null -eq $referenceEntry) {
            Add-Warning "reference_model_unknown" "the reference model has no price entry: the local equivalent is n/a"
        }
    }
    else {
        Add-Warning "reference_model_unknown" "no reference model is configured: the local equivalent is n/a"
    }

    function Get-RowCost {
        param($Row, $Entry, [string[]]$Columns)
        if ($null -eq $Entry) { return [pscustomobject]@{ Cost = $null; Reason = "no matching price entry" } }
        $sum = 0.0
        $nullPrices = @()
        foreach ($column in $columnPrice) {
            if ($Columns -notcontains $column.Field) { continue }
            $count = [long]$Row.($column.Field)
            if ($count -eq 0) { continue }
            $price = $Entry[$column.Price]
            if ($null -eq $price) { $nullPrices += $column.Price; continue }
            $sum += ([double]$count / $perMillion) * [double]$price
        }
        if ($nullPrices.Count -gt 0) {
            return [pscustomobject]@{ Cost = $null; Reason = "null price: " + ($nullPrices -join ", ") }
        }
        return [pscustomobject]@{ Cost = $sum; Reason = "" }
    }

    # Rows with their cost: a Claude row by the price of its model, a local row by the reference model.
    function Get-PricedItems {
        param($Rows)
        $items = New-Object System.Collections.Generic.List[object]
        foreach ($row in $Rows) {
            if ($row.source -eq "claude") {
                $result = Get-RowCost $row (Find-PriceEntry $row.model) @("t_in", "t_cw5", "t_cw1", "t_cr", "t_out")
                $kind = "claude_cost"
            }
            elseif ($row.source -eq "remote") {
                # FR-712: the records' cost_usd summed; n/a when a record has none.
                if ($row.cost_missing -gt 0) { $result = [pscustomobject]@{ Cost = $null; Reason = ($row.cost_missing.ToString() + " record(s) without cost_usd") } }
                else { $result = [pscustomobject]@{ Cost = [double]$row.cost_usd; Reason = "" } }
                $kind = "remote_cost"
            }
            else {
                $result = Get-RowCost $row $referenceEntry @("t_in", "t_out")
                $kind = "local_equivalent"
            }
            $items.Add([pscustomobject]@{ Row = $row; Cost = $result.Cost; Kind = $kind; Reason = $result.Reason })
        }
        return , $items
    }

    # The buckets in order (ordinal: periods by date, phases by their place in the config, "no time" last).
    $bucketLabels = [string[]]@($script:BucketRows.Keys)
    $bucketOrders = [string[]]@($bucketLabels | ForEach-Object { $script:BucketInfo[$_].Order })
    [System.Array]::Sort($bucketOrders, $bucketLabels, [System.StringComparer]::Ordinal)

    # The rows of the whole selection: the rows of every bucket added up per source and model.
    $mergedRows = [ordered]@{}
    foreach ($label in $bucketLabels) {
        foreach ($row in $script:BucketRows[$label].Values) {
            $key = $row.source + "|" + $row.model
            if (-not $mergedRows.Contains($key)) { $mergedRows[$key] = New-RowObject $row.source $row.model }
            $sum = $mergedRows[$key]
            $sum.calls += $row.calls; $sum.failed_calls += $row.failed_calls; $sum.calls_without_counts += $row.calls_without_counts
            $sum.t_in += $row.t_in; $sum.t_cw5 += $row.t_cw5; $sum.t_cw1 += $row.t_cw1; $sum.t_cr += $row.t_cr
            $sum.t_out += $row.t_out; $sum.wall_ms += $row.wall_ms
            if ($null -ne $row.t_think) { $sum.t_think += $row.t_think }
            if ($row.source -eq "remote") { $sum.cost_usd += $row.cost_usd; $sum.cost_missing += $row.cost_missing }
        }
    }

    $rowList = Get-PricedItems $mergedRows.Values
    foreach ($item in $rowList) {
        if ($null -eq $item.Cost -and ($item.Row.source -eq "claude" -or $item.Row.source -eq "remote")) {
            Add-Warning "price_missing" ($item.Row.model + ": " + $item.Reason + "; the row is left out of the cost totals")
        }
    }
    $localUnpriced = @($rowList | Where-Object { $_.Row.source -eq "local" -and $null -eq $_.Cost }).Count
    if ($localUnpriced -gt 0 -and $null -ne $referenceEntry) {
        Add-Warning "price_missing" ("the reference model lacks a price the local tokens need: " + $localUnpriced + " local row(s) are left out of the equivalent total")
    }

    # -----------------------------------------------------------------------
    # Totals and shares (FR-U05), for the whole selection and for each period or phase
    # -----------------------------------------------------------------------

    function Sum-Field {
        param($Items, [string]$Field)
        $total = 0L
        foreach ($item in $Items) { $total += [long]$item.Row.$Field }
        return $total
    }
    function Sum-Cost {
        param($Items)
        $total = 0.0
        foreach ($item in $Items) { if ($null -ne $item.Cost) { $total += [double]$item.Cost } }
        return $total
    }
    function Get-Share {
        param([double]$Local, [double]$Claude)
        $denominator = $Local + $Claude
        if ($denominator -le 0) { return $null }
        return 100.0 * $Local / $denominator
    }

    function Get-Aggregate {
        param($Items)
        $claudeRows = @($Items | Where-Object { $_.Row.source -eq "claude" })
        $localRows = @($Items | Where-Object { $_.Row.source -eq "local" })
        $remoteRows = @($Items | Where-Object { $_.Row.source -eq "remote" })
        $claudeOut = Sum-Field $claudeRows "t_out"
        $localOut = Sum-Field $localRows "t_out"
        $remoteOut = Sum-Field $remoteRows "t_out"
        $claudeInAll = (Sum-Field $claudeRows "t_in") + (Sum-Field $claudeRows "t_cw5") + (Sum-Field $claudeRows "t_cw1") + (Sum-Field $claudeRows "t_cr")
        $remoteInAll = (Sum-Field $remoteRows "t_in") + (Sum-Field $remoteRows "t_cw5") + (Sum-Field $remoteRows "t_cw1") + (Sum-Field $remoteRows "t_cr")
        $localIn = Sum-Field $localRows "t_in"
        $claudeCost = Sum-Cost $claudeRows
        $remoteCost = Sum-Cost $remoteRows
        $localEquivalent = Sum-Cost $localRows
        $claudeExcluded = @($claudeRows | Where-Object { $null -eq $_.Cost }).Count
        $remoteExcluded = @($remoteRows | Where-Object { $null -eq $_.Cost }).Count
        $localExcluded = @($localRows | Where-Object { $null -eq $_.Cost }).Count
        $claudePricedRows = $claudeRows.Count - $claudeExcluded
        $remotePricedRows = $remoteRows.Count - $remoteExcluded
        $localPricedRows = $localRows.Count - $localExcluded

        # FR-712: the headline shares keep their definition (FR-U05); remote harness calls
        # are on the non-local side with Claude Code.
        $outShare = Get-Share $localOut ($claudeOut + $remoteOut)
        $allShare = Get-Share ($localIn + $localOut) ($claudeInAll + $claudeOut + $remoteInAll + $remoteOut)
        # cost share: n/a when a side that exists has no known cost, or when nothing is priced
        $costShare = $null
        $costKnown = $true
        if ($localRows.Count -gt 0 -and $localPricedRows -eq 0) { $costKnown = $false }
        if ($claudeRows.Count -gt 0 -and $claudePricedRows -eq 0) { $costKnown = $false }
        if ($remoteRows.Count -gt 0 -and $remotePricedRows -eq 0) { $costKnown = $false }
        if ($costKnown) { $costShare = Get-Share $localEquivalent ($claudeCost + $remoteCost) }

        $totals = [ordered]@{
            local = [ordered]@{
                calls = (Sum-Field $localRows "calls"); failed_calls = (Sum-Field $localRows "failed_calls")
                calls_without_counts = (Sum-Field $localRows "calls_without_counts")
                "in" = $localIn; "out" = $localOut; wall_ms = (Sum-Field $localRows "wall_ms")
                equivalent = $(if ($localRows.Count -gt 0 -and $localPricedRows -eq 0) { $null } else { $localEquivalent })
                rows_left_out = $localExcluded
            }
            claude = [ordered]@{
                calls = (Sum-Field $claudeRows "calls")
                "in" = (Sum-Field $claudeRows "t_in"); cache_write_5m = (Sum-Field $claudeRows "t_cw5")
                cache_write_1h = (Sum-Field $claudeRows "t_cw1"); cache_read = (Sum-Field $claudeRows "t_cr")
                "out" = $claudeOut; thinking = (Sum-Field $claudeRows "t_think"); in_all = $claudeInAll
                cost = $(if ($claudeRows.Count -gt 0 -and $claudePricedRows -eq 0) { $null } else { $claudeCost })
                rows_left_out = $claudeExcluded
            }
        }
        if ($remoteRows.Count -gt 0) {
            $totals["remote"] = [ordered]@{
                calls = (Sum-Field $remoteRows "calls"); failed_calls = (Sum-Field $remoteRows "failed_calls")
                "in" = (Sum-Field $remoteRows "t_in"); cache_write = ((Sum-Field $remoteRows "t_cw5") + (Sum-Field $remoteRows "t_cw1"))
                cache_read = (Sum-Field $remoteRows "t_cr"); "out" = $remoteOut
                cost = $(if ($remotePricedRows -eq 0) { $null } else { $remoteCost })
                rows_left_out = $remoteExcluded
            }
        }
        $shares = [ordered]@{ out_share = $outShare; cost_share = $costShare; all_tokens_share = $allShare }
        return [pscustomobject]@{ Totals = $totals; Shares = $shares; LocalExcluded = $localExcluded; ClaudeExcluded = ($claudeExcluded + $remoteExcluded) }
    }

    $overall = Get-Aggregate $rowList
    $outShare = $overall.Shares["out_share"]
    $costShare = $overall.Shares["cost_share"]
    $allShare = $overall.Shares["all_tokens_share"]
    $localExcluded = $overall.LocalExcluded
    $claudeExcluded = $overall.ClaudeExcluded

    # One entry per period or phase, in order
    $periodList = New-Object System.Collections.Generic.List[object]
    if ($script:GroupMode -ne "none") {
        foreach ($label in $bucketLabels) {
            $items = Get-PricedItems $script:BucketRows[$label].Values
            $periodList.Add([pscustomobject]@{ Info = $script:BucketInfo[$label]; Items = $items; Aggregate = (Get-Aggregate $items) })
        }
    }

    # Sessions (-BySession): counts and cost only, never any content
    $sessionList = New-Object System.Collections.Generic.List[object]
    if ($BySession) {
        $groups = [ordered]@{}
        foreach ($row in $script:SessionRows.Values) {
            $groupKey = $row.source + "|" + $row.project + "|" + $row.kind + "|" + $row.session_id
            if (-not $groups.Contains($groupKey)) {
                $groups[$groupKey] = [pscustomobject]@{
                    Source = $row.source; SessionId = $row.session_id; Kind = $row.kind; Project = $row.project
                    Models = 0; Calls = 0L; In = 0L; CacheWrite = 0L; CacheRead = 0L; Out = 0L
                    Cost = 0.0; Priced = 0; LeftOut = 0
                }
            }
            $group = $groups[$groupKey]
            $priced = (Get-PricedItems @($row))[0]
            $group.Models++
            $group.Calls += $row.calls; $group.In += $row.t_in; $group.CacheWrite += ($row.t_cw5 + $row.t_cw1)
            $group.CacheRead += $row.t_cr; $group.Out += $row.t_out
            if ($null -eq $priced.Cost) { $group.LeftOut++ } else { $group.Cost += [double]$priced.Cost; $group.Priced++ }
        }
        $ranked = @($groups.Values | Sort-Object -Property @{ Expression = { if ($_.Source -eq "claude") { 0 } else { 1 } } },
            @{ Expression = { if ($_.Priced -gt 0) { $_.Cost } else { -1.0 } }; Descending = $true },
            @{ Expression = { $_.Out }; Descending = $true }, @{ Expression = { $_.SessionId } })
        foreach ($group in $ranked) {
            $shortLength = 8
            if ($group.Source -eq "local") { $shortLength = 12 }
            $shortId = $group.SessionId
            if ($shortId.Length -gt $shortLength) { $shortId = $shortId.Substring(0, $shortLength) }
            $cost = $null
            if ($group.Priced -gt 0) { $cost = $group.Cost }
            $sessionList.Add([ordered]@{
                source = $group.Source; session_id = $group.SessionId; short_id = $shortId; kind = $group.Kind
                project = $group.Project; models = $group.Models; calls = $group.Calls
                "in" = $group.In; cache_write = $group.CacheWrite; cache_read = $group.CacheRead; "out" = $group.Out
                cost = $cost; cost_kind = $(if ($group.Source -eq "claude") { "claude_cost" } elseif ($group.Source -eq "remote") { "remote_cost" } else { "local_equivalent" })
                rows_left_out = $group.LeftOut
            })
        }
    }

    # Versions and their warning
    $versionList = @($script:Versions.Keys | Sort-Object)
    if ($null -ne $cfg.knownVersions) {
        $unknownVersions = @($versionList | Where-Object { $cfg.knownVersions -cnotcontains $_ })
        if ($unknownVersions.Count -gt 0) {
            Add-Warning "unknown_version" ("transcript version(s) outside the tested set: " + ($unknownVersions -join ", "))
        }
    }
    if ($script:Counters.local.excluded_records -gt 0) {
        Add-Warning "local_models_excluded" ($script:Counters.local.excluded_records.ToString() + " local record(s) of excluded model(s) were not counted (" + ($excludeLocal -join ", ") + ")")
    }
    if ($script:Counters.claude.duplicates_dropped -gt 0 -or $script:Counters.local.duplicates_dropped -gt 0) {
        Add-Warning "duplicates_dropped" ("duplicate records dropped: claude " + $script:Counters.claude.duplicates_dropped + ", local " + $script:Counters.local.duplicates_dropped)
    }
    $skippedTotal = $script:Counters.claude.skipped_lines + $script:Counters.local.skipped_lines
    if ($skippedTotal -gt 0) {
        Add-Warning "skipped_lines" ("lines that could not be read or lacked an id/model/time: claude " + $script:Counters.claude.skipped_lines + ", local " + $script:Counters.local.skipped_lines)
    }
    if ($script:Counters.claude.records_with_missing_fields -gt 0) {
        Add-Warning "records_with_missing_fields" ($script:Counters.claude.records_with_missing_fields.ToString() + " Claude record(s) lacked some usage fields (counted as 0)")
    }
    if ($script:Counters.claude.cache_write_unsplit_records -gt 0) {
        Add-Warning "cache_write_unsplit" ($script:Counters.claude.cache_write_unsplit_records.ToString() + " Claude record(s) gave the cache write total without a 5 minute / 1 hour split (counted as 5 minute)")
    }
    $outOfRange = $script:Counters.claude.out_of_range + $script:Counters.local.out_of_range
    if ($outOfRange -gt 0) {
        Add-Warning "records_out_of_range" ($outOfRange.ToString() + " record(s) were left out by -Since / -Until (a record without a usable time is outside any window): claude " + $script:Counters.claude.out_of_range + ", local " + $script:Counters.local.out_of_range)
    }

    # -----------------------------------------------------------------------
    # Build the report
    # -----------------------------------------------------------------------

    function ConvertTo-RowOut {
        param($Item)
        $r = $Item.Row
        return [ordered]@{
            source = $r.source; model = $r.model; calls = $r.calls
            failed_calls = $r.failed_calls; calls_without_counts = $r.calls_without_counts
            "in" = $r.t_in; cache_write_5m = $r.t_cw5; cache_write_1h = $r.t_cw1; cache_read = $r.t_cr
            "out" = $r.t_out; thinking = $r.t_think; wall_ms = $r.wall_ms
            cost = $Item.Cost; cost_kind = $Item.Kind
        }
    }

    $rowsOut = New-Object System.Collections.Generic.List[object]
    foreach ($item in $rowList) { $rowsOut.Add((ConvertTo-RowOut $item)) }

    $periodsOut = New-Object System.Collections.Generic.List[object]
    foreach ($period in $periodList) {
        $info = $period.Info
        $periodRows = New-Object System.Collections.Generic.List[object]
        foreach ($item in $period.Items) { $periodRows.Add((ConvertTo-RowOut $item)) }
        $isPhase = ($info.Kind -eq "phase")
        $startText = $null
        if ($null -ne $info.Start) { $startText = Format-Utc $info.Start }
        $endText = $null
        if ($null -ne $info.End) { $endText = Format-Utc $info.End }
        $intervalText = "start_inclusive_end_exclusive"
        if ($isPhase) { $intervalText = "start_exclusive_end_inclusive" }
        $periodsOut.Add([ordered]@{
            label = $info.Label; kind = $info.Kind; start = $startText; end = $endText
            interval = $intervalText; approximate = $isPhase
            rows = $periodRows.ToArray(); totals = $period.Aggregate.Totals; shares = $period.Aggregate.Shares
        })
    }

    $filterGroup = $script:GroupMode
    $report = [ordered]@{
        schema_version = 1
        range = [ordered]@{
            local  = [ordered]@{ first = (Format-Utc $script:Ranges.local.first); last = (Format-Utc $script:Ranges.local.last) }
            claude = [ordered]@{ first = (Format-Utc $script:Ranges.claude.first); last = (Format-Utc $script:Ranges.claude.last) }
        }
        filter = [ordered]@{
            since = (Format-Utc $script:SinceTime); until = (Format-Utc $script:UntilTime)
            group_by = $filterGroup; by_phase = ($script:GroupMode -eq "phase"); by_session = [bool]$BySession
            phases_approximate = ($script:GroupMode -eq "phase")
        }
        prices = [ordered]@{
            source_url = $cfg.source_url; retrieved = $cfg.retrieved; currency = $cfg.currency
            reference_model = $cfg.referenceModel
            note = "API list-price estimate, not a bill; local equivalent ignores quality"
        }
        scope = [ordered]@{ claude_projects = @($claudeProjects); versions = @($versionList) }
        rows = $rowsOut.ToArray()
        totals = $overall.Totals
        shares = $overall.Shares
        periods = $periodsOut.ToArray()
        sessions = $sessionList.ToArray()
        counters = $script:Counters
        warnings = $script:Warnings.ToArray()
    }

    function Format-Count {
        param($Value)
        if ($null -eq $Value) { return "-" }
        return ([long]$Value).ToString("N0", $script:Invariant)
    }
    function Format-Money {
        param($Value)
        if ($null -eq $Value) { return "n/a" }
        return "$" + ([double]$Value).ToString("N2", $script:Invariant)
    }
    function Format-Percent {
        param($Value)
        if ($null -eq $Value) { return "n/a" }
        return ([math]::Round([double]$Value, 1, [System.MidpointRounding]::AwayFromZero)).ToString("0.0", $script:Invariant) + "%"
    }

    function Add-TableLines {
        param($Lines, $Items, [int]$Width)
        $format = "{0,-6} {1,-" + $Width + "} {2,7} {3,13} {4,13} {5,15} {6,12} {7,10} {8,12} {9,10}"
        $Lines.Add(($format -f "SOURCE", "MODEL", "CALLS", "IN", "CACHE_WRITE", "CACHE_READ", "OUT", "THINKING", "COST/EQUIV", "WALL_S"))
        foreach ($item in $Items) {
            $r = $item.Row
            $cacheWrite = $r.t_cw5 + $r.t_cw1
            if ($r.source -eq "local") { $cacheWrite = $null; $cacheRead = $null } else { $cacheRead = $r.t_cr }
            $wall = "-"
            if ($r.source -eq "local") { $wall = ([double]$r.wall_ms / 1000.0).ToString("N0", $script:Invariant) }
            $Lines.Add(($format -f $r.source, $r.model, (Format-Count $r.calls), (Format-Count $r.t_in), (Format-Count $cacheWrite),
                    (Format-Count $cacheRead), (Format-Count $r.t_out), (Format-Count $r.t_think), (Format-Money $item.Cost), $wall))
        }
    }

    function Get-PeriodTitle {
        param($Info)
        if ($Info.Label -eq "(no time)") { return "Records without a usable time" }
        if ($Info.Kind -eq "day") { return "Day " + $Info.Label + " (UTC)" }
        if ($Info.Kind -eq "week") { return "Week of " + $Info.Label + " (UTC, Monday first)" }
        if ($Info.Kind -eq "month") { return "Month " + $Info.Label + " (UTC)" }
        $from = "beginning"
        if ($null -ne $Info.Start) { $from = Format-Utc $Info.Start }
        $to = "now"
        if ($null -ne $Info.End) { $to = Format-Utc $Info.End }
        return "Phase " + $Info.Label + " (" + $from + ", " + $to + "] APPROXIMATE"
    }

    if ($Json) {
        $text = ConvertTo-Json -InputObject $report -Depth 8
    }
    else {
        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add("HARNESS USAGE REPORT (read-only)")
        $localRange = "none"
        if ($null -ne $script:Ranges.local.first) { $localRange = (Format-Utc $script:Ranges.local.first) + " .. " + (Format-Utc $script:Ranges.local.last) }
        $claudeRange = "none"
        if ($null -ne $script:Ranges.claude.first) { $claudeRange = (Format-Utc $script:Ranges.claude.first) + " .. " + (Format-Utc $script:Ranges.claude.last) }
        $lines.Add("Range (UTC): local " + $localRange + " | claude " + $claudeRange)
        if ($null -ne $script:SinceTime -or $null -ne $script:UntilTime) {
            $sinceText = "beginning"
            if ($null -ne $script:SinceTime) { $sinceText = Format-Utc $script:SinceTime }
            $untilText = "now"
            if ($null -ne $script:UntilTime) { $untilText = Format-Utc $script:UntilTime }
            $lines.Add("Window (UTC): since " + $sinceText + " (inclusive), until " + $untilText + " (exclusive)")
        }
        if ($script:GroupMode -eq "phase") {
            $lines.Add("Phases: windows are APPROXIMATE (a tag date is when the tag was set, not when the work was done; work overlaps phases)")
        }
        elseif ($script:GroupMode -ne "none") {
            $lines.Add("Grouping: by " + $script:GroupMode + " (UTC)")
        }
        $priceInfo = "not available"
        if ($cfg.models.Count -gt 0) { $priceInfo = "source " + $cfg.source_url + ", retrieved " + $cfg.retrieved + ", currency " + $cfg.currency }
        $lines.Add("Prices: " + $priceInfo)
        $referenceText = "none"
        if ($null -ne $cfg.referenceModel) { $referenceText = $cfg.referenceModel }
        $lines.Add("Reference model for the local equivalent: " + $referenceText)
        $lines.Add("Claude cost is an API list-price estimate, not a bill; the local equivalent ignores quality differences.")
        $worktreeProjects = @($claudeProjects | Where-Object { $_.StartsWith("worktree:") })
        $otherProjects = @($claudeProjects | Where-Object { -not $_.StartsWith("worktree:") })
        $projectText = $otherProjects -join ", "
        if ($worktreeProjects.Count -gt 0) {
            if ($projectText.Length -gt 0) { $projectText += " + " }
            $projectText += $worktreeProjects.Count.ToString() + " worktree project(s) (the list is in -Json)"
        }
        if ($projectText.Length -eq 0) { $projectText = "none" }
        $lines.Add("Claude projects read: " + $projectText)
        if ($versionList.Count -gt 0) { $lines.Add("Claude Code versions in the transcripts: " + ($versionList -join ", ")) }
        $lines.Add("")

        $width = 5
        foreach ($item in $rowList) { if ($item.Row.model.Length -gt $width) { $width = $item.Row.model.Length } }
        if ($script:GroupMode -eq "none") {
            Add-TableLines $lines $rowList $width
        }
        else {
            foreach ($period in $periodList) {
                $lines.Add("--- " + (Get-PeriodTitle $period.Info) + " ---")
                if ($period.Items.Count -eq 0) { $lines.Add("  (no calls)") }
                else { Add-TableLines $lines $period.Items $width }
                $pt = $period.Aggregate.Totals
                $ps = $period.Aggregate.Shares
                $remotePart = ""
                if ($pt.Contains("remote")) { $remotePart = ", remote via harness out " + (Format-Count $pt["remote"]["out"]) + ", remote cost " + (Format-Money $pt["remote"]["cost"]) }
                $lines.Add("  Local out " + (Format-Count $pt["local"]["out"]) + ", Claude out " + (Format-Count $pt["claude"]["out"]) +
                    ", Claude cost " + (Format-Money $pt["claude"]["cost"]) + ", local equivalent " + (Format-Money $pt["local"]["equivalent"]) + $remotePart)
                $lines.Add("  Shares: output " + (Format-Percent $ps["out_share"]) + " | cost " + (Format-Percent $ps["cost_share"]) + " | all tokens " + (Format-Percent $ps["all_tokens_share"]))
                $lines.Add("")
            }
        }
        $lines.Add("")
        $lines.Add("Totals")
        $tl = $report["totals"]["local"]
        $tc = $report["totals"]["claude"]
        $lines.Add("  Local : " + (Format-Count $tl["calls"]) + " calls (" + (Format-Count $tl["failed_calls"]) + " failed, " +
            (Format-Count $tl["calls_without_counts"]) + " without token counts), in " + (Format-Count $tl["in"]) + ", out " + (Format-Count $tl["out"]) +
            ", equivalent " + (Format-Money $tl["equivalent"]) + " (rows left out for a missing price: " + $tl["rows_left_out"] + ")")
        $lines.Add("  Claude: " + (Format-Count $tc["calls"]) + " calls, in " + (Format-Count $tc["in"]) + ", cache write " +
            (Format-Count ($tc["cache_write_5m"] + $tc["cache_write_1h"])) + ", cache read " + (Format-Count $tc["cache_read"]) + ", out " +
            (Format-Count $tc["out"]) + ", cost " + (Format-Money $tc["cost"]) + " (rows left out for a missing price: " + $tc["rows_left_out"] + ")")
        if ($report["totals"].Contains("remote")) {
            $tr = $report["totals"]["remote"]
            $lines.Add("  Remote via harness: " + (Format-Count $tr["calls"]) + " calls (" + (Format-Count $tr["failed_calls"]) + " failed), in " + (Format-Count $tr["in"]) +
                ", cache write " + (Format-Count $tr["cache_write"]) + ", cache read " + (Format-Count $tr["cache_read"]) + ", out " + (Format-Count $tr["out"]) +
                ", cost " + (Format-Money $tr["cost"]) + " (rows left out for a record without cost_usd: " + $tr["rows_left_out"] + ")")
        }
        $lines.Add("")
        $lines.Add("Shares of the work done locally (local = Ollama models on this machine)")
        if ($report["totals"].Contains("remote")) { $lines.Add("  Remote calls made by the harness count on the non-local side, with Claude Code.") }
        $lines.Add("  Output tokens (headline): " + (Format-Percent $outShare))
        $lines.Add("  Cost, local equivalent vs Claude cost (headline): " + (Format-Percent $costShare) + "  [rows left out for a missing price: " + ($localExcluded + $claudeExcluded) + "]")
        $lines.Add("  All tokens: " + (Format-Percent $allShare) + "  [dominated by Claude's cache reads, which re-read the same context every turn; not a headline]")
        $lines.Add("")

        if ($BySession) {
            $textLimit = 20
            $lines.Add("Sessions (counts and cost only; a session id is not message content; the full ids are in -Json)")
            $lines.Add("  Claude: one row per session id and kind, ranked by list-price cost; local: one row per run id (cost = local equivalent)")
            $projectWidth = 7
            foreach ($entry in $sessionList) { if ($entry["project"].Length -gt $projectWidth) { $projectWidth = $entry["project"].Length } }
            $sessionFormat = "  {0,-6} {1,-24} {2,-8} {3,-" + $projectWidth + "} {4,7} {5,12} {6,14} {7,12}"
            $lines.Add(($sessionFormat -f "SOURCE", "SESSION", "KIND", "PROJECT", "CALLS", "OUT", "CACHE_READ", "COST/EQUIV"))
            foreach ($sourceName in @("claude", "local", "remote")) {
                $shown = 0
                $total = @($sessionList | Where-Object { $_["source"] -eq $sourceName }).Count
                foreach ($entry in $sessionList) {
                    if ($entry["source"] -ne $sourceName) { continue }
                    if ($shown -ge $textLimit) { break }
                    $shown++
                    $lines.Add(($sessionFormat -f $entry["source"], $entry["short_id"], $entry["kind"], $entry["project"], (Format-Count $entry["calls"]),
                            (Format-Count $entry["out"]), (Format-Count $entry["cache_read"]), (Format-Money $entry["cost"])))
                }
                if ($total -gt $shown) { $lines.Add("  (" + $sourceName + ": " + $shown + " of " + $total + " shown; all are in -Json)") }
            }
            $lines.Add("")
        }

        $lines.Add("Warnings: " + $script:Warnings.Count)
        foreach ($warning in $script:Warnings) { $lines.Add("  WARNING " + $warning.code + ": " + $warning.text) }
        $c = $script:Counters
        $lines.Add("Counters: claude files " + $c.claude.files_read + ", records " + $c.claude.records_counted + ", duplicates dropped " + $c.claude.duplicates_dropped +
            ", snapshots replaced " + $c.claude.snapshots_replaced + ", skipped lines " + $c.claude.skipped_lines + ", synthetic or all-zero skipped " + $c.claude.skipped_synthetic_or_zero +
            ", out of range " + $c.claude.out_of_range)
        $lines.Add("          local files " + $c.local.files_read + ", records " + $c.local.records_counted + ", duplicates dropped " + $c.local.duplicates_dropped +
            ", skipped lines " + $c.local.skipped_lines + ", excluded " + $c.local.excluded_records + ", no call " + $c.local.no_call_records +
            ", out of range " + $c.local.out_of_range + $(if ($c.local.remote_records -gt 0) { ", remote via harness " + $c.local.remote_records } else { "" }))
        $text = ($lines -join "`r`n")
    }

    # -OutFile branch: the only place in this script that creates a file (never overwrites).
    function Write-ReportFile {
        param([string]$Path, [string]$Content)
        $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($Content + "`r`n")
            $stream.Write($bytes, 0, $bytes.Length)
        }
        finally { $stream.Dispose() }
    }

    if ($null -ne $outFull) {
        Write-ReportFile $outFull $text
        Write-Output ("OUTFILE: runs\" + [System.IO.Path]::GetFileName($outFull))
    }
    else {
        Write-Output $text
    }
}
catch {
    Stop-Report "internal_error" $_.Exception.GetType().Name
}

exit 0
