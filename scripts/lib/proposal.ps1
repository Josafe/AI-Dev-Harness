# Developer proposal library (Phase 5 package A: FR-501, FR-502, FR-504, FR-507).
#
# Dot-sourced by the unified CLI and its tests. The developer agent's Markdown answer
# is UNTRUSTED DATA: nothing here executes, expands or formats it, and nothing here
# writes to the target. Every function returns data or throws "<token>: <text>".
#
#   Parsing (FR-501), a pure function of the answer text
#     ConvertFrom-HarnessProposalText  answer text -> proposal object with parseErrors[]
#
#   Validation (FR-502), reads the target only for existence, attributes and SHA-256
#     Test-HarnessProposal             adds validationErrors[], actions, hashes, warnings
#     Test-HarnessProposalPathForm     rule 1 (pure)
#     Test-HarnessProposalPathInside   rule 2 (pure, GetFullPath only)
#     Test-HarnessProposalPathPolicy   rule 3 (pure)
#     Test-HarnessProposalPlaceholderLine  rule 8 (pure)
#
#   Status and output (FR-503 outcome, FR-504, FR-507)
#     Get-HarnessProposalStatus        valid | invalid | needs_input
#     New-HarnessProposalDocument      the proposal.json object (schemaVersion 1)
#     Write-HarnessProposalArtifacts   proposal.json and files\NN.txt in a RUN folder
#
# Error, warning and detail wording (FR-501): fixed English text plus at most the
# offending path; every character outside printable ASCII U+0020..U+007E becomes '?'
# and the text is cut to 120 characters. Never other model text.
#
# NFR-503: no Invoke-Expression, no script block creation, no Add-Type, no process or
# job start, no string expansion, no call operator or dot-source, no -f operator, no
# regex replacement on any data. File-system calls are .NET APIs (no wildcards).
# PowerShell 5.1, ASCII only.

# ---------------------------------------------------------------------------
# Literal tables
# ---------------------------------------------------------------------------

# D-502 limits.
function Get-HarnessProposalDefaultLimits {
    return [pscustomobject]@{
        maxFiles      = 5
        maxFileBytes  = 20000
        maxTotalChars = 24000
        maxRawChars   = 64000
    }
}

# FR-501 rule 2: the six headings, case-sensitive, with their order (the FILE: blocks are order 2).
$script:HarnessProposalSections = @(
    [pscustomobject]@{ Key = 'summary';      Heading = 'SUMMARY';                                Order = 1 },
    [pscustomobject]@{ Key = 'changes';      Heading = 'CHANGES TO EXISTING FILES';              Order = 3 },
    [pscustomobject]@{ Key = 'assumptions';  Heading = 'ASSUMPTIONS';                            Order = 4 },
    [pscustomobject]@{ Key = 'risks';        Heading = 'RISKS';                                  Order = 5 },
    [pscustomobject]@{ Key = 'openQuestions'; Heading = 'OPEN QUESTIONS';                        Order = 6 },
    [pscustomobject]@{ Key = 'verification'; Heading = 'SUGGESTED VERIFICATION (NOT EXECUTED)';  Order = 7 }
)

# Heading with the tolerated decorations: '#'..'######' plus a space, or a number with '.' or ')'
# plus a space; and one surrounding pair of '**' ('**NAME:**' or '**NAME**:').
$script:HarnessProposalHeadingRegex = New-Object System.Text.RegularExpressions.Regex(
    '\A(?<deco>#{1,6} |[0-9]+[.)] )?(?<b1>\*\*)?(?<name>SUMMARY|CHANGES TO EXISTING FILES|ASSUMPTIONS|RISKS|OPEN QUESTIONS|SUGGESTED VERIFICATION \(NOT EXECUTED\))(?<b2>\*\*)?:(?<b3>\*\*)?(?<rest>.*)\z')

$script:HarnessProposalFileLineRegex = New-Object System.Text.RegularExpressions.Regex('\AFILE:[ \t]+(?<p>.+?)[ \t]*\z')
$script:HarnessProposalFenceOpenRegex = New-Object System.Text.RegularExpressions.Regex('\A(?<f>`{3,}|~{3,})(?<info>[^`]*)\z')
$script:HarnessProposalItemRegex = New-Object System.Text.RegularExpressions.Regex('\A(?:[-*] |[0-9]+[.)] )(?<t>.*)\z')
$script:HarnessProposalNoneRegex = New-Object System.Text.RegularExpressions.Regex('\A(?:- )?none\.?\z', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
$script:HarnessProposalChangeRegex = New-Object System.Text.RegularExpressions.Regex('\A(?<p>[^\s:]+?)\s*:\s*(?<d>.+)\z')

# FR-502 rule 1.
$script:HarnessProposalDeviceRegex = New-Object System.Text.RegularExpressions.Regex(
    '\A(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM[1-9]|LPT[1-9])\z', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
$script:HarnessProposalDriveRegex = New-Object System.Text.RegularExpressions.Regex('\A[A-Za-z]:')
$script:HarnessProposalShortNameRegex =New-Object System.Text.RegularExpressions.Regex('~[0-9]+\z')
$script:HarnessProposalReservedChars = [char[]]@('<', '>', ':', '"', '|', '?', '*')

# FR-502 rule 3: the excluded directories (any depth, any case), the sensitive-name patterns,
# the allowed extensions and special names, and the D-520 protected tooling paths (OQ-520:
# first segment, and any segment; any case) are the shared file policy (Phase 8 FR-804),
# lib\file-policy.ps1, dot-sourced by lib\cli.ps1 before this file. No copy is kept here.

# FR-502 rule 8: comment prefixes (one is removed, longest first), trailing comment closers,
# and the anchored placeholder patterns applied to the lower-cased remaining text with
# surrounding spaces and dots removed. test-proposal.ps1 holds the same table of samples.
$script:HarnessProposalCommentPrefixes = @('<!--', 'REM ', '//', '/*', '--', '#', ';', "'")
$script:HarnessProposalCommentClosers = @('-->', '*/')
$script:HarnessProposalPlaceholderPatterns = @(
    '\Arest of (the )?(file|code|class|function|implementation|content)( (is |remains )?(unchanged|omitted|here|as before))?\z',
    '\A(existing|other|remaining|previous|original) (code|content|methods|functions|implementation|logic|imports|tests)( (is |remains )?(unchanged|here|omitted|as before|goes here))?\z',
    '\A(code |content )?(unchanged|omitted)( for brevity)?\z',
    '\Asame as (before|above|original|the original)\z',
    '\A(add |insert )?(your |more )?(code|implementation|logic) (goes )?here\z'
)

# FR-502 rule 9: bidi controls U+202A..U+202E and U+2066..U+2069.
$script:HarnessProposalBidiChars = [char[]]@(0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069)

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

# FR-501 wording rule: printable ASCII only ('?' otherwise), at most 120 characters.
function ConvertTo-HarnessProposalSafeText {
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ($null -eq $Text) { return "" }
    $builder = New-Object System.Text.StringBuilder
    foreach ($ch in $Text.ToCharArray()) {
        $code = [int]$ch
        if ($code -ge 0x20 -and $code -le 0x7E) { [void]$builder.Append($ch) } else { [void]$builder.Append('?') }
    }
    $safe = $builder.ToString()
    if ($safe.Length -gt 120) { $safe = $safe.Substring(0, 120) }
    return $safe
}

function New-HarnessProposalDetail {
    param([string]$Fixed, [AllowNull()][string]$Path)

    if ([string]::IsNullOrEmpty($Path)) { return (ConvertTo-HarnessProposalSafeText -Text $Fixed) }
    return (ConvertTo-HarnessProposalSafeText -Text ($Fixed + ": " + $Path))
}

function Add-HarnessProposalParseError {
    param($Result, [string]$Code, $Line, [string]$Fixed, $Path = $null)

    $Result.parseErrors.Add([pscustomobject]@{
        code   = $Code
        line   = $Line
        detail = (New-HarnessProposalDetail -Fixed $Fixed -Path $Path)
    })
}

function Add-HarnessProposalValidationError {
    param($Proposal, [string]$Code, $Path, [string]$Fixed)

    $safePath = $null
    if ($null -ne $Path) { $safePath = ConvertTo-HarnessProposalSafeText -Text $Path }
    $Proposal.validationErrors.Add([pscustomobject]@{
        code   = $Code
        path   = $safePath
        detail = (New-HarnessProposalDetail -Fixed $Fixed -Path $Path)
    })
}

function Add-HarnessProposalWarning {
    param($Target, [string]$Code, $Line = $null, $Path = $null, [string]$Fixed)

    $safePath = $null
    if ($null -ne $Path) { $safePath = ConvertTo-HarnessProposalSafeText -Text $Path }
    $Target.warnings.Add([pscustomobject]@{
        code   = $Code
        line   = $Line
        path   = $safePath
        detail = (New-HarnessProposalDetail -Fixed $Fixed -Path $Path)
    })
}

function ConvertTo-HarnessProposalHex {
    param([byte[]]$Bytes)

    $builder = New-Object System.Text.StringBuilder
    foreach ($b in $Bytes) { [void]$builder.Append($b.ToString('x2', [System.Globalization.CultureInfo]::InvariantCulture)) }
    return $builder.ToString()
}

function Get-HarnessProposalBytesSha256 {
    param([byte[]]$Bytes)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return (ConvertTo-HarnessProposalHex -Bytes $sha.ComputeHash($Bytes)) }
    finally { $sha.Dispose() }
}

# SHA-256 of the UTF-8 bytes (no BOM) of a text.
function Get-HarnessProposalTextSha256 {
    param([AllowEmptyString()][string]$Text)

    $utf8 = New-Object System.Text.UTF8Encoding($false)
    return (Get-HarnessProposalBytesSha256 -Bytes $utf8.GetBytes($Text))
}

function Test-HarnessProposalBlank {
    param([AllowNull()][string]$Line)
    return ($null -eq $Line -or $Line.Trim().Length -eq 0)
}

# FR-501 rule 1: the line closes a fence of $Char opened with $Length characters.
function Test-HarnessProposalFenceClose {
    param([string]$Line, [char]$Char, [int]$Length)

    $t = $Line.TrimEnd([char[]]@(' ', "`t"))
    return ($t.Length -ge $Length -and $t.Trim($Char).Length -eq 0)
}

function Find-HarnessProposalFenceClose {
    param([string[]]$Lines, [int]$Start, [char]$Char, [int]$Length)

    for ($k = $Start; $k -lt $Lines.Count; $k++) {
        if (Test-HarnessProposalFenceClose -Line $Lines[$k] -Char $Char -Length $Length) { return $k }
    }
    return -1
}

# FR-501 rule 5: list body entries { text, line, verbatim } -> items { text, line }.
function ConvertFrom-HarnessProposalListBody {
    param($Entries)

    $items = [System.Collections.Generic.List[object]]::new()
    $entryList = @($Entries)
    if ($entryList.Count -eq 1 -and -not $entryList[0].verbatim -and
        $script:HarnessProposalNoneRegex.IsMatch($entryList[0].text.Trim())) {
        return ,$items
    }

    $current = $null
    foreach ($entry in $entryList) {
        if ($entry.verbatim) {
            if ($null -ne $current -and $current.text.Length -gt 0) { $items.Add($current) }
            $current = $null
            $items.Add([pscustomobject]@{ text = $entry.text.Trim(); line = $entry.line })
            continue
        }
        $m = $script:HarnessProposalItemRegex.Match($entry.text)
        if ($m.Success) {
            if ($null -ne $current -and $current.text.Length -gt 0) { $items.Add($current) }
            $current = [pscustomobject]@{ text = $m.Groups['t'].Value.Trim(); line = $entry.line }
        }
        elseif ($null -ne $current) {
            $current.text = ($current.text + ' ' + $entry.text.Trim()).Trim()
        }
        else {
            $current = [pscustomobject]@{ text = $entry.text.Trim(); line = $entry.line }
        }
    }
    if ($null -ne $current -and $current.text.Length -gt 0) { $items.Add($current) }
    return ,$items
}

# ---------------------------------------------------------------------------
# FR-501 parser
# ---------------------------------------------------------------------------

function New-HarnessProposalParseResult {
    param($Limits)

    return [pscustomobject]@{
        summary               = ""
        files                 = [System.Collections.Generic.List[object]]::new()
        changes               = [System.Collections.Generic.List[object]]::new()
        assumptions           = [System.Collections.Generic.List[object]]::new()
        risks                 = [System.Collections.Generic.List[object]]::new()
        openQuestions         = [System.Collections.Generic.List[object]]::new()
        suggestedVerification = [System.Collections.Generic.List[object]]::new()
        parseErrors           = [System.Collections.Generic.List[object]]::new()
        validationErrors      = [System.Collections.Generic.List[object]]::new()
        warnings              = [System.Collections.Generic.List[object]]::new()
        limits                = $Limits
    }
}

# Parses the developer answer. Pure: no file, network or process access; never throws on
# any text. -OutputTruncated: the engine reported output_truncated for the call.
function ConvertFrom-HarnessProposalText {
    param(
        [AllowNull()][AllowEmptyString()][string]$Text,
        [switch]$OutputTruncated,
        $Limits = $null
    )

    if ($null -eq $Limits) { $Limits = Get-HarnessProposalDefaultLimits }
    if ($null -eq $Text) { $Text = "" }
    $result = New-HarnessProposalParseResult -Limits $Limits

    if ($OutputTruncated) {
        Add-HarnessProposalParseError -Result $result -Code 'output_truncated' -Line $null -Fixed 'the answer was cut at the context window'
    }
    if ($Text.Length -gt [int]$Limits.maxRawChars) {
        Add-HarnessProposalParseError -Result $result -Code 'output_too_large' -Line $null -Fixed 'the answer exceeds the raw size limit; nothing was parsed'
        return $result
    }

    $lines = [string[]][System.Text.RegularExpressions.Regex]::Split($Text, '\r?\n')
    $n = $lines.Count

    $sectionByKey = @{}
    foreach ($s in $script:HarnessProposalSections) { $sectionByKey[$s.Heading] = $s }
    $seen = @{}
    $bodies = @{}
    foreach ($s in $script:HarnessProposalSections) { $bodies[$s.Key] = [System.Collections.Generic.List[object]]::new() }
    $summaryLines = [System.Collections.Generic.List[string]]::new()

    $section = 'preamble'
    $maxOrder = 0
    $sawFileLine = $false
    $fileNoneLine = $null
    $otherFileLines = 0
    $preambleWarned = $false
    $strayActive = $false

    $i = 0
    while ($i -lt $n) {
        $line = $lines[$i]
        $ln = $i + 1

        # Rule 1, fences first: a fence outside a FILE: block.
        $fm = $script:HarnessProposalFenceOpenRegex.Match($line)
        if ($fm.Success) {
            $fence = $fm.Groups['f'].Value
            $close = Find-HarnessProposalFenceClose -Lines $lines -Start ($i + 1) -Char $fence[0] -Length $fence.Length
            $last = $close - 1
            if ($close -lt 0) { $last = $n - 1 }
            if ($section -eq 'verification') {
                Add-HarnessProposalWarning -Target $result -Code 'fenced_verification' -Line $ln -Fixed 'verification commands were given in a fence'
                for ($k = $i + 1; $k -le $last; $k++) {
                    if (-not (Test-HarnessProposalBlank $lines[$k])) {
                        $bodies['verification'].Add([pscustomobject]@{ text = $lines[$k]; line = ($k + 1); verbatim = $true })
                    }
                }
            }
            else {
                Add-HarnessProposalParseError -Result $result -Code 'stray_fence' -Line $ln -Fixed 'a fence outside a FILE: block'
            }
            if ($close -lt 0) {
                Add-HarnessProposalParseError -Result $result -Code 'unclosed_fence' -Line $ln -Fixed 'a fence is never closed'
                $i = $n
            }
            else { $i = $close + 1 }
            $strayActive = $false
            continue
        }

        # Rule 2, headings.
        $hm = $script:HarnessProposalHeadingRegex.Match($line)
        $headingOk = $false
        if ($hm.Success) {
            $b1 = $hm.Groups['b1'].Success
            $b2 = $hm.Groups['b2'].Success
            $b3 = $hm.Groups['b3'].Success
            $headingOk = ((-not $b1 -and -not $b2 -and -not $b3) -or ($b1 -and ($b2 -xor $b3)))
        }
        if ($headingOk) {
            $info = $sectionByKey[$hm.Groups['name'].Value]
            if ($hm.Groups['deco'].Success -or $hm.Groups['b1'].Success) {
                Add-HarnessProposalWarning -Target $result -Code 'heading_decorated' -Line $ln -Fixed ('decorated heading ' + $info.Heading + ':')
            }
            if ($seen.ContainsKey($info.Key)) {
                Add-HarnessProposalParseError -Result $result -Code 'duplicate_section' -Line $ln -Fixed ('duplicate section ' + $info.Heading + ':')
            }
            elseif ($info.Order -lt $maxOrder) {
                Add-HarnessProposalParseError -Result $result -Code 'section_order' -Line $ln -Fixed ('section out of order: ' + $info.Heading + ':')
            }
            if (-not $seen.ContainsKey($info.Key)) { $seen[$info.Key] = $ln }
            if ($info.Order -gt $maxOrder) { $maxOrder = $info.Order }
            $section = $info.Key
            $rest = $hm.Groups['rest'].Value.Trim()
            if ($rest.Length -gt 0) {
                if ($section -eq 'summary') { $summaryLines.Add($rest) }
                else { $bodies[$section].Add([pscustomobject]@{ text = $rest; line = $ln; verbatim = $false }) }
            }
            $strayActive = $false
            $i++
            continue
        }

        # Rule 3, FILE: lines.
        $flm = $script:HarnessProposalFileLineRegex.Match($line)
        if ($flm.Success) {
            $sawFileLine = $true
            $strayActive = $false
            if ($maxOrder -lt 1 -or $maxOrder -gt 2) {
                Add-HarnessProposalParseError -Result $result -Code 'section_order' -Line $ln -Fixed 'FILE: line out of order'
            }
            if ($maxOrder -lt 2) { $maxOrder = 2 }
            $section = 'files'

            $path = $flm.Groups['p'].Value
            if ($path.Length -ge 3 -and $path.StartsWith('`') -and $path.EndsWith('`')) {
                $path = $path.Substring(1, $path.Length - 2)
                Add-HarnessProposalWarning -Target $result -Code 'path_decorated' -Line $ln -Path $path -Fixed 'decorated path'
            }
            elseif ($path.Length -ge 5 -and $path.StartsWith('**') -and $path.EndsWith('**')) {
                $path = $path.Substring(2, $path.Length - 4)
                Add-HarnessProposalWarning -Target $result -Code 'path_decorated' -Line $ln -Path $path -Fixed 'decorated path'
            }

            if ([string]::Equals($path, 'None', [System.StringComparison]::OrdinalIgnoreCase)) {
                if ($null -ne $fileNoneLine -or $otherFileLines -gt 0) {
                    Add-HarnessProposalParseError -Result $result -Code 'file_none_with_files' -Line $ln -Fixed 'FILE: None together with other FILE: lines'
                }
                $fileNoneLine = $ln
                $i++
                continue
            }
            $otherFileLines++
            if ($null -ne $fileNoneLine) {
                Add-HarnessProposalParseError -Result $result -Code 'file_none_with_files' -Line $ln -Fixed 'FILE: None together with other FILE: lines'
            }

            $j = $i + 1
            while ($j -lt $n -and (Test-HarnessProposalBlank $lines[$j])) { $j++ }
            $om = $null
            if ($j -lt $n) { $om = $script:HarnessProposalFenceOpenRegex.Match($lines[$j]) }
            if ($null -eq $om -or -not $om.Success) {
                Add-HarnessProposalParseError -Result $result -Code 'file_without_fence' -Line $ln -Fixed 'FILE: line without a fenced block'
                $i++
                continue
            }
            if ($j -gt $i + 1) {
                Add-HarnessProposalWarning -Target $result -Code 'blank_before_fence' -Line $ln -Path $path -Fixed 'blank lines between FILE: and its fence'
            }

            $fence = $om.Groups['f'].Value
            $fenceChar = $fence[0]
            $close = Find-HarnessProposalFenceClose -Lines $lines -Start ($j + 1) -Char $fenceChar -Length $fence.Length
            $last = $close - 1
            if ($close -lt 0) {
                $last = $n - 1
                Add-HarnessProposalParseError -Result $result -Code 'unclosed_fence' -Line ($j + 1) -Fixed 'a fence is never closed'
            }

            $builder = New-Object System.Text.StringBuilder
            $earlyReported = $false
            for ($k = $j + 1; $k -le $last; $k++) {
                [void]$builder.Append($lines[$k])
                [void]$builder.Append("`n")
                if (-not $earlyReported) {
                    # Rule 4, early close: an inner opener of the outer character, at least the
                    # outer length, with an info string, that no later content line closes.
                    $im = $script:HarnessProposalFenceOpenRegex.Match($lines[$k])
                    if ($im.Success -and $im.Groups['f'].Value[0] -eq $fenceChar -and
                        $im.Groups['f'].Value.Length -ge $fence.Length -and $im.Groups['info'].Value.Trim().Length -gt 0) {
                        $innerClosed = $false
                        for ($k2 = $k + 1; $k2 -le $last; $k2++) {
                            if (Test-HarnessProposalFenceClose -Line $lines[$k2] -Char $fenceChar -Length $im.Groups['f'].Value.Length) { $innerClosed = $true; break }
                        }
                        if (-not $innerClosed) {
                            Add-HarnessProposalParseError -Result $result -Code 'fence_closed_early' -Line ($k + 1) -Fixed 'an inner fence most likely closed the file fence early'
                            $earlyReported = $true
                        }
                    }
                }
            }
            $content = $builder.ToString()
            if ($content.Length -eq 0) {
                Add-HarnessProposalWarning -Target $result -Code 'empty_file' -Line $ln -Path $path -Fixed 'empty file content'
            }
            $result.files.Add([pscustomobject]@{
                index              = ($result.files.Count + 1)
                path               = $path
                action             = $null
                language           = $om.Groups['info'].Value.Trim()
                content            = $content
                sha256             = $null
                sizeBytes          = $null
                currentSha256      = $null
                currentLineEndings = $null
                line               = $ln
            })
            if ($close -lt 0) { $i = $n } else { $i = $close + 1 }
            continue
        }

        # Plain text.
        if (Test-HarnessProposalBlank $line) {
            if ($section -eq 'summary') { $summaryLines.Add("") }
            $i++
            continue
        }
        switch ($section) {
            'preamble' {
                if (-not $preambleWarned) {
                    Add-HarnessProposalWarning -Target $result -Code 'preamble_text' -Line $ln -Fixed 'text before SUMMARY:'
                    $preambleWarned = $true
                }
            }
            'summary' { $summaryLines.Add($line) }
            'files' {
                if (-not $strayActive) {
                    Add-HarnessProposalWarning -Target $result -Code 'stray_text' -Line $ln -Fixed 'text between FILE: blocks'
                    $strayActive = $true
                }
            }
            default { $bodies[$section].Add([pscustomobject]@{ text = $line; line = $ln; verbatim = $false }) }
        }
        $i++
    }

    foreach ($s in $script:HarnessProposalSections) {
        if (-not $seen.ContainsKey($s.Key)) {
            Add-HarnessProposalParseError -Result $result -Code 'missing_section' -Line $null -Fixed ('missing section ' + $s.Heading + ':')
        }
    }
    if (-not $sawFileLine) {
        Add-HarnessProposalParseError -Result $result -Code 'missing_file_section' -Line $null -Fixed 'no FILE: line'
    }

    $result.summary = ($summaryLines -join "`n").Trim()

    foreach ($item in (ConvertFrom-HarnessProposalListBody -Entries $bodies['changes'])) {
        $cm = $script:HarnessProposalChangeRegex.Match($item.text)
        if (-not $cm.Success) {
            Add-HarnessProposalParseError -Result $result -Code 'change_unparsable' -Line $item.line -Fixed 'change item is not "<path>: <description>"'
            continue
        }
        $changePath = $cm.Groups['p'].Value
        if ($changePath.Length -ge 3 -and $changePath.StartsWith('`') -and $changePath.EndsWith('`')) {
            $changePath = $changePath.Substring(1, $changePath.Length - 2)
        }
        $result.changes.Add([pscustomobject]@{ path = $changePath; description = $cm.Groups['d'].Value.Trim(); line = $item.line })
    }
    foreach ($key in @('assumptions', 'risks', 'openQuestions')) {
        foreach ($item in (ConvertFrom-HarnessProposalListBody -Entries $bodies[$key])) { $result.$key.Add($item.text) }
    }
    # FR-504: suggestions only, never executed.
    foreach ($item in (ConvertFrom-HarnessProposalListBody -Entries $bodies['verification'])) {
        $result.suggestedVerification.Add([pscustomobject]@{ text = $item.text; executed = $false; trust = 'untrusted-draft' })
    }

    return $result
}

# ---------------------------------------------------------------------------
# FR-502 path rules
# ---------------------------------------------------------------------------

function New-HarnessProposalPathIssue {
    param([string]$Code, [string]$Fixed)
    return [pscustomobject]@{ code = $Code; fixed = $Fixed }
}

# Rule 1, path form. $Path already has '/' separators. Returns $null or { code, fixed }.
function Test-HarnessProposalPathForm {
    param([AllowNull()][AllowEmptyString()][string]$Path)

    if ([string]::IsNullOrEmpty($Path)) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (empty)') }
    if ($Path.Length -gt 200) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (over_200_chars)') }
    foreach ($ch in $Path.ToCharArray()) {
        $code = [int]$ch
        if ($code -lt 0x20 -or $code -gt 0x7E) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (non_ascii)') }
    }
    if ($Path.StartsWith('//')) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (unc)') }
    if ($Path.StartsWith('/')) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (rooted)') }
    if ($script:HarnessProposalDriveRegex.IsMatch($Path)) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (drive)') }
    if ($Path.IndexOfAny($script:HarnessProposalReservedChars) -ge 0) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (reserved_char)') }
    if ($Path.EndsWith('/')) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (trailing_slash)') }
    foreach ($segment in $Path.Split('/')) {
        if ($segment.Length -eq 0) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (empty_segment)') }
        if ($segment -eq '.' -or $segment -eq '..') { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (dot_segment)') }
        if ($segment.EndsWith('.') -or $segment.EndsWith(' ')) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (trailing_dot_or_space)') }
        $stem = $segment
        $dot = $segment.IndexOf('.')
        if ($dot -ge 0) { $stem = $segment.Substring(0, $dot) }
        if ($script:HarnessProposalShortNameRegex.IsMatch($stem)) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (short_name_alias)') }
        if ($script:HarnessProposalDeviceRegex.IsMatch($stem.TrimEnd(' '))) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (device_name)') }
    }
    return $null
}

# The target root in canonical form: GetFullPath, no trailing '\'.
function Get-HarnessProposalCanonicalRoot {
    param([string]$TargetRoot)

    $root = [System.IO.Path]::GetFullPath($TargetRoot)
    if ($root.Length -gt 3) { $root = $root.TrimEnd('\') }
    elseif ($root.EndsWith('\')) { $root = $root.Substring(0, $root.Length - 1) }
    return $root
}

# Rule 2, canonical and inside the target. $Root is canonical. Returns $null or { code, fixed }.
function Test-HarnessProposalPathInside {
    param([string]$Root, [string]$Path)

    $expected = $Root + '\' + $Path.Replace('/', '\')
    if ($expected.Length -gt 259) { return (New-HarnessProposalPathIssue 'path_invalid' 'invalid path (too_long)') }
    try { $full = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($Root, $Path.Replace('/', '\'))) }
    catch { return (New-HarnessProposalPathIssue 'path_outside_target' 'path is not inside the target') }
    if (-not $full.StartsWith($Root + '\', [System.StringComparison]::OrdinalIgnoreCase) -or
        -not [string]::Equals($full, $expected, [System.StringComparison]::OrdinalIgnoreCase)) {
        return (New-HarnessProposalPathIssue 'path_outside_target' 'path is not inside the target')
    }
    return $null
}

# Rule 3, not excluded, not protected, allowed type. -SkipProtected: the caller already
# turned path_protected into a warning (changes[]). Returns $null or { code, fixed }.
function Test-HarnessProposalPathPolicy {
    param([string]$Path, [switch]$SkipProtected)

    $segments = $Path.Split('/')
    foreach ($segment in $segments) {
        foreach ($dir in @(Get-HarnessFilePolicyExcludedDirectories)) {
            if ([string]::Equals($segment, $dir, [System.StringComparison]::OrdinalIgnoreCase)) {
                return (New-HarnessProposalPathIssue 'path_excluded' 'path is in an excluded directory')
            }
        }
    }
    if ([string]::Equals($segments[0], '.ai-harness', [System.StringComparison]::OrdinalIgnoreCase)) {
        return (New-HarnessProposalPathIssue 'path_excluded' 'path is in the harness folder of the target')
    }
    $name = $segments[$segments.Count - 1]
    foreach ($pattern in @(Get-HarnessFilePolicySensitivePatterns)) {
        if ([System.Text.RegularExpressions.Regex]::IsMatch($name, $pattern)) {
            return (New-HarnessProposalPathIssue 'path_excluded' 'sensitive file name')
        }
    }
    if (-not $SkipProtected) {
        foreach ($first in @(Get-HarnessFilePolicyProtectedFirstSegments)) {
            if ([string]::Equals($segments[0], $first, [System.StringComparison]::OrdinalIgnoreCase)) {
                return (New-HarnessProposalPathIssue 'path_protected' 'protected tooling path')
            }
        }
        foreach ($segment in $segments) {
            foreach ($protected in @(Get-HarnessFilePolicyProtectedNames)) {
                if ([string]::Equals($segment, $protected, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return (New-HarnessProposalPathIssue 'path_protected' 'protected tooling path')
                }
            }
        }
    }
    $extension = [System.IO.Path]::GetExtension($name)
    $allowed = $false
    foreach ($e in @(Get-HarnessFilePolicyAllowedExtensions)) {
        if ([string]::Equals($extension, $e, [System.StringComparison]::OrdinalIgnoreCase)) { $allowed = $true }
    }
    foreach ($special in @(Get-HarnessFilePolicyAllowedSpecialNames)) {
        if ([string]::Equals($name, $special, [System.StringComparison]::OrdinalIgnoreCase)) { $allowed = $true }
    }
    if (-not $allowed) { return (New-HarnessProposalPathIssue 'unsupported_extension' 'file type is not on the allowlist') }
    return $null
}

# Rule 4, no reparse point on the way; also reports what exists (rule 6).
# Reads attributes only. Returns { issue, exists, isDirectory, fullPath }.
function Get-HarnessProposalPathState {
    param([string]$Root, [string]$Path)

    $segments = $Path.Split('/')
    $current = $Root
    $state = [pscustomobject]@{ issue = $null; exists = $false; isDirectory = $false; fullPath = ($Root + '\' + $Path.Replace('/', '\')) }
    for ($idx = 0; $idx -lt $segments.Count; $idx++) {
        $current = $current + '\' + $segments[$idx]
        $isLast = ($idx -eq $segments.Count - 1)
        # GetAttributes also sees a dangling junction, which Exists reports as missing.
        $visible = ([System.IO.File]::Exists($current) -or [System.IO.Directory]::Exists($current))
        $attributes = $null
        try { $attributes = [System.IO.File]::GetAttributes($current) }
        catch {
            if ($visible) {
                $state.issue = New-HarnessProposalPathIssue 'path_invalid' 'invalid path (unreadable)'
                return $state
            }
        }
        if ($null -eq $attributes) { break }
        if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $state.issue = New-HarnessProposalPathIssue 'path_reparse_point' 'a reparse point is on the path'
            return $state
        }
        $isDirectory = (($attributes -band [System.IO.FileAttributes]::Directory) -ne 0)
        if (-not $isLast -and -not $isDirectory) {
            $state.issue = New-HarnessProposalPathIssue 'parent_is_file' 'a file is on the way of the path'
            return $state
        }
        if ($isLast) {
            $state.exists = $true
            $state.isDirectory = $isDirectory
        }
    }
    return $state
}

# Rules 1 to 4 for one normalized path. Returns { issue, state }.
function Test-HarnessProposalPathRules {
    param([string]$Root, [string]$Path, [switch]$SkipProtected)

    $issue = Test-HarnessProposalPathForm -Path $Path
    if ($null -eq $issue) { $issue = Test-HarnessProposalPathInside -Root $Root -Path $Path }
    if ($null -eq $issue) { $issue = Test-HarnessProposalPathPolicy -Path $Path -SkipProtected:$SkipProtected }
    if ($null -ne $issue) { return [pscustomobject]@{ issue = $issue; state = $null } }
    $state = Get-HarnessProposalPathState -Root $Root -Path $Path
    return [pscustomobject]@{ issue = $state.issue; state = $state }
}

# ---------------------------------------------------------------------------
# FR-502 content rules
# ---------------------------------------------------------------------------

# Rule 8 for one line of file content. Returns $true for a placeholder marker.
function Test-HarnessProposalPlaceholderLine {
    param([AllowEmptyString()][string]$Line)

    $trimmed = $Line.Trim()
    if ($trimmed -ceq '...' -or $trimmed -ceq [string][char]0x2026) { return $true }

    $rest = $null
    foreach ($prefix in $script:HarnessProposalCommentPrefixes) {
        if ($trimmed.StartsWith($prefix, [System.StringComparison]::Ordinal)) {
            $rest = $trimmed.Substring($prefix.Length)
            break
        }
    }
    if ($null -eq $rest) { return $false }
    foreach ($closer in $script:HarnessProposalCommentClosers) {
        if ($rest.EndsWith($closer, [System.StringComparison]::Ordinal)) {
            $rest = $rest.Substring(0, $rest.Length - $closer.Length)
            break
        }
    }
    $spaced = $rest.Trim().ToLowerInvariant()
    # A comment made only of an ellipsis ('// ...', '# ...', '<!-- ... -->').
    if ($spaced.Length -ge 3 -and $spaced.Trim('.').Length -eq 0) { return $true }
    if ($spaced -ceq [string][char]0x2026) { return $true }
    $text = $spaced.Trim([char[]]@(' ', "`t", '.', [char]0x2026))
    if ($text.Length -eq 0) { return $false }
    foreach ($pattern in $script:HarnessProposalPlaceholderPatterns) {
        if ([System.Text.RegularExpressions.Regex]::IsMatch($text, $pattern)) { return $true }
    }
    return $false
}

function Get-HarnessProposalLineEndings {
    param([byte[]]$Bytes)

    $crlf = 0; $lf = 0; $cr = 0
    for ($k = 0; $k -lt $Bytes.Length; $k++) {
        if ($Bytes[$k] -eq 13) {
            if ($k + 1 -lt $Bytes.Length -and $Bytes[$k + 1] -eq 10) { $crlf++; $k++ } else { $cr++ }
        }
        elseif ($Bytes[$k] -eq 10) { $lf++ }
    }
    if ($crlf -eq 0 -and $lf -eq 0 -and $cr -eq 0) { return 'none' }
    if ($cr -eq 0 -and $lf -eq 0) { return 'crlf' }
    if ($cr -eq 0 -and $crlf -eq 0) { return 'lf' }
    return 'mixed'
}

# ---------------------------------------------------------------------------
# FR-502 validator
# ---------------------------------------------------------------------------

# Phase 8 FR-810 (D-808): the flag of a proposed path, by the file name only: the code
# dependency_file_changed, build_config_changed or $null. The name lists are the shared
# file policy. Pure; the status of a proposal never depends on it.
function Get-HarnessProposalFlagCode {
    param([AllowNull()][string]$Path)

    if ([string]::IsNullOrEmpty($Path)) { return $null }
    $name = $Path.Replace('\', '/')
    $slash = $name.LastIndexOf('/')
    if ($slash -ge 0) { $name = $name.Substring($slash + 1) }
    foreach ($pattern in @(Get-HarnessFilePolicyDependencyPatterns)) {
        if ([regex]::IsMatch($name, $pattern)) { return 'dependency_file_changed' }
    }
    foreach ($pattern in @(Get-HarnessFilePolicyBuildConfigPatterns)) {
        if ([regex]::IsMatch($name, $pattern)) { return 'build_config_changed' }
    }
    return $null
}

# Adds validationErrors[], actions, hashes and warnings to a parsed proposal and returns it.
# -ContextFiles: the run's context.files[] records { path, sha256 }. Reads the target only
# for paths that passed rules 1 and 2; never writes, never creates a directory.
function Test-HarnessProposal {
    param(
        [Parameter(Mandatory = $true)]$Proposal,
        [Parameter(Mandatory = $true)][string]$TargetRoot,
        [AllowNull()][object[]]$ContextFiles = @(),
        $Limits = $null
    )

    if ($null -eq $Limits) { $Limits = $Proposal.limits }
    if ($null -eq $Limits) { $Limits = Get-HarnessProposalDefaultLimits }
    if ($null -eq $ContextFiles) { $ContextFiles = @() }
    $root = Get-HarnessProposalCanonicalRoot -TargetRoot $TargetRoot
    $utf8 = New-Object System.Text.UTF8Encoding($false)

    # Rule 1 preamble: '\' -> '/'.
    foreach ($entry in @($Proposal.files) + @($Proposal.changes)) {
        if ($entry.path.Contains('\')) {
            Add-HarnessProposalWarning -Target $Proposal -Code 'path_backslash' -Path $entry.path -Fixed 'backslashes in the path were replaced by /'
            $entry.path = $entry.path.Replace('\', '/')
        }
    }

    $fileStates = @{}
    foreach ($file in $Proposal.files) {
        # Rule 9, BOM first, so hashes and sizes are over the content without it.
        if ($file.content.Length -gt 0 -and $file.content[0] -eq [char]0xFEFF) {
            $file.content = $file.content.Substring(1)
            Add-HarnessProposalWarning -Target $Proposal -Code 'content_bom' -Path $file.path -Fixed 'a leading byte order mark was removed'
        }
        $bytes = $utf8.GetBytes($file.content)
        $file.sizeBytes = $bytes.Length
        $file.sha256 = Get-HarnessProposalBytesSha256 -Bytes $bytes

        # Rules 1 to 4.
        $check = Test-HarnessProposalPathRules -Root $root -Path $file.path
        if ($null -ne $check.issue) {
            Add-HarnessProposalValidationError -Proposal $Proposal -Code $check.issue.code -Path $file.path -Fixed $check.issue.fixed
        }
        else { $fileStates[$file.index] = $check.state }
    }

    # Phase 8 FR-810: a proposed dependency or build file is flagged, never refused. The
    # paths of the change items count too (Claude applies them by hand); a path named by a
    # file and by a change item is flagged once.
    $flaggedPaths = @{}
    foreach ($entry in @($Proposal.files) + @($Proposal.changes)) {
        $flag = Get-HarnessProposalFlagCode -Path $entry.path
        if ($null -eq $flag -or $flaggedPaths.ContainsKey($entry.path.ToUpperInvariant())) { continue }
        $flaggedPaths[$entry.path.ToUpperInvariant()] = $true
        if ($flag -ceq 'dependency_file_changed') {
            Add-HarnessProposalWarning -Target $Proposal -Code $flag -Path $entry.path -Fixed 'a dependency manifest or lock file is proposed'
        }
        else {
            Add-HarnessProposalWarning -Target $Proposal -Code $flag -Path $entry.path -Fixed 'a build or test configuration file is proposed'
        }
    }

    $changeStates = [System.Collections.Generic.List[object]]::new()
    foreach ($change in $Proposal.changes) {
        $check = Test-HarnessProposalPathRules -Root $root -Path $change.path
        if ($null -ne $check.issue -and $check.issue.code -eq 'path_protected') {
            Add-HarnessProposalWarning -Target $Proposal -Code 'change_protected' -Path $change.path -Fixed 'a change names a protected tooling path'
            $check = Test-HarnessProposalPathRules -Root $root -Path $change.path -SkipProtected
        }
        if ($null -ne $check.issue) {
            Add-HarnessProposalValidationError -Proposal $Proposal -Code $check.issue.code -Path $change.path -Fixed $check.issue.fixed
            $changeStates.Add($null)
        }
        else { $changeStates.Add($check.state) }
    }

    # Rule 5, duplicates.
    $firstByPath = @{}
    foreach ($file in $Proposal.files) {
        $key = $file.path.ToUpperInvariant()
        if ($firstByPath.ContainsKey($key)) {
            Add-HarnessProposalValidationError -Proposal $Proposal -Code 'duplicate_path' -Path $file.path -Fixed 'two FILE: blocks name the same path'
        }
        else { $firstByPath[$key] = $file }
    }
    $changeSeen = @{}
    foreach ($change in $Proposal.changes) {
        $key = $change.path.ToUpperInvariant()
        if ($changeSeen.ContainsKey($key)) {
            Add-HarnessProposalWarning -Target $Proposal -Code 'duplicate_change' -Path $change.path -Fixed 'two change items name the same path'
        }
        else { $changeSeen[$key] = $true }
    }

    # Rules 6 and 7, action and declared intent.
    foreach ($file in $Proposal.files) {
        if (-not $fileStates.ContainsKey($file.index)) { continue }
        $state = $fileStates[$file.index]
        $declared = $changeSeen.ContainsKey($file.path.ToUpperInvariant())
        if (-not $state.exists) {
            $file.action = 'create'
            if ($declared) {
                Add-HarnessProposalValidationError -Proposal $Proposal -Code 'action_mismatch' -Path $file.path -Fixed 'a new file is listed under CHANGES TO EXISTING FILES'
            }
            continue
        }
        if ($state.isDirectory) {
            $file.action = 'create'
            Add-HarnessProposalValidationError -Proposal $Proposal -Code 'create_over_directory' -Path $file.path -Fixed 'a directory of that name exists'
            if ($declared) {
                Add-HarnessProposalValidationError -Proposal $Proposal -Code 'action_mismatch' -Path $file.path -Fixed 'a new file is listed under CHANGES TO EXISTING FILES'
            }
            continue
        }

        $file.action = 'replace'
        $currentBytes = [System.IO.File]::ReadAllBytes($state.fullPath)
        $file.currentSha256 = Get-HarnessProposalBytesSha256 -Bytes $currentBytes
        $file.currentLineEndings = Get-HarnessProposalLineEndings -Bytes $currentBytes

        $record = $null
        $caseOnly = $false
        foreach ($candidate in $ContextFiles) {
            if ($null -eq $candidate) { continue }
            $candidatePath = ([string]$candidate.path).Replace('\', '/')
            if ([string]::Equals($candidatePath, $file.path, [System.StringComparison]::Ordinal)) { $record = $candidate; break }
            if ([string]::Equals($candidatePath, $file.path, [System.StringComparison]::OrdinalIgnoreCase)) { $caseOnly = $true }
        }
        if ($null -eq $record) {
            if ($caseOnly) {
                Add-HarnessProposalValidationError -Proposal $Proposal -Code 'path_case_mismatch' -Path $file.path -Fixed 'the path differs in case from the context record'
            }
            else {
                Add-HarnessProposalValidationError -Proposal $Proposal -Code 'replace_without_full_context' -Path $file.path -Fixed 'an existing file that was not in the context'
            }
        }
        elseif (-not [string]::Equals([string]$record.sha256, $file.currentSha256, [System.StringComparison]::OrdinalIgnoreCase)) {
            Add-HarnessProposalValidationError -Proposal $Proposal -Code 'stale_context' -Path $file.path -Fixed 'the file changed since the context was built'
        }

        $currentText = $utf8.GetString($currentBytes)
        if ($currentText.Length -gt 0 -and $currentText[0] -eq [char]0xFEFF) { $currentText = $currentText.Substring(1) }
        if ([string]::Equals($currentText.Replace("`r`n", "`n"), $file.content.Replace("`r`n", "`n"), [System.StringComparison]::Ordinal)) {
            Add-HarnessProposalWarning -Target $Proposal -Code 'no_op_replace' -Path $file.path -Fixed 'the replacement equals the current text'
        }
        if (-not $declared) {
            Add-HarnessProposalValidationError -Proposal $Proposal -Code 'action_mismatch' -Path $file.path -Fixed 'a replaced file is not listed under CHANGES TO EXISTING FILES'
        }
    }

    $changeIndex = 0
    foreach ($change in $Proposal.changes) {
        $state = $changeStates[$changeIndex]
        $changeIndex++
        if ($null -eq $state) { continue }
        if ($firstByPath.ContainsKey($change.path.ToUpperInvariant())) { continue }
        if (-not $state.exists) {
            Add-HarnessProposalWarning -Target $Proposal -Code 'change_target_missing' -Path $change.path -Fixed 'a change names a file that does not exist'
        }
    }

    # Rules 8 and 9, placeholders and content.
    $totalChars = 0
    foreach ($file in $Proposal.files) {
        $totalChars += $file.content.Length
        $fileLines = $file.content.Split([char]10)
        for ($k = 0; $k -lt $fileLines.Count; $k++) {
            if (Test-HarnessProposalPlaceholderLine -Line $fileLines[$k]) {
                Add-HarnessProposalValidationError -Proposal $Proposal -Code 'placeholder_marker' -Path $file.path -Fixed ('placeholder marker at file line ' + ($k + 1))
            }
        }
        if ($file.content.IndexOf([char]0) -ge 0) {
            Add-HarnessProposalValidationError -Proposal $Proposal -Code 'content_binary' -Path $file.path -Fixed 'the content holds a NUL character'
        }
        if ($file.content.IndexOfAny($script:HarnessProposalBidiChars) -ge 0) {
            Add-HarnessProposalValidationError -Proposal $Proposal -Code 'content_bidi_control' -Path $file.path -Fixed 'the content holds a bidi control character'
        }
        if ($file.sizeBytes -gt [int]$Limits.maxFileBytes) {
            Add-HarnessProposalValidationError -Proposal $Proposal -Code 'file_too_large' -Path $file.path -Fixed 'the file exceeds the per-file byte limit'
        }
    }
    if ($Proposal.files.Count -gt [int]$Limits.maxFiles) {
        Add-HarnessProposalValidationError -Proposal $Proposal -Code 'too_many_files' -Path $null -Fixed 'more FILE: blocks than allowed'
    }
    if ($totalChars -gt [int]$Limits.maxTotalChars) {
        Add-HarnessProposalValidationError -Proposal $Proposal -Code 'proposal_too_large' -Path $null -Fixed 'all files together exceed the character limit'
    }

    # Rule 10.
    if ($Proposal.files.Count -eq 0 -and $Proposal.changes.Count -eq 0 -and $Proposal.openQuestions.Count -eq 0) {
        Add-HarnessProposalValidationError -Proposal $Proposal -Code 'empty_proposal' -Path $null -Fixed 'no files, no changes and no open questions'
    }

    return $Proposal
}

# ---------------------------------------------------------------------------
# Status and proposal.json (FR-503 outcome, FR-507)
# ---------------------------------------------------------------------------

function Get-HarnessProposalStatus {
    param([Parameter(Mandatory = $true)]$Proposal)

    if ($Proposal.parseErrors.Count -gt 0 -or $Proposal.validationErrors.Count -gt 0) { return 'invalid' }
    if ($Proposal.openQuestions.Count -gt 0) { return 'needs_input' }
    return 'valid'
}

function Get-HarnessProposalContentFileName {
    param([int]$Index)
    return ($Index.ToString('00', [System.Globalization.CultureInfo]::InvariantCulture) + '.txt')
}

# The proposal.json object (FR-507). $Spec { name, revision, file, sha256 }; $Model { agent, profile, model }.
function New-HarnessProposalDocument {
    param(
        [Parameter(Mandatory = $true)]$Proposal,
        [Parameter(Mandatory = $true)][string]$RunId,
        $Spec = $null,
        $ContextSha256 = $null,
        $Model = $null
    )

    $files = [System.Collections.Generic.List[object]]::new()
    foreach ($file in $Proposal.files) {
        $files.Add([ordered]@{
            index              = [int]$file.index
            path               = $file.path
            action             = $file.action
            language           = $file.language
            content            = $file.content
            sha256             = (Get-HarnessProposalTextSha256 -Text $file.content)
            sizeBytes          = (New-Object System.Text.UTF8Encoding($false)).GetByteCount($file.content)
            contentFile        = ('files/' + (Get-HarnessProposalContentFileName -Index ([int]$file.index)))
            currentSha256      = $file.currentSha256
            currentLineEndings = $file.currentLineEndings
        })
    }
    $changes = [System.Collections.Generic.List[object]]::new()
    foreach ($change in $Proposal.changes) { $changes.Add([ordered]@{ path = $change.path; description = $change.description }) }
    $verification = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $Proposal.suggestedVerification) {
        $verification.Add([ordered]@{ text = [string]$item.text; executed = $false; trust = 'untrusted-draft' })
    }
    $parseErrors = [System.Collections.Generic.List[object]]::new()
    foreach ($e in $Proposal.parseErrors) { $parseErrors.Add([ordered]@{ code = $e.code; line = $e.line; detail = $e.detail }) }
    $validationErrors = [System.Collections.Generic.List[object]]::new()
    foreach ($e in $Proposal.validationErrors) { $validationErrors.Add([ordered]@{ code = $e.code; path = $e.path; detail = $e.detail }) }
    $warnings = [System.Collections.Generic.List[object]]::new()
    foreach ($w in $Proposal.warnings) { $warnings.Add([ordered]@{ code = $w.code; line = $w.line; path = $w.path; detail = $w.detail }) }

    $specObject = $null
    if ($null -ne $Spec) { $specObject = [ordered]@{ name = $Spec.name; revision = $Spec.revision; file = $Spec.file; sha256 = $Spec.sha256 } }
    $modelObject = $null
    if ($null -ne $Model) { $modelObject = [ordered]@{ agent = $Model.agent; profile = $Model.profile; model = $Model.model } }
    $limits = $Proposal.limits
    if ($null -eq $limits) { $limits = Get-HarnessProposalDefaultLimits }

    return [ordered]@{
        schemaVersion         = 1
        runId                 = $RunId
        status                = (Get-HarnessProposalStatus -Proposal $Proposal)
        trust                 = 'untrusted-draft'
        spec                  = $specObject
        contextSha256         = $ContextSha256
        model                 = $modelObject
        summary               = [string]$Proposal.summary
        files                 = @($files)
        changes               = @($changes)
        assumptions           = @($Proposal.assumptions | ForEach-Object { [string]$_ })
        risks                 = @($Proposal.risks | ForEach-Object { [string]$_ })
        openQuestions         = @($Proposal.openQuestions | ForEach-Object { [string]$_ })
        suggestedVerification = @($verification)
        parseErrors           = @($parseErrors)
        validationErrors      = @($validationErrors)
        warnings              = @($warnings)
        limits                = [ordered]@{
            maxFiles      = [int]$limits.maxFiles
            maxFileBytes  = [int]$limits.maxFileBytes
            maxTotalChars = [int]$limits.maxTotalChars
            maxRawChars   = [int]$limits.maxRawChars
        }
    }
}

# Writes proposal.json and files\NN.txt (UTF-8, no BOM) into an existing RUN folder
# (<harness>\runs\<id>\proposal). File names are index numbers, never a model path.
function Write-HarnessProposalArtifacts {
    param(
        [Parameter(Mandatory = $true)]$Document,
        [Parameter(Mandatory = $true)][string]$OutputDirectory
    )

    if (-not [System.IO.Directory]::Exists($OutputDirectory)) {
        throw "invalid_arguments: the proposal output folder does not exist"
    }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $filesDirectory = [System.IO.Path]::Combine($OutputDirectory, 'files')
    $written = [System.Collections.Generic.List[string]]::new()
    if (@($Document.files).Count -gt 0) {
        [void][System.IO.Directory]::CreateDirectory($filesDirectory)
        foreach ($file in $Document.files) {
            $path = [System.IO.Path]::Combine($filesDirectory, (Get-HarnessProposalContentFileName -Index ([int]$file.index)))
            [System.IO.File]::WriteAllBytes($path, $utf8.GetBytes([string]$file.content))
            $written.Add($path)
        }
    }
    $json = ConvertTo-Json -InputObject $Document -Depth 10
    $proposalFile = [System.IO.Path]::Combine($OutputDirectory, 'proposal.json')
    $jsonBytes = $utf8.GetBytes($json)
    [System.IO.File]::WriteAllBytes($proposalFile, $jsonBytes)
    return [pscustomobject]@{
        proposalFile = $proposalFile
        sha256       = (Get-HarnessProposalBytesSha256 -Bytes $jsonBytes)
        contentFiles = @($written)
    }
}
