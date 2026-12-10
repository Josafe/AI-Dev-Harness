# Unified CLI library (Phase 3 work package B3: FR-301, FR-302, FR-308, FR-309, FR-318).
#
# Dot-sourced by scripts\harness.ps1 and by the tests. Dot-sourcing defines functions
# and a few script variables; it prints nothing and sends nothing. Windows PowerShell
# 5.1, ASCII only.
#
#   Parser (FR-302)
#     ConvertFrom-HarnessCliArguments -Arguments   $args -> { ok, command, options, message }
#     Test-HarnessCliInvocation -Command -Options  value rules, required options, paths
#   Dispatch
#     Invoke-HarnessCli -Command -Options [-StageScripts] [-Hook] [-Result] [-ContextFile]
#         the test entry (RN-7). Prints the protocol lines to the success stream and sets
#         -Result.exitCode (results never travel in the pipeline). -ContextFile (B7) is
#         the context file of the run: copied to runs\<id>\inputs\context.txt and passed as
#         -ContextFile to the agent stages; B8 fills it from -Include.
#   Handlers (one function per command, see $script:HarnessCliHandlers)
#     stages, config, doctor, validate      B3
#     unsupported stages (exit 4)           B3
#     specify                               B4 (run layout, manifest checkpoints,
#                                           telemetry correlation, names, overwrite)
#     review, revise                        B5 (one agent stage per run; RN-12)
#     status, list                          B5 (read-only; derived status, FR-309)
#     artifact lock, concurrent_run_detected  B6 (specify, review, revise; FR-310, FR-311 d)
#     scan, context                         stubs until B8
#
# HOW A COMMAND IS DISPATCHED (interface for B4 and later)
#   Invoke-HarnessCli validates the command and its options, then calls
#       & <handler name> -Command <canonical name> -Options <normalized ordered
#         dictionary> -Context <hashtable>
#   Options holds the canonical option names (TargetPath, Name, Task, TaskFile, Mode,
#   Include, Model, Profile, RunId, Overwrite, LoadCheck, Revision, SpecFile, Last,
#   Agent, Json); a switch is $true; TargetPath, TaskFile and SpecFile are absolute;
#   Mode (default requirements) and Revision (default 0, an [int]) are always set for
#   the commands that take them; Last is an [int].
#   Context: HarnessRoot, StageScripts (runner, validator, reviewer, reviser, scan,
#   context: absolute paths, or the mock paths of -StageScripts), Hook (a script
#   block or $null) and ExitCode, which the handler sets (default 2). A handler writes
#   its lines to the success stream and never calls exit. To plug a command in, B4
#   replaces the stub function Invoke-HarnessCommandSpecify (same name and parameters).
#
# Errors are lines "ERROR: <token>: <text>" (FR-308, FR-309); the text never holds task
# text. Argument errors exit 2 and never create a manifest or a run directory.

. (Join-Path $PSScriptRoot 'config.ps1')
. (Join-Path $PSScriptRoot 'telemetry.ps1')
. (Join-Path $PSScriptRoot 'agent-exec.ps1')
. (Join-Path $PSScriptRoot 'manifest.ps1')
. (Join-Path $PSScriptRoot 'workflow.ps1')
. (Join-Path $PSScriptRoot 'file-policy.ps1')
. (Join-Path $PSScriptRoot 'proposal.ps1')
. (Join-Path $PSScriptRoot 'application.ps1')
. (Join-Path $PSScriptRoot 'providers.ps1')

$script:HarnessCliLibDirectory = $PSScriptRoot

# ---------------------------------------------------------------------------
# The literal argument table (FR-302)
# ---------------------------------------------------------------------------

# Every option name, canonical spelling; the three switches take no value.
$script:HarnessCliOptionNames = @('TargetPath', 'Name', 'Task', 'TaskFile', 'Mode', 'Include', 'Model', 'Profile', 'RunId', 'Overwrite', 'LoadCheck', 'Revision', 'SpecFile', 'Last', 'Agent', 'Json', 'ApprovedBy', 'Verify', 'RestoredFrom', 'Applied', 'Command', 'CommandFile', 'ExitCode', 'WorkingDirectory', 'NotVerified', 'Executor', 'NoEscalation')
$script:HarnessCliSwitchNames = @('Json', 'Overwrite', 'LoadCheck', 'NotVerified', 'NoEscalation')

# Command -> Required, OneOf (exactly one of the two), Optional. Order of the table is
# the order of 'harness stages'.
$script:HarnessCliCommands = [ordered]@{
    specify        = @{ Required = @('TargetPath', 'Name'); OneOf = @('Task', 'TaskFile'); Optional = @('Mode', 'Include', 'Model', 'Profile', 'RunId', 'Overwrite', 'LoadCheck', 'NoEscalation') }
    review         = @{ Required = @('TargetPath', 'Name'); OneOf = @('Task', 'TaskFile'); Optional = @('Revision', 'Mode', 'Model', 'Profile', 'RunId', 'Overwrite') }
    revise         = @{ Required = @('TargetPath', 'Name', 'Revision'); OneOf = @('Task', 'TaskFile'); Optional = @('Mode', 'Model', 'Profile', 'RunId', 'Overwrite', 'NoEscalation') }
    scan           = @{ Required = @('TargetPath'); OneOf = @(); Optional = @('RunId') }
    context        = @{ Required = @('TargetPath', 'Include'); OneOf = @(); Optional = @('RunId') }
    validate       = @{ Required = @('SpecFile'); OneOf = @(); Optional = @('Mode') }
    status         = @{ Required = @('RunId'); OneOf = @(); Optional = @('Json') }
    list           = @{ Required = @(); OneOf = @(); Optional = @('Last', 'Json') }
    stages         = @{ Required = @(); OneOf = @(); Optional = @('Json') }
    config         = @{ Required = @(); OneOf = @(); Optional = @('Agent', 'Model', 'Profile', 'Json') }
    doctor         = @{ Required = @(); OneOf = @(); Optional = @('Json', 'LoadCheck') }
    architecture   = @{ Required = @(); OneOf = @(); Optional = @('TargetPath', 'RunId') }
    plan           = @{ Required = @(); OneOf = @(); Optional = @('TargetPath', 'RunId') }
    qa             = @{ Required = @(); OneOf = @(); Optional = @('TargetPath', 'RunId') }
    'code-review'  = @{ Required = @(); OneOf = @(); Optional = @('TargetPath', 'RunId') }
    develop        = @{ Required = @('TargetPath', 'Name'); OneOf = @('Task', 'TaskFile'); Optional = @('Include', 'Model', 'Profile', 'RunId', 'NoEscalation') }
    approve        = @{ Required = @('TargetPath', 'Name', 'Revision', 'ApprovedBy'); OneOf = @(); Optional = @('Mode', 'RunId', 'Overwrite') }
    # Phase 6 (FR-602, D-608): two tokens; -RunId names the develop run (A-606).
    'proposal check' = @{ Required = @('TargetPath', 'RunId'); OneOf = @(); Optional = @('Verify', 'RestoredFrom') }
    # Phase 6 (FR-604): -RunId names the develop run; the command or -NotVerified rule is
    # checked by the handler (Test-HarnessCliRecordArguments), before anything is read.
    record         = @{ Required = @('TargetPath', 'RunId', 'Applied', 'ApprovedBy'); OneOf = @(); Optional = @('Command', 'CommandFile', 'ExitCode', 'WorkingDirectory', 'NotVerified', 'Executor') }
}

$script:HarnessCliModes = @('requirements', 'baseline', 'documentation')

# The commands without a local agent (FR-308): exit 4, one stage of kind unsupported.
# Phase 5 (FR-503): develop is supported.
$script:HarnessCliUnsupported = @('architecture', 'plan', 'qa', 'code-review')

# The table of 'harness stages' (FR-309): name, supported, agent, reason.
$script:HarnessCliStageTable = @(
    @{ name = 'specify'; supported = $true; agent = 'spec'; reason = $null },
    @{ name = 'review'; supported = $true; agent = 'spec-reviewer'; reason = $null },
    @{ name = 'revise'; supported = $true; agent = 'spec-reviser'; reason = $null },
    @{ name = 'scan'; supported = $true; agent = $null; reason = $null },
    @{ name = 'context'; supported = $true; agent = $null; reason = $null },
    @{ name = 'validate'; supported = $true; agent = $null; reason = $null },
    @{ name = 'architecture'; supported = $false; agent = $null; reason = 'no_local_agent' },
    @{ name = 'plan'; supported = $false; agent = $null; reason = 'no_local_agent' },
    @{ name = 'qa'; supported = $false; agent = $null; reason = 'no_local_agent' },
    @{ name = 'code-review'; supported = $false; agent = $null; reason = 'no_local_agent' },
    @{ name = 'approve'; supported = $true; agent = $null; reason = $null },
    @{ name = 'develop'; supported = $true; agent = 'developer'; reason = $null },
    @{ name = 'proposal check'; supported = $true; agent = $null; reason = $null },
    @{ name = 'record'; supported = $true; agent = $null; reason = $null }
)

# Command -> handler function. B4, B5 and B8 replace the stubs by defining a function of
# the same name later in the file (or in cli.ps1 itself).
$script:HarnessCliHandlers = @{
    specify        = 'Invoke-HarnessCommandSpecify'
    review         = 'Invoke-HarnessCommandReview'
    revise         = 'Invoke-HarnessCommandRevise'
    scan           = 'Invoke-HarnessCommandScan'
    context        = 'Invoke-HarnessCommandContext'
    validate       = 'Invoke-HarnessCommandValidate'
    status         = 'Invoke-HarnessCommandStatus'
    list           = 'Invoke-HarnessCommandList'
    stages         = 'Invoke-HarnessCommandStages'
    config         = 'Invoke-HarnessCommandConfig'
    doctor         = 'Invoke-HarnessCommandDoctor'
    architecture   = 'Invoke-HarnessCommandUnsupported'
    plan           = 'Invoke-HarnessCommandUnsupported'
    qa             = 'Invoke-HarnessCommandUnsupported'
    'code-review'  = 'Invoke-HarnessCommandUnsupported'
    develop        = 'Invoke-HarnessCommandDevelop'
    approve        = 'Invoke-HarnessCommandApprove'
    'proposal check' = 'Invoke-HarnessCommandProposalCheck'
    record         = 'Invoke-HarnessCommandRecord'
}

$script:HarnessCliStageScriptKeys = @('runner', 'validator', 'reviewer', 'reviser', 'scan', 'context', 'developer')

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

# Text for a message line: one line, printable ASCII, at most 300 characters (B4: the
# manifest keeps up to 500 with -MaxLength, FR-307).
function Format-HarnessCliText {
    param([AllowNull()][string]$Text, [int]$MaxLength = 300)

    if ($null -eq $Text) { return '' }
    $builder = New-Object System.Text.StringBuilder
    foreach ($c in $Text.ToCharArray()) {
        if ($c -ge [char]32 -and $c -le [char]126) { [void]$builder.Append($c) }
        elseif ($c -eq [char]10 -or $c -eq [char]13 -or $c -eq [char]9) { [void]$builder.Append(' ') }
        else { [void]$builder.Append('?') }
        if ($builder.Length -ge $MaxLength) { break }
    }
    return $builder.ToString()
}

# "ERROR: <token>: <text>" on the success stream (stdout of the process).
function Write-HarnessCliError {
    param([Parameter(Mandatory = $true)][string]$Token, [AllowNull()][string]$Text)

    Write-Output ('ERROR: ' + $Token + ': ' + (Format-HarnessCliText -Text $Text))
}

function ConvertTo-HarnessCliJson {
    param([Parameter(Mandatory = $true)]$Value)

    return (ConvertTo-Json -InputObject $Value -Depth 10 -Compress)
}

# ---------------------------------------------------------------------------
# Paths (FR-302: GetFullPath against the PowerShell location, no trailing separator,
# 8.3 names expanded)
# ---------------------------------------------------------------------------

# Expands the 8.3 (short) components of an absolute path to their long names.
function Expand-HarnessCliShortPath {
    param([Parameter(Mandatory = $true)][string]$Path)

    if ($Path.IndexOf('~') -lt 0) { return $Path }
    $root = [System.IO.Path]::GetPathRoot($Path)
    if ([string]::IsNullOrEmpty($root) -or $Path.Length -le $root.Length) { return $Path }
    $current = $root
    foreach ($part in $Path.Substring($root.Length).Split([char]'\')) {
        if ($part.Length -eq 0) { continue }
        $next = $current.TrimEnd([char]'\') + '\' + $part
        if ($part.IndexOf('~') -ge 0) {
            try {
                $found = @([System.IO.Directory]::GetFileSystemEntries($current, $part))
                if ($found.Count -ge 1) { $next = $found[0] }
            }
            catch { $next = $current.TrimEnd([char]'\') + '\' + $part }
        }
        $current = $next
    }
    return $current
}

# An absolute, normalized path: a relative path is resolved against the PowerShell
# location (not the process directory), trailing separators are removed (not from a
# root), 8.3 names are expanded. Throws on a path .NET refuses.
function Resolve-HarnessCliPath {
    param([Parameter(Mandatory = $true)][string]$Path)

    $base = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath
    $full = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($base, $Path))
    $root = [System.IO.Path]::GetPathRoot($full)
    if ($full.Length -gt $root.Length) { $full = $full.TrimEnd([char]'\', [char]'/') }
    return (Expand-HarnessCliShortPath -Path $full)
}

function Test-HarnessCliReparsePoint {
    param([Parameter(Mandatory = $true)][string]$Path)

    return ((([System.IO.File]::GetAttributes($Path)) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

# The harness root: the parent of the folder that holds lib\cli.ps1's folder.
function Get-HarnessCliRoot {
    $scripts = Split-Path -Parent $script:HarnessCliLibDirectory
    return (Resolve-HarnessCliPath -Path (Split-Path -Parent $scripts))
}

# Result { ok, message, path } for a -TargetPath value: it must exist, be a folder, not be
# a reparse point and not equal or contain the harness root (OQ-314).
function Resolve-HarnessCliTarget {
    param([Parameter(Mandatory = $true)][string]$Value, [Parameter(Mandatory = $true)][string]$HarnessRoot)

    $path = $null
    try { $path = Resolve-HarnessCliPath -Path $Value }
    catch { return [pscustomobject]@{ ok = $false; message = '-TargetPath is not a valid path.'; path = $null } }

    if (-not [System.IO.Directory]::Exists($path)) {
        if ([System.IO.File]::Exists($path)) { return [pscustomobject]@{ ok = $false; message = '-TargetPath is a file, not a folder.'; path = $null } }
        return [pscustomobject]@{ ok = $false; message = '-TargetPath does not exist.'; path = $null }
    }
    if (Test-HarnessCliReparsePoint -Path $path) {
        return [pscustomobject]@{ ok = $false; message = '-TargetPath is a reparse point (junction or symbolic link).'; path = $null }
    }
    $rootWithSeparator = $HarnessRoot.TrimEnd([char]'\') + '\'
    $targetWithSeparator = $path.TrimEnd([char]'\') + '\'
    if ($rootWithSeparator.StartsWith($targetWithSeparator, [System.StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ ok = $false; message = '-TargetPath is the harness root or a folder that contains it.'; path = $null }
    }
    return [pscustomobject]@{ ok = $true; message = $null; path = $path }
}

# Result { ok, message, path } for a file option (-SpecFile, -TaskFile): it must exist.
function Resolve-HarnessCliFile {
    param([Parameter(Mandatory = $true)][string]$Value, [Parameter(Mandatory = $true)][string]$OptionName)

    $path = $null
    try { $path = Resolve-HarnessCliPath -Path $Value }
    catch { return [pscustomobject]@{ ok = $false; message = "-$OptionName is not a valid path."; path = $null } }
    if (-not [System.IO.File]::Exists($path)) { return [pscustomobject]@{ ok = $false; message = "-$OptionName does not name an existing file."; path = $null } }
    return [pscustomobject]@{ ok = $true; message = $null; path = $path }
}

# ---------------------------------------------------------------------------
# Value rules (FR-302, FR-319, FR-304)
# ---------------------------------------------------------------------------

# FR-319 (OQ-315): a -Name is at most 64 characters (checked in the parser, before any run).
$script:HarnessCliNameMaxLength = 64

# FR-319: the name of a specification written by the CLI.
function Test-HarnessCliName {
    param([AllowNull()][AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrEmpty($Name)) { return $false }
    if ($Name -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._-]*\z') { return $false }
    $lower = $Name.ToLowerInvariant()
    if ($lower.EndsWith('.review', [System.StringComparison]::Ordinal)) { return $false }
    if ($lower -cmatch '\.revised-v[0-9]+\z') { return $false }
    if ($lower -cmatch '\.revised-v[0-9]+\.') { return $false }
    if ($lower.EndsWith('.', [System.StringComparison]::Ordinal)) { return $false }
    $stem = $Name.Split([char]'.')[0].ToUpperInvariant()
    if ($stem -cmatch '\A(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])\z') { return $false }
    return $true
}

# The files `review` and `revise` read (FR-319), in <target>\.ai-harness\specs\.
# review -Revision N: <Name>.md (N = 0) or <Name>.revised-vN.md.
# revise -Revision N: the specification of revision N-1 and its review file.
# Nothing is created; a missing level is a missing file.
function Get-HarnessCliSpecInputs {
    param([Parameter(Mandatory = $true)][string]$Command, [Parameter(Mandatory = $true)][string]$TargetPath, [Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][int]$Revision)

    $directory = Join-Path (Join-Path $TargetPath '.ai-harness') 'specs'
    $stem = $Name
    $read = $Revision
    if ($Command -ceq 'revise') { $read = $Revision - 1 }
    if ($read -gt 0) { $stem = $Name + '.revised-v' + $read }
    $files = @((Join-Path $directory ($stem + '.md')))
    if ($Command -ceq 'revise') { $files += (Join-Path $directory ($stem + '.review.md')) }
    return @($files)
}

# Value-level validation of an options dictionary against the FR-302 table. Result
# { ok, message, command, options }: options is the normalized ordered dictionary
# (see the header). The message never contains a value of -Task.
function Test-HarnessCliInvocation {
    param(
        [AllowNull()][AllowEmptyString()][string]$Command,
        [AllowNull()]$Options,
        [Parameter(Mandatory = $true)][string]$HarnessRoot
    )

    $failure = { param($text) return [pscustomobject]@{ ok = $false; message = $text; command = $null; options = $null } }

    $canonicalCommand = $null
    foreach ($name in $script:HarnessCliCommands.Keys) {
        if ([string]::Equals($name, [string]$Command, [System.StringComparison]::OrdinalIgnoreCase)) { $canonicalCommand = $name }
    }
    if ($null -eq $canonicalCommand) {
        if ([string]::IsNullOrEmpty($Command)) { return (& $failure 'no command given.') }
        return (& $failure ("unknown command '" + (Format-HarnessIdForMessage -Id $Command) + "'."))
    }
    $rule = $script:HarnessCliCommands[$canonicalCommand]
    $allowed = @($rule.Required) + @($rule.OneOf) + @($rule.Optional)

    # Names: canonical spelling, allowed for the command, once.
    $given = [ordered]@{}
    if ($null -ne $Options) {
        if (-not ($Options -is [System.Collections.IDictionary])) { return (& $failure 'the options must be a dictionary.') }
        foreach ($key in @($Options.Keys)) {
            $canonicalName = $null
            foreach ($known in $script:HarnessCliOptionNames) {
                if ([string]::Equals($known, [string]$key, [System.StringComparison]::OrdinalIgnoreCase)) { $canonicalName = $known }
            }
            $shown = Format-HarnessIdForMessage -Id ([string]$key)
            if ($null -eq $canonicalName) { return (& $failure ("unknown option '-" + $shown + "'.")) }
            if ($allowed -cnotcontains $canonicalName) { return (& $failure ("option '-" + $canonicalName + "' is not valid for '" + $canonicalCommand + "'.")) }
            if ($given.Contains($canonicalName)) { return (& $failure ("option '-" + $canonicalName + "' is given twice.")) }
            $value = $Options[$key]
            if ($script:HarnessCliSwitchNames -ccontains $canonicalName) {
                if ($value -is [bool]) {
                    if ($value) { $given[$canonicalName] = $true }
                    continue
                }
                return (& $failure ("option '-" + $canonicalName + "' is a switch and takes no value."))
            }
            $text = [string]$value
            if ([string]::IsNullOrWhiteSpace($text)) { return (& $failure ("option '-" + $canonicalName + "' has an empty value.")) }
            $given[$canonicalName] = $text
        }
    }

    foreach ($required in @($rule.Required)) {
        if (-not $given.Contains($required)) { return (& $failure ("missing required option '-" + $required + "'.")) }
    }
    if (@($rule.OneOf).Count -eq 2) {
        $count = @($rule.OneOf | Where-Object { $given.Contains($_) }).Count
        if ($count -eq 0) { return (& $failure "one of '-Task' or '-TaskFile' is required.") }
        if ($count -eq 2) { return (& $failure "'-Task' and '-TaskFile' cannot be used together.") }
    }
    if ($given.Contains('Model') -and $given.Contains('Profile')) { return (& $failure "'-Model' and '-Profile' cannot be used together.") }
    if ($given.Contains('Verify') -and $given.Contains('RestoredFrom')) { return (& $failure "'-Verify' and '-RestoredFrom' cannot be used together.") }

    $normalized = [ordered]@{}
    foreach ($name in $given.Keys) { $normalized[$name] = $given[$name] }

    # Mode: exactly one of the three, lower case.
    if ($allowed -ccontains 'Mode') {
        if ($normalized.Contains('Mode')) {
            if ($script:HarnessCliModes -cnotcontains [string]$normalized['Mode']) { return (& $failure "'-Mode' must be requirements, baseline or documentation.") }
        }
        else { $normalized['Mode'] = 'requirements' }
    }
    if ($normalized.Contains('Revision')) {
        if ([string]$normalized['Revision'] -cnotmatch '\A[0-9]{1,9}\z') { return (& $failure "'-Revision' must be a number (digits only).") }
        $normalized['Revision'] = [int]$normalized['Revision']
    }
    elseif ($allowed -ccontains 'Revision') { $normalized['Revision'] = 0 }
    if ($canonicalCommand -ceq 'revise' -and [int]$normalized['Revision'] -lt 1) { return (& $failure "'-Revision' of 'revise' must be at least 1.") }
    if ($normalized.Contains('Last')) {
        if ([string]$normalized['Last'] -cnotmatch '\A[0-9]{1,9}\z' -or [int]$normalized['Last'] -lt 1) { return (& $failure "'-Last' must be a positive integer.") }
        $normalized['Last'] = [int]$normalized['Last']
    }
    # FR-602: -RestoredFrom names a backup set, an integer of 1 or more.
    if ($normalized.Contains('RestoredFrom')) {
        if ([string]$normalized['RestoredFrom'] -cnotmatch '\A[0-9]{1,9}\z' -or [int]$normalized['RestoredFrom'] -lt 1) { return (& $failure "'-RestoredFrom' must be an integer of 1 or more.") }
        $normalized['RestoredFrom'] = [int]$normalized['RestoredFrom']
    }
    if ($normalized.Contains('Name') -and ([string]$normalized['Name']).Length -gt $script:HarnessCliNameMaxLength) {
        return (& $failure "'-Name' is longer than $($script:HarnessCliNameMaxLength) characters.")
    }
    if ($normalized.Contains('Name') -and -not (Test-HarnessCliName -Name ([string]$normalized['Name']))) {
        return (& $failure "'-Name' is not a valid specification name.")
    }
    # FR-505: -ApprovedBy is a label of 1 to 64 characters of [A-Za-z0-9 ._-]; approve
    # -Revision is at most 999 (the range the approval check accepts).
    if ($normalized.Contains('ApprovedBy') -and [string]$normalized['ApprovedBy'] -cnotmatch '\A[A-Za-z0-9 ._-]{1,64}\z') {
        return (& $failure "'-ApprovedBy' must be 1 to 64 characters of letters, digits, space, '.', '_' or '-'.")
    }
    if ($canonicalCommand -ceq 'approve' -and [int]$normalized['Revision'] -gt 999) { return (& $failure "'-Revision' of 'approve' must be at most 999.") }
    # FR-604: -ExitCode is a 32-bit signed integer; -Executor is claude-code or human (D-606);
    # -Command follows the character rules (never shown in a message, never run).
    if ($normalized.Contains('ExitCode')) {
        $exitValue = ConvertTo-HarnessApplicationExitCode -Text ([string]$normalized['ExitCode'])
        if ($null -eq $exitValue) { return (& $failure "'-ExitCode' must be an integer (an optional '-' and 1 to 10 digits) that fits a 32-bit signed integer.") }
        $normalized['ExitCode'] = [int]$exitValue
    }
    if ($normalized.Contains('Executor') -and @('claude-code', 'human') -cnotcontains [string]$normalized['Executor']) { return (& $failure "'-Executor' must be claude-code or human.") }
    if ($normalized.Contains('Command')) {
        $commandIssue = Test-HarnessApplicationCommandText -Text ([string]$normalized['Command'])
        if ($null -ne $commandIssue) { return (& $failure ("'-Command' breaks the -Command rules (" + $commandIssue + ').')) }
    }
    if ($normalized.Contains('RunId')) {
        $runId = [string]$normalized['RunId']
        $valid = $false
        if ($canonicalCommand -ceq 'status') { $valid = ($runId -cmatch '\A[A-Za-z0-9][A-Za-z0-9._-]{0,68}\z') }
        else { $valid = (Test-HarnessRunId -Id $runId) }
        if (-not $valid) { return (& $failure ("'-RunId' '" + (Format-HarnessIdForMessage -Id $runId) + "' is not a valid run id.")) }
    }

    if ($normalized.Contains('TargetPath')) {
        $target = Resolve-HarnessCliTarget -Value ([string]$normalized['TargetPath']) -HarnessRoot $HarnessRoot
        if (-not $target.ok) { return (& $failure $target.message) }
        $normalized['TargetPath'] = $target.path
    }
    foreach ($fileOption in @('TaskFile', 'SpecFile', 'Verify', 'CommandFile')) {
        if ($normalized.Contains($fileOption)) {
            $file = Resolve-HarnessCliFile -Value ([string]$normalized[$fileOption]) -OptionName $fileOption
            if (-not $file.ok) { return (& $failure $file.message) }
            $normalized[$fileOption] = $file.path
        }
    }

    # review and revise read existing files: a missing input is an argument error, before
    # any run exists (FR-319).
    # FR-505: approve reads the revision file it approves (the file review would read).
    if ($canonicalCommand -ceq 'review' -or $canonicalCommand -ceq 'revise' -or $canonicalCommand -ceq 'approve') {
        $inputCommand = $canonicalCommand
        if ($inputCommand -ceq 'approve') { $inputCommand = 'review' }
        foreach ($input in @(Get-HarnessCliSpecInputs -Command $inputCommand -TargetPath ([string]$normalized['TargetPath']) -Name ([string]$normalized['Name']) -Revision ([int]$normalized['Revision']))) {
            if (-not [System.IO.File]::Exists($input)) { return (& $failure ("the input file '" + [System.IO.Path]::GetFileName($input) + "' does not exist in the target's .ai-harness\specs folder.")) }
        }
    }

    return [pscustomobject]@{ ok = $true; message = $null; command = $canonicalCommand; options = $normalized }
}

# ---------------------------------------------------------------------------
# The $args parser (FR-302). An option is -Name value (the next element, whatever it
# starts with); -Json, -Overwrite, -LoadCheck are switches. Result { ok, command,
# options, message }; options holds the canonical names with string values or $true.
# ---------------------------------------------------------------------------

function ConvertFrom-HarnessCliArguments {
    param([AllowNull()][object[]]$Arguments)

    $items = @($Arguments)
    $failure = { param($text) return [pscustomobject]@{ ok = $false; command = $null; options = $null; message = $text } }

    if ($items.Count -eq 0) { return (& $failure 'no command given.') }
    $commandToken = [string]$items[0]
    $canonicalCommand = $null
    $index = 1
    # D-608: 'proposal check' is two tokens. A single token holding a space never names a
    # command; 'proposal' needs the sub-command 'check'.
    if ([string]::Equals($commandToken, 'proposal', [System.StringComparison]::OrdinalIgnoreCase)) {
        if ($items.Count -lt 2) { return (& $failure "the command 'proposal' needs its sub-command: 'proposal check'.") }
        $subToken = [string]$items[1]
        if (-not [string]::Equals($subToken, 'check', [System.StringComparison]::OrdinalIgnoreCase)) {
            return (& $failure ("unknown sub-command '" + (Format-HarnessIdForMessage -Id $subToken) + "' of 'proposal'; the only one is 'check'."))
        }
        $canonicalCommand = 'proposal check'
        $index = 2
    }
    else {
        foreach ($name in $script:HarnessCliCommands.Keys) {
            if ($name.IndexOf([char]' ') -ge 0) { continue }
            if ([string]::Equals($name, $commandToken, [System.StringComparison]::OrdinalIgnoreCase)) { $canonicalCommand = $name }
        }
    }
    if ($null -eq $canonicalCommand) {
        if ($commandToken.StartsWith('-', [System.StringComparison]::Ordinal) -or $commandToken.Length -eq 0) { return (& $failure 'no command given: the first argument must be a command.') }
        return (& $failure ("unknown command '" + (Format-HarnessIdForMessage -Id $commandToken) + "'."))
    }
    $rule = $script:HarnessCliCommands[$canonicalCommand]
    $allowed = @($rule.Required) + @($rule.OneOf) + @($rule.Optional)

    $options = [ordered]@{}
    while ($index -lt $items.Count) {
        $token = [string]$items[$index]
        if (-not ($token.StartsWith('-', [System.StringComparison]::Ordinal) -and $token.Length -gt 1)) {
            return (& $failure ("unexpected argument '" + (Format-HarnessIdForMessage -Id $token) + "'."))
        }
        $given = $token.Substring(1)
        $canonicalName = $null
        foreach ($known in $script:HarnessCliOptionNames) {
            if ([string]::Equals($known, $given, [System.StringComparison]::OrdinalIgnoreCase)) { $canonicalName = $known }
        }
        if ($null -eq $canonicalName) { return (& $failure ("unknown option '-" + (Format-HarnessIdForMessage -Id $given) + "'.")) }
        if ($allowed -cnotcontains $canonicalName) { return (& $failure ("option '-" + $canonicalName + "' is not valid for '" + $canonicalCommand + "'.")) }
        if ($options.Contains($canonicalName)) { return (& $failure ("option '-" + $canonicalName + "' is given twice.")) }
        if ($script:HarnessCliSwitchNames -ccontains $canonicalName) {
            $options[$canonicalName] = $true
            $index++
            continue
        }
        if ($index + 1 -ge $items.Count) { return (& $failure ("option '-" + $canonicalName + "' needs a value.")) }
        $options[$canonicalName] = [string]$items[$index + 1]
        $index += 2
    }
    return [pscustomobject]@{ ok = $true; command = $canonicalCommand; options = $options; message = $null }
}

# ---------------------------------------------------------------------------
# Processes: nvidia-smi, ollama ps, git (read-only, bounded)
# ---------------------------------------------------------------------------

# Runs an executable with redirected output and a time limit. Never throws. Result
# { started, timedOut, exitCode, stdout }. Nothing is elevated; the process gets no stdin.
function Invoke-HarnessCliProcess {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string]$Arguments = '',
        [int]$TimeoutSec = 5
    )

    $result = [pscustomobject][ordered]@{ started = $false; timedOut = $false; exitCode = $null; stdout = '' }
    $process = $null
    try {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $FilePath
        $info.Arguments = $Arguments
        $info.UseShellExecute = $false
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.RedirectStandardInput = $true
        $info.CreateNoWindow = $true
        $process = [System.Diagnostics.Process]::Start($info)
        $result.started = $true
        $process.StandardInput.Close()
        $outTask = $process.StandardOutput.ReadToEndAsync()
        $errTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSec * 1000)) {
            $result.timedOut = $true
            try { $process.Kill() } catch { }
            return $result
        }
        $process.WaitForExit()
        $result.exitCode = [int]$process.ExitCode
        $result.stdout = [string]$outTask.Result
        [void]$errTask.Result
    }
    catch { $result.started = $result.started }
    finally { if ($null -ne $process) { $process.Dispose() } }
    return $result
}

function Get-HarnessCliExecutable {
    param([Parameter(Mandatory = $true)][string]$Name)

    $command = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $command) { return $null }
    return [string]$command.Source
}

# The first line of the nvidia-smi answer as an integer (MiB), else $null. A unit, N/A or
# an empty answer is $null.
function ConvertFrom-HarnessNvidiaSmiOutput {
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $first = ($Text -split "`r?`n")[0].Trim()
    if ($first -cnotmatch '\A[0-9]{1,9}\z') { return $null }
    return [int]$first
}

# Free VRAM in MiB, or $null: nvidia-smi must resolve with Get-Command and answer within 5 s.
function Get-HarnessVramFreeMiB {
    $exe = Get-HarnessCliExecutable -Name 'nvidia-smi'
    if ($null -eq $exe) { return $null }
    $run = Invoke-HarnessCliProcess -FilePath $exe -Arguments '--query-gpu=memory.free --format=csv,noheader,nounits' -TimeoutSec 5
    if (-not $run.started -or $run.timedOut -or $run.exitCode -ne 0) { return $null }
    return (ConvertFrom-HarnessNvidiaSmiOutput -Text $run.stdout)
}

# The lines of 'ollama ps' (read-only), or $null when the program is absent, fails or is slow.
function Get-HarnessOllamaPs {
    $exe = Get-HarnessCliExecutable -Name 'ollama'
    if ($null -eq $exe) { return $null }
    $run = Invoke-HarnessCliProcess -FilePath $exe -Arguments 'ps' -TimeoutSec 5
    if (-not $run.started -or $run.timedOut -or $run.exitCode -ne 0) { return $null }
    $lines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($line in ($run.stdout -split "`r?`n")) {
        $clean = Format-HarnessCliText -Text $line.TrimEnd()
        if ($clean.Trim().Length -gt 0) { $lines.Add($clean) }
    }
    return @($lines.ToArray())
}

# { commit, dirty } of the harness checkout, read-only; both $null without git or a repository.
function Get-HarnessCliGitState {
    param([Parameter(Mandatory = $true)][string]$Root)

    $state = [pscustomobject][ordered]@{ commit = $null; dirty = $null }
    $git = Get-HarnessCliExecutable -Name 'git'
    if ($null -eq $git) { return $state }
    $quoted = '"' + $Root + '"'
    $head = Invoke-HarnessCliProcess -FilePath $git -Arguments ("-C $quoted --no-optional-locks rev-parse HEAD") -TimeoutSec 10
    if (-not $head.started -or $head.timedOut -or $head.exitCode -ne 0) { return $state }
    $commit = $head.stdout.Trim()
    if ($commit -cnotmatch '\A[0-9a-f]{40,64}\z') { return $state }
    $state.commit = $commit
    $status = Invoke-HarnessCliProcess -FilePath $git -Arguments ("-C $quoted --no-optional-locks status --porcelain") -TimeoutSec 20
    if ($status.started -and -not $status.timedOut -and $status.exitCode -eq 0) { $state.dirty = ($status.stdout.Trim().Length -gt 0) }
    return $state
}

# ---------------------------------------------------------------------------
# Registry and agent files (read-only)
# ---------------------------------------------------------------------------

# The normalized registry of <root>\.ai\config.json. Throws "registry_invalid: <text>".
function Get-HarnessCliRegistry {
    param([Parameter(Mandatory = $true)][string]$HarnessRoot)

    $configPath = Join-Path (Join-Path $HarnessRoot '.ai') 'config.json'
    if (-not [System.IO.File]::Exists($configPath)) { throw 'registry_invalid: .ai\config.json does not exist.' }
    try { return (Get-HarnessRegistry -ConfigPath $configPath) }
    catch {
        $message = [string]$_.Exception.Message
        if ($message.StartsWith('registry_invalid:', [System.StringComparison]::Ordinal)) { throw $message }
        throw ('registry_invalid: ' + $message)
    }
}

# The text of a "registry_invalid: <text>" message without its token.
function Get-HarnessCliTokenText {
    param([string]$Message, [string]$Token)

    $prefix = $Token + ':'
    if ($Message.StartsWith($prefix, [System.StringComparison]::Ordinal)) { return $Message.Substring($prefix.Length).Trim() }
    return $Message
}

# Names of the files of <root>\.ai\agents\ (without .md), ordinal order.
function Get-HarnessCliAgentNames {
    param([Parameter(Mandatory = $true)][string]$HarnessRoot)

    $directory = Join-Path (Join-Path $HarnessRoot '.ai') 'agents'
    if (-not [System.IO.Directory]::Exists($directory)) { return @() }
    $names = New-Object 'System.Collections.Generic.List[string]'
    foreach ($file in [System.IO.Directory]::GetFiles($directory, '*.md')) {
        $names.Add([System.IO.Path]::GetFileNameWithoutExtension($file))
    }
    $array = $names.ToArray()
    [System.Array]::Sort($array, [System.StringComparer]::Ordinal)
    return @($array)
}

# ---------------------------------------------------------------------------
# Manifest of a run that has no stage to run (unsupported stages; B4 extends this)
# ---------------------------------------------------------------------------

# The skeleton of a manifest (FR-305) for a run of -Workflow. The caller fills status,
# exitCode, endedAtUtc, error, stages and the rest.
function New-HarnessCliManifest {
    param(
        [Parameter(Mandatory = $true)][string]$RunId,
        [Parameter(Mandatory = $true)][string]$Workflow,
        [Parameter(Mandatory = $true)][string]$HarnessRoot,
        [AllowNull()][string]$TargetPath = $null,
        [string[]]$Warnings = @()
    )

    $now = Get-HarnessUtcTimestamp
    $git = Get-HarnessCliGitState -Root $HarnessRoot
    $schemaVersion = $null
    $registrySha = $null
    $ollamaUrl = $null
    $configPath = Join-Path (Join-Path $HarnessRoot '.ai') 'config.json'
    if ([System.IO.File]::Exists($configPath)) {
        try { $registrySha = Get-HarnessFileSha256 -Path $configPath } catch { $registrySha = $null }
        try {
            $registry = Get-HarnessRegistry -ConfigPath $configPath
            $schemaVersion = [int]$registry.schemaVersion
            $ollamaUrl = [string]$registry.ollama.url
        }
        catch { $schemaVersion = $null; $ollamaUrl = $null }
    }
    $processStart = $null
    try {
        $self = [System.Diagnostics.Process]::GetCurrentProcess()
        $processStart = Get-HarnessUtcTimestamp -At $self.StartTime
        $self.Dispose()
    }
    catch { $processStart = $null }
    $artifactDirectory = $null
    if (-not [string]::IsNullOrEmpty($TargetPath)) { $artifactDirectory = Join-Path (Join-Path $TargetPath '.ai-harness') 'specs' }

    return [ordered]@{
        schemaVersion = 1
        runId         = $RunId
        workflow      = $Workflow
        status        = 'running'
        exitCode      = $null
        createdAtUtc  = $now
        startedAtUtc  = $now
        endedAtUtc    = $null
        warnings      = @($Warnings)
        error         = $null
        harness       = [ordered]@{ root = $HarnessRoot; gitCommit = $git.commit; gitDirty = $git.dirty; registrySchemaVersion = $schemaVersion; registrySha256 = $registrySha; ollamaUrl = $ollamaUrl }
        target        = [ordered]@{ root = $TargetPath; artifactDir = $artifactDirectory }
        process       = [ordered]@{ pid = [int]$PID; processStartUtc = $processStart; background = $false }
        request       = [ordered]@{ name = $null; mode = $null; maxRevisions = $null; taskSha256 = $null; taskFile = $null; include = @(); revision = $null; overrides = [ordered]@{ model = $null; profile = $null } }
        context       = $null
        stages        = @()
        artifacts     = @()
        verification  = @()
    }
}

# m-1 (final control): the skeleton of New-HarnessCliManifest without git, the registry or
# the process start time, for a run that failed with an internal error before its first
# manifest. It depends on nothing that could have caused that failure.
function New-HarnessCliFallbackManifest {
    param(
        [Parameter(Mandatory = $true)][string]$RunId,
        [Parameter(Mandatory = $true)][string]$Workflow,
        [Parameter(Mandatory = $true)][string]$HarnessRoot,
        [AllowNull()][string]$TargetPath = $null,
        [string[]]$Warnings = @()
    )

    $now = Get-HarnessUtcTimestamp
    $artifactDirectory = $null
    if (-not [string]::IsNullOrEmpty($TargetPath)) { $artifactDirectory = Join-Path (Join-Path $TargetPath '.ai-harness') 'specs' }
    return [ordered]@{
        schemaVersion = 1
        runId         = $RunId
        workflow      = $Workflow
        status        = 'running'
        exitCode      = $null
        createdAtUtc  = $now
        startedAtUtc  = $now
        endedAtUtc    = $null
        warnings      = @($Warnings)
        error         = $null
        harness       = [ordered]@{ root = $HarnessRoot; gitCommit = $null; gitDirty = $null; registrySchemaVersion = $null; registrySha256 = $null; ollamaUrl = $null }
        target        = [ordered]@{ root = $TargetPath; artifactDir = $artifactDirectory }
        process       = [ordered]@{ pid = [int]$PID; processStartUtc = $null; background = $false }
        request       = [ordered]@{ name = $null; mode = $null; maxRevisions = $null; taskSha256 = $null; taskFile = $null; include = @(); revision = $null; overrides = [ordered]@{ model = $null; profile = $null } }
        context       = $null
        stages        = @()
        artifacts     = @()
        verification  = @()
    }
}

# ---------------------------------------------------------------------------
# Specification names, family and overwrite policy (FR-319, D-305, D-307; B4)
# ---------------------------------------------------------------------------

# <target>\.ai-harness\specs: the only folder of a target the CLI writes artifacts to.
function Get-HarnessCliSpecDirectory {
    param([Parameter(Mandatory = $true)][string]$TargetPath)
    return (Join-Path (Join-Path $TargetPath '.ai-harness') 'specs')
}

# FR-319: <target>, <target>\.ai-harness and <target>\.ai-harness\specs must not be
# reparse points (and the two lower levels, when they exist, must be folders). Returns
# $null when they are safe, else the text of an invalid_arguments line. Missing levels are
# fine (they are created later); nothing is created here.
function Test-HarnessCliArtifactDirectory {
    param([Parameter(Mandatory = $true)][string]$TargetPath)

    $harnessDirectory = Join-Path $TargetPath '.ai-harness'
    $levels = @(
        @{ Path = $TargetPath; Label = '-TargetPath' },
        @{ Path = $harnessDirectory; Label = '<target>\.ai-harness' },
        @{ Path = (Join-Path $harnessDirectory 'specs'); Label = '<target>\.ai-harness\specs' }
    )
    foreach ($level in $levels) {
        $path = [string]$level.Path
        if ([System.IO.Directory]::Exists($path)) {
            if (Test-HarnessCliReparsePoint -Path $path) { return ($level.Label + ' is a reparse point (junction or symbolic link).') }
        }
        elseif ([System.IO.File]::Exists($path)) {
            return ($level.Label + ' is a file, not a folder.')
        }
        else { break }
    }
    return $null
}

# The family of a name (FR-319): <Name>.md, <Name>.review.md, <Name>.revised-vN.md and
# <Name>.revised-vN.review.md (N digits), compared exactly and case-insensitively.
# Returns the full paths of the family files that exist in -SpecDirectory, ordinal order.
function Get-HarnessCliSpecFamily {
    param([Parameter(Mandatory = $true)][string]$SpecDirectory, [Parameter(Mandatory = $true)][string]$Name)

    if (-not [System.IO.Directory]::Exists($SpecDirectory)) { return @() }
    $pattern = '\A' + [regex]::Escape($Name) + '(?:\.review|\.revised-v[0-9]+|\.revised-v[0-9]+\.review)?\.md\z'
    $options = [System.Text.RegularExpressions.RegexOptions]([System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)
    $found = New-Object 'System.Collections.Generic.List[string]'
    foreach ($file in [System.IO.Directory]::GetFiles($SpecDirectory)) {
        if ([regex]::IsMatch([System.IO.Path]::GetFileName($file), $pattern, $options)) { $found.Add($file) }
    }
    $array = $found.ToArray()
    [System.Array]::Sort($array, [System.StringComparer]::Ordinal)
    return @($array)
}

# -Overwrite (FR-319): moves each file to -Destination (runs\<id>\replaced\), copy then
# delete when the volumes differ. Returns { name, path, sha256 } per moved file (path is
# the new location). Throws on an I/O failure (the caller reports internal_error). m-5:
# -OnMoved (a script block) is called with each record as soon as its move is complete, so
# that a failure mid-way still lets the caller list the files that already moved.
function Move-HarnessCliSpecFamily {
    param([Parameter(Mandatory = $true)][string[]]$Files, [Parameter(Mandatory = $true)][string]$Destination, [AllowNull()][scriptblock]$OnMoved = $null)

    [void][System.IO.Directory]::CreateDirectory($Destination)
    $moved = New-Object 'System.Collections.Generic.List[object]'
    foreach ($file in $Files) {
        $leaf = [System.IO.Path]::GetFileName($file)
        $to = Join-Path $Destination $leaf
        $sameVolume = [string]::Equals([System.IO.Path]::GetPathRoot($file), [System.IO.Path]::GetPathRoot($to), [System.StringComparison]::OrdinalIgnoreCase)
        if ($sameVolume) { [System.IO.File]::Move($file, $to) }
        else {
            [System.IO.File]::Copy($file, $to, $false)
            [System.IO.File]::Delete($file)
        }
        $record = [pscustomobject][ordered]@{ name = $leaf; path = $to; sha256 = (Get-HarnessFileSha256 -Path $to) }
        $moved.Add($record)
        if ($null -ne $OnMoved) { & $OnMoved $record }
    }
    return @($moved.ToArray())
}

# ---------------------------------------------------------------------------
# Artifact lock and concurrent runs (FR-310, FR-311 d, RN-11, AC-316; B6)
#
#   specify, review and revise hold the mutex of the name family for the whole run (RN-11;
#   status and list never take it, scan and context write only under runs\<id>\). It is
#   taken without waiting right after the first manifest checkpoint, before any artifact
#   is looked at; held by another run or refused: exit 2 artifact_in_use, no artifact
#   touched. Released in the handler's finally; the OS releases it when the holder dies,
#   and an abandoned mutex counts as acquired. A mutex is recursive within a thread: one
#   run per process.
# ---------------------------------------------------------------------------

# Global\AiHarnessArtifact-<first 16 hex of SHA-256 of the lower-cased resolved target
# path, '|', the lower-cased name>. The target is resolved as the telemetry log directory
# is (Get-HarnessLongPath: absolute, 8.3 components expanded, no trailing separator), so
# a relative, an absolute, a trailing-backslash and a short-name spelling give one name.
function Get-HarnessArtifactMutexName {
    param([Parameter(Mandatory = $true)][string]$TargetPath, [Parameter(Mandatory = $true)][string]$Name)

    $key = (Get-HarnessLongPath -Path $TargetPath).ToLowerInvariant() + '|' + $Name.ToLowerInvariant()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($key)) }
    finally { $sha.Dispose() }
    $hex = [System.BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant()
    return ('Global\AiHarnessArtifact-' + $hex.Substring(0, 16))
}

# Takes the artifact mutex without waiting. Result { Mutex, Acquired, Name, Reason }:
# Acquired is true also for an abandoned mutex (its holder died); Reason is 'held' (another
# run has it) or 'refused' (the name cannot be opened) when it is not acquired.
function Enter-HarnessArtifactLock {
    param([Parameter(Mandatory = $true)][string]$TargetPath, [Parameter(Mandatory = $true)][string]$Name)

    $state = [pscustomobject]@{ Mutex = $null; Acquired = $false; Name = $null; Reason = $null }
    try {
        $state.Name = Get-HarnessArtifactMutexName -TargetPath $TargetPath -Name $Name
        $state.Mutex = New-Object System.Threading.Mutex -ArgumentList $false, $state.Name
    }
    catch {
        $state.Reason = 'refused'
        return $state
    }
    try { $state.Acquired = $state.Mutex.WaitOne(0) }
    catch [System.Threading.AbandonedMutexException] { $state.Acquired = $true }
    if (-not $state.Acquired) {
        $state.Reason = 'held'
        $state.Mutex.Dispose()
        $state.Mutex = $null
    }
    return $state
}

function Exit-HarnessArtifactLock {
    param($State)

    if ($null -ne $State -and $null -ne $State.Mutex) {
        try { if ($State.Acquired) { $State.Mutex.ReleaseMutex() } } catch { }
        $State.Mutex.Dispose()
        $State.Mutex = $null
        $State.Acquired = $false
    }
}

# The artifact_in_use message of a lock that was not acquired.
function Get-HarnessArtifactLockMessage {
    param([Parameter(Mandatory = $true)]$State, [Parameter(Mandatory = $true)][string]$Name)

    if (([string]$State.Reason) -ceq 'refused') {
        return ("The artifact lock of '" + $Name + "' cannot be opened (the Global\ mutex name is refused, for example one created by another account or an elevated process); nothing was touched.")
    }
    return ("Another run holds the specification family of '" + $Name + "' in this target; nothing was touched. Run it again when that run has ended.")
}

# FR-310: true when one of the 50 newest run folders (by creation time, the run itself
# excluded) holds a manifest recorded 'running' with the same harness.ollamaUrl whose
# process is alive (Get-HarnessRunStatus gives 'running'). The caller records the warning
# concurrent_run_detected; nothing is queued or refused. Never throws; an unreadable or
# missing manifest is ignored; no URL (no registry) checks nothing.
function Test-HarnessCliConcurrentRun {
    param([Parameter(Mandatory = $true)][string]$HarnessRoot, [Parameter(Mandatory = $true)][string]$RunId, [AllowNull()][string]$OllamaUrl)

    if ([string]::IsNullOrWhiteSpace($OllamaUrl)) { return $false }
    $own = $OllamaUrl.Trim().TrimEnd([char]'/')
    try {
        $runsDirectory = Join-Path $HarnessRoot 'runs'
        if (-not [System.IO.Directory]::Exists($runsDirectory)) { return $false }
        $folders = @((New-Object System.IO.DirectoryInfo($runsDirectory)).GetDirectories() |
                Where-Object { -not [string]::Equals($_.Name, $RunId, [System.StringComparison]::OrdinalIgnoreCase) } |
                Sort-Object -Property CreationTimeUtc -Descending |
                Select-Object -First 50)
        foreach ($folder in $folders) {
            $manifestPath = Join-Path $folder.FullName 'manifest.json'
            if (-not [System.IO.File]::Exists($manifestPath)) { continue }
            try {
                $manifest = ConvertFrom-Json -InputObject (Read-HarnessManifestText -Path $manifestPath -Retries 3) -ErrorAction Stop
                if (([string]$manifest.status) -cne 'running') { continue }
                $url = [string]$manifest.harness.ollamaUrl
                if (-not [string]::Equals($url.Trim().TrimEnd([char]'/'), $own, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                if ((Get-HarnessRunStatus -Manifest $manifest).status -ceq 'running') { return $true }
            }
            catch { continue }
        }
    }
    catch { return $false }
    return $false
}

# Adds concurrent_run_detected to the run warnings (before the first checkpoint).
function Add-HarnessCliConcurrentWarning {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$Manifest)

    if (Test-HarnessCliConcurrentRun -HarnessRoot $Run.Root -RunId $Run.RunId -OllamaUrl ([string]$Manifest.harness.ollamaUrl)) {
        if (@($Run.Warnings) -cnotcontains 'concurrent_run_detected') { $Run.Warnings = @(@($Run.Warnings) + 'concurrent_run_detected') }
        $Manifest.warnings = @($Run.Warnings)
    }
}

# ---------------------------------------------------------------------------
# Telemetry correlation (FR-307; B4). Reads with Read-HarnessModelTelemetry (A1): the
# telemetry mutex, FileShare.ReadWrite, IOException retried, a leading BOM dropped.
# ---------------------------------------------------------------------------

# FR-307: engine category -> FR-308 category.
$script:HarnessCliEngineCategoryMap = [ordered]@{
    'transport_unreachable'     = 'ollama_unreachable'
    'http_4xx'                  = 'http_error'
    'http_5xx'                  = 'http_error'
    'transport_reset'           = 'http_error'
    'transport_other'           = 'http_error'
    'empty_response'            = 'empty_output'
    'thinking_budget_exhausted' = 'empty_output'
    'format_invalid'            = 'invalid_output_format'
    'timeout'                   = 'timeout'
    'context_budget_exceeded'   = 'context_budget_exceeded'
    'model_not_installed'       = 'model_not_installed'
    'model_load_failed'         = 'model_load_failed'
    'auth_failed'               = 'auth_failed'
    'rate_limited'              = 'rate_limited'
    'provider_spend_limit'      = 'provider_spend_limit'
    'provider_refused'          = 'provider_refused'
    'provider_error'            = 'provider_error'
    'provider_unavailable'      = 'provider_unavailable'
    'credential_missing'        = 'credential_missing'
    'egress_not_allowed'        = 'egress_not_allowed'
    'spend_limit_exceeded'      = 'spend_limit_exceeded'
}

# The FR-308 category of an engine category, or $null for an empty or unknown one.
# Phase 7 (FR-719): -ProviderType other than ollama maps transport_unreachable to
# provider_unreachable; every row for type ollama (the default) is unchanged.
function ConvertTo-HarnessCliCategory {
    param([AllowNull()][string]$EngineCategory, [AllowNull()][string]$ProviderType = 'ollama')

    if ([string]::IsNullOrEmpty($EngineCategory)) { return $null }
    if ([string]::Equals($EngineCategory, 'transport_unreachable', [System.StringComparison]::Ordinal) -and
        -not [string]::IsNullOrEmpty($ProviderType) -and -not [string]::Equals($ProviderType, 'ollama', [System.StringComparison]::Ordinal)) {
        return 'provider_unreachable'
    }
    foreach ($key in $script:HarnessCliEngineCategoryMap.Keys) {
        if ([string]::Equals($key, $EngineCategory, [System.StringComparison]::Ordinal)) { return [string]$script:HarnessCliEngineCategoryMap[$key] }
    }
    return $null
}

# The error object of a stage or a run (FR-305): category, engineCategory, message, hint
# (the engine's fixed hint of engineCategory), retryable (true only for http_5xx and
# transport_reset), httpStatus.
function New-HarnessCliError {
    param(
        [Parameter(Mandatory = $true)][string]$Category,
        [AllowNull()][string]$Message,
        [AllowNull()][string]$EngineCategory = $null,
        $HttpStatus = $null,
        [AllowNull()][string]$Hint = $null
    )

    $engine = $null
    if ($null -ne (ConvertTo-HarnessCliCategory -EngineCategory $EngineCategory)) { $engine = [string]$EngineCategory }
    $hintText = $null
    if (-not [string]::IsNullOrEmpty($Hint)) { $hintText = [string]$Hint }
    elseif ($null -ne $engine) { $hintText = [string](Get-AgentErrorCategory -Category $engine).hint }
    $status = $null
    if ($null -ne $HttpStatus -and [string]$HttpStatus -cmatch '\A[0-9]{1,9}\z') { $status = [long]$HttpStatus }
    $text = Format-HarnessCliText -Text $Message -MaxLength 500
    if ($text.Length -eq 0) { $text = 'The stage failed.' }
    return [ordered]@{
        category       = $Category
        engineCategory = $engine
        message        = $text
        hint           = $hintText
        retryable      = ($engine -ceq 'http_5xx' -or $engine -ceq 'transport_reset')
        httpStatus     = $status
    }
}

# The byte length of logs\model-calls.jsonl (0 when absent): the offset noted at
# stage_begin. Result { Offset, LockTimedOut }; never throws.
function Get-HarnessCliTelemetryOffset {
    param([Parameter(Mandatory = $true)][string]$HarnessRoot)

    try {
        $read = Read-HarnessModelTelemetry -Root $HarnessRoot -LengthOnly
        return [pscustomobject]@{ Offset = [long]$read.Length; LockTimedOut = [bool]$read.LockTimedOut }
    }
    catch { return [pscustomobject]@{ Offset = 0L; LockTimedOut = $true } }
}

# A non-negative integer of a telemetry field, or $null (empty, missing, not a number).
function ConvertTo-HarnessCliTelemetryNumber {
    param([AllowNull()]$Value)

    if ($null -eq $Value) { return $null }
    $text = [string]$Value
    if ($text -cnotmatch '\A[0-9]{1,15}\z') { return $null }
    return [long]$text
}

function ConvertTo-HarnessCliTelemetryText {
    param([AllowNull()]$Value)

    if ($null -eq $Value) { return $null }
    $text = [string]$Value
    if ($text.Length -eq 0) { return $null }
    return $text
}

# The telemetry of one agent stage (FR-307): the parsable lines appended since -FromOffset
# whose run_id equals -RunId; the last one wins. Result { Fields, Count, Warnings[] }:
# Fields is $null without a record, else callId, engineAttempts, callDurationMs, warnings,
# resolution, budget, engineCategory, httpStatus, errorText. Warnings: telemetry_lock_timeout,
# telemetry_record_missing, telemetry_multiple_records. Never throws.
function Get-HarnessCliStageTelemetry {
    param(
        [Parameter(Mandatory = $true)][string]$HarnessRoot,
        [Parameter(Mandatory = $true)][string]$RunId,
        [long]$FromOffset = 0
    )

    $warnings = New-Object 'System.Collections.Generic.List[string]'
    $lines = @()
    try {
        $read = Read-HarnessModelTelemetry -Root $HarnessRoot -FromOffset $FromOffset
        if ($read.LockTimedOut) { $warnings.Add('telemetry_lock_timeout') }
        $lines = @($read.Lines)
    }
    catch { $warnings.Add('telemetry_lock_timeout') }

    $records = New-Object 'System.Collections.Generic.List[object]'
    foreach ($line in $lines) {
        $record = $null
        try { $record = ConvertFrom-Json -InputObject ([string]$line) -ErrorAction Stop } catch { $record = $null }
        if ($null -eq $record -or $null -eq $record.PSObject.Properties['run_id']) { continue }
        if ([string]::Equals([string]$record.run_id, $RunId, [System.StringComparison]::Ordinal)) { $records.Add($record) }
    }

    if ($records.Count -eq 0) {
        $warnings.Add('telemetry_record_missing')
        return [pscustomobject]@{ Fields = $null; Count = 0; Warnings = @($warnings.ToArray()) }
    }
    if ($records.Count -gt 1) { $warnings.Add('telemetry_multiple_records') }
    $last = $records[$records.Count - 1]
    $get = { param($name) if ($null -ne $last.PSObject.Properties[$name]) { return $last.$name } return $null }

    $recordWarnings = New-Object 'System.Collections.Generic.List[string]'
    $warningText = ConvertTo-HarnessCliTelemetryText -Value (& $get 'warnings')
    if ($null -ne $warningText) {
        foreach ($code in $warningText.Split([char]';')) {
            $clean = Format-HarnessCliText -Text $code.Trim()
            if ($clean.Length -gt 0 -and -not $recordWarnings.Contains($clean)) { $recordWarnings.Add($clean) }
        }
    }
    $engineCategory = ConvertTo-HarnessCliTelemetryText -Value (& $get 'error_category')
    if ($null -eq (ConvertTo-HarnessCliCategory -EngineCategory $engineCategory)) { $engineCategory = $null }
    $contextWindow = ConvertTo-HarnessCliTelemetryNumber -Value (& $get 'context_window')
    $fields = [pscustomobject][ordered]@{
        callId         = ConvertTo-HarnessCliTelemetryText -Value (& $get 'call_id')
        engineAttempts = ConvertTo-HarnessCliTelemetryNumber -Value (& $get 'attempts')
        callDurationMs = ConvertTo-HarnessCliTelemetryNumber -Value (& $get 'duration_ms')
        warnings       = @($recordWarnings.ToArray())
        resolution     = [ordered]@{
            profile     = ConvertTo-HarnessCliTelemetryText -Value (& $get 'profile')
            model       = ConvertTo-HarnessCliTelemetryText -Value (& $get 'model')
            modelSource = ConvertTo-HarnessCliTelemetryText -Value (& $get 'model_source')
            timeoutSec  = ConvertTo-HarnessCliTelemetryNumber -Value (& $get 'timeout_sec')
        }
        budget         = [ordered]@{
            contextWindow         = $contextWindow
            estimatedPromptTokens = ConvertTo-HarnessCliTelemetryNumber -Value (& $get 'est_prompt_tokens')
            withinBudget          = (-not $recordWarnings.Contains('budget_exceeded'))
        }
        engineCategory = $engineCategory
        httpStatus     = ConvertTo-HarnessCliTelemetryNumber -Value (& $get 'http_status')
        errorText      = ConvertTo-HarnessCliTelemetryText -Value (& $get 'error')
    }
    return [pscustomobject]@{ Fields = $fields; Count = $records.Count; Warnings = @($warnings.ToArray()) }
}

# ---------------------------------------------------------------------------
# Handlers: stages, config
# ---------------------------------------------------------------------------

function Invoke-HarnessCommandStages {
    param($Command, $Options, $Context)

    $entries = @($script:HarnessCliStageTable | ForEach-Object {
            [ordered]@{ name = $_.name; supported = $_.supported; agent = $_.agent; reason = $_.reason }
        })
    if ($Options.Contains('Json')) {
        # Phase 7 (FR-716): per agent stage, its chain (the profile names; one name without a
        # chain). A registry that does not load gives chain null; the exit code stays 0.
        $registry = $null
        try { $registry = Get-HarnessCliRegistry -HarnessRoot $Context.HarnessRoot } catch { $registry = $null }
        foreach ($entry in $entries) {
            if ($null -eq $entry.agent) { continue }
            $entry.chain = Get-HarnessCliAgentChain -Registry $registry -Agent ([string]$entry.agent)
        }
        Write-Output (ConvertTo-HarnessCliJson -Value ([ordered]@{ stages = $entries }))
    }
    else {
        foreach ($entry in $entries) {
            $agentText = '-'
            if ($null -ne $entry.agent) { $agentText = $entry.agent }
            if ($entry.supported) { Write-Output ('{0,-13} supported    agent: {1}' -f $entry.name, $agentText) }
            else { Write-Output ('{0,-13} unsupported  agent: {1}  reason: {2}' -f $entry.name, $agentText, $entry.reason) }
        }
    }
    $Context.ExitCode = 0
}

# Phase 7 (FR-716): the chain of an agent: its chain list, else the one resolved profile;
# $null when the registry did not load or the agent does not resolve.
function Get-HarnessCliAgentChain {
    param([AllowNull()]$Registry, [Parameter(Mandatory = $true)][string]$Agent)

    if ($null -eq $Registry) { return $null }
    $member = $null
    if ($null -ne $Registry.agents) { $member = $Registry.agents.PSObject.Properties[$Agent] }
    if ($null -ne $member -and $null -ne $member.Value -and $null -ne $member.Value.PSObject.Properties['chain'] -and $null -ne $member.Value.chain) {
        return @($member.Value.chain | ForEach-Object { [string]$_ })
    }
    try { $execution = Resolve-HarnessExecution -Agent $Agent -Registry $Registry }
    catch { return $null }
    if ([string]::IsNullOrEmpty([string]$execution.parametersFrom)) { return @() }
    return @([string]$execution.parametersFrom)
}

# Phase 7 (FR-701 item 6, FR-716): the providers of the registry for config and doctor:
# name, type, location, endpoint, the credential variable's name and whether it is set
# (never its value); for claude-cli the resolved command and whether it is a .exe (it is
# not started).
function Get-HarnessCliProviderList {
    param([Parameter(Mandatory = $true)]$Registry)

    $list = New-Object 'System.Collections.Generic.List[object]'
    if ($null -eq $Registry.PSObject.Properties['providers'] -or $null -eq $Registry.providers) { return @() }
    foreach ($property in $Registry.providers.PSObject.Properties) {
        $provider = $property.Value
        $credential = Get-ProviderCredential -Provider $provider
        $entry = [ordered]@{
            name               = [string]$provider.name
            type               = [string]$provider.type
            location           = [string]$provider.location
            endpoint           = $(if ($null -ne $provider.PSObject.Properties['endpoint']) { $provider.endpoint } else { $null })
            credentialVariable = $credential.variable
            credentialSet      = [bool]$credential.present
        }
        if ([string]$provider.type -ceq 'claude-cli') {
            $commandName = $null
            if ($null -ne $provider.PSObject.Properties['command']) { $commandName = [string]$provider.command }
            # Package D: the runner's own resolution (FR-705), so doctor shows the file a
            # call would start.
            $resolved = Resolve-ProviderCliCommand -Command $commandName
            $entry.command = $resolved.path
            $entry.isExe = [bool]$resolved.isExe
        }
        $list.Add($entry)
    }
    return @($list.ToArray())
}

# True when the registry names a provider besides the implicit ollama one, or an agent has
# a chain: config and doctor then show the Phase 7 parts (an Ollama-only config prints
# what it printed before, NFR-704).
function Test-HarnessCliPhase7Config {
    param([Parameter(Mandatory = $true)]$Registry)

    if ($null -ne $Registry.PSObject.Properties['providers'] -and $null -ne $Registry.providers) {
        if (@($Registry.providers.PSObject.Properties | Where-Object { $_.Name -cne 'ollama' }).Count -gt 0) { return $true }
    }
    if ($null -ne $Registry.agents) {
        foreach ($agent in $Registry.agents.PSObject.Properties) {
            if ($null -ne $agent.Value -and $null -ne $agent.Value.PSObject.Properties['chain'] -and $null -ne $agent.Value.chain) { return $true }
        }
    }
    return $false
}

# FR-711: the spend section of the registry with its defaults.
function Get-HarnessCliSpendLimits {
    param([Parameter(Mandatory = $true)]$Registry)

    $limits = [ordered]@{ perRunUsd = 2.00; perDayUsd = 10.00; perRunRemoteCalls = 10; perDayRemoteCalls = 40 }
    if ($null -ne $Registry.PSObject.Properties['spend'] -and $null -ne $Registry.spend) {
        foreach ($name in @('perRunUsd', 'perDayUsd', 'perRunRemoteCalls', 'perDayRemoteCalls')) {
            if ($null -ne $Registry.spend.PSObject.Properties[$name] -and $null -ne $Registry.spend.$name) { $limits[$name] = $Registry.spend.$name }
        }
    }
    return $limits
}

# Phase 8 FR-808: the effective context and proposal limits of a registry ($null, or a
# registry without the section: the defaults), as the manifest and config -Json show them.
function Get-HarnessCliEffectiveLimits {
    param([AllowNull()]$Registry)

    $limits = Get-HarnessDefaultLimits
    if ($null -ne $Registry -and $null -ne $Registry.PSObject.Properties['limits'] -and $null -ne $Registry.limits) { $limits = $Registry.limits }
    return [ordered]@{
        context  = [ordered]@{ maxTotalChars = [int]$limits.context.maxTotalChars; maxFileBytes = [int]$limits.context.maxFileBytes }
        proposal = [ordered]@{ maxFiles = [int]$limits.proposal.maxFiles; maxFileBytes = [int]$limits.proposal.maxFileBytes; maxTotalChars = [int]$limits.proposal.maxTotalChars }
    }
}

# The limits object of lib\proposal.ps1 for the effective proposal limits: maxRawChars
# (the raw answer guard of D-502) is not a registry key and keeps its default.
function Get-HarnessCliProposalLimits {
    param([Parameter(Mandatory = $true)]$Limits)

    $parseLimits = Get-HarnessProposalDefaultLimits
    $parseLimits.maxFiles = [int]$Limits.proposal.maxFiles
    $parseLimits.maxFileBytes = [int]$Limits.proposal.maxFileBytes
    $parseLimits.maxTotalChars = [int]$Limits.proposal.maxTotalChars
    return $parseLimits
}

# FR-711 item 5: today's counted remote spend from the ledger (the sum of the settles and
# of the reserves without a settle), read under the telemetry lock; $null when the ledger
# cannot be read. Nothing is written (no folder is created).
function Get-HarnessCliSpendToday {
    param([Parameter(Mandatory = $true)][string]$HarnessRoot)

    $counted = $null
    $lock = Enter-HarnessTelemetryLock -LogDir (Join-Path $HarnessRoot 'logs')
    try {
        if ($lock.Acquired) {
            $day = Read-ProviderSpendDay -Path (Get-ProviderSpendLedgerPath -HarnessRoot $HarnessRoot -NowUtc ([datetime]::UtcNow))
            if ($day.ok) { $counted = [double]$day.countedUsd }
        }
    }
    finally { Exit-HarnessTelemetryLock -State $lock }
    return $counted
}

function Invoke-HarnessCommandConfig {
    param($Command, $Options, $Context)

    $root = $Context.HarnessRoot
    $registry = $null
    try { $registry = Get-HarnessCliRegistry -HarnessRoot $root }
    catch { Write-HarnessCliError -Token 'registry_invalid' -Text (Get-HarnessCliTokenText -Message $_.Exception.Message -Token 'registry_invalid'); $Context.ExitCode = 2; return }

    $agentNames = @(Get-HarnessCliAgentNames -HarnessRoot $root)
    if ($Options.Contains('Agent')) {
        $wanted = [string]$Options['Agent']
        $match = @($agentNames | Where-Object { [string]::Equals($_, $wanted, [System.StringComparison]::OrdinalIgnoreCase) })
        if ($match.Count -eq 0) { Write-HarnessCliError -Token 'invalid_arguments' -Text ("-Agent '" + (Format-HarnessIdForMessage -Id $wanted) + "' is not a file of .ai\agents."); $Context.ExitCode = 2; return }
        $agentNames = @($match[0])
    }

    $records = New-Object 'System.Collections.Generic.List[object]'
    foreach ($agent in $agentNames) {
        $arguments = @{ Agent = $agent; Registry = $registry }
        if ($Options.Contains('Model')) { $arguments.Model = [string]$Options['Model'] }
        if ($Options.Contains('Profile')) { $arguments.Profile = [string]$Options['Profile'] }
        $execution = $null
        try { $execution = Resolve-HarnessExecution @arguments }
        catch { Write-HarnessCliError -Token 'registry_invalid' -Text (Get-HarnessCliTokenText -Message $_.Exception.Message -Token 'registry_invalid'); $Context.ExitCode = 2; return }
        $records.Add([ordered]@{
                agent                = $agent
                profile              = $execution.profile
                model                = $execution.model
                modelSource          = $execution.modelSource
                parametersFrom       = $execution.parametersFrom
                contextWindow        = $execution.contextWindow
                timeoutSec           = $execution.timeoutSec
                reservedOutputTokens = $execution.reservedOutputTokens
                think                = $execution.think
                warnings             = @($execution.warnings)
                chain                = (Get-HarnessCliAgentChain -Registry $registry -Agent $agent)
            })
    }

    # Phase 7 (FR-701 item 6, FR-716): the providers and the spend limits.
    $providerList = @(Get-HarnessCliProviderList -Registry $registry)
    $spendLimits = Get-HarnessCliSpendLimits -Registry $registry
    if ($Options.Contains('Json')) {
        # Phase 8 (FR-808 item 3): the effective context and proposal limits.
        Write-Output (ConvertTo-HarnessCliJson -Value ([ordered]@{ agents = @($records.ToArray()); warnings = @($registry.warnings); providers = $providerList; spend = $spendLimits; limits = (Get-HarnessCliEffectiveLimits -Registry $registry) }))
    }
    else {
        foreach ($record in $records) {
            $warningText = '-'
            if (@($record.warnings).Count -gt 0) { $warningText = (@($record.warnings) -join ',') }
            Write-Output ("agent: {0} | profile: {1} | model: {2} | modelSource: {3} | parametersFrom: {4} | contextWindow: {5} | timeoutSec: {6} | reservedOutputTokens: {7} | think: {8} | warnings: {9}" -f
                $record.agent, $record.profile, $record.model, $record.modelSource, $record.parametersFrom, $record.contextWindow, $record.timeoutSec, $record.reservedOutputTokens, $record.think, $warningText)
        }
        foreach ($warning in @($registry.warnings)) { Write-Output ('registry warning: ' + $warning) }
        if (Test-HarnessCliPhase7Config -Registry $registry) {
            foreach ($record in $records) {
                if ($null -ne $record.chain) { Write-Output ('chain: ' + $record.agent + ' | ' + (@($record.chain) -join ' -> ')) }
            }
            foreach ($provider in $providerList) { Write-Output (Format-HarnessCliProviderLine -Provider $provider) }
            Write-Output (Format-HarnessCliSpendLimitsLine -Limits $spendLimits)
        }
    }
    $Context.ExitCode = 0
}

# One text line per provider (config, doctor): never a credential value.
function Format-HarnessCliProviderLine {
    param([Parameter(Mandatory = $true)]$Provider)

    $credentialText = 'no credential variable'
    if (-not [string]::IsNullOrEmpty([string]$Provider.credentialVariable)) {
        $credentialText = 'credential ' + [string]$Provider.credentialVariable + ': ' + $(if ($Provider.credentialSet) { 'set' } else { 'not set' })
    }
    $line = 'provider: ' + [string]$Provider.name + ' | type: ' + [string]$Provider.type + ' | location: ' + [string]$Provider.location + ' | endpoint: ' + [string]$Provider.endpoint + ' | ' + $credentialText
    if ([string]$Provider.type -ceq 'claude-cli') {
        $commandText = 'not found'
        if ($null -ne $Provider.command) { $commandText = [string]$Provider.command + $(if ($Provider.isExe) { ' (.exe)' } else { ' (not a .exe)' }) }
        $line = $line + ' | command: ' + $commandText
    }
    return (Format-HarnessCliText -Text $line)
}

function Format-HarnessCliSpendLimitsLine {
    param([Parameter(Mandatory = $true)]$Limits)
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    return ('spend: perRunUsd ' + ([double]$Limits.perRunUsd).ToString('0.00####', $invariant) + ' | perDayUsd ' + ([double]$Limits.perDayUsd).ToString('0.00####', $invariant) +
        ' | perRunRemoteCalls ' + [string]$Limits.perRunRemoteCalls + ' | perDayRemoteCalls ' + [string]$Limits.perDayRemoteCalls)
}

# ---------------------------------------------------------------------------
# Handler: validate (exit code passed through: 0, 1, 3; a throw or another code is 2)
# ---------------------------------------------------------------------------

function Invoke-HarnessCommandValidate {
    param($Command, $Options, $Context)

    $validator = [string]$Context.StageScripts['validator']
    $global:LASTEXITCODE = $null
    try { & $validator -SpecFile ([string]$Options['SpecFile']) -Mode ([string]$Options['Mode']) }
    catch {
        Write-HarnessCliError -Token 'stage_failed' -Text 'validate-spec.ps1 ended with an error.'
        $Context.ExitCode = 2
        return
    }
    $code = $global:LASTEXITCODE
    if ($null -eq $code) { $code = 0 }
    if ($code -eq 0 -or $code -eq 1 -or $code -eq 3) { $Context.ExitCode = [int]$code; return }
    Write-HarnessCliError -Token 'stage_failed' -Text ("validate-spec.ps1 ended with exit code " + [string]$code + '.')
    $Context.ExitCode = 2
}

# ---------------------------------------------------------------------------
# Handler: doctor (FR-318). Read-only; the load check is the one exception to "never
# generates" and is off by default.
# ---------------------------------------------------------------------------

# Fixed wording for a failed load check (gate finding 13): the library result has no HTTP
# status and no server text, so the status is null and the message is derived from the
# category and the hint. Returns { category, message, hint, httpStatus }.
function Get-HarnessLoadCheckError {
    param([Parameter(Mandatory = $true)]$LoadResult)

    $category = [string]$LoadResult.category
    $hint = $null
    if ($null -ne $LoadResult.hint) { $hint = [string]$LoadResult.hint }
    $message = "The model load check failed with the category '" + $category + "'."
    if (-not [string]::IsNullOrEmpty($hint)) { $message = $message + ' ' + $hint }
    return [pscustomobject][ordered]@{ category = $category; message = $message; hint = $hint; httpStatus = $null }
}

function Invoke-HarnessCommandDoctor {
    param($Command, $Options, $Context)

    $root = $Context.HarnessRoot
    $asJson = $Options.Contains('Json')
    $loadCheck = $Options.Contains('LoadCheck')

    $registry = $null
    try { $registry = Get-HarnessCliRegistry -HarnessRoot $root }
    catch { Write-HarnessCliError -Token 'registry_invalid' -Text (Get-HarnessCliTokenText -Message $_.Exception.Message -Token 'registry_invalid'); $Context.ExitCode = 2; return }

    $url = ([string]$registry.ollama.url).TrimEnd('/')
    $findings = New-Object 'System.Collections.Generic.List[object]'

    # Version (informational when unavailable).
    $version = $null
    $versionReached = $false
    $versionRequest = @{ Url = "$url/api/version"; Method = 'Get'; Body = $null; TimeoutSec = [int]$registry.ollama.healthTimeoutSec; Purpose = 'version' }
    $versionRecord = $null
    try {
        $returned = @(Invoke-OllamaHttp -Request $versionRequest)
        if ($returned.Count -gt 0) { $versionRecord = $returned[$returned.Count - 1] }
    }
    catch { $versionRecord = $null }
    if ($null -ne $versionRecord -and $null -ne $versionRecord.PSObject.Properties['ok'] -and $versionRecord.ok -eq $true) {
        $versionReached = $true
        $answer = $versionRecord.response
        if ($null -ne $answer -and $null -ne $answer.PSObject.Properties['version'] -and -not [string]::IsNullOrWhiteSpace([string]$answer.version)) {
            $version = Format-HarnessCliText -Text ([string]$answer.version)
        }
    }
    if ($null -eq $version) {
        $findings.Add([ordered]@{ code = 'ollama_version_unavailable'; severity = 'info'; model = $null; message = 'The Ollama version could not be read from /api/version.'; hint = $null })
    }

    # Models: every model of the registry must be installed (one /api/tags request).
    $modelEntries = New-Object 'System.Collections.Generic.List[object]'
    $installedByModel = @{}
    $tagsReached = $false
    # Phase 7 (FR-716): only the models of profiles on the implicit ollama provider are
    # asked of this Ollama server; doctor never calls a remote model.
    $ollamaModels = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($profileEntry in $registry.profiles.PSObject.Properties) {
        $profileProvider = Get-HarnessProfileProvider -Registry $registry -Profile $profileEntry.Value
        if ($null -ne $profileProvider -and [string]$profileProvider.name -ceq 'ollama' -and -not [string]::IsNullOrWhiteSpace([string]$profileEntry.Value.model)) { [void]$ollamaModels.Add([string]$profileEntry.Value.model) }
    }
    foreach ($model in @(Get-HarnessRegistryModels -Registry $registry)) {
        if (-not $ollamaModels.Contains($model)) { continue }
        $execution = [pscustomobject]@{ agent = $null; profile = ''; model = $model; modelSource = 'registry'; timeoutSec = $registry.defaults.timeoutSec }
        $check = Test-OllamaModel -Execution $execution -Registry $registry
        if ($null -eq $check.category) { $tagsReached = $true; $installed = $true }
        elseif ($check.category -ceq 'model_not_installed') {
            $tagsReached = $true
            $installed = $false
            $findings.Add([ordered]@{ code = 'model_not_installed'; severity = 'error'; model = $model; message = "The model '$model' is not installed in Ollama."; hint = $check.hint })
        }
        else {
            Write-HarnessCliError -Token 'ollama_unreachable' -Text ("Ollama at $url did not answer /api/tags (" + $check.category + ').')
            $Context.ExitCode = 2
            return
        }
        $installedByModel[$model.ToLowerInvariant()] = $installed
        $modelEntries.Add([ordered]@{ model = $model; installed = $installed; loadChecks = @() })
    }
    $reachable = ($versionReached -or $tagsReached)

    # Load check: one request per distinct (model, effective options) of the three agents.
    if ($loadCheck) {
        $seen = @{}
        foreach ($agent in @('spec', 'spec-reviewer', 'spec-reviser')) {
            $execution = $null
            try { $execution = Resolve-HarnessExecution -Agent $agent -Registry $registry }
            catch { Write-HarnessCliError -Token 'registry_invalid' -Text (Get-HarnessCliTokenText -Message $_.Exception.Message -Token 'registry_invalid'); $Context.ExitCode = 2; return }
            # -LoadCheck stays ollama-only (FR-716).
            $loadProvider = Get-HarnessCliProfileProvider -Registry $registry -ProfileName ([string]$execution.parametersFrom)
            if ($null -ne $loadProvider -and [string]$loadProvider.name -cne 'ollama') { continue }
            $key = ([string]$execution.model).ToLowerInvariant() + '|' + (ConvertTo-Json -InputObject $execution.options -Compress -Depth 10)
            if ($seen.ContainsKey($key)) { $seen[$key].agents += $agent; continue }
            $seen[$key] = @{ execution = $execution; agents = @($agent); order = $seen.Count }
        }
        foreach ($item in @($seen.Values | Sort-Object { $_.order })) {
            $execution = $item.execution
            $modelKey = ([string]$execution.model).ToLowerInvariant()
            if ($installedByModel.ContainsKey($modelKey) -and -not $installedByModel[$modelKey]) { continue }
            $numCtx = $null
            if ($null -ne $execution.options -and $null -ne $execution.options.PSObject.Properties['num_ctx']) { $numCtx = $execution.options.num_ctx }
            $load = Test-OllamaModelLoad -Execution $execution -Registry $registry
            $entry = [ordered]@{ agents = @($item.agents); numCtx = $numCtx; loaded = [bool]$load.loaded; category = $load.category; hint = $load.hint; durationMs = $load.durationMs }
            foreach ($modelEntry in $modelEntries) {
                if ([string]::Equals([string]$modelEntry.model, [string]$execution.model, [System.StringComparison]::OrdinalIgnoreCase)) { $modelEntry.loadChecks = @($modelEntry.loadChecks) + @($entry) }
            }
            if (-not $load.loaded) {
                $loadError = Get-HarnessLoadCheckError -LoadResult $load
                $findings.Add([ordered]@{ code = $loadError.category; severity = 'error'; model = [string]$execution.model; message = $loadError.message; hint = $loadError.hint })
            }
        }
    }

    $vram = Get-HarnessVramFreeMiB
    $ps = Get-HarnessOllamaPs
    if ($null -ne $ps) { $ps = @($ps) }

    # Phase 7 (FR-716), only for a config with providers or chains: the providers, the
    # opt-in file (location, parses, entry count; no target named), today's counted remote
    # spend against perDayUsd, and price_table_stale.
    $phase7 = Test-HarnessCliPhase7Config -Registry $registry
    $providerList = @()
    $optInSummary = $null
    $spendToday = $null
    if ($phase7) {
        $providerList = @(Get-HarnessCliProviderList -Registry $registry)
        $optInSummary = Get-ProviderOptInSummary -ApplicationDataRoot $null
        $limits = Get-HarnessCliSpendLimits -Registry $registry
        $spendToday = [ordered]@{
            dateUtc    = [datetime]::UtcNow.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
            countedUsd = (Get-HarnessCliSpendToday -HarnessRoot $root)
            perDayUsd  = [double]$limits.perDayUsd
        }
        $priceTable = Read-ProviderPriceTable -HarnessRoot $root
        if (Test-ProviderPriceTableStale -Table $priceTable -NowUtc ([datetime]::UtcNow)) {
            $retrievedText = ([datetime]$priceTable.retrieved).ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
            $findings.Add([ordered]@{ code = 'price_table_stale'; severity = 'info'; model = $null; message = ('The price table .ai\usage-report.json was retrieved on ' + $retrievedText + ', more than 30 days ago.'); hint = 'Update prices.retrieved and the prices in .ai/usage-report.json.' })
        }
    }

    $exitCode = 0
    foreach ($finding in $findings) { if ($finding.severity -ceq 'error') { $exitCode = 1 } }

    if ($asJson) {
        $report = [ordered]@{
            registry     = [ordered]@{ path = (Join-Path (Join-Path $root '.ai') 'config.json'); schemaVersion = [int]$registry.schemaVersion; warnings = @($registry.warnings) }
            ollama       = [ordered]@{ url = $url; reachable = $reachable; version = $version; ps = $ps }
            models       = @($modelEntries.ToArray())
            vramFreeMiB  = $vram
            findings     = @($findings.ToArray())
            exitCode     = $exitCode
        }
        if ($phase7) {
            $report.providers = $providerList
            $report.optIn = $optInSummary
            $report.spendToday = $spendToday
        }
        Write-Output (ConvertTo-HarnessCliJson -Value $report)
    }
    else {
        Write-Output ('Registry: schemaVersion ' + [string]$registry.schemaVersion + ', ' + @($registry.warnings).Count + ' warning(s)')
        $versionText = 'version unavailable'
        if ($null -ne $version) { $versionText = 'version ' + $version }
        Write-Output ('Ollama: ' + $url + ', ' + $(if ($reachable) { 'reachable' } else { 'not reached' }) + ', ' + $versionText)
        foreach ($entry in $modelEntries) {
            Write-Output ('Model: ' + $entry.model + ' ' + $(if ($entry.installed) { 'installed' } else { 'MISSING' }))
            foreach ($check in @($entry.loadChecks)) {
                if ($check.loaded) { Write-Output ('  load check (' + (@($check.agents) -join ', ') + ', num_ctx ' + [string]$check.numCtx + '): loaded in ' + [string]$check.durationMs + ' ms') }
                else { Write-Output ('  load check (' + (@($check.agents) -join ', ') + ', num_ctx ' + [string]$check.numCtx + '): FAILED ' + [string]$check.category) }
            }
        }
        if ($null -eq $vram) { Write-Output 'VRAM free: unavailable' } else { Write-Output ('VRAM free: ' + [string]$vram + ' MiB') }
        if ($null -eq $ps) { Write-Output 'ollama ps: unavailable' }
        else {
            Write-Output 'ollama ps:'
            foreach ($line in $ps) { Write-Output ('  ' + $line) }
        }
        if ($phase7) {
            foreach ($provider in $providerList) { Write-Output (Format-HarnessCliProviderLine -Provider $provider) }
            $optInText = 'missing'
            if ($optInSummary.exists -and $optInSummary.parses) { $optInText = 'parses, ' + [string]$optInSummary.entries + ' entr' + $(if ([int]$optInSummary.entries -eq 1) { 'y' } else { 'ies' }) }
            elseif ($optInSummary.exists) { $optInText = 'does not parse' }
            Write-Output (Format-HarnessCliText -Text ('Opt-in file: ' + [string]$optInSummary.path + ': ' + $optInText))
            $invariant = [System.Globalization.CultureInfo]::InvariantCulture
            $countedText = 'unreadable'
            if ($null -ne $spendToday.countedUsd) { $countedText = ([double]$spendToday.countedUsd).ToString('0.00####', $invariant) + ' USD' }
            Write-Output ('Spend today (' + $spendToday.dateUtc + ' UTC): ' + $countedText + ' of perDayUsd ' + ([double]$spendToday.perDayUsd).ToString('0.00####', $invariant) + ' USD')
        }
        foreach ($finding in $findings) { Write-Output ('Finding (' + $finding.severity + '): ' + $finding.code + ': ' + (Format-HarnessCliText -Text $finding.message)) }
        Write-Output ('Result: ' + $(if ($exitCode -eq 0) { 'OK' } else { 'FAIL' }) + ' (exit ' + [string]$exitCode + ')')
    }
    $Context.ExitCode = $exitCode
}

# ---------------------------------------------------------------------------
# Handler: the five unsupported stages (FR-308: exit 4, a manifest, the protocol lines)
# ---------------------------------------------------------------------------

function Invoke-HarnessCommandUnsupported {
    param($Command, $Options, $Context)

    $root = $Context.HarnessRoot
    $runIdArgument = $null
    if ($Options.Contains('RunId')) { $runIdArgument = [string]$Options['RunId'] }
    $targetPath = $null
    if ($Options.Contains('TargetPath')) { $targetPath = [string]$Options['TargetPath'] }

    $claim = $null
    try { $claim = New-HarnessRunClaim -HarnessRoot $root -RunId $runIdArgument }
    catch {
        $message = [string]$_.Exception.Message
        if ($message.StartsWith('invalid_arguments:', [System.StringComparison]::Ordinal)) { Write-HarnessCliError -Token 'invalid_arguments' -Text (Get-HarnessCliTokenText -Message $message -Token 'invalid_arguments') }
        else { Write-HarnessCliError -Token 'internal_error' -Text (Get-HarnessCliTokenText -Message $message -Token 'internal_error') }
        $Context.ExitCode = 2
        return
    }

    Write-Output ('RUN_ID: ' + $claim.RunId)
    $message = "No local agent implements '" + $Command + "'; perform it in Claude Code or manually."

    # m-1 (final control): after RUN_ID every exit prints MANIFEST: last and leaves a valid
    # manifest (the same try shape as specify). Known limitation: when the fallback write
    # fails too, MANIFEST: still names the path, which then holds only the claim.
    $internalRun = @{
        Root         = $root
        RunId        = [string]$claim.RunId
        RunPath      = [string]$claim.RunPath
        ManifestPath = [string]$claim.ManifestPath
        TargetPath   = $targetPath
        Warnings     = @($claim.Warnings)
        Manifest     = $null
        Stages       = (New-Object 'System.Collections.Generic.List[object]')
        Replaced     = (New-Object 'System.Collections.Generic.List[object]')
        ExitCode     = 4
        Error        = $null
    }
    try {
        $manifest = New-HarnessCliManifest -RunId $claim.RunId -Workflow $Command -HarnessRoot $root -TargetPath $targetPath -Warnings @($claim.Warnings)
        $now = Get-HarnessUtcTimestamp
        $manifest.status = 'failed'
        $manifest.exitCode = 4
        $manifest.endedAtUtc = $now
        $manifest.error = [ordered]@{ category = 'unsupported_stage'; message = $message }
        $manifest.stages = @([ordered]@{
                id           = $Command
                kind         = 'unsupported'
                agent        = $null
                attempt      = 1
                status       = 'unsupported'
                reason       = $message
                startedAtUtc = $null
                durationMs   = $null
                exitCode     = $null
                warnings     = @()
                error        = [ordered]@{ category = 'unsupported_stage'; message = $message }
            })

        $check = Test-HarnessManifest -Manifest (ConvertTo-HarnessCliJson -Value $manifest)
        if (-not $check.valid) { throw ('internal_error: the manifest is not valid: ' + (@($check.errors) -join '; ')) }
        Write-HarnessManifest -Path $claim.ManifestPath -Manifest $manifest
    }
    catch {
        $internal = New-HarnessCliError -Category 'internal_error' -Message (Get-HarnessCliTokenText -Message ([string]$_.Exception.Message) -Token 'internal_error')
        $internalRun.ExitCode = 2
        $internalRun.Error = $internal
        try { Complete-HarnessCliInternalError -Run $internalRun -Workflow $Command -RunError $internal }
        catch { $internalRun.Error = New-HarnessCliError -Category 'internal_error' -Message (Get-HarnessCliTokenText -Message ([string]$_.Exception.Message) -Token 'internal_error') }
    }

    if ($internalRun.ExitCode -ne 4) {
        Write-HarnessCliError -Token ([string]$internalRun.Error.category) -Text ([string]$internalRun.Error.message)
    }
    else { Write-HarnessCliError -Token 'unsupported_stage' -Text $message }
    Write-Output ('MANIFEST: ' + $claim.ManifestPath)
    $Context.ExitCode = [int]$internalRun.ExitCode
}

# ---------------------------------------------------------------------------
# Handler: specify (B4; FR-304, FR-305, FR-307, FR-308, FR-319, NFR-305)
#
#   Before the claim (one ERROR line, exit 2, nothing written): -Include (B8), unsafe
#   artifact folders (FR-319), an unreadable or empty -TaskFile. Then the claim, the line
#   RUN_ID:, AI_HARNESS_RUN_ID set to the run id (restored in a finally, so telemetry
#   run_id equals the manifest runId), inputs\task.md, the manifest (running, stages
#   pending), the checks before the first stage (registry_invalid, agent_not_found,
#   artifact_exists or the -Overwrite move), the optional load-check stage, the B2
#   workflow with a hook that checkpoints the manifest at every stage event, the FR-308
#   outcome table, the final manifest, then ERROR: (nonzero exit) and MANIFEST: last.
# ---------------------------------------------------------------------------

$script:HarnessSpecifyAgents = @('spec', 'spec-reviewer', 'spec-reviser')
$script:HarnessSpecifyMaxRevisions = 3

# A planned stage of the manifest (FR-305): every stage key, status pending.
function New-HarnessCliStage {
    param([Parameter(Mandatory = $true)][string]$Id, [Parameter(Mandatory = $true)][string]$Kind, [AllowNull()][string]$Agent = $null, [int]$Attempt = 1)

    $agentValue = $null
    if (-not [string]::IsNullOrEmpty($Agent)) { $agentValue = $Agent }
    return [ordered]@{
        id             = $Id
        kind           = $Kind
        agent          = $agentValue
        attempt        = $Attempt
        status         = 'pending'
        reason         = $null
        startedAtUtc   = $null
        durationMs     = $null
        exitCode       = $null
        resolution     = $null
        budget         = $null
        callId         = $null
        engineAttempts = $null
        callDurationMs = $null
        warnings       = @()
        contextSha256  = $null
        verdict        = $null
        output         = $null
        error          = $null
    }
}

function Find-HarnessCliStage {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)][string]$Id, [int]$Attempt = 1)

    foreach ($stage in $Run.Stages) {
        if (([string]$stage.id) -ceq $Id -and [int]$stage.attempt -eq $Attempt) { return $stage }
    }
    return $null
}

# FR-313 (B7): the repository context of a run. Called after the artifact lock is held and
# before the workflow (B6 lock order), so a run refused with artifact_in_use touches
# nothing. $Context.ContextFile is the file to use: B7 takes it from -ContextFile of
# Invoke-HarnessCli (the seam for tests); B8 fills it (and $Context.ContextFiles, the
# per-file records of manifest.context.files) from the scan and context stages of
# -Include (Invoke-HarnessCliContextStage). The bytes are copied to runs\<id>\inputs\context.txt (the file the stages
# get), hashed there, and the run records $Run.ContextFile and $Run.ContextSha256: every
# agent stage that begins gets contextSha256 (Invoke-HarnessCliSpecifyEvent) and the
# workflow gets -ContextFile. Without a context file nothing is written or passed. A
# missing, unreadable or blank file is context_invalid before any model call; the other
# guards (extensions, sizes, sensitive names, scan membership) are those of
# build-context.ps1 in the context stage. Returns $false when the run was completed here.
function Initialize-HarnessCliRunContext {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$Context)

    $source = [string]$Context.ContextFile
    if ([string]::IsNullOrEmpty($source)) { return $true }

    $text = $null
    $problem = $null
    if (-not [System.IO.File]::Exists($source)) { $problem = 'The context file does not exist.' }
    else {
        try { $text = Read-HarnessTextFile -Path $source }
        catch { $problem = 'The context file cannot be read.' }
        if ($null -eq $problem -and [string]::IsNullOrWhiteSpace($text)) { $problem = 'The context file is empty.' }
    }
    if ($null -ne $problem) {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'context_invalid' -Message $problem
        return $false
    }

    $inputs = Join-Path $Run.RunPath 'inputs'
    [void][System.IO.Directory]::CreateDirectory($inputs)
    $destination = Join-Path $inputs 'context.txt'
    # B8: the context stage of -Include already wrote runs\<id>\inputs\context.txt.
    if (-not [string]::Equals([System.IO.Path]::GetFullPath($source), [System.IO.Path]::GetFullPath($destination), [System.StringComparison]::OrdinalIgnoreCase)) {
        [System.IO.File]::Copy($source, $destination, $true)
    }
    $sha = Get-HarnessFileSha256 -Path $destination
    $Run.ContextFile = $destination
    $Run.ContextSha256 = $sha
    $files = @()
    if ($null -ne $Context.ContextFiles) { $files = @($Context.ContextFiles) }
    $Run.Manifest.context = [ordered]@{ file = 'inputs\context.txt'; sha256 = $sha; chars = [int]$text.Length; files = $files }
    Save-HarnessCliRun -Run $Run
    return $true
}

# Appends codes to a stage's warnings (no duplicates, order kept).
function Add-HarnessCliStageWarning {
    param([Parameter(Mandatory = $true)]$Stage, [string[]]$Codes = @())

    $list = New-Object 'System.Collections.Generic.List[string]'
    foreach ($code in @($Stage.warnings)) { if (-not $list.Contains([string]$code)) { $list.Add([string]$code) } }
    foreach ($code in $Codes) { if (-not [string]::IsNullOrEmpty($code) -and -not $list.Contains($code)) { $list.Add($code) } }
    $Stage.warnings = @($list.ToArray())
}

# The path below -Root, or $null when -Path is not below it.
function Get-HarnessCliRelativePath {
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)][string]$Path)

    $prefix = $Root.TrimEnd([char]'\') + '\'
    if ($Path.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase) -and $Path.Length -gt $prefix.Length) { return $Path.Substring($prefix.Length) }
    return $null
}

# Writes the manifest of a specify run (atomic, FR-305): stages, the union of the run and
# stage warnings, and the artifacts (the replaced family, then each existing model output).
# ---------------------------------------------------------------------------
# Phase 7 package B: chains, the records of the step loop, producedBy and the egress
# record (FR-707 to FR-710, FR-714). A run whose agents all use the implicit ollama
# provider and no chain gets no plan: its stages run exactly as before (NFR-704); the
# manifest gains only escalation { enabled false, disabledBy no-chain } and egress [].
# ---------------------------------------------------------------------------

# The provider record of a profile name (the implicit ollama provider for a profile
# without one), or $null.
function Get-HarnessCliProfileProvider {
    param([Parameter(Mandatory = $true)]$Registry, [AllowNull()][string]$ProfileName)

    $profileRecord = $null
    if (-not [string]::IsNullOrEmpty($ProfileName) -and $null -ne $Registry.profiles) {
        $member = $Registry.profiles.PSObject.Properties[$ProfileName]
        if ($null -ne $member -and $member.Name -ceq $ProfileName) { $profileRecord = $member.Value }
    }
    return (Get-HarnessProfileProvider -Registry $Registry -Profile $profileRecord)
}

# FR-707: the plan of the run's agents. A chain of 2 or more profiles runs step by step
# unless -Profile, -Model, AI_HARNESS_MODEL (without -Profile) or -NoEscalation turned
# escalation off; an agent whose resolved provider is not the implicit ollama provider runs
# as one step (it needs the step context for its target and its egress record). -Model or
# AI_HARNESS_MODEL without -Profile on a provider whose type is not ollama is refused
# before any call (model_override_remote).
# Returns @{ ok; message; Escalation (for the workflows, or $null); Summary; Warn }.
function Get-HarnessCliEscalationPlan {
    param(
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)]$Registry,
        [Parameter(Mandatory = $true)][string[]]$Agents,
        [Parameter(Mandatory = $true)]$Options
    )

    $hasProfile = $Options.Contains('Profile')
    $modelOverride = $Options.Contains('Model') -or (-not $hasProfile -and -not [string]::IsNullOrWhiteSpace([string]$env:AI_HARNESS_MODEL))
    $switchOff = $Options.Contains('NoEscalation')
    $override = ($hasProfile -or $modelOverride)
    $plans = @{}
    $anyChain = $false
    $enabled = $false
    foreach ($agent in $Agents) {
        $resolveArguments = @{ Agent = $agent; Registry = $Registry }
        if ($Options.Contains('Model')) { $resolveArguments.Model = [string]$Options['Model'] }
        if ($hasProfile) { $resolveArguments.Profile = [string]$Options['Profile'] }
        $execution = Resolve-HarnessExecution @resolveArguments
        $resolvedProfile = [string]$execution.parametersFrom
        $provider = Get-HarnessCliProfileProvider -Registry $Registry -ProfileName $resolvedProfile
        if ($modelOverride -and -not $hasProfile -and $null -ne $provider -and [string]$provider.type -cne 'ollama') {
            return @{ ok = $false; message = ("model_override_remote: -Model or AI_HARNESS_MODEL without -Profile cannot replace the model of the agent '" + $agent + "', whose profile is on the provider '" + [string]$provider.name + "' of type '" + [string]$provider.type + "'; name the profile with -Profile.") }
        }
        $chain = @()
        $agentMember = $null
        if ($null -ne $Registry.agents) { $agentMember = $Registry.agents.PSObject.Properties[$agent] }
        if ($null -ne $agentMember -and $null -ne $agentMember.Value -and $null -ne $agentMember.Value.PSObject.Properties['chain'] -and $null -ne $agentMember.Value.chain) {
            $chain = @($agentMember.Value.chain | ForEach-Object { [string]$_ })
        }
        if ($chain.Count -ge 2) { $anyChain = $true }
        if ($chain.Count -ge 2 -and -not $override -and -not $switchOff) {
            $plans[$agent] = @{ Profiles = $chain; Chain = $true; Check = $null }
            $enabled = $true
        }
        elseif ($null -eq $provider -or [string]$provider.name -cne 'ollama') {
            $plans[$agent] = @{ Profiles = @($resolvedProfile); Chain = $false; Check = $null }
        }
    }
    $disabledBy = $null
    if (-not $enabled) {
        if ($switchOff) { $disabledBy = 'switch' }
        elseif ($override) { $disabledBy = 'override' }
        else { $disabledBy = 'no-chain' }
    }
    $escalation = $null
    if ($plans.Count -gt 0) { $escalation = @{ ResultDirectory = (Join-Path $Run.RunPath 'results'); Agents = $plans } }
    return @{
        ok         = $true
        message    = $null
        Escalation = $escalation
        Summary    = [ordered]@{ enabled = $enabled; disabledBy = $disabledBy; steps = 0; remoteSteps = 0 }
        Warn       = ($anyChain -and ($override -or $switchOff))
    }
}

# Sets the plan on the run (after the registry was resolved, before the first stage) and
# the run keys escalation and egress. Returns $false when the run was stopped.
function Initialize-HarnessCliEscalation {
    param(
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)]$Registry,
        [Parameter(Mandatory = $true)][string[]]$Agents,
        [Parameter(Mandatory = $true)]$Options
    )

    $plan = $null
    try { $plan = Get-HarnessCliEscalationPlan -Run $Run -Registry $Registry -Agents $Agents -Options $Options }
    catch {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'registry_invalid' -Message (Get-HarnessCliTokenText -Message ([string]$_.Exception.Message) -Token 'registry_invalid')
        return $false
    }
    if (-not $plan.ok) {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'invalid_arguments' -Message ([string]$plan.message)
        return $false
    }
    $Run.Registry = $Registry
    $Run.Escalation = $plan.Escalation
    $Run.StepTelemetry = $null
    $Run.StepResult = $null
    $Run.StepDocuments = @{}
    $Run.Manifest.escalation = $plan.Summary
    $Run.Manifest.egress = @()
    # Package C (FR-709, FR-711): the run's spend summary; the children read countedUsd and
    # remoteSteps before each step.
    $limits = Get-HarnessCliSpendLimits -Registry $Registry
    $Run.Manifest.spend = [ordered]@{
        countedUsd           = 0
        reportedUsd          = $null
        remoteSteps          = 0
        perRunUsd            = [double]$limits.perRunUsd
        perDayUsd            = [double]$limits.perDayUsd
        dayCountedUsdAtStart = (Get-HarnessCliSpendToday -HarnessRoot $Run.Root)
    }
    if ($plan.Warn) {
        $Run.Warnings = @(@($Run.Warnings) + 'escalation_disabled_by_override')
        Write-Host 'WARNING: escalation_disabled_by_override'
    }
    if ($null -ne $Run.Escalation) { [void][System.IO.Directory]::CreateDirectory([string]$Run.Escalation.ResultDirectory) }
    Save-HarnessCliRun -Run $Run
    return $true
}

# FR-710: what produced a stage's output: the kept step of a chain stage, else the
# implicit ollama provider and the resolved model. Never used to decide trust.
function Get-HarnessCliProducedBy {
    param([AllowNull()]$Stage)

    if ($null -ne $Stage -and $null -ne $Stage.escalation -and @($Stage.escalation.steps).Count -gt 0) {
        $kept = @($Stage.escalation.steps)[-1]
        return [ordered]@{ provider = $kept.provider; providerType = $kept.providerType; location = $kept.location; model = $kept.model; step = [int]$kept.step }
    }
    $model = $null
    if ($null -ne $Stage -and $null -ne $Stage.resolution) { $model = $Stage.resolution.model }
    return [ordered]@{ provider = 'ollama'; providerType = 'ollama'; location = 'local'; model = $model; step = 1 }
}

# A parsed JSON object as an ordered dictionary (one level), for the manifest.
function ConvertTo-HarnessCliOrdered {
    param([AllowNull()]$Value)

    if ($null -eq $Value) { return $null }
    $ordered = [ordered]@{}
    foreach ($property in $Value.PSObject.Properties) { $ordered[$property.Name] = $property.Value }
    return $ordered
}

# FR-709, FR-714: the records of one step (step_begin, step_end of the step loop).
function Invoke-HarnessCliStepEvent {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)][string]$EventName, [Parameter(Mandatory = $true)]$Data)

    $stage = $Run.Current
    if ($null -eq $stage -or ([string]$stage.id) -cne [string]$Data.id) { throw ("internal_error: " + $EventName + " of '" + [string]$Data.id + "' outside its stage.") }
    if ($EventName -ceq 'step_begin') {
        if ($null -eq $stage.escalation) {
            $plan = $Run.Escalation.Agents[[string]$stage.agent]
            $stage.escalation = [ordered]@{ chain = @($plan.Profiles | ForEach-Object { [string]$_ }); steps = @() }
        }
        $offset = Get-HarnessCliTelemetryOffset -HarnessRoot $Run.Root
        if ($offset.LockTimedOut) { Add-HarnessCliStageWarning -Stage $stage -Codes @('telemetry_lock_timeout') }
        $Run.StepClock = @{ Watch = [System.Diagnostics.Stopwatch]::StartNew(); Offset = [long]$offset.Offset; StartedAtUtc = (Get-HarnessUtcTimestamp) }
        return
    }

    $number = [int]$Data.step
    $result = $Data.result
    $telemetry = Get-HarnessCliStageTelemetry -HarnessRoot $Run.Root -RunId $Run.RunId -FromOffset ([long]$Run.StepClock.Offset)
    Add-HarnessCliStageWarning -Stage $stage -Codes @($telemetry.Warnings)
    $fields = $telemetry.Fields
    $Run.StepTelemetry = $fields
    $Run.StepResult = $result
    $read = {
        param([string]$Name)
        if ($null -ne $result -and $null -ne $result.PSObject.Properties[$Name]) { return $result.$Name }
        return $null
    }

    $profileName = [string]$Data.profile
    if ([string]::IsNullOrEmpty($profileName)) { $profileName = [string](& $read 'profile') }
    $provider = Get-HarnessCliProfileProvider -Registry $Run.Registry -ProfileName $profileName
    $providerName = [string](& $read 'provider')
    $providerType = [string](& $read 'providerType')
    $location = [string](& $read 'location')
    if ([string]::IsNullOrEmpty($providerName) -and $null -ne $provider) { $providerName = [string]$provider.name }
    if ([string]::IsNullOrEmpty($providerType) -and $null -ne $provider) { $providerType = [string]$provider.type }
    if ([string]::IsNullOrEmpty($location) -and $null -ne $provider) { $location = [string]$provider.location }
    $model = & $read 'model'
    if ($null -eq $model -and -not [string]::IsNullOrEmpty($profileName)) {
        $profileMember = $Run.Registry.profiles.PSObject.Properties[$profileName]
        if ($null -ne $profileMember) { $model = [string]$profileMember.Value.model }
    }

    $output = $null
    $outputPath = [string]$Data.outputPath
    if (-not [string]::IsNullOrEmpty($outputPath) -and [System.IO.File]::Exists($outputPath)) {
        $outputs = Join-Path $Run.RunPath 'outputs'
        [void][System.IO.Directory]::CreateDirectory($outputs)
        $leaf = [string]$stage.id + '-' + [string]$stage.attempt + '.step' + $number + '.raw.md'
        $copy = Join-Path $outputs $leaf
        [System.IO.File]::Copy($outputPath, $copy, $true)
        $output = [ordered]@{ path = ('outputs\' + $leaf); sha256 = (Get-HarnessFileSha256 -Path $copy) }
    }
    $check = $null
    if ($null -ne $Data.check) {
        $checkExit = $null
        if ($null -ne $Data.check.exitCode) { $checkExit = [int]$Data.check.exitCode }
        $check = [ordered]@{ kind = [string]$Data.check.kind; exitCode = $checkExit; outcome = [string]$Data.check.outcome }
    }

    $egressMade = $false
    $egressEntry = & $read 'egress'
    if ($null -ne $egressEntry) {
        $entry = ConvertTo-HarnessCliOrdered -Value $egressEntry
        $entry.parts = @(@($egressEntry.parts) | Where-Object { $null -ne $_ } | ForEach-Object { ConvertTo-HarnessCliOrdered -Value $_ })
        $entry.notCovered = @(@($egressEntry.notCovered) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
        # Package D (FR-714): the claude-cli isolation, with envSet kept as a list.
        if ($null -ne $egressEntry.PSObject.Properties['isolation'] -and $null -ne $egressEntry.isolation) {
            $isolation = $egressEntry.isolation
            $entry.isolation = [ordered]@{ settingsSha256 = [string]$isolation.settingsSha256; envSet = @(@($isolation.envSet) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ }); callFolder = $(if ($null -ne $isolation.callFolder) { [string]$isolation.callFolder } else { $null }) }
        }
        $contextFiles = @()
        if (@($entry.parts | Where-Object { [string]$_.name -ceq 'repository-context' }).Count -gt 0 -and $null -ne $Run.Manifest.context) {
            $contextFiles = @(@($Run.Manifest.context.files) | Where-Object { $null -ne $_ } | ForEach-Object { [ordered]@{ path = [string]$_.path; sha256 = [string]$_.sha256 } })
        }
        $entry.contextFiles = $contextFiles
        $Run.Manifest.egress = @(@($Run.Manifest.egress) + $entry)
        $egressMade = $true
    }

    $startedAtUtc = & $read 'startedAtUtc'
    if ($null -eq $startedAtUtc) { $startedAtUtc = $Run.StepClock.StartedAtUtc }
    $durationMs = & $read 'durationMs'
    if ($null -eq $durationMs) { $durationMs = [long]$Run.StepClock.Watch.ElapsedMilliseconds }
    $callId = & $read 'callId'
    if ($null -eq $callId -and $null -ne $fields) { $callId = $fields.callId }
    $httpAttempts = & $read 'httpAttempts'
    if ($null -eq $httpAttempts) { $httpAttempts = 0; if ($null -ne $fields -and $null -ne $fields.engineAttempts) { $httpAttempts = $fields.engineAttempts } }
    $remote = ($location -cne 'local')
    # Package C (FR-709, FR-711): the cost fields come from the step result's spend.
    $spendResult = & $read 'spend'
    $costUsd = $null
    $costSource = 'none'
    $countedUsd = 0
    if ($remote) { $countedUsd = $null } else { $costUsd = 0 }
    if ($null -ne $spendResult) {
        if ($null -ne $spendResult.PSObject.Properties['costUsd']) { $costUsd = $spendResult.costUsd }
        if ($null -ne $spendResult.PSObject.Properties['costSource'] -and -not [string]::IsNullOrEmpty([string]$spendResult.costSource)) { $costSource = [string]$spendResult.costSource }
        if ($null -ne $spendResult.PSObject.Properties['countedUsd'] -and $null -ne $spendResult.countedUsd) { $countedUsd = [double]$spendResult.countedUsd }
    }
    $resultWarnings = & $read 'warnings'
    $spendCodes = @(@($resultWarnings) | Where-Object { @('price_table_stale', 'price_tier_not_modeled', 'spend_overrun') -ccontains [string]$_ } | ForEach-Object { [string]$_ })
    if ($spendCodes.Count -gt 0) { Add-HarnessCliStageWarning -Stage $stage -Codes $spendCodes }
    $step = [ordered]@{
        step           = $number
        profile        = $profileName
        provider       = $providerName
        providerType   = $providerType
        location       = $location
        model          = $model
        startedAtUtc   = [string]$startedAtUtc
        durationMs     = [long]$durationMs
        callId         = $callId
        outcome        = [string]$Data.outcome
        trigger        = $Data.trigger
        engineCategory = $Data.engineCategory
        check          = $check
        httpAttempts   = [int]$httpAttempts
        tokensIn       = (& $read 'tokensIn')
        tokensOut      = (& $read 'tokensOut')
        costUsd        = $costUsd
        costSource     = $costSource
        countedUsd     = $countedUsd
        egress         = $egressMade
        output         = $output
    }
    $stage.escalation.steps = @(@($stage.escalation.steps) + $step)
    $Run.Manifest.escalation.steps = [int]$Run.Manifest.escalation.steps + 1
    if ($remote -and ([string]$Data.outcome) -cne 'skipped') { $Run.Manifest.escalation.remoteSteps = [int]$Run.Manifest.escalation.remoteSteps + 1 }
    if ($null -ne $Run.Manifest.spend) {
        $spendSummary = $Run.Manifest.spend
        if ($null -ne $countedUsd) { $spendSummary.countedUsd = [double]([decimal]$spendSummary.countedUsd + [decimal]$countedUsd) }
        if ($null -ne $spendResult -and $null -ne $spendResult.PSObject.Properties['reportedUsd'] -and $null -ne $spendResult.reportedUsd) {
            $before = [decimal]0
            if ($null -ne $spendSummary.reportedUsd) { $before = [decimal]$spendSummary.reportedUsd }
            $spendSummary.reportedUsd = [double]($before + [decimal]$spendResult.reportedUsd)
        }
        # The call limits count steps (D-714): a remote step whose first attempt was made.
        if ($remote -and $null -ne $spendResult -and $null -ne $spendResult.PSObject.Properties['attempts'] -and [int]$spendResult.attempts -gt 0) { $spendSummary.remoteSteps = [int]$spendSummary.remoteSteps + 1 }
    }
    Save-HarnessCliRun -Run $Run
}

# FR-708: the error of a failed chain stage comes from the last step's result only.
# Returns @{ engine; http; category } (category $null when the result has none).
function Get-HarnessCliStepFailure {
    param([Parameter(Mandatory = $true)]$Run)

    $last = $Run.StepResult
    if ($null -eq $last -or $null -eq $last.PSObject.Properties['engineCategory'] -or $null -eq $last.engineCategory) { return @{ engine = $null; http = $null; category = $null } }
    $http = $null
    if ($null -ne $last.PSObject.Properties['httpStatus'] -and $null -ne $last.httpStatus) { $http = [int]$last.httpStatus }
    $type = 'ollama'
    if ($null -ne $last.PSObject.Properties['providerType'] -and -not [string]::IsNullOrEmpty([string]$last.providerType)) { $type = [string]$last.providerType }
    # Phase 8 F2 (F-3): the hint of a provider step names the provider and the name of its key
    # variable, as the console does (the variable's value is never read). Ollama keeps its hint.
    $hint = $null
    if ($type -cne 'ollama' -and $null -ne (ConvertTo-HarnessCliCategory -EngineCategory ([string]$last.engineCategory))) {
        try {
            $providerName = $null
            if ($null -ne $last.PSObject.Properties['provider']) { $providerName = [string]$last.provider }
            $variable = $null
            if ($null -ne $Run.Registry -and $null -ne $last.PSObject.Properties['profile']) {
                $provider = Get-HarnessCliProfileProvider -Registry $Run.Registry -ProfileName ([string]$last.profile)
                if ($null -ne $provider -and $null -ne $provider.PSObject.Properties['apiKeyEnv']) { $variable = [string]$provider.apiKeyEnv }
            }
            $hint = [string](Get-AgentErrorCategory -Category ([string]$last.engineCategory) -ProviderType $type -ProviderName $providerName -CredentialVariable $variable).hint
        }
        catch { $hint = $null }
    }
    return @{ engine = [string]$last.engineCategory; http = $http; category = (ConvertTo-HarnessCliCategory -EngineCategory ([string]$last.engineCategory) -ProviderType $type); hint = $hint }
}

# FR-708: " (n steps tried)" for a run whose last chain stage did not keep a succeeded step.
function Get-HarnessCliStepsTriedText {
    param([Parameter(Mandatory = $true)]$Run)

    $chained = $null
    foreach ($stage in $Run.Stages) {
        if ($null -ne $stage.escalation -and @($stage.escalation.chain).Count -gt 1 -and @($stage.escalation.steps).Count -gt 0) { $chained = $stage }
    }
    if ($null -eq $chained) { return '' }
    $count = @($chained.escalation.steps).Count
    $noun = 'steps'
    if ($count -eq 1) { $noun = 'step' }
    return (' (' + $count + ' ' + $noun + ' tried)')
}

# FR-708 (F-04): the check of one develop step: the parse into runs\<id>\proposal\step<k>\
# (raw.md, proposal.json, files\NN.txt). Returns the check of the step loop.
function Invoke-HarnessCliProposalStepCheck {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)][int]$Step, [Parameter(Mandatory = $true)][string]$OutputPath)

    $stepDirectory = Join-Path (Join-Path $Run.RunPath 'proposal') ('step' + $Step)
    [void][System.IO.Directory]::CreateDirectory($stepDirectory)
    [System.IO.File]::Copy($OutputPath, (Join-Path $stepDirectory 'raw.md'), $true)
    $resultPath = Join-Path (Join-Path $Run.RunPath 'results') ('develop-generate-1.step' + $Step + '.json')
    $stepResult = $null
    try { $stepResult = [System.IO.File]::ReadAllText($resultPath, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json } catch { $stepResult = $null }
    $truncated = ($null -ne $stepResult -and @($stepResult.warnings) -ccontains 'output_truncated')
    $rawText = [System.IO.File]::ReadAllText($OutputPath, (New-Object System.Text.UTF8Encoding($false)))
    # Phase 8 FR-808 item 3: the effective proposal limits of the run's registry.
    $parseLimits = Get-HarnessCliProposalLimits -Limits (Get-HarnessCliEffectiveLimits -Registry $Run.Registry)
    $proposal = ConvertFrom-HarnessProposalText -Text $rawText -OutputTruncated:$truncated -Limits $parseLimits
    $contextFiles = @()
    if ($null -ne $Run.Manifest.context) { $contextFiles = @($Run.Manifest.context.files) }
    [void](Test-HarnessProposal -Proposal $proposal -TargetRoot $Run.TargetPath -ContextFiles $contextFiles)
    $info = $Run.ProposalInfo
    $profileName = $null
    $model = $null
    if ($null -ne $stepResult) { $profileName = [string]$stepResult.profile; $model = [string]$stepResult.model }
    $modelInfo = [pscustomobject]@{ agent = 'developer'; profile = $profileName; model = $model }
    $document = New-HarnessProposalDocument -Proposal $proposal -RunId $Run.RunId -Spec $info.Spec -ContextSha256 $info.ContextSha256 -Model $modelInfo
    $providerName = 'ollama'; $providerType = 'ollama'; $location = 'local'
    if ($null -ne $stepResult) { $providerName = [string]$stepResult.provider; $providerType = [string]$stepResult.providerType; $location = [string]$stepResult.location }
    $document.producedBy = [ordered]@{ provider = $providerName; providerType = $providerType; location = $location; model = $model; step = $Step }
    $written = Write-HarnessProposalArtifacts -Document $document -OutputDirectory $stepDirectory
    $Run.StepDocuments[$Step] = @{ Document = $document; Directory = $stepDirectory; Sha256 = [string]$written.sha256 }
    $targetState = (@(@($document.validationErrors) | Where-Object { @('stale_context', 'replace_without_full_context') -ccontains [string]$_.code }).Count -gt 0)
    return @{
        kind             = 'proposal-parse'
        exitCode         = $null
        outcome          = [string]$document.status
        status           = [string]$document.status
        parseErrors      = @($document.parseErrors).Count
        validationErrors = @($document.validationErrors).Count
        targetState      = $targetState
    }
}

function Save-HarnessCliRun {
    param([Parameter(Mandatory = $true)]$Run)

    $manifest = $Run.Manifest
    $manifest.stages = @($Run.Stages.ToArray())

    $warnings = New-Object 'System.Collections.Generic.List[string]'
    foreach ($code in $Run.Warnings) { if (-not $warnings.Contains($code)) { $warnings.Add($code) } }
    foreach ($stage in $Run.Stages) {
        foreach ($code in @($stage.warnings)) { if (-not $warnings.Contains([string]$code)) { $warnings.Add([string]$code) } }
    }
    $manifest.warnings = @($warnings.ToArray())

    $artifacts = New-Object 'System.Collections.Generic.List[object]'
    foreach ($artifact in $Run.Replaced) { $artifacts.Add($artifact) }
    $roles = @{ 'spec-generate' = 'spec'; 'spec-review' = 'review'; 'spec-revise' = 'revised-spec' }
    $listed = New-Object 'System.Collections.Generic.List[string]'
    foreach ($stage in $Run.Stages) {
        if (([string]$stage.kind) -cne 'agent' -or $null -eq $stage.output -or $null -eq $stage.output.sha256) { continue }
        $relative = Get-HarnessCliRelativePath -Root $Run.TargetPath -Path ([string]$stage.output.path)
        if ($null -eq $relative -or $listed.Contains($relative.ToLowerInvariant())) { continue }
        $listed.Add($relative.ToLowerInvariant())
        $artifacts.Add([ordered]@{ role = [string]$roles[[string]$stage.id]; root = 'target'; path = $relative; sha256 = [string]$stage.output.sha256; trust = 'untrusted-draft'; producedBy = (Get-HarnessCliProducedBy -Stage $stage) })
    }
    # Phase 5 (approve, develop): the artifacts the run lists itself (approval record,
    # proposal-raw, proposal).
    if ($null -ne $Run.Extra) { foreach ($artifact in $Run.Extra) { $artifacts.Add($artifact) } }
    $manifest.artifacts = @($artifacts.ToArray())

    Write-HarnessManifest -Path $Run.ManifestPath -Manifest $manifest
}

# One stage event (the hook of the workflow, and the load-check stage): checkpoints the
# manifest. stage_begin: status running, start time, the telemetry offset of an agent
# stage. stage_end: status, exit code, duration, reason, verdict, output hash, the
# telemetry record (FR-307), a provisional error, the next round after a FAIL review.
# Then the hook of Invoke-HarnessCli (tests), if any. A throw here is internal_error.
function Invoke-HarnessCliSpecifyEvent {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)][string]$EventName, [Parameter(Mandatory = $true)]$Data)

    $id = [string]$Data.id
    # Phase 7 package B (FR-709): the step events of a chain stage.
    if ($EventName -ceq 'step_begin' -or $EventName -ceq 'step_end') {
        Invoke-HarnessCliStepEvent -Run $Run -EventName $EventName -Data $Data
        if ($null -ne $Run.ExternalHook) { $null = & $Run.ExternalHook -EventName $EventName -Data $Data }
        return
    }
    if ($EventName -ceq 'stage_begin') {
        $attempt = 1
        if ($null -ne $Data.attempt) { $attempt = [int]$Data.attempt }
        $stage = Find-HarnessCliStage -Run $Run -Id $id -Attempt $attempt
        if ($null -eq $stage) {
            $stage = New-HarnessCliStage -Id $id -Kind ([string]$Data.kind) -Agent ([string]$Data.agent) -Attempt $attempt
            $Run.Stages.Add($stage)
        }
        $stage.status = 'running'
        $stage.startedAtUtc = Get-HarnessUtcTimestamp
        # FR-313: an agent stage that begins in a run with a context got it.
        if (([string]$stage.kind) -ceq 'agent' -and -not [string]::IsNullOrEmpty([string]$Run.ContextSha256)) { $stage.contextSha256 = [string]$Run.ContextSha256 }
        # FR-506 (develop): the per-part budget the CLI computed before the stage.
        if ($null -ne $Run.StageBudget -and $Run.StageBudget.ContainsKey($id) -and $null -ne $Run.StageBudget[$id]) { $stage.budget = $Run.StageBudget[$id] }
        $clock = @{ Watch = [System.Diagnostics.Stopwatch]::StartNew(); Offset = 0L }
        if (([string]$stage.kind) -ceq 'agent') {
            $offset = Get-HarnessCliTelemetryOffset -HarnessRoot $Run.Root
            $clock.Offset = [long]$offset.Offset
            if ($offset.LockTimedOut) { Add-HarnessCliStageWarning -Stage $stage -Codes @('telemetry_lock_timeout') }
        }
        $Run.Clock = $clock
        $Run.Current = $stage
        $Run.CurrentTelemetry = $null
        Save-HarnessCliRun -Run $Run
    }
    elseif ($EventName -ceq 'stage_end') {
        $stage = $Run.Current
        if ($null -eq $stage -or ([string]$stage.id) -cne $id) { throw "internal_error: stage_end of '$id' without its stage_begin." }
        $stage.status = [string]$Data.status
        $stage.exitCode = $null
        if ($null -ne $Data.exitCode) { $stage.exitCode = [int]$Data.exitCode }
        $stage.durationMs = [long]$Run.Clock.Watch.ElapsedMilliseconds
        $stage.reason = $null
        if ($null -ne $Data.reason) { $stage.reason = Format-HarnessCliText -Text ([string]$Data.reason) -MaxLength 500 }
        $stage.verdict = $null
        if ($null -ne $Data.verdict) { $stage.verdict = [string]$Data.verdict }
        if (-not [string]::IsNullOrEmpty([string]$Data.outputPath)) {
            $outputPath = [string]$Data.outputPath
            $sha = $null
            if ([System.IO.File]::Exists($outputPath)) { $sha = Get-HarnessFileSha256 -Path $outputPath }
            $stage.output = [ordered]@{ path = $outputPath; sha256 = $sha }
        }

        $fields = $null
        # Phase 7 package B (FR-708, FR-709): a chain stage takes the telemetry fields of its
        # kept step (one record per step), never a trigger.
        $stepped = (([string]$stage.kind) -ceq 'agent' -and $null -ne $stage.escalation)
        if ($stepped) {
            $fields = $Run.StepTelemetry
            if ($null -ne $fields) {
                $stage.callId = $fields.callId
                $stage.engineAttempts = $fields.engineAttempts
                $stage.callDurationMs = $fields.callDurationMs
                $stage.resolution = $fields.resolution
                if ($null -ne $Run.StageBudget -and $Run.StageBudget.ContainsKey($id) -and $null -ne $Run.StageBudget[$id]) {
                    $stage.budget = Merge-HarnessCliStageBudget -Breakdown $Run.StageBudget[$id] -Telemetry $fields
                }
                else { $stage.budget = $fields.budget }
                Add-HarnessCliStageWarning -Stage $stage -Codes @($fields.warnings)
            }
            elseif (@($stage.escalation.steps).Count -gt 0) {
                $kept = @($stage.escalation.steps)[-1]
                $stage.callId = $kept.callId
                $stage.resolution = [ordered]@{ profile = $kept.profile; model = $kept.model; modelSource = $null; timeoutSec = $null }
            }
        }
        elseif (([string]$stage.kind) -ceq 'agent') {
            $telemetry = Get-HarnessCliStageTelemetry -HarnessRoot $Run.Root -RunId $Run.RunId -FromOffset ([long]$Run.Clock.Offset)
            $fields = $telemetry.Fields
            if ($null -ne $fields) {
                $stage.callId = $fields.callId
                $stage.engineAttempts = $fields.engineAttempts
                $stage.callDurationMs = $fields.callDurationMs
                $stage.resolution = $fields.resolution
                if ($null -ne $Run.StageBudget -and $Run.StageBudget.ContainsKey($id) -and $null -ne $Run.StageBudget[$id]) {
                    $stage.budget = Merge-HarnessCliStageBudget -Breakdown $Run.StageBudget[$id] -Telemetry $fields
                }
                else { $stage.budget = $fields.budget }
                Add-HarnessCliStageWarning -Stage $stage -Codes @($fields.warnings)
            }
            Add-HarnessCliStageWarning -Stage $stage -Codes @($telemetry.Warnings)
        }
        $Run.CurrentTelemetry = $fields

        if ($stage.status -ceq 'failed') {
            $engine = $null
            $http = $null
            $hint = $null
            $category = 'stage_failed'
            if ($stepped) {
                $failure = Get-HarnessCliStepFailure -Run $Run
                $engine = $failure.engine
                $http = $failure.http
                $hint = $failure.hint
                if ($null -ne $failure.category) { $category = $failure.category }
            }
            elseif ($null -ne $fields) {
                $engine = $fields.engineCategory
                $http = $fields.httpStatus
                $mapped = ConvertTo-HarnessCliCategory -EngineCategory $engine
                if ($null -ne $mapped) { $category = $mapped }
            }
            $stage.error = New-HarnessCliError -Category $category -Message ([string]$stage.reason) -EngineCategory $engine -HttpStatus $http -Hint $hint
        }

        # FR-305: the next round is planned only after a FAIL review, while revisions remain.
        # Only the specify workflow has rounds: 'harness review' has one stage (B5, AC-334).
        if (([string]$Run.Manifest.workflow) -ceq 'specify' -and $id -ceq 'spec-review' -and ([string]$stage.verdict) -ceq 'FAIL' -and [int]$stage.attempt -le $script:HarnessSpecifyMaxRevisions) {
            $revision = [int]$stage.attempt
            foreach ($next in @(
                    @{ Id = 'spec-revise'; Kind = 'agent'; Agent = 'spec-reviser'; Attempt = $revision },
                    @{ Id = 'revised-validate'; Kind = 'deterministic'; Agent = $null; Attempt = $revision },
                    @{ Id = 'spec-review'; Kind = 'agent'; Agent = 'spec-reviewer'; Attempt = ($revision + 1) })) {
                if ($null -eq (Find-HarnessCliStage -Run $Run -Id $next.Id -Attempt $next.Attempt)) {
                    $Run.Stages.Add((New-HarnessCliStage -Id $next.Id -Kind $next.Kind -Agent $next.Agent -Attempt $next.Attempt))
                }
            }
        }
        Save-HarnessCliRun -Run $Run

        # FR-316: a loud line after a stage whose call reported a truncated prompt.
        if (@($stage.warnings) -ccontains 'prompt_truncation_detected') { Write-Host ('WARNING: prompt_truncation_detected: ' + $id) }
        # Phase 8 F2 (F-1): the same for a provider step that reported far fewer input tokens than the estimate.
        if (@($stage.warnings) -ccontains 'prompt_truncated_suspected') { Write-Host ('WARNING: prompt_truncated_suspected: ' + $id) }
    }

    if ($null -ne $Run.ExternalHook) { $null = & $Run.ExternalHook -EventName $EventName -Data $Data }
}

# The end of a run: every stage still pending is skipped (dependency failed: <id> after
# a failed stage, else not reached: <category>), a stage still running failed, the run
# fields, validation (an invalid manifest becomes internal_error), the last write.
function Complete-HarnessCliSpecifyRun {
    param(
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)][string]$Status,
        [Parameter(Mandatory = $true)][int]$ExitCode,
        $RunError = $null
    )

    $failedId = $null
    foreach ($stage in $Run.Stages) {
        if (([string]$stage.status) -ceq 'running') {
            $stage.status = 'failed'
            if ($null -eq $stage.reason) { $stage.reason = 'The stage did not finish: the run ended with an internal error.' }
            if ($null -eq $stage.error -and $null -ne $RunError) { $stage.error = $RunError }
        }
        if ($null -eq $failedId -and ([string]$stage.status) -ceq 'failed') { $failedId = [string]$stage.id }
    }
    $category = 'internal_error'
    if ($null -ne $RunError) { $category = [string]$RunError.category }
    foreach ($stage in $Run.Stages) {
        if (([string]$stage.status) -ceq 'pending') {
            $stage.status = 'skipped'
            if ($null -ne $failedId) { $stage.reason = 'dependency failed: ' + $failedId }
            else { $stage.reason = 'not reached: ' + $category }
        }
    }

    $manifest = $Run.Manifest
    $manifest.status = $Status
    $manifest.exitCode = $ExitCode
    $manifest.endedAtUtc = Get-HarnessUtcTimestamp
    $manifest.error = $RunError
    $Run.ExitCode = $ExitCode
    $Run.Error = $RunError

    $manifest.stages = @($Run.Stages.ToArray())
    $check = Test-HarnessManifest -Manifest (ConvertTo-Json -InputObject (ConvertTo-HarnessPlainData -Value $manifest) -Depth 10)
    if (-not $check.valid) {
        $invalid = New-HarnessCliError -Category 'internal_error' -Message ('the manifest is not valid: ' + (@($check.errors) -join '; '))
        $manifest.status = 'failed'
        $manifest.exitCode = 2
        $manifest.error = $invalid
        $Run.ExitCode = 2
        $Run.Error = $invalid
    }
    Save-HarnessCliRun -Run $Run
}

# m-1 (final control): the end of a run that threw. When the run has no manifest yet (the
# throw came before it was set: the task write, New-HarnessCliManifest), a minimal one is
# written first, so every exit after RUN_ID leaves a valid failed/internal_error manifest.
# Throws when the last write fails: the caller keeps the manifest at its last checkpoint
# (a known limitation, nothing more can be written).
function Complete-HarnessCliInternalError {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)][string]$Workflow, [Parameter(Mandatory = $true)]$RunError)

    if ($null -eq $Run.Manifest) {
        $Run.Manifest = New-HarnessCliFallbackManifest -RunId $Run.RunId -Workflow $Workflow -HarnessRoot $Run.Root -TargetPath $Run.TargetPath -Warnings @($Run.Warnings)
    }
    Complete-HarnessCliSpecifyRun -Run $Run -Status 'failed' -ExitCode 2 -RunError $RunError
}

# A failure before the first stage (registry_invalid, agent_not_found, artifact_exists):
# no stage ran; every planned stage is skipped with not reached: <category>.
function Stop-HarnessCliSpecifyRun {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)][string]$Category, [Parameter(Mandatory = $true)][string]$Message)

    Complete-HarnessCliSpecifyRun -Run $Run -Status 'failed' -ExitCode 2 -RunError (New-HarnessCliError -Category $Category -Message $Message)
}

# The load-check stage (FR-318): one Test-OllamaModelLoad per distinct (model, effective
# options) of the three agents, as the run resolves them (-Model, -Profile). Returns
# $true when every model loaded; on a failure the stage is failed and the run completed.
function Invoke-HarnessCliLoadCheck {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$Registry, [Parameter(Mandatory = $true)][object[]]$Executions)

    Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_begin' -Data @{ id = 'load-check'; kind = 'deterministic'; agent = $null; attempt = 1 }
    $seen = New-Object 'System.Collections.Generic.List[string]'
    $failure = $null
    foreach ($execution in $Executions) {
        $key = ([string]$execution.model).ToLowerInvariant() + '|' + (ConvertTo-Json -InputObject $execution.options -Compress -Depth 10)
        if ($seen.Contains($key)) { continue }
        $seen.Add($key)
        $load = Test-OllamaModelLoad -Execution $execution -Registry $Registry
        if (-not $load.loaded) { $failure = $load; break }
    }
    if ($null -eq $failure) {
        Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_end' -Data @{ id = 'load-check'; status = 'succeeded'; exitCode = $null; outputPath = $null; verdict = $null; reason = $null }
        return $true
    }

    $loadError = Get-HarnessLoadCheckError -LoadResult $failure
    Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_end' -Data @{ id = 'load-check'; status = 'failed'; exitCode = $null; outputPath = $null; verdict = $null; reason = $loadError.message }
    $category = ConvertTo-HarnessCliCategory -EngineCategory ([string]$failure.category)
    if ($null -eq $category) { $category = 'stage_failed' }
    $runError = New-HarnessCliError -Category $category -Message $loadError.message -EngineCategory ([string]$failure.category) -HttpStatus $null -Hint $loadError.hint
    $stage = Find-HarnessCliStage -Run $Run -Id 'load-check' -Attempt 1
    $stage.error = $runError
    Complete-HarnessCliSpecifyRun -Run $Run -Status 'failed' -ExitCode 2 -RunError $runError
    return $false
}

# The run after the claim. Fills $Run.ExitCode and $Run.Error; prints only what the stages
# and the workflow print (and the FR-316 warning lines).
function Invoke-HarnessCliSpecifyRun {
    param(
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)]$Options,
        [Parameter(Mandatory = $true)]$Context,
        [Parameter(Mandatory = $true)][string]$TaskText,
        [AllowNull()][string]$TaskFile = $null
    )

    $root = $Run.Root
    $name = [string]$Options['Name']

    # NFR-305: the task text is written here and nowhere else by the CLI.
    $inputs = Join-Path $Run.RunPath 'inputs'
    [void][System.IO.Directory]::CreateDirectory($inputs)
    $taskPath = Join-Path $inputs 'task.md'
    [System.IO.File]::WriteAllText($taskPath, $TaskText, (New-Object System.Text.UTF8Encoding($false)))

    $manifest = New-HarnessCliManifest -RunId $Run.RunId -Workflow 'specify' -HarnessRoot $root -TargetPath $Run.TargetPath -Warnings @($Run.Warnings)
    $modelOverride = $null
    $profileOverride = $null
    if ($Options.Contains('Model')) { $modelOverride = [string]$Options['Model'] }
    if ($Options.Contains('Profile')) { $profileOverride = [string]$Options['Profile'] }
    $taskFileValue = $null
    if (-not [string]::IsNullOrEmpty($TaskFile)) { $taskFileValue = $TaskFile }
    $manifest.request = [ordered]@{
        name         = $name
        mode         = [string]$Options['Mode']
        maxRevisions = $script:HarnessSpecifyMaxRevisions
        taskSha256   = (Get-HarnessFileSha256 -Path $taskPath)
        taskFile     = $taskFileValue
        include      = @()
        revision     = $null
        overrides    = [ordered]@{ model = $modelOverride; profile = $profileOverride }
    }
    # FR-313 (B8): -Include plans the scan and context stages first (they run before any
    # model call, the load check included).
    if ($Options.Contains('Include')) {
        $manifest.request.include = @(Get-HarnessCliIncludeEntries -Include ([string]$Options['Include']))
        $Run.Stages.Add((New-HarnessCliStage -Id 'scan' -Kind 'deterministic'))
        $Run.Stages.Add((New-HarnessCliStage -Id 'context' -Kind 'deterministic'))
    }
    $Run.Manifest = $manifest
    if ($Options.Contains('LoadCheck')) { $Run.Stages.Add((New-HarnessCliStage -Id 'load-check' -Kind 'deterministic')) }
    $Run.Stages.Add((New-HarnessCliStage -Id 'spec-generate' -Kind 'agent' -Agent 'spec'))
    $Run.Stages.Add((New-HarnessCliStage -Id 'spec-validate' -Kind 'deterministic'))
    $Run.Stages.Add((New-HarnessCliStage -Id 'spec-review' -Kind 'agent' -Agent 'spec-reviewer'))
    Add-HarnessCliConcurrentWarning -Run $Run -Manifest $manifest
    Save-HarnessCliRun -Run $Run

    # FR-311 d (B6): the artifact lock of the name family, before any artifact is looked at.
    $Run.ArtifactLock = Enter-HarnessArtifactLock -TargetPath $Run.TargetPath -Name $name
    if (-not $Run.ArtifactLock.Acquired) {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'artifact_in_use' -Message (Get-HarnessArtifactLockMessage -State $Run.ArtifactLock -Name $name)
        return
    }

    # Checked before the first stage (FR-308): the registry and the resolution of the three
    # agents (an unknown -Profile included), then their agent files.
    $registry = $null
    $executions = New-Object 'System.Collections.Generic.List[object]'
    try {
        $registry = Get-HarnessCliRegistry -HarnessRoot $root
        foreach ($agent in $script:HarnessSpecifyAgents) {
            $resolveArguments = @{ Agent = $agent; Registry = $registry }
            if ($null -ne $modelOverride) { $resolveArguments.Model = $modelOverride }
            if ($null -ne $profileOverride) { $resolveArguments.Profile = $profileOverride }
            $executions.Add((Resolve-HarnessExecution @resolveArguments))
        }
    }
    catch {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'registry_invalid' -Message (Get-HarnessCliTokenText -Message ([string]$_.Exception.Message) -Token 'registry_invalid')
        return
    }
    foreach ($agent in $script:HarnessSpecifyAgents) {
        $agentFile = Join-Path (Join-Path (Join-Path $root '.ai') 'agents') ($agent + '.md')
        if (-not [System.IO.File]::Exists($agentFile)) {
            Stop-HarnessCliSpecifyRun -Run $Run -Category 'agent_not_found' -Message ("The agent file .ai\agents\" + $agent + ".md does not exist.")
            return
        }
    }
    # Phase 7 package B (FR-707): the chains and overrides of the three agents.
    if (-not (Initialize-HarnessCliEscalation -Run $Run -Registry $registry -Agents @($script:HarnessSpecifyAgents) -Options $Options)) { return }

    # FR-313: with -Include the scan and context stages run first (after the lock, before any
    # model call); a rejection is context_invalid and ends the run here. Then the repository
    # context, after the lock and before any artifact is moved.
    if ($Options.Contains('Include')) {
        $includeOutcome = @{}
        Invoke-HarnessCliIncludeStages -Run $Run -Context $Context -Include ([string]$Options['Include']) -Outcome $includeOutcome
        if (-not $includeOutcome.ok) { return }
    }
    if (-not (Initialize-HarnessCliRunContext -Run $Run -Context $Context)) { return }

    # FR-319: the family of the name is refused, or moved to runs\<id>\replaced\ first.
    $family = @(Get-HarnessCliSpecFamily -SpecDirectory $Run.SpecDirectory -Name $name)
    if ($family.Count -gt 0) {
        if (-not $Options.Contains('Overwrite')) {
            $leaves = @($family | ForEach-Object { [System.IO.Path]::GetFileName($_) })
            Stop-HarnessCliSpecifyRun -Run $Run -Category 'artifact_exists' -Message ("The specification family of '" + $name + "' already exists in <target>\.ai-harness\specs (" + ($leaves -join ', ') + '); use -Overwrite to replace it.')
            return
        }
        $replacedDirectory = Join-Path $Run.RunPath 'replaced'
        # m-5: each file is listed as replaced as soon as it has moved, so a failure mid-way
        # still lists what moved (the final manifest of the internal error holds it).
        $listMoved = { param($moved) $Run.Replaced.Add([ordered]@{ role = 'replaced'; root = 'run'; path = ('replaced\' + $moved.name); sha256 = [string]$moved.sha256; trust = 'untrusted-draft' }) }.GetNewClosure()
        [void](Move-HarnessCliSpecFamily -Files $family -Destination $replacedDirectory -OnMoved $listMoved)
        Save-HarnessCliRun -Run $Run
    }

    if ($Options.Contains('LoadCheck')) {
        if (-not (Invoke-HarnessCliLoadCheck -Run $Run -Registry $registry -Executions @($executions.ToArray()))) { return }
    }

    # The B2 workflow (FR-303) with the checkpoint hook. The hook finds the run through the
    # call stack ($harnessSpecifyRun of Invoke-HarnessCommandSpecify, dynamic scope).
    $hook = { param($EventName, $Data) Invoke-HarnessCliSpecifyEvent -Run $harnessSpecifyRun -EventName $EventName -Data $Data }
    $scripts = $Context.StageScripts
    $result = @{}
    $workflowArguments = @{
        RunnerScript    = [string]$scripts['runner']
        ValidatorScript = [string]$scripts['validator']
        ReviewerScript  = [string]$scripts['reviewer']
        ReviserScript   = [string]$scripts['reviser']
        Mode            = [string]$Options['Mode']
        Task            = $TaskText
        Name            = $name
        OutputDirectory = $Run.SpecDirectory
        Hook            = $hook
        Result          = $result
    }
    if ($null -ne $modelOverride) { $workflowArguments.Model = $modelOverride }
    if ($null -ne $profileOverride) { $workflowArguments.Profile = $profileOverride }
    if ($null -ne $Run.ContextFile) { $workflowArguments.ContextFile = [string]$Run.ContextFile }
    if ($null -ne $Run.Escalation) { $workflowArguments.Escalation = $Run.Escalation }
    Invoke-SpecifyWorkflow @workflowArguments
    Complete-HarnessCliWorkflowOutcome -Run $Run -Result $result
}

# FR-308 outcome table: the workflow decides the exit code; the category of a failed
# runner, reviser or reviewer comes from the stage's telemetry record when it has one.
# Shared by specify, review and revise (B5): finishes the run from the workflow's -Result.
function Complete-HarnessCliWorkflowOutcome {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$Result)

    $result = $Result
    if (([string]$result.outcome) -ceq 'passed') {
        Complete-HarnessCliSpecifyRun -Run $Run -Status 'succeeded' -ExitCode 0 -RunError $null
        return
    }
    $category = [string]$result.category
    if ([string]::IsNullOrEmpty($category)) { $category = 'internal_error' }
    $message = [string]$result.message
    $decider = $Run.Current
    if ($null -ne $decider -and ([string]$decider.id) -cne [string]$result.stage) { $decider = $null }
    $engine = $null
    $http = $null
    $hint = $null
    $fields = $null
    if ($null -ne $decider -and ([string]$decider.kind) -ceq 'agent') { $fields = $Run.CurrentTelemetry }
    if ($null -ne $fields) { $engine = $fields.engineCategory; $http = $fields.httpStatus }
    if ($category -ceq 'stage_failed' -and $null -ne $decider) {
        $useRecord = $false
        $deciderId = [string]$decider.id
        if ($deciderId -ceq 'spec-generate' -or $deciderId -ceq 'spec-revise' -or $deciderId -ceq 'develop-generate') {
            $useRecord = (([string]$result.errorSource) -ceq 'stage') -or ($null -ne $decider.exitCode -and [int]$decider.exitCode -ne 0)
        }
        elseif ($deciderId -ceq 'spec-review') {
            $useRecord = ($null -ne $decider.exitCode -and [int]$decider.exitCode -eq 2)
        }
        $mapped = ConvertTo-HarnessCliCategory -EngineCategory $engine
        # Phase 7 package B (FR-708): a chain stage's category comes from its last step's
        # result file only.
        if ($null -ne $decider.escalation) {
            $failure = Get-HarnessCliStepFailure -Run $Run
            $engine = $failure.engine
            $http = $failure.http
            $hint = $failure.hint
            $mapped = $failure.category
        }
        if ($useRecord -and $null -ne $mapped) {
            $category = $mapped
            if ($null -ne $fields -and $null -ne $fields.errorText) { $message = $fields.errorText }
        }
    }
    $exitCode = [int]$result.cliExitCode
    $spendStop = ($category -ceq 'spend_limit_exceeded' -and ([string]$result.outcome) -cne 'needs_input')
    if ($spendStop) {
        # FR-711 item 6 (D-710): exit 5; the message is the stop of the last step's result.
        $exitCode = 5
        $last = $Run.StepResult
        if ($null -ne $last -and $null -ne $last.PSObject.Properties['spend'] -and $null -ne $last.spend -and $null -ne $last.spend.stop -and
            -not [string]::IsNullOrEmpty([string]$last.spend.stop.message)) {
            $message = [string]$last.spend.stop.message
        }
    }
    elseif (([string]$result.outcome) -cne 'needs_input') { $message = $message + (Get-HarnessCliStepsTriedText -Run $Run) }
    $runError = New-HarnessCliError -Category $category -Message $message -EngineCategory $engine -HttpStatus $http -Hint $hint
    if ($null -ne $decider -and ([string]$decider.status) -ceq 'failed') { $decider.error = $runError }
    $status = 'failed'
    if (([string]$result.outcome) -ceq 'needs_input') { $status = 'needs_input' }
    Complete-HarnessCliSpecifyRun -Run $Run -Status $status -ExitCode $exitCode -RunError $runError
}

function Invoke-HarnessCommandSpecify {
    param($Command, $Options, $Context)

    $root = [string]$Context.HarnessRoot
    $targetPath = [string]$Options['TargetPath']

    # Before the claim: one ERROR line, exit 2, nothing written (FR-308).
    $unsafe = Test-HarnessCliArtifactDirectory -TargetPath $targetPath
    if ($null -ne $unsafe) {
        Write-HarnessCliError -Token 'invalid_arguments' -Text $unsafe
        $Context.ExitCode = 2
        return
    }
    $taskFile = $null
    $taskText = $null
    if ($Options.Contains('TaskFile')) {
        $taskFile = [string]$Options['TaskFile']
        try { $taskText = Read-HarnessTextFile -Path $taskFile }
        catch { Write-HarnessCliError -Token 'invalid_arguments' -Text '-TaskFile cannot be read.'; $Context.ExitCode = 2; return }
        if ([string]::IsNullOrWhiteSpace($taskText)) { Write-HarnessCliError -Token 'invalid_arguments' -Text '-TaskFile is empty.'; $Context.ExitCode = 2; return }
    }
    else { $taskText = [string]$Options['Task'] }

    $runIdArgument = $null
    if ($Options.Contains('RunId')) { $runIdArgument = [string]$Options['RunId'] }
    $previousRunId = $env:AI_HARNESS_RUN_ID
    $claim = $null
    try { $claim = New-HarnessRunClaim -HarnessRoot $root -RunId $runIdArgument -EnvRunId $previousRunId }
    catch {
        $message = [string]$_.Exception.Message
        if ($message.StartsWith('invalid_arguments:', [System.StringComparison]::Ordinal)) { Write-HarnessCliError -Token 'invalid_arguments' -Text (Get-HarnessCliTokenText -Message $message -Token 'invalid_arguments') }
        else { Write-HarnessCliError -Token 'internal_error' -Text (Get-HarnessCliTokenText -Message $message -Token 'internal_error') }
        $Context.ExitCode = 2
        return
    }
    Write-Output ('RUN_ID: ' + $claim.RunId)

    $harnessSpecifyRun = @{
        Root             = $root
        RunId            = [string]$claim.RunId
        RunPath          = [string]$claim.RunPath
        ManifestPath     = [string]$claim.ManifestPath
        TargetPath       = $targetPath
        SpecDirectory    = (Get-HarnessCliSpecDirectory -TargetPath $targetPath)
        Warnings         = @($claim.Warnings)
        Manifest         = $null
        Stages           = (New-Object 'System.Collections.Generic.List[object]')
        Replaced         = (New-Object 'System.Collections.Generic.List[object]')
        Current          = $null
        CurrentTelemetry = $null
        Clock            = $null
        ExternalHook     = $Context.Hook
        ExitCode         = 2
        Error            = $null
        ArtifactLock     = $null
        ContextFile      = $null
        ContextSha256    = $null
    }
    try {
        # FR-304: the stages see the run id; telemetry run_id equals the manifest runId.
        $env:AI_HARNESS_RUN_ID = $claim.RunId
        Invoke-HarnessCliSpecifyRun -Run $harnessSpecifyRun -Options $Options -Context $Context -TaskText $taskText -TaskFile $taskFile
    }
    catch {
        $internal = New-HarnessCliError -Category 'internal_error' -Message ([string]$_.Exception.Message)
        $harnessSpecifyRun.ExitCode = 2
        $harnessSpecifyRun.Error = $internal
        # m-1: also when the throw came before the manifest was set (a minimal one is written).
        try { Complete-HarnessCliInternalError -Run $harnessSpecifyRun -Workflow 'specify' -RunError $internal }
        catch { $harnessSpecifyRun.Error = New-HarnessCliError -Category 'internal_error' -Message ([string]$_.Exception.Message) }
    }
    finally {
        $env:AI_HARNESS_RUN_ID = $previousRunId
        # FR-311 d (B6): the artifact lock is held until the final manifest is written.
        Exit-HarnessArtifactLock -State $harnessSpecifyRun.ArtifactLock
    }

    if ($harnessSpecifyRun.ExitCode -ne 0) {
        $category = 'internal_error'
        $text = 'The run failed.'
        if ($null -ne $harnessSpecifyRun.Error) { $category = [string]$harnessSpecifyRun.Error.category; $text = [string]$harnessSpecifyRun.Error.message }
        Write-HarnessCliError -Token $category -Text $text
    }
    Write-Output ('MANIFEST: ' + $claim.ManifestPath)
    $Context.ExitCode = [int]$harnessSpecifyRun.ExitCode
}

# ---------------------------------------------------------------------------
# Handlers: review and revise (B5; FR-301, FR-308, FR-319, RN-12, AC-334)
#
#   One run, one agent stage: 'review' runs spec-review (attempt = revision + 1) on
#   <Name>.md or <Name>.revised-vN.md and writes its .review.md; 'revise' runs spec-revise
#   (attempt = revision) on revision N-1 and its review file, writes <Name>.revised-vN.md,
#   then revised-validate (same attempt). The run layout, claim, protocol, checkpoints,
#   telemetry join, load of the registry, artifact_exists and -Overwrite (that one file is
#   moved to runs\<id>\replaced\) are those of specify (B4). A missing input file is an
#   argument error before any run (Test-HarnessCliInvocation). The artifact lock (B6) is
#   that of specify: the same name-family mutex (Enter-HarnessArtifactLock).
# ---------------------------------------------------------------------------

# The path review or revise writes (FR-319): the .review.md of the file review reads, or
# <Name>.revised-vN.md.
function Get-HarnessCliSpecOutput {
    param([Parameter(Mandatory = $true)][string]$Command, [Parameter(Mandatory = $true)][string]$SpecDirectory, [Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][int]$Revision)

    if ($Command -ceq 'revise') { return (Join-Path $SpecDirectory ($Name + '.revised-v' + $Revision + '.md')) }
    $stem = $Name
    if ($Revision -gt 0) { $stem = $Name + '.revised-v' + $Revision }
    return (Join-Path $SpecDirectory ($stem + '.review.md'))
}

# The run of review or revise after the claim. Fills $Run.ExitCode and $Run.Error.
function Invoke-HarnessCliSingleRun {
    param(
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)]$Options,
        [Parameter(Mandatory = $true)]$Context,
        [Parameter(Mandatory = $true)][string]$Command,
        [Parameter(Mandatory = $true)][string]$TaskText,
        [AllowNull()][string]$TaskFile = $null
    )

    $root = $Run.Root
    $name = [string]$Options['Name']
    $revision = [int]$Options['Revision']
    $inputFiles = @(Get-HarnessCliSpecInputs -Command $Command -TargetPath $Run.TargetPath -Name $name -Revision $revision)
    $outputFile = Get-HarnessCliSpecOutput -Command $Command -SpecDirectory $Run.SpecDirectory -Name $name -Revision $revision
    $agent = 'spec-reviewer'
    if ($Command -ceq 'revise') { $agent = 'spec-reviser' }

    # NFR-305: the task text is written here and nowhere else by the CLI.
    $inputs = Join-Path $Run.RunPath 'inputs'
    [void][System.IO.Directory]::CreateDirectory($inputs)
    $taskPath = Join-Path $inputs 'task.md'
    [System.IO.File]::WriteAllText($taskPath, $TaskText, (New-Object System.Text.UTF8Encoding($false)))

    $manifest = New-HarnessCliManifest -RunId $Run.RunId -Workflow $Command -HarnessRoot $root -TargetPath $Run.TargetPath -Warnings @($Run.Warnings)
    $modelOverride = $null
    $profileOverride = $null
    if ($Options.Contains('Model')) { $modelOverride = [string]$Options['Model'] }
    if ($Options.Contains('Profile')) { $profileOverride = [string]$Options['Profile'] }
    $taskFileValue = $null
    if (-not [string]::IsNullOrEmpty($TaskFile)) { $taskFileValue = $TaskFile }
    $manifest.request = [ordered]@{
        name         = $name
        mode         = [string]$Options['Mode']
        maxRevisions = $script:HarnessSpecifyMaxRevisions
        taskSha256   = (Get-HarnessFileSha256 -Path $taskPath)
        taskFile     = $taskFileValue
        include      = @()
        revision     = $revision
        overrides    = [ordered]@{ model = $modelOverride; profile = $profileOverride }
    }
    $Run.Manifest = $manifest
    if ($Command -ceq 'review') {
        $Run.Stages.Add((New-HarnessCliStage -Id 'spec-review' -Kind 'agent' -Agent 'spec-reviewer' -Attempt ($revision + 1)))
    }
    else {
        $Run.Stages.Add((New-HarnessCliStage -Id 'spec-revise' -Kind 'agent' -Agent 'spec-reviser' -Attempt $revision))
        $Run.Stages.Add((New-HarnessCliStage -Id 'revised-validate' -Kind 'deterministic' -Attempt $revision))
    }
    Add-HarnessCliConcurrentWarning -Run $Run -Manifest $manifest
    Save-HarnessCliRun -Run $Run

    # FR-311 d, RN-11 (B6): the same lock as specify (the name family), before any artifact
    # is looked at.
    $Run.ArtifactLock = Enter-HarnessArtifactLock -TargetPath $Run.TargetPath -Name $name
    if (-not $Run.ArtifactLock.Acquired) {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'artifact_in_use' -Message (Get-HarnessArtifactLockMessage -State $Run.ArtifactLock -Name $name)
        return
    }

    # Checked before the stage (FR-308): the registry and the resolution of the agent of
    # the command (an unknown -Profile included), then its agent file.
    try {
        $registry = Get-HarnessCliRegistry -HarnessRoot $root
        $resolveArguments = @{ Agent = $agent; Registry = $registry }
        if ($null -ne $modelOverride) { $resolveArguments.Model = $modelOverride }
        if ($null -ne $profileOverride) { $resolveArguments.Profile = $profileOverride }
        [void](Resolve-HarnessExecution @resolveArguments)
    }
    catch {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'registry_invalid' -Message (Get-HarnessCliTokenText -Message ([string]$_.Exception.Message) -Token 'registry_invalid')
        return
    }
    $agentFile = Join-Path (Join-Path (Join-Path $root '.ai') 'agents') ($agent + '.md')
    if (-not [System.IO.File]::Exists($agentFile)) {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'agent_not_found' -Message ("The agent file .ai\agents\" + $agent + ".md does not exist.")
        return
    }
    # Phase 7 package B (FR-707): the chain and overrides of the agent of the command.
    if (-not (Initialize-HarnessCliEscalation -Run $Run -Registry $registry -Agents @($agent) -Options $Options)) { return }

    # FR-313: the repository context, after the lock and before any artifact is moved.
    if (-not (Initialize-HarnessCliRunContext -Run $Run -Context $Context)) { return }

    # FR-319: an existing output is refused, or with -Overwrite that file alone is moved
    # to runs\<id>\replaced\.
    if ([System.IO.File]::Exists($outputFile)) {
        $leaf = [System.IO.Path]::GetFileName($outputFile)
        if (-not $Options.Contains('Overwrite')) {
            Stop-HarnessCliSpecifyRun -Run $Run -Category 'artifact_exists' -Message ("The output file '" + $leaf + "' already exists in <target>\.ai-harness\specs; use -Overwrite to replace it.")
            return
        }
        $listMoved = { param($moved) $Run.Replaced.Add([ordered]@{ role = 'replaced'; root = 'run'; path = ('replaced\' + $moved.name); sha256 = [string]$moved.sha256; trust = 'untrusted-draft' }) }.GetNewClosure()
        [void](Move-HarnessCliSpecFamily -Files @($outputFile) -Destination (Join-Path $Run.RunPath 'replaced') -OnMoved $listMoved)
        Save-HarnessCliRun -Run $Run
    }

    # The workflow (workflow.ps1) with the checkpoint hook; the hook finds the run through
    # the call stack ($harnessSpecifyRun of the handler, dynamic scope).
    $hook = { param($EventName, $Data) Invoke-HarnessCliSpecifyEvent -Run $harnessSpecifyRun -EventName $EventName -Data $Data }
    $scripts = $Context.StageScripts
    $result = @{}
    if ($Command -ceq 'review') {
        $workflowArguments = @{
            ReviewerScript = [string]$scripts['reviewer']
            Mode           = [string]$Options['Mode']
            Task           = $TaskText
            SpecFile       = [string]$inputFiles[0]
            OutputFile     = $outputFile
            Attempt        = ($revision + 1)
            Hook           = $hook
            Result         = $result
        }
        if ($null -ne $modelOverride) { $workflowArguments.Model = $modelOverride }
        if ($null -ne $profileOverride) { $workflowArguments.Profile = $profileOverride }
        if ($null -ne $Run.ContextFile) { $workflowArguments.ContextFile = [string]$Run.ContextFile }
        if ($null -ne $Run.Escalation) { $workflowArguments.Escalation = $Run.Escalation }
        Invoke-ReviewWorkflow @workflowArguments
    }
    else {
        $workflowArguments = @{
            ReviserScript   = [string]$scripts['reviser']
            ValidatorScript = [string]$scripts['validator']
            Mode            = [string]$Options['Mode']
            Task            = $TaskText
            SpecFile        = [string]$inputFiles[0]
            ReviewFile      = [string]$inputFiles[1]
            OutputFile      = $outputFile
            Attempt         = $revision
            Hook            = $hook
            Result          = $result
        }
        if ($null -ne $modelOverride) { $workflowArguments.Model = $modelOverride }
        if ($null -ne $profileOverride) { $workflowArguments.Profile = $profileOverride }
        if ($null -ne $Run.ContextFile) { $workflowArguments.ContextFile = [string]$Run.ContextFile }
        if ($null -ne $Run.Escalation) { $workflowArguments.Escalation = $Run.Escalation }
        Invoke-ReviseWorkflow @workflowArguments
    }
    Complete-HarnessCliWorkflowOutcome -Run $Run -Result $result
}

# The handler of review and revise: the protocol of specify (RUN_ID first, ERROR then
# MANIFEST last, AI_HARNESS_RUN_ID set and restored) around Invoke-HarnessCliSingleRun.
function Invoke-HarnessCliSingleCommand {
    param($Command, $Options, $Context)

    $root = [string]$Context.HarnessRoot
    $targetPath = [string]$Options['TargetPath']

    # Before the claim: one ERROR line, exit 2, nothing written (FR-308).
    $unsafe = Test-HarnessCliArtifactDirectory -TargetPath $targetPath
    if ($null -ne $unsafe) {
        Write-HarnessCliError -Token 'invalid_arguments' -Text $unsafe
        $Context.ExitCode = 2
        return
    }
    $taskFile = $null
    $taskText = $null
    if ($Options.Contains('TaskFile')) {
        $taskFile = [string]$Options['TaskFile']
        try { $taskText = Read-HarnessTextFile -Path $taskFile }
        catch { Write-HarnessCliError -Token 'invalid_arguments' -Text '-TaskFile cannot be read.'; $Context.ExitCode = 2; return }
        if ([string]::IsNullOrWhiteSpace($taskText)) { Write-HarnessCliError -Token 'invalid_arguments' -Text '-TaskFile is empty.'; $Context.ExitCode = 2; return }
    }
    else { $taskText = [string]$Options['Task'] }

    $runIdArgument = $null
    if ($Options.Contains('RunId')) { $runIdArgument = [string]$Options['RunId'] }
    $previousRunId = $env:AI_HARNESS_RUN_ID
    $claim = $null
    try { $claim = New-HarnessRunClaim -HarnessRoot $root -RunId $runIdArgument -EnvRunId $previousRunId }
    catch {
        $message = [string]$_.Exception.Message
        if ($message.StartsWith('invalid_arguments:', [System.StringComparison]::Ordinal)) { Write-HarnessCliError -Token 'invalid_arguments' -Text (Get-HarnessCliTokenText -Message $message -Token 'invalid_arguments') }
        else { Write-HarnessCliError -Token 'internal_error' -Text (Get-HarnessCliTokenText -Message $message -Token 'internal_error') }
        $Context.ExitCode = 2
        return
    }
    Write-Output ('RUN_ID: ' + $claim.RunId)

    # The same variable name as the specify handler: the workflow hook reads it through
    # the call stack.
    $harnessSpecifyRun = @{
        Root             = $root
        RunId            = [string]$claim.RunId
        RunPath          = [string]$claim.RunPath
        ManifestPath     = [string]$claim.ManifestPath
        TargetPath       = $targetPath
        SpecDirectory    = (Get-HarnessCliSpecDirectory -TargetPath $targetPath)
        Warnings         = @($claim.Warnings)
        Manifest         = $null
        Stages           = (New-Object 'System.Collections.Generic.List[object]')
        Replaced         = (New-Object 'System.Collections.Generic.List[object]')
        Current          = $null
        CurrentTelemetry = $null
        Clock            = $null
        ExternalHook     = $Context.Hook
        ExitCode         = 2
        Error            = $null
        ArtifactLock     = $null
        ContextFile      = $null
        ContextSha256    = $null
    }
    try {
        # FR-304: the stages see the run id; telemetry run_id equals the manifest runId.
        $env:AI_HARNESS_RUN_ID = $claim.RunId
        Invoke-HarnessCliSingleRun -Run $harnessSpecifyRun -Options $Options -Context $Context -Command $Command -TaskText $taskText -TaskFile $taskFile
    }
    catch {
        $internal = New-HarnessCliError -Category 'internal_error' -Message ([string]$_.Exception.Message)
        $harnessSpecifyRun.ExitCode = 2
        $harnessSpecifyRun.Error = $internal
        try { Complete-HarnessCliInternalError -Run $harnessSpecifyRun -Workflow $Command -RunError $internal }
        catch { $harnessSpecifyRun.Error = New-HarnessCliError -Category 'internal_error' -Message ([string]$_.Exception.Message) }
    }
    finally {
        $env:AI_HARNESS_RUN_ID = $previousRunId
        # FR-311 d (B6): the artifact lock is held until the final manifest is written.
        Exit-HarnessArtifactLock -State $harnessSpecifyRun.ArtifactLock
    }

    if ($harnessSpecifyRun.ExitCode -ne 0) {
        $category = 'internal_error'
        $text = 'The run failed.'
        if ($null -ne $harnessSpecifyRun.Error) { $category = [string]$harnessSpecifyRun.Error.category; $text = [string]$harnessSpecifyRun.Error.message }
        Write-HarnessCliError -Token $category -Text $text
    }
    Write-Output ('MANIFEST: ' + $claim.ManifestPath)
    $Context.ExitCode = [int]$harnessSpecifyRun.ExitCode
}

function Invoke-HarnessCommandReview {
    param($Command, $Options, $Context)
    Invoke-HarnessCliSingleCommand -Command $Command -Options $Options -Context $Context
}

function Invoke-HarnessCommandRevise {
    param($Command, $Options, $Context)
    Invoke-HarnessCliSingleCommand -Command $Command -Options $Options -Context $Context
}

# ---------------------------------------------------------------------------
# Handlers: status and list (B5; FR-309, AC-315). Read-only: nothing is created, moved or
# written; manifests are read with the FR-305 retries (Read-HarnessManifestText).
# ---------------------------------------------------------------------------

# One run manifest, read and validated. Result { ok, manifest, message }; never throws.
function Read-HarnessCliRunManifest {
    param([Parameter(Mandatory = $true)][string]$ManifestPath)

    if (-not [System.IO.File]::Exists($ManifestPath)) {
        return [pscustomobject]@{ ok = $false; manifest = $null; message = 'manifest.json does not exist.' }
    }
    try {
        $text = Read-HarnessManifestText -Path $ManifestPath
        $check = Test-HarnessManifest -Manifest $text
        if (-not $check.valid) {
            return [pscustomobject]@{ ok = $false; manifest = $null; message = ('the manifest is not valid: ' + ((@($check.errors) | Select-Object -First 3) -join '; ')) }
        }
        $manifest = ConvertFrom-Json -InputObject $text -ErrorAction Stop
        return [pscustomobject]@{ ok = $true; manifest = $manifest; message = $null }
    }
    catch {
        return [pscustomobject]@{ ok = $false; manifest = $null; message = (Get-HarnessCliTokenText -Message ([string]$_.Exception.Message) -Token 'manifest_invalid') }
    }
}

function Invoke-HarnessCommandStatus {
    param($Command, $Options, $Context)

    $root = [string]$Context.HarnessRoot
    $runId = [string]$Options['RunId']
    $runPath = Get-HarnessRunPath -HarnessRoot $root -RunId $runId
    if (-not [System.IO.Directory]::Exists($runPath)) {
        Write-HarnessCliError -Token 'invalid_arguments' -Text ("no run '" + (Format-HarnessIdForMessage -Id $runId) + "' exists.")
        $Context.ExitCode = 2
        return
    }
    $manifestPath = Join-Path $runPath 'manifest.json'
    $read = Read-HarnessCliRunManifest -ManifestPath $manifestPath
    if (-not $read.ok) {
        Write-HarnessCliError -Token 'manifest_invalid' -Text $read.message
        $Context.ExitCode = 2
        return
    }
    $manifest = $read.manifest
    $derived = Get-HarnessRunStatus -Manifest $manifest

    $stages = @($manifest.stages | ForEach-Object { [ordered]@{ id = [string]$_.id; attempt = $_.attempt; status = [string]$_.status } })
    # FR-607: a develop run with an application key shows its status and attempt counts; a
    # manifest without it prints exactly what it printed before (NFR-604).
    $applicationSummary = $null
    $applicationValue = $null
    if ($null -ne $manifest.PSObject.Properties['application']) { $applicationValue = $manifest.application }
    if ($null -ne $applicationValue) {
        $applicationSummary = [ordered]@{ status = $applicationValue.status; checks = @($applicationValue.checks | Where-Object { $null -ne $_ }).Count; records = @($applicationValue.records | Where-Object { $null -ne $_ }).Count }
    }
    if ($Options.Contains('Json')) {
        $summary = [ordered]@{
            runId          = [string]$manifest.runId
            workflow       = [string]$manifest.workflow
            recordedStatus = $derived.recordedStatus
            status         = $derived.status
            livenessUnverified = [bool]$derived.livenessUnverified
            exitCode       = $manifest.exitCode
            stages         = $stages
            warnings       = @($manifest.warnings)
            error          = $manifest.error
            manifestPath   = $manifestPath
        }
        if ($null -ne $applicationSummary) { $summary['application'] = $applicationSummary }
        # Phase 7 package B (FR-709, FR-714): only for a manifest that has the keys.
        if ($null -ne $manifest.PSObject.Properties['escalation']) {
            $summary['escalation'] = $manifest.escalation
            $spendValue = $null
            if ($null -ne $manifest.PSObject.Properties['spend']) { $spendValue = $manifest.spend }
            $summary['spend'] = $spendValue
            $egressCount = 0
            if ($null -ne $manifest.PSObject.Properties['egress']) { $egressCount = @($manifest.egress | Where-Object { $null -ne $_ }).Count }
            $summary['egress'] = $egressCount
        }
        Write-Output (ConvertTo-HarnessCliJson -Value $summary)
    }
    else {
        Write-Output ('runId: ' + [string]$manifest.runId)
        Write-Output ('workflow: ' + [string]$manifest.workflow)
        Write-Output ('recordedStatus: ' + $derived.recordedStatus)
        Write-Output ('status: ' + $derived.status)
        # Edge Case "start time unreadable": still running, but the pid could not be checked against the start time.
        if ($derived.livenessUnverified) { Write-Output 'liveness_unverified: true' }
        $exitText = '-'
        if ($null -ne $manifest.exitCode) { $exitText = [string]$manifest.exitCode }
        Write-Output ('exitCode: ' + $exitText)
        foreach ($stage in $stages) { Write-Output ('stage: ' + $stage.id + ' (attempt ' + [string]$stage.attempt + '): ' + $stage.status) }
        foreach ($warning in @($manifest.warnings)) { Write-Output ('warning: ' + (Format-HarnessCliText -Text ([string]$warning))) }
        if ($null -ne $manifest.error) { Write-Output ('error: ' + (Format-HarnessCliText -Text ([string]$manifest.error.category)) + ': ' + (Format-HarnessCliText -Text ([string]$manifest.error.message))) }
        # Phase 7 package B (FR-709): one line for a run that made steps.
        if ($null -ne $manifest.PSObject.Properties['escalation'] -and $null -ne $manifest.escalation -and $null -ne $manifest.escalation.steps -and [long]$manifest.escalation.steps -gt 0) {
            $countedText = 'n/a'
            if ($null -ne $manifest.PSObject.Properties['spend'] -and $null -ne $manifest.spend -and $null -ne $manifest.spend.countedUsd) { $countedText = ([double]$manifest.spend.countedUsd).ToString('0.######', [System.Globalization.CultureInfo]::InvariantCulture) }
            Write-Output ('escalation: ' + [string][long]$manifest.escalation.steps + ' steps, ' + [string][long]$manifest.escalation.remoteSteps + ' remote, ' + $countedText + ' USD counted')
        }
        if ($null -ne $applicationSummary) {
            $applicationText = '-'
            if ($null -ne $applicationSummary.status) { $applicationText = Format-HarnessCliText -Text ([string]$applicationSummary.status) }
            Write-Output ('application: ' + $applicationText)
        }
        Write-Output ('manifest: ' + $manifestPath)
    }
    $Context.ExitCode = 0
}

function Invoke-HarnessCommandList {
    param($Command, $Options, $Context)

    $root = [string]$Context.HarnessRoot
    $runsDirectory = Join-Path $root 'runs'
    $entries = New-Object 'System.Collections.Generic.List[object]'
    if ([System.IO.Directory]::Exists($runsDirectory)) {
        $styles = [System.Globalization.DateTimeStyles]([System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal)
        foreach ($directory in [System.IO.Directory]::GetDirectories($runsDirectory)) {
            $leaf = [System.IO.Path]::GetFileName($directory)
            $read = Read-HarnessCliRunManifest -ManifestPath (Join-Path $directory 'manifest.json')
            $entry = $null
            if ($read.ok) {
                $manifest = $read.manifest
                $derived = Get-HarnessRunStatus -Manifest $manifest
                $key = [datetime]::MinValue
                if (-not [datetime]::TryParse([string]$manifest.createdAtUtc, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$key)) {
                    $key = [System.IO.Directory]::GetCreationTimeUtc($directory)
                }
                $entry = [pscustomobject]@{ key = $key; runId = $leaf; workflow = [string]$manifest.workflow; status = $derived.status; exitCode = $manifest.exitCode; createdAtUtc = [string]$manifest.createdAtUtc; name = $manifest.request.name }
            }
            else {
                $entry = [pscustomobject]@{ key = [System.IO.Directory]::GetCreationTimeUtc($directory); runId = $leaf; workflow = $null; status = 'unreadable'; exitCode = $null; createdAtUtc = $null; name = $null }
            }
            $entries.Add($entry)
        }
    }
    # Newest first; equal times by run id, descending.
    $sorted = @($entries.ToArray() | Sort-Object -Property @{ Expression = { $_.key }; Descending = $true }, @{ Expression = { $_.runId }; Descending = $true })
    if ($Options.Contains('Last')) { $sorted = @($sorted | Select-Object -First ([int]$Options['Last'])) }
    $runs = @($sorted | ForEach-Object { [ordered]@{ runId = $_.runId; workflow = $_.workflow; status = $_.status; exitCode = $_.exitCode; createdAtUtc = $_.createdAtUtc; name = $_.name } })

    if ($Options.Contains('Json')) { Write-Output (ConvertTo-HarnessCliJson -Value ([ordered]@{ runs = $runs })) }
    else {
        foreach ($run in $runs) {
            $workflowText = '-'
            if ($null -ne $run.workflow) { $workflowText = $run.workflow }
            $exitText = '-'
            if ($null -ne $run.exitCode) { $exitText = [string]$run.exitCode }
            $createdText = '-'
            if ($null -ne $run.createdAtUtc) { $createdText = $run.createdAtUtc }
            Write-Output ('{0,-32} {1,-11} {2,-9} exit {3,-2} {4}' -f (Format-HarnessCliText -Text $run.runId), $run.status, $workflowText, $exitText, $createdText)
        }
    }
    $Context.ExitCode = 0
}

# ---------------------------------------------------------------------------
# Handlers: scan and context, and the -Include stages of specify (B8; FR-313, AC-319,
# AC-320, RN-11)
#
#   'scan' runs scan-repository.ps1 on the target into runs\<id>\inputs\scan.json;
#   'context' runs it and then build-context.ps1 (the effective limits of the registry,
#   Phase 8 FR-808: by default 24000 characters and 20000 bytes per file; and all of its
#   guards) into runs\<id>\inputs\context.txt.
#   Both write only under runs\<id>\, have their own manifest stages (scan, context) and
#   never take the artifact lock (RN-11). 'specify -Include' runs the same two stages
#   after its lock and before any model call (Invoke-HarnessCliSpecifyRun), then passes
#   the file on through Initialize-HarnessCliRunContext. A rejection of the include list
#   is context_invalid: stage 'context' failed, every later stage skipped.
# ---------------------------------------------------------------------------

# The entries of an -Include value: one string, split at each comma, nothing trimmed or
# dropped, so an empty entry stays visible (FR-313).
function Get-HarnessCliIncludeEntries {
    param([AllowNull()][string]$Include)

    if ($null -eq $Include) { return @() }
    return @($Include.Split(','))
}

# Ends a run whose stage failed: the stage keeps the message as its reason and error, the
# run is failed (exit 2) with the same error, the stages after it are skipped.
function Stop-HarnessCliStageRun {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)][string]$StageId, [Parameter(Mandatory = $true)][string]$Category, [AllowNull()][string]$Message)

    $runError = New-HarnessCliError -Category $Category -Message $Message
    $stage = Find-HarnessCliStage -Run $Run -Id $StageId
    if ($null -ne $stage) {
        $stage.reason = [string]$runError.message
        $stage.error = $runError
    }
    Complete-HarnessCliSpecifyRun -Run $Run -Status 'failed' -ExitCode 2 -RunError $runError
}

# The scan stage and, unless -ScanOnly, the context stage of a run (planned stages 'scan'
# and 'context' of $Run.Stages). -Outcome.ok is $true when both succeeded. Otherwise the
# run was completed here: a failed scan is stage_failed, a rejected include list is
# context_invalid (the stage's own guard message), exit 2, later stages skipped. On
# success $Context.ContextFile is runs\<id>\inputs\context.txt and $Context.ContextFiles
# the per-file records (path, sha256, sizeBytes) computed here, not by the scripts.
function Invoke-HarnessCliIncludeStages {
    param(
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)]$Context,
        [AllowNull()][string]$Include = $null,
        [switch]$ScanOnly,
        [Parameter(Mandatory = $true)][hashtable]$Outcome
    )

    $Outcome.ok = $false
    $inputs = Join-Path $Run.RunPath 'inputs'
    [void][System.IO.Directory]::CreateDirectory($inputs)
    $scanFile = Join-Path $inputs 'scan.json'
    $contextPath = Join-Path $inputs 'context.txt'
    # The hook finds the run through the call stack ($Run of this function, dynamic scope), as
    # the hooks of the workflows do; a closure would not see the functions of this file when
    # harness.ps1 dot-sources it inside its own script scope.
    $hook = { param($EventName, $Data) Invoke-HarnessCliSpecifyEvent -Run $Run -EventName $EventName -Data $Data }
    $scripts = $Context.StageScripts

    $state = @{}
    Invoke-HarnessFileStage -Id 'scan' -Script ([string]$scripts['scan']) -Arguments @{ RootPath = [string]$Run.TargetPath; OutputFile = $scanFile } -OutputPath $scanFile -Hook $hook -State $state
    if ($state.hookFailed) { throw ("internal_error: the stage hook failed at " + [string]$state.hookEvent + " of stage 'scan'.") }
    if ($state.status -cne 'succeeded') {
        $detail = [string]$state.message
        if ($state.threw -and $null -ne $state.stageError) { $detail = $detail + ' ' + [string]$state.stageError.Exception.Message }
        Stop-HarnessCliStageRun -Run $Run -StageId 'scan' -Category 'stage_failed' -Message $detail
        return
    }
    if ($ScanOnly) { $Outcome.ok = $true; return }

    # Phase 8 FR-808 item 3: the effective limits of the run's registry, recorded on the
    # stage. build-context.ps1 gets a limit only when it differs from its own default, so a
    # registry without the section makes the same call as before (NFR-802).
    $registry = $null
    if ($Run.ContainsKey('Registry')) { $registry = $Run.Registry }
    $limits = Get-HarnessCliEffectiveLimits -Registry $registry
    $contextStage = Find-HarnessCliStage -Run $Run -Id 'context'
    if ($null -ne $contextStage) { $contextStage['limits'] = $limits }
    $defaultLimits = Get-HarnessCliEffectiveLimits -Registry $null

    # The include list: an empty entry is refused here (the context stage fails without a
    # call); every other rule is a guard of build-context.ps1.
    $entries = @(Get-HarnessCliIncludeEntries -Include $Include)
    $emptyEntries = 0
    foreach ($entry in $entries) { if ([string]::IsNullOrWhiteSpace([string]$entry)) { $emptyEntries++ } }
    if ($emptyEntries -gt 0 -or $entries.Count -eq 0) {
        $message = '-Include has an empty entry: a path is required between commas, and a path cannot contain a comma.'
        Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_begin' -Data @{ id = 'context'; kind = 'deterministic'; agent = $null; attempt = 1 }
        Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_end' -Data @{ id = 'context'; status = 'failed'; exitCode = $null; outputPath = $null; verdict = $null; reason = $message }
        Stop-HarnessCliStageRun -Run $Run -StageId 'context' -Category 'context_invalid' -Message $message
        return
    }

    $contextArguments = @{ ManifestFile = $scanFile; Include = [string[]]$entries; OutputFile = $contextPath }
    if ($limits.context.maxTotalChars -ne $defaultLimits.context.maxTotalChars) { $contextArguments.MaxTotalChars = [int]$limits.context.maxTotalChars }
    if ($limits.context.maxFileBytes -ne $defaultLimits.context.maxFileBytes) { $contextArguments.MaxFileBytes = [int]$limits.context.maxFileBytes }
    $state = @{}
    Invoke-HarnessFileStage -Id 'context' -Script ([string]$scripts['context']) -Arguments $contextArguments -OutputPath $contextPath -Hook $hook -State $state
    if ($state.hookFailed) { throw ("internal_error: the stage hook failed at " + [string]$state.hookEvent + " of stage 'context'.") }
    if ($state.status -cne 'succeeded') {
        $detail = [string]$state.message
        if ($state.threw -and $null -ne $state.stageError) { $detail = [string]$state.stageError.Exception.Message }
        Stop-HarnessCliStageRun -Run $Run -StageId 'context' -Category 'context_invalid' -Message $detail
        return
    }

    $records = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $entries) {
        $relative = ([string]$entry).Replace('\', '/')
        $absolute = Join-Path ([string]$Run.TargetPath) ($relative.Replace('/', '\'))
        $length = (New-Object System.IO.FileInfo($absolute)).Length
        $records.Add([ordered]@{ path = $relative; sha256 = (Get-HarnessFileSha256 -Path $absolute); sizeBytes = [long]$length })
    }
    $Context.ContextFile = $contextPath
    $Context.ContextFiles = @($records.ToArray())
    $Outcome.ok = $true
}

# The run of 'scan' or 'context' after the claim. Fills $Run.ExitCode and $Run.Error.
function Invoke-HarnessCliScanRun {
    param(
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)]$Options,
        [Parameter(Mandatory = $true)]$Context,
        [Parameter(Mandatory = $true)][string]$Command
    )

    $manifest = New-HarnessCliManifest -RunId $Run.RunId -Workflow $Command -HarnessRoot $Run.Root -TargetPath $Run.TargetPath -Warnings @($Run.Warnings)
    $include = $null
    if ($Command -ceq 'context') {
        $include = [string]$Options['Include']
        $manifest.request.include = @(Get-HarnessCliIncludeEntries -Include $include)
    }
    $Run.Manifest = $manifest
    $Run.Stages.Add((New-HarnessCliStage -Id 'scan' -Kind 'deterministic'))
    if ($Command -ceq 'context') { $Run.Stages.Add((New-HarnessCliStage -Id 'context' -Kind 'deterministic')) }
    Save-HarnessCliRun -Run $Run

    # Phase 8 FR-808: 'context' takes its limits from the registry. Without a config file
    # the defaults apply, as before; a config that does not load is registry_invalid.
    if ($Command -ceq 'context' -and [System.IO.File]::Exists((Join-Path (Join-Path $Run.Root '.ai') 'config.json'))) {
        try { $Run.Registry = Get-HarnessCliRegistry -HarnessRoot $Run.Root }
        catch {
            Stop-HarnessCliSpecifyRun -Run $Run -Category 'registry_invalid' -Message (Get-HarnessCliTokenText -Message ([string]$_.Exception.Message) -Token 'registry_invalid')
            return
        }
    }

    $outcome = @{}
    if ($Command -ceq 'context') { Invoke-HarnessCliIncludeStages -Run $Run -Context $Context -Include $include -Outcome $outcome }
    else { Invoke-HarnessCliIncludeStages -Run $Run -Context $Context -ScanOnly -Outcome $outcome }
    if (-not $outcome.ok) { return }

    if ($Command -ceq 'context') {
        $contextPath = [string]$Context.ContextFile
        $text = Read-HarnessTextFile -Path $contextPath
        $Run.Manifest.context = [ordered]@{ file = 'inputs\context.txt'; sha256 = (Get-HarnessFileSha256 -Path $contextPath); chars = [int]$text.Length; files = @($Context.ContextFiles) }
    }
    Complete-HarnessCliSpecifyRun -Run $Run -Status 'succeeded' -ExitCode 0 -RunError $null
}

# The handler of scan and context: the protocol of specify (RUN_ID first, ERROR then
# MANIFEST last, AI_HARNESS_RUN_ID set and restored) around Invoke-HarnessCliScanRun,
# without the artifact lock: the commands write only under runs\<id>\ (RN-11).
function Invoke-HarnessCliScanCommand {
    param($Command, $Options, $Context)

    $root = [string]$Context.HarnessRoot
    $targetPath = [string]$Options['TargetPath']
    $runIdArgument = $null
    if ($Options.Contains('RunId')) { $runIdArgument = [string]$Options['RunId'] }
    $previousRunId = $env:AI_HARNESS_RUN_ID
    $claim = $null
    try { $claim = New-HarnessRunClaim -HarnessRoot $root -RunId $runIdArgument -EnvRunId $previousRunId }
    catch {
        $message = [string]$_.Exception.Message
        if ($message.StartsWith('invalid_arguments:', [System.StringComparison]::Ordinal)) { Write-HarnessCliError -Token 'invalid_arguments' -Text (Get-HarnessCliTokenText -Message $message -Token 'invalid_arguments') }
        else { Write-HarnessCliError -Token 'internal_error' -Text (Get-HarnessCliTokenText -Message $message -Token 'internal_error') }
        $Context.ExitCode = 2
        return
    }
    Write-Output ('RUN_ID: ' + $claim.RunId)

    $scanRun = @{
        Root             = $root
        RunId            = [string]$claim.RunId
        RunPath          = [string]$claim.RunPath
        ManifestPath     = [string]$claim.ManifestPath
        TargetPath       = $targetPath
        Warnings         = @($claim.Warnings)
        Manifest         = $null
        Stages           = (New-Object 'System.Collections.Generic.List[object]')
        Replaced         = (New-Object 'System.Collections.Generic.List[object]')
        Current          = $null
        CurrentTelemetry = $null
        Clock            = $null
        ExternalHook     = $Context.Hook
        ExitCode         = 2
        Error            = $null
        ContextFile      = $null
        ContextSha256    = $null
    }
    try {
        $env:AI_HARNESS_RUN_ID = $claim.RunId
        Invoke-HarnessCliScanRun -Run $scanRun -Options $Options -Context $Context -Command $Command
    }
    catch {
        $internal = New-HarnessCliError -Category 'internal_error' -Message ([string]$_.Exception.Message)
        $scanRun.ExitCode = 2
        $scanRun.Error = $internal
        try { Complete-HarnessCliInternalError -Run $scanRun -Workflow $Command -RunError $internal }
        catch { $scanRun.Error = New-HarnessCliError -Category 'internal_error' -Message ([string]$_.Exception.Message) }
    }
    finally {
        $env:AI_HARNESS_RUN_ID = $previousRunId
    }

    if ($scanRun.ExitCode -ne 0) {
        $category = 'internal_error'
        $text = 'The run failed.'
        if ($null -ne $scanRun.Error) { $category = [string]$scanRun.Error.category; $text = [string]$scanRun.Error.message }
        Write-HarnessCliError -Token $category -Text $text
    }
    Write-Output ('MANIFEST: ' + $claim.ManifestPath)
    $Context.ExitCode = [int]$scanRun.ExitCode
}

function Invoke-HarnessCommandScan { param($Command, $Options, $Context) Invoke-HarnessCliScanCommand -Command $Command -Options $Options -Context $Context }
function Invoke-HarnessCommandContext { param($Command, $Options, $Context) Invoke-HarnessCliScanCommand -Command $Command -Options $Options -Context $Context }

# ---------------------------------------------------------------------------
# Handlers: approve and develop (Phase 5 package C; FR-503, FR-505, FR-506, FR-507,
# NFR-502, NFR-503, D-519)
#
#   approve: spec-validate (validate-spec.ps1 -Mode), then approval-write, which writes
#   <target>\.ai-harness\approvals\<Name>.approval.json (the only target file a Phase 5
#   command writes) and lists it as the artifact 'approval' (root target, trust
#   deterministic-check). The manifest carries request.approval.
#   develop: approval-check (the record, its derived spec file and hash, its binding to a
#   succeeded approve run of this harness), [scan, context with -Include],
#   develop-generate (propose-change.ps1, budget enforced there; the CLI records the
#   per-part breakdown first), proposal-parse (lib\proposal.ps1 on proposal\raw.md,
#   writes proposal.json and files\NN.txt under runs\<id>\proposal\). develop writes
#   nothing in the target. The answer is untrusted text: the console gets counts, codes,
#   line numbers and only the paths of files with no validation error (NFR-503).
#   Both take the artifact lock of the name, as specify, review and revise do.
# ---------------------------------------------------------------------------

$script:HarnessApprovalMaxBytes = 16384

function Get-HarnessCliApprovalDirectory {
    param([Parameter(Mandatory = $true)][string]$TargetPath)
    return (Join-Path (Join-Path $TargetPath '.ai-harness') 'approvals')
}

function Get-HarnessCliApprovalFile {
    param([Parameter(Mandatory = $true)][string]$TargetPath, [Parameter(Mandatory = $true)][string]$Name)
    return (Join-Path (Get-HarnessCliApprovalDirectory -TargetPath $TargetPath) ($Name + '.approval.json'))
}

# FR-505: the spec file of a revision, relative to <target>\.ai-harness (the record's
# specFile), always derived from the name and the revision.
function Get-HarnessCliApprovedSpecRelative {
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][int]$Revision)
    if ($Revision -gt 0) { return ('specs/' + $Name + '.revised-v' + $Revision + '.md') }
    return ('specs/' + $Name + '.md')
}

# FR-505: the artifact folders of approve (and <target>\.ai-harness\approvals) must not be
# reparse points or files. $null when safe, else the text of an invalid_arguments line.
function Test-HarnessCliApprovalDirectory {
    param([Parameter(Mandatory = $true)][string]$TargetPath)

    $unsafe = Test-HarnessCliArtifactDirectory -TargetPath $TargetPath
    if ($null -ne $unsafe) { return $unsafe }
    $directory = Get-HarnessCliApprovalDirectory -TargetPath $TargetPath
    if ([System.IO.Directory]::Exists($directory)) {
        if (Test-HarnessCliReparsePoint -Path $directory) { return '<target>\.ai-harness\approvals is a reparse point (junction or symbolic link).' }
    }
    elseif ([System.IO.File]::Exists($directory)) { return '<target>\.ai-harness\approvals is a file, not a folder.' }
    return $null
}

# The local review verdict of a revision (FR-505): the '## Status' contract of
# review-spec.ps1 in <stem>.review.md; $null when there is no review file or no status.
function Get-HarnessCliLocalReviewVerdict {
    param([Parameter(Mandatory = $true)][string]$SpecPath)

    $reviewPath = $SpecPath.Substring(0, $SpecPath.Length - 3) + '.review.md'
    if (-not [System.IO.File]::Exists($reviewPath)) { return $null }
    try { $text = Read-HarnessTextFile -Path $reviewPath } catch { return $null }
    $match = [regex]::Match($text, '(?im)^##\s+Status\s*\r?\n\s*(PASS|FAIL)\s*$')
    if (-not $match.Success) { return $null }
    return $match.Groups[1].Value.ToUpperInvariant()
}

function Test-HarnessCliJsonInteger {
    param($Value)
    return ($Value -is [int] -or $Value -is [long])
}

# FR-505 "Approval check" (review F-01, F-02; D-519). Reads only <target>\.ai-harness\ and
# runs\<runId>\manifest.json of this harness; the record's specFile is compared, never used
# as a path. Result { ok, message, record, recordSha256, recordRelative, specPath,
# specRelative, specBytes, specSha256 }; message is fixed wording.
# A failed approval check (fixed wording).
function New-HarnessCliApprovalFailure {
    param([Parameter(Mandatory = $true)][string]$Message)
    return [pscustomobject]@{ ok = $false; message = $Message }
}

function Test-HarnessCliApproval {
    param(
        [Parameter(Mandatory = $true)][string]$HarnessRoot,
        [Parameter(Mandatory = $true)][string]$TargetPath,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $leaf = $Name + '.approval.json'
    $directory = Get-HarnessCliApprovalDirectory -TargetPath $TargetPath
    $file = Join-Path $directory $leaf
    $invalid = 'Approval record invalid: <target>\.ai-harness\approvals\' + $leaf

    # (1) exists, at most 16 KB, not a reparse point, JSON with every field of the right type.
    if ([System.IO.Directory]::Exists($directory) -and (Test-HarnessCliReparsePoint -Path $directory)) { return (New-HarnessCliApprovalFailure ($invalid + ': the approvals folder is a reparse point.')) }
    if (-not [System.IO.File]::Exists($file)) {
        return (New-HarnessCliApprovalFailure ('Approval record missing: <target>\.ai-harness\approvals\' + $leaf + " does not exist; the human approves a revision with 'harness approve'."))
    }
    if (Test-HarnessCliReparsePoint -Path $file) { return (New-HarnessCliApprovalFailure ($invalid + ' is a reparse point.')) }
    if ((New-Object System.IO.FileInfo($file)).Length -gt $script:HarnessApprovalMaxBytes) { return (New-HarnessCliApprovalFailure ($invalid + ' is larger than 16 KB.')) }
    $bytes = [System.IO.File]::ReadAllBytes($file)
    $recordSha = Get-HarnessProposalBytesSha256 -Bytes $bytes
    $record = $null
    try {
        $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes)
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        $record = ConvertFrom-Json -InputObject $text -ErrorAction Stop
    }
    catch { return (New-HarnessCliApprovalFailure ($invalid + ' is not valid UTF-8 JSON.')) }
    if ($null -eq $record -or -not ($record -is [System.Management.Automation.PSCustomObject])) { return (New-HarnessCliApprovalFailure ($invalid + ' is not a JSON object.')) }
    foreach ($field in @('schemaVersion', 'name', 'revision', 'specFile', 'specSha256', 'mode', 'approvedBy', 'approvedAtUtc', 'runId', 'localReviewVerdict')) {
        if ($null -eq $record.PSObject.Properties[$field]) { return (New-HarnessCliApprovalFailure ($invalid + ": the field '" + $field + "' is missing.")) }
    }
    $typeOk = (Test-HarnessCliJsonInteger $record.schemaVersion) -and [int]$record.schemaVersion -eq 1 -and
        ($record.name -is [string]) -and (Test-HarnessCliJsonInteger $record.revision) -and
        ($record.specFile -is [string]) -and ($record.specSha256 -is [string]) -and ([string]$record.specSha256 -cmatch '\A[0-9a-f]{64}\z') -and
        ($record.mode -is [string]) -and ($script:HarnessCliModes -ccontains [string]$record.mode) -and
        ($record.approvedBy -is [string]) -and ([string]$record.approvedBy -cmatch '\A[A-Za-z0-9 ._-]{1,64}\z') -and
        ($record.approvedAtUtc -is [string]) -and ($record.runId -is [string]) -and (Test-HarnessRunId -Id ([string]$record.runId)) -and
        (($null -eq $record.localReviewVerdict) -or ([string]$record.localReviewVerdict -ceq 'PASS') -or ([string]$record.localReviewVerdict -ceq 'FAIL'))
    if (-not $typeOk) { return (New-HarnessCliApprovalFailure ($invalid + ': a field has the wrong type or value, or schemaVersion is not 1.')) }

    # (2) the name of -Name, a revision from 0 to 999.
    if (-not [string]::Equals([string]$record.name, $Name, [System.StringComparison]::Ordinal)) { return (New-HarnessCliApprovalFailure ($invalid + ': its name is not the -Name of this run.')) }
    $revision = [long]$record.revision
    if ($revision -lt 0 -or $revision -gt 999) { return (New-HarnessCliApprovalFailure ($invalid + ': its revision is not between 0 and 999.')) }

    # (3) the spec path is derived from -Name and revision; specFile must equal it.
    $specRelative = Get-HarnessCliApprovedSpecRelative -Name $Name -Revision ([int]$revision)
    if (-not [string]::Equals([string]$record.specFile, $specRelative, [System.StringComparison]::Ordinal)) {
        return (New-HarnessCliApprovalFailure ($invalid + ': its specFile is not the file derived from the name and the revision (' + $specRelative + ').'))
    }
    $specPath = Join-Path (Get-HarnessCliSpecDirectory -TargetPath $TargetPath) ($specRelative.Substring(6))

    # (4) the derived file exists, is not a reparse point, and has the approved hash.
    if (-not [System.IO.File]::Exists($specPath)) { return (New-HarnessCliApprovalFailure ('Approval stale: the approved file ' + $specRelative + " no longer exists; run 'harness approve' again.")) }
    if (Test-HarnessCliReparsePoint -Path $specPath) { return (New-HarnessCliApprovalFailure ($invalid + ': the approved file ' + $specRelative + ' is a reparse point.')) }
    $specBytes = [System.IO.File]::ReadAllBytes($specPath)
    $specSha = Get-HarnessProposalBytesSha256 -Bytes $specBytes
    if (-not [string]::Equals($specSha, [string]$record.specSha256, [System.StringComparison]::Ordinal)) {
        return (New-HarnessCliApprovalFailure ('Approval stale: ' + $specRelative + " changed after it was approved (SHA-256 differs); review it and run 'harness approve' again."))
    }

    # (5) binding (OQ-519): a succeeded approve run of this harness wrote exactly these bytes.
    $unbound = "Approval not bound: no succeeded 'harness approve' run of this harness wrote this record (copied with the target, edited, or approved from another checkout); run 'harness approve -Overwrite'."
    $manifestPath = Get-HarnessManifestPath -HarnessRoot $HarnessRoot -RunId ([string]$record.runId)
    $read = Read-HarnessCliRunManifest -ManifestPath $manifestPath
    if (-not $read.ok) { return (New-HarnessCliApprovalFailure $unbound) }
    $bound = $read.manifest
    $boundOk = $false
    try {
        $canonicalTarget = [System.IO.Path]::GetFullPath($TargetPath).TrimEnd([char]'\')
        $boundTarget = $null
        if (-not [string]::IsNullOrEmpty([string]$bound.target.root)) { $boundTarget = [System.IO.Path]::GetFullPath([string]$bound.target.root).TrimEnd([char]'\') }
        $approval = $null
        if ($null -ne $bound.request.PSObject.Properties['approval']) { $approval = $bound.request.approval }
        $artifactOk = $false
        foreach ($artifact in @($bound.artifacts)) {
            if (([string]$artifact.role) -ceq 'approval' -and ([string]$artifact.sha256) -ceq $recordSha) { $artifactOk = $true }
        }
        $boundOk = (([string]$bound.workflow) -ceq 'approve') -and (([string]$bound.status) -ceq 'succeeded') -and
            ($null -ne $boundTarget) -and [string]::Equals($boundTarget, $canonicalTarget, [System.StringComparison]::OrdinalIgnoreCase) -and
            ([string]::Equals([string]$bound.request.name, $Name, [System.StringComparison]::Ordinal)) -and
            ($null -ne $approval) -and (Test-HarnessCliJsonInteger $approval.specRevision) -and ([long]$approval.specRevision -eq $revision) -and
            (([string]$approval.specSha256) -ceq [string]$record.specSha256) -and $artifactOk
    }
    catch { $boundOk = $false }
    if (-not $boundOk) { return (New-HarnessCliApprovalFailure $unbound) }

    return [pscustomobject]@{
        ok             = $true
        message        = $null
        record         = $record
        recordSha256   = $recordSha
        recordRelative = ('.ai-harness\approvals\' + $leaf)
        specPath       = $specPath
        specRelative   = $specRelative
        specBytes      = $specBytes
        specSha256     = $specSha
    }
}

# FR-505: true when a revision newer than -Revision of the name exists in the specs folder.
function Test-HarnessCliNewerRevision {
    param([Parameter(Mandatory = $true)][string]$TargetPath, [Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][int]$Revision)

    foreach ($file in @(Get-HarnessCliSpecFamily -SpecDirectory (Get-HarnessCliSpecDirectory -TargetPath $TargetPath) -Name $Name)) {
        $match = [regex]::Match([System.IO.Path]::GetFileName($file), '\.revised-v([0-9]{1,9})\.md\z', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($match.Success -and [long]$match.Groups[1].Value -gt $Revision) { return $true }
    }
    return $false
}

# ---------- approve ----------

function Invoke-HarnessCliApproveRun {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$Options, [Parameter(Mandatory = $true)]$Context)

    $name = [string]$Options['Name']
    $revision = [int]$Options['Revision']
    $mode = [string]$Options['Mode']
    $specPath = @(Get-HarnessCliSpecInputs -Command 'review' -TargetPath $Run.TargetPath -Name $name -Revision $revision)[0]
    $specRelative = Get-HarnessCliApprovedSpecRelative -Name $name -Revision $revision
    $recordPath = Get-HarnessCliApprovalFile -TargetPath $Run.TargetPath -Name $name
    $recordRelative = '.ai-harness\approvals\' + $name + '.approval.json'

    $manifest = New-HarnessCliManifest -RunId $Run.RunId -Workflow 'approve' -HarnessRoot $Run.Root -TargetPath $Run.TargetPath -Warnings @($Run.Warnings)
    $manifest.request = [ordered]@{
        name         = $name
        mode         = $mode
        maxRevisions = $null
        taskSha256   = $null
        taskFile     = $null
        include      = @()
        revision     = $revision
        overrides    = [ordered]@{ model = $null; profile = $null }
        approval     = $null
    }
    $Run.Manifest = $manifest
    $Run.Stages.Add((New-HarnessCliStage -Id 'spec-validate' -Kind 'deterministic'))
    $Run.Stages.Add((New-HarnessCliStage -Id 'approval-write' -Kind 'deterministic'))
    Save-HarnessCliRun -Run $Run

    $Run.ArtifactLock = Enter-HarnessArtifactLock -TargetPath $Run.TargetPath -Name $name
    if (-not $Run.ArtifactLock.Acquired) {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'artifact_in_use' -Message (Get-HarnessArtifactLockMessage -State $Run.ArtifactLock -Name $name)
        return
    }
    if (-not [System.IO.File]::Exists($specPath)) {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'invalid_arguments' -Message ("The revision file '" + [System.IO.Path]::GetFileName($specPath) + "' does not exist in the target's .ai-harness\specs folder.")
        return
    }
    # FR-319 pattern: an existing record is refused before any stage; with -Overwrite it is
    # moved only after the validation passed (a failed validation writes nothing).
    if ([System.IO.File]::Exists($recordPath) -and -not $Options.Contains('Overwrite')) {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'artifact_exists' -Message ("The approval record '" + $name + ".approval.json' already exists in <target>\.ai-harness\approvals; use -Overwrite to replace it.")
        return
    }

    $hook = { param($EventName, $Data) Invoke-HarnessCliSpecifyEvent -Run $harnessSpecifyRun -EventName $EventName -Data $Data }
    $result = @{}
    Invoke-ApproveValidateWorkflow -ValidatorScript ([string]$Context.StageScripts['validator']) -SpecFile $specPath -Mode $mode -Hook $hook -Result $result
    if (([string]$result.outcome) -cne 'passed') {
        Complete-HarnessCliWorkflowOutcome -Run $Run -Result $result
        return
    }

    Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_begin' -Data @{ id = 'approval-write'; kind = 'deterministic'; agent = $null; attempt = 1 }
    $unsafe = Test-HarnessCliApprovalDirectory -TargetPath $Run.TargetPath
    if ($null -ne $unsafe) {
        Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_end' -Data @{ id = 'approval-write'; status = 'failed'; exitCode = $null; outputPath = $null; verdict = $null; reason = $unsafe }
        Stop-HarnessCliStageRun -Run $Run -StageId 'approval-write' -Category 'invalid_arguments' -Message $unsafe
        return
    }
    $specSha = Get-HarnessProposalBytesSha256 -Bytes ([System.IO.File]::ReadAllBytes($specPath))
    $verdict = Get-HarnessCliLocalReviewVerdict -SpecPath $specPath
    if ([System.IO.File]::Exists($recordPath)) {
        $listMoved = { param($moved) $Run.Replaced.Add([ordered]@{ role = 'replaced'; root = 'run'; path = ('replaced\' + $moved.name); sha256 = [string]$moved.sha256; trust = 'untrusted-draft' }) }.GetNewClosure()
        [void](Move-HarnessCliSpecFamily -Files @($recordPath) -Destination (Join-Path $Run.RunPath 'replaced') -OnMoved $listMoved)
        Save-HarnessCliRun -Run $Run
    }
    [void][System.IO.Directory]::CreateDirectory((Get-HarnessCliApprovalDirectory -TargetPath $Run.TargetPath))
    $record = [ordered]@{
        schemaVersion      = 1
        name               = $name
        revision           = $revision
        specFile           = $specRelative
        specSha256         = $specSha
        mode               = $mode
        approvedBy         = [string]$Options['ApprovedBy']
        approvedAtUtc      = (Get-HarnessUtcTimestamp)
        runId              = $Run.RunId
        localReviewVerdict = $verdict
    }
    # The atomic write of the manifest (temporary file in the same folder, then a move).
    Write-HarnessManifest -Path $recordPath -Manifest $record
    $recordSha = Get-HarnessFileSha256 -Path $recordPath
    $Run.Extra.Add([ordered]@{ role = 'approval'; root = 'target'; path = $recordRelative; sha256 = $recordSha; trust = 'deterministic-check' })
    $manifest.request.approval = [ordered]@{ file = $recordRelative; sha256 = $recordSha; specFile = $specRelative; specRevision = $revision; specSha256 = $specSha; mode = $mode }
    $verdictText = 'none'
    if ($null -ne $verdict) { $verdictText = $verdict }
    if ($verdict -ceq 'FAIL') { Add-HarnessCliStageWarning -Stage $Run.Current -Codes @('approved_with_local_fail') }
    Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_end' -Data @{ id = 'approval-write'; status = 'succeeded'; exitCode = $null; outputPath = $null; verdict = $null; reason = ('approval record written for revision ' + $revision + ' (local review verdict: ' + $verdictText + ')') }
    Complete-HarnessCliSpecifyRun -Run $Run -Status 'succeeded' -ExitCode 0 -RunError $null
}

# ---------- develop ----------

# FR-506 (review F-06): the budget of the developer call, computed in process with the
# same builder and inputs as propose-change.ps1 (pure: no request, no telemetry). Returns
# the stage budget { contextWindow, estimatedPromptTokens, withinBudget, estTokens,
# reservedOutputTokens, margin, available, parts[] {name, chars, estTokens} } or $null
# when an input cannot be read (the stage script then reports it). The CLI never refuses
# on it: the engine's refusal in the stage script is the only one.
function Get-HarnessCliDevelopBudget {
    param(
        [Parameter(Mandatory = $true)][string]$HarnessRoot,
        [Parameter(Mandatory = $true)]$Registry,
        [Parameter(Mandatory = $true)]$Execution,
        [Parameter(Mandatory = $true)][string]$TaskText,
        [Parameter(Mandatory = $true)][string]$SpecFile,
        [AllowNull()][string]$ContextFile = $null
    )

    try {
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        $arguments = @{
            ProjectInstructions = [System.IO.File]::ReadAllText((Join-Path $HarnessRoot 'AGENTS.md'), $utf8)
            AgentContract       = [System.IO.File]::ReadAllText((Join-Path $HarnessRoot '.ai\rules\agent-contract.md'), $utf8)
            AgentInstructions   = [System.IO.File]::ReadAllText((Join-Path $HarnessRoot '.ai\agents\developer.md'), $utf8)
            Specification       = [System.IO.File]::ReadAllText($SpecFile, $utf8)
            Task                = $TaskText
        }
        if (-not [string]::IsNullOrEmpty($ContextFile)) { $arguments.RepositoryContext = [System.IO.File]::ReadAllText($ContextFile, $utf8) }
        $built = New-DeveloperProposalPrompt @arguments
        $check = Test-AgentContextBudget -Execution $Execution -Registry $Registry -System $built.system -Prompt $built.prompt -Parts $built.parts
    }
    catch { return $null }

    $charsPerToken = [decimal]$Registry.defaults.charsPerToken
    $order = New-Object 'System.Collections.Generic.List[string]'
    $chars = @{}
    foreach ($section in @($check.sections)) {
        $partName = [string]$section.name
        if (-not $chars.ContainsKey($partName)) { $order.Add($partName); $chars[$partName] = [long]0 }
        $chars[$partName] = [long]$chars[$partName] + [long]$section.chars
    }
    $rows = New-Object 'System.Collections.Generic.List[object]'
    foreach ($partName in $order) {
        $rows.Add([ordered]@{ name = $partName; chars = [long]$chars[$partName]; estTokens = [long][math]::Ceiling([decimal]$chars[$partName] / $charsPerToken) })
    }
    $within = $null
    if (([string]$check.status) -ceq 'ok') { $within = $true } elseif (([string]$check.status) -ceq 'exceeded') { $within = $false }
    return [ordered]@{
        contextWindow         = $check.contextWindow
        estimatedPromptTokens = $null
        withinBudget          = $within
        estTokens             = $check.estTokens
        reservedOutputTokens  = $check.reserved
        margin                = $check.margin
        available             = $check.available
        parts                 = @($rows.ToArray())
    }
}

# The stage budget after the call: the CLI breakdown with the telemetry values of the
# record (contextWindow, estimatedPromptTokens, withinBudget); a call refused by the
# budget (engine category context_budget_exceeded) is never within the budget.
function Merge-HarnessCliStageBudget {
    param([Parameter(Mandatory = $true)]$Breakdown, [Parameter(Mandatory = $true)]$Telemetry)

    $merged = [ordered]@{}
    foreach ($key in @($Breakdown.Keys)) { $merged[$key] = $Breakdown[$key] }
    if ($null -ne $Telemetry.budget) {
        $merged.contextWindow = $Telemetry.budget.contextWindow
        $merged.estimatedPromptTokens = $Telemetry.budget.estimatedPromptTokens
        $merged.withinBudget = $Telemetry.budget.withinBudget
    }
    if (([string]$Telemetry.engineCategory) -ceq 'context_budget_exceeded') { $merged.withinBudget = $false }
    return $merged
}

# NFR-503: a proposed path reaches the console only when its file has no validation error:
# printable ASCII (the sanitized text equals it), rule 1 passes, an action was derived,
# and no validation error names it.
function Test-HarnessCliProposalPathShown {
    param($File, $ValidationErrors)

    $path = [string]$File.path
    if ([string]::IsNullOrEmpty($path) -or [string]::IsNullOrEmpty([string]$File.action)) { return $false }
    if ((ConvertTo-HarnessProposalSafeText -Text $path) -cne $path) { return $false }
    if ($null -ne (Test-HarnessProposalPathForm -Path $path)) { return $false }
    foreach ($validationError in @($ValidationErrors)) {
        if ($null -ne $validationError.path -and [string]::Equals([string]$validationError.path, $path, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    return $true
}

# The console summary of a proposal (Write-Host, never the success stream): counts, codes,
# line numbers, and the paths of the files Test-HarnessCliProposalPathShown allows.
function Write-HarnessCliProposalSummary {
    param([Parameter(Mandatory = $true)]$Document)

    Write-Host ''
    Write-Host ('Proposal: ' + [string]$Document.status + ' (untrusted draft): ' + @($Document.files).Count + ' files, ' + @($Document.changes).Count + ' changes, ' + @($Document.openQuestions).Count + ' open questions, ' + @($Document.parseErrors).Count + ' parse errors, ' + @($Document.validationErrors).Count + ' validation errors')
    foreach ($parseError in @($Document.parseErrors)) {
        $line = 'Parse error: ' + (Format-HarnessCliText -Text ([string]$parseError.code) -MaxLength 60)
        if ($null -ne $parseError.line) { $line = $line + ' at line ' + [string][long]$parseError.line }
        Write-Host $line
    }
    foreach ($validationError in @($Document.validationErrors)) { Write-Host ('Validation error: ' + (Format-HarnessCliText -Text ([string]$validationError.code) -MaxLength 60)) }
    $seen = New-Object 'System.Collections.Generic.List[string]'
    foreach ($warning in @($Document.warnings)) {
        $code = Format-HarnessCliText -Text ([string]$warning.code) -MaxLength 60
        if (-not $seen.Contains($code)) { $seen.Add($code); Write-Host ('Warning: ' + $code) }
    }
    foreach ($file in @($Document.files)) {
        $number = ([int]$file.index).ToString('00', [System.Globalization.CultureInfo]::InvariantCulture)
        if (Test-HarnessCliProposalPathShown -File $file -ValidationErrors $Document.validationErrors) { Write-Host ('File ' + $number + ': ' + [string]$file.path + ' (' + [string]$file.action + ')') }
        else { Write-Host ('File ' + $number + ': path not shown (it has a validation error)') }
    }
}

# FR-501, FR-502, FR-507 and the outcome table of FR-503 (stage proposal-parse).
function Invoke-HarnessCliProposalParse {
    param(
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)]$Approval,
        [Parameter(Mandatory = $true)]$Execution,
        [Parameter(Mandatory = $true)][string]$Name
    )

    Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_begin' -Data @{ id = 'proposal-parse'; kind = 'deterministic'; agent = $null; attempt = 1 }
    # Phase 8 FR-808 item 3: the effective limits, recorded on the stage; the parse uses the
    # proposal limits.
    $limits = Get-HarnessCliEffectiveLimits -Registry $Run.Registry
    $Run.Current['limits'] = $limits
    $proposalDirectory = Join-Path $Run.RunPath 'proposal'
    $rawPath = Join-Path $proposalDirectory 'raw.md'
    $generate = Find-HarnessCliStage -Run $Run -Id 'develop-generate'
    $producedBy = Get-HarnessCliProducedBy -Stage $generate
    $Run.Extra.Add([ordered]@{ role = 'proposal-raw'; root = 'run'; path = 'proposal\raw.md'; sha256 = (Get-HarnessFileSha256 -Path $rawPath); trust = 'untrusted-draft'; producedBy = $producedBy })

    # Phase 7 package B (FR-708, F-04): a chain run parsed every step into proposal\step<k>\;
    # the kept step's files are copied into proposal\, the only folder proposal check reads.
    $keptStep = $null
    if ($null -ne $generate -and $null -ne $generate.escalation -and $null -ne $Run.StepDocuments -and @($generate.escalation.steps).Count -gt 0) {
        $keptNumber = [int](@($generate.escalation.steps)[-1].step)
        if ($Run.StepDocuments.ContainsKey($keptNumber)) { $keptStep = $Run.StepDocuments[$keptNumber] }
    }
    if ($null -ne $keptStep) {
        $document = $keptStep.Document
        [System.IO.File]::Copy((Join-Path $keptStep.Directory 'proposal.json'), (Join-Path $proposalDirectory 'proposal.json'), $true)
        $keptFiles = Join-Path $keptStep.Directory 'files'
        if ([System.IO.Directory]::Exists($keptFiles)) {
            $filesDirectory = Join-Path $proposalDirectory 'files'
            [void][System.IO.Directory]::CreateDirectory($filesDirectory)
            foreach ($keptFile in [System.IO.Directory]::GetFiles($keptFiles)) { [System.IO.File]::Copy($keptFile, (Join-Path $filesDirectory ([System.IO.Path]::GetFileName($keptFile))), $true) }
        }
        $written = [pscustomobject]@{ sha256 = (Get-HarnessFileSha256 -Path (Join-Path $proposalDirectory 'proposal.json')) }
    }
    else {
    $truncated = ($null -ne $generate -and @($generate.warnings) -ccontains 'output_truncated')
    $rawText = [System.IO.File]::ReadAllText($rawPath, (New-Object System.Text.UTF8Encoding($false)))
    $proposal = ConvertFrom-HarnessProposalText -Text $rawText -OutputTruncated:$truncated -Limits (Get-HarnessCliProposalLimits -Limits $limits)
    $contextFiles = @()
    if ($null -ne $Run.Manifest.context) { $contextFiles = @($Run.Manifest.context.files) }
    [void](Test-HarnessProposal -Proposal $proposal -TargetRoot $Run.TargetPath -ContextFiles $contextFiles)

    $profileName = [string]$Execution.profile
    $model = [string]$Execution.model
    if ($null -ne $generate -and $null -ne $generate.resolution) {
        if (-not [string]::IsNullOrEmpty([string]$generate.resolution.profile)) { $profileName = [string]$generate.resolution.profile }
        if (-not [string]::IsNullOrEmpty([string]$generate.resolution.model)) { $model = [string]$generate.resolution.model }
    }
    $spec = [pscustomobject]@{ name = $Name; revision = [int]$Approval.record.revision; file = $Approval.specRelative; sha256 = $Approval.specSha256 }
    $modelInfo = [pscustomobject]@{ agent = 'developer'; profile = $profileName; model = $model }
    $contextSha = $null
    if (-not [string]::IsNullOrEmpty([string]$Run.ContextSha256)) { $contextSha = [string]$Run.ContextSha256 }
    $document = New-HarnessProposalDocument -Proposal $proposal -RunId $Run.RunId -Spec $spec -ContextSha256 $contextSha -Model $modelInfo
    # FR-710: what produced the proposal; trust stays untrusted-draft whatever it is.
    $document.producedBy = $producedBy
    $written = Write-HarnessProposalArtifacts -Document $document -OutputDirectory $proposalDirectory
    }
    $Run.Extra.Add([ordered]@{ role = 'proposal'; root = 'run'; path = 'proposal\proposal.json'; sha256 = [string]$written.sha256; trust = 'untrusted-draft'; producedBy = $producedBy })

    $status = [string]$document.status
    $parseCount = @($document.parseErrors).Count
    $validationCount = @($document.validationErrors).Count
    $questionCount = @($document.openQuestions).Count
    $Run.Manifest.proposal = [ordered]@{
        status           = $status
        file             = 'proposal\proposal.json'
        sha256           = [string]$written.sha256
        files            = @($document.files).Count
        changes          = @($document.changes).Count
        openQuestions    = $questionCount
        parseErrors      = $parseCount
        validationErrors = $validationCount
    }
    Write-HarnessCliProposalSummary -Document $document

    $reason = 'proposal ' + $status + ': ' + @($document.files).Count + ' files, ' + @($document.changes).Count + ' changes, ' + $questionCount + ' open questions, ' + $parseCount + ' parse errors, ' + $validationCount + ' validation errors'
    $stageStatus = 'succeeded'
    if ($status -ceq 'invalid') { $stageStatus = 'failed' }
    Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_end' -Data @{ id = 'proposal-parse'; status = $stageStatus; exitCode = $null; outputPath = $null; verdict = $null; reason = $reason }
    $stage = Find-HarnessCliStage -Run $Run -Id 'proposal-parse'
    # Phase 8 FR-810: the dependency and build flags also go to the manifest (stage and
    # top-level warnings); the status stays what the parse and validation decided.
    $flagCodes = New-Object 'System.Collections.Generic.List[string]'
    foreach ($flagCode in @('dependency_file_changed', 'build_config_changed')) {
        foreach ($proposalWarning in @($document.warnings)) {
            if (([string]$proposalWarning.code) -ceq $flagCode) { $flagCodes.Add($flagCode); break }
        }
    }
    if ($flagCodes.Count -gt 0) { Add-HarnessCliStageWarning -Stage $stage -Codes @($flagCodes.ToArray()) }

    # The outcome table (OQ-510) and the fixed ERROR wording (review F-09): codes and
    # counts only, never a path or other model text.
    if ($status -ceq 'invalid') {
        $category = 'validation_failed'
        $first = $null
        $firstLine = $null
        if ($parseCount -gt 0) {
            $category = 'invalid_output_format'
            $first = [string]@($document.parseErrors)[0].code
            $firstLine = @($document.parseErrors)[0].line
        }
        else { $first = [string]@($document.validationErrors)[0].code }
        $message = 'proposal invalid with ' + $parseCount + ' parse errors and ' + $validationCount + ' validation errors; first: ' + $first
        if ($null -ne $firstLine) { $message = $message + ' at line ' + [string][long]$firstLine }
        $message = $message + (Get-HarnessCliStepsTriedText -Run $Run)
        $runError = New-HarnessCliError -Category $category -Message $message
        $stage.error = $runError
        Complete-HarnessCliSpecifyRun -Run $Run -Status 'failed' -ExitCode 1 -RunError $runError
        return
    }
    if ($status -ceq 'needs_input') {
        $runError = New-HarnessCliError -Category 'needs_human_input' -Message ('proposal needs_input with ' + $questionCount + ' open questions; the files are stored for review.')
        Complete-HarnessCliSpecifyRun -Run $Run -Status 'needs_input' -ExitCode 3 -RunError $runError
        return
    }
    Complete-HarnessCliSpecifyRun -Run $Run -Status 'succeeded' -ExitCode 0 -RunError $null
}

function Invoke-HarnessCliDevelopRun {
    param(
        [Parameter(Mandatory = $true)]$Run,
        [Parameter(Mandatory = $true)]$Options,
        [Parameter(Mandatory = $true)]$Context,
        [Parameter(Mandatory = $true)][string]$TaskText,
        [AllowNull()][string]$TaskFile = $null
    )

    $root = $Run.Root
    $name = [string]$Options['Name']

    # NFR-305 / O-14: the task text is written here and nowhere else by the CLI.
    $inputs = Join-Path $Run.RunPath 'inputs'
    [void][System.IO.Directory]::CreateDirectory($inputs)
    $taskPath = Join-Path $inputs 'task.md'
    [System.IO.File]::WriteAllText($taskPath, $TaskText, (New-Object System.Text.UTF8Encoding($false)))

    $manifest = New-HarnessCliManifest -RunId $Run.RunId -Workflow 'develop' -HarnessRoot $root -TargetPath $Run.TargetPath -Warnings @($Run.Warnings)
    $modelOverride = $null
    $profileOverride = $null
    if ($Options.Contains('Model')) { $modelOverride = [string]$Options['Model'] }
    if ($Options.Contains('Profile')) { $profileOverride = [string]$Options['Profile'] }
    $taskFileValue = $null
    if (-not [string]::IsNullOrEmpty($TaskFile)) { $taskFileValue = $TaskFile }
    $manifest.request = [ordered]@{
        name         = $name
        mode         = $null
        maxRevisions = $null
        taskSha256   = (Get-HarnessFileSha256 -Path $taskPath)
        taskFile     = $taskFileValue
        include      = @()
        revision     = $null
        overrides    = [ordered]@{ model = $modelOverride; profile = $profileOverride }
        approval     = $null
    }
    $Run.Manifest = $manifest
    $Run.Stages.Add((New-HarnessCliStage -Id 'approval-check' -Kind 'deterministic'))
    if ($Options.Contains('Include')) {
        $manifest.request.include = @(Get-HarnessCliIncludeEntries -Include ([string]$Options['Include']))
        $Run.Stages.Add((New-HarnessCliStage -Id 'scan' -Kind 'deterministic'))
        $Run.Stages.Add((New-HarnessCliStage -Id 'context' -Kind 'deterministic'))
    }
    $Run.Stages.Add((New-HarnessCliStage -Id 'develop-generate' -Kind 'agent' -Agent 'developer'))
    $Run.Stages.Add((New-HarnessCliStage -Id 'proposal-parse' -Kind 'deterministic'))
    Add-HarnessCliConcurrentWarning -Run $Run -Manifest $manifest
    Save-HarnessCliRun -Run $Run

    # OQ-514: the artifact lock of the name, so approve -Overwrite cannot change the spec
    # under this run.
    $Run.ArtifactLock = Enter-HarnessArtifactLock -TargetPath $Run.TargetPath -Name $name
    if (-not $Run.ArtifactLock.Acquired) {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'artifact_in_use' -Message (Get-HarnessArtifactLockMessage -State $Run.ArtifactLock -Name $name)
        return
    }

    # Checked before the first stage (FR-308): the registry, the resolution of the
    # developer agent (an unknown -Profile included), its agent file.
    $registry = $null
    $execution = $null
    try {
        $registry = Get-HarnessCliRegistry -HarnessRoot $root
        $resolveArguments = @{ Agent = 'developer'; Registry = $registry }
        if ($null -ne $modelOverride) { $resolveArguments.Model = $modelOverride }
        if ($null -ne $profileOverride) { $resolveArguments.Profile = $profileOverride }
        $execution = Resolve-HarnessExecution @resolveArguments
    }
    catch {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'registry_invalid' -Message (Get-HarnessCliTokenText -Message ([string]$_.Exception.Message) -Token 'registry_invalid')
        return
    }
    if (-not [System.IO.File]::Exists((Join-Path (Join-Path (Join-Path $root '.ai') 'agents') 'developer.md'))) {
        Stop-HarnessCliSpecifyRun -Run $Run -Category 'agent_not_found' -Message 'The agent file .ai\agents\developer.md does not exist.'
        return
    }
    # Phase 7 package B (FR-707): the chain and overrides of the developer agent.
    if (-not (Initialize-HarnessCliEscalation -Run $Run -Registry $registry -Agents @('developer') -Options $Options)) { return }

    # approval-check (FR-505): missing, invalid, stale or unbound is needs_input, exit 3.
    Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_begin' -Data @{ id = 'approval-check'; kind = 'deterministic'; agent = $null; attempt = 1 }
    $approval = Test-HarnessCliApproval -HarnessRoot $root -TargetPath $Run.TargetPath -Name $name
    if (-not $approval.ok) {
        Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_end' -Data @{ id = 'approval-check'; status = 'failed'; exitCode = $null; outputPath = $null; verdict = $null; reason = $approval.message }
        $runError = New-HarnessCliError -Category 'needs_human_input' -Message $approval.message
        (Find-HarnessCliStage -Run $Run -Id 'approval-check').error = $runError
        Complete-HarnessCliSpecifyRun -Run $Run -Status 'needs_input' -ExitCode 3 -RunError $runError
        return
    }
    $specCopy = Join-Path $inputs 'spec.md'
    [System.IO.File]::WriteAllBytes($specCopy, [byte[]]$approval.specBytes)
    $revision = [int]$approval.record.revision
    $manifest.request.revision = $revision
    $manifest.request.mode = [string]$approval.record.mode
    $manifest.request.approval = [ordered]@{
        file         = $approval.recordRelative
        sha256       = $approval.recordSha256
        specFile     = $approval.specRelative
        specRevision = $revision
        specSha256   = $approval.specSha256
        mode         = [string]$approval.record.mode
    }
    if (Test-HarnessCliNewerRevision -TargetPath $Run.TargetPath -Name $name -Revision $revision) { Add-HarnessCliStageWarning -Stage $Run.Current -Codes @('newer_revision_exists') }
    Invoke-HarnessCliSpecifyEvent -Run $Run -EventName 'stage_end' -Data @{ id = 'approval-check'; status = 'succeeded'; exitCode = $null; outputPath = $null; verdict = $null; reason = ('revision ' + $revision + ' approved; hash and binding checked') }

    # FR-313: with -Include the scan and context stages, exactly as specify.
    if ($Options.Contains('Include')) {
        $includeOutcome = @{}
        Invoke-HarnessCliIncludeStages -Run $Run -Context $Context -Include ([string]$Options['Include']) -Outcome $includeOutcome
        if (-not $includeOutcome.ok) { return }
    }
    if (-not (Initialize-HarnessCliRunContext -Run $Run -Context $Context)) { return }

    # FR-506 (F-06): the per-part breakdown, recorded on the stage when it begins.
    $contextArgument = $null
    if (-not [string]::IsNullOrEmpty([string]$Run.ContextFile)) { $contextArgument = [string]$Run.ContextFile }
    $Run.StageBudget = @{ 'develop-generate' = (Get-HarnessCliDevelopBudget -HarnessRoot $root -Registry $registry -Execution $execution -TaskText $TaskText -SpecFile $specCopy -ContextFile $contextArgument) }

    $proposalDirectory = Join-Path $Run.RunPath 'proposal'
    [void][System.IO.Directory]::CreateDirectory($proposalDirectory)
    $hook = { param($EventName, $Data) Invoke-HarnessCliSpecifyEvent -Run $harnessSpecifyRun -EventName $EventName -Data $Data }
    $result = @{}
    $workflowArguments = @{
        DeveloperScript = [string]$Context.StageScripts['developer']
        SpecFile        = $specCopy
        OutputFile      = (Join-Path $proposalDirectory 'raw.md')
        Task            = $TaskText
        Hook            = $hook
        Result          = $result
    }
    if ($null -ne $modelOverride) { $workflowArguments.Model = $modelOverride }
    if ($null -ne $profileOverride) { $workflowArguments.Profile = $profileOverride }
    if ($null -ne $contextArgument) { $workflowArguments.ContextFile = $contextArgument }
    # Phase 7 package B (FR-708, F-04): a chain parses each step into proposal\step<k>\.
    if ($null -ne $Run.Escalation) {
        $developerPlan = $Run.Escalation.Agents['developer']
        if ($null -ne $developerPlan -and $developerPlan.Chain) {
            $contextSha = $null
            if (-not [string]::IsNullOrEmpty([string]$Run.ContextSha256)) { $contextSha = [string]$Run.ContextSha256 }
            $Run.ProposalInfo = @{
                Spec          = [pscustomobject]@{ name = $name; revision = [int]$approval.record.revision; file = $approval.specRelative; sha256 = $approval.specSha256 }
                ContextSha256 = $contextSha
            }
            $developerPlan.Check = { param($Step, $OutputPath) Invoke-HarnessCliProposalStepCheck -Run $harnessSpecifyRun -Step $Step -OutputPath $OutputPath }
        }
        $workflowArguments.Escalation = $Run.Escalation
    }
    Invoke-DevelopWorkflow @workflowArguments
    if (([string]$result.outcome) -cne 'passed') {
        Complete-HarnessCliWorkflowOutcome -Run $Run -Result $result
        return
    }

    Invoke-HarnessCliProposalParse -Run $Run -Approval $approval -Execution $execution -Name $name
}

# The handler of approve and develop: the protocol of specify (RUN_ID first, ERROR then
# MANIFEST last, AI_HARNESS_RUN_ID set and restored, the lock released in the finally).
function Invoke-HarnessCliPhase5Command {
    param($Command, $Options, $Context)

    $root = [string]$Context.HarnessRoot
    $targetPath = [string]$Options['TargetPath']

    # Before the claim: one ERROR line, exit 2, nothing written (FR-308, FR-505).
    $unsafe = $null
    if ($Command -ceq 'approve') { $unsafe = Test-HarnessCliApprovalDirectory -TargetPath $targetPath }
    else { $unsafe = Test-HarnessCliArtifactDirectory -TargetPath $targetPath }
    if ($null -ne $unsafe) {
        Write-HarnessCliError -Token 'invalid_arguments' -Text $unsafe
        $Context.ExitCode = 2
        return
    }
    $taskFile = $null
    $taskText = $null
    if ($Command -ceq 'develop') {
        if ($Options.Contains('TaskFile')) {
            $taskFile = [string]$Options['TaskFile']
            try { $taskText = Read-HarnessTextFile -Path $taskFile }
            catch { Write-HarnessCliError -Token 'invalid_arguments' -Text '-TaskFile cannot be read.'; $Context.ExitCode = 2; return }
            if ([string]::IsNullOrWhiteSpace($taskText)) { Write-HarnessCliError -Token 'invalid_arguments' -Text '-TaskFile is empty.'; $Context.ExitCode = 2; return }
        }
        else { $taskText = [string]$Options['Task'] }
    }

    $runIdArgument = $null
    if ($Options.Contains('RunId')) { $runIdArgument = [string]$Options['RunId'] }
    $previousRunId = $env:AI_HARNESS_RUN_ID
    $claim = $null
    try { $claim = New-HarnessRunClaim -HarnessRoot $root -RunId $runIdArgument -EnvRunId $previousRunId }
    catch {
        $message = [string]$_.Exception.Message
        if ($message.StartsWith('invalid_arguments:', [System.StringComparison]::Ordinal)) { Write-HarnessCliError -Token 'invalid_arguments' -Text (Get-HarnessCliTokenText -Message $message -Token 'invalid_arguments') }
        else { Write-HarnessCliError -Token 'internal_error' -Text (Get-HarnessCliTokenText -Message $message -Token 'internal_error') }
        $Context.ExitCode = 2
        return
    }
    Write-Output ('RUN_ID: ' + $claim.RunId)

    # The same variable name as the specify handler: the workflow hooks read it through
    # the call stack.
    $harnessSpecifyRun = @{
        Root             = $root
        RunId            = [string]$claim.RunId
        RunPath          = [string]$claim.RunPath
        ManifestPath     = [string]$claim.ManifestPath
        TargetPath       = $targetPath
        SpecDirectory    = (Get-HarnessCliSpecDirectory -TargetPath $targetPath)
        Warnings         = @($claim.Warnings)
        Manifest         = $null
        Stages           = (New-Object 'System.Collections.Generic.List[object]')
        Replaced         = (New-Object 'System.Collections.Generic.List[object]')
        Extra            = (New-Object 'System.Collections.Generic.List[object]')
        StageBudget      = $null
        Current          = $null
        CurrentTelemetry = $null
        Clock            = $null
        ExternalHook     = $Context.Hook
        ExitCode         = 2
        Error            = $null
        ArtifactLock     = $null
        ContextFile      = $null
        ContextSha256    = $null
    }
    try {
        # FR-304: the stages see the run id; telemetry run_id equals the manifest runId.
        $env:AI_HARNESS_RUN_ID = $claim.RunId
        if ($Command -ceq 'approve') { Invoke-HarnessCliApproveRun -Run $harnessSpecifyRun -Options $Options -Context $Context }
        else { Invoke-HarnessCliDevelopRun -Run $harnessSpecifyRun -Options $Options -Context $Context -TaskText $taskText -TaskFile $taskFile }
    }
    catch {
        $internal = New-HarnessCliError -Category 'internal_error' -Message ([string]$_.Exception.Message)
        $harnessSpecifyRun.ExitCode = 2
        $harnessSpecifyRun.Error = $internal
        try { Complete-HarnessCliInternalError -Run $harnessSpecifyRun -Workflow $Command -RunError $internal }
        catch { $harnessSpecifyRun.Error = New-HarnessCliError -Category 'internal_error' -Message ([string]$_.Exception.Message) }
    }
    finally {
        $env:AI_HARNESS_RUN_ID = $previousRunId
        Exit-HarnessArtifactLock -State $harnessSpecifyRun.ArtifactLock
    }

    if ($harnessSpecifyRun.ExitCode -ne 0) {
        $category = 'internal_error'
        $text = 'The run failed.'
        if ($null -ne $harnessSpecifyRun.Error) { $category = [string]$harnessSpecifyRun.Error.category; $text = [string]$harnessSpecifyRun.Error.message }
        Write-HarnessCliError -Token $category -Text $text
    }
    Write-Output ('MANIFEST: ' + $claim.ManifestPath)
    $Context.ExitCode = [int]$harnessSpecifyRun.ExitCode
}

function Invoke-HarnessCommandApprove { param($Command, $Options, $Context) Invoke-HarnessCliPhase5Command -Command $Command -Options $Options -Context $Context }
function Invoke-HarnessCommandDevelop { param($Command, $Options, $Context) Invoke-HarnessCliPhase5Command -Command $Command -Options $Options -Context $Context }

# ---------------------------------------------------------------------------
# Handler: proposal check (Phase 6 package A; FR-602, FR-607, FR-608, D-605, D-607, D-608,
# D-613, F-01, F-06, F-07, F-14, F-17, F-20)
#
#   proposal check -TargetPath <t> -RunId <develop run> [-Verify <file>]   apply check
#   proposal check -TargetPath <t> -RunId <develop run> -RestoredFrom <n>  restore check
#
#   The preconditions refuse with one ERROR line and write nothing. Then the artifact lock
#   of the target and the run's request.name (the lock of approve and develop), RUN_ID,
#   the steps, the result file runs\<id>\application\check-<k>.json, and the develop
#   manifest's optional keys application, artifacts (FR-607): its status, exitCode, error,
#   stages and endedAtUtc stay those of develop. The target is opened for reading only; the
#   only writes are under runs\<id>\ (application\, backup\<n>\, manifest.json). No target
#   command, no model, no git. CONFLICT and WARNING lines print a path only when it passes
#   FR-502 rule 1.
# ---------------------------------------------------------------------------

function New-HarnessCliCheckRefusal {
    param([Parameter(Mandatory = $true)][string]$Category, [Parameter(Mandatory = $true)][string]$Message, [int]$ExitCode = 2)
    return [pscustomobject]@{ ok = $false; category = $Category; message = $Message; exitCode = $ExitCode }
}

# The value of an optional member of a parsed manifest object, or $null.
function Get-HarnessCliOptionalMember {
    param([AllowNull()]$Object, [Parameter(Mandatory = $true)][string]$Name)

    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

# The apply checks of a manifest's application.checks[] whose backup set is -Set and
# complete (FR-602 -RestoredFrom); the latest one, or $null.
function Find-HarnessCliCompleteBackup {
    param([AllowNull()]$Manifest, [Parameter(Mandatory = $true)][int]$Set)

    $application = Get-HarnessCliOptionalMember -Object $Manifest -Name 'application'
    $found = $null
    foreach ($check in @(Get-HarnessCliOptionalMember -Object $application -Name 'checks')) {
        if ($null -eq $check -or ([string]$check.mode) -cne 'apply' -or $null -eq $check.backup) { continue }
        if ((Test-HarnessCliJsonInteger $check.backup.set) -and [long]$check.backup.set -eq $Set -and $check.backup.complete -eq $true) { $found = $check }
    }
    return $found
}

# FR-602 preconditions and FR-608 "nothing" rows. Result { ok, category, message, exitCode }
# or { ok = $true, ... the run }. Reads only runs\<id>\manifest.json, the target's
# attributes and the -Verify file.
function Test-HarnessCliProposalCheckRun {
    param([Parameter(Mandatory = $true)]$Options, [Parameter(Mandatory = $true)][string]$HarnessRoot)

    $runId = [string]$Options['RunId']
    $shown = Format-HarnessIdForMessage -Id $runId
    $runPath = Get-HarnessRunPath -HarnessRoot $HarnessRoot -RunId $runId
    if (-not [System.IO.Directory]::Exists($runPath)) { return (New-HarnessCliCheckRefusal 'invalid_arguments' ("no run '" + $shown + "' exists.")) }
    $manifestPath = Join-Path $runPath 'manifest.json'
    $read = Read-HarnessCliRunManifest -ManifestPath $manifestPath
    if (-not $read.ok) { return (New-HarnessCliCheckRefusal 'invalid_arguments' ("the manifest of run '" + $shown + "' is missing, unreadable or not valid.")) }
    $manifest = $read.manifest
    if (([string]$manifest.workflow) -cne 'develop') { return (New-HarnessCliCheckRefusal 'invalid_arguments' ("run '" + $shown + "' is not a develop run.")) }

    $targetPath = [string]$Options['TargetPath']
    $recorded = [string]$manifest.target.root
    $same = $false
    try {
        if (-not [string]::IsNullOrEmpty($recorded)) {
            $same = [string]::Equals([System.IO.Path]::GetFullPath($recorded).TrimEnd([char]'\'), [System.IO.Path]::GetFullPath($targetPath).TrimEnd([char]'\'), [System.StringComparison]::OrdinalIgnoreCase)
        }
    }
    catch { $same = $false }
    if (-not $same) { return (New-HarnessCliCheckRefusal 'invalid_arguments' ("-TargetPath is not the target of run '" + $shown + "'.")) }

    $status = [string]$manifest.status
    if ($status -ceq 'needs_input') { return (New-HarnessCliCheckRefusal 'needs_human_input' ("run '" + $shown + "' needs input (an approval or open questions); a new spec revision, approve and develop come first.") 3) }
    if ($status -cne 'succeeded') { return (New-HarnessCliCheckRefusal 'invalid_arguments' ("run '" + $shown + "' did not succeed (status " + $status + "); only the proposal of a succeeded develop run can be checked.")) }
    $proposal = Get-HarnessCliOptionalMember -Object $manifest -Name 'proposal'
    if ($null -eq $proposal -or ([string]$proposal.status) -cne 'valid') { return (New-HarnessCliCheckRefusal 'invalid_arguments' ("the proposal of run '" + $shown + "' is not valid.")) }
    $approval = Get-HarnessCliOptionalMember -Object $manifest.request -Name 'approval'
    $name = [string]$manifest.request.name
    if ($null -eq $approval -or -not (Test-HarnessCliName -Name $name)) { return (New-HarnessCliCheckRefusal 'invalid_arguments' ("run '" + $shown + "' records no approval or no valid name.")) }

    $harnessDirectory = Join-Path $targetPath '.ai-harness'
    if ([System.IO.Directory]::Exists($harnessDirectory) -and (Test-HarnessCliReparsePoint -Path $harnessDirectory)) {
        return (New-HarnessCliCheckRefusal 'invalid_arguments' '<target>\.ai-harness is a reparse point (junction or symbolic link).')
    }

    $verifyLines = @()
    if ($Options.Contains('Verify')) {
        $verify = Test-HarnessApplicationVerifyFile -Path ([string]$Options['Verify']) -TargetRoot $targetPath -HarnessRoot $HarnessRoot
        if (-not $verify.ok) { return (New-HarnessCliCheckRefusal 'invalid_arguments' ([string]$verify.message)) }
        $verifyLines = @($verify.lines)
    }
    $restoredFrom = $null
    if ($Options.Contains('RestoredFrom')) {
        $restoredFrom = [int]$Options['RestoredFrom']
        if ($null -eq (Find-HarnessCliCompleteBackup -Manifest $manifest -Set $restoredFrom)) {
            return (New-HarnessCliCheckRefusal 'invalid_arguments' ("-RestoredFrom " + $restoredFrom + " names no complete backup set of run '" + $shown + "'."))
        }
    }
    return [pscustomobject]@{
        ok           = $true
        runId        = $runId
        runPath      = $runPath
        manifestPath = $manifestPath
        targetPath   = $targetPath
        name         = $name
        verify       = $verifyLines
        restoredFrom = $restoredFrom
    }
}

# A step's outcome that ends the check without conflicts (FR-608 rows with a result file).
function Set-HarnessCliCheckOutcome {
    param([Parameter(Mandatory = $true)]$State, [Parameter(Mandatory = $true)][string]$Result, [int]$ExitCode, [string]$Category, [string]$Message)

    $State.result = $Result
    $State.exitCode = $ExitCode
    $State.error = [ordered]@{ category = $Category; message = (Format-HarnessCliText -Text $Message -MaxLength 500) }
}

function Add-HarnessCliCheckConflict {
    param([Parameter(Mandatory = $true)]$State, [Parameter(Mandatory = $true)][string]$Code, [AllowNull()][string]$SubCode = $null, [AllowNull()][string]$Path = $null)
    $State.conflicts.Add([pscustomobject][ordered]@{ code = $Code; subCode = $(if ([string]::IsNullOrEmpty($SubCode)) { $null } else { $SubCode }); path = $Path })
}

function Add-HarnessCliCheckWarning {
    param([Parameter(Mandatory = $true)]$State, [Parameter(Mandatory = $true)][string]$Code, [AllowNull()][string]$Path = $null)
    $State.warnings.Add([pscustomobject][ordered]@{ code = $Code; path = $Path })
}

# A path for a console line: only after it passed FR-502 rule 1 (NFR-503 pattern).
function Format-HarnessCliCheckPath {
    param([AllowNull()][string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return '-' }
    if ($null -ne (Test-HarnessProposalPathForm -Path $Path)) { return '<path not shown>' }
    return $Path
}

# The next free number of a run folder's series: 1 + the highest of -Used and of the
# entries of -Directory named <prefix><n><suffix> (so nothing is ever overwritten).
function Get-HarnessCliNextNumber {
    param([int[]]$Used = @(), [Parameter(Mandatory = $true)][string]$Directory, [string]$Prefix = '', [string]$Suffix = '')

    $highest = 0
    foreach ($value in @($Used)) { if ($value -gt $highest) { $highest = $value } }
    if ([System.IO.Directory]::Exists($Directory)) {
        $pattern = '\A' + [regex]::Escape($Prefix) + '([0-9]{1,9})' + [regex]::Escape($Suffix) + '\z'
        foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($Directory)) {
            $match = [regex]::Match([System.IO.Path]::GetFileName($entry), $pattern)
            if ($match.Success -and [int]$match.Groups[1].Value -gt $highest) { $highest = [int]$match.Groups[1].Value }
        }
    }
    return ($highest + 1)
}

# FR-602 apply check, steps 1 to 5 (step 6 is Complete-HarnessCliProposalCheck).
function Invoke-HarnessCliApplyCheckSteps {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$State, [Parameter(Mandatory = $true)]$Manifest)

    # Step 1: proposal integrity.
    $proposalDirectory = Join-Path $Run.RunPath 'proposal'
    $proposalFile = Join-Path $proposalDirectory 'proposal.json'
    $changed = $null
    $document = $null
    if (-not [System.IO.File]::Exists($proposalFile)) { $changed = 'proposal.json' }
    elseif ((Get-HarnessFileSha256 -Path $proposalFile) -cne [string]$Manifest.proposal.sha256) { $changed = 'proposal.json' }
    else {
        try { $document = ConvertFrom-Json -InputObject (Read-HarnessTextFile -Path $proposalFile) -ErrorAction Stop }
        catch { $changed = 'proposal.json' }
    }
    if ($null -eq $changed) {
        foreach ($file in @($document.files)) {
            if ($null -eq $file -or -not (Test-HarnessCliJsonInteger $file.index) -or [long]$file.index -lt 1 -or [long]$file.index -gt 999) { $changed = 'proposal.json'; break }
            $contentName = Get-HarnessProposalContentFileName -Index ([int]$file.index)
            $contentPath = Join-Path (Join-Path $proposalDirectory 'files') $contentName
            if (-not [System.IO.File]::Exists($contentPath) -or (Get-HarnessFileSha256 -Path $contentPath) -cne [string]$file.sha256) { $changed = $contentName; break }
        }
    }
    if ($null -ne $changed) {
        Set-HarnessCliCheckOutcome -State $State -Result 'error' -ExitCode 2 -Category 'stage_failed' -Message ('proposal artifact changed since develop: ' + $changed)
        return
    }

    # Step 2: the approval is still the one develop used.
    $approval = Test-HarnessCliApproval -HarnessRoot $Run.Root -TargetPath $Run.TargetPath -Name $Run.Name
    $approvalMessage = $null
    if (-not $approval.ok) { $approvalMessage = [string]$approval.message }
    else {
        $used = $Manifest.request.approval
        if (-not (Test-HarnessCliJsonInteger $used.specRevision) -or [long]$approval.record.revision -ne [long]$used.specRevision -or ([string]$approval.record.specSha256) -cne [string]$used.specSha256) {
            $approvalMessage = "Approval changed: the approval record now names another revision or specification hash than the one this develop run used; run 'harness develop' again for the approved revision."
        }
    }
    if ($null -ne $approvalMessage) {
        Set-HarnessCliCheckOutcome -State $State -Result 'needs_input' -ExitCode 3 -Category 'needs_human_input' -Message $approvalMessage
        return
    }

    $root = Get-HarnessProposalCanonicalRoot -TargetRoot $Run.TargetPath
    $items = @(Get-HarnessApplicationItems -Document $document)
    $State.items = $items
    $contextFiles = @()
    $context = Get-HarnessCliOptionalMember -Object $Manifest -Name 'context'
    if ($null -ne $context) { $contextFiles = @($context.files) }

    $current = $null
    $flaggedPaths = @{}
    try {
        # Step 3: the FR-502 path rules, now.
        foreach ($item in $items) {
            $current = $item
            $rules = Test-HarnessProposalPathRules -Root $root -Path $item.path
            if (([string]$item.kind) -ceq 'change' -and $null -ne $rules.issue -and ([string]$rules.issue.code) -ceq 'path_protected') {
                $item.protected = $true
                Add-HarnessCliCheckWarning -State $State -Code 'change_protected' -Path $item.path
                $State.protectedChanges.Add([string]$item.path)
                $rules = Test-HarnessProposalPathRules -Root $root -Path $item.path -SkipProtected
            }
            if ($null -ne $rules.issue) {
                # An attribute that cannot be read is a read failure (F-06), not a conflict.
                if (([string]$rules.issue.fixed) -ceq 'invalid path (unreadable)') { throw 'read_failure' }
                Add-HarnessCliCheckConflict -State $State -Code 'path_rule' -SubCode ([string]$rules.issue.code) -Path $item.path
            }
            else {
                $item.state = $rules.state
                # Phase 8 FR-810: repeat the dependency and build flags, so the approval request can
                # name them; a file item and a change item of one path give one warning.
                $flagCode = Get-HarnessProposalFlagCode -Path ([string]$item.path)
                if ($null -ne $flagCode -and -not $flaggedPaths.ContainsKey(([string]$item.path).ToUpperInvariant())) {
                    $flaggedPaths[([string]$item.path).ToUpperInvariant()] = $true
                    Add-HarnessCliCheckWarning -State $State -Code $flagCode -Path $item.path
                }
            }
        }
        if ($State.conflicts.Count -gt 0) { return }

        # Step 4: state, staleness and size.
        foreach ($item in $items) {
            $current = $item
            $pathState = $item.state
            $item.existed = [bool]$pathState.exists
            $isFile = ([bool]$pathState.exists -and -not [bool]$pathState.isDirectory)
            if ($isFile) {
                $read = Read-HarnessApplicationFileState -FullPath $pathState.fullPath
                $item.sha256 = $read.sha256
                $item.sizeBytes = $read.sizeBytes
                $item.lineEndings = $read.lineEndings
            }
            if (([string]$item.kind) -ceq 'file') {
                $code = Get-HarnessApplicationFileConflict -Action ([string]$item.action) -Exists ([bool]$pathState.exists) -IsDirectory ([bool]$pathState.isDirectory) -Sha256 $item.sha256 -CurrentSha256 ([string]$item.currentSha256)
                if ($null -ne $code) { Add-HarnessCliCheckConflict -State $State -Code $code -Path $item.path }
                continue
            }
            if ($item.protected) { continue }
            $code = Get-HarnessApplicationChangeConflict -Exists ([bool]$pathState.exists) -IsDirectory ([bool]$pathState.isDirectory)
            if ($null -ne $code) { Add-HarnessCliCheckConflict -State $State -Code $code -Path $item.path; continue }
            $record = Find-HarnessApplicationContextRecord -ContextFiles $contextFiles -Path $item.path
            if (Test-HarnessApplicationContextChanged -Record $record -Exists $isFile -Sha256 $item.sha256) { Add-HarnessCliCheckWarning -State $State -Code 'change_context_changed' -Path $item.path }
        }
        $current = $null
        $toBackUp = @($items | Where-Object { -not $_.protected })
        foreach ($conflict in @(Get-HarnessApplicationSizeConflicts -Entries $toBackUp)) {
            Add-HarnessCliCheckConflict -State $State -Code ([string]$conflict.code) -Path ([string]$conflict.path)
        }
    }
    catch {
        $where = ''
        if ($null -ne $current) { $where = ': ' + (Format-HarnessCliCheckPath -Path ([string]$current.path)) }
        Set-HarnessCliCheckOutcome -State $State -Result 'error' -ExitCode 2 -Category 'stage_failed' -Message ('a target path could not be read (locked, access denied or its attributes unreadable); nothing was backed up' + $where)
        return
    }
    if ($State.conflicts.Count -gt 0) { return }

    # Step 5: the backup set runs\<id>\backup\<n>\ (never overwritten).
    $backupDirectory = Join-Path $Run.RunPath 'backup'
    $usedSets = @()
    $application = Get-HarnessCliOptionalMember -Object $Manifest -Name 'application'
    foreach ($check in @(Get-HarnessCliOptionalMember -Object $application -Name 'checks')) {
        if ($null -ne $check -and $null -ne $check.backup -and (Test-HarnessCliJsonInteger $check.backup.set)) { $usedSets += [int]$check.backup.set }
    }
    $set = 1
    try { $set = Get-HarnessCliNextNumber -Used $usedSets -Directory $backupDirectory } catch { $set = 1 + @($usedSets | Measure-Object -Maximum).Maximum }
    $State.backup = [ordered]@{ set = [int]$set; files = 0; bytes = [long]0; complete = $false; indexSha256 = $null }
    $current = $null
    try {
        $setDirectory = Join-Path $backupDirectory ([string]$set)
        if ([System.IO.Directory]::Exists($setDirectory) -or [System.IO.File]::Exists($setDirectory)) { throw 'the backup set folder exists already' }
        [void][System.IO.Directory]::CreateDirectory($setDirectory)
        $entries = New-Object 'System.Collections.Generic.List[object]'
        foreach ($item in $toBackUp) {
            $current = $item
            $backupFile = $null
            if ([bool]$item.existed) {
                $destination = Join-Path $setDirectory ([string]$item.backupName)
                $copySha = Copy-HarnessApplicationBackupFile -Source $item.state.fullPath -Destination $destination -SetDirectory $setDirectory
                if ($copySha -cne [string]$item.sha256) { throw 'the copy differs from the source' }
                $backupFile = [string]$item.backupName
                $State.backup.files = [int]$State.backup.files + 1
                $State.backup.bytes = [long]$State.backup.bytes + [long]$item.sizeBytes
            }
            $entries.Add([ordered]@{
                    path        = [string]$item.path
                    kind        = [string]$item.kind
                    action      = [string]$item.action
                    existed     = [bool]$item.existed
                    sha256      = $item.sha256
                    sizeBytes   = $(if ([bool]$item.existed) { [long]$item.sizeBytes } else { $null })
                    lineEndings = $item.lineEndings
                    backupFile  = $backupFile
                })
        }
        $current = $null
        $index = [ordered]@{ schemaVersion = 1; runId = $Run.RunId; set = [int]$set; checkAttempt = [int]$State.attempt; createdAtUtc = (Get-HarnessUtcTimestamp); entries = @($entries.ToArray()) }
        $indexPath = Join-Path $setDirectory 'index.json'
        Write-HarnessManifest -Path $indexPath -Manifest $index
        $State.backup.indexSha256 = Get-HarnessFileSha256 -Path $indexPath
        $State.backup.complete = $true
    }
    catch {
        $where = ''
        if ($null -ne $current) { $where = ': ' + (Format-HarnessCliCheckPath -Path ([string]$current.path)) }
        Set-HarnessCliCheckOutcome -State $State -Result 'error' -ExitCode 2 -Category 'stage_failed' -Message ('the backup failed (a read, a write or a hash differs); backup set ' + $set + ' is incomplete' + $where)
    }
}

# FR-602 restore check, steps R1 and R2 (R3 is Complete-HarnessCliProposalCheck).
function Invoke-HarnessCliRestoreCheckSteps {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$State, [Parameter(Mandatory = $true)]$Manifest)

    $set = [int]$Run.RestoredFrom
    $entry = Find-HarnessCliCompleteBackup -Manifest $Manifest -Set $set
    $indexPath = Join-Path (Join-Path (Join-Path $Run.RunPath 'backup') ([string]$set)) 'index.json'
    $changedMessage = 'backup index changed since the check: backup\' + $set + '\index.json'
    if ($null -eq $entry -or -not [System.IO.File]::Exists($indexPath) -or (Get-HarnessFileSha256 -Path $indexPath) -cne [string]$entry.backup.indexSha256) {
        Set-HarnessCliCheckOutcome -State $State -Result 'error' -ExitCode 2 -Category 'stage_failed' -Message $changedMessage
        return
    }
    $index = $null
    try { $index = ConvertFrom-Json -InputObject (Read-HarnessTextFile -Path $indexPath) -ErrorAction Stop }
    catch { $index = $null }
    if ($null -eq $index -or $null -eq $index.PSObject.Properties['entries']) {
        Set-HarnessCliCheckOutcome -State $State -Result 'error' -ExitCode 2 -Category 'stage_failed' -Message $changedMessage
        return
    }

    $root = Get-HarnessProposalCanonicalRoot -TargetRoot $Run.TargetPath
    $items = New-Object 'System.Collections.Generic.List[object]'
    $current = $null
    try {
        foreach ($record in @($index.entries)) {
            if ($null -eq $record) { continue }
            $item = [pscustomobject][ordered]@{
                path = [string]$record.path; kind = [string]$record.kind; action = [string]$record.action; protected = $false
                existed = $null; sha256 = $null; sizeBytes = $null; lineEndings = $null
            }
            $items.Add($item)
            $current = $item
            $rules = Test-HarnessProposalPathRules -Root $root -Path $item.path
            if ($null -ne $rules.issue) {
                if (([string]$rules.issue.fixed) -ceq 'invalid path (unreadable)') { throw 'read_failure' }
                Add-HarnessCliCheckConflict -State $State -Code 'path_rule' -SubCode ([string]$rules.issue.code) -Path $item.path
                continue
            }
            $pathState = $rules.state
            $item.existed = [bool]$pathState.exists
            $isFile = ([bool]$pathState.exists -and -not [bool]$pathState.isDirectory)
            if ($isFile) {
                $read = Read-HarnessApplicationFileState -FullPath $pathState.fullPath
                $item.sha256 = $read.sha256
                $item.sizeBytes = $read.sizeBytes
                $item.lineEndings = $read.lineEndings
            }
            if ($record.existed -eq $true) {
                if (-not $isFile -or -not [string]::Equals([string]$item.sha256, [string]$record.sha256, [System.StringComparison]::OrdinalIgnoreCase)) { Add-HarnessCliCheckConflict -State $State -Code 'not_restored' -Path $item.path }
            }
            elseif ([bool]$pathState.exists) { Add-HarnessCliCheckConflict -State $State -Code 'not_removed' -Path $item.path }
        }
    }
    catch {
        $where = ''
        if ($null -ne $current) { $where = ': ' + (Format-HarnessCliCheckPath -Path ([string]$current.path)) }
        Set-HarnessCliCheckOutcome -State $State -Result 'error' -ExitCode 2 -Category 'stage_failed' -Message ('a target path could not be read (locked, access denied or its attributes unreadable)' + $where)
    }
    $State.items = @($items.ToArray())
}

# FR-602 step 6 / R3 and FR-607: the result, the CONFLICT and WARNING lines, the result
# file, then the manifest (application, artifacts; nothing else of it changes).
function Complete-HarnessCliProposalCheck {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$State)

    $State.endedAtUtc = Get-HarnessUtcTimestamp
    if ($null -eq $State.result) {
        if ($State.conflicts.Count -gt 0) {
            Set-HarnessCliCheckOutcome -State $State -Result 'conflicts' -ExitCode 1 -Category 'validation_failed' -Message ('proposal check found ' + $State.conflicts.Count + ' conflicts; first: ' + [string]$State.conflicts[0].code)
        }
        else {
            $State.result = 'passed'
            $State.exitCode = 0
            $State.error = $null
        }
    }
    foreach ($conflict in $State.conflicts) {
        $code = [string]$conflict.code
        if (-not [string]::IsNullOrEmpty([string]$conflict.subCode)) { $code = $code + '/' + [string]$conflict.subCode }
        Write-Output ('CONFLICT: ' + $code + ' ' + (Format-HarnessCliCheckPath -Path ([string]$conflict.path)))
    }
    foreach ($warning in $State.warnings) { Write-Output ('WARNING: ' + [string]$warning.code + ' ' + (Format-HarnessCliCheckPath -Path ([string]$warning.path))) }

    $applicationDirectory = Join-Path $Run.RunPath 'application'
    [void][System.IO.Directory]::CreateDirectory($applicationDirectory)
    $leaf = 'check-' + [int]$State.attempt + '.json'
    $resultPath = Join-Path $applicationDirectory $leaf
    Write-HarnessManifest -Path $resultPath -Manifest (New-HarnessApplicationCheckDocument -RunId $Run.RunId -State $State)
    $resultSha = Get-HarnessFileSha256 -Path $resultPath

    $read = Read-HarnessCliRunManifest -ManifestPath $Run.ManifestPath
    if (-not $read.ok) { throw 'internal_error: the develop manifest cannot be read again.' }
    $plain = ConvertTo-HarnessPlainData -Value $read.manifest
    $application = $null
    if ($plain.Contains('application') -and $null -ne $plain['application']) { $application = $plain['application'] }
    else { $application = [ordered]@{ checks = @(); records = @(); status = $null } }
    $checks = New-Object 'System.Collections.Generic.List[object]'
    foreach ($check in @($application['checks'])) { if ($null -ne $check) { $checks.Add($check) } }
    $restoredFrom = $null
    if ($null -ne $State.restoredFrom) { $restoredFrom = [int]$State.restoredFrom }
    $checks.Add([ordered]@{
            attempt      = [int]$State.attempt
            mode         = [string]$State.mode
            startedAtUtc = [string]$State.startedAtUtc
            endedAtUtc   = [string]$State.endedAtUtc
            exitCode     = [int]$State.exitCode
            result       = [string]$State.result
            error        = $State.error
            conflicts    = [int]$State.conflicts.Count
            warnings     = [int]$State.warnings.Count
            verifyLines  = [int]@($State.verify).Count
            restoredFrom = $restoredFrom
            file         = ('application\' + $leaf)
            sha256       = $resultSha
            backup       = $State.backup
        })
    $application['checks'] = @($checks.ToArray())
    if (-not $application.Contains('records') -or $null -eq $application['records']) { $application['records'] = @() }
    $application['status'] = Get-HarnessApplicationStatus -Mode ([string]$State.mode) -Result ([string]$State.result)
    $plain['application'] = $application
    $artifacts = New-Object 'System.Collections.Generic.List[object]'
    foreach ($artifact in @($plain['artifacts'])) { if ($null -ne $artifact) { $artifacts.Add($artifact) } }
    $artifacts.Add([ordered]@{ role = 'application-check'; root = 'run'; path = ('application\' + $leaf); sha256 = $resultSha; trust = 'deterministic-check' })
    if ($null -ne $State.backup -and $State.backup.complete -eq $true) {
        $artifacts.Add([ordered]@{ role = 'backup-index'; root = 'run'; path = ('backup\' + [int]$State.backup.set + '\index.json'); sha256 = [string]$State.backup.indexSha256; trust = 'deterministic-check' })
    }
    $plain['artifacts'] = @($artifacts.ToArray())
    Write-HarnessManifest -Path $Run.ManifestPath -Manifest $plain

    $Run.ExitCode = [int]$State.exitCode
    $Run.Error = $State.error
}

# After the preconditions: the artifact lock, RUN_ID, the steps of the mode, step 6.
function Invoke-HarnessCliProposalCheckRun {
    param([Parameter(Mandatory = $true)]$Run)

    $name = [string]$Run.Name
    $Run.ArtifactLock = Enter-HarnessArtifactLock -TargetPath $Run.TargetPath -Name $name
    if (-not $Run.ArtifactLock.Acquired) {
        $Run.Refused = $true
        $Run.Error = [ordered]@{ category = 'artifact_in_use'; message = (Get-HarnessArtifactLockMessage -State $Run.ArtifactLock -Name $name) }
        return
    }
    $Run.Started = $true
    Write-Output ('RUN_ID: ' + $Run.RunId)

    $read = Read-HarnessCliRunManifest -ManifestPath $Run.ManifestPath
    if (-not $read.ok) { throw 'internal_error: the develop manifest cannot be read again under the lock.' }
    $manifest = $read.manifest
    $application = Get-HarnessCliOptionalMember -Object $manifest -Name 'application'
    $used = @()
    foreach ($check in @(Get-HarnessCliOptionalMember -Object $application -Name 'checks')) {
        if ($null -ne $check -and (Test-HarnessCliJsonInteger $check.attempt)) { $used += [int]$check.attempt }
    }
    $mode = 'apply'
    if ($null -ne $Run.RestoredFrom) { $mode = 'restore' }
    $State = @{
        attempt          = (Get-HarnessCliNextNumber -Used $used -Directory (Join-Path $Run.RunPath 'application') -Prefix 'check-' -Suffix '.json')
        mode             = $mode
        restoredFrom     = $Run.RestoredFrom
        startedAtUtc     = (Get-HarnessUtcTimestamp)
        endedAtUtc       = $null
        result           = $null
        exitCode         = 2
        error            = $null
        conflicts        = (New-Object 'System.Collections.Generic.List[object]')
        warnings         = (New-Object 'System.Collections.Generic.List[object]')
        protectedChanges = (New-Object 'System.Collections.Generic.List[string]')
        verify           = @($Run.Verify)
        items            = @()
        backup           = $null
    }
    $Run.State = $State
    if ($mode -ceq 'restore') { Invoke-HarnessCliRestoreCheckSteps -Run $Run -State $State -Manifest $manifest }
    else { Invoke-HarnessCliApplyCheckSteps -Run $Run -State $State -Manifest $manifest }
    Complete-HarnessCliProposalCheck -Run $Run -State $State
}

function Invoke-HarnessCommandProposalCheck {
    param($Command, $Options, $Context)

    $root = [string]$Context.HarnessRoot
    $pre = Test-HarnessCliProposalCheckRun -Options $Options -HarnessRoot $root
    if (-not $pre.ok) {
        Write-HarnessCliError -Token ([string]$pre.category) -Text ([string]$pre.message)
        $Context.ExitCode = [int]$pre.exitCode
        return
    }
    $harnessCheckRun = @{
        Root         = $root
        RunId        = [string]$pre.runId
        RunPath      = [string]$pre.runPath
        ManifestPath = [string]$pre.manifestPath
        TargetPath   = [string]$pre.targetPath
        Name         = [string]$pre.name
        Verify       = @($pre.verify)
        RestoredFrom = $pre.restoredFrom
        ArtifactLock = $null
        Refused      = $false
        Started      = $false
        State        = $null
        ExitCode     = 2
        Error        = $null
    }
    try { Invoke-HarnessCliProposalCheckRun -Run $harnessCheckRun }
    catch {
        $harnessCheckRun.ExitCode = 2
        $harnessCheckRun.Error = [ordered]@{ category = 'internal_error'; message = (Get-HarnessCliTokenText -Message ([string]$_.Exception.Message) -Token 'internal_error') }
    }
    finally { Exit-HarnessArtifactLock -State $harnessCheckRun.ArtifactLock }

    if (-not $harnessCheckRun.Started) {
        $category = 'internal_error'
        $text = 'The check failed before it started.'
        if ($null -ne $harnessCheckRun.Error) { $category = [string]$harnessCheckRun.Error.category; $text = [string]$harnessCheckRun.Error.message }
        Write-HarnessCliError -Token $category -Text $text
        $Context.ExitCode = 2
        return
    }
    if ($harnessCheckRun.ExitCode -ne 0) {
        $category = 'internal_error'
        $text = 'The check failed.'
        if ($null -ne $harnessCheckRun.Error) { $category = [string]$harnessCheckRun.Error.category; $text = [string]$harnessCheckRun.Error.message }
        Write-HarnessCliError -Token $category -Text $text
    }
    Write-Output ('MANIFEST: ' + $harnessCheckRun.ManifestPath)
    $Context.ExitCode = [int]$harnessCheckRun.ExitCode
}

# ---------------------------------------------------------------------------
# Handler: record (Phase 6 package B; FR-604, FR-606, FR-607, FR-608, D-603, D-604, D-606,
# D-607, D-609, D-610, D-611, D-613, F-03, F-08, F-12, F-15, F-22)
#
#   record -TargetPath <t> -RunId <develop run> -Applied <paths> -ApprovedBy <label>
#          ((-Command <text> | -CommandFile <file>) -ExitCode <n> [-WorkingDirectory <dir>]
#           | -NotVerified) [-Executor <claude-code|human>]
#
#   Every refusal prints one ERROR line and writes nothing: the option rules, the FR-602
#   preconditions, the lock, then (under the lock, reads only) the check, the D-613 binding
#   and the -Applied rules of D-603 and D-604. Then RUN_ID, the re-hash of the applied paths,
#   the not-applied change items and the backup set, one verification entry, the
#   verification status, the application record <t>\.ai-harness\changes\<runId>.json
#   (written atomically) and the develop manifest (application.records[], status,
#   verification[], the application-record artifact; nothing else of it changes). The
#   command text is only stored, never run; no git (the harness block is copied from the
#   develop manifest, F-15); the only target write is the application record.
# ---------------------------------------------------------------------------

# FR-604 (AC-602): exactly one of a command (-Command or -CommandFile, not both) with
# -ExitCode, or -NotVerified. Checked before any file is read. -WorkingDirectory belongs to
# the command form.
function Test-HarnessCliRecordArguments {
    param([Parameter(Mandatory = $true)]$Options)

    $hasCommand = $Options.Contains('Command')
    $hasFile = $Options.Contains('CommandFile')
    $hasExit = $Options.Contains('ExitCode')
    if ($hasCommand -and $hasFile) { return (New-HarnessCliCheckRefusal 'invalid_arguments' "'-Command' and '-CommandFile' cannot be used together.") }
    if ($Options.Contains('NotVerified')) {
        if ($hasCommand -or $hasFile -or $hasExit) { return (New-HarnessCliCheckRefusal 'invalid_arguments' "'-NotVerified' cannot be used with '-Command', '-CommandFile' or '-ExitCode'.") }
        if ($Options.Contains('WorkingDirectory')) { return (New-HarnessCliCheckRefusal 'invalid_arguments' "'-WorkingDirectory' belongs to a command; it cannot be used with '-NotVerified'.") }
        return [pscustomobject]@{ ok = $true }
    }
    if (($hasCommand -or $hasFile) -and -not $hasExit) { return (New-HarnessCliCheckRefusal 'invalid_arguments' "a command ('-Command' or '-CommandFile') needs '-ExitCode'.") }
    if ($hasExit -and -not ($hasCommand -or $hasFile)) { return (New-HarnessCliCheckRefusal 'invalid_arguments' "'-ExitCode' needs a command ('-Command' or '-CommandFile').") }
    if (-not $hasExit) { return (New-HarnessCliCheckRefusal 'invalid_arguments' "record needs a command ('-Command' or '-CommandFile') with '-ExitCode', or '-NotVerified'.") }
    return [pscustomobject]@{ ok = $true }
}

function Get-HarnessCliChangesDirectory {
    param([Parameter(Mandatory = $true)][string]$TargetPath)
    return (Join-Path (Join-Path $TargetPath '.ai-harness') 'changes')
}

# FR-604 inputs that need the target: <t>\.ai-harness\changes, the -CommandFile line, the
# -WorkingDirectory and the form of -Applied. Reads only.
function Test-HarnessCliRecordInputs {
    param([Parameter(Mandatory = $true)]$Options, [Parameter(Mandatory = $true)][string]$TargetPath)

    $changes = Get-HarnessCliChangesDirectory -TargetPath $TargetPath
    if ([System.IO.Directory]::Exists($changes)) {
        if (Test-HarnessCliReparsePoint -Path $changes) { return (New-HarnessCliCheckRefusal 'invalid_arguments' '<target>\.ai-harness\changes is a reparse point (junction or symbolic link).') }
    }
    elseif ([System.IO.File]::Exists($changes)) { return (New-HarnessCliCheckRefusal 'invalid_arguments' '<target>\.ai-harness\changes is a file, not a folder.') }

    $commandText = $null
    if ($Options.Contains('Command')) { $commandText = [string]$Options['Command'] }
    if ($Options.Contains('CommandFile')) {
        $file = Test-HarnessApplicationCommandFile -Path ([string]$Options['CommandFile']) -TargetRoot $TargetPath
        if (-not $file.ok) { return (New-HarnessCliCheckRefusal 'invalid_arguments' ([string]$file.message)) }
        $commandText = [string]$file.command
    }
    $workingDirectory = '.'
    if ($Options.Contains('WorkingDirectory')) { $workingDirectory = [string]$Options['WorkingDirectory'] }
    if ($null -ne $commandText) {
        $directoryIssue = Test-HarnessApplicationWorkingDirectory -TargetRoot $TargetPath -Directory $workingDirectory
        if ($null -ne $directoryIssue) { return (New-HarnessCliCheckRefusal 'invalid_arguments' $directoryIssue) }
    }
    $applied = ConvertFrom-HarnessApplicationAppliedText -Text ([string]$Options['Applied'])
    if (-not $applied.ok) { return (New-HarnessCliCheckRefusal 'invalid_arguments' ([string]$applied.message)) }
    $executor = 'claude-code'
    if ($Options.Contains('Executor')) { $executor = [string]$Options['Executor'] }
    $exitCode = $null
    if ($Options.Contains('ExitCode')) { $exitCode = [int]$Options['ExitCode'] }
    return [pscustomobject]@{
        ok               = $true
        command          = $commandText
        workingDirectory = $workingDirectory
        exitCode         = $exitCode
        applied          = @($applied.paths)
        executor         = $executor
        approvedBy       = [string]$Options['ApprovedBy']
    }
}

# A refusal found under the lock (reads only): one ERROR line, nothing written.
function Set-HarnessCliRecordRefusal {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)][string]$Message)
    $Run.Error = [ordered]@{ category = 'invalid_arguments'; message = (Format-HarnessCliText -Text $Message -MaxLength 500) }
}

function New-HarnessCliRecordProposalChanged {
    param([Parameter(Mandatory = $true)][string]$Name)
    return [pscustomobject]@{ ok = $false; message = ('proposal artifact changed since develop: ' + $Name) }
}

# The proposal document of the run after the FR-602 step 1 integrity test (proposal.json
# against the manifest, each files\NN.txt against files[].sha256). Result { ok, message,
# document, contents (index -> bytes) }.
function Read-HarnessCliRecordProposal {
    param([Parameter(Mandatory = $true)][string]$RunPath, [Parameter(Mandatory = $true)]$Manifest)

    $directory = Join-Path $RunPath 'proposal'
    $file = Join-Path $directory 'proposal.json'
    if (-not [System.IO.File]::Exists($file) -or (Get-HarnessFileSha256 -Path $file) -cne [string]$Manifest.proposal.sha256) { return (New-HarnessCliRecordProposalChanged 'proposal.json') }
    $document = $null
    try { $document = ConvertFrom-Json -InputObject (Read-HarnessTextFile -Path $file) -ErrorAction Stop }
    catch { return (New-HarnessCliRecordProposalChanged 'proposal.json') }
    $contents = @{}
    foreach ($entry in @($document.files)) {
        if ($null -eq $entry -or -not (Test-HarnessCliJsonInteger $entry.index) -or [long]$entry.index -lt 1 -or [long]$entry.index -gt 999) { return (New-HarnessCliRecordProposalChanged 'proposal.json') }
        $name = Get-HarnessProposalContentFileName -Index ([int]$entry.index)
        $path = Join-Path (Join-Path $directory 'files') $name
        if (-not [System.IO.File]::Exists($path)) { return (New-HarnessCliRecordProposalChanged $name) }
        $bytes = [System.IO.File]::ReadAllBytes($path)
        if ((Get-HarnessProposalBytesSha256 -Bytes $bytes) -cne [string]$entry.sha256) { return (New-HarnessCliRecordProposalChanged $name) }
        $contents[[int]$entry.index] = $bytes
    }
    return [pscustomobject]@{ ok = $true; message = $null; document = $document; contents = $contents }
}

# Under the lock, reads only (FR-604 arguments and preconditions that need the run's
# state): the check, its result file, the proposal, the D-613 binding, the -Applied rules
# (D-603, D-604, FR-502 rules 1 to 4 now, each an existing file) and the application this
# record joins (same -Applied set and -ApprovedBy, F-12). Result $null after a refusal
# (Run.Error set), else the state for the steps.
function Get-HarnessCliRecordState {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$Manifest)

    $inputs = $Run.Inputs
    $application = Get-HarnessCliOptionalMember -Object $Manifest -Name 'application'
    $found = Find-HarnessApplicationRecordCheck -Checks @(Get-HarnessCliOptionalMember -Object $application -Name 'checks')
    if ($null -eq $found.check) {
        Set-HarnessCliRecordRefusal -Run $Run -Message ("run '" + $Run.RunId + "' has no passing apply check with a complete backup set; run 'harness proposal check' first.")
        return $null
    }
    $check = $found.check
    $checkFile = [string]$check.file
    if ($checkFile -cnotmatch '\Aapplication\\check-[0-9]{1,9}\.json\z') { Set-HarnessCliRecordRefusal -Run $Run -Message 'the passing check names no valid result file.'; return $null }
    $checkPath = Join-Path $Run.RunPath $checkFile
    $checkDocument = $null
    if ([System.IO.File]::Exists($checkPath) -and (Get-HarnessFileSha256 -Path $checkPath) -ceq [string]$check.sha256) {
        try { $checkDocument = ConvertFrom-Json -InputObject (Read-HarnessTextFile -Path $checkPath) -ErrorAction Stop } catch { $checkDocument = $null }
    }
    if ($null -eq $checkDocument) { Set-HarnessCliRecordRefusal -Run $Run -Message ('the check result ' + $checkFile + ' is missing or changed since the check.'); return $null }
    $set = [int]$check.backup.set

    $proposal = Read-HarnessCliRecordProposal -RunPath $Run.RunPath -Manifest $Manifest
    if (-not $proposal.ok) { Set-HarnessCliRecordRefusal -Run $Run -Message ([string]$proposal.message); return $null }

    # D-613: the command must be one of the check's verify[] lines, ordinal, with its
    # working directory; a check without verify[] lines accepts only -NotVerified.
    $verify = @($checkDocument.verify | Where-Object { $null -ne $_ })
    if ($null -ne $inputs.command) {
        if ($verify.Count -eq 0) { Set-HarnessCliRecordRefusal -Run $Run -Message 'the check was run without -Verify: this application accepts only -NotVerified.'; return $null }
        $bound = $false
        $sameCommand = $false
        foreach ($line in $verify) {
            if (([string]$line.command) -ceq [string]$inputs.command) {
                $sameCommand = $true
                if (([string]$line.workingDirectory) -ceq [string]$inputs.workingDirectory) { $bound = $true }
            }
        }
        if (-not $sameCommand) { Set-HarnessCliRecordRefusal -Run $Run -Message 'the command is not an approved -Verify line of the check (D-613: equal, ordinal).'; return $null }
        if (-not $bound) { Set-HarnessCliRecordRefusal -Run $Run -Message "'-WorkingDirectory' is not the working directory of that approved -Verify line (default '.')."; return $null }
    }

    # The items the check saw (paths[]) and the -Applied rules.
    $items = @($checkDocument.paths | Where-Object { $null -ne $_ })
    $byPath = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $items) { if (-not $byPath.ContainsKey([string]$item.path)) { $byPath.Add([string]$item.path, $item) } }
    $appliedSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($path in @($inputs.applied)) {
        if (-not $byPath.ContainsKey($path)) { Set-HarnessCliRecordRefusal -Run $Run -Message ("'-Applied' names a path that is not in the proposal: " + $path); return $null }
        if ($byPath[$path].protected -eq $true) { Set-HarnessCliRecordRefusal -Run $Run -Message ("'-Applied' holds the protected change item " + [string]$byPath[$path].path + '; it never joins an application (D-603).'); return $null }
        [void]$appliedSet.Add($path)
    }
    foreach ($item in $items) {
        if (([string]$item.kind) -ceq 'file' -and -not $appliedSet.Contains([string]$item.path)) {
            Set-HarnessCliRecordRefusal -Run $Run -Message ("'-Applied' misses the proposal file " + [string]$item.path + ' (D-604: every files[] path or none).')
            return $null
        }
    }
    $root = Get-HarnessProposalCanonicalRoot -TargetRoot $Run.TargetPath
    $applied = New-Object 'System.Collections.Generic.List[object]'
    foreach ($item in $items) {
        if (-not $appliedSet.Contains([string]$item.path)) { continue }
        $rules = Test-HarnessProposalPathRules -Root $root -Path ([string]$item.path)
        if ($null -ne $rules.issue) { Set-HarnessCliRecordRefusal -Run $Run -Message ("'-Applied' path " + [string]$item.path + ' fails the FR-502 path rules now (' + [string]$rules.issue.code + ').'); return $null }
        if (-not $rules.state.exists -or $rules.state.isDirectory) { Set-HarnessCliRecordRefusal -Run $Run -Message ("'-Applied' path " + [string]$item.path + ' does not exist now as a file.'); return $null }
        $bytes = $null
        try { $bytes = Read-HarnessApplicationFileBytes -FullPath $rules.state.fullPath }
        catch { Set-HarnessCliRecordRefusal -Run $Run -Message ("'-Applied' path " + [string]$item.path + ' cannot be read now (locked or access denied).'); return $null }
        $applied.Add([pscustomobject]@{ item = $item; bytes = $bytes })
    }

    # The application record so far and the application of this backup set (D-611).
    $recordPath = Join-Path (Get-HarnessCliChangesDirectory -TargetPath $Run.TargetPath) ($Run.RunId + '.json')
    $written = @(@(Get-HarnessCliOptionalMember -Object $application -Name 'records') | Where-Object { $null -ne $_ -and $null -ne $_.sha256 })
    $previous = @()
    if ($written.Count -gt 0) {
        $document = $null
        if ([System.IO.File]::Exists($recordPath)) {
            try { $document = ConvertFrom-Json -InputObject (Read-HarnessTextFile -Path $recordPath) -ErrorAction Stop } catch { $document = $null }
        }
        if ($null -eq $document -or $null -eq $document.PSObject.Properties['applications'] -or ([string]$document.runId) -cne $Run.RunId) {
            Set-HarnessCliRecordRefusal -Run $Run -Message ('the application record .ai-harness\changes\' + $Run.RunId + '.json written by an earlier record is missing or not valid.')
            return $null
        }
        $previous = @($document.applications | Where-Object { $null -ne $_ })
    }
    $existing = $null
    foreach ($entry in $previous) { if ((Test-HarnessCliJsonInteger $entry.backupSet) -and [int]$entry.backupSet -eq $set) { $existing = $entry } }
    if ($null -ne $existing) {
        $firstSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($entry in @($existing.applied)) { if ($null -ne $entry) { [void]$firstSet.Add([string]$entry.path) } }
        if (-not $firstSet.SetEquals($appliedSet)) { Set-HarnessCliRecordRefusal -Run $Run -Message 'applied set differs from the first record of this application.'; return $null }
        if (([string]$existing.applicationApprovedBy) -cne [string]$inputs.approvedBy) { Set-HarnessCliRecordRefusal -Run $Run -Message "'-ApprovedBy' differs from the first record of this application (D-609)."; return $null }
    }
    return [pscustomobject]@{
        check          = $check
        checkDocument  = $checkDocument
        laterNotPassed = [bool]$found.laterNotPassed
        set            = $set
        proposal       = $proposal
        verify         = $verify
        items          = $items
        applied        = @($applied.ToArray())
        appliedSet     = $appliedSet
        previous       = $previous
        existing       = $existing
        recordPath     = $recordPath
    }
}

# specApproval of FR-606: the approval record of the name, read only, when it still names
# the revision and spec hash the develop run used (the rule of check step 2); else null
# values and the warning approval_changed.
function Get-HarnessCliRecordSpecApproval {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$Manifest, [Parameter(Mandatory = $true)]$Warnings)

    $used = $Manifest.request.approval
    try {
        $file = Get-HarnessCliApprovalFile -TargetPath $Run.TargetPath -Name $Run.Name
        if ([System.IO.File]::Exists($file) -and -not (Test-HarnessCliReparsePoint -Path $file) -and (New-Object System.IO.FileInfo($file)).Length -le $script:HarnessApprovalMaxBytes) {
            $bytes = [System.IO.File]::ReadAllBytes($file)
            $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes)
            if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
            $record = ConvertFrom-Json -InputObject $text -ErrorAction Stop
            if ((Test-HarnessCliJsonInteger $record.revision) -and (Test-HarnessCliJsonInteger $used.specRevision) -and [long]$record.revision -eq [long]$used.specRevision -and ([string]$record.specSha256) -ceq [string]$used.specSha256) {
                return [ordered]@{ sha256 = (Get-HarnessProposalBytesSha256 -Bytes $bytes); approvedBy = [string]$record.approvedBy; approvedAtUtc = [string]$record.approvedAtUtc }
            }
        }
    }
    catch { }
    $Warnings.Add([pscustomobject][ordered]@{ code = 'approval_changed'; path = $null })
    return [ordered]@{ sha256 = $null; approvedBy = $null; approvedAtUtc = $null }
}

# FR-604 steps 1 to 6 (after RUN_ID): re-hash, entry, status, the application record, the
# manifest.
function Invoke-HarnessCliRecordSteps {
    param([Parameter(Mandatory = $true)]$Run, [Parameter(Mandatory = $true)]$State, [Parameter(Mandatory = $true)]$Manifest)

    $inputs = $Run.Inputs
    $startedAtUtc = Get-HarnessUtcTimestamp
    $warnings = New-Object 'System.Collections.Generic.List[object]'
    if ($State.laterNotPassed) { $warnings.Add([pscustomobject][ordered]@{ code = 'later_check_not_passed'; path = $null }) }
    $root = Get-HarnessProposalCanonicalRoot -TargetRoot $Run.TargetPath

    # The proposal's files[] by path, and the backup set (F-22).
    $proposalFiles = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in @($State.proposal.document.files)) { if ($null -ne $entry -and -not $proposalFiles.ContainsKey([string]$entry.path)) { $proposalFiles.Add([string]$entry.path, $entry) } }
    $setDirectory = Join-Path (Join-Path $Run.RunPath 'backup') ([string]$State.set)
    $indexPath = Join-Path $setDirectory 'index.json'
    $backupBytes = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::OrdinalIgnoreCase)
    $index = $null
    if ([System.IO.File]::Exists($indexPath)) {
        if ((Get-HarnessFileSha256 -Path $indexPath) -cne [string]$State.check.backup.indexSha256) { $warnings.Add([pscustomobject][ordered]@{ code = 'backup_changed'; path = $null }) }
        try { $index = ConvertFrom-Json -InputObject (Read-HarnessTextFile -Path $indexPath) -ErrorAction Stop } catch { $index = $null }
    }
    else { $warnings.Add([pscustomobject][ordered]@{ code = 'backup_changed'; path = $null }) }
    if ($null -ne $index) {
        foreach ($entry in @($index.entries)) {
            if ($null -eq $entry -or $null -eq $entry.backupFile) { continue }
            $name = [string]$entry.backupFile
            $path = Join-Path $setDirectory $name
            $same = $false
            if ($name -cmatch '\A[FC][0-9]{2,3}\.bin\z' -and [System.IO.File]::Exists($path)) {
                try {
                    $bytes = Read-HarnessApplicationFileBytes -FullPath $path
                    $same = ((Get-HarnessProposalBytesSha256 -Bytes $bytes) -ceq [string]$entry.sha256)
                    if ($same -and -not $backupBytes.ContainsKey([string]$entry.path)) { $backupBytes.Add([string]$entry.path, $bytes) }
                }
                catch { $same = $false }
            }
            if (-not $same) { $warnings.Add([pscustomobject][ordered]@{ code = 'backup_changed'; path = [string]$entry.path }) }
        }
    }
    elseif ([System.IO.File]::Exists($indexPath)) { $warnings.Add([pscustomobject][ordered]@{ code = 'backup_changed'; path = $null }) }

    # Step 1: the applied paths.
    $applied = New-Object 'System.Collections.Generic.List[object]'
    foreach ($pair in @($State.applied)) {
        $item = $pair.item
        $bytes = [byte[]]$pair.bytes
        $path = [string]$item.path
        $kind = [string]$item.kind
        $action = [string]$item.action
        $afterSha = Get-HarnessProposalBytesSha256 -Bytes $bytes
        $afterEndings = Get-HarnessApplicationLineEndings -Bytes $bytes
        $proposalBytes = $null
        $proposalEntry = $null
        if ($kind -ceq 'file' -and $proposalFiles.ContainsKey($path)) {
            $proposalEntry = $proposalFiles[$path]
            $proposalBytes = [byte[]]$State.proposal.contents[[int]$proposalEntry.index]
        }
        $origin = Get-HarnessApplicationOrigin -Kind $kind -AppliedBytes $bytes -ProposalBytes $proposalBytes
        if ($origin -ceq 'proposal-modified') { $warnings.Add([pscustomobject][ordered]@{ code = 'applied_differs_from_proposal'; path = $path }) }
        if ($item.existed -eq $true -and ([string]$item.sha256) -ceq $afterSha) { $warnings.Add([pscustomobject][ordered]@{ code = 'applied_unchanged'; path = $path }) }
        if ($action -ceq 'replace') {
            if ($null -ne $proposalEntry -and ([string]$proposalEntry.currentLineEndings) -cne $afterEndings) { $warnings.Add([pscustomobject][ordered]@{ code = 'line_endings_changed'; path = $path }) }
            if ($backupBytes.ContainsKey($path) -and ((Test-HarnessApplicationBom -Bytes ([byte[]]$backupBytes[$path])) -ne (Test-HarnessApplicationBom -Bytes $bytes))) { $warnings.Add([pscustomobject][ordered]@{ code = 'bom_changed'; path = $path }) }
        }
        elseif ($action -ceq 'create' -and (Test-HarnessApplicationBom -Bytes $bytes)) { $warnings.Add([pscustomobject][ordered]@{ code = 'bom_changed'; path = $path }) }
        $beforeSha = $null
        $beforeEndings = $null
        if ($item.existed -eq $true) { $beforeSha = $item.sha256; $beforeEndings = $item.lineEndings }
        $applied.Add([ordered]@{ path = $path; kind = $kind; action = $action; origin = $origin; beforeSha256 = $beforeSha; afterSha256 = $afterSha; beforeLineEndings = $beforeEndings; afterLineEndings = $afterEndings })
    }

    # Step 2: the change items not applied (F-08), protected ones included.
    $notApplied = New-Object 'System.Collections.Generic.List[object]'
    foreach ($item in @($State.items)) {
        if (([string]$item.kind) -cne 'change' -or $State.appliedSet.Contains([string]$item.path)) { continue }
        $path = [string]$item.path
        $notApplied.Add([ordered]@{ path = $path; kind = 'change'; protected = ($item.protected -eq $true) })
        $nowSha = $null
        $changed = $false
        try {
            $rules = Test-HarnessProposalPathRules -Root $root -Path $path -SkipProtected
            if ($null -ne $rules.issue) { $changed = $true }
            elseif ($rules.state.exists -and -not $rules.state.isDirectory) { $nowSha = (Read-HarnessApplicationFileState -FullPath $rules.state.fullPath).sha256 }
            elseif ($rules.state.exists) { $changed = $true }
        }
        catch { $changed = $true }
        if (-not $changed -and ([string]$nowSha) -cne ([string]$item.sha256)) { $changed = $true }
        if ($changed) { $warnings.Add([pscustomobject][ordered]@{ code = 'not_applied_changed'; path = $path }) }
    }

    # Step 4: one verification entry, only with a command.
    $recordAttempts = @()
    $application = Get-HarnessCliOptionalMember -Object $Manifest -Name 'application'
    foreach ($record in @(Get-HarnessCliOptionalMember -Object $application -Name 'records')) {
        if ($null -ne $record -and (Test-HarnessCliJsonInteger $record.attempt)) { $recordAttempts += [int]$record.attempt }
    }
    $attempt = 1
    foreach ($value in $recordAttempts) { if ($value -ge $attempt) { $attempt = $value + 1 } }
    $recordedAtUtc = Get-HarnessUtcTimestamp
    $entry = $null
    if ($null -ne $inputs.command) {
        $entry = [ordered]@{
            command          = [string]$inputs.command
            workingDirectory = [string]$inputs.workingDirectory
            exitCode         = [int]$inputs.exitCode
            executor         = [string]$inputs.executor
            trust            = 'verified-by-command'
            backupSet        = [int]$State.set
            recordedAtUtc    = $recordedAtUtc
            recordAttempt    = [int]$attempt
        }
    }

    # Step 5: the verification status over the application's entries.
    $entries = New-Object 'System.Collections.Generic.List[object]'
    $first = $State.existing
    if ($null -ne $first -and $null -ne $first.verification) {
        foreach ($old in @($first.verification.entries)) { if ($null -ne $old) { $entries.Add((ConvertTo-HarnessPlainData -Value $old)) } }
    }
    if ($null -ne $entry) { $entries.Add($entry) }
    $status = Get-HarnessApplicationVerificationStatus -Lines @($State.verify) -Entries @($entries.ToArray())

    # Step 6: the application record, then the manifest.
    $warningList = @($warnings.ToArray() | ForEach-Object { [ordered]@{ code = [string]$_.code; path = $_.path } })
    $specApprovalWarnings = New-Object 'System.Collections.Generic.List[object]'
    $specApproval = Get-HarnessCliRecordSpecApproval -Run $Run -Manifest $Manifest -Warnings $specApprovalWarnings
    foreach ($warning in $specApprovalWarnings) { $warningList += , ([ordered]@{ code = [string]$warning.code; path = $warning.path }) }
    $applicationEntry = [ordered]@{
        backupSet             = [int]$State.set
        check                 = [ordered]@{ attempt = [int]$State.check.attempt; endedAtUtc = [string]$State.check.endedAtUtc }
        applicationApprovedBy = [string]$inputs.approvedBy
        executor              = [string]$inputs.executor
        applied               = @($applied.ToArray())
        notApplied            = @($notApplied.ToArray())
        verification          = [ordered]@{
            status   = [string]$status.status
            basis    = 'reported-by-executor'
            commands = @($State.verify | ForEach-Object { [ordered]@{ workingDirectory = [string]$_.workingDirectory; command = [string]$_.command } })
            entries  = @($entries.ToArray())
        }
        warnings              = $warningList
        firstRecordedAtUtc    = $recordedAtUtc
        lastRecordedAtUtc     = $recordedAtUtc
    }
    if ($null -ne $first) {
        $applicationEntry.executor = [string]$first.executor
        $applicationEntry.firstRecordedAtUtc = [string]$first.firstRecordedAtUtc
    }
    $applications = New-Object 'System.Collections.Generic.List[object]'
    foreach ($old in @($State.previous)) {
        if ((Test-HarnessCliJsonInteger $old.backupSet) -and [int]$old.backupSet -eq [int]$State.set) { continue }
        $applications.Add((ConvertTo-HarnessPlainData -Value $old))
    }
    $applications.Add($applicationEntry)
    $sorted = @($applications.ToArray() | Sort-Object -Property @{ Expression = { [int]$_['backupSet'] } })
    $spec = $State.proposal.document.spec
    $harness = Get-HarnessCliOptionalMember -Object $Manifest -Name 'harness'
    $header = [ordered]@{
        runId         = $Run.RunId
        spec          = [ordered]@{ name = $spec.name; revision = $spec.revision; file = $spec.file; sha256 = $spec.sha256 }
        specApproval  = $specApproval
        proposal      = [ordered]@{ sha256 = [string]$Manifest.proposal.sha256; status = [string]$Manifest.proposal.status }
        harness       = [ordered]@{ gitCommit = (Get-HarnessCliOptionalMember -Object $harness -Name 'gitCommit'); gitDirty = (Get-HarnessCliOptionalMember -Object $harness -Name 'gitDirty') }
        recordAttempt = [int]$attempt
        recordedAtUtc = $recordedAtUtc
    }
    $document = New-HarnessApplicationRecordDocument -Header $header -Applications $sorted

    foreach ($warning in $warningList) { Write-Output ('WARNING: ' + [string]$warning.code + ' ' + (Format-HarnessCliCheckPath -Path ([string]$warning.path))) }

    $recordRelative = '.ai-harness/changes/' + $Run.RunId + '.json'
    $recordSha = $null
    $writeError = $null
    try {
        [void][System.IO.Directory]::CreateDirectory((Get-HarnessCliChangesDirectory -TargetPath $Run.TargetPath))
        Write-HarnessManifest -Path $State.recordPath -Manifest $document
        $recordSha = Get-HarnessFileSha256 -Path $State.recordPath
    }
    catch { $writeError = 'the application record could not be written: <target>\.ai-harness\changes\' + $Run.RunId + '.json' }

    $exitCode = 0
    $runError = $null
    if ($null -ne $writeError) { $exitCode = 2; $runError = [ordered]@{ category = 'stage_failed'; message = $writeError } }
    elseif (([string]$status.status) -ceq 'failed') { $exitCode = 1; $runError = [ordered]@{ category = 'validation_failed'; message = ('verification command exit ' + [int]$status.failedExitCode) } }
    elseif (([string]$status.status) -ceq 'incomplete') { $exitCode = 3; $runError = [ordered]@{ category = 'needs_human_input'; message = ('verification incomplete: ' + [int]$status.recorded + ' of ' + [int]$status.total + ' commands recorded') } }
    elseif (([string]$status.status) -ceq 'not_verified') { $exitCode = 3; $runError = [ordered]@{ category = 'needs_human_input'; message = 'application not verified' } }

    # FR-607: the develop manifest gains a records[] entry, the status, the entry and the
    # application-record artifact (only when the record was written); nothing else changes.
    try {
        $read = Read-HarnessCliRunManifest -ManifestPath $Run.ManifestPath
        if (-not $read.ok) { throw 'the develop manifest cannot be read again.' }
        $plain = ConvertTo-HarnessPlainData -Value $read.manifest
        $applicationPlain = $plain['application']
        $records = New-Object 'System.Collections.Generic.List[object]'
        foreach ($old in @($applicationPlain['records'])) { if ($null -ne $old) { $records.Add($old) } }
        $verificationStatus = $null
        $recordFile = $null
        if ($null -eq $writeError) { $verificationStatus = [string]$status.status; $recordFile = $recordRelative }
        $records.Add([ordered]@{
                attempt            = [int]$attempt
                backupSet          = [int]$State.set
                startedAtUtc       = $startedAtUtc
                endedAtUtc         = (Get-HarnessUtcTimestamp)
                exitCode           = [int]$exitCode
                error              = $runError
                applied            = [int]$applied.Count
                notApplied         = [int]$notApplied.Count
                verificationStatus = $verificationStatus
                file               = $recordFile
                sha256             = $recordSha
            })
        $applicationPlain['records'] = @($records.ToArray())
        if ($null -eq $writeError) {
            $applicationPlain['status'] = 'recorded_' + [string]$status.status
            $verification = New-Object 'System.Collections.Generic.List[object]'
            foreach ($old in @($plain['verification'])) { if ($null -ne $old) { $verification.Add($old) } }
            if ($null -ne $entry) { $verification.Add($entry) }
            $plain['verification'] = @($verification.ToArray())
            $artifacts = New-Object 'System.Collections.Generic.List[object]'
            foreach ($artifact in @($plain['artifacts'])) { if ($null -ne $artifact -and ([string]$artifact['role']) -cne 'application-record') { $artifacts.Add($artifact) } }
            $artifacts.Add([ordered]@{ role = 'application-record'; root = 'target'; path = $recordRelative; sha256 = $recordSha; trust = 'deterministic-check' })
            $plain['artifacts'] = @($artifacts.ToArray())
        }
        $plain['application'] = $applicationPlain
        Write-HarnessManifest -Path $Run.ManifestPath -Manifest $plain
    }
    catch {
        if ($null -eq $writeError) { $exitCode = 2; $runError = [ordered]@{ category = 'stage_failed'; message = 'the develop manifest could not be written after the application record.' } }
    }
    $Run.ExitCode = $exitCode
    $Run.Error = $runError
}

# After the preconditions: the artifact lock, the state under the lock (a refusal writes
# nothing), RUN_ID, the steps.
function Invoke-HarnessCliRecordRun {
    param([Parameter(Mandatory = $true)]$Run)

    $name = [string]$Run.Name
    $Run.ArtifactLock = Enter-HarnessArtifactLock -TargetPath $Run.TargetPath -Name $name
    if (-not $Run.ArtifactLock.Acquired) {
        $Run.Error = [ordered]@{ category = 'artifact_in_use'; message = (Get-HarnessArtifactLockMessage -State $Run.ArtifactLock -Name $name) }
        return
    }
    $read = Read-HarnessCliRunManifest -ManifestPath $Run.ManifestPath
    if (-not $read.ok) { Set-HarnessCliRecordRefusal -Run $Run -Message ("the manifest of run '" + $Run.RunId + "' is missing, unreadable or not valid."); return }
    $state = Get-HarnessCliRecordState -Run $Run -Manifest $read.manifest
    if ($null -eq $state) { return }
    $Run.Started = $true
    Write-Output ('RUN_ID: ' + $Run.RunId)
    Invoke-HarnessCliRecordSteps -Run $Run -State $state -Manifest $read.manifest
}

function Invoke-HarnessCommandRecord {
    param($Command, $Options, $Context)

    $root = [string]$Context.HarnessRoot
    $pre = Test-HarnessCliRecordArguments -Options $Options
    if ($pre.ok) { $pre = Test-HarnessCliProposalCheckRun -Options $Options -HarnessRoot $root }
    $inputs = $null
    if ($pre.ok) {
        $inputs = Test-HarnessCliRecordInputs -Options $Options -TargetPath ([string]$pre.targetPath)
        if (-not $inputs.ok) { $pre = $inputs }
    }
    if (-not $pre.ok) {
        Write-HarnessCliError -Token ([string]$pre.category) -Text ([string]$pre.message)
        $Context.ExitCode = [int]$pre.exitCode
        return
    }
    $harnessRecordRun = @{
        Root         = $root
        RunId        = [string]$pre.runId
        RunPath      = [string]$pre.runPath
        ManifestPath = [string]$pre.manifestPath
        TargetPath   = [string]$pre.targetPath
        Name         = [string]$pre.name
        Inputs       = $inputs
        ArtifactLock = $null
        Started      = $false
        ExitCode     = 2
        Error        = $null
    }
    try { Invoke-HarnessCliRecordRun -Run $harnessRecordRun }
    catch {
        $harnessRecordRun.ExitCode = 2
        $harnessRecordRun.Error = [ordered]@{ category = 'internal_error'; message = (Get-HarnessCliTokenText -Message ([string]$_.Exception.Message) -Token 'internal_error') }
    }
    finally { Exit-HarnessArtifactLock -State $harnessRecordRun.ArtifactLock }

    if (-not $harnessRecordRun.Started) {
        $category = 'internal_error'
        $text = 'The record failed before it started.'
        if ($null -ne $harnessRecordRun.Error) { $category = [string]$harnessRecordRun.Error.category; $text = [string]$harnessRecordRun.Error.message }
        Write-HarnessCliError -Token $category -Text $text
        $Context.ExitCode = 2
        return
    }
    if ($harnessRecordRun.ExitCode -ne 0) {
        $category = 'internal_error'
        $text = 'The record failed.'
        if ($null -ne $harnessRecordRun.Error) { $category = [string]$harnessRecordRun.Error.category; $text = [string]$harnessRecordRun.Error.message }
        Write-HarnessCliError -Token $category -Text $text
    }
    Write-Output ('MANIFEST: ' + $harnessRecordRun.ManifestPath)
    $Context.ExitCode = [int]$harnessRecordRun.ExitCode
}

# ---------------------------------------------------------------------------
# The entry point
# ---------------------------------------------------------------------------

# The stage scripts of a run: the real ones of <root>\scripts, each replaced by the
# absolute path of a mock given in -StageScripts (keys: runner, validator, reviewer,
# reviser, scan, context).
function Resolve-HarnessCliStageScripts {
    param([AllowNull()]$StageScripts, [Parameter(Mandatory = $true)][string]$HarnessRoot)

    $scripts = Join-Path $HarnessRoot 'scripts'
    $resolved = @{
        runner    = (Join-Path $scripts 'run-agent.ps1')
        validator = (Join-Path $scripts 'validate-spec.ps1')
        reviewer  = (Join-Path $scripts 'review-spec.ps1')
        reviser   = (Join-Path $scripts 'revise-spec.ps1')
        scan      = (Join-Path $scripts 'scan-repository.ps1')
        context   = (Join-Path $scripts 'build-context.ps1')
        developer = (Join-Path $scripts 'propose-change.ps1')
    }
    if ($null -ne $StageScripts) {
        if (-not ($StageScripts -is [System.Collections.IDictionary])) { throw 'invalid_arguments: -StageScripts must be a dictionary.' }
        foreach ($key in @($StageScripts.Keys)) {
            $known = $null
            foreach ($candidate in $script:HarnessCliStageScriptKeys) {
                if ([string]::Equals($candidate, [string]$key, [System.StringComparison]::OrdinalIgnoreCase)) { $known = $candidate }
            }
            if ($null -eq $known) { throw ("invalid_arguments: -StageScripts has an unknown key '" + (Format-HarnessIdForMessage -Id ([string]$key)) + "'.") }
            $resolved[$known] = [string]$StageScripts[$key]
        }
    }
    return $resolved
}

# Runs one command: validates it, calls its handler and sets -Result.exitCode (0 to 4).
# Output goes to the success stream; nothing is printed before the validation succeeds
# except the single "ERROR: invalid_arguments:" line of a failure.
function Invoke-HarnessCli {
    param(
        [AllowNull()][AllowEmptyString()][string]$Command = '',
        [AllowNull()]$Options = $null,
        [AllowNull()]$StageScripts = $null,
        [AllowNull()][scriptblock]$Hook = $null,
        [hashtable]$Result = $null,
        [AllowNull()][string]$ContextFile = $null
    )

    if ($null -eq $Result) { $Result = @{} }
    $Result.exitCode = 2
    try {
        $root = Get-HarnessCliRoot
        $validated = Test-HarnessCliInvocation -Command $Command -Options $Options -HarnessRoot $root
        if (-not $validated.ok) {
            Write-HarnessCliError -Token 'invalid_arguments' -Text $validated.message
            return
        }
        $scripts = $null
        try { $scripts = Resolve-HarnessCliStageScripts -StageScripts $StageScripts -HarnessRoot $root }
        catch {
            Write-HarnessCliError -Token 'invalid_arguments' -Text (Get-HarnessCliTokenText -Message $_.Exception.Message -Token 'invalid_arguments')
            return
        }
        $context = @{ HarnessRoot = $root; StageScripts = $scripts; Hook = $Hook; ExitCode = 2; ContextFile = $ContextFile }
        $handler = [string]$script:HarnessCliHandlers[$validated.command]
        & $handler -Command $validated.command -Options $validated.options -Context $context
        $Result.exitCode = [int]$context.ExitCode
    }
    catch {
        Write-HarnessCliError -Token 'internal_error' -Text ([string]$_.Exception.Message)
        $Result.exitCode = 2
    }
}
