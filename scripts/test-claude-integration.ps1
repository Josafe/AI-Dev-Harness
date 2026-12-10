<#
.SYNOPSIS
    Offline checker of the Claude Code integration files (Phase 4, FR-409, D-413).

.DESCRIPTION
    Package A of Phase 4. It checks, without Claude Code, network or Ollama:
      - AC-401 (CLAUDE.md and .claude/settings.json: present, tracked by git, settings parse;
        the frontmatter reader, proven on literal texts, including a missing closing ---);
      - AC-405 (the permission decisions of .claude/settings.json: a literal table of sample
        commands and paths for the Bash and PowerShell tools, the structure of the three lists,
        the twins, and the mutations "allow doctor *" and "allow specify *" are found);
      - AC-406 (the content of CLAUDE.md; the mutation "no @AGENTS.md line" is found);
      - AC-408 (no BOM, no absolute path or user name, size limits of NFR-404; the mutations
        "C:\Users\x" fails and an https URL passes);
      - AC-410 (git diff --name-status phase4-base phase4-done lists only the Affected Files of Phase 4;
        the mutation "AGENTS.md touched" is found; skipped, and reported as SKIPPED_TESTS,
        where git or the tag is absent).
    Package B adds:
      - AC-401 (the rest: the skill and the subagent are present, tracked, and their frontmatter
        parses and holds the required fields; no allowed-tools in the skill);
      - AC-404 (the subagent's tools are exactly Read, Grep, Glob; no forbidden field; the
        mutations Bash, Edit, mcp__x and a removed tools line are found);
      - AC-407 (the skill's eight steps in order, its phrases, the canonical command form, and
        each command line decided by the AC-405 matcher: read-only allow, workflow ask);
      - AC-408 for the skill (250 lines) and the subagent (120 lines);
      - AC-411 (the README section "Claude Code", with the promotion criteria).

    The permission matcher models the DOCUMENTED rules of Claude Code (CC-08 to CC-11):
    deny, then ask, then allow; "*" matches any text; "x *" also matches the bare "x"; a
    trailing ":*" is the same as " *"; compound commands are split and every part must be
    allowed; PowerShell rules are case-insensitive. Where the documentation is silent it is
    CONSERVATIVE (F-06): a command that contains ">", "<", "$(", "@(", a backtick or ";" never
    gets "allow". It also splits PowerShell commands on "&&", "||" and "&" (documented for
    PowerShell 7 only), which can only make an allow harder, never easier. It does not
    canonicalize PowerShell aliases. It does not prove what Claude Code does (AC-409 does).

    Expected values are literal tables of this file, never computed with the code under test.
    The file is ASCII only. Nothing is written anywhere, except the two D-601 worktree tests,
    which build throw-away git repositories in a scratch folder under the temp directory and
    delete it. Everything else only reads git (--no-optional-locks).
#>
param()

$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot

$script:passed = 0
$script:failed = 0
$script:skippedIds = New-Object 'System.Collections.Generic.List[string]'

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host "       $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Assert-True {
    param([string]$Message, $Condition)
    if (-not $Condition) { throw "assertion failed: $Message" }
}

function Assert-Equal {
    param([string]$Message, $Expected, $Actual)
    if ("$Expected" -cne "$Actual") { throw "$Message : expected [$Expected] but got [$Actual]" }
}

function Assert-NoFindings {
    param([string]$Message, [string[]]$Findings)
    $list = @($Findings | Where-Object { -not [string]::IsNullOrEmpty($_) })
    if ($list.Count -gt 0) { throw "$Message : $($list.Count) finding(s): " + (($list | Select-Object -First 6) -join " || ") }
}

function Assert-HasFindings {
    param([string]$Message, [string[]]$Findings)
    $list = @($Findings | Where-Object { -not [string]::IsNullOrEmpty($_) })
    if ($list.Count -eq 0) { throw "$Message : the check found nothing (the mutation was not detected)" }
}

# git is optional: AC-401 (tracked) and AC-410 are skipped, not passed, without it (NFR-403).
$gitExe = $null
$gitCommand = Get-Command -Name "git" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -ne $gitCommand) { $gitExe = [string]$gitCommand.Source }

# Runs git read-only. git writes warnings to stderr (for example about line endings), which
# must not become a terminating error under $ErrorActionPreference = "Stop".
function Invoke-GitRead {
    param([string[]]$GitArguments)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $out = @(& $gitExe -C $root --no-optional-locks @GitArguments 2>$null)
        $script:gitExit = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previous }
    return $out
}

$utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)

# ---------------------------------------------------------------------------
# Files of package A
# ---------------------------------------------------------------------------

$claudeMdPath = Join-Path $root "CLAUDE.md"
$settingsPath = Join-Path $root ".claude\settings.json"
$gitignorePath = Join-Path $root ".gitignore"

# Files of package B
$skillPath = Join-Path $root ".claude\skills\harness\SKILL.md"
$agentPath = Join-Path $root ".claude\agents\harness-reviewer.md"
$readmePath = Join-Path $root "README.md"

# Reads a file as bytes and as strictly decoded UTF-8 text (no BOM stripping).
function Read-FileParts {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "file not found: $Path" }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $text = $utf8Strict.GetString($bytes)
    return [pscustomobject]@{ Bytes = $bytes; Text = $text }
}

# ---------------------------------------------------------------------------
# Frontmatter reader (FR-409): first line ---, "key: value" lines or a key with an empty value
# followed by "- item" lines, a closing ---; anything else is a failure.
# ---------------------------------------------------------------------------

function Read-Frontmatter {
    param([string]$Text)

    $fields = [ordered]@{}
    $fail = { param($m) [pscustomobject]@{ Ok = $false; Error = $m; Fields = $fields } }

    # Ordinal comparisons: -ceq is culture-aware and would ignore a BOM character.
    $isRule = { param($l) [string]::Equals($l, "---", [System.StringComparison]::Ordinal) }

    $lines = $Text -split "\r?\n"
    if (-not (& $isRule $lines[0])) { return (& $fail "the first line must be exactly ---") }

    $closed = $false
    $currentKey = $null
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if (& $isRule $line) { $closed = $true; break }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }

        if ($line -match '^[ \t]+-[ \t]+(.+?)[ \t]*$' -or $line -match '^-[ \t]+(.+?)[ \t]*$') {
            if ($null -eq $currentKey -or $fields[$currentKey] -isnot [System.Collections.ArrayList]) {
                return (& $fail "line $($i + 1): a list item without a key that has an empty value")
            }
            [void]$fields[$currentKey].Add(($Matches[1] -replace '^"(.*)"$', '$1' -replace "^'(.*)'$", '$1'))
            continue
        }
        if ($line -match '^([A-Za-z][A-Za-z0-9_-]*):(?:[ \t]+(.*?))?[ \t]*$') {
            $key = $Matches[1]
            $value = [string]$Matches[2]
            if ($fields.Contains($key)) { return (& $fail "line $($i + 1): duplicate key '$key'") }
            if ($value -eq "") {
                $fields[$key] = New-Object System.Collections.ArrayList
                $currentKey = $key
            }
            else {
                $fields[$key] = ($value -replace '^"(.*)"$', '$1' -replace "^'(.*)'$", '$1')
                $currentKey = $null
            }
            continue
        }
        return (& $fail "line $($i + 1): not a key, a list item or a blank line")
    }
    if (-not $closed) { return (& $fail "no closing ---") }

    return [pscustomobject]@{ Ok = $true; Error = ""; Fields = $fields }
}

# A frontmatter value as a trimmed list: a comma-separated string or a YAML list.
function ConvertTo-FrontmatterList {
    param($Value)
    if ($null -eq $Value) { return @() }
    if ($Value -is [string]) { return @($Value -split "," | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }) }
    return @($Value | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -ne "" })
}

# ---------------------------------------------------------------------------
# Permission matcher (FR-409; models CC-08 to CC-11, conservative where silent, F-06)
# ---------------------------------------------------------------------------

function Get-RuleList {
    param($Settings, [string]$Level)
    $out = New-Object 'System.Collections.Generic.List[object]'
    if ($null -eq $Settings -or $null -eq $Settings.permissions) { return @() }
    $entries = $Settings.permissions.$Level
    if ($null -eq $entries) { return @() }
    foreach ($raw in @($entries)) {
        $text = [string]$raw
        if ($text -match '^([A-Za-z]+)\((.*)\)$') {
            $out.Add([pscustomobject]@{ Tool = $Matches[1]; Pattern = $Matches[2]; Raw = $text })
        }
        else {
            $out.Add([pscustomobject]@{ Tool = $text; Pattern = $null; Raw = $text })
        }
    }
    return @($out.ToArray())
}

# Regex of a command pattern: "*" is any text, "x *" also matches the bare "x", ":*" at the end
# is the same as " *".
function ConvertTo-CommandRegex {
    param([string]$Pattern)
    $p = $Pattern.Trim()
    if ($p.EndsWith(":*")) { $p = $p.Substring(0, $p.Length - 2) + " *" }
    $optionalTail = $false
    if ($p.EndsWith(" *")) { $optionalTail = $true; $p = $p.Substring(0, $p.Length - 2) }
    $body = (($p -split '\*' | ForEach-Object { [regex]::Escape($_) }) -join '.*')
    if ($optionalTail) { return '^' + $body + '(?: .*)?$' }
    return '^' + $body + '$'
}

# Regex of a Read/Edit path pattern (gitignore syntax, CC-11): "/p" is anchored at the primary
# working directory; a pattern with a slash inside is anchored at the current directory; "**/"
# is any directories; a match on a directory covers what is inside it.
function ConvertTo-PathRegex {
    param([string]$Pattern)
    $p = $Pattern.Trim().Replace("\", "/")
    $anchored = $false
    if ($p.StartsWith("//")) {
        # "//" is the file system root (every drive); "//**/x" therefore matches x anywhere.
        $p = $p.Substring(2)
        $anchored = -not $p.StartsWith("**/")
    }
    elseif ($p.StartsWith("~/")) { $anchored = $true }
    elseif ($p.StartsWith("/")) { $anchored = $true; $p = $p.Substring(1) }
    elseif ($p.StartsWith("./")) { $anchored = $true; $p = $p.Substring(2) }
    elseif ($p.StartsWith("**/")) { $anchored = $false }
    else {
        $inner = $p.TrimEnd("/")
        if ($inner.Contains("/")) { $anchored = $true }
    }
    $sb = New-Object System.Text.StringBuilder
    $i = 0
    while ($i -lt $p.Length) {
        if ($p.Substring($i).StartsWith("**/")) { [void]$sb.Append("(?:.*/)?"); $i += 3; continue }
        if ($p.Substring($i).StartsWith("/**")) { [void]$sb.Append("/.*"); $i += 3; continue }
        if ($p.Substring($i).StartsWith("**")) { [void]$sb.Append(".*"); $i += 2; continue }
        $c = $p[$i]
        if ($c -eq '*') { [void]$sb.Append("[^/]*") }
        elseif ($c -eq '?') { [void]$sb.Append("[^/]") }
        else { [void]$sb.Append([regex]::Escape([string]$c)) }
        $i++
    }
    $prefix = "^"
    if (-not $anchored) { $prefix = "^(?:.*/)?" }
    return $prefix + $sb.ToString() + "(?:/.*)?$"
}

function ConvertTo-NormalPath {
    param([string]$Path)
    $p = $Path.Replace("\", "/")
    while ($p.StartsWith("./")) { $p = $p.Substring(2) }
    return $p
}

# Splits a shell command into its parts (CC-09, CC-10; PowerShell 7 splits are applied to both).
function Split-ShellCommand {
    param([string]$Command)
    return @([regex]::Split($Command, '&&|\|\||\|&|;|\||&|\r?\n') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
}

# True when a rule of the given tool matches one command part or one path.
function Test-RuleMatch {
    param($Rule, [string]$Tool, [string]$Target)
    if ($Rule.Tool -cne $Tool) { return $false }
    if ($null -eq $Rule.Pattern) { return $true }
    if ($Tool -ceq "Bash" -or $Tool -ceq "PowerShell") {
        $options = [System.Text.RegularExpressions.RegexOptions]::None
        if ($Tool -ceq "PowerShell") { $options = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase }
        return [regex]::IsMatch($Target, (ConvertTo-CommandRegex $Rule.Pattern), $options)
    }
    return [regex]::IsMatch((ConvertTo-NormalPath $Target), (ConvertTo-PathRegex $Rule.Pattern), [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
}

# F-06: a command with one of these never gets "allow" from the matcher.
function Test-UnsafeForAllow {
    param([string]$Command)
    return ($Command.Contains(">") -or $Command.Contains("<") -or $Command.Contains('$(') -or
        $Command.Contains('@(') -or $Command.Contains([string][char]96) -or $Command.Contains(";"))
}

# Decision for a command (Tool Bash or PowerShell) or a path (Tool Read, Edit): deny, ask, allow
# or none (no rule matches). A Read deny also covers Edit and Write of the same path (CC-11).
function Get-PermissionDecision {
    param($Settings, [string]$Tool, [string]$Target)

    $deny = Get-RuleList $Settings "deny"
    $ask = Get-RuleList $Settings "ask"
    $allow = Get-RuleList $Settings "allow"

    if ($Tool -ceq "Bash" -or $Tool -ceq "PowerShell") {
        $parts = Split-ShellCommand $Target
        foreach ($part in $parts) { foreach ($r in $deny) { if (Test-RuleMatch $r $Tool $part) { return "deny" } } }
        foreach ($part in $parts) { foreach ($r in $ask) { if (Test-RuleMatch $r $Tool $part) { return "ask" } } }
        if ($parts.Count -eq 0 -or (Test-UnsafeForAllow $Target)) { return "none" }
        foreach ($part in $parts) {
            $partAllowed = $false
            foreach ($r in $allow) { if (Test-RuleMatch $r $Tool $part) { $partAllowed = $true; break } }
            if (-not $partAllowed) { return "none" }
        }
        return "allow"
    }

    foreach ($r in $deny) {
        if (Test-RuleMatch $r $Tool $Target) { return "deny" }
        if (($Tool -ceq "Edit" -or $Tool -ceq "Write") -and $r.Tool -ceq "Read" -and (Test-RuleMatch $r "Read" $Target)) { return "deny" }
    }
    foreach ($r in $ask) { if (Test-RuleMatch $r $Tool $Target) { return "ask" } }
    foreach ($r in $allow) { if (Test-RuleMatch $r $Tool $Target) { return "allow" } }
    return "none"
}

# ---------------------------------------------------------------------------
# Literal expectations of AC-405 (D-403, D-404, D-407, D-408), worked out from the spec
# ---------------------------------------------------------------------------

$canon = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/harness.ps1"

$expectedAllowCommands = @(
    "$canon status *", "$canon list", "$canon list *", "$canon stages", "$canon stages *",
    "$canon config", "$canon config *", "$canon validate *", "$canon doctor", "$canon doctor -Json"
)
$expectedAskCommands = @(
    "$canon specify *", "$canon review *", "$canon revise *", "$canon scan *", "$canon context *",
    "$canon architecture *", "$canon plan *", "$canon qa *", "$canon code-review *", "$canon develop *",
    "$canon approve *", "$canon proposal check *", "$canon record *", "git push", "git push *"
)
$expectedDenyPatterns = @(
    ".env*", "*.pem", "*.key", ".credentials.json", "*.p12", "*.pfx", "*.ppk", "id_rsa*", "id_ed25519*",
    "credentials", "credentials.*", "secrets", "secrets.*", ".npmrc", ".pypirc", ".netrc",
    # Phase 8 O-B4 (owner decision, 2026-12-09): the twelve sensitive names of FR-806.
    "wp-config.php", ".htpasswd", "*.keystore", "*.jks", "*.p8", "*.tfvars", "*.tfstate", "service-account*.json",
    "*.sqlite", "*.sqlite3", "*.db", "*.dump"
)

$expectedAllow = @(); $expectedAsk = @(); $expectedDeny = @()
foreach ($tool in @("Bash", "PowerShell")) {
    foreach ($c in $expectedAllowCommands) { $expectedAllow += "$tool($c)" }
    foreach ($c in $expectedAskCommands) { $expectedAsk += "$tool($c)" }
}
foreach ($p in $expectedDenyPatterns) { $expectedDeny += "Read(**/$p)" }
foreach ($p in $expectedDenyPatterns) { $expectedDeny += "Read(//**/$p)" }   # CC-12: reaches a target outside the cwd
$expectedDeny += "Edit(/runs/**)"
$expectedDeny += "Edit(/logs/**)"
$expectedDeny += "Edit(**/.ai-harness/approvals/**)"
$expectedDeny += "Edit(//**/.ai-harness/approvals/**)"
$expectedDeny += "Edit(**/.ai-harness/changes/**)"       # FR-610: the application record is written only by record
$expectedDeny += "Edit(//**/.ai-harness/changes/**)"
$expectedDeny += "Edit(~/AppData/Roaming/ai-harness/remote-optin.json)"   # Phase 7 FR-717 (D-705): the opt-in is the owner's
$expectedDeny += "Read(~/AppData/Roaming/ai-harness/remote-optin.json)"   # Phase 8 FR-802 item 1: the Read tool may not read it either

# FR-610, D-601: the one PreToolUse hook. A literal table, not read from settings.json.
# Phase 7 FR-717 (D-705): the same hook also refuses a command that names the opt-in file.
# Phase 8 D-804 (package F2): the live probe of package F showed that a Bash "if" filter is
# case-sensitive, so the entry holds one handler without an "if" filter: the hook starts on
# every Bash and PowerShell call and decides ignoring case.
$expectedHookMatcher = "Bash|PowerShell"
$expectedHookCommand = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:CLAUDE_PROJECT_DIR/scripts/hooks/check-harness-cwd.ps1"'
$expectedHookHandlers = 1

# Sample commands: the text after "<canon> " (or a whole command when Whole is set) and the
# expected decision. They are decided for both tools, with the same result.
$commandSamples = @(
    @{ Cmd = "status -RunId x"; Want = "allow" },
    @{ Cmd = "status -RunId x -Json"; Want = "allow" },
    @{ Cmd = "list"; Want = "allow" },
    @{ Cmd = "list -Last 5 -Json"; Want = "allow" },
    @{ Cmd = "stages"; Want = "allow" },
    @{ Cmd = "stages -Json"; Want = "allow" },
    @{ Cmd = "config"; Want = "allow" },
    @{ Cmd = "config -Agent spec -Json"; Want = "allow" },
    @{ Cmd = "validate -SpecFile a.md"; Want = "allow" },
    @{ Cmd = "validate -SpecFile a.md -Mode baseline"; Want = "allow" },
    @{ Cmd = "doctor"; Want = "allow" },
    @{ Cmd = "doctor -Json"; Want = "allow" },
    @{ Cmd = "doctor -LoadCheck"; Want = "none" },
    @{ Cmd = "doctor -Json -LoadCheck"; Want = "none" },
    @{ Cmd = "specify -TargetPath x -Name n -Task t"; Want = "ask" },
    @{ Cmd = "review -TargetPath x -Name n -Task t"; Want = "ask" },
    @{ Cmd = "revise -TargetPath x -Name n -Revision 1 -Task t"; Want = "ask" },
    @{ Cmd = "scan -TargetPath x"; Want = "ask" },
    @{ Cmd = "context -TargetPath x -Include a.txt"; Want = "ask" },
    @{ Cmd = "architecture -TargetPath x"; Want = "ask" },
    @{ Cmd = "plan -TargetPath x"; Want = "ask" },
    @{ Cmd = "qa -TargetPath x"; Want = "ask" },
    @{ Cmd = "code-review -TargetPath x"; Want = "ask" },
    @{ Cmd = "develop -TargetPath x"; Want = "ask" },
    @{ Cmd = "approve -TargetPath x -Name n -Revision 0 -ApprovedBy h"; Want = "ask" },
    @{ Cmd = "proposal check -TargetPath x -RunId r"; Want = "ask" },
    @{ Cmd = "proposal check -TargetPath x -RunId r -Verify v.txt"; Want = "ask" },
    @{ Cmd = "proposal check -TargetPath x -RunId r -RestoredFrom 1"; Want = "ask" },
    @{ Cmd = "record -TargetPath x -RunId r -Applied a.ts -ApprovedBy h -NotVerified"; Want = "ask" },
    @{ Cmd = "record -TargetPath x -RunId r -Applied a.ts -ApprovedBy h -CommandFile c.txt -ExitCode 0"; Want = "ask" },
    @{ Cmd = "proposal foo -TargetPath x"; Want = "none" },
    @{ Cmd = "proposal"; Want = "none" },
    @{ Cmd = "record"; Want = "ask" },
    @{ Cmd = "specify -TargetPath x -Name n -Task t > out.txt"; Want = "ask" },
    @{ Cmd = "status -RunId x > out.txt"; Want = "none" },
    @{ Cmd = "status -RunId x >> out.txt"; Want = "none" },
    @{ Cmd = "status -RunId x < in.txt"; Want = "none" },
    @{ Cmd = 'status -RunId $(Remove-Item x)'; Want = "none" },
    @{ Cmd = "status -RunId @(1)"; Want = "none" },
    @{ Cmd = ('status -RunId ' + [char]96 + 'x'); Want = "none" },
    @{ Cmd = "validate -SpecFile a.md; Remove-Item b"; Want = "none" },
    @{ Cmd = "status -RunId x; list"; Want = "none" },
    @{ Cmd = "status -RunId x | Out-File y"; Want = "none" },
    @{ Cmd = "status -RunId x && Remove-Item y"; Want = "none" },
    @{ Cmd = "status -RunId x & Remove-Item y"; Want = "none" },
    @{ Whole = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/specify.ps1 -TargetPath x"; Want = "none" },
    @{ Whole = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/validate-spec.ps1 -SpecFile a.md"; Want = "none" },
    @{ Whole = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\harness.ps1 status -RunId x"; Want = "none" },
    @{ Whole = "powershell.exe -ExecutionPolicy Bypass -NoProfile -File scripts/harness.ps1 status -RunId x"; Want = "none" },
    @{ Whole = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/test-all.ps1"; Want = "none" },
    @{ Whole = "git push origin master"; Want = "ask" },
    @{ Whole = "git push"; Want = "ask" },
    @{ Whole = "git status"; Want = "none" },
    @{ Whole = "git commit -m x"; Want = "none" },
    @{ Whole = "git -C . push"; Want = "none" },
    @{ Whole = "Remove-Item x"; Want = "none" }
)

$readSamples = @(
    ".env", "config/.env.local", "a/b/server.pem", "x.key", ".env.production", "k.pem", "k.key", ".credentials.json",
    "k.p12", "k.pfx", "k.ppk", "id_rsa", "id_rsa.pub", "id_ed25519", "id_ed25519.pub", "credentials", "credentials.json",
    "secrets", "secrets.yml", ".npmrc", ".pypirc", ".netrc", "deep/dir/.netrc", "a\b\.env",
    "D:\other\target\.env", "C:/Users/x/.ssh/id_rsa", "/home/x/proj/secrets.json",
    # Phase 8 O-B4: the FR-806 names, in both forms of rule and at depth.
    "wp-config.php", "site/wp-config.php", ".htpasswd", "web/.htpasswd", "app.keystore", "release.jks", "AuthKey_X.p8",
    "infra/main.tfvars", "terraform.tfstate", "service-account.json", "service-account-prod.json", "data/app.sqlite",
    "data/app.sqlite3", "db/app.db", "backup/site.dump", "D:\other\target\wp-config.php", "C:/Users/x/proj/app.db",
    "~/AppData/Roaming/ai-harness/remote-optin.json"   # Phase 8 FR-802 item 1
)
$readNotDenied = @("README.md", "scripts/harness.ps1", "src/environment.ts", "docs/keyboard.txt", "docs/credentials-guide.md", "specs/secrets-policy.md",
    "docs/database.md", "src/db.ts", "docs/wp-config-guide.md",   # Phase 8 O-B4: a longer name is not denied
    "~/AppData/Roaming/ai-harness/other.json")
$editSamples = @(
    @{ Path = "runs/x/manifest.json"; Want = "deny" },
    @{ Path = "logs/model-calls.jsonl"; Want = "deny" },
    @{ Path = ".env"; Want = "deny" },
    @{ Path = ".ai-harness/approvals/x.approval.json"; Want = "deny" },
    @{ Path = "D:\other\target\.ai-harness\approvals\x.approval.json"; Want = "deny" },
    @{ Path = ".ai-harness/changes/x.json"; Want = "deny" },
    @{ Path = "D:\other\target\.ai-harness\changes\x.json"; Want = "deny" },
    @{ Path = "~/AppData/Roaming/ai-harness/remote-optin.json"; Want = "deny" },
    @{ Path = "~/AppData/Roaming/ai-harness/other.json"; Want = "none" },
    @{ Path = ".ai-harness/specs/x.md"; Want = "none" },
    @{ Path = "specs/a.md"; Want = "none" },
    @{ Path = "docs/runs/x.md"; Want = "none" },
    @{ Path = "scripts/logs/x.txt"; Want = "none" }
)

# Findings of the decision table against a parsed settings object.
function Get-DecisionFindings {
    param($Settings)
    $found = New-Object 'System.Collections.Generic.List[string]'
    foreach ($tool in @("Bash", "PowerShell")) {
        foreach ($s in $commandSamples) {
            $command = if ($s.ContainsKey("Whole")) { $s.Whole } else { "$canon $($s.Cmd)" }
            $got = Get-PermissionDecision $Settings $tool $command
            if ($got -cne $s.Want) { $found.Add("$tool [$command] expected $($s.Want) but got $got") }
        }
    }
    $upper = $canon.ToUpperInvariant().Replace("SCRIPTS/HARNESS.PS1", "Scripts/Harness.ps1")
    if ((Get-PermissionDecision $Settings "PowerShell" "$upper status -RunId x") -cne "allow") { $found.Add("PowerShell rule is not case-insensitive") }
    if ((Get-PermissionDecision $Settings "Bash" "$upper status -RunId x") -cne "none") { $found.Add("Bash rule is case-insensitive (it must not be)") }
    foreach ($p in $readSamples) {
        $got = Get-PermissionDecision $Settings "Read" $p
        if ($got -cne "deny") { $found.Add("Read [$p] expected deny but got $got") }
    }
    foreach ($p in $readNotDenied) {
        $got = Get-PermissionDecision $Settings "Read" $p
        if ($got -cne "none") { $found.Add("Read [$p] expected none but got $got") }
    }
    foreach ($s in $editSamples) {
        $got = Get-PermissionDecision $Settings "Edit" $s.Path
        if ($got -cne $s.Want) { $found.Add("Edit [$($s.Path)] expected $($s.Want) but got $got") }
    }
    return @($found.ToArray())
}

function Get-StringSetDifference {
    param([string[]]$Expected, [string[]]$Actual, [string]$Label)
    $found = New-Object 'System.Collections.Generic.List[string]'
    $dups = @($Actual | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    foreach ($d in $dups) { $found.Add("$Label has a duplicate: $d") }
    foreach ($e in $Expected) { if ($Actual -cnotcontains $e) { $found.Add("$Label lacks: $e") } }
    foreach ($a in $Actual) { if ($Expected -cnotcontains $a) { $found.Add("$Label has an extra entry: $a") } }
    return @($found.ToArray())
}

# Findings of the hooks entry (FR-610, D-601): exactly one event, PreToolUse, one matcher entry
# "Bash|PowerShell" (on Windows a matcher "Bash" alone never fires for the PowerShell tool), and
# one handler with no "if" filter (Phase 8 D-804: a Bash "if" filter is case-sensitive, so a
# filter would let a mixed-case spelling past the hook). Other hook events, a second handler, a
# handler with an "if" filter and any other command are findings.
function Get-HooksFindings {
    param($Settings)
    $found = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $Settings.PSObject.Properties["hooks"]) { $found.Add("settings.json has no hooks entry (D-601)"); return @($found.ToArray()) }
    $events = @($Settings.hooks.PSObject.Properties | ForEach-Object { $_.Name })
    if ($events.Count -ne 1 -or $events[0] -cne "PreToolUse") { $found.Add("hooks must hold exactly the event PreToolUse: [$($events -join ',')]"); return @($found.ToArray()) }
    $entries = @($Settings.hooks.PreToolUse)
    if ($entries.Count -ne 1) { $found.Add("PreToolUse must hold exactly one matcher entry: $($entries.Count)"); return @($found.ToArray()) }
    if ([string]$entries[0].matcher -cne $expectedHookMatcher) { $found.Add("hook matcher is not [$expectedHookMatcher]: [$($entries[0].matcher)]") }
    $handlers = @($entries[0].hooks)
    if ($handlers.Count -ne $expectedHookHandlers) { $found.Add("the hook entry must hold $expectedHookHandlers handler: $($handlers.Count)"); return @($found.ToArray()) }
    foreach ($h in $handlers) {
        if ([string]$h.type -cne "command") { $found.Add("hook handler type is not command: [$($h.type)]") }
        if ([string]$h.command -cne $expectedHookCommand) { $found.Add("hook command differs from the expected one: [$($h.command)]") }
        if ($null -ne $h.PSObject.Properties["if"]) { $found.Add("a hook handler has an if filter [$($h.if)] (D-804: a Bash filter is case-sensitive; the hook must start on every shell call)") }
    }
    return @($found.ToArray())
}

# Findings of the structure of settings.json (FR-404, NFR-405).
function Get-SettingsFindings {
    param($Settings)
    $found = New-Object 'System.Collections.Generic.List[string]'

    $topKeys = @($Settings.PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($k in $topKeys) { if (@('$schema', "permissions", "hooks") -cnotcontains $k) { $found.Add("unexpected top-level key: $k") } }
    foreach ($f in (Get-HooksFindings $Settings)) { $found.Add($f) }
    if ($topKeys -cnotcontains "permissions") { $found.Add("no permissions key"); return @($found.ToArray()) }

    $permKeys = @($Settings.permissions.PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($k in $permKeys) { if (@("allow", "ask", "deny") -cnotcontains $k) { $found.Add("unexpected permissions key: $k") } }
    foreach ($k in @("allow", "ask", "deny")) { if ($permKeys -cnotcontains $k) { $found.Add("permissions has no $k list") } }

    $allow = @($Settings.permissions.allow | ForEach-Object { [string]$_ })
    $ask = @($Settings.permissions.ask | ForEach-Object { [string]$_ })
    $deny = @($Settings.permissions.deny | ForEach-Object { [string]$_ })

    foreach ($f in (Get-StringSetDifference $expectedAllow $allow "allow")) { $found.Add($f) }
    foreach ($f in (Get-StringSetDifference $expectedAsk $ask "ask")) { $found.Add($f) }
    foreach ($f in (Get-StringSetDifference $expectedDeny $deny "deny")) { $found.Add($f) }

    foreach ($a in $allow) {
        if ($a -match '^(Edit|Write|NotebookEdit)\b') { $found.Add("allow entry grants an editing tool: $a") }
        if ($a -cmatch '^(Bash|PowerShell|Read|Edit|Write)$') { $found.Add("allow entry is a bare tool: $a") }
    }
    foreach ($r in ($allow + $ask + $deny)) {
        if ($r -match 'git\s+commit') { $found.Add("a rule names git commit: $r") }
    }
    foreach ($d in $deny) {
        if ($d -cnotmatch '^(Read|Edit)\(') { $found.Add("a deny rule is not a Read or Edit path rule (a project deny names no command): $d") }
    }
    foreach ($list in @(@{ Name = "allow"; Items = $allow }, @{ Name = "ask"; Items = $ask })) {
        $bash = @($list.Items | Where-Object { $_ -cmatch '^Bash\(.*\)$' } | ForEach-Object { $_.Substring(5, $_.Length - 6) })
        $ps = @($list.Items | Where-Object { $_ -cmatch '^PowerShell\(.*\)$' } | ForEach-Object { $_.Substring(11, $_.Length - 12) })
        foreach ($b in $bash) { if ($ps -cnotcontains $b) { $found.Add("$($list.Name): Bash($b) has no PowerShell twin") } }
        foreach ($p in $ps) { if ($bash -cnotcontains $p) { $found.Add("$($list.Name): PowerShell($p) has no Bash twin") } }
    }
    return @($found.ToArray())
}

# ---------------------------------------------------------------------------
# AC-406: content of CLAUDE.md
# ---------------------------------------------------------------------------

# The text without fenced blocks and inline code spans (a line "@AGENTS.md" must lie outside both).
function Remove-CodeFromMarkdown {
    param([string]$Text)
    $kept = New-Object 'System.Collections.Generic.List[string]'
    $inFence = $false
    foreach ($line in ($Text -split "\r?\n")) {
        if ($line -match '^\s*(```|~~~)') { $inFence = -not $inFence; continue }
        if ($inFence) { continue }
        $kept.Add(([regex]::Replace($line, '`[^`]*`', '')))
    }
    return ($kept -join "`n")
}

function Get-ClaudeMdFindings {
    param([string]$Text)
    $found = New-Object 'System.Collections.Generic.List[string]'
    $need = {
        param($ok, $what)
        if (-not $ok) { $found.Add("CLAUDE.md lacks: $what") }
    }
    $flat = ($Text -replace "\s+", " ")

    & $need ((Remove-CodeFromMarkdown $Text) -match '(?m)^@AGENTS\.md[ \t]*$') "a line @AGENTS.md outside any code span or fence"
    & $need ($Text.Contains("powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/harness.ps1")) "the canonical invocation"
    foreach ($w in @("RUN_ID:", "ERROR:", "MANIFEST:", "status -RunId", ".ai-harness", "runs", "[UNTRUSTED DRAFT]", "/harness", "harness-reviewer",
            "develop", "approve", "Phase 6", ".ai-harness\approvals", ".ai-harness\changes", "pre-authorized", "subshell", "proposal check", "record")) {
        & $need ($Text.Contains($w)) "the text '$w'"
    }
    # FR-610: Phase 5 is no longer the last phase that applies nothing.
    foreach ($old in @("Phases 4 and 5 apply nothing", "applying is Phase 6")) {
        if ($Text.Contains($old)) { $found.Add("CLAUDE.md still says '$old' (FR-610)") }
    }
    # FR-508: develop and approve are workflow commands; the unsupported list keeps four.
    $unsupportedLine = @($Text -split "\r?\n" | Where-Object { $_ -match 'Unsupported \(exit 4\)' } | Select-Object -First 1)
    if ($unsupportedLine.Count -eq 0) { $found.Add("CLAUDE.md lacks: a line 'Unsupported (exit 4)'") }
    else {
        foreach ($c in @("architecture", "plan", "qa", "code-review")) { & $need (([string]$unsupportedLine[0]).Contains("``$c``")) "the unsupported command '$c'" }
        foreach ($c in @("develop", "approve")) { & $need (-not ([string]$unsupportedLine[0]).Contains("``$c``")) "no '$c' on the unsupported line (FR-508)" }
    }
    $workflowLine = @($Text -split "\r?\n" | Where-Object { $_ -match 'Workflow commands' } | Select-Object -First 1)
    if ($workflowLine.Count -eq 0) { $found.Add("CLAUDE.md lacks: a line 'Workflow commands'") }
    else {
        # only the list before "Always pass": the F-10 sentence names two of them again
        $listPart = ([string]$workflowLine[0] -split 'Always pass')[0]
        foreach ($c in @("develop", "approve", "proposal check", "record")) { & $need ($listPart.Contains("``$c``")) "'$c' among the workflow commands (FR-508, FR-610)" }
    }
    $codeLine = @($Text -split "\r?\n" | Where-Object { $_ -match 'Exit codes' } | Select-Object -First 1)
    if ($codeLine.Count -eq 0) { $found.Add("CLAUDE.md lacks: a line 'Exit codes'") }
    else {
        $line = [string]$codeLine[0]
        & $need ($line -match '\b0\b[^;]*success') "exit code 0 (success)"
        & $need ($line -match '\b1\b[^;]*workflow failure') "exit code 1 (workflow failure)"
        & $need ($line -match '\b2\b[^;]*error') "exit code 2 (error)"
        & $need ($line -match '\b3\b[^;]*human input') "exit code 3 (human input)"
        & $need ($line -match '\b4\b[^;]*unsupported') "exit code 4 (unsupported)"
        & $need ($line -match '\b5\b[^;]*spend_limit_exceeded') "exit code 5 (spend_limit_exceeded, FR-717)"
    }
    # Phase 7 AC-713 (FR-717): the provider row, the remote label sentence, the opt-in rule.
    $providerRow = @($Text -split "\r?\n" | Where-Object { $_ -match '^\s*\|' -and $_.Contains("Model providers (local or remote, run by the harness)") })
    & $need ($providerRow.Count -eq 1 -and ([string]$providerRow[0]) -match 'receive text, return text' -and ([string]$providerRow[0]) -match 'use tools, access files, run anything') "the table row 'Model providers (local or remote, run by the harness)' (FR-717)"
    if ($Text.Contains("| Local Ollama agents |")) { $found.Add("CLAUDE.md still has the row 'Local Ollama agents' (FR-717)") }
    & $need ($flat.Contains('text from any provider, Claude models included, is `[UNTRUSTED DRAFT]`')) "the label sentence for remote output (FR-717)"
    $optSentences = @([regex]::Split($flat, '(?<=[.!?])\s+') | Where-Object { $_ -match 'never read, write or name the opt-in file' -and $_ -match '\.ai/config\.json' -and $_ -match 'providers' -and $_ -match 'chains' -and $_ -match '`spend`' -and $_ -match 'ask the owner' })
    & $need ($optSentences.Count -gt 0) "the opt-in rule (never read, write or name the opt-in file; never edit providers, chains or spend; ask the owner) (FR-717)"
    $sentences = @([regex]::Split($flat, '(?<=[.!?])\s+'))
    & $need (@($sentences | Where-Object { $_ -match 'harness root' -and $_ -match 'directory' }).Count -gt 0) "one sentence with 'harness root' and 'directory' (F-01)"
    & $need (@($sentences | Where-Object { $_ -match 'commit' -and $_ -match 'push' -and $_ -match 'asked' }).Count -gt 0) "one sentence with 'commit', 'push' and 'asked'"
    # QA-07: the allow rules take effect only through the Bash tool; the PowerShell tool always prompts.
    & $need (@($sentences | Where-Object { $_ -match 'Bash tool' -and $_ -match 'PowerShell tool' -and $_ -match 'prompt' }).Count -gt 0) "one sentence with 'Bash tool', 'PowerShell tool' and 'prompt' (QA-07)"
    # QA-04 (D-417): the main session writes [HARNESS-REVIEWER]; the subagent writes no bracketed label.
    & $need (@($sentences | Where-Object { $_.Contains('[HARNESS-REVIEWER]') -and $_ -match 'main session' -and $_ -match '\bwrite\b' }).Count -gt 0) "one sentence saying the main session writes [HARNESS-REVIEWER] (QA-04, D-417)"
    # FR-610 (F-10): the -RunId of proposal check and record is the develop run's id.
    & $need (@($sentences | Where-Object { $_ -match 'proposal check' -and $_ -match '`record`' -and $_ -match '-RunId' -and $_ -match '`develop` run' }).Count -gt 0) "one sentence saying that for 'proposal check' and 'record' the -RunId is the id of the develop run (F-10)"
    # FR-610 (D-416): both commands are in the Worktree rule.
    $worktreeLine = @($Text -split "\r?\n" | Where-Object { $_ -match 'Worktree' -and $_ -match 'D-416' } | Select-Object -First 1)
    if ($worktreeLine.Count -eq 0) { $found.Add("CLAUDE.md lacks: the Worktree rule line (D-416)") }
    else { foreach ($c in @("proposal check", "record")) { & $need (([string]$worktreeLine[0]).Contains("``$c``")) "'$c' in the Worktree rule (D-416)" } }
    # FR-610 (D-614): the owner approves each application; the shell stays in the harness root for target commands.
    & $need (@($sentences | Where-Object { $_ -match 'Phase 6' -and $_ -match 'approval each time' -and $_ -match 'D-614' }).Count -gt 0) "one sentence with 'Phase 6', 'approval each time' and D-614"
    & $need (@($sentences | Where-Object { $_ -match 'nothing is pre-authorized' }).Count -gt 0) "the sentence 'nothing is pre-authorized'"
    & $need (@($sentences | Where-Object { $_ -match 'target command' -and $_ -match 'subshell' -and $_ -match 'harness root' }).Count -gt 0) "one sentence with 'target command', 'subshell' and 'harness root' (FR-609)"
    & $need (@($sentences | Where-Object { $_ -match 'protected change item' -and $_ -match 'Never apply' }).Count -gt 0) "the rule never to apply a protected change item (D-603)"
    & $need (@($sentences | Where-Object { $_ -match 'permission mode' -and $_ -match 'not `default`' -and $_ -match 'Never apply' }).Count -gt 0) "the rule never to apply in a mode other than default (F-13)"
    $tableRows = @($Text -split "\r?\n" | Where-Object { $_ -match '^\s*\|' }).Count
    if ($tableRows -ge 20) { $found.Add("CLAUDE.md has $tableRows table rows (a copy of the README command table; the limit is under 20)") }
    return @($found.ToArray())
}

# ---------------------------------------------------------------------------
# Package B: the skill (AC-401, AC-407), the subagent (AC-401, AC-404), the README (AC-411)
# ---------------------------------------------------------------------------

# A frontmatter field by its name, ignoring case, "-" and "_" (so allowed-tools, allowedTools
# and allowed_tools are the same key). Returns @{ Found; Value }.
function Get-FrontmatterField {
    param($Fields, [string]$Name)
    $want = ($Name -replace '[-_]', '').ToLowerInvariant()
    foreach ($k in @($Fields.Keys)) {
        if ((([string]$k) -replace '[-_]', '').ToLowerInvariant() -ceq $want) { return @{ Found = $true; Value = $Fields[$k] } }
    }
    return @{ Found = $false; Value = $null }
}

# The text after the closing --- of the frontmatter.
function Get-FrontmatterBody {
    param([string]$Text)
    $lines = $Text -split "\r?\n"
    for ($i = 1; $i -lt $lines.Count; $i++) {
        if ([string]::Equals($lines[$i], "---", [System.StringComparison]::Ordinal)) { return (($lines | Select-Object -Skip ($i + 1)) -join "`n") }
    }
    return ""
}

# Unquoted scalar values that a real YAML parser would read differently or refuse: ": " or " #"
# inside, or a leading indicator character (a flow list "[", a block scalar "|", an alias "*").
function Get-YamlScalarFindings {
    param([string]$Name, [string]$Text)
    $found = New-Object 'System.Collections.Generic.List[string]'
    $lines = $Text -split "\r?\n"
    for ($i = 1; $i -lt $lines.Count; $i++) {
        if ([string]::Equals($lines[$i], "---", [System.StringComparison]::Ordinal)) { break }
        if ($lines[$i] -match '^([A-Za-z][A-Za-z0-9_-]*):[ \t]+(.+?)[ \t]*$') {
            $value = $Matches[2]
            if ($value.StartsWith('"') -or $value.StartsWith("'")) { continue }
            if ($value.Contains(": ") -or $value.Contains(" #") -or $value -match '^[\[\]{}>|*&!%@`,?-]') {
                $found.Add("$Name frontmatter line $($i + 1): the unquoted value of '$($Matches[1])' is not a plain YAML scalar")
            }
        }
    }
    return @($found.ToArray())
}

# AC-401 for the skill (FR-402, D-402, D-405, CC-02, CC-03).
function Get-SkillFrontmatterFindings {
    param([string]$Text)
    $found = New-Object 'System.Collections.Generic.List[string]'
    $fm = Read-Frontmatter $Text
    if (-not $fm.Ok) { $found.Add("skill frontmatter does not parse: $($fm.Error)"); return @($found.ToArray()) }
    $f = $fm.Fields
    $name = Get-FrontmatterField $f "name"
    if ([string]$name.Value -cne "harness") { $found.Add("skill name is not 'harness': [$($name.Value)]") }
    $desc = Get-FrontmatterField $f "description"
    if (-not ($desc.Value -is [string]) -or ([string]$desc.Value).Trim() -eq "") { $found.Add("skill has no non-empty description") }
    $dmi = Get-FrontmatterField $f "disable-model-invocation"
    if ([string]$dmi.Value -cne "true") { $found.Add("skill disable-model-invocation is not true: [$($dmi.Value)]") }
    $hint = Get-FrontmatterField $f "argument-hint"
    if (-not ($hint.Value -is [string]) -or ([string]$hint.Value).Trim() -eq "") { $found.Add("skill has no argument-hint") }
    $dis = @(ConvertTo-FrontmatterList (Get-FrontmatterField $f "disallowed-tools").Value)
    foreach ($t in @("Edit", "Write", "NotebookEdit")) { if ($dis -cnotcontains $t) { $found.Add("skill disallowed-tools lacks $t") } }
    if ((Get-FrontmatterField $f "allowed-tools").Found) { $found.Add("skill has allowed-tools (it pre-approves tools, CC-03)") }
    foreach ($y in (Get-YamlScalarFindings "skill" $Text)) { $found.Add($y) }
    return @($found.ToArray())
}

# AC-401 and AC-404 for the subagent (FR-403, D-406, CC-05).
function Get-AgentFrontmatterFindings {
    param([string]$Text)
    $found = New-Object 'System.Collections.Generic.List[string]'
    $fm = Read-Frontmatter $Text
    if (-not $fm.Ok) { $found.Add("subagent frontmatter does not parse: $($fm.Error)"); return @($found.ToArray()) }
    $f = $fm.Fields
    $name = Get-FrontmatterField $f "name"
    if ([string]$name.Value -cne "harness-reviewer") { $found.Add("subagent name is not 'harness-reviewer': [$($name.Value)]") }
    $desc = Get-FrontmatterField $f "description"
    if (-not ($desc.Value -is [string]) -or ([string]$desc.Value).Trim() -eq "") { $found.Add("subagent has no non-empty description") }
    $model = Get-FrontmatterField $f "model"
    if ([string]$model.Value -cne "sonnet") { $found.Add("subagent model is not sonnet: [$($model.Value)]") }

    # AC-404: tools is exactly {Read, Grep, Glob}; without it every tool is inherited (CC-05).
    $toolsField = Get-FrontmatterField $f "tools"
    if (-not $toolsField.Found) { $found.Add("subagent has no tools line (it would inherit every tool, CC-05)") }
    else {
        $tools = @(ConvertTo-FrontmatterList $toolsField.Value)
        foreach ($d in @($tools | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })) { $found.Add("subagent tools has a duplicate: $d") }
        foreach ($t in @("Read", "Grep", "Glob")) { if ($tools -cnotcontains $t) { $found.Add("subagent tools lacks $t") } }
        foreach ($t in $tools) { if (@("Read", "Grep", "Glob") -cnotcontains $t) { $found.Add("subagent tools has a tool outside Read, Grep, Glob: $t") } }
    }
    foreach ($k in @("permissionMode", "mcpServers", "hooks", "skills", "isolation")) {
        if ((Get-FrontmatterField $f $k).Found) { $found.Add("subagent frontmatter has the forbidden field $k") }
    }
    $dis = @(ConvertTo-FrontmatterList (Get-FrontmatterField $f "disallowedTools").Value)
    foreach ($t in @("Read", "Grep", "Glob")) { if ($dis -ccontains $t) { $found.Add("subagent disallowedTools removes $t") } }
    foreach ($y in (Get-YamlScalarFindings "subagent" $Text)) { $found.Add($y) }
    return @($found.ToArray())
}

# D-417 (OQ-417 option b): the subagent's output starts with a plain line and carries no bracketed
# trust label (Claude Code's marker-prefix-forgery filter rewrites a leading bracketed marker);
# the main session writes [HARNESS-REVIEWER]. The whole file is checked, frontmatter included.
function Get-AgentBodyFindings {
    param([string]$Text)
    $found = New-Object 'System.Collections.Generic.List[string]'
    $body = Get-FrontmatterBody $Text
    foreach ($w in @("REVIEW: PASS", "REVIEW: FAIL", "REVIEW: INCONCLUSIVE", "blocking", "major", "minor", "untrusted", "not verification",
            "I ran no command; this review is an opinion, not verification.",
            "## Proposal checklist", "proposal.json", "placeholder", "secret", "No claim of execution", "Open questions",
            "## Application check", "check-<k>.json", "protectedChanges[]", "verify[]", '`crlf` or `mixed`')) {
        if (-not $body.Contains($w)) { $found.Add("subagent body lacks '$w'") }
    }
    $sentences = @([regex]::Split(($body -replace "\s+", " "), '(?<=[.!?])\s+'))
    if (@($sentences | Where-Object { $_ -match 'first line' -and $_.Contains('`Reviewer report (harness-reviewer)`') }).Count -eq 0) {
        $found.Add("subagent lacks the rule that the first line is the plain line 'Reviewer report (harness-reviewer)' (D-417)")
    }
    # QA-06: a missing optional input is a note; INCONCLUSIVE only for a missing required input.
    if (@($sentences | Where-Object { $_ -match 'optional input' -and $_ -match 'note' }).Count -eq 0) {
        $found.Add("subagent lacks the rule that a missing optional input is noted and the review goes on (QA-06)")
    }
    if (@($sentences | Where-Object { $_ -match 'INCONCLUSIVE' -and $_ -match 'only when a required input' }).Count -eq 0) {
        $found.Add("subagent lacks the rule that INCONCLUSIVE is only for a missing required input (QA-06)")
    }
    foreach ($label in @("[HARNESS-REVIEWER]", "[CHECKED", "[UNTRUSTED DRAFT]", "[CLAUDE REVIEW]")) {
        if ($Text.Contains($label)) { $found.Add("subagent file holds the bracketed label '$label' (D-417: the main session writes it)") }
    }
    if (@($sentences | Where-Object { $_ -match 'Write no bracketed trust label anywhere' }).Count -eq 0) {
        $found.Add("subagent lacks the rule that it writes no bracketed trust label (D-417)")
    }
    # Phase 7 AC-713 (FR-717): the checklist item "Provider steps".
    $providerItem = @($body -split "\r?\n" | Where-Object { $_ -match '^\d+\.\s+\*\*Provider steps\.\*\*' })
    if ($providerItem.Count -ne 1) { $found.Add("subagent lacks exactly one checklist item 'Provider steps' (FR-717)") }
    else {
        $pi = [string]$providerItem[0]
        foreach ($w in @('`location`', 'egress[]', 'untrusted-draft', 'provider')) { if (-not $pi.Contains($w)) { $found.Add("subagent item 'Provider steps' lacks '$w' (FR-717)") } }
    }
    return @($found.ToArray())
}

$expectedStepTitles = @("Clarify", "Select context", "Run", "Read the manifest", "Review", "Report", "Verify", "Ask")
$readOnlyCommands = @("status", "list", "stages", "config", "validate", "doctor")
$askCommands = @("specify", "review", "revise", "scan", "context", "architecture", "plan", "qa", "code-review", "develop", "approve", "proposal", "record")

# AC-407 for the skill body (FR-402, FR-407). Every "powershell.exe ..." in the skill uses the
# canonical form; each read-only command line gets allow from the AC-405 matcher and each
# workflow command line gets ask, so the skill and settings.json cannot drift apart.
function Get-SkillBodyFindings {
    param([string]$Text, $Settings)
    $found = New-Object 'System.Collections.Generic.List[string]'
    $body = Get-FrontmatterBody $Text

    $steps = @((Remove-CodeFromMarkdown $body) -split "\n" | Where-Object { $_ -match '^\d+\.[ \t]' })
    if ($steps.Count -ne $expectedStepTitles.Count) { $found.Add("skill has $($steps.Count) numbered steps (expected exactly $($expectedStepTitles.Count))") }
    for ($i = 0; $i -lt [Math]::Min($steps.Count, $expectedStepTitles.Count); $i++) {
        $want = "$($i + 1). **$($expectedStepTitles[$i]).**"
        if (-not $steps[$i].StartsWith($want, [System.StringComparison]::Ordinal)) { $found.Add("skill step $($i + 1) does not start with [$want]: [$($steps[$i])]") }
    }

    foreach ($w in @("-RunId", "run_in_background", "harness-reviewer", "[UNTRUSTED DRAFT]", "[CHECKED:", "harness root", '$ARGUMENTS',
            "develop", "approve", "proposal.json", "Phase 6", "approval.json",
            "proposal check", "record", "-CommandFile", "-Verify", "backup", "Rollback", "-RestoredFrom", "check-{k}.json", "protectedChanges")) {
        if (-not $body.Contains($w)) { $found.Add("skill lacks the text '$w'") }
    }
    # FR-610, FR-603, FR-605, FR-609: the Phase 6 sentences of the skill.
    $sentencesP6 = @([regex]::Split(($body -replace "\s+", " "), '(?<=[.!?])\s+'))
    if ($Text.Contains("In Phases 4 and 5 this skill applies nothing")) { $found.Add("skill still says that Phases 4 and 5 apply nothing (FR-610)") }
    if (@($sentencesP6 | Where-Object { $_ -match 'proposal check' -and $_ -match '`record`' -and $_ -match '-RunId' -and $_ -match '`develop` run' }).Count -eq 0) {
        $found.Add("skill lacks the sentence that the -RunId of proposal check and record is the id of the develop run (F-10)")
    }
    if (@($sentencesP6 | Where-Object { $_ -match '-CommandFile' -and $_ -match 'record' -and $_ -match 'always' -and $_ -match 'never `-Command`' }).Count -eq 0) {
        $found.Add("skill lacks the rule that record always passes the command through -CommandFile, never -Command (F-03)")
    }
    if (@($sentencesP6 | Where-Object { $_ -match 'secret' -and $_ -match 'absolute user path' }).Count -eq 0) {
        $found.Add("skill lacks the rule: no secret and no absolute user path in a verification command (F-21)")
    }
    if (@($sentencesP6 | Where-Object { $_ -match 'permission mode' -and $_ -match 'confirm' -and $_ -match '`default`' }).Count -eq 0) {
        $found.Add("skill lacks the mode confirmation in the approval request (F-13)")
    }
    if (@($sentencesP6 | Where-Object { $_ -match 'Directly before the first Write' -and $_ -match '-Verify' }).Count -eq 0 -or -not $body.Contains("Only exit 0 continues")) {
        $found.Add("skill lacks the check that counts directly before the first Write (F-02)")
    }
    if (@($sentencesP6 | Where-Object { $_ -match '`record` exit 0' -and $_ -match 'never `\[CHECKED\]` of the tests' }).Count -eq 0) {
        $found.Add("skill lacks the rule that a record exit 0 is never CHECKED of the tests (D-613)")
    }
    if (@($sentencesP6 | Where-Object { $_ -match 'Git first' -and $_ -match 'owner' }).Count -eq 0) {
        $found.Add("skill lacks the rollback order: git first, run by the owner (FR-605)")
    }
    if (@($sentencesP6 | Where-Object { $_ -match '-RestoredFrom' -and $_ -match 'confirms' }).Count -eq 0) {
        $found.Add("skill lacks the -RestoredFrom confirmation of the rollback (FR-605)")
    }
    if (@($sentencesP6 | Where-Object { $_ -match 'pwd' -and $_ -match 'subshell' }).Count -eq 0) {
        $found.Add("skill lacks the subshell and pwd rule for verification commands (FR-609)")
    }
    if (@($sentencesP6 | Where-Object { $_ -match 'nothing is pre-authorized|each time' -and $_ -match 'D-614' }).Count -eq 0) {
        $found.Add("skill lacks the rule that every application needs the owner's approval, none is pre-authorized (D-614)")
    }
    if (@($sentencesP6 | Where-Object { $_ -match 'Never apply a protected change item' }).Count -eq 0) {
        $found.Add("skill lacks the rule never to apply a protected change item (D-603)")
    }
    # FR-508: develop is no longer an unsupported command, and runs in the background.
    $sentences0 = @([regex]::Split(($body -replace "\s+", " "), '(?<=[.!?])\s+'))
    if (@($sentences0 | Where-Object { $_ -match 'exit 4' -and $_ -match '`develop`' }).Count -gt 0) {
        $found.Add("skill still lists develop among the unsupported commands (FR-508)")
    }
    if (@($sentences0 | Where-Object { $_ -match 'run_in_background' -and $_ -match '`develop`' }).Count -eq 0) {
        $found.Add("skill does not run develop with run_in_background (FR-508)")
    }
    $sentences = @([regex]::Split(($body -replace "\s+", " "), '(?<=[.!?])\s+'))
    if (@($sentences | Where-Object { $_ -match 'harness root' -and $_ -match 'directory' }).Count -eq 0) { $found.Add("skill lacks one sentence with 'harness root' and 'directory' (F-01)") }
    # F-C1: a live run showed Claude proposing the harness root as the target, which the CLI refuses.
    if (@($sentences | Where-Object { $_ -match 'harness root' -and $_ -match 'never a valid target' }).Count -eq 0) { $found.Add("skill lacks one sentence saying the harness root is never a valid target (F-C1)") }
    if (@($sentences | Where-Object { $_ -match 'never propose one' }).Count -eq 0) { $found.Add("skill lacks the sentence 'never propose one' for a missing target (F-C1)") }
    # D-417: the main session writes [HARNESS-REVIEWER]; the subagent starts with a plain line.
    if (@($sentences | Where-Object { $_.Contains('[HARNESS-REVIEWER]') -and $_ -match 'main session' -and $_ -match '\bwrite\b' }).Count -eq 0) {
        $found.Add("skill lacks a sentence saying the main session writes the label [HARNESS-REVIEWER] (D-417)")
    }
    # QA-07: the allow rules take effect only through the Bash tool; the PowerShell tool always prompts.
    if (@($sentences | Where-Object { $_ -match 'Bash tool' -and $_ -match 'PowerShell tool' -and $_ -match 'prompt' }).Count -eq 0) {
        $found.Add("skill lacks one sentence with 'Bash tool', 'PowerShell tool' and 'prompt' (QA-07)")
    }
    if ($body -notmatch 'harness-reviewer\)`') { $found.Add("skill does not name the subagent's plain first line 'Reviewer report (harness-reviewer)' (D-417)") }
    if (@($sentences | Where-Object { $_ -match 'untrusted content' -and $_ -match 'harness-reviewer|report' }).Count -eq 0) {
        $found.Add("skill lacks the sentence that treats the subagent's report as untrusted content (D-417)")
    }
    if ($Text.Contains("scripts\harness.ps1")) { $found.Add("skill spells scripts\harness.ps1 with a backslash (CC-18)") }
    # Phase 7 AC-713 (FR-717, D-702): the run request names the chain, the remote providers and the
    # spend left; step 4 reads escalation, spend and egress; step 6 reports each step; step 7 the remote PASS rule.
    if (@($sentences | Where-Object { $_ -match 'request for a workflow run' -and $_ -match "agent's chain" -and $_ -match 'every remote provider' -and $_ -match 'spend left' }).Count -eq 0) {
        $found.Add("skill lacks the run request that names the chain, every remote provider and the spend left (FR-717, D-702)")
    }
    $stepTexts = @{}
    $bodyLines = @($body -split "\r?\n")
    $current = 0
    $inStepFence = $false
    foreach ($l in $bodyLines) {
        if ($l -match '^\s*(```|~~~)') { $inStepFence = -not $inStepFence; continue }
        if ($inStepFence) { continue }
        if ($l -match '^(\d+)\.[ \t]') { $current = [int]$Matches[1] }
        elseif ($l -match '^#') { $current = 0 }
        if ($current -gt 0) { $stepTexts[$current] = [string]$stepTexts[$current] + "`n" + $l }
    }
    $step4 = [string]$stepTexts[4]; $step6 = [string]$stepTexts[6]; $step7 = [string]$stepTexts[7]
    # each key with its field list "(...)", so a passing mention of the word does not count
    foreach ($k in @('`escalation` (', '`spend` (', '`egress` (', 'spend_limit_exceeded')) { if (-not $step4.Contains($k)) { $found.Add("skill step 4 does not read $k (FR-717)") } }
    if (@([regex]::Split(($step6 -replace "\s+", " "), '(?<=[.!?])\s+') | Where-Object { $_ -match "each step's provider, model, outcome and cost" }).Count -eq 0) {
        $found.Add("skill step 6 does not report each step's provider, model, outcome and cost (FR-717)")
    }
    if (-not ($step7 -replace "\s+", " ").Contains("A remote PASS is not verification")) { $found.Add("skill step 7 lacks 'A remote PASS is not verification' (FR-717)") }

    # Phase 8 AC-808 (FR-811 item 1, D-808, D-809): the approval request of step 8 states the
    # dependency and build warnings, that installing is the owner's step, the "test only"
    # question, and the -NotVerified fallback.
    $step8Sentences = @([regex]::Split(([string]$stepTexts[8] -replace "\s+", " "), '(?<=[.!?])\s+'))
    if (@($step8Sentences | Where-Object { $_ -match '\(a\)' -and $_ -match 'dependency_file_changed' -and $_ -match 'build_config_changed' -and $_ -match 'warning' }).Count -eq 0) {
        $found.Add("skill approval request lacks item (a): every dependency_file_changed and build_config_changed warning (FR-811)")
    }
    if (@($step8Sentences | Where-Object { $_ -match '\(b\)' -and $_ -match 'installing or updating dependencies' -and $_ -match "owner's own step" -and $_ -match 'never an approved verification line' }).Count -eq 0) {
        $found.Add("skill approval request lacks item (b): installing or updating dependencies is the owner's own step, never an approved verification line (D-808)")
    }
    if (@($step8Sentences | Where-Object { $_ -match '\(c\)' -and $_ -match 'question' -and $_ -match 'test or sandbox services and credentials' }).Count -eq 0) {
        $found.Add("skill approval request lacks item (c): the question whether the environment uses only test or sandbox services and credentials (D-809)")
    }
    if (@($step8Sentences | Where-Object { $_ -match '"test only"' -and $_ -match '`-NotVerified`' -and $_ -match 'run no verification line' }).Count -eq 0) {
        $found.Add("skill approval request lacks the fallback: without the explicit 'test only' answer, -NotVerified and no verification line (D-809)")
    }

    $readOnlySeen = 0
    foreach ($m in [regex]::Matches($Text, 'powershell\.exe[^`\r\n]*')) {
        $line = $m.Value.TrimEnd()
        if (-not $line.StartsWith("$canon ", [System.StringComparison]::Ordinal)) { $found.Add("skill command is not in the canonical form: [$line]"); continue }
        $sub = ($line.Substring($canon.Length + 1) -split ' ')[0]
        $want = $null
        if ($readOnlyCommands -ccontains $sub) {
            if ($line -match '-LoadCheck') { $want = "not-allow" } else { $want = "allow"; $readOnlySeen++ }
        }
        elseif ($askCommands -ccontains $sub) { $want = "ask" }
        if ($null -eq $want) { continue }
        foreach ($tool in @("Bash", "PowerShell")) {
            $got = Get-PermissionDecision $Settings $tool $line
            if (($want -ceq "not-allow" -and $got -ceq "allow") -or ($want -cne "not-allow" -and $got -cne $want)) {
                $found.Add("skill command gets $got from $tool (expected $want): [$line]")
            }
        }
    }
    if ($readOnlySeen -eq 0) { $found.Add("skill has no read-only command line (status, validate) to check against settings.json") }
    return @($found.ToArray())
}

# AC-411: the README section "## Claude Code" (FR-405, FR-408).
function Get-ReadmeFindings {
    param([string]$Text)
    $found = New-Object 'System.Collections.Generic.List[string]'
    $lines = $Text -split "\r?\n"
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^## Claude Code[ \t]*$') { $start = $i; break } }
    if ($start -lt 0) { $found.Add("README has no section '## Claude Code'"); return @($found.ToArray()) }
    $end = $lines.Count
    for ($i = $start + 1; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^## ') { $end = $i; break } }
    $section = ($lines[$start..($end - 1)]) -join "`n"

    $words = @($canon, "CLAUDE.md", ".claude/settings.json", ".claude/skills/harness/SKILL.md", ".claude/agents/harness-reviewer.md",
        "--add-dir", "Add folder", "Worktree", "approval", "promotion", "phase4-promotion", "test-claude-integration")
    foreach ($t in $expectedStepTitles) { $words += "**$t**" }
    foreach ($w in $words) { if (-not $section.Contains($w)) { $found.Add("README section Claude Code lacks '$w'") } }
    $sentences = @([regex]::Split(($section -replace "\s+", " "), '(?<=[.!?])\s+'))
    if (@($sentences | Where-Object { $_ -match '\b3\b' -and $_ -match '\b2\b' -and $_ -match 'workflows' -and $_ -match 'target projects' }).Count -eq 0) {
        $found.Add("README section Claude Code lacks the promotion sentence with 3 workflows and 2 target projects")
    }
    return @($found.ToArray())
}

# Phase 8 AC-808 (FR-811 item 2): the README part "## Real projects" with each topic. Each entry
# is a topic and a phrase of the part that states it; the phrase is searched in that part only.
$realProjectsTopics = @(
    @{ Topic = "default: nothing leaves the machine"; Phrase = "Nothing leaves the machine by default" },
    @{ Topic = "remote policy for client code (D-802): own project with the opt-in"; Phrase = "On your own project a remote provider is allowed with the opt-in" },
    @{ Topic = "remote policy for client code (D-802): a client's project local only, written agreement"; Phrase = "agreed in writing that its code may be sent to that provider" },
    @{ Topic = "what runs\ keeps and its deletion (D-811)"; Phrase = 'What `runs\` keeps' },
    @{ Topic = "the owner deletes a client's run folders"; Phrase = "delete that project's run folders yourself when the work ends" },
    @{ Topic = ".ai-harness in a client repository (D-811)"; Phrase = '`.git/info/exclude`' },
    @{ Topic = "sandbox credentials"; Phrase = "Sandbox credentials" },
    @{ Topic = "the -NotVerified fallback without a test-only answer"; Phrase = '`-NotVerified`' },
    @{ Topic = "dependency and build flags"; Phrase = '`dependency_file_changed` or `build_config_changed`' },
    @{ Topic = "installing dependencies is the owner's step (D-808)"; Phrase = "Installing or updating dependencies is always your own step" },
    @{ Topic = "slicing a feature into specs"; Phrase = "Slice a feature into specs" },
    @{ Topic = "the limits section and the contextWindow ceiling (package D)"; Phrase = 'the model''s `contextWindow` is the real ceiling' },
    @{ Topic = "the target's conventions through -Include"; Phrase = 'the target''s README or contributing file with `-Include`' },
    @{ Topic = "the harness's AGENTS.md is generic (Q-06)"; Phrase = 'The harness''s `AGENTS.md`' },
    @{ Topic = "upload and personal-data folders out of -Include (FR-806)"; Phrase = '`uploads`, `media` and `storage`' },
    @{ Topic = "the secret scan refusal (O-C5)"; Phrase = '`secret_detected`' }
)

function Get-ReadmeRealProjectsFindings {
    param([string]$Text)
    $found = New-Object 'System.Collections.Generic.List[string]'
    $lines = $Text -split "\r?\n"
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^## Real projects[ \t]*$') { $start = $i; break } }
    if ($start -lt 0) { $found.Add("README has no part '## Real projects'"); return @($found.ToArray()) }
    $end = $lines.Count
    for ($i = $start + 1; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^## ') { $end = $i; break } }
    $section = ($lines[$start..($end - 1)]) -join "`n"
    foreach ($t in $realProjectsTopics) {
        if (-not $section.Contains([string]$t.Phrase)) { $found.Add("README part Real projects lacks the topic: " + $t.Topic) }
    }
    return @($found.ToArray())
}

# Phase 8 AC-808 (FR-811 item 3, NFR-807): the one new rule of CLAUDE.md and its size.
function Get-ClaudeRuleFindings {
    param([string]$Text, [int]$ByteCount)
    $found = New-Object 'System.Collections.Generic.List[string]'
    if (-not $Text.Contains("Never run a verification line against live external services; ask the owner.")) { $found.Add("CLAUDE.md lacks the rule: never run a verification line against live external services") }
    if ($ByteCount -gt 8192) { $found.Add("CLAUDE.md has $ByteCount bytes (limit 8192)") }
    $lineCount = @($Text -split "\r?\n").Count
    if ($lineCount -gt 121) { $found.Add("CLAUDE.md has $lineCount lines (limit 120)") }
    return @($found.ToArray())
}

# ---------------------------------------------------------------------------
# AC-408: encoding, no absolute path, size
# ---------------------------------------------------------------------------

function Get-EncodingFindings {
    param([string]$Name, [byte[]]$Bytes, [string]$Text, [int]$MaxLines = 0, [int]$MaxBytes = 0)
    $found = New-Object 'System.Collections.Generic.List[string]'
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) { $found.Add("$Name starts with a BOM") }
    # Ordinal: a culture-aware StartsWith ignores the zero-width BOM character and is always true.
    if ($Text.TrimStart([char]0xFEFF) -match '^\s+---' -or ($Text.StartsWith([string][char]0xFEFF, [System.StringComparison]::Ordinal) -and $Text.TrimStart([char]0xFEFF).StartsWith("---", [System.StringComparison]::Ordinal))) {
        $found.Add("$Name has a frontmatter that does not start at byte 0")
    }
    foreach ($rule in @(
            @{ Re = '(?<![A-Za-z])[A-Za-z]:[\\/]'; What = "a drive letter path" },
            @{ Re = '//[a-z]/'; What = "a //c/ path" },
            @{ Re = '\\Users\\'; What = "a \Users\ path" },
            @{ Re = '/Users/'; What = "a /Users/ path" })) {
        $m = [regex]::Match($Text, $rule.Re)
        if ($m.Success) { $found.Add("$Name contains $($rule.What): '$($m.Value)'") }
    }
    if ($MaxLines -gt 0) {
        $lineCount = @($Text -split "\r?\n").Count
        if ($Text.EndsWith("`n")) { $lineCount-- }
        if ($lineCount -gt $MaxLines) { $found.Add("$Name has $lineCount lines (limit $MaxLines)") }
    }
    if ($MaxBytes -gt 0 -and $Bytes.Length -gt $MaxBytes) { $found.Add("$Name has $($Bytes.Length) bytes (limit $MaxBytes)") }
    return @($found.ToArray())
}

# ---------------------------------------------------------------------------
# AC-410: footprint of Phase 4 against the tag phase4-base
# ---------------------------------------------------------------------------

# The files of Affected Files of Phase 4 (spec) and the Phase 4 notes and reports.
$allowedPatterns = @(
    @{ Pattern = '^CLAUDE\.md$'; Status = "AM" },
    @{ Pattern = '^\.claude/settings\.json$'; Status = "AM" },
    @{ Pattern = '^\.claude/skills/harness/SKILL\.md$'; Status = "AM" },
    @{ Pattern = '^\.claude/agents/harness-reviewer\.md$'; Status = "AM" },
    @{ Pattern = '^scripts/test-claude-integration\.ps1$'; Status = "AM" },
    @{ Pattern = '^scripts/test-harness-unattended\.ps1$'; Status = "M" },
    @{ Pattern = '^specs/harness-phase-3-unified-cli\.md$'; Status = "M" },
    @{ Pattern = '^specs/harness-phase-4-claude-code-integration\.md$'; Status = "AM" },
    @{ Pattern = '^README\.md$'; Status = "M" },
    @{ Pattern = '^\.gitignore$'; Status = "M" },
    @{ Pattern = '^docs/audits/[^/]*phase4[^/]*$'; Status = "AM" }
)

function Get-FootprintFindings {
    param([string[]]$Lines)
    $found = New-Object 'System.Collections.Generic.List[string]'
    foreach ($line in $Lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $parts = $line -split "`t"
        $status = $parts[0].Substring(0, 1)
        $path = $parts[$parts.Count - 1]
        if ($path -match '^(\.ai/|AGENTS\.md$|tests/golden/|scripts/lib/)') { $found.Add("forbidden: $line"); continue }
        $allowed = $false
        foreach ($rule in $allowedPatterns) {
            if ($path -match $rule.Pattern -and $rule.Status.Contains($status) -and $parts.Count -eq 2) { $allowed = $true }
        }
        if (-not $allowed) { $found.Add("not in Affected Files: $line") }
    }
    return @($found.ToArray())
}

# ===========================================================================
# Cases
# ===========================================================================

Write-Host ""
Write-Host "=== AC-401: frontmatter reader (literal texts) ===" -ForegroundColor Cyan

Test-Case "AC-401 the reader parses a scalar form, a comma string and a YAML list, and a closed frontmatter" {
    $r = Read-Frontmatter "---`nname: x`ntools: Read, Grep, Glob`nmodel: sonnet`n---`nbody"
    Assert-True "ok" $r.Ok
    Assert-Equal "name" "x" $r.Fields["name"]
    Assert-Equal "tools list" "Read|Grep|Glob" ((ConvertTo-FrontmatterList $r.Fields["tools"]) -join "|")
    $l = Read-Frontmatter "---`r`nname: x`r`ndisallowed-tools:`r`n  - Edit`r`n  - Write`r`n---`r`n"
    Assert-True "list form ok" $l.Ok
    Assert-Equal "yaml list" "Edit|Write" ((ConvertTo-FrontmatterList $l.Fields["disallowed-tools"]) -join "|")
}

Test-Case "AC-401 mutation: a frontmatter without its closing --- fails; so do a missing first line, a BOM, a nested key, a duplicate key and a stray line" {
    foreach ($bad in @(
            "---`nname: x`nmodel: sonnet`nbody text",
            "name: x`n---`n",
            ([string][char]0xFEFF + "---`nname: x`n---`n"),
            " ---`nname: x`n---`n",
            "---`nname: x`n  child: y`n---`n",
            "---`nname: x`nname: y`n---`n",
            "---`nname: x`njust some words`n---`n",
            "---`n- item`n---`n")) {
        $r = Read-Frontmatter $bad
        Assert-True "must fail: [$($bad -replace "`n", '|')]" (-not $r.Ok)
    }
}

Write-Host ""
Write-Host "=== AC-401: the files of package A ===" -ForegroundColor Cyan

Test-Case "AC-401 CLAUDE.md and .claude/settings.json exist and settings.json parses as JSON" {
    Assert-True "CLAUDE.md exists" (Test-Path -LiteralPath $claudeMdPath -PathType Leaf)
    Assert-True ".claude/settings.json exists" (Test-Path -LiteralPath $settingsPath -PathType Leaf)
    $s = (Read-FileParts $settingsPath).Text | ConvertFrom-Json
    Assert-True "permissions object" ($null -ne $s.permissions)
    $claude = Read-FileParts $claudeMdPath
    Assert-True "CLAUDE.md is not empty" ($claude.Text.Trim().Length -gt 0)
}

Test-Case "AC-401 CLAUDE.md, .claude/settings.json, the skill and the subagent are tracked by git (skipped without git)" {
    if ($null -eq $gitExe) {
        Write-Host "       [SKIP] git is not available: tracking was not verified" -ForegroundColor Yellow
        $script:skippedIds.Add("AC-401-tracked")
        return
    }
    foreach ($rel in @("CLAUDE.md", ".claude/settings.json", ".claude/skills/harness/SKILL.md", ".claude/agents/harness-reviewer.md")) {
        $null = Invoke-GitRead @("ls-files", "--error-unmatch", "--", $rel)
        Assert-Equal "git ls-files $rel exit code" 0 $script:gitExit
    }
}

Write-Host ""
Write-Host "=== Matcher sanity (synthetic rules) ===" -ForegroundColor Cyan

Test-Case "matcher: exact, wildcard, ' *' also bare, ':*' like ' *', compounds, deny before ask before allow" {
    $s = '{"permissions":{"allow":["Bash(x a)","Bash(x b *)","Bash(y:*)","Bash(z*q)","PowerShell(Get-X *)"],"ask":["Bash(x b ask*)"],"deny":["Bash(x b deny *)","Read(/top/**)","Read(**/k*)"]}}' | ConvertFrom-Json
    $want = @(
        @("Bash", "x a", "allow"), @("Bash", "x a b", "none"), @("Bash", "x b", "allow"), @("Bash", "x b 1", "allow"),
        @("Bash", "y", "allow"), @("Bash", "y 1", "allow"), @("Bash", "yy", "none"), @("Bash", "zq", "allow"), @("Bash", "zabcq", "allow"),
        @("Bash", "x b deny 1", "deny"), @("Bash", "x b ask1", "ask"), @("Bash", "x a && x b deny 1", "deny"),
        @("Bash", "x a && x b ask", "ask"), @("Bash", "x a | y", "allow"), @("Bash", "x a | w", "none"),
        @("Bash", "X A", "none"), @("PowerShell", "get-x 1", "allow"), @("PowerShell", "GET-X", "allow"),
        @("Read", "top/a/b", "deny"), @("Read", "sub/top/a", "none"), @("Read", "a/b/key.txt", "deny"), @("Read", "a/b/lock.txt", "none"),
        @("Edit", "top/a", "deny"), @("Edit", "a/b/key.txt", "deny"))
    foreach ($w in $want) {
        Assert-Equal "$($w[0]) [$($w[1])]" $w[2] (Get-PermissionDecision $s $w[0] $w[1])
    }
}

Write-Host ""
Write-Host "=== AC-405: the permission decisions of .claude/settings.json ===" -ForegroundColor Cyan

$settingsText = ""
$settings = $null
try {
    $settingsText = (Read-FileParts $settingsPath).Text
    $settings = $settingsText | ConvertFrom-Json
}
catch { Write-Host "       settings.json could not be read: $($_.Exception.Message)" -ForegroundColor Red }

function New-SettingsClone { return ($settingsText | ConvertFrom-Json) }

Test-Case "AC-405 the decision table ($($commandSamples.Count) commands x 2 tools, $($readSamples.Count + $readNotDenied.Count) Read paths, $($editSamples.Count) Edit paths) gives the expected decisions" {
    Assert-True "settings.json was parsed" ($null -ne $settings)
    Assert-NoFindings "decision table" (Get-DecisionFindings $settings)
}

Test-Case "AC-405 the structure: only FR-404 keys, allow, ask and deny equal the D-403, D-404, D-407, D-408 lists, no editing allow, no git commit rule, no command deny, every rule has its twin" {
    Assert-True "settings.json was parsed" ($null -ne $settings)
    Assert-NoFindings "structure" (Get-SettingsFindings $settings)
    Assert-Equal "allow count" 20 @($settings.permissions.allow).Count
    Assert-Equal "ask count" 30 @($settings.permissions.ask).Count
    Assert-Equal "deny count" 64 @($settings.permissions.deny).Count
}

Test-Case "AC-405 mutation: an allow 'doctor *' fails the table, and an allow 'specify *' fails it too (both tools)" {
    foreach ($extra in @("$canon doctor *", "$canon specify *")) {
        foreach ($tool in @("Bash", "PowerShell")) {
            $m = New-SettingsClone
            $m.permissions.allow = @($m.permissions.allow) + "$tool($extra)"
            $mutantAsk = @($m.permissions.ask)
            if ($extra -like "*specify*") { $m.permissions.ask = @($mutantAsk | Where-Object { $_ -cne "$tool($extra)" }) }
            Assert-HasFindings "allow $tool($extra) in the structure check" (Get-SettingsFindings $m)
        }
    }
    # The decision table alone catches doctor -LoadCheck (an allow of "doctor *" is moved above nothing: ask has no doctor rule).
    $m = New-SettingsClone
    $m.permissions.allow = @($m.permissions.allow) + "Bash($canon doctor *)" + "PowerShell($canon doctor *)"
    Assert-HasFindings "doctor * in the decision table" (Get-DecisionFindings $m)
}

Test-Case "AC-405 mutations: a removed deny pattern, an extra editing allow, a missing twin, a git commit rule and a defaultMode key each fail" {
    $m = New-SettingsClone
    $m.permissions.deny = @($m.permissions.deny | Where-Object { $_ -cne "Read(**/.netrc)" -and $_ -cne "Read(//**/.netrc)" })
    Assert-HasFindings "removed deny pattern, table" (Get-DecisionFindings $m)
    Assert-HasFindings "removed deny pattern, structure" (Get-SettingsFindings $m)

    # one of the two spellings alone is still denied by the other, so only the structure sees it
    $m = New-SettingsClone
    $m.permissions.deny = @($m.permissions.deny | Where-Object { $_ -cne "Read(//**/.netrc)" })
    Assert-HasFindings "removed //**/ form, structure" (Get-SettingsFindings $m)

    $m = New-SettingsClone
    $m.permissions.allow = @($m.permissions.allow) + "Edit(specs/**)"
    Assert-HasFindings "editing allow" (Get-SettingsFindings $m)

    $m = New-SettingsClone
    $m.permissions.allow = @($m.permissions.allow | Where-Object { $_ -cne "PowerShell($canon stages)" })
    Assert-HasFindings "missing twin" (Get-SettingsFindings $m)

    $m = New-SettingsClone
    $m.permissions.ask = @($m.permissions.ask) + "Bash(git commit *)"
    Assert-HasFindings "git commit rule" (Get-SettingsFindings $m)

    $m = New-SettingsClone
    $m.permissions | Add-Member -NotePropertyName "defaultMode" -NotePropertyValue "acceptEdits"
    Assert-HasFindings "defaultMode" (Get-SettingsFindings $m)

    $m = New-SettingsClone
    $m.hooks = [pscustomobject]@{}
    Assert-HasFindings "hooks key emptied" (Get-SettingsFindings $m)
}

Test-Case "AC-611 mutations: an allow for 'record *' or 'proposal check *', a missing ask twin, a removed changes deny each fail" {
    foreach ($extra in @("$canon record *", "$canon proposal check *")) {
        foreach ($tool in @("Bash", "PowerShell")) {
            $m = New-SettingsClone
            $m.permissions.allow = @($m.permissions.allow) + "$tool($extra)"
            Assert-HasFindings "allow $tool($extra) in the structure check" (Get-SettingsFindings $m)
            $m.permissions.ask = @($m.permissions.ask | Where-Object { $_ -cne "$tool($extra)" })
            Assert-HasFindings "allow instead of ask $tool($extra) in the decision table" (Get-DecisionFindings $m)
        }
    }
    $m = New-SettingsClone
    $m.permissions.ask = @($m.permissions.ask | Where-Object { $_ -cne "PowerShell($canon record *)" })
    Assert-HasFindings "missing PowerShell twin of the record ask" (Get-SettingsFindings $m)
    $m = New-SettingsClone
    $m.permissions.deny = @($m.permissions.deny | Where-Object { $_ -cne "Edit(**/.ai-harness/changes/**)" -and $_ -cne "Edit(//**/.ai-harness/changes/**)" })
    Assert-HasFindings "changes deny removed, table" (Get-DecisionFindings $m)
    Assert-HasFindings "changes deny removed, structure" (Get-SettingsFindings $m)
}

Test-Case "AC-802 the opt-in file has a Read deny rule with the Edit rule's path form; removing it fails the table and the structure" {
    Assert-True "settings.json was parsed" ($null -ne $settings)
    $deny = @($settings.permissions.deny | ForEach-Object { [string]$_ })
    $editRule = @($deny | Where-Object { $_ -cmatch '^Edit\(~/AppData/Roaming/ai-harness/[^)]+\)$' })
    Assert-Equal "Edit rules on the opt-in folder" 1 $editRule.Count
    $readRule = "Read(" + $editRule[0].Substring(5)
    Assert-True "deny holds the Read twin of $($editRule[0].Substring(0, 5))... (FR-802 item 1)" ($deny -ccontains $readRule)
    $m = New-SettingsClone
    $m.permissions.deny = @($m.permissions.deny | Where-Object { [string]$_ -cne $readRule })
    Assert-HasFindings "Read rule removed, table" (Get-DecisionFindings $m)
    Assert-HasFindings "Read rule removed, structure" (Get-SettingsFindings $m)
}

# Phase 8 F2 (D-804, FR-817 authorized edit): a handler without "if" is now the expected shape
# and no longer a mutation; an "if" filter on the handler, or a second handler, is.
Test-Case "D-601 mutations of the hooks entry: no hooks, matcher Bash alone, an if filter on the handler (D-804), a second handler, another command, a second event each fail; the handler without if is the expected shape" {
    Assert-NoFindings "the shipped hooks entry: one handler, no if" (Get-HooksFindings (New-SettingsClone))
    $m = New-SettingsClone
    $m.PSObject.Properties.Remove("hooks")
    Assert-HasFindings "no hooks entry" (Get-SettingsFindings $m)
    $m = New-SettingsClone
    $m.hooks.PreToolUse[0].matcher = "Bash"
    Assert-HasFindings "matcher Bash alone" (Get-SettingsFindings $m)
    $m = New-SettingsClone
    $m.hooks.PreToolUse[0].hooks[0] | Add-Member -NotePropertyName "if" -NotePropertyValue "Bash(*harness.ps1*)"
    Assert-HasFindings "an if filter on the handler" (Get-SettingsFindings $m)
    $m = New-SettingsClone
    $m.hooks.PreToolUse[0].hooks[0] | Add-Member -NotePropertyName "if" -NotePropertyValue ""
    Assert-HasFindings "an empty if filter on the handler" (Get-SettingsFindings $m)
    $m = New-SettingsClone
    $m.hooks.PreToolUse[0].hooks = @($m.hooks.PreToolUse[0].hooks[0], $m.hooks.PreToolUse[0].hooks[0])
    Assert-HasFindings "a second handler" (Get-SettingsFindings $m)
    $m = New-SettingsClone
    $m.hooks.PreToolUse[0].hooks[0].command = "powershell.exe -NoProfile -File x.ps1"
    Assert-HasFindings "another command" (Get-SettingsFindings $m)
    $m = New-SettingsClone
    $m.hooks | Add-Member -NotePropertyName "PostToolUse" -NotePropertyValue @()
    Assert-HasFindings "a second event" (Get-SettingsFindings $m)
}

Write-Host ""
Write-Host "=== D-601: the hook scripts/hooks/check-harness-cwd.ps1 (literal samples) ===" -ForegroundColor Cyan

$hookScript = Join-Path $PSScriptRoot "hooks\check-harness-cwd.ps1"
$hookRoot = "C:\work\harness"
$hookSamples = @(
    @{ Cwd = "C:\work\harness"; Cmd = "$canon status -RunId x"; Allow = $true },
    @{ Cwd = "C:/work/harness/"; Cmd = "$canon status -RunId x"; Allow = $true },
    @{ Cwd = "c:\WORK\Harness"; Cmd = "$canon status -RunId x"; Allow = $true },
    @{ Cwd = "C:\work\target"; Cmd = "$canon status -RunId x"; Allow = $false },
    @{ Cwd = "C:\work\harness\sub"; Cmd = "$canon status -RunId x"; Allow = $false },
    @{ Cwd = "C:\work\harnessx"; Cmd = "$canon status -RunId x"; Allow = $false },
    @{ Cwd = "C:\work\harness"; Cmd = "cd C:/work/target && $canon status -RunId x"; Allow = $false },
    @{ Cwd = "C:\work\harness"; Cmd = "Set-Location C:\work\target; $canon status -RunId x"; Allow = $false },
    @{ Cwd = "C:\work\harness"; Cmd = "pushd x | $canon list"; Allow = $false },
    @{ Cwd = "C:\work\target"; Cmd = "npm test"; Allow = $true },
    @{ Cwd = "C:\work\harness"; Cmd = "( cd C:/work/target && npm test )"; Allow = $true },
    @{ Cwd = "C:\work\target"; Cmd = "git status"; Allow = $true },
    @{ Cwd = ""; Cmd = "$canon status -RunId x"; Allow = $true },
    @{ Cwd = "C:\work\target"; Cmd = ""; Allow = $true },
    @{ Cwd = "C:\work\harness"; Cmd = "$canon status -TargetPath C:/work/cd/x"; Allow = $true },
    # Phase 7 AC-713 (FR-713 item 6, FR-717): a command that names the opt-in file is refused,
    # ignoring case and wherever the shell is; a command that does not is still let through.
    @{ Cwd = "C:\work\harness"; Cmd = 'Set-Content "$env:APPDATA\ai-harness\remote-optin.json" x'; Allow = $false },
    @{ Cwd = "C:\work\harness"; Cmd = "echo x > ~/AppData/Roaming/ai-harness/Remote-OptIn.json"; Allow = $false },
    @{ Cwd = "C:\work\target"; Cmd = "Get-Content C:\Users\x\AppData\Roaming\ai-harness\REMOTE-OPTIN.json"; Allow = $false },
    @{ Cwd = "C:\work\harness"; Cmd = "$canon status -RunId remote-optin"; Allow = $false },
    @{ Cwd = "C:\work\target"; Cmd = "Get-Content C:\Users\x\AppData\Roaming\ai-harness\notes.json"; Allow = $true }
)

# Phase 7 AC-713: the AC-713 literal samples (Bash and PowerShell) start the hook, and the hook
# refuses them. Phase 8 D-804 (FR-817 authorized edit): the hook starts through the matcher
# alone, since its handler has no "if" filter.
$optinIfSamples = @(
    'Set-Content "$env:APPDATA\ai-harness\remote-optin.json" x',
    "echo x > ~/AppData/Roaming/ai-harness/Remote-OptIn.json",
    "cat ~/AppData/Roaming/ai-harness/REMOTE-OPTIN.json",
    "type %APPDATA%\ai-harness\Remote-Optin.json"
)

Test-Case "D-601 the hook decision: refuses harness.ps1 outside the harness root or after a cd, lets other commands and every doubt through" {
    Assert-True "the hook script exists" (Test-Path -LiteralPath $hookScript -PathType Leaf)
    . $hookScript
    $found = New-Object 'System.Collections.Generic.List[string]'
    foreach ($s in $hookSamples) {
        $d = Get-HarnessCwdDecision -Cwd $s.Cwd -Command $s.Cmd -ProjectDir $hookRoot
        if ($d.Allow -ne $s.Allow) { $found.Add("cwd [$($s.Cwd)] command [$($s.Cmd)] expected Allow=$($s.Allow) but got $($d.Allow) ($($d.Reason))") }
    }
    $d = Get-HarnessCwdDecision -Cwd "C:\work\target" -Command "$canon status" -ProjectDir ""
    if (-not $d.Allow) { $found.Add("no project directory must let the call through") }
    Assert-NoFindings "hook decision table" @($found.ToArray())
}

Test-Case "AC-713 the opt-in samples start the hook for both tools (the matcher names both, the handler has no if filter), and the hook refuses them with no project directory and no cwd" {
    . $hookScript
    $settings = [System.IO.File]::ReadAllText($settingsPath) | ConvertFrom-Json
    $entry = $settings.hooks.PreToolUse[0]
    $handlers = @($entry.hooks)
    $matcherTools = @(([string]$entry.matcher) -split '\|')
    $found = New-Object 'System.Collections.Generic.List[string]'
    foreach ($sample in $optinIfSamples) {
        foreach ($tool in @("Bash", "PowerShell")) {
            $started = $false
            foreach ($h in $handlers) {
                if ($matcherTools -ccontains $tool -and $null -eq $h.PSObject.Properties["if"]) { $started = $true }
            }
            if (-not $started) { $found.Add("$tool [$sample]: no handler starts the hook") }
        }
        $d = Get-HarnessCwdDecision -Cwd "" -Command $sample -ProjectDir ""
        if ($d.Allow) { $found.Add("the hook lets [$sample] through") }
    }
    Assert-NoFindings "opt-in samples" @($found.ToArray())
}

# Worktree rule of the hook: builds two small repositories (one with a worktree), a plain folder
# and returns the findings of a literal table. Uses the Get-HarnessCwdDecision in scope.
function Get-HookWorktreeFindings {
    param([string]$Scratch, [string]$GitProgram)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        foreach ($n in @("main", "other", "plain")) { New-Item -ItemType Directory -Path (Join-Path $Scratch $n) -Force | Out-Null }
        foreach ($n in @("main", "other")) {
            $d = Join-Path $Scratch $n
            & $GitProgram -C $d init -q *> $null
            if ($LASTEXITCODE -ne 0) { throw "git init failed in $n" }
            & $GitProgram -C $d -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init *> $null
            if ($LASTEXITCODE -ne 0) { throw "git commit failed in $n" }
        }
        $wt = Join-Path $Scratch "wt"
        & $GitProgram -C (Join-Path $Scratch "main") worktree add -q $wt -b hookwt *> $null
        if ($LASTEXITCODE -ne 0) { throw "git worktree add failed" }
        New-Item -ItemType Directory -Path (Join-Path $wt "sub") -Force | Out-Null
    }
    finally { $ErrorActionPreference = $prev }
    $main = Join-Path $Scratch "main"
    $sub = Join-Path $wt "sub"
    $wtSlash = $wt.Replace("\", "/") + "/"
    $wtUpper = $wt.ToUpperInvariant()
    $cmd = "$canon status -RunId x"
    $cmdExe = Join-Path $env:SystemRoot "System32\cmd.exe"
    $samples = @(
        @{ Name = "root checkout"; Cwd = $main; Cmd = $cmd; Allow = $true; Git = $GitProgram },
        @{ Name = "worktree of the same repo"; Cwd = $wt; Cmd = $cmd; Allow = $true; Git = $GitProgram },
        @{ Name = "worktree, slashes and trailing separator"; Cwd = $wtSlash; Cmd = $cmd; Allow = $true; Git = $GitProgram },
        @{ Name = "worktree, other letter case"; Cwd = $wtUpper; Cmd = $cmd; Allow = $true; Git = $GitProgram },
        @{ Name = "subfolder of the worktree"; Cwd = $sub; Cmd = $cmd; Allow = $false; Git = $GitProgram },
        @{ Name = "a different repository"; Cwd = (Join-Path $Scratch "other"); Cmd = $cmd; Allow = $false; Git = $GitProgram },
        @{ Name = "a folder that is not a repository"; Cwd = (Join-Path $Scratch "plain"); Cmd = $cmd; Allow = $false; Git = $GitProgram },
        @{ Name = "git missing"; Cwd = $wt; Cmd = $cmd; Allow = $false; Git = (Join-Path $Scratch "no-such-git.exe") },
        @{ Name = "git failing"; Cwd = $wt; Cmd = $cmd; Allow = $false; Git = $cmdExe },
        @{ Name = "a cd before the command, in the worktree"; Cwd = $wt; Cmd = "cd $main && $cmd"; Allow = $false; Git = $GitProgram },
        @{ Name = "not a harness command, in a different repo"; Cwd = (Join-Path $Scratch "other"); Cmd = "npm test"; Allow = $true; Git = $GitProgram }
    )
    $found = New-Object 'System.Collections.Generic.List[string]'
    foreach ($s in $samples) {
        $d = Get-HarnessCwdDecision -Cwd $s.Cwd -Command $s.Cmd -ProjectDir $main -GitExe $s.Git
        if ($d.Allow -ne $s.Allow) { $found.Add("$($s.Name): expected Allow=$($s.Allow) but got $($d.Allow) ($($d.Reason))") }
    }
    $d = Get-HarnessCwdDecision -Cwd $wt -Command $cmd -ProjectDir (Join-Path $Scratch "plain") -GitExe $GitProgram
    if ($d.Allow) { $found.Add("project directory that is not a repository: the worktree must be refused") }
    return @($found.ToArray())
}

Test-Case "D-601 the hook in a git worktree: a worktree root of the same repository is allowed; a subfolder, a different repository, a plain folder, missing or failing git are not" {
    if ($null -eq $gitExe) { $script:skippedIds.Add("D-601-worktree"); Write-Host "       SKIPPED: git is not available" -ForegroundColor Yellow; return }
    $scratch = Join-Path ([System.IO.Path]::GetTempPath()) ("hook-wt-" + [guid]::NewGuid().ToString("N"))
    try {
        . $hookScript
        Assert-NoFindings "hook worktree table" (Get-HookWorktreeFindings $scratch $gitExe)
    }
    finally { if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue } }
}

Test-Case "D-601 mutation: without the same-repository check the different-repository case is found" {
    if ($null -eq $gitExe) { $script:skippedIds.Add("D-601-worktree-mutation"); Write-Host "       SKIPPED: git is not available" -ForegroundColor Yellow; return }
    $scratch = Join-Path ([System.IO.Path]::GetTempPath()) ("hook-wt-" + [guid]::NewGuid().ToString("N"))
    try {
        New-Item -ItemType Directory -Path $scratch -Force | Out-Null
        $text = [System.IO.File]::ReadAllText($hookScript)
        $mutated = $text -replace '(?m)^\s*if \(-not \[string\]::Equals\(\$a, \$b, \[System\.StringComparison\]::OrdinalIgnoreCase\)\) \{ return \$false \}\r?\n', ''
        Assert-True "the same-repository line was found and removed" ($mutated.Length -lt $text.Length)
        $mutatedPath = Join-Path $scratch "mutated-hook.ps1"
        [System.IO.File]::WriteAllText($mutatedPath, $mutated)
        . $mutatedPath
        $findings = Get-HookWorktreeFindings (Join-Path $scratch "repos") $gitExe
        Assert-HasFindings "mutated hook, different repository" @($findings | Where-Object { $_ -like "a different repository*" })
    }
    finally { if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue } }
}

Test-Case "D-601 the hook as a child process: exit 2 with a message outside the root, exit 0 inside it, bad JSON and empty input, no message on exit 0" {
    $psExe = Join-Path $PSHOME "powershell.exe"
    $old = $env:CLAUDE_PROJECT_DIR
    try {
        $env:CLAUDE_PROJECT_DIR = $hookRoot
        $cases = @(
            @{ Json = ('{"cwd":"C:/work/target","tool_input":{"command":"' + $canon + ' list"}}'); Exit = 2; Message = $true },
            @{ Json = ('{"cwd":"C:/work/harness","tool_input":{"command":"' + $canon + ' list"}}'); Exit = 0; Message = $false },
            @{ Json = "not json"; Exit = 0; Message = $false },
            @{ Json = ""; Exit = 0; Message = $false }
        )
        foreach ($c in $cases) {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $psExe
            $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $hookScript + '"'
            $psi.RedirectStandardInput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardOutput = $true
            $psi.UseShellExecute = $false
            $p = [System.Diagnostics.Process]::Start($psi)
            $p.StandardInput.Write($c.Json); $p.StandardInput.Close()
            $err = $p.StandardError.ReadToEnd(); $null = $p.StandardOutput.ReadToEnd()
            if (-not $p.WaitForExit(30000)) { try { $p.Kill() } catch { }; throw "the hook did not end" }
            Assert-Equal "exit code for [$($c.Json)]" $c.Exit $p.ExitCode
            Assert-Equal "a message on stderr for [$($c.Json)]" $c.Message ($err.Trim().Length -gt 0)
        }
    }
    finally { $env:CLAUDE_PROJECT_DIR = $old }
}

# Phase 8 D-804 (package F2): with no "if" filter the hook itself must match ignoring case. The
# child process gets mixed-case spellings of harness.ps1 (the package F probe among them) and of
# the opt-in key word, and must block each one. The key word is built at runtime, so this file
# does not spell the opt-in file's name.
Test-Case "D-804 the hook as a child process blocks mixed-case input: HaRnEsS.pS1 outside the root or after a cd, and a mixed-case opt-in key word; a mixed-case harmless command passes" {
    $psExe = Join-Path $PSHOME "powershell.exe"
    $keyWord = (@("ReMoTe", "oPtIn") -join "-")
    $mixedCanon = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/HaRnEsS.pS1"
    $old = $env:CLAUDE_PROJECT_DIR
    try {
        $env:CLAUDE_PROJECT_DIR = $hookRoot
        $cases = @(
            @{ Name = "mixed-case harness.ps1 outside the root"; Cwd = "C:/work/target"; Cmd = "$mixedCanon list"; Exit = 2; Says = "harness root" },
            @{ Name = "the package F probe (mixed case after a cd)"; Cwd = "C:/work/harness"; Cmd = "( cd . && echo HaRnEsS.pS1 )"; Exit = 2; Says = "harness root" },
            @{ Name = "mixed-case opt-in key word, Bash form"; Cwd = "C:/work/target"; Cmd = ("cat ~/AppData/Roaming/ai-harness/" + $keyWord + ".json"); Exit = 2; Says = "opt-in file" },
            @{ Name = "mixed-case opt-in key word, PowerShell form, in the root"; Cwd = "C:/work/harness"; Cmd = ('Get-Content "$env:APPDATA\ai-harness\' + $keyWord.ToUpperInvariant() + '.json"'); Exit = 2; Says = "opt-in file" },
            @{ Name = "mixed-case harmless command"; Cwd = "C:/work/target"; Cmd = "EcHo HaRnEsS"; Exit = 0; Says = "" }
        )
        foreach ($c in $cases) {
            $json = ConvertTo-Json -Compress -InputObject ([ordered]@{ cwd = $c.Cwd; tool_input = [ordered]@{ command = $c.Cmd } })
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $psExe
            $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $hookScript + '"'
            $psi.RedirectStandardInput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardOutput = $true
            $psi.UseShellExecute = $false
            $p = [System.Diagnostics.Process]::Start($psi)
            $p.StandardInput.Write($json); $p.StandardInput.Close()
            $err = $p.StandardError.ReadToEnd(); $null = $p.StandardOutput.ReadToEnd()
            if (-not $p.WaitForExit(30000)) { try { $p.Kill() } catch { }; throw "the hook did not end" }
            Assert-Equal "$($c.Name): exit code" $c.Exit $p.ExitCode
            if ($c.Exit -eq 2) { Assert-True "$($c.Name): the message names the rule ($($err.Trim()))" ($err.IndexOf($c.Says, [System.StringComparison]::Ordinal) -ge 0) }
            else { Assert-Equal "$($c.Name): no message" "" $err.Trim() }
        }
    }
    finally { $env:CLAUDE_PROJECT_DIR = $old }
}

Write-Host ""
Write-Host "=== AC-406: CLAUDE.md ===" -ForegroundColor Cyan

$claudeParts = $null
try { $claudeParts = Read-FileParts $claudeMdPath } catch { Write-Host "       CLAUDE.md could not be read: $($_.Exception.Message)" -ForegroundColor Red }

Test-Case "AC-406 CLAUDE.md has the import, the invocation, the protocol lines, the exit codes, the labels, the F-01 sentence and the commit sentence" {
    Assert-True "CLAUDE.md was read" ($null -ne $claudeParts)
    Assert-NoFindings "CLAUDE.md content" (Get-ClaudeMdFindings $claudeParts.Text)
}

Test-Case "AC-406 mutation: no @AGENTS.md line, or one only inside a fence or a code span, fails; so does a missing exit code or F-01 sentence" {
    Assert-True "CLAUDE.md was read" ($null -ne $claudeParts)
    $text = $claudeParts.Text
    $noImport = ($text -split "\r?\n" | Where-Object { $_ -notmatch '^@AGENTS\.md\s*$' }) -join "`n"
    Assert-HasFindings "import line removed" (Get-ClaudeMdFindings $noImport)
    Assert-HasFindings "import in a fence" (Get-ClaudeMdFindings ($noImport + "`n``````text`n@AGENTS.md`n```````n"))
    Assert-HasFindings "import in a code span" (Get-ClaudeMdFindings ($noImport + "`nSee ``@AGENTS.md`` here.`n"))
    Assert-HasFindings "exit code 4 removed" (Get-ClaudeMdFindings ($text -replace '4 unsupported', '4'))
    Assert-HasFindings "F-01 sentence removed" (Get-ClaudeMdFindings ($text -replace 'harness root', 'repository'))
    Assert-HasFindings "QA-07 Bash-tool sentence removed" (Get-ClaudeMdFindings ($text -replace 'Bash tool', 'shell'))
    Assert-HasFindings "QA-04 label sentence removed" (Get-ClaudeMdFindings ($text -replace 'the main session', 'the subagent'))
    $table = ((1..21) | ForEach-Object { "| a | b |" }) -join "`n"
    Assert-HasFindings "command table copied" (Get-ClaudeMdFindings ($text + "`n" + $table + "`n"))
    # AC-611 (FR-610): the Phase 6 rules
    Assert-HasFindings "the old 'Phases 4 and 5 apply nothing' back" (Get-ClaudeMdFindings ($text + "`n- Phases 4 and 5 apply nothing.`n"))
    Assert-HasFindings "proposal check not a workflow command" (Get-ClaudeMdFindings ($text -replace '`proposal check`, `record`\. Always', '. Always'))
    Assert-HasFindings "no develop-run -RunId sentence" (Get-ClaudeMdFindings ($text -replace 'id of the `develop` run', 'id of the run'))
    Assert-HasFindings "record not in the D-416 list" (Get-ClaudeMdFindings ($text -replace '`proposal check` or `record`, because', ', because'))
    Assert-HasFindings "pre-authorization allowed" (Get-ClaudeMdFindings ($text -replace 'nothing is pre-authorized', 'it may be authorized beforehand'))
    Assert-HasFindings "no subshell rule" (Get-ClaudeMdFindings ($text -replace 'in a subshell', 'in the shell'))
    Assert-HasFindings "no protected-change rule" (Get-ClaudeMdFindings ($text -replace 'Never apply a protected change item', 'Apply a protected change item'))
    Assert-HasFindings "no mode rule" (Get-ClaudeMdFindings ($text -replace 'not `default`', 'not plan'))
    Assert-HasFindings "no changes folder rule" (Get-ClaudeMdFindings ($text -replace '\.ai-harness\\changes', '.ai-harness\x'))
}

Test-Case "AC-713 CLAUDE.md: the provider row, the remote label sentence, exit 5, the opt-in rule; at most 120 lines and 8192 bytes (byte count asserted); each removal fails" {
    Assert-True "CLAUDE.md was read" ($null -ne $claudeParts)
    $byteCount = $claudeParts.Bytes.Length
    $lineCount = @($claudeParts.Text -split "\r?\n").Count
    Write-Host "       CLAUDE.md: $byteCount bytes, $lineCount lines"
    Assert-True "CLAUDE.md is at most 8192 bytes ($byteCount)" ($byteCount -le 8192)
    Assert-True "CLAUDE.md is at most 120 lines ($lineCount)" ($lineCount -le 120)
    $text = $claudeParts.Text
    Assert-NoFindings "CLAUDE.md content" (Get-ClaudeMdFindings $text)
    foreach ($m in @(
            @{ What = "the old row back"; Old = "| Model providers (local or remote, run by the harness) |"; New = "| Local Ollama agents |" },
            @{ What = "no provider row"; Old = "Model providers (local or remote, run by the harness)"; New = "Model providers" },
            @{ What = "no remote label sentence"; Old = "Claude models included, "; New = "" },
            @{ What = "no exit 5"; Old = "; 5 spend limit reached (``spend_limit_exceeded``)"; New = "" },
            @{ What = "opt-in rule: may name the file"; Old = "never read, write or name the opt-in file"; New = "never write the opt-in file" },
            @{ What = "opt-in rule: no spend"; Old = "providers, chains or ``spend``"; New = "providers or chains" },
            @{ What = "opt-in rule: no ask"; Old = "; ask the owner."; New = "." })) {
        Assert-True "mutation text present: $($m.What)" ($text.Contains($m.Old))
        Assert-HasFindings $m.What (Get-ClaudeMdFindings $text.Replace($m.Old, $m.New))
    }
}

Write-Host ""
Write-Host "=== AC-401, AC-407: the /harness skill ===" -ForegroundColor Cyan

$skillParts = $null
try { $skillParts = Read-FileParts $skillPath } catch { Write-Host "       the skill could not be read: $($_.Exception.Message)" -ForegroundColor Red }

# Replaces one exact text; throws when it is absent, so a mutation never silently does nothing.
function Set-Mutation {
    param([string]$Text, [string]$Old, [string]$New)
    if (-not $Text.Contains($Old)) { throw "mutation text not found: [$Old]" }
    return $Text.Replace($Old, $New)
}

Test-Case "AC-401 the skill frontmatter parses: name harness, a description, disable-model-invocation true, an argument-hint, disallowed-tools Edit, Write, NotebookEdit, no allowed-tools" {
    Assert-True "the skill was read" ($null -ne $skillParts)
    Assert-NoFindings "skill frontmatter" (Get-SkillFrontmatterFindings $skillParts.Text)
}

Test-Case "AC-401 mutations of the skill frontmatter: no closing ---, no or false disable-model-invocation, an allowed-tools, NotebookEdit missing, another name, an unquoted ': ' each fail" {
    Assert-True "the skill was read" ($null -ne $skillParts)
    $t = $skillParts.Text -replace "\r\n", "`n"
    $noClose = ($t -split "`n" | Select-Object -First 9) -join "`n"
    foreach ($m in @(
            @{ What = "no closing ---"; Text = (Set-Mutation $t "`n---`n`n# /harness" "`n`n# /harness") },
            @{ What = "disable-model-invocation removed"; Text = (Set-Mutation $t "disable-model-invocation: true`n" "") },
            @{ What = "disable-model-invocation false"; Text = (Set-Mutation $t "disable-model-invocation: true" "disable-model-invocation: false") },
            @{ What = "allowed-tools added"; Text = (Set-Mutation $t "disable-model-invocation: true" "disable-model-invocation: true`nallowed-tools: Read") },
            @{ What = "allowedTools spelling added"; Text = (Set-Mutation $t "disable-model-invocation: true" "disable-model-invocation: true`nallowedTools: Read") },
            @{ What = "NotebookEdit missing"; Text = (Set-Mutation $t "  - NotebookEdit`n" "") },
            @{ What = "other name"; Text = (Set-Mutation $t "name: harness`n" "name: harness2`n") },
            @{ What = "unquoted ': '"; Text = (Set-Mutation $t "argument-hint: `"[task text]`"" "argument-hint: task: text") },
            @{ What = "frontmatter cut"; Text = $noClose })) {
        Assert-HasFindings $m.What (Get-SkillFrontmatterFindings $m.Text)
    }
}

Test-Case "AC-407 the skill has exactly eight steps in order, the phrases, the F-01 sentence, and every command in the canonical form decided as in settings.json (read-only allow, workflow ask)" {
    Assert-True "the skill was read" ($null -ne $skillParts)
    Assert-True "settings.json was parsed" ($null -ne $settings)
    Assert-NoFindings "skill body" (Get-SkillBodyFindings $skillParts.Text $settings)
}

Test-Case "AC-407 mutations of the skill body: swapped titles, a removed step, a backslash spelling, another option order, a read-only line with a redirection, no run_in_background, the F-C1 target sentences removed, the D-417 label sentences changed each fail" {
    Assert-True "the skill was read" ($null -ne $skillParts)
    $t = $skillParts.Text -replace "\r\n", "`n"
    $swapped = (Set-Mutation (Set-Mutation (Set-Mutation $t "5. **Review.**" "5. **@@.**") "6. **Report.**" "6. **Review.**") "5. **@@.**" "5. **Report.**")
    $askStart = $t.IndexOf("8. **Ask.**")
    $removed = $t.Substring(0, $askStart)
    $statusLine = "$canon status -RunId {run id} -Json"
    foreach ($m in @(
            @{ What = "titles 5 and 6 swapped"; Text = $swapped },
            @{ What = "step 8 removed"; Text = $removed },
            @{ What = "scripts\harness.ps1"; Text = (Set-Mutation $t $statusLine ($statusLine.Replace("scripts/harness.ps1", "scripts\harness.ps1"))) },
            @{ What = "option order"; Text = (Set-Mutation $t $statusLine ($statusLine.Replace("-NoProfile -ExecutionPolicy Bypass", "-ExecutionPolicy Bypass -NoProfile"))) },
            @{ What = "redirection"; Text = (Set-Mutation $t $statusLine "$statusLine > out.txt") },
            @{ What = "no run_in_background"; Text = $t.Replace("run_in_background", "background") },
            @{ What = "F-C1 sentence 'never a valid target' removed"; Text = (Set-Mutation $t "is never a valid target" "is a valid target") },
            @{ What = "F-C1 sentence 'never propose one' removed"; Text = (Set-Mutation $t "never propose one" "propose one") },
            @{ What = "D-417: the main session no longer writes the label"; Text = $t.Replace("main session", "subagent") },
            @{ What = "QA-07: the Bash-tool sentence removed"; Text = $t.Replace("Bash tool", "shell") },
            @{ What = "D-417: the plain first line not named"; Text = $t.Replace("Reviewer report (harness-reviewer)", "a plain line") },
            @{ What = "D-417: report no longer untrusted content"; Text = $t.Replace("untrusted content", "a trusted source") },
            @{ What = "AC-611: a ninth step"; Text = ($t + "`n9. **Extra.** Another step.`n") },
            @{ What = "AC-611: the old 'Phases 4 and 5' sentence back"; Text = ($t + "`nIn Phases 4 and 5 this skill applies nothing.`n") },
            @{ What = "AC-611: no -CommandFile"; Text = $t.Replace("-CommandFile", "-File") },
            @{ What = "AC-611: no -Verify"; Text = $t.Replace("-Verify", "-Check") },
            @{ What = "AC-611: no -RestoredFrom"; Text = $t.Replace("-RestoredFrom", "-Restored") },
            @{ What = "AC-611: the check that counts is no longer directly before the first Write"; Text = $t.Replace("Directly before the first Write", "Some time before the first Write") },
            @{ What = "AC-611: a record exit 0 counts as CHECKED of the tests"; Text = (Set-Mutation $t 'it is never `[CHECKED]` of the tests themselves' 'it is a check of the tests') },
            @{ What = "AC-611: no mode confirmation"; Text = (Set-Mutation $t 'asking the owner to confirm that it is `default`' 'without asking') },
            @{ What = "AC-611: no git-first rollback"; Text = (Set-Mutation $t "Git first, run by the owner" "Run git") },
            @{ What = "AC-611: no secret rule"; Text = $t.Replace("No secret and no absolute user path", "Any path") },
            @{ What = "AC-611: no develop-run -RunId rule"; Text = (Set-Mutation $t 'the `-RunId` is the id of the `develop` run, not a new id' 'the `-RunId` is a new id') },
            @{ What = "AC-713: the run request names no remote provider"; Text = (Set-Mutation $t "every remote provider that chain can reach" "the first provider") },
            @{ What = "AC-713: the run request names no spend left"; Text = (Set-Mutation $t "and the run and day spend left" "and the limits") },
            @{ What = "AC-713: step 4 reads no egress"; Text = (Set-Mutation $t ' and `egress` (one entry' ' and the entries (one entry') },
            @{ What = "AC-713: step 4 reads no escalation"; Text = (Set-Mutation $t 'read the run keys `escalation` (' 'read the run keys (') },
            @{ What = "AC-713: step 6 reports no cost"; Text = (Set-Mutation $t "each step's provider, model, outcome and cost" "each step's provider and model") },
            @{ What = "AC-808: approval request item (a) removed"; Text = (Set-Mutation $t '(a) every `dependency_file_changed` and `build_config_changed` warning' '(a) every warning') },
            @{ What = "AC-808: approval request item (b) removed"; Text = (Set-Mutation $t "installing or updating dependencies is the owner's own step and never an approved verification line" "installing dependencies is a verification line") },
            @{ What = "AC-808: approval request item (c) removed"; Text = (Set-Mutation $t "(c) the question whether the target's environment for the verification lines uses only test or sandbox services and credentials" "(c) nothing more") },
            @{ What = "AC-808: the -NotVerified fallback removed"; Text = (Set-Mutation $t 'propose the application with `-NotVerified` and run no verification line' 'run the verification lines') },
            @{ What = "AC-713: no remote PASS rule"; Text = (Set-Mutation $t "A remote PASS is not verification either" "A remote PASS counts") },            @{ What = "doctor -LoadCheck line"; Text = (Set-Mutation $t "$canon doctor`n" "$canon doctor -LoadCheck`n") })) {
        if ($m.What -ceq "doctor -LoadCheck line") {
            # a -LoadCheck line is not read-only: it must not get allow, and it does not (no finding)
            Assert-NoFindings $m.What (Get-SkillBodyFindings $m.Text $settings)
            continue
        }
        Assert-HasFindings $m.What (Get-SkillBodyFindings $m.Text $settings)
    }
    # drift: settings.json without the allow of status makes the skill's status line fail
    $s = New-SettingsClone
    $s.permissions.allow = @($s.permissions.allow | Where-Object { $_ -notmatch ' status \*\)$' })
    Assert-HasFindings "status allow removed from settings" (Get-SkillBodyFindings $t $s)
    # drift: settings.json without the ask of proposal check or record makes the skill's lines fail
    foreach ($c in @("proposal check", "record")) {
        $s = New-SettingsClone
        $s.permissions.ask = @($s.permissions.ask | Where-Object { $_ -notmatch " $c \*\)$" })
        Assert-HasFindings "$c ask removed from settings" (Get-SkillBodyFindings $t $s)
    }
}

Write-Host ""
Write-Host "=== AC-401, AC-404: the harness-reviewer subagent ===" -ForegroundColor Cyan

$agentParts = $null
try { $agentParts = Read-FileParts $agentPath } catch { Write-Host "       the subagent could not be read: $($_.Exception.Message)" -ForegroundColor Red }

Test-Case "AC-401 and AC-404 the subagent frontmatter parses: name harness-reviewer, a description, model sonnet, tools exactly Read, Grep, Glob, no forbidden field" {
    Assert-True "the subagent was read" ($null -ne $agentParts)
    Assert-NoFindings "subagent frontmatter" (Get-AgentFrontmatterFindings $agentParts.Text)
    Assert-NoFindings "subagent body (D-417)" (Get-AgentBodyFindings $agentParts.Text)
}

Test-Case "D-417 mutations of the subagent: 'start with [HARNESS-REVIEWER]' back, any bracketed label, no plain first line, no 'no bracketed label' rule, no 'ran no command' sentence each fail" {
    Assert-True "the subagent was read" ($null -ne $agentParts)
    $t = $agentParts.Text -replace "\r\n", "`n"
    Assert-NoFindings "unchanged file" (Get-AgentBodyFindings $t)
    $plain = 'Make the first line of your output the plain line `Reviewer report (harness-reviewer)`, with no brackets.'
    Assert-True "the plain-line sentence is in the file" ($t.Contains($plain))
    foreach ($m in @(
            @{ What = "start with [HARNESS-REVIEWER]"; Text = (Set-Mutation $t $plain 'Start the review with the label `[HARNESS-REVIEWER]`.') },
            @{ What = "[HARNESS-REVIEWER] appended"; Text = ($t + "`nSee [HARNESS-REVIEWER].`n") },
            @{ What = "[CHECKED appended"; Text = ($t + "`n[CHECKED: x -> exit 0]`n") },
            @{ What = "[UNTRUSTED DRAFT] appended"; Text = ($t + "`n[UNTRUSTED DRAFT]`n") },
            @{ What = "[CLAUDE REVIEW] appended"; Text = ($t + "`n[CLAUDE REVIEW]`n") },
            @{ What = "no plain first line"; Text = $t.Replace("Reviewer report (harness-reviewer)", "Review") },
            @{ What = "no-brackets rule removed"; Text = (Set-Mutation $t "Write no bracketed trust label anywhere in your output." "Write labels as you like.") },
            @{ What = "QA-06: optional-input note rule removed"; Text = $t.Replace("optional input", "input") },
            @{ What = "QA-06: INCONCLUSIVE for any missing input"; Text = $t.Replace("only when a required input", "when an input") },
            @{ What = "'ran no command' sentence removed"; Text = (Set-Mutation $t "I ran no command; this review is an opinion, not verification." "Done.") },
            @{ What = "AC-611: the Application check section removed"; Text = $t.Replace("## Application check", "## Other") },
            @{ What = "AC-611: protectedChanges[] not checked"; Text = $t.Replace("protectedChanges[]", "protected paths") },
            @{ What = "AC-611: verify[] not checked"; Text = $t.Replace("verify[]", "verify lines") },
            @{ What = "AC-713: no Provider steps item"; Text = (Set-Mutation $t "8. **Provider steps.**" "8. **Providers.**") },
            @{ What = "AC-713: Provider steps without the egress entry"; Text = (Set-Mutation $t "has an entry in the manifest's ``egress[]``" "has an entry") },
            @{ What = "AC-713: Provider steps without the trust value"; Text = (Set-Mutation $t "No trust value differs from ``untrusted-draft``" "Trust values may differ") })) {
        Assert-HasFindings $m.What (Get-AgentBodyFindings $m.Text)
    }
}

Test-Case "AC-404 mutations: tools with Bash, Edit or mcp__x, a removed tools line, a duplicate, a YAML list with Write, permissionMode, mcpServers, hooks, skills, isolation, disallowedTools Read, another model each fail; the YAML list form of the same three passes" {
    Assert-True "the subagent was read" ($null -ne $agentParts)
    $t = $agentParts.Text -replace "\r\n", "`n"
    $line = "tools: Read, Grep, Glob`n"
    foreach ($m in @(
            @{ What = "Bash"; New = "tools: Read, Grep, Glob, Bash`n" },
            @{ What = "Edit"; New = "tools: Read, Edit, Grep, Glob`n" },
            @{ What = "mcp__x"; New = "tools: Read, Grep, Glob, mcp__x`n" },
            @{ What = "tools removed"; New = "" },
            @{ What = "duplicate"; New = "tools: Read, Grep, Glob, Read`n" },
            @{ What = "YAML list with Write"; New = "tools:`n  - Read`n  - Grep`n  - Glob`n  - Write`n" },
            @{ What = "permissionMode"; New = "$line" + "permissionMode: plan`n" },
            @{ What = "mcpServers"; New = "$line" + "mcpServers:`n  - x`n" },
            @{ What = "hooks"; New = "$line" + "hooks:`n  - x`n" },
            @{ What = "skills"; New = "$line" + "skills:`n  - x`n" },
            @{ What = "isolation"; New = "$line" + "isolation: worktree`n" },
            @{ What = "disallowedTools Read"; New = "$line" + "disallowedTools: Read`n" })) {
        Assert-HasFindings $m.What (Get-AgentFrontmatterFindings (Set-Mutation $t $line $m.New))
    }
    Assert-HasFindings "model opus" (Get-AgentFrontmatterFindings (Set-Mutation $t "model: sonnet" "model: opus"))
    Assert-NoFindings "YAML list of the same three" (Get-AgentFrontmatterFindings (Set-Mutation $t $line "tools:`n  - Read`n  - Grep`n  - Glob`n"))
}

Write-Host ""
Write-Host "=== AC-411: the README section Claude Code ===" -ForegroundColor Cyan

$readmeText = $null
try { $readmeText = (Read-FileParts $readmePath).Text } catch { Write-Host "       README.md could not be read: $($_.Exception.Message)" -ForegroundColor Red }

Test-Case "AC-411 README has a section '## Claude Code' with the invocation, the four files, the eight steps, --add-dir, Add folder, Worktree and the promotion criteria" {
    Assert-True "README was read" ($null -ne $readmeText)
    Assert-NoFindings "README" (Get-ReadmeFindings $readmeText)
}

Test-Case "AC-411 mutations: no section, no 'Add folder', 'three' for 3, no phase4-promotion, a required word only after the section each fail" {
    Assert-True "README was read" ($null -ne $readmeText)
    $t = $readmeText -replace "\r\n", "`n"
    Assert-HasFindings "no section" (Get-ReadmeFindings (Set-Mutation $t "## Claude Code`n" "## Claude Codes`n"))
    Assert-HasFindings "no Add folder" (Get-ReadmeFindings $t.Replace('"Add folder"', '"Add"'))
    Assert-HasFindings "three" (Get-ReadmeFindings (Set-Mutation $t "at least 3 complete workflows" "at least three complete workflows"))
    Assert-HasFindings "no phase4-promotion" (Get-ReadmeFindings $t.Replace("phase4-promotion", "phase4-x"))
    $moved = (Set-Mutation $t "## Claude Code`n" "## Claude Code`n`n## Moved`n")
    Assert-HasFindings "content outside the section" (Get-ReadmeFindings $moved)
}

Write-Host ""
Write-Host "=== AC-808: the README part Real projects and the CLAUDE.md rule ===" -ForegroundColor Cyan

Test-Case "AC-808 README has the part '## Real projects' with each topic of FR-811 item 2 and of the package E additions" {
    Assert-True "README was read" ($null -ne $readmeText)
    Assert-NoFindings "README Real projects" (Get-ReadmeRealProjectsFindings $readmeText)
}

Test-Case "AC-808 mutations: no part, and each topic removed from the part, fails; a topic only outside the part fails" {
    Assert-True "README was read" ($null -ne $readmeText)
    $t = $readmeText -replace "\r\n", "`n"
    Assert-HasFindings "no part" (Get-ReadmeRealProjectsFindings (Set-Mutation $t "## Real projects`n" "## Real project`n"))
    foreach ($topic in $realProjectsTopics) {
        $mutated = Set-Mutation $t ([string]$topic.Phrase) "removed"
        Assert-HasFindings ("topic removed: " + $topic.Topic) (Get-ReadmeRealProjectsFindings $mutated)
    }
    $partStart = $t.IndexOf("## Real projects`n")
    $partEnd = $t.IndexOf("`n## ", $partStart + 5)
    $part = $t.Substring($partStart, $partEnd - $partStart)
    $moved = $t.Replace($part, "## Real projects`n`nEmpty.`n") + "`n" + $part.Replace("## Real projects", "### Elsewhere")
    Assert-HasFindings "topics only outside the part" (Get-ReadmeRealProjectsFindings $moved)
}

Test-Case "AC-808 CLAUDE.md has the rule 'Never run a verification line against live external services; ask the owner.' and is at most 8192 bytes and 120 lines; removing the rule or growing it past 8192 bytes fails" {
    Assert-True "CLAUDE.md was read" ($null -ne $claudeParts)
    Assert-NoFindings "CLAUDE.md" (Get-ClaudeRuleFindings $claudeParts.Text $claudeParts.Bytes.Length)
    $t = $claudeParts.Text
    Assert-HasFindings "rule removed" (Get-ClaudeRuleFindings (Set-Mutation $t "Never run a verification line against live external services; ask the owner." "") $claudeParts.Bytes.Length)
    Assert-HasFindings "8193 bytes" (Get-ClaudeRuleFindings $t 8193)
}

Write-Host ""
Write-Host "=== AC-408: encoding, project-agnostic, size ===" -ForegroundColor Cyan

Test-Case "AC-408 CLAUDE.md and settings.json: no BOM, no drive letter or user path, CLAUDE.md within 120 lines and 8192 bytes" {
    Assert-True "CLAUDE.md was read" ($null -ne $claudeParts)
    Assert-NoFindings "CLAUDE.md" (Get-EncodingFindings "CLAUDE.md" $claudeParts.Bytes $claudeParts.Text 120 8192)
    $settingsParts = Read-FileParts $settingsPath
    Assert-NoFindings "settings.json" (Get-EncodingFindings ".claude/settings.json" $settingsParts.Bytes $settingsParts.Text)
}

Test-Case "AC-408 mutation: adding C:\Users\x fails; adding https://code.claude.com/docs passes; a BOM, //c/ and /Users/ fail" {
    Assert-True "CLAUDE.md was read" ($null -ne $claudeParts)
    $bytes = $claudeParts.Bytes
    $text = $claudeParts.Text
    $withPath = $text + "`nC:\Users\x`n"
    Assert-HasFindings "C:\Users\x" (Get-EncodingFindings "CLAUDE.md" ($utf8Strict.GetBytes($withPath)) $withPath 120 8192)
    $withUrl = $text + "`nhttps://code.claude.com/docs`n"
    Assert-NoFindings "https URL (F-09)" (Get-EncodingFindings "CLAUDE.md" ($utf8Strict.GetBytes($withUrl)) $withUrl 0 0)
    foreach ($bad in @("see //c/dir", "see /Users/x", "see D:/x", "see c:\x")) {
        Assert-HasFindings "[$bad]" (Get-EncodingFindings "x" ($utf8Strict.GetBytes($bad)) $bad)
    }
    $bom = [byte[]](@(0xEF, 0xBB, 0xBF) + [byte[]]$bytes)
    Assert-HasFindings "BOM" (Get-EncodingFindings "CLAUDE.md" $bom ([string][char]0xFEFF + $text))
    $long = ((1..130) | ForEach-Object { "line" }) -join "`n"
    Assert-HasFindings "130 lines" (Get-EncodingFindings "CLAUDE.md" ($utf8Strict.GetBytes($long)) $long 120 8192)
}

Test-Case "AC-408 the skill (at most 250 lines) and the subagent (at most 120 lines): no BOM, frontmatter at byte 0, no drive letter or user path; a BOM, a C:\Users path and 251 lines fail" {
    Assert-True "the skill was read" ($null -ne $skillParts)
    Assert-True "the subagent was read" ($null -ne $agentParts)
    Assert-NoFindings "skill" (Get-EncodingFindings "SKILL.md" $skillParts.Bytes $skillParts.Text 250 0)
    Assert-NoFindings "subagent" (Get-EncodingFindings "harness-reviewer.md" $agentParts.Bytes $agentParts.Text 120 0)
    Assert-True "skill starts with --- at byte 0" ($skillParts.Bytes.Length -ge 3 -and $skillParts.Bytes[0] -eq 0x2D -and $skillParts.Bytes[1] -eq 0x2D -and $skillParts.Bytes[2] -eq 0x2D)
    Assert-True "subagent starts with --- at byte 0" ($agentParts.Bytes.Length -ge 3 -and $agentParts.Bytes[0] -eq 0x2D -and $agentParts.Bytes[1] -eq 0x2D -and $agentParts.Bytes[2] -eq 0x2D)
    $bom = [byte[]](@(0xEF, 0xBB, 0xBF) + [byte[]]$agentParts.Bytes)
    Assert-HasFindings "subagent BOM" (Get-EncodingFindings "harness-reviewer.md" $bom ([string][char]0xFEFF + $agentParts.Text) 120 0)
    $withPath = $skillParts.Text + "`nC:\Users\x`n"
    Assert-HasFindings "skill C:\Users\x" (Get-EncodingFindings "SKILL.md" ($utf8Strict.GetBytes($withPath)) $withPath 250 0)
    $long = $agentParts.Text + (((1..120) | ForEach-Object { "line" }) -join "`n")
    Assert-HasFindings "subagent over 120 lines" (Get-EncodingFindings "harness-reviewer.md" ($utf8Strict.GetBytes($long)) $long 120 0)
}

Test-Case ".gitignore lists .claude/worktrees/ (D-413) and keeps .claude/settings.local.json ignored and .claude/settings.json tracked" {
    $lines = @((Read-FileParts $gitignorePath).Text -split "\r?\n" | ForEach-Object { $_.Trim() })
    Assert-True ".claude/worktrees/ is listed" ($lines -ccontains ".claude/worktrees/")
    Assert-True ".claude/settings.local.json is still listed" ($lines -ccontains ".claude/settings.local.json")
    Assert-True ".claude/settings.json is not ignored by a line" (-not ($lines -ccontains ".claude/settings.json") -and -not ($lines -ccontains ".claude/") -and -not ($lines -ccontains ".claude"))
}

Write-Host ""
Write-Host "=== AC-410: footprint phase4-base..phase4-done ===" -ForegroundColor Cyan

Test-Case "AC-410 the footprint check finds AGENTS.md, .ai, a golden, scripts\lib, another script, a test fixture, a rename and an unlisted file" {
    foreach ($bad in @("M`tAGENTS.md", "M`t.ai/config.json", "M`ttests/golden/x.txt", "M`tscripts/lib/cli.ps1", "M`tscripts/harness.ps1", "A`tscripts/new-tool.ps1",
            "M`ttests/fixtures/minimal-valid-spec.md", "R100`tscripts/a.ps1`tscripts/test-claude-integration.ps1", "A`tnotes.txt", "D`tCLAUDE.md", "M`tscripts/test-all.ps1")) {
        Assert-HasFindings "[$bad]" (Get-FootprintFindings @($bad))
    }
    foreach ($good in @("A`tCLAUDE.md", "A`t.claude/settings.json", "A`t.claude/skills/harness/SKILL.md", "A`t.claude/agents/harness-reviewer.md", "A`tscripts/test-claude-integration.ps1",
            "M`tscripts/test-harness-unattended.ps1", "M`tspecs/harness-phase-3-unified-cli.md", "A`tspecs/harness-phase-4-claude-code-integration.md", "M`tREADME.md", "M`t.gitignore",
            "A`tdocs/audits/2026-12-02-phase4-a.md")) {
        Assert-NoFindings "[$good]" (Get-FootprintFindings @($good))
    }
}

# D-409 precedent (as AC-325 of Phase 3): the closed phase's two tags, not the working tree, so the
# files of later work (the usage report) are not in this diff; the allowlist is unchanged.
Test-Case "AC-410 git diff --name-status phase4-base phase4-done lists only the Affected Files of Phase 4 (skipped without git or a tag)" {
    $lines = $null
    if ($null -ne $gitExe) {
        $tagFrom = Invoke-GitRead @("rev-parse", "--verify", "--quiet", "refs/tags/phase4-base")
        $fromFound = ($script:gitExit -eq 0 -and $tagFrom.Count -gt 0)
        $tagTo = Invoke-GitRead @("rev-parse", "--verify", "--quiet", "refs/tags/phase4-done")
        $toFound = ($script:gitExit -eq 0 -and $tagTo.Count -gt 0)
        if ($fromFound -and $toFound) {
            $diff = Invoke-GitRead @("diff", "--name-status", "refs/tags/phase4-base", "refs/tags/phase4-done")
            if ($script:gitExit -eq 0) { $lines = @($diff) }
        }
    }
    if ($null -eq $lines) {
        Write-Host "       [SKIP] git or the tag phase4-base or phase4-done is not available: AC-410 was not verified" -ForegroundColor Yellow
        $script:skippedIds.Add("AC-410")
        return
    }
    Assert-True "the diff is not empty" ($lines.Count -ge 5)
    Assert-NoFindings "files outside the allowed list" (Get-FootprintFindings $lines)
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
