# Application library (Phase 6 package A: FR-602 check part, FR-607 documents; D-605,
# D-608, D-613). Package B adds the record part (FR-604, FR-606) to this file.
#
# Dot-sourced by lib\cli.ps1 after proposal.ps1 (it reuses the FR-502 path rules of
# Test-HarnessProposalPathRules and the content file names). Windows PowerShell 5.1, ASCII
# only. Nothing here runs a command, calls a model, runs git or writes into a target:
# the functions are pure, except Read-HarnessApplicationFileState (reads one file,
# FileAccess.Read with FileShare.ReadWrite), Test-HarnessApplicationVerifyFile (reads the
# -Verify file and the attributes of its working directories) and
# Copy-HarnessApplicationBackupFile (copies one target file byte for byte into a backup
# set under runs\<id>\backup\<n>\, which the caller names).
#
#   Command text and -Verify (D-613)
#     Test-HarnessApplicationCommandText      the -Command character rules of FR-604
#     ConvertFrom-HarnessApplicationVerifyText  the -Verify lines: <workingDirectory>|<command>
#     Test-HarnessApplicationVerifyFile       location, size, UTF-8, lines, directories
#   Items and conflicts (FR-602 steps 3 and 4; F-01, F-20)
#     Get-HarnessApplicationItems             files[] and change items (described files dropped)
#     Get-HarnessApplicationFileConflict      missing, stale, exists, create_over_directory
#     Get-HarnessApplicationChangeConflict    change_is_directory
#     Find-HarnessApplicationContextRecord    the context.files[] record of a path
#     Test-HarnessApplicationContextChanged   change_context_changed
#     Get-HarnessApplicationSizeConflicts     backup_too_large (D-605, F-14)
#   Files and documents
#     Get-HarnessApplicationLineEndings       lf, crlf, mixed, none (as proposal.ps1)
#     Read-HarnessApplicationFileState        sha256, sizeBytes, lineEndings of one file
#     Copy-HarnessApplicationBackupFile       one byte-for-byte copy, returns the copy's hash
#     Get-HarnessApplicationStatus            the manifest's application.status of a check
#     New-HarnessApplicationCheckDocument     runs\<id>\application\check-<k>.json
#   Record (package B: FR-604, FR-606, FR-607; D-603, D-604, D-606, D-610, D-611, D-613)
#     ConvertTo-HarnessApplicationExitCode    the -ExitCode rule (32-bit signed integer)
#     ConvertFrom-HarnessApplicationCommandFileBytes  one line of a -CommandFile
#     Test-HarnessApplicationCommandFile      location, size, UTF-8, one line
#     Test-HarnessApplicationWorkingDirectory '.' or an existing directory of the target
#     ConvertFrom-HarnessApplicationAppliedText  the -Applied list (form, duplicates)
#     Find-HarnessApplicationRecordCheck      the latest passing apply check (FR-604)
#     Read-HarnessApplicationFileBytes        the bytes of one file (FileAccess.Read)
#     Test-HarnessApplicationBom              a leading UTF-8 BOM
#     Get-HarnessApplicationComparableBytes   BOM removed, CRLF -> LF (D-610)
#     Get-HarnessApplicationOrigin            proposal, proposal-modified, claude
#     Get-HarnessApplicationVerificationStatus  failed, not_verified, verified, incomplete
#     New-HarnessApplicationRecordDocument    <target>\.ai-harness\changes\<runId>.json

# D-605 (F-14): the size limits of a backup set.
$script:HarnessApplicationMaxPathBytes = [long]10485760
$script:HarnessApplicationMaxTotalBytes = [long]52428800

# FR-602 -Verify and FR-604 -Command limits.
$script:HarnessApplicationVerifyMaxBytes = 16384
$script:HarnessApplicationVerifyMaxLines = 10
$script:HarnessApplicationCommandMaxChars = 1000
# FR-604 (F-03): the -CommandFile limit.
$script:HarnessApplicationCommandFileMaxBytes = 4096

# ---------------------------------------------------------------------------
# Command text and the -Verify file (FR-602, FR-604, D-613)
# ---------------------------------------------------------------------------

# The FR-604 -Command rules: 1 to 1,000 characters, no control character (U+0000 to
# U+001F, U+007F) and no bidi control (U+202A to U+202E, U+2066 to U+2069). Returns $null
# when the text passes, else a fixed reason code. The text is never run (NFR-603).
function Test-HarnessApplicationCommandText {
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return 'empty' }
    if ($Text.Length -gt $script:HarnessApplicationCommandMaxChars) { return 'too_long' }
    foreach ($c in $Text.ToCharArray()) {
        $code = [int]$c
        if ($code -le 0x1F -or $code -eq 0x7F) { return 'control_character' }
        if (($code -ge 0x202A -and $code -le 0x202E) -or ($code -ge 0x2066 -and $code -le 0x2069)) { return 'bidi_control' }
    }
    return $null
}

function New-HarnessApplicationVerifyFailure {
    param([Parameter(Mandatory = $true)][string]$Message)
    return [pscustomobject]@{ ok = $false; message = $Message; lines = @() }
}

# The lines of a -Verify text (FR-602, D-613). A leading BOM is removed; lines end in LF or
# CRLF; blank lines (empty or white space only) are ignored. Each other line is
# <workingDirectory>|<command>, split at the first '|'. workingDirectory is '.' or a relative
# path of FR-502 rule 1 form with '/' separators; command follows the -Command rules;
# neither part has leading or trailing white space; no two lines are equal; 1 to 10 lines.
# Result { ok, message, lines[] { workingDirectory, command } }; the message is fixed
# wording plus a line number, never the text of a line. Pure: nothing is read.
function ConvertFrom-HarnessApplicationVerifyText {
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ($null -eq $Text) { $Text = '' }
    if ($Text.Length -gt 0 -and $Text[0] -eq [char]0xFEFF) { $Text = $Text.Substring(1) }
    $lines = New-Object 'System.Collections.Generic.List[object]'
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $number = 0
    foreach ($raw in $Text.Split([char]10)) {
        $number++
        $line = $raw
        if ($line.EndsWith([string][char]13, [System.StringComparison]::Ordinal)) { $line = $line.Substring(0, $line.Length - 1) }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $where = '-Verify line ' + $number
        $bar = $line.IndexOf([char]'|')
        if ($bar -lt 0) { return (New-HarnessApplicationVerifyFailure ($where + " has no '|' between the working directory and the command.")) }
        $directory = $line.Substring(0, $bar)
        $command = $line.Substring($bar + 1)
        if ($directory.Length -eq 0) { return (New-HarnessApplicationVerifyFailure ($where + ' has an empty working directory.')) }
        foreach ($part in @($directory, $command)) {
            if ($part.Length -gt 0 -and ([char]::IsWhiteSpace($part[0]) -or [char]::IsWhiteSpace($part[$part.Length - 1]))) {
                return (New-HarnessApplicationVerifyFailure ($where + ' has leading or trailing white space in the working directory or the command.'))
            }
        }
        if ($directory -cne '.') {
            if ($directory.IndexOf([char]'\') -ge 0) { return (New-HarnessApplicationVerifyFailure ($where + " has a '\' in the working directory; use '/' as the separator.")) }
            if ($null -ne (Test-HarnessProposalPathForm -Path $directory)) { return (New-HarnessApplicationVerifyFailure ($where + " has a working directory that is not '.' or a relative path inside the target.")) }
        }
        $commandIssue = Test-HarnessApplicationCommandText -Text $command
        if ($null -ne $commandIssue) { return (New-HarnessApplicationVerifyFailure ($where + ' has a command that breaks the -Command rules (' + $commandIssue + ').')) }
        if (-not $seen.Add($line)) { return (New-HarnessApplicationVerifyFailure ($where + ' repeats an earlier line.')) }
        $lines.Add([pscustomobject][ordered]@{ workingDirectory = $directory; command = $command })
        if ($lines.Count -gt $script:HarnessApplicationVerifyMaxLines) { return (New-HarnessApplicationVerifyFailure ('-Verify holds more than ' + $script:HarnessApplicationVerifyMaxLines + ' lines.')) }
    }
    if ($lines.Count -eq 0) { return (New-HarnessApplicationVerifyFailure '-Verify holds no line.') }
    return [pscustomobject]@{ ok = $true; message = $null; lines = @($lines.ToArray()) }
}

# True when -Path is -Root or below it (canonical, ordinal, ignoring case).
function Test-HarnessApplicationPathBelow {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Root)

    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd([char]'\')
    $base = [System.IO.Path]::GetFullPath($Root).TrimEnd([char]'\')
    if ([string]::Equals($full, $base, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $full.StartsWith($base + '\', [System.StringComparison]::OrdinalIgnoreCase)
}

# The -Verify file (FR-602): outside the target, <harness>\runs and <harness>\logs, at most
# 16 KB, UTF-8 (BOM removed), the lines of ConvertFrom-HarnessApplicationVerifyText, and
# each working directory other than '.' inside the target, an existing directory, with no
# reparse point on the way. Result { ok, message, lines[] }.
function Test-HarnessApplicationVerifyFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$TargetRoot,
        [Parameter(Mandatory = $true)][string]$HarnessRoot
    )

    foreach ($forbidden in @($TargetRoot, (Join-Path $HarnessRoot 'runs'), (Join-Path $HarnessRoot 'logs'))) {
        if (Test-HarnessApplicationPathBelow -Path $Path -Root $forbidden) { return (New-HarnessApplicationVerifyFailure '-Verify names a file inside the target, runs\ or logs\; write it under TEMP.') }
    }
    if (-not [System.IO.File]::Exists($Path)) { return (New-HarnessApplicationVerifyFailure '-Verify does not name an existing file.') }
    $bytes = $null
    try {
        if ((New-Object System.IO.FileInfo($Path)).Length -gt $script:HarnessApplicationVerifyMaxBytes) { return (New-HarnessApplicationVerifyFailure '-Verify is larger than 16 KB.') }
        $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $memory = New-Object System.IO.MemoryStream
            $stream.CopyTo($memory)
            $bytes = $memory.ToArray()
        }
        finally { $stream.Dispose() }
    }
    catch { return (New-HarnessApplicationVerifyFailure '-Verify cannot be read.') }
    $text = $null
    try { $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes) }
    catch { return (New-HarnessApplicationVerifyFailure '-Verify is not valid UTF-8.') }
    $parsed = ConvertFrom-HarnessApplicationVerifyText -Text $text
    if (-not $parsed.ok) { return $parsed }

    $root = Get-HarnessProposalCanonicalRoot -TargetRoot $TargetRoot
    $number = 0
    foreach ($line in @($parsed.lines)) {
        $number++
        $directory = [string]$line.workingDirectory
        if ($directory -ceq '.') { continue }
        $where = '-Verify entry ' + $number
        if ($null -ne (Test-HarnessProposalPathInside -Root $root -Path $directory)) { return (New-HarnessApplicationVerifyFailure ($where + ' has a working directory outside the target.')) }
        $state = Get-HarnessProposalPathState -Root $root -Path $directory
        if ($null -ne $state.issue) { return (New-HarnessApplicationVerifyFailure ($where + ' has a working directory with a reparse point or a file on the way.')) }
        if (-not $state.exists -or -not $state.isDirectory) { return (New-HarnessApplicationVerifyFailure ($where + ' has a working directory that is not an existing directory of the target.')) }
    }
    return $parsed
}

# ---------------------------------------------------------------------------
# Items, conflicts and size limits (FR-602 steps 3 and 4)
# ---------------------------------------------------------------------------

# The two-digit number of a backup or content file (01, 02, ...).
function Format-HarnessApplicationNumber {
    param([Parameter(Mandatory = $true)][int]$Number)
    return $Number.ToString('00', [System.Globalization.CultureInfo]::InvariantCulture)
}

# The items of a check, in paths[] order: every files[] entry (kind file, action create or
# replace, backup name F<NN>.bin with NN its index), then every change item (kind change,
# action change, backup name C<NN>.bin with NN its 1-based index in changes[]). A changes[]
# entry whose path equals a files[] path (ordinal, ignoring case) is that file's
# description and no item (F-01); later change entries with the path of an earlier one
# collapse into it. protected is set by the caller (step 3). Pure.
function Get-HarnessApplicationItems {
    param([Parameter(Mandatory = $true)]$Document)

    $items = New-Object 'System.Collections.Generic.List[object]'
    $filePaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($file in @($Document.files)) {
        if ($null -eq $file) { continue }
        $index = [int]$file.index
        $items.Add([pscustomobject][ordered]@{
                path          = [string]$file.path
                kind          = 'file'
                action        = [string]$file.action
                number        = $index
                backupName    = ('F' + (Format-HarnessApplicationNumber -Number $index) + '.bin')
                proposalSha   = [string]$file.sha256
                currentSha256 = $file.currentSha256
                protected     = $false
                state         = $null
                existed       = $null
                sha256        = $null
                sizeBytes     = $null
                lineEndings   = $null
            })
        [void]$filePaths.Add([string]$file.path)
    }
    $changePaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $position = 0
    foreach ($change in @($Document.changes)) {
        $position++
        if ($null -eq $change) { continue }
        $path = [string]$change.path
        if ($filePaths.Contains($path)) { continue }
        if (-not $changePaths.Add($path)) { continue }
        $items.Add([pscustomobject][ordered]@{
                path          = $path
                kind          = 'change'
                action        = 'change'
                number        = $position
                backupName    = ('C' + (Format-HarnessApplicationNumber -Number $position) + '.bin')
                proposalSha   = $null
                currentSha256 = $null
                protected     = $false
                state         = $null
                existed       = $null
                sha256        = $null
                sizeBytes     = $null
                lineEndings   = $null
            })
    }
    return @($items.ToArray())
}

# FR-602 step 4 for a files[] path. -Exists and -IsDirectory describe the path now; -Sha256
# is the current file's hash (for a file). Returns a conflict code or $null. Pure.
function Get-HarnessApplicationFileConflict {
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [bool]$Exists,
        [bool]$IsDirectory,
        [AllowNull()][string]$Sha256,
        [AllowNull()][string]$CurrentSha256
    )

    if ($Action -ceq 'replace') {
        if (-not $Exists -or $IsDirectory) { return 'missing' }
        if ([string]::IsNullOrEmpty($Sha256) -or -not [string]::Equals($Sha256, $CurrentSha256, [System.StringComparison]::OrdinalIgnoreCase)) { return 'stale' }
        return $null
    }
    if ($Action -ceq 'create') {
        if ($Exists -and $IsDirectory) { return 'create_over_directory' }
        if ($Exists) { return 'exists' }
        return $null
    }
    throw ('internal_error: unknown proposal action.')
}

# FR-602 step 4 for a change item that is not protected (F-20). Pure.
function Get-HarnessApplicationChangeConflict {
    param([bool]$Exists, [bool]$IsDirectory)

    if ($Exists -and $IsDirectory) { return 'change_is_directory' }
    return $null
}

# The context.files[] record of a target-relative path ('\' read as '/', ordinal, ignoring
# case), or $null. Pure.
function Find-HarnessApplicationContextRecord {
    param([AllowNull()][object[]]$ContextFiles, [Parameter(Mandatory = $true)][string]$Path)

    foreach ($record in @($ContextFiles)) {
        if ($null -eq $record) { continue }
        $candidate = ([string]$record.path).Replace('\', '/')
        if ([string]::Equals($candidate, $Path, [System.StringComparison]::OrdinalIgnoreCase)) { return $record }
    }
    return $null
}

# change_context_changed: the change item is in the context and its file is gone or has
# another SHA-256 than the context recorded. Pure.
function Test-HarnessApplicationContextChanged {
    param([AllowNull()]$Record, [bool]$Exists, [AllowNull()][string]$Sha256)

    if ($null -eq $Record) { return $false }
    if (-not $Exists -or [string]::IsNullOrEmpty($Sha256)) { return $true }
    return (-not [string]::Equals([string]$Record.sha256, $Sha256, [System.StringComparison]::OrdinalIgnoreCase))
}

# D-605 (F-14): -Entries { path, sizeBytes } are the paths to be backed up, in paths[]
# order (sizeBytes 0 or $null for a path that does not exist). Each path larger than
# -MaxPathBytes is the conflict backup_too_large with that path; when the total passes
# -MaxTotalBytes, the first path that crosses it is backup_too_large too (once per path).
# Returns @({ code, subCode, path }). Pure.
function Get-HarnessApplicationSizeConflicts {
    param(
        [AllowNull()][object[]]$Entries,
        [long]$MaxPathBytes = $script:HarnessApplicationMaxPathBytes,
        [long]$MaxTotalBytes = $script:HarnessApplicationMaxTotalBytes
    )

    $conflicts = New-Object 'System.Collections.Generic.List[object]'
    $named = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $total = [long]0
    $crossed = $false
    foreach ($entry in @($Entries)) {
        if ($null -eq $entry) { continue }
        $size = [long]0
        if ($null -ne $entry.sizeBytes) { $size = [long]$entry.sizeBytes }
        $path = [string]$entry.path
        if ($size -gt $MaxPathBytes -and $named.Add($path)) { $conflicts.Add([pscustomobject][ordered]@{ code = 'backup_too_large'; subCode = $null; path = $path }) }
        $total += $size
        if (-not $crossed -and $total -gt $MaxTotalBytes) {
            $crossed = $true
            if ($named.Add($path)) { $conflicts.Add([pscustomobject][ordered]@{ code = 'backup_too_large'; subCode = $null; path = $path }) }
        }
    }
    return @($conflicts.ToArray())
}

# ---------------------------------------------------------------------------
# Files: state, line endings, backup copies
# ---------------------------------------------------------------------------

# lf, crlf, mixed or none, with the rule of Get-HarnessProposalLineEndings (a lone CR
# makes the file mixed), counted with Array.IndexOf so a large file is not walked byte by
# byte in PowerShell.
function Get-HarnessApplicationLineEndings {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$Bytes)

    $crlf = 0; $cr = 0; $lfTotal = 0
    $length = $Bytes.Length
    $at = [System.Array]::IndexOf($Bytes, [byte]13)
    while ($at -ge 0) {
        if ($at + 1 -lt $length -and $Bytes[$at + 1] -eq 10) { $crlf++ } else { $cr++ }
        if ($at + 1 -ge $length) { break }
        $at = [System.Array]::IndexOf($Bytes, [byte]13, $at + 1)
    }
    $at = [System.Array]::IndexOf($Bytes, [byte]10)
    while ($at -ge 0) {
        $lfTotal++
        if ($at + 1 -ge $length) { break }
        $at = [System.Array]::IndexOf($Bytes, [byte]10, $at + 1)
    }
    $lf = $lfTotal - $crlf
    if ($crlf -eq 0 -and $lf -eq 0 -and $cr -eq 0) { return 'none' }
    if ($cr -eq 0 -and $lf -eq 0) { return 'crlf' }
    if ($cr -eq 0 -and $crlf -eq 0) { return 'lf' }
    return 'mixed'
}

# { sha256, sizeBytes, lineEndings } of one file, opened with FileAccess.Read and
# FileShare.ReadWrite. lineEndings is $null for a file larger than the per-path backup
# limit (it is a conflict anyway, and its bytes are hashed from the stream). Throws on any
# read failure (a file held with FileShare.None, access denied): the caller reports it.
function Read-HarnessApplicationFileState {
    param([Parameter(Mandatory = $true)][string]$FullPath)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = New-Object System.IO.FileStream($FullPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $size = [long]$stream.Length
        $lineEndings = $null
        if ($size -le $script:HarnessApplicationMaxPathBytes) {
            $memory = New-Object System.IO.MemoryStream
            $stream.CopyTo($memory)
            $bytes = $memory.ToArray()
            $hash = $sha.ComputeHash($bytes)
            $lineEndings = Get-HarnessApplicationLineEndings -Bytes $bytes
            $size = [long]$bytes.Length
        }
        else { $hash = $sha.ComputeHash($stream) }
        return [pscustomobject][ordered]@{ sha256 = (ConvertTo-HarnessHex -Bytes $hash); sizeBytes = $size; lineEndings = $lineEndings }
    }
    finally {
        $stream.Dispose()
        $sha.Dispose()
    }
}

# Copies -Source byte for byte to -Destination (a new file: FileMode.CreateNew, so a
# backup file is never overwritten) and returns the SHA-256 of the copy. -Destination must
# lie below -SetDirectory (the backup set under runs\<id>\backup\<n>\): this library writes
# nowhere else. Throws on any failure.
function Copy-HarnessApplicationBackupFile {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$SetDirectory
    )

    $parent = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($Destination))
    if (-not [string]::Equals($parent.TrimEnd([char]'\'), [System.IO.Path]::GetFullPath($SetDirectory).TrimEnd([char]'\'), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'internal_error: a backup copy must be written into its backup set folder.'
    }
    $reader = New-Object System.IO.FileStream($Source, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $writer = New-Object System.IO.FileStream($Destination, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $reader.CopyTo($writer)
            $writer.Flush($true)
        }
        finally { $writer.Dispose() }
    }
    finally { $reader.Dispose() }
    return (Get-HarnessFileSha256 -Path $Destination)
}

# ---------------------------------------------------------------------------
# Documents (FR-602 step 6, FR-607)
# ---------------------------------------------------------------------------

# The manifest's application.status after a check (FR-607). Pure.
function Get-HarnessApplicationStatus {
    param([Parameter(Mandatory = $true)][string]$Mode, [Parameter(Mandatory = $true)][string]$Result)

    if ($Mode -ceq 'restore') {
        if ($Result -ceq 'passed') { return 'restore_confirmed' }
        return 'restore_failed'
    }
    if ($Result -ceq 'passed') { return 'checked' }
    return 'check_failed'
}

# One paths[] entry of a check result: the state the check saw.
function New-HarnessApplicationPathEntry {
    param([Parameter(Mandatory = $true)]$Item)

    $existed = $null
    if ($null -ne $Item.existed) { $existed = [bool]$Item.existed }
    $size = $null
    if ($null -ne $Item.sizeBytes) { $size = [long]$Item.sizeBytes }
    return [ordered]@{
        path        = [string]$Item.path
        kind        = [string]$Item.kind
        action      = [string]$Item.action
        protected   = [bool]$Item.protected
        existed     = $existed
        sha256      = $Item.sha256
        sizeBytes   = $size
        lineEndings = $Item.lineEndings
    }
}

# runs\<id>\application\check-<k>.json (FR-602 step 6, restore step R3). -State holds
# attempt, mode, startedAtUtc, endedAtUtc, result, conflicts, warnings, protectedChanges,
# verify, items, backup, restoredFrom. Pure.
function New-HarnessApplicationCheckDocument {
    param([Parameter(Mandatory = $true)][string]$RunId, [Parameter(Mandatory = $true)]$State)

    $conflicts = @($State.conflicts | ForEach-Object { [ordered]@{ code = [string]$_.code; subCode = $_.subCode; path = $_.path } })
    $warnings = @($State.warnings | ForEach-Object { [ordered]@{ code = [string]$_.code; path = $_.path } })
    $verify = @($State.verify | ForEach-Object { [ordered]@{ workingDirectory = [string]$_.workingDirectory; command = [string]$_.command } })
    $paths = @($State.items | ForEach-Object { New-HarnessApplicationPathEntry -Item $_ })
    $restoredFrom = $null
    if ($null -ne $State.restoredFrom) { $restoredFrom = [int]$State.restoredFrom }
    return [ordered]@{
        schemaVersion    = 1
        runId            = $RunId
        attempt          = [int]$State.attempt
        mode             = [string]$State.mode
        restoredFrom     = $restoredFrom
        startedAtUtc     = [string]$State.startedAtUtc
        endedAtUtc       = [string]$State.endedAtUtc
        result           = [string]$State.result
        conflicts        = $conflicts
        warnings         = $warnings
        protectedChanges = @($State.protectedChanges | ForEach-Object { [string]$_ })
        verify           = $verify
        paths            = $paths
        backup           = $State.backup
    }
}

# ---------------------------------------------------------------------------
# Record (package B: FR-604, FR-606, FR-607; D-603, D-604, D-606, D-610, D-611, D-613)
# ---------------------------------------------------------------------------

# The FR-604 -ExitCode rule: ^-?[0-9]{1,10}$ and a 32-bit signed integer. Returns the
# integer, or $null when the text breaks the rule. Pure.
function ConvertTo-HarnessApplicationExitCode {
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text) -or $Text -cnotmatch '\A-?[0-9]{1,10}\z') { return $null }
    $value = [long]0
    if (-not [long]::TryParse($Text, [System.Globalization.NumberStyles]::AllowLeadingSign, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$value)) { return $null }
    if ($value -lt [int]::MinValue -or $value -gt [int]::MaxValue) { return $null }
    return [int]$value
}

function New-HarnessApplicationCommandFileFailure {
    param([Parameter(Mandatory = $true)][string]$Message)
    return [pscustomobject]@{ ok = $false; message = $Message; command = $null }
}

# The one line of a -CommandFile (F-03): UTF-8 (strict), a leading BOM removed, exactly one
# line with at most one trailing LF or CRLF, and the line follows the -Command rules.
# Result { ok, message, command }; the message never holds the text. Pure.
function ConvertFrom-HarnessApplicationCommandFileBytes {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$Bytes)

    if ($Bytes.Length -gt $script:HarnessApplicationCommandFileMaxBytes) { return (New-HarnessApplicationCommandFileFailure '-CommandFile is larger than 4 KB.') }
    $text = $null
    try { $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($Bytes) }
    catch { return (New-HarnessApplicationCommandFileFailure '-CommandFile is not valid UTF-8.') }
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    if ($text.EndsWith("`r`n", [System.StringComparison]::Ordinal)) { $text = $text.Substring(0, $text.Length - 2) }
    elseif ($text.EndsWith("`n", [System.StringComparison]::Ordinal)) { $text = $text.Substring(0, $text.Length - 1) }
    if ($text.Length -eq 0) { return (New-HarnessApplicationCommandFileFailure '-CommandFile holds no command line.') }
    if ($text.IndexOf([char]10) -ge 0 -or $text.IndexOf([char]13) -ge 0) { return (New-HarnessApplicationCommandFileFailure '-CommandFile must hold exactly one line.') }
    $issue = Test-HarnessApplicationCommandText -Text $text
    if ($null -ne $issue) { return (New-HarnessApplicationCommandFileFailure ('-CommandFile holds a command that breaks the -Command rules (' + $issue + ').')) }
    return [pscustomobject]@{ ok = $true; message = $null; command = $text }
}

# The -CommandFile (FR-604, F-03): outside the target, an existing file, at most 4 KB, read
# with FileAccess.Read, then ConvertFrom-HarnessApplicationCommandFileBytes. The text is
# only returned, never run (NFR-603).
function Test-HarnessApplicationCommandFile {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$TargetRoot)

    if (Test-HarnessApplicationPathBelow -Path $Path -Root $TargetRoot) { return (New-HarnessApplicationCommandFileFailure '-CommandFile names a file inside the target; write it under TEMP.') }
    if (-not [System.IO.File]::Exists($Path)) { return (New-HarnessApplicationCommandFileFailure '-CommandFile does not name an existing file.') }
    $bytes = $null
    try {
        if ((New-Object System.IO.FileInfo($Path)).Length -gt $script:HarnessApplicationCommandFileMaxBytes) { return (New-HarnessApplicationCommandFileFailure '-CommandFile is larger than 4 KB.') }
        $bytes = Read-HarnessApplicationFileBytes -FullPath $Path
    }
    catch { return (New-HarnessApplicationCommandFileFailure '-CommandFile cannot be read.') }
    return (ConvertFrom-HarnessApplicationCommandFileBytes -Bytes $bytes)
}

# -WorkingDirectory (FR-604): '.' or a relative path of FR-502 rule 1 form with '/'
# separators, inside the target, an existing directory with no reparse point or file on the
# way. Returns $null when it passes, else fixed wording (never the value).
function Test-HarnessApplicationWorkingDirectory {
    param([Parameter(Mandatory = $true)][string]$TargetRoot, [Parameter(Mandatory = $true)][string]$Directory)

    if ($Directory -ceq '.') { return $null }
    if ($Directory.IndexOf([char]'\') -ge 0) { return "'-WorkingDirectory' has a '\'; use '/' as the separator." }
    if ($null -ne (Test-HarnessProposalPathForm -Path $Directory)) { return "'-WorkingDirectory' is not '.' or a relative path inside the target." }
    $root = Get-HarnessProposalCanonicalRoot -TargetRoot $TargetRoot
    if ($null -ne (Test-HarnessProposalPathInside -Root $root -Path $Directory)) { return "'-WorkingDirectory' is outside the target." }
    $state = Get-HarnessProposalPathState -Root $root -Path $Directory
    if ($null -ne $state.issue) { return "'-WorkingDirectory' has a reparse point or a file on the way." }
    if (-not $state.exists -or -not $state.isDirectory) { return "'-WorkingDirectory' is not an existing directory of the target." }
    return $null
}

function New-HarnessApplicationAppliedFailure {
    param([Parameter(Mandatory = $true)][string]$Message)
    return [pscustomobject]@{ ok = $false; message = $Message; paths = @() }
}

# -Applied (D-604): relative paths separated by commas, no white space around a path, '/'
# as separator, FR-502 rule 1 form, no duplicate (ignoring case). Result { ok, message,
# paths[] }; a path is named in the message only after it passed rule 1. Pure.
function ConvertFrom-HarnessApplicationAppliedText {
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return (New-HarnessApplicationAppliedFailure "'-Applied' is empty.") }
    $paths = New-Object 'System.Collections.Generic.List[string]'
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $number = 0
    foreach ($part in $Text.Split([char]',')) {
        $number++
        $where = "'-Applied' entry " + $number
        if ($part.Length -eq 0) { return (New-HarnessApplicationAppliedFailure ($where + ' is empty.')) }
        if ([char]::IsWhiteSpace($part[0]) -or [char]::IsWhiteSpace($part[$part.Length - 1])) { return (New-HarnessApplicationAppliedFailure ($where + ' has leading or trailing white space.')) }
        if ($part.IndexOf([char]'\') -ge 0) { return (New-HarnessApplicationAppliedFailure ($where + " has a '\'; use '/' as the separator.")) }
        if ($null -ne (Test-HarnessProposalPathForm -Path $part)) { return (New-HarnessApplicationAppliedFailure ($where + ' is not a relative path inside the target (FR-502 rule 1).')) }
        if (-not $seen.Add($part)) { return (New-HarnessApplicationAppliedFailure ("'-Applied' names " + $part + ' twice (ignoring case).')) }
        $paths.Add($part)
    }
    return [pscustomobject]@{ ok = $true; message = $null; paths = @($paths.ToArray()) }
}

# "The check" of a record (FR-604): the latest apply check with result passed and a
# complete backup set; restore checks are ignored. Result { check, laterNotPassed }:
# check is $null when there is none; laterNotPassed is true when a later apply check did
# not pass. -Checks are the manifest's application.checks[]. Pure.
function Find-HarnessApplicationRecordCheck {
    param([AllowNull()][object[]]$Checks)

    $found = $null
    $later = $false
    foreach ($check in @($Checks)) {
        if ($null -eq $check -or ([string]$check.mode) -cne 'apply') { continue }
        $complete = ($null -ne $check.backup -and $check.backup.complete -eq $true)
        if (([string]$check.result) -ceq 'passed' -and $complete) {
            $found = $check
            $later = $false
        }
        elseif ($null -ne $found) { $later = $true }
    }
    return [pscustomobject]@{ check = $found; laterNotPassed = $later }
}

# The bytes of one file, opened with FileAccess.Read and FileShare.ReadWrite. Throws on any
# read failure.
function Read-HarnessApplicationFileBytes {
    param([Parameter(Mandatory = $true)][string]$FullPath)

    $stream = New-Object System.IO.FileStream($FullPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $memory = New-Object System.IO.MemoryStream
        $stream.CopyTo($memory)
        return , ($memory.ToArray())
    }
    finally { $stream.Dispose() }
}

# True when the bytes start with the UTF-8 BOM EF BB BF. Pure.
function Test-HarnessApplicationBom {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$Bytes)
    return ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF)
}

# D-610: the bytes compared for the origin: a leading BOM (U+FEFF in UTF-8) removed and
# every CRLF turned into LF. Byte level, so a file that is not valid UTF-8 is compared too.
function Get-HarnessApplicationComparableBytes {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$Bytes)

    $start = 0
    if (Test-HarnessApplicationBom -Bytes $Bytes) { $start = 3 }
    $output = New-Object System.IO.MemoryStream
    $at = $start
    $length = $Bytes.Length
    while ($at -lt $length) {
        $cr = [System.Array]::IndexOf($Bytes, [byte]13, $at)
        if ($cr -lt 0) { $output.Write($Bytes, $at, $length - $at); break }
        $output.Write($Bytes, $at, $cr - $at)
        if ($cr + 1 -lt $length -and $Bytes[$cr + 1] -eq 10) { $output.WriteByte(10); $at = $cr + 2 }
        else { $output.WriteByte(13); $at = $cr + 1 }
    }
    return , ($output.ToArray())
}

# FR-604 step 1: the origin of an applied path. A change item is 'claude'; a files[] path is
# 'proposal' when its bytes equal the proposal content after D-610 (BOM removed, CRLF ->
# LF, on both), else 'proposal-modified'. Pure.
function Get-HarnessApplicationOrigin {
    param(
        [Parameter(Mandatory = $true)][string]$Kind,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$AppliedBytes,
        [AllowNull()][byte[]]$ProposalBytes
    )

    if ($Kind -ceq 'change') { return 'claude' }
    if ($null -eq $ProposalBytes) { return 'proposal-modified' }
    $applied = Get-HarnessApplicationComparableBytes -Bytes $AppliedBytes
    $proposal = Get-HarnessApplicationComparableBytes -Bytes $ProposalBytes
    if ($applied.Length -ne $proposal.Length) { return 'proposal-modified' }
    for ($k = 0; $k -lt $applied.Length; $k++) {
        if ($applied[$k] -ne $proposal[$k]) { return 'proposal-modified' }
    }
    return 'proposal'
}

# FR-604 step 5 (D-613): the verification status of an application. -Lines are the check's
# verify[] { workingDirectory, command }; -Entries are the application's verification
# entries in the order they were recorded. The latest entry per line counts. failed when
# any latest exit code is not 0; not_verified when there is no entry; verified only when
# every line has an entry; else incomplete. Never 'passed'. Result { status, recorded,
# total, failedExitCode }. Pure.
function Get-HarnessApplicationVerificationStatus {
    param([AllowNull()][object[]]$Lines, [AllowNull()][object[]]$Entries)

    $lineList = @($Lines | Where-Object { $null -ne $_ })
    $entryList = @($Entries | Where-Object { $null -ne $_ })
    $recorded = 0
    $failedExitCode = $null
    foreach ($line in $lineList) {
        $latest = $null
        foreach ($entry in $entryList) {
            if (([string]$entry.command) -ceq [string]$line.command -and ([string]$entry.workingDirectory) -ceq [string]$line.workingDirectory) { $latest = $entry }
        }
        if ($null -eq $latest) { continue }
        $recorded++
        if ([int]$latest.exitCode -ne 0 -and $null -eq $failedExitCode) { $failedExitCode = [int]$latest.exitCode }
    }
    $status = 'incomplete'
    if ($null -ne $failedExitCode) { $status = 'failed' }
    elseif ($entryList.Count -eq 0) { $status = 'not_verified' }
    elseif ($recorded -eq $lineList.Count) { $status = 'verified' }
    return [pscustomobject]@{ status = $status; recorded = $recorded; total = $lineList.Count; failedExitCode = $failedExitCode }
}

# <target>\.ai-harness\changes\<runId>.json (FR-606). -Header holds runId, spec,
# specApproval, proposal, harness, recordAttempt, recordedAtUtc; -Applications are the
# applications[] entries (one per backup set, D-611). No absolute path, no harness path,
# no chat text. Pure.
function New-HarnessApplicationRecordDocument {
    param([Parameter(Mandatory = $true)]$Header, [AllowNull()][object[]]$Applications)

    return [ordered]@{
        schemaVersion = 1
        runId         = [string]$Header.runId
        trust         = 'deterministic-check'
        spec          = $Header.spec
        specApproval  = $Header.specApproval
        proposal      = $Header.proposal
        harness       = $Header.harness
        recordAttempt = [int]$Header.recordAttempt
        recordedAtUtc = [string]$Header.recordedAtUtc
        applications  = @($Applications | Where-Object { $null -ne $_ })
    }
}
