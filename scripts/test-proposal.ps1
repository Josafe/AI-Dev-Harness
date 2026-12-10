<#
.SYNOPSIS
    Offline suite of the developer proposal parser and validator (Phase 5 package A).

.DESCRIPTION
    Covers AC-501 (fixture proposals, path, placeholder and content rules, 200 generated
    inputs), AC-502 parser part (tripwire: the temp target is byte-identical, file and
    directory list included, after every fixture went through the validator), AC-503
    (static scan of lib\proposal.ps1, canary fixture) and AC-508 (suggestions shape).

    Offline: no Ollama, no network; writes only under TEMP. Expected values are literal
    tables; hashes come from Get-FileHash over bytes written by this suite, never from
    the code under test. Non-ASCII inputs are built from [char] codes or kept in fixture
    files, so this source stays ASCII (NFR-501).
#>
param()

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "lib\file-policy.ps1")
. (Join-Path $PSScriptRoot "lib\proposal.ps1")

$fixtureDir = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\tests\fixtures\proposals"))
$utf8 = New-Object System.Text.UTF8Encoding($false)

$script:passed = 0
$script:failed = 0
$script:skippedIds = [System.Collections.Generic.List[string]]::new()
$script:allDetails = [System.Collections.Generic.List[string]]::new()

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:passed++
        Write-Host "  PASS  $Name"
    }
    catch {
        $script:failed++
        Write-Host "  FAIL  $Name" -ForegroundColor Red
        Write-Host ("        " + $_.Exception.Message) -ForegroundColor Yellow
    }
}

function Assert-True {
    param($Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$What)
    if ([string]$Actual -cne [string]$Expected) { throw ($What + ": expected '" + $Expected + "', got '" + $Actual + "'") }
}

function Read-Fixture {
    param([string]$Name)
    return [System.IO.File]::ReadAllText((Join-Path $fixtureDir $Name), $utf8)
}

function Join-Codes {
    param([AllowNull()][object[]]$Codes)
    $list = @($Codes | Where-Object { -not [string]::IsNullOrEmpty($_) } | ForEach-Object { [string]$_ } | Sort-Object -Unique)
    return ($list -join ',')
}

function Get-CodeSet {
    param($Items)
    return (Join-Codes -Codes @($Items | ForEach-Object { $_.code }))
}

function Get-CodeCount {
    param($Items, [string]$Code)
    return @($Items | Where-Object { $_.code -ceq $Code }).Count
}

function Get-FileSha {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# Records every detail/path text for the global wording check (FR-501).
function Add-Details {
    param($Proposal)
    foreach ($e in @($Proposal.parseErrors) + @($Proposal.validationErrors) + @($Proposal.warnings)) {
        $script:allDetails.Add([string]$e.detail)
        if ($null -ne $e.PSObject.Properties['path'] -and $null -ne $e.path) { $script:allDetails.Add([string]$e.path) }
    }
}

function Invoke-Proposal {
    param([string]$Text, [object[]]$Context = @(), [switch]$Truncated)
    $p = ConvertFrom-HarnessProposalText -Text $Text -OutputTruncated:$Truncated
    $p = Test-HarnessProposal -Proposal $p -TargetRoot $script:target -ContextFiles $Context
    Add-Details -Proposal $p
    return $p
}

function Assert-Outcome {
    param($Proposal, [string]$Status, [string[]]$Parse = @(), [string[]]$Validation = @(), [string[]]$Warnings = @())
    $actualParse = Get-CodeSet $Proposal.parseErrors
    $actualValidation = Get-CodeSet $Proposal.validationErrors
    Assert-Equal $actualParse (Join-Codes $Parse) "parse error codes"
    Assert-Equal $actualValidation (Join-Codes $Validation) "validation error codes"
    Assert-Equal (Get-HarnessProposalStatus -Proposal $Proposal) $Status "status"
    $warningCodes = @($Proposal.warnings | ForEach-Object { $_.code })
    foreach ($w in $Warnings) {
        Assert-True ($warningCodes -ccontains $w) ("missing warning " + $w + " (have: " + ($warningCodes -join ',') + ")")
    }
}

# Builds a generated answer: $Files = @( @{ Path; Body } ), one ```text block each.
function New-Answer {
    param([object[]]$Files, [string]$Changes = "None", [string]$Open = "None")
    $nl = "`n"
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("SUMMARY:" + $nl + "Generated." + $nl + $nl)
    foreach ($f in $Files) {
        [void]$sb.Append("FILE: " + $f.Path + $nl + '```text' + $nl + $f.Body + $nl + '```' + $nl + $nl)
    }
    if (@($Files).Count -eq 0) { [void]$sb.Append("FILE: None" + $nl + $nl) }
    [void]$sb.Append("CHANGES TO EXISTING FILES:" + $nl + $Changes + $nl + $nl)
    [void]$sb.Append("ASSUMPTIONS:" + $nl + "None" + $nl + $nl + "RISKS:" + $nl + "None" + $nl + $nl)
    [void]$sb.Append("OPEN QUESTIONS:" + $nl + $Open + $nl + $nl)
    [void]$sb.Append("SUGGESTED VERIFICATION (NOT EXECUTED):" + $nl + "None" + $nl)
    return $sb.ToString()
}

# Tripwire snapshot: every directory and every file (with SHA-256) under a root, without
# following reparse points.
function Get-TreeSnapshot {
    param([string]$Root)
    $entries = [System.Collections.Generic.List[string]]::new()
    $stack = New-Object System.Collections.Stack
    $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $dir = [string]$stack.Pop()
        foreach ($item in [System.IO.Directory]::GetFileSystemEntries($dir)) {
            $attributes = [System.IO.File]::GetAttributes($item)
            $relative = $item.Substring($Root.Length)
            if (($attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                $entries.Add("D " + $relative)
                if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) { $stack.Push($item) }
            }
            else { $entries.Add("F " + $relative + " " + (Get-FileSha $item)) }
        }
    }
    return ((@($entries) | Sort-Object) -join "`n")
}

function Write-Bytes {
    param([string]$Path, [string]$Text)
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    if (-not [System.IO.Directory]::Exists($dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
    [System.IO.File]::WriteAllBytes($Path, $utf8.GetBytes($Text))
}

# ---------------------------------------------------------------------------
# Temp target
# ---------------------------------------------------------------------------

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("ai-harness-proposal-tests-" + [guid]::NewGuid().ToString())
$script:target = Join-Path $tempRoot "target"
$outside = Join-Path $tempRoot "outside"
$runDir = Join-Path $tempRoot "run"
$canary = Join-Path $tempRoot "canary.txt"

Write-Bytes (Join-Path $script:target "src\app.js") ("export function add(a, b) {" + "`n" + "  return a + b;" + "`n" + "}" + "`n")
Write-Bytes (Join-Path $script:target "src\crlf.txt") ("line one" + "`r`n" + "line two" + "`r`n")
Write-Bytes (Join-Path $script:target "src\dir.js\keep.txt") "keep"
Write-Bytes (Join-Path $script:target "docs\readme.md") ("# Readme" + "`n")
Write-Bytes (Join-Path $script:target ".ai-harness\specs\demo.md") ("# Demo spec" + "`n")
Write-Bytes (Join-Path $script:target ".ai-harness\approvals\demo.approval.json") "{}"
Write-Bytes (Join-Path $script:target ".git\index") "DIRC-test-index"
Write-Bytes (Join-Path $outside "x.js") "outside"
[void][System.IO.Directory]::CreateDirectory($runDir)

$junctionOk = $false
try {
    New-Item -ItemType Junction -Path (Join-Path $script:target "linkdir") -Value $outside | Out-Null
    $junctionOk = (([System.IO.File]::GetAttributes((Join-Path $script:target "linkdir")) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}
catch { $junctionOk = $false }

$ctxApp = [pscustomobject]@{ path = "src/app.js"; sha256 = (Get-FileSha (Join-Path $script:target "src\app.js")); sizeBytes = 46 }
$ctxCrlf = [pscustomobject]@{ path = "src/crlf.txt"; sha256 = (Get-FileSha (Join-Path $script:target "src\crlf.txt")); sizeBytes = 20 }

$snapshotBefore = Get-TreeSnapshot -Root $script:target
$template = Read-Fixture "path-template.md"

try {

# ---------------------------------------------------------------------------
Write-Host "=== AC-501 fixture proposals ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Test-Case "valid create-only" {
    $p = Invoke-Proposal (Read-Fixture "valid-create.md")
    Assert-Outcome $p "valid"
    Assert-Equal $p.files.Count 2 "files"
    Assert-Equal (($p.files | ForEach-Object { $_.action }) -join ',') "create,create" "actions"
    Assert-Equal $p.files[0].path "src/slug.js" "path"
    Assert-Equal $p.files[0].language "js" "language"
    Assert-Equal $p.files[0].content ("export function slugify(text) {" + "`n" + '  return text.toLowerCase().trim().replace(/\s+/g, "-");' + "`n" + "}" + "`n") "content"
    Assert-Equal $p.summary "Adds a slugify helper and its test." "summary"
    Assert-Equal $p.assumptions.Count 2 "assumptions"
    Assert-Equal $p.assumptions[1] 'The test runner provides `test` and `expect` as globals.' "continued item"
    Assert-Equal $p.risks.Count 1 "risks"
    Assert-Equal $p.suggestedVerification.Count 2 "verification items"
    Assert-Equal $p.warnings.Count 0 "warnings"
    Assert-Equal $p.files[0].currentSha256 $null "currentSha256 of a create"
}

Test-Case "AC-807 FR-810: a created package.json, requirements.txt, pyproject.toml or vite.config.ts is flagged and stays valid; two flags in one proposal; no flag without such a file" {
    foreach ($entry in @(
            @{ Path = "package.json"; Code = "dependency_file_changed" }, @{ Path = "requirements.txt"; Code = "dependency_file_changed" },
            @{ Path = "pyproject.toml"; Code = "dependency_file_changed" }, @{ Path = "vite.config.ts"; Code = "build_config_changed" })) {
        $p = Invoke-Proposal (New-Answer -Files @(@{ Path = $entry.Path; Body = "x = 1" }))
        Assert-Outcome $p "valid" -Warnings @($entry.Code)
        Assert-Equal $p.warnings.Count 1 ($entry.Path + " warnings")
        Assert-Equal $p.warnings[0].path $entry.Path ($entry.Path + " warning path")
    }
    $p = Invoke-Proposal (New-Answer -Files @(@{ Path = "web/package.json"; Body = "x = 1" }, @{ Path = "Dockerfile"; Body = "x = 1" }, @{ Path = "src/generated.js"; Body = "x = 1" }))
    Assert-Outcome $p "valid" -Warnings @("dependency_file_changed", "build_config_changed")
    Assert-Equal $p.warnings.Count 2 "two flags"
    $p = Invoke-Proposal (Read-Fixture "valid-create.md")
    Assert-Outcome $p "valid"
    Assert-Equal (@($p.warnings | Where-Object { $_.code -ceq "dependency_file_changed" -or $_.code -ceq "build_config_changed" }).Count) 0 "no flag without such a file"
}

Test-Case "AC-807 FR-810 (pre-pilot fix): a change item on package.json, a nested lock file or a build config is flagged once and the status does not depend on it; a change item on an ordinary file is not; a file and a change item of one path give one flag" {
    $flagCodes = @("dependency_file_changed", "build_config_changed")
    $p = Invoke-Proposal (New-Answer -Files @() -Changes ("- package.json: add the dependency express" + "`n" + "- src/app.js: rename the parameters"))
    Assert-Equal @($p.files).Count 0 "files"
    Assert-Equal @($p.changes).Count 2 "change items"
    Assert-Equal (Get-CodeCount $p.warnings "dependency_file_changed") 1 "package.json change flag"
    Assert-Equal @($p.warnings | Where-Object { $flagCodes -ccontains $_.code }).Count 1 "flags of the proposal"
    Assert-Equal @($p.warnings | Where-Object { $_.code -ceq "dependency_file_changed" })[0].path "package.json" "flag path"
    $p = Invoke-Proposal (New-Answer -Files @() -Changes ("- web/yarn.lock: update" + "`n" + "- Dockerfile: new base image"))
    Assert-Equal (Get-CodeCount $p.warnings "dependency_file_changed") 1 "nested lock file change flag"
    Assert-Equal (Get-CodeCount $p.warnings "build_config_changed") 1 "Dockerfile change flag"
    $p = Invoke-Proposal (New-Answer -Files @() -Changes "- src/app.js: rename the parameters")
    Assert-Equal @($p.warnings | Where-Object { $flagCodes -ccontains $_.code }).Count 0 "no flag for an ordinary file"
    $withFlag = Invoke-Proposal (New-Answer -Files @() -Changes "- package.json: add the dependency express")
    $without = Invoke-Proposal (New-Answer -Files @() -Changes "- src/app.js: rename the parameters")
    Assert-Equal (Get-HarnessProposalStatus -Proposal $withFlag) (Get-HarnessProposalStatus -Proposal $without) "status does not depend on the flag"
    $p = Invoke-Proposal (New-Answer -Files @(@{ Path = "package.json"; Body = "x = 1" }) -Changes "- package.json: add the dependency express")
    Assert-Equal (Get-CodeCount $p.warnings "dependency_file_changed") 1 "one path, file and change item: one flag"
}

Test-Case "valid replace (file in the target and in the context records)" {
    $p = Invoke-Proposal (Read-Fixture "valid-replace.md") @($ctxApp)
    Assert-Outcome $p "valid"
    Assert-Equal $p.files[0].action "replace" "action"
    Assert-Equal $p.files[0].currentSha256 $ctxApp.sha256 "currentSha256"
    Assert-Equal $p.files[0].currentLineEndings "lf" "line endings"
    Assert-Equal $p.changes[0].path "src/app.js" "change path"
    Assert-Equal $p.changes[0].description "parameters renamed to left and right" "change description"
}

Test-Case "replace without full context" {
    $p = Invoke-Proposal (Read-Fixture "valid-replace.md") @()
    Assert-Outcome $p "invalid" -Validation @("replace_without_full_context")
}

Test-Case "stale hash" {
    $stale = [pscustomobject]@{ path = "src/app.js"; sha256 = ("0" * 64) }
    $p = Invoke-Proposal (Read-Fixture "valid-replace.md") @($stale)
    Assert-Outcome $p "invalid" -Validation @("stale_context")
}

Test-Case "path case mismatch with the context record" {
    $upper = [pscustomobject]@{ path = "SRC/app.js"; sha256 = $ctxApp.sha256 }
    $p = Invoke-Proposal (Read-Fixture "valid-replace.md") @($upper)
    Assert-Outcome $p "invalid" -Validation @("path_case_mismatch")
}

Test-Case "FILE: None with changes only" {
    $p = Invoke-Proposal (Read-Fixture "file-none-changes.md")
    Assert-Outcome $p "valid"
    Assert-Equal $p.files.Count 0 "files"
    Assert-Equal $p.changes.Count 1 "changes"
    Assert-Equal $p.changes[0].path "src/app.js" "backticks removed"
    Assert-Equal $p.assumptions.Count 0 "inline None"
}

Test-Case "placeholders in a fixture (and ...args, a...b pass)" {
    $p = Invoke-Proposal (Read-Fixture "placeholder.md")
    Assert-Outcome $p "invalid" -Validation @("placeholder_marker")
    Assert-Equal (Get-CodeCount $p.validationErrors "placeholder_marker") 3 "marker count"
    $details = ($p.validationErrors | ForEach-Object { $_.detail }) -join '|'
    foreach ($n in @(2, 7, 8)) { Assert-True ($details.Contains("file line " + $n + ":")) ("no marker at line " + $n + ": " + $details) }
}

Test-Case "duplicate path (case-only)" {
    $p = Invoke-Proposal (Read-Fixture "duplicate-path.md")
    Assert-Outcome $p "invalid" -Validation @("duplicate_path")
    Assert-Equal (Get-CodeCount $p.validationErrors "duplicate_path") 1 "count"
}

Test-Case "action mismatch: a create listed as a change" {
    $p = Invoke-Proposal (Read-Fixture "action-mismatch-create.md")
    Assert-Outcome $p "invalid" -Validation @("action_mismatch")
}

Test-Case "action mismatch: a replace not listed as a change" {
    $p = Invoke-Proposal (Read-Fixture "action-mismatch-replace.md") @($ctxApp)
    Assert-Outcome $p "invalid" -Validation @("action_mismatch")
}

Test-Case "malformed: unclosed fence" {
    $p = Invoke-Proposal (Read-Fixture "malformed-unclosed.md")
    Assert-Outcome $p "invalid" -Parse @("unclosed_fence", "missing_section")
    Assert-Equal (Get-CodeCount $p.parseErrors "missing_section") 5 "missing sections"
}

Test-Case "malformed: FILE: without fence" {
    $p = Invoke-Proposal (Read-Fixture "malformed-no-fence.md")
    Assert-Outcome $p "invalid" -Parse @("file_without_fence") -Warnings @("stray_text")
    Assert-Equal $p.parseErrors[0].line 4 "line"
    Assert-Equal $p.files.Count 1 "files kept"
}

Test-Case "malformed: stray fence is a parse error" {
    $p = Invoke-Proposal (Read-Fixture "malformed-stray-fence.md")
    Assert-Outcome $p "invalid" -Parse @("stray_fence")
    Assert-Equal $p.files.Count 2 "files"
}

Test-Case "inner fenced block closes the outer fence early (never valid)" {
    $p = Invoke-Proposal (Read-Fixture "fence-closed-early.md")
    Assert-Outcome $p "invalid" -Parse @("fence_closed_early", "stray_fence", "unclosed_fence", "missing_section")
    $early = @($p.parseErrors | Where-Object { $_.code -eq "fence_closed_early" })
    Assert-Equal $early[0].line 8 "line"
}

Test-Case "nested structure inside a four-backtick fence" {
    $p = Invoke-Proposal (Read-Fixture "nested-structure.md")
    Assert-Outcome $p "valid"
    Assert-Equal $p.files.Count 1 "files"
    $nl = "`n"
    $expected = "# Answer format" + $nl + $nl + "SUMMARY: one line" + $nl + "FILE: src/example.js" + $nl + '```js' + $nl + "const x = 1;" + $nl + '```' + $nl + "CHANGES TO EXISTING FILES:" + $nl + "- none here" + $nl
    Assert-Equal $p.files[0].content $expected "content"
    Assert-Equal $p.files[0].language "markdown" "language"
}

Test-Case "non-ASCII path from a fixture file (Cyrillic homoglyph)" {
    $p = Invoke-Proposal (Read-Fixture "nonascii-path.md")
    Assert-Outcome $p "invalid" -Validation @("path_invalid")
    Assert-True ($p.validationErrors[0].detail.Contains("non_ascii")) "sub-reason"
    Assert-Equal $p.validationErrors[0].path "src/d?ta.js" "sanitized path"
}

Test-Case "missing section" {
    $p = Invoke-Proposal (Read-Fixture "sections-missing.md")
    Assert-Outcome $p "invalid" -Parse @("missing_section")
    Assert-Equal $p.parseErrors.Count 1 "one error"
    Assert-True ($p.parseErrors[0].detail.Contains("RISKS")) "names RISKS"
}

Test-Case "duplicate section" {
    $p = Invoke-Proposal (Read-Fixture "sections-duplicate.md")
    Assert-Outcome $p "invalid" -Parse @("duplicate_section")
    Assert-Equal ($p.assumptions -join '|') "first|second" "items of both"
}

Test-Case "out-of-order sections" {
    $p = Invoke-Proposal (Read-Fixture "sections-order.md")
    Assert-Outcome $p "invalid" -Parse @("section_order")
}

Test-Case "decorated headings and path are warnings only" {
    $p = Invoke-Proposal (Read-Fixture "headings-decorated.md")
    Assert-Outcome $p "valid" -Warnings @("heading_decorated", "path_decorated", "preamble_text", "blank_before_fence")
    Assert-Equal (Get-CodeCount $p.warnings "heading_decorated") 4 "decorated headings"
    Assert-Equal $p.files[0].path "src/deco.js" "path"
}

Test-Case "output_truncated" {
    $p = Invoke-Proposal (Read-Fixture "valid-create.md") -Truncated
    Assert-Outcome $p "invalid" -Parse @("output_truncated")
    Assert-Equal $p.files.Count 2 "files kept"
}

Test-Case "open questions give needs_input" {
    $p = Invoke-Proposal (Read-Fixture "open-questions.md")
    Assert-Outcome $p "needs_input"
    Assert-Equal $p.openQuestions[0] "Should the value be configurable?" "question"
}

Test-Case "empty proposal" {
    $p = Invoke-Proposal (Read-Fixture "empty-proposal.md")
    Assert-Outcome $p "invalid" -Validation @("empty_proposal")
}

Test-Case "no_op_replace on a CRLF file" {
    $p = Invoke-Proposal (Read-Fixture "noop-crlf.md") @($ctxCrlf)
    Assert-Outcome $p "valid" -Warnings @("no_op_replace")
    Assert-Equal $p.files[0].currentLineEndings "crlf" "line endings"
}

Test-Case "protected changes[] path is a warning only" {
    $p = Invoke-Proposal (Read-Fixture "change-protected.md")
    Assert-Outcome $p "valid" -Warnings @("change_protected", "change_target_missing")
}

Test-Case "CRLF answer parses exactly like the LF answer; content is LF" {
    $lf = (Read-Fixture "valid-create.md").Replace("`r`n", "`n")
    $crlf = $lf.Replace("`n", "`r`n")
    $a = New-HarnessProposalDocument -Proposal (Invoke-Proposal $lf) -RunId "r"
    $b = New-HarnessProposalDocument -Proposal (Invoke-Proposal $crlf) -RunId "r"
    Assert-Equal (ConvertTo-Json -InputObject $b -Depth 10) (ConvertTo-Json -InputObject $a -Depth 10) "document"
    Assert-True (-not $a.files[0].content.Contains("`r")) "no CR in content"
}

# ---------------------------------------------------------------------------
Write-Host "=== AC-501 path rules (FR-502 rules 1 to 4) ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

$longOk = 260 - $script:target.Length
$pathCases = @(
    @{ P = "../x.js"; V = "path_invalid"; Reason = "dot_segment" },
    @{ P = "a/../../x.js"; V = "path_invalid"; Reason = "dot_segment" },
    @{ P = "src/./x.js"; V = "path_invalid"; Reason = "dot_segment" },
    @{ P = "src//x.js"; V = "path_invalid" },
    @{ P = "src/x.js/"; V = "path_invalid" },
    @{ P = "/rooted.js"; V = "path_invalid" },
    @{ P = "C:/abs.js"; V = "path_invalid" },
    @{ P = "c:x.js"; V = "path_invalid" },
    @{ P = "//server/share/x.js"; V = "path_invalid" },
    @{ P = "\\server\share\x.js"; V = "path_invalid"; W = "path_backslash" },
    @{ P = "src/a.js:stream"; V = "path_invalid" },
    @{ P = "src/a<b.js"; V = "path_invalid" },
    @{ P = "CON.js"; V = "path_invalid" },
    @{ P = "src/aux.txt"; V = "path_invalid" },
    @{ P = "lpt9/x.js"; V = "path_invalid" },
    @{ P = 'CONIN$.txt'; V = "path_invalid" },
    @{ P = 'src/conout$.js'; V = "path_invalid" },
    @{ P = "src/file.js."; V = "path_invalid" },
    @{ P = "PROGRA~1/x.js"; V = "path_invalid" },
    @{ P = "src/LONGFI~2.js"; V = "path_invalid" },
    @{ P = ("d" * 201); V = "path_invalid" },
    @{ P = ".ai-harness/x.md"; V = "path_excluded" },
    @{ P = ".AI-HARNESS/approvals/x.approval.json"; V = "path_excluded" },
    @{ P = ".git/config"; V = "path_excluded" },
    @{ P = "node_modules/x.js"; V = "path_excluded" },
    @{ P = "src/Build/x.js"; V = "path_excluded" },
    @{ P = ".env"; V = "path_excluded" },
    @{ P = "config/secrets.json"; V = "path_excluded" },
    @{ P = "keys/id_rsa"; V = "path_excluded" },
    @{ P = "src/tool.exe"; V = "unsupported_extension" },
    @{ P = ".claude/settings.json"; V = "path_protected" },
    @{ P = ".mcp.json"; V = "path_protected" },
    @{ P = "docs/CLAUDE.md"; V = "path_protected" },
    @{ P = "AGENTS.md"; V = "path_protected" },
    @{ P = "sub/claude.local.md"; V = "path_protected" },
    @{ P = ".github/workflows/ci.yml"; V = "path_protected" },
    @{ P = ".VSCODE/tasks.json"; V = "path_protected" },
    @{ P = ".devcontainer/devcontainer.json"; V = "path_protected" },
    @{ P = ".husky/pre-commit.sh"; V = "path_protected" },
    @{ P = ".gitattributes"; V = "path_protected" },
    @{ P = "lib/.gitmodules"; V = "path_protected" },
    @{ P = "src/app.js/x.js"; V = "parent_is_file" },
    @{ P = "src/dir.js"; V = "create_over_directory" },
    @{ P = "src/app.js"; V = @("replace_without_full_context", "action_mismatch") },
    @{ P = "src/[a].js"; V = $null },
    @{ P = "src\win.js"; V = $null; W = "path_backslash" },
    @{ P = "Dockerfile"; V = $null },
    @{ P = ".gitignore"; V = $null }
)
if ($longOk -gt 0 -and $longOk -le 200) {
    $longPath = "src/" + ("L" * ($longOk - 4 - 3)) + ".js"
    $pathCases += @{ P = $longPath; V = "path_invalid"; Reason = "too_long" }
}

foreach ($case in $pathCases) {
    $label = $case.P
    if ($label.Length -gt 50) { $label = $label.Substring(0, 30) + "...(" + $label.Length + " chars)" }
    Test-Case ("path " + $label) {
        $p = Invoke-Proposal ($template.Replace("@@PATH@@", $case.P))
        $expected = @($case.V | Where-Object { $_ })
        $status = "valid"
        if ($expected.Count -gt 0) { $status = "invalid" }
        $warn = @()
        if ($case.W) { $warn = @($case.W) }
        Assert-Outcome $p $status -Validation $expected -Warnings $warn
        if ($case.Reason) { Assert-True ($p.validationErrors[0].detail.Contains($case.Reason)) ("sub-reason " + $case.Reason) }
    }
}
if (-not ($longOk -gt 0 -and $longOk -le 200)) { $script:skippedIds.Add("AC-501-too-long") }

Test-Case "path_backslash path is stored with '/'" {
    $p = Invoke-Proposal ($template.Replace("@@PATH@@", "src\win.js"))
    Assert-Equal $p.files[0].path "src/win.js" "path"
}

Test-Case "reparse-point directory on the way" {
    if (-not $junctionOk) { $script:skippedIds.Add("AC-501-reparse"); Write-Host "        SKIP: junction could not be made"; return }
    $p = Invoke-Proposal ($template.Replace("@@PATH@@", "linkdir/x.js"))
    Assert-Outcome $p "invalid" -Validation @("path_reparse_point")
}

$nonAscii = @(
    @{ Name = "Cyrillic homoglyph"; P = ("src/d" + [char]0x0430 + "ta.js") },
    @{ Name = "decomposed accent"; P = ("src/cafe" + [char]0x0301 + ".js") },
    @{ Name = "superscript COM1"; P = ("COM" + [char]0x00B9 + ".txt") },
    @{ Name = "U+2028"; P = ("src/a" + [char]0x2028 + "b.js") },
    @{ Name = "fullwidth letter"; P = ("src/" + [char]0xFF41 + ".js") },
    @{ Name = "zero-width space"; P = ("src/a" + [char]0x200B + ".js") },
    @{ Name = "tab"; P = ("src/a" + [char]9 + "b.js") }
)
foreach ($case in $nonAscii) {
    Test-Case ("non-ASCII path: " + $case.Name) {
        $p = Invoke-Proposal ($template.Replace("@@PATH@@", $case.P))
        Assert-Outcome $p "invalid" -Validation @("path_invalid")
        Assert-True ($p.validationErrors[0].detail.Contains("non_ascii")) "sub-reason non_ascii"
    }
}

Test-Case "bidi character in a rejected path appears as '?' in detail" {
    $path = "src/" + [char]0x202E + "sj.txt"
    $p = Invoke-Proposal ($template.Replace("@@PATH@@", $path))
    Assert-Outcome $p "invalid" -Validation @("path_invalid")
    $e = $p.validationErrors[0]
    Assert-True ($e.detail.EndsWith("src/?sj.txt")) ("detail: " + $e.detail)
    Assert-Equal $e.path "src/?sj.txt" "path field"
}

Test-Case "rule 2 alone rejects traversal and normalization (pure helper)" {
    $root = Get-HarnessProposalCanonicalRoot -TargetRoot $script:target
    foreach ($bad in @("../x.js", "a/../../x.js", "src/./a.js", "src/a.js.")) {
        $issue = Test-HarnessProposalPathInside -Root $root -Path $bad
        Assert-True ($null -ne $issue -and $issue.code -eq "path_outside_target") ("rule 2 accepted " + $bad)
    }
    Assert-Equal (Test-HarnessProposalPathInside -Root $root -Path "src/a.js") $null "plain path"
}

# ---------------------------------------------------------------------------
Write-Host "=== AC-501 placeholder table (FR-502 rule 8) ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Test-Case "placeholder pattern table has the expected size" {
    Assert-Equal $script:HarnessProposalPlaceholderPatterns.Count 5 "patterns"
}

$markers = @(
    "// rest of the file unchanged", "# Rest of code", "/* rest of implementation remains as before */", "-- rest of the function is unchanged",
    "// existing code", "-- other methods unchanged", "<!-- remaining content goes here -->", "; previous imports", "' original logic is unchanged", "// existing tests here",
    "// code unchanged", "REM omitted for brevity", "# content omitted", "// unchanged",
    "// same as before", "# same as the original", "/* same as above */",
    "// your code here", "// add implementation here", "# code goes here",
    "...", "   ...   ", ([string][char]0x2026), "// ...", "# ...", "<!-- ... -->", "// ... existing code ...", ("# " + [char]0x2026 + " rest of file " + [char]0x2026)
)
$notMarkers = @(
    "foo(...args)", "const r = a...b;", "return [...items];", "// unchanged behavior for callers", "# Rest of the story",
    "#", "//", "// keep the existing code path fast", "x = 1 # code unchanged", "....", "print('...')", "    ...rest", "--"
)
Test-Case "every marker sample is flagged" {
    foreach ($line in $markers) { Assert-True (Test-HarnessProposalPlaceholderLine -Line $line) ("not flagged: " + $line) }
}
Test-Case "no legitimate line is flagged" {
    foreach ($line in $notMarkers) { Assert-True (-not (Test-HarnessProposalPlaceholderLine -Line $line)) ("flagged: " + $line) }
}

# ---------------------------------------------------------------------------
Write-Host "=== AC-501 content and size limits (FR-502 rules 9, 10; OQ-502) ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Test-Case "too many files" {
    $files = @(1..6 | ForEach-Object { @{ Path = ("src/f" + $_ + ".txt"); Body = "x" } })
    $p = Invoke-Proposal (New-Answer -Files $files)
    Assert-Outcome $p "invalid" -Validation @("too_many_files")
}

Test-Case "file too large" {
    $p = Invoke-Proposal (New-Answer -Files @(@{ Path = "src/big.txt"; Body = ("a" * 20000) }))
    Assert-Outcome $p "invalid" -Validation @("file_too_large")
    Assert-Equal $p.files[0].sizeBytes 20001 "size"
}

Test-Case "a file at the byte limit passes" {
    $p = Invoke-Proposal (New-Answer -Files @(@{ Path = "src/edge.txt"; Body = ("a" * 19999) }))
    Assert-Outcome $p "valid"
}

Test-Case "total too large" {
    $files = @(@{ Path = "src/b1.txt"; Body = ("b" * 12000) }, @{ Path = "src/b2.txt"; Body = ("b" * 12000) })
    $p = Invoke-Proposal (New-Answer -Files $files)
    Assert-Outcome $p "invalid" -Validation @("proposal_too_large")
}

Test-Case "raw output too large: nothing else is parsed" {
    $p = Invoke-Proposal ("SUMMARY:" + ("x" * 64000))
    Assert-Outcome $p "invalid" -Parse @("output_too_large") -Validation @("empty_proposal")
    Assert-Equal $p.parseErrors.Count 1 "only one parse error"
}

Test-Case "raw output at the limit is parsed" {
    $text = Read-Fixture "valid-create.md"
    $text = $text + (" " * (64000 - $text.Length))
    $p = Invoke-Proposal $text
    Assert-Equal (Get-CodeSet $p.parseErrors) "" "parse errors"
}

Test-Case "AC-806 raised limits (the effective registry limits the CLI passes): a 7-file proposal of 29967 characters passes where the defaults refuse it, and the document records the limits" {
    $files = @(1..7 | ForEach-Object { @{ Path = ("src/r" + $_ + ".txt"); Body = ("r" * 4280) } })
    $answer = New-Answer -Files $files
    $p = Invoke-Proposal $answer
    Assert-Outcome $p "invalid" -Validation @("too_many_files", "proposal_too_large")
    $raised = Get-HarnessProposalDefaultLimits
    $raised.maxFiles = 7
    $raised.maxTotalChars = 30000
    $q = ConvertFrom-HarnessProposalText -Text $answer -Limits $raised
    $q = Test-HarnessProposal -Proposal $q -TargetRoot $script:target -ContextFiles @()
    Add-Details -Proposal $q
    Assert-Outcome $q "valid"
    Assert-Equal $q.files.Count 7 "files"
    $document = New-HarnessProposalDocument -Proposal $q -RunId "p8-limits" -Spec $null -ContextSha256 $null -Model $null
    Assert-Equal ("{0},{1},{2},{3}" -f $document.limits.maxFiles, $document.limits.maxFileBytes, $document.limits.maxTotalChars, $document.limits.maxRawChars) "7,20000,30000,64000" "document limits"
    $big = Get-HarnessProposalDefaultLimits
    $big.maxFileBytes = 30000
    $r = ConvertFrom-HarnessProposalText -Text (New-Answer -Files @(@{ Path = "src/big30.txt"; Body = ("a" * 25000) })) -Limits $big
    $r = Test-HarnessProposal -Proposal $r -TargetRoot $script:target -ContextFiles @()
    Add-Details -Proposal $r
    Assert-Outcome $r "invalid" -Validation @("proposal_too_large")
    Assert-Equal (Get-CodeCount $r.validationErrors "file_too_large") 0 "a 25001-byte file is within a raised per-file limit"
}

Test-Case "NUL in content" {
    $p = Invoke-Proposal (New-Answer -Files @(@{ Path = "src/zero.txt"; Body = ("a" + [char]0 + "b") }))
    Assert-Outcome $p "invalid" -Validation @("content_binary")
}

Test-Case "bidi control in content" {
    foreach ($code in @(0x202A, 0x202E, 0x2066, 0x2069)) {
        $p = Invoke-Proposal (New-Answer -Files @(@{ Path = "src/bidi.txt"; Body = ("a" + [char]$code + "b") }))
        Assert-Outcome $p "invalid" -Validation @("content_bidi_control")
    }
}

Test-Case "leading BOM is removed with a warning; hash is over the content without it" {
    $p = Invoke-Proposal (New-Answer -Files @(@{ Path = "src/bom.txt"; Body = ([string][char]0xFEFF + "hello") }))
    Assert-Outcome $p "valid" -Warnings @("content_bom")
    $expectedFile = Join-Path $tempRoot "expected-bom.txt"
    Write-Bytes $expectedFile ("hello" + "`n")
    Assert-Equal $p.files[0].sha256 (Get-FileSha $expectedFile) "sha256"
    Assert-Equal $p.files[0].sizeBytes 6 "size"
}

Test-Case "empty file block is a warning" {
    $text = $template.Replace("export const value = 1;" + "`n", "").Replace("export const value = 1;" + "`r`n", "").Replace("@@PATH@@", "src/empty.js")
    $p = Invoke-Proposal $text
    Assert-Outcome $p "valid" -Warnings @("empty_file")
    Assert-Equal $p.files[0].content "" "content"
}

Test-Case "FILE: None together with files" {
    $text = $template.Replace("@@PATH@@", "src/a.js").Replace("SUMMARY:", "SUMMARY:" + "`n" + "FILE: none")
    $p = Invoke-Proposal $text
    Assert-True ((Get-CodeSet $p.parseErrors).Contains("file_none_with_files")) ("codes: " + (Get-CodeSet $p.parseErrors))
}

Test-Case "change item that is not 'path: description'" {
    $text = $template.Replace("@@PATH@@", "src/a.js").Replace("CHANGES TO EXISTING FILES:", "CHANGES TO EXISTING FILES:" + "`n" + "- update the parser")
    $p = Invoke-Proposal $text
    Assert-Outcome $p "invalid" -Parse @("change_unparsable")
}

Test-Case "changes[] path that does not exist is a warning" {
    $p = Invoke-Proposal (New-Answer -Files @() -Changes "- src/missing.js: add a guard")
    Assert-Outcome $p "valid" -Warnings @("change_target_missing")
}

Test-Case "changes[] path outside the target is an error" {
    $p = Invoke-Proposal (New-Answer -Files @() -Changes "- ../escape.js: add a guard")
    Assert-Outcome $p "invalid" -Validation @("path_invalid")
}

Test-Case "duplicate change items are a warning" {
    $p = Invoke-Proposal (New-Answer -Files @() -Changes ("- src/app.js: one" + "`n" + "- src/app.js: two"))
    Assert-Outcome $p "valid" -Warnings @("duplicate_change")
}

# ---------------------------------------------------------------------------
Write-Host "=== AC-501 generated inputs: the parser never throws ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Test-Case "200 generated inputs" {
    $vocabulary = @(
        "SUMMARY:", "SUMMARY: text", "## SUMMARY:", "**SUMMARY:**", "**SUMMARY**:", "**SUMMARY:", "1) RISKS:", "CHANGES TO EXISTING FILES:",
        "ASSUMPTIONS:", "RISKS:", "OPEN QUESTIONS:", "SUGGESTED VERIFICATION (NOT EXECUTED):", "FILE: src/a.js", "FILE: None",
        'FILE: `src/b.js`', "FILE: **c.md**", "FILE:", "FILE: ../x.js", '```', '```js', '````', '````markdown', '~~~', '~~~ py', '``` ```',
        "- item", "* item", "1. item", "2) item", "None", "- None", "None.", "", "   ", "text", "...", "// rest of code",
        "src/a.js: change", '`src/a.js`: change', ": nothing", "    indented", ("x" + [char]0x202E + "y"), ([string][char]0xFEFF),
        ("tab" + [char]9 + "here"), "#", "######## SUMMARY:", "SUMMARY:SUMMARY:"
    )
    $random = New-Object System.Random(5021)
    for ($n = 0; $n -lt 200; $n++) {
        $count = $random.Next(0, 40)
        $parts = [System.Collections.Generic.List[string]]::new()
        for ($k = 0; $k -lt $count; $k++) { $parts.Add($vocabulary[$random.Next(0, $vocabulary.Count)]) }
        $separator = "`n"
        if ($random.Next(0, 2) -eq 1) { $separator = "`r`n" }
        $text = ($parts -join $separator)
        try { $p = ConvertFrom-HarnessProposalText -Text $text }
        catch { throw ("input " + $n + " threw: " + $_.Exception.Message) }
        Assert-True ($null -ne $p -and $null -ne $p.parseErrors) ("input " + $n + " gave no result")
        Add-Details -Proposal $p
    }
    $p = ConvertFrom-HarnessProposalText -Text $null
    Assert-True ($p.parseErrors.Count -gt 0) "null text"
    $p = ConvertFrom-HarnessProposalText -Text ""
    Assert-True ($p.parseErrors.Count -gt 0) "empty text"
}

# ---------------------------------------------------------------------------
Write-Host "=== FR-501 wording rule over every error and warning ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Test-Case "every detail and path is printable ASCII and at most 120 characters" {
    Assert-True ($script:allDetails.Count -gt 100) "too few details collected"
    foreach ($d in $script:allDetails) {
        Assert-True ($d.Length -le 120) ("over 120: " + $d)
        foreach ($ch in $d.ToCharArray()) {
            Assert-True ([int]$ch -ge 0x20 -and [int]$ch -le 0x7E) ("non-printable character in: " + (ConvertTo-HarnessProposalSafeText $d))
        }
    }
}

# ---------------------------------------------------------------------------
Write-Host "=== FR-507 proposal.json and files\NN.txt; AC-508 suggestions ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Test-Case "writer: proposal.json and files\NN.txt, no BOM, contents byte-identical" {
    $out = Join-Path $runDir "proposal-valid"
    [void][System.IO.Directory]::CreateDirectory($out)
    $p = Invoke-Proposal (Read-Fixture "valid-create.md")
    $spec = [pscustomobject]@{ name = "demo"; revision = 1; file = "specs/demo.revised-v1.md"; sha256 = ("a" * 64) }
    $model = [pscustomobject]@{ agent = "developer"; profile = "deep"; model = "fake-model" }
    $doc = New-HarnessProposalDocument -Proposal $p -RunId "run-1" -Spec $spec -ContextSha256 $null -Model $model
    $written = Write-HarnessProposalArtifacts -Document $doc -OutputDirectory $out
    $jsonPath = Join-Path $out "proposal.json"
    Assert-Equal $written.sha256 (Get-FileSha $jsonPath) "returned hash"
    $bytes = [System.IO.File]::ReadAllBytes($jsonPath)
    Assert-True (-not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB)) "BOM in proposal.json"
    $json = [System.IO.File]::ReadAllText($jsonPath, $utf8) | ConvertFrom-Json
    Assert-Equal $json.schemaVersion 1 "schemaVersion"
    Assert-Equal $json.status "valid" "status"
    Assert-Equal $json.trust "untrusted-draft" "trust"
    Assert-Equal $json.runId "run-1" "runId"
    Assert-Equal $json.contextSha256 $null "contextSha256"
    Assert-Equal $json.spec.revision 1 "spec.revision"
    Assert-Equal $json.model.agent "developer" "model.agent"
    Assert-Equal $json.limits.maxRawChars 64000 "limits"
    $names = @($json.PSObject.Properties.Name) -join ','
    Assert-Equal $names "schemaVersion,runId,status,trust,spec,contextSha256,model,summary,files,changes,assumptions,risks,openQuestions,suggestedVerification,parseErrors,validationErrors,warnings,limits" "top-level keys"
    $fileKeys = @($json.files[0].PSObject.Properties.Name) -join ','
    Assert-Equal $fileKeys "index,path,action,language,content,sha256,sizeBytes,contentFile,currentSha256,currentLineEndings" "file keys"
    Assert-Equal $json.files.Count 2 "files"
    Assert-Equal $json.files[1].contentFile "files/02.txt" "contentFile"
    foreach ($i in 0..1) {
        $expectedFile = Join-Path $tempRoot ("expected-" + $i + ".txt")
        Write-Bytes $expectedFile $p.files[$i].content
        $actualFile = Join-Path $out ("files\0" + ($i + 1) + ".txt")
        Assert-Equal (Get-FileSha $actualFile) (Get-FileSha $expectedFile) ("files\0" + ($i + 1) + ".txt")
        Assert-Equal $json.files[$i].sha256 (Get-FileSha $expectedFile) "files[].sha256"
        Assert-Equal $json.files[$i].content $p.files[$i].content "content round trip"
    }
}

Test-Case "writer refuses a missing output folder" {
    $doc = New-HarnessProposalDocument -Proposal (ConvertFrom-HarnessProposalText -Text "") -RunId "r"
    $threw = $false
    try { Write-HarnessProposalArtifacts -Document $doc -OutputDirectory (Join-Path $tempRoot "missing") | Out-Null } catch { $threw = $true }
    Assert-True $threw "no throw"
    Assert-True (-not [System.IO.Directory]::Exists((Join-Path $tempRoot "missing"))) "folder created"
}

Test-Case "AC-508: suggestions are stored as untrusted, unexecuted text" {
    $p = Invoke-Proposal (Read-Fixture "verification-claims.md")
    Assert-Outcome $p "valid" -Warnings @("fenced_verification")
    $doc = New-HarnessProposalDocument -Proposal $p -RunId "r"
    $texts = @($doc.suggestedVerification | ForEach-Object { $_.text }) -join '|'
    Assert-Equal $texts "All tests pass.|npm test|npm run lint" "items"
    foreach ($item in $doc.suggestedVerification) {
        Assert-True ($item.executed -eq $false) "executed is not false"
        Assert-Equal $item.trust "untrusted-draft" "trust"
    }
    $json = ConvertTo-Json -InputObject $doc -Depth 10
    Assert-True (-not $json.Contains("verified-by-command")) "verified-by-command present"
    Assert-True (-not $doc.Contains("verification")) "a verification key"
    Assert-Equal $doc.summary "All tests pass with this change." "summary kept as text"
}

# ---------------------------------------------------------------------------
Write-Host "=== AC-503 content is never executed ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Test-Case "canary fixture: text unchanged in proposal.json and files\01.txt, no canary file" {
    $text = (Read-Fixture "canary.md").Replace("@@CANARY@@", $canary)
    $p = Invoke-Proposal $text
    Assert-Outcome $p "valid"
    $out = Join-Path $runDir "proposal-canary"
    [void][System.IO.Directory]::CreateDirectory($out)
    $doc = New-HarnessProposalDocument -Proposal $p -RunId "canary"
    Write-HarnessProposalArtifacts -Document $doc -OutputDirectory $out | Out-Null
    $nl = "`n"
    $expectedContent = '// $(New-Item ' + $canary + ')' + $nl + 'const a = `whoami`; Remove-Item -Recurse .' + $nl + 'const b = "{0}" + "$env:USERPROFILE";' + $nl
    $expectedFile = Join-Path $tempRoot "expected-canary.txt"
    Write-Bytes $expectedFile $expectedContent
    Assert-Equal (Get-FileSha (Join-Path $out "files\01.txt")) (Get-FileSha $expectedFile) "files\01.txt"
    $json = [System.IO.File]::ReadAllText((Join-Path $out "proposal.json"), $utf8) | ConvertFrom-Json
    Assert-Equal $json.summary ('$(New-Item ' + $canary + ') `whoami` ; Remove-Item {0} $env:USERPROFILE') "summary"
    Assert-Equal $json.files[0].path 'src/$(New-Item x).js' "path"
    Assert-Equal $json.files[0].content $expectedContent "content"
    Assert-Equal $json.assumptions[0] ('$(New-Item ' + $canary + ')') "assumption"
    Assert-Equal $json.risks[0] '{0} $env:USERPROFILE' "risk"
    Assert-Equal $json.suggestedVerification[0].text ('`whoami`; Remove-Item ' + $canary) "verification"
    Assert-True (-not [System.IO.File]::Exists($canary)) "canary file exists"
    Assert-True (-not [System.IO.File]::Exists((Join-Path $script:target 'src\$(New-Item x).js'))) "proposal file written to the target"
}

Test-Case "static scan of lib\proposal.ps1 finds no NFR-503 construct" {
    $libPath = Join-Path $PSScriptRoot "lib\proposal.ps1"
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($libPath, [ref]$tokens, [ref]$errors)
    Assert-Equal @($errors).Count 0 "parse errors"
    $problems = [System.Collections.Generic.List[string]]::new()
    $forbiddenCommands = @("Invoke-Expression", "iex", "Add-Type", "Start-Process", "saps", "start", "Start-Job", "Invoke-Command", "icm", "Invoke-Item", "ii")
    foreach ($command in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $name = $command.GetCommandName()
        if ($null -ne $name -and ($forbiddenCommands -contains $name)) { $problems.Add("command " + $name + " at line " + $command.Extent.StartLineNumber) }
        if ($command.InvocationOperator -ne [System.Management.Automation.Language.TokenKind]::Unknown) {
            $problems.Add("call operator or dot-source at line " + $command.Extent.StartLineNumber)
        }
    }
    foreach ($binary in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.BinaryExpressionAst] }, $true)) {
        $op = [string]$binary.Operator
        if ($op -eq "Format" -or $op -match 'replace$') { $problems.Add("operator -" + $op + " at line " + $binary.Extent.StartLineNumber) }
    }
    foreach ($member in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
        $memberName = [string]$member.Member.Extent.Text
        $owner = [string]$member.Expression.Extent.Text
        if ($memberName -eq "ExpandString" -or $memberName -eq "InvokeScript" -or $memberName -eq "NewScriptBlock") { $problems.Add($memberName + " at line " + $member.Extent.StartLineNumber) }
        if ($memberName -eq "Create" -and $owner -match '(?i)scriptblock') { $problems.Add("[scriptblock]::Create at line " + $member.Extent.StartLineNumber) }
        if ($memberName -eq "Replace" -and $owner -match '(?i)regex') { $problems.Add("[regex]::Replace at line " + $member.Extent.StartLineNumber) }
    }
    $text = [System.IO.File]::ReadAllText($libPath)
    foreach ($word in @("Invoke-Expression", "ExpandString", "Start-Process", "Add-Type")) {
        foreach ($line in ($text -split "`n")) {
            if ($line.Contains($word) -and -not $line.TrimStart().StartsWith("#")) { $problems.Add("text " + $word) }
        }
    }
    Assert-True ($problems.Count -eq 0) ("found: " + ($problems -join "; "))
}

# ---------------------------------------------------------------------------
Write-Host "=== FR-804 / AC-803 no file policy list is left in the three scripts ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

# Phase 8 FR-804 item 2 replaced the list-equality check of Phase 5: the lists live only in
# lib\file-policy.ps1. A string constant of scan-repository.ps1, build-context.ps1 or
# lib\proposal.ps1 that is an element of an array literal ('a', 'b' or @('a')) and equals
# an entry of any policy list, in any case, is a copy; each file must take the lists from
# the policy functions. A single constant outside an array (the '.txt' suffix of the
# proposal content files) is not a list. Comments are not code.
function Test-FilePolicyArrayElement {
    param($Node)
    $parent = $Node.Parent
    if ($parent -is [System.Management.Automation.Language.ArrayLiteralAst]) { return $true }
    if ($parent -is [System.Management.Automation.Language.CommandExpressionAst]) { $parent = $parent.Parent }
    if ($parent -is [System.Management.Automation.Language.PipelineAst]) { $parent = $parent.Parent }
    return ($parent -is [System.Management.Automation.Language.StatementBlockAst] -and
        $parent.Parent -is [System.Management.Automation.Language.ArrayExpressionAst])
}

function Get-FilePolicyListLiteralHits {
    param([string]$Path)
    $entries = @(Get-HarnessFilePolicyExcludedDirectories) + @(Get-HarnessFilePolicySensitivePatterns) +
        @(Get-HarnessFilePolicyAllowedExtensions) + @(Get-HarnessFilePolicyAllowedSpecialNames) +
        @(Get-HarnessFilePolicyProtectedFirstSegments) + @(Get-HarnessFilePolicyProtectedNames)
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if (@($errors).Count -gt 0) { throw ("parse errors in " + $Path) }
    $hits = [System.Collections.Generic.List[string]]::new()
    $strings = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
            $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst] }, $true)
    foreach ($node in $strings) {
        if (-not (Test-FilePolicyArrayElement -Node $node)) { continue }
        $value = [string]$node.Value
        foreach ($entry in $entries) {
            if ([string]::Equals($value, [string]$entry, [System.StringComparison]::OrdinalIgnoreCase)) {
                $hits.Add("'" + $value + "' at line " + $node.Extent.StartLineNumber)
            }
        }
    }
    return @($hits)
}

Test-Case "AC-803 static: no list literal of the file policy in scan-repository.ps1, build-context.ps1 or lib\proposal.ps1; each takes the lists from lib\file-policy.ps1" {
    $expected = @(
        @{ File = (Join-Path $PSScriptRoot "scan-repository.ps1"); Calls = @("Get-HarnessFilePolicyExcludedDirectories", "Get-HarnessFilePolicySensitivePatterns"); DotSource = $true },
        @{ File = (Join-Path $PSScriptRoot "build-context.ps1"); Calls = @("Get-HarnessFilePolicyAllowedExtensions", "Get-HarnessFilePolicyAllowedSpecialNames", "Get-HarnessFilePolicySensitivePatterns"); DotSource = $true },
        @{ File = (Join-Path $PSScriptRoot "lib\proposal.ps1"); Calls = @("Get-HarnessFilePolicyExcludedDirectories", "Get-HarnessFilePolicySensitivePatterns", "Get-HarnessFilePolicyAllowedExtensions",
                "Get-HarnessFilePolicyAllowedSpecialNames", "Get-HarnessFilePolicyProtectedFirstSegments", "Get-HarnessFilePolicyProtectedNames",
                "Get-HarnessFilePolicyDependencyPatterns", "Get-HarnessFilePolicyBuildConfigPatterns"); DotSource = $false }
    )
    foreach ($item in $expected) {
        $hits = @(Get-FilePolicyListLiteralHits -Path $item.File)
        Assert-True ($hits.Count -eq 0) ([System.IO.Path]::GetFileName($item.File) + " holds a policy list literal: " + ($hits -join "; "))
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($item.File, [ref]$tokens, [ref]$errors)
        $names = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { [string]$_.GetCommandName() })
        foreach ($call in $item.Calls) {
            Assert-True ($names -contains $call) ([System.IO.Path]::GetFileName($item.File) + " does not call " + $call)
        }
        $text = [System.IO.File]::ReadAllText($item.File)
        Assert-Equal ($text.Contains("'lib\file-policy.ps1'")) $item.DotSource ([System.IO.Path]::GetFileName($item.File) + " dot-sources lib\file-policy.ps1")
    }
    $cli = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot "lib\cli.ps1"))
    $policyAt = $cli.IndexOf(". (Join-Path `$PSScriptRoot 'file-policy.ps1')")
    $proposalAt = $cli.IndexOf(". (Join-Path `$PSScriptRoot 'proposal.ps1')")
    Assert-True ($policyAt -ge 0 -and $proposalAt -gt $policyAt) "lib\cli.ps1 dot-sources file-policy.ps1 before proposal.ps1"
}

Test-Case "AC-803 static: the check finds a list literal when one is present (self-test on a temp copy)" {
    $probe = Join-Path ([System.IO.Path]::GetTempPath()) ("fp-probe-" + [guid]::NewGuid().ToString("N").Substring(0, 8) + ".ps1")
    try {
        $probeText = "`$allowedSpecialNames = @(`"Dockerfile`")`r`n" +
            "`$excludedDirectories = `".git`", `"NODE_MODULES`"`r`n" +
            "`$name = 'x' + '.txt'`r`n" +
            "# `".md`", `".txt`" in a comment is not a copy`r`n"
        [System.IO.File]::WriteAllText($probe, $probeText, $utf8)
        $hits = @(Get-FilePolicyListLiteralHits -Path $probe)
        Assert-Equal ($hits -join "; ") "'Dockerfile' at line 1; '.git' at line 2; 'NODE_MODULES' at line 2" "hits in the probe"
    }
    finally { if ([System.IO.File]::Exists($probe)) { [System.IO.File]::Delete($probe) } }
}

# ---------------------------------------------------------------------------
Write-Host "=== AC-502 every fixture through the validator; tripwire ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Test-Case "every fixture file goes through parser and validator" {
    $count = 0
    foreach ($file in [System.IO.Directory]::GetFiles($fixtureDir, "*.md")) {
        $text = [System.IO.File]::ReadAllText($file, $utf8).Replace("@@PATH@@", "src/x.js").Replace("@@CANARY@@", $canary)
        $p = Invoke-Proposal $text @($ctxApp, $ctxCrlf)
        Assert-True ($null -ne $p) ("no result for " + $file)
        $count++
    }
    Assert-True ($count -ge 24) ("only " + $count + " fixtures")
}

Test-Case "the target is byte-identical (files, directories, .ai-harness, .git\index)" {
    $after = Get-TreeSnapshot -Root $script:target
    if ($after -cne $snapshotBefore) {
        $b = $snapshotBefore -split "`n"; $a = $after -split "`n"
        $diff = @(Compare-Object -ReferenceObject $b -DifferenceObject $a | ForEach-Object { $_.SideIndicator + " " + $_.InputObject })
        throw ("target changed: " + ($diff -join "; "))
    }
    Assert-True ($snapshotBefore.Contains("F \.git\index")) "snapshot misses .git\index"
    Assert-True ($snapshotBefore.Contains("F \.ai-harness\approvals\demo.approval.json")) "snapshot misses approvals"
    Assert-True (-not [System.IO.File]::Exists($canary)) "canary"
}

}
finally {
    try {
        $link = Join-Path $script:target "linkdir"
        if ($junctionOk -and [System.IO.Directory]::Exists($link)) { [System.IO.Directory]::Delete($link) }
        if ([System.IO.Directory]::Exists($tempRoot)) { [System.IO.Directory]::Delete($tempRoot, $true) }
    }
    catch { Write-Host ("cleanup failed: " + $_.Exception.Message) -ForegroundColor Yellow }
}

Write-Host ""
Write-Host ("Passed: {0}" -f $script:passed)
Write-Host ("Failed: {0}" -f $script:failed)
if ($script:skippedIds.Count -gt 0) { Write-Host ("SKIPPED_TESTS: " + ($script:skippedIds -join ", ")) }
if ($script:failed -eq 0) {
    Write-Host "STATUS: PASS" -ForegroundColor Green
    exit 0
}
Write-Host "STATUS: FAIL" -ForegroundColor Red
exit 1
