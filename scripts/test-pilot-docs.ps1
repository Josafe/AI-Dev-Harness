<#
.SYNOPSIS
    Offline static check of the pilot documents (Phase 8 package G: FR-813, NFR-803, AC-810).

.DESCRIPTION
    Reads docs\pilot\protocol.md and docs\pilot\report-template.md and checks, with literal
    expectations of the spec (not values taken from the files):
      - both files exist and are not empty;
      - the protocol holds the FR-813 items: a complete workflow (the six steps), what each
        workflow records (run ids, exit code and category, warnings, share of the proposal
        changed, time per stage, footprint check), how a failure is reported (as recorded),
        that only real projects count for FR-405 (D-812), that the promotion is a separate
        owner decision with none before or during the pilot, and the "Before each session"
        checklist of package F;
      - the template has one row per workflow, with a target label and the columns of the
        README's promotion evidence plus the FR-813 item 1 records, and says that a target
        label is never a client name or a path;
      - neither file holds a drive path, a user path or a UNC path (NFR-803);
      - neither file holds a forbidden word. The list is the owner's (A-804): one word per
        line in a file outside the repository, named by -ForbiddenWordsFile or by the
        environment variable AI_HARNESS_FORBIDDEN_WORDS_FILE (blank lines and lines that
        start with # are ignored; matching ignores case). Without that file this part is
        SKIPPED and the output says so (it is never counted as verified). A file inside the
        repository is refused. A failure names the document and the line, never the word.
        The suite invents no word.

    -DocsRoot points the check at another folder with the same two files; it exists for the
    mutation proof (a temporary copy with an edit). Offline: no model, no network, no git.
    Writes nothing.
#>
param(
    [string]$DocsRoot = "",
    [string]$ForbiddenWordsFile = ""
)

$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($DocsRoot)) { $DocsRoot = Join-Path $root "docs\pilot" }
if ([string]::IsNullOrWhiteSpace($ForbiddenWordsFile)) { $ForbiddenWordsFile = [string]$env:AI_HARNESS_FORBIDDEN_WORDS_FILE }

$protocolPath = Join-Path $DocsRoot "protocol.md"
$templatePath = Join-Path $DocsRoot "report-template.md"

$utf8 = New-Object System.Text.UTF8Encoding($false)
$script:passed = 0
$script:failed = 0
$script:failedNames = New-Object 'System.Collections.Generic.List[string]'
$script:skipped = New-Object 'System.Collections.Generic.List[string]'

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:passed++
        Write-Host "  PASS  $Name"
    }
    catch {
        $script:failed++
        $script:failedNames.Add($Name)
        Write-Host "  FAIL  $Name" -ForegroundColor Red
        Write-Host "        $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Assert-True {
    param($Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Read-Doc {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "file not found: $(Split-Path -Leaf $Path)" }
    $text = [System.IO.File]::ReadAllText($Path, $utf8)
    if ([string]::IsNullOrWhiteSpace($text)) { throw "file is empty: $(Split-Path -Leaf $Path)" }
    return $text
}

# The tokens of $Required that $Text lacks (ordinal, ignoring case).
function Get-MissingTokens {
    param([string]$Text, [string[]]$Required)
    $missing = New-Object 'System.Collections.Generic.List[string]'
    foreach ($token in $Required) {
        if ($Text.IndexOf($token, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { $missing.Add($token) }
    }
    return @($missing)
}

# Patterns of a path that must not appear: a drive path, a user folder, a home shortcut, a
# user-level environment variable, a UNC path. Generic relative paths (runs\<id>, .ai\config.json)
# are allowed.
$pathPatterns = @(
    @{ Id = "drive-path";   Pattern = '(?i)(?<![A-Za-z0-9])[A-Za-z]:[\\/]' },
    @{ Id = "user-folder";  Pattern = '(?i)[\\/]users[\\/]' },
    @{ Id = "unix-home";    Pattern = '(?i)(?<![A-Za-z0-9.])/(home|root)/' },
    @{ Id = "home-shortcut"; Pattern = '(?<![A-Za-z0-9])~[\\/]' },
    @{ Id = "user-env-var"; Pattern = '(?i)%(userprofile|appdata|localappdata|homepath|temp|tmp)%' },
    @{ Id = "appdata-name"; Pattern = '(?i)appdata' },
    @{ Id = "unc-path";     Pattern = '(?<![\\A-Za-z0-9])\\\\[A-Za-z0-9_.$-]+\\' }
)

# "<file>:<line> (<pattern id>)" for each line of $Text that matches a path pattern.
function Get-PathFindings {
    param([string]$Text, [string]$FileName)
    $findings = New-Object 'System.Collections.Generic.List[string]'
    $lines = $Text -split "`r?`n"
    for ($i = 0; $i -lt $lines.Count; $i++) {
        foreach ($entry in $pathPatterns) {
            if ([System.Text.RegularExpressions.Regex]::IsMatch($lines[$i], $entry.Pattern)) {
                $findings.Add("$FileName`:$($i + 1) ($($entry.Id))")
            }
        }
    }
    return @($findings)
}

# "<file>:<line> (word <n>)" for each line that holds a word of $Words (n counts the list's words
# from 1, so the word itself never reaches the output).
function Get-WordFindings {
    param([string]$Text, [string]$FileName, [string[]]$Words)
    $findings = New-Object 'System.Collections.Generic.List[string]'
    $lines = $Text -split "`r?`n"
    for ($i = 0; $i -lt $lines.Count; $i++) {
        for ($w = 0; $w -lt $Words.Count; $w++) {
            if ($lines[$i].IndexOf($Words[$w], [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $findings.Add("$FileName`:$($i + 1) (word $($w + 1))")
            }
        }
    }
    return @($findings)
}

Write-Host "Pilot documents (FR-813, NFR-803, AC-810)"

$protocol = ""
$template = ""
$protocolReadError = ""
$templateReadError = ""
try { $protocol = Read-Doc $protocolPath } catch { $protocolReadError = $_.Exception.Message }
try { $template = Read-Doc $templatePath } catch { $templateReadError = $_.Exception.Message }

# --- the scanners themselves (in-memory samples; nothing here is scanned as a document) ---------
Test-Case "path scanner: flags a drive path, a user folder, a home shortcut, a user variable and a UNC path" {
    $samples = @(
        @{ Text = ("see " + "C" + ":" + "\work\project"); Id = "drive-path" },
        @{ Text = ("see " + "d" + ":" + "/work/project"); Id = "drive-path" },
        @{ Text = ("see " + "\Users" + "\someone\project"); Id = "user-folder" },
        @{ Text = ("see " + "/home" + "/someone/project"); Id = "unix-home" },
        @{ Text = ("see " + "~" + "/project"); Id = "home-shortcut" },
        @{ Text = ("see " + "%" + "APPDATA" + "%" + "\x"); Id = "user-env-var" },
        @{ Text = ("see " + "\\" + "server" + "\share"); Id = "unc-path" }
    )
    foreach ($sample in $samples) {
        $found = @(Get-PathFindings $sample.Text "sample.md")
        Assert-True (@($found | Where-Object { $_ -like "*($($sample.Id))" }).Count -ge 1) ("sample of '" + $sample.Id + "' not flagged")
    }
}

Test-Case "path scanner: lets generic relative paths and labels through" {
    $text = "Use runs\<id>\manifest.json, <target>\.ai-harness\specs\, .ai/config.json, docs/pilot/protocol.md, a label such as project-1, and the text exit code: 2 or http://example.invalid is not a path."
    $found = @(Get-PathFindings $text "sample.md")
    Assert-True ($found.Count -eq 0) ("false positive: " + ($found -join "; "))
}

Test-Case "word scanner: finds a word ignoring case and names the line and the list position, not the word" {
    $found = @(Get-WordFindings "one`nthis line has MarkerWord inside`nthree" "sample.md" @("other", "markerword"))
    Assert-True ($found.Count -eq 1) "expected one finding"
    Assert-True ($found[0] -ceq "sample.md:2 (word 2)") ("finding text: " + $found[0])
}

# --- AC-810: the files ------------------------------------------------------------------------
Test-Case "AC-810 docs\pilot\protocol.md exists and is not empty" {
    Assert-True ($protocolReadError -eq "") $protocolReadError
}

Test-Case "AC-810 docs\pilot\report-template.md exists and is not empty" {
    Assert-True ($templateReadError -eq "") $templateReadError
}

# --- FR-813 item 1 and 3: the protocol ---------------------------------------------------------
$protocolGroups = [ordered]@{
    "what counts: only real projects count for FR-405 (D-812), test targets do not" = @(
        "FR-405", "D-812", "real project", "do not count", "at least 3 complete workflows", "at least 2 real projects")
    "promotion: a separate owner decision after the pilot, none before or during" = @(
        "separate owner decision", "after the pilot", "no promotion before or during the pilot")
    "a complete workflow: the six steps" = @(
        "A complete workflow", "specify", "approve", "develop", "proposal check", "-Verify", "the apply", "record", "-NotVerified")
    "what each workflow records" = @(
        "What each workflow records", "Run ids", "Exit code", "category", "Warnings", "Share of the proposal changed",
        "Time per stage", "Footprint check", "Target label", "git status --porcelain")
    "how a failure is reported: exactly as recorded" = @(
        "How a failure is reported", "exactly as recorded", "status -RunId", "ERROR:", "UNTRUSTED DRAFT", "CHECKED:")
    "record -NotVerified exits 3 (needs_human_input), by design and not a failure, in the step and in the exit code list" = @(
        '`record -NotVerified` exits 3', "needs_human_input", "application not verified", "not a failure of the workflow",
        'verification incomplete, or `record -NotVerified`')
    "Before each session: the checklist of package F" = @(
        "Before each session", "OLLAMA_CONTEXT_LENGTH", "contextWindow", "openai-compatible", "doctor", "Ollama",
        "prompt_truncated_suspected", '`default`', "Worktree", "opt-in", "specification", "test only", "environment",
        ".ai/config.json", "reverts it before any commit")
}
foreach ($group in $protocolGroups.Keys) {
    Test-Case ("FR-813 protocol: " + $group) {
        Assert-True ($protocolReadError -eq "") $protocolReadError
        $missing = Get-MissingTokens $protocol $protocolGroups[$group]
        Assert-True ($missing.Count -eq 0) ("missing: " + ($missing -join " | "))
    }
}

# --- FR-813 item 2: the template ---------------------------------------------------------------
Test-Case "FR-813 template: one row per workflow, with the columns of the promotion evidence and the item 1 records" {
    Assert-True ($templateReadError -eq "") $templateReadError
    $header = @($template -split "`r?`n" | Where-Object { $_ -match '^\|\s*#\s*\|' } | Select-Object -First 1)
    Assert-True ($header.Count -eq 1) "no table header row starting with '| # |'"
    $columns = @("Target label", "Run ids", "Command", "Exit code", "Failure as recorded", "Skill's report of the failure",
        "Footprint check", "Share of the proposal changed", "Time per stage", "Verification", "Warnings", "Complete?")
    $missing = Get-MissingTokens $header[0] $columns
    Assert-True ($missing.Count -eq 0) ("missing columns: " + ($missing -join " | "))
    $rows = @($template -split "`r?`n" | Where-Object { $_ -match '^\|\s*[0-9]+\s*\|' })
    Assert-True ($rows.Count -ge 1) "no numbered workflow row"
}

Test-Case "FR-813 template: a target label is never a client name or a path; only real projects count; the promotion is the owner's" {
    Assert-True ($templateReadError -eq "") $templateReadError
    $missing = Get-MissingTokens $template @("never a client name", "a path", "FR-405", "D-812", "only runs on real projects",
        "UNTRUSTED DRAFT", "CHECKED:", "separate decision of the owner", "does not promote")
    Assert-True ($missing.Count -eq 0) ("missing: " + ($missing -join " | "))
}

# --- FR-813 item 4, NFR-803: no path, no forbidden word -----------------------------------------
Test-Case "NFR-803 protocol: no drive path, user path or UNC path" {
    Assert-True ($protocolReadError -eq "") $protocolReadError
    $found = @(Get-PathFindings $protocol "protocol.md")
    Assert-True ($found.Count -eq 0) ("path found at: " + ($found -join "; "))
}

Test-Case "NFR-803 report-template: no drive path, user path or UNC path" {
    Assert-True ($templateReadError -eq "") $templateReadError
    $found = @(Get-PathFindings $template "report-template.md")
    Assert-True ($found.Count -eq 0) ("path found at: " + ($found -join "; "))
}

# The owner's list of forbidden words (A-804).
$forbiddenWords = @()
$forbiddenSkipReason = ""
$forbiddenProblem = ""
if ([string]::IsNullOrWhiteSpace($ForbiddenWordsFile)) {
    $forbiddenSkipReason = "no forbidden-words file given (-ForbiddenWordsFile or AI_HARNESS_FORBIDDEN_WORDS_FILE)"
}
elseif (-not (Test-Path -LiteralPath $ForbiddenWordsFile -PathType Leaf)) {
    $forbiddenSkipReason = "the forbidden-words file does not exist"
}
else {
    $listPath = (Resolve-Path -LiteralPath $ForbiddenWordsFile).ProviderPath
    $repositoryPrefix = ([System.IO.Path]::GetFullPath($root)).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    if ($listPath.StartsWith($repositoryPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $forbiddenProblem = "the forbidden-words file is inside the repository: keep it outside, so the words are never committed"
    }
    else {
        $forbiddenWords = @([System.IO.File]::ReadAllLines($listPath, $utf8) | ForEach-Object { $_.Trim() } |
                Where-Object { $_.Length -gt 0 -and -not $_.StartsWith("#") })
        if ($forbiddenWords.Count -eq 0) { $forbiddenSkipReason = "the forbidden-words file holds no word" }
    }
}

if ($forbiddenProblem -ne "") {
    Test-Case "NFR-803 forbidden words: the owner's list is outside the repository" { throw $forbiddenProblem }
}
elseif ($forbiddenSkipReason -ne "") {
    $script:skipped.Add("NFR-803-forbidden-words")
    Write-Host "  SKIP  NFR-803 forbidden words (A-804): $forbiddenSkipReason; this part is NOT verified" -ForegroundColor Yellow
}
else {
    Test-Case "NFR-803 forbidden words: neither file holds a word of the owner's list ($($forbiddenWords.Count) word(s))" {
        Assert-True ($protocolReadError -eq "" -and $templateReadError -eq "") "a pilot file could not be read"
        $found = @(Get-WordFindings $protocol "protocol.md" $forbiddenWords) + @(Get-WordFindings $template "report-template.md" $forbiddenWords)
        Assert-True ($found.Count -eq 0) ("forbidden word at: " + ($found -join "; "))
    }
}

Write-Host ""
Write-Host "Passed: $script:passed"
Write-Host "Failed: $script:failed"
if ($script:skipped.Count -gt 0) {
    Write-Host ("SKIPPED_TESTS: " + ($script:skipped -join ", "))
}
if ($script:failed -gt 0) {
    Write-Host ("FAILED_TESTS: " + ($script:failedNames -join " | "))
    Write-Host "STATUS: FAIL" -ForegroundColor Red
    exit 1
}
Write-Host "STATUS: PASS" -ForegroundColor Green
exit 0
