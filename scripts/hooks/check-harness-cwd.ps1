<#
.SYNOPSIS
    PreToolUse hook (D-601, RK-408): refuses a harness.ps1 command when the shell is not in the harness root.

.DESCRIPTION
    Claude Code starts this script for a Bash or PowerShell tool call whose command text
    holds "harness.ps1" (the "if" filter in .claude/settings.json). The call arrives as JSON
    on standard input: cwd (the shell's current directory when the call is made),
    tool_input.command and, in the environment, CLAUDE_PROJECT_DIR (the harness root).

    Exit 2 with a message on standard error blocks the call. Exit 0 lets it go on to the
    normal permission rules. Every internal doubt (no input, bad JSON, no cwd, no project
    directory) exits 0: the text rule in CLAUDE.md stays the first control, and a broken
    hook must never block every tool call (RK-611).

    The hook is a second line, not a boundary: it looks at the command text only, so it
    does not see a directory change made inside a script or a variable.

    The decision is the function Get-HarnessCwdDecision, which the offline checker
    (scripts\test-claude-integration.ps1) calls with literal samples. The script runs the
    function only when it is started as a script, not when it is dot-sourced.
#>

$ErrorActionPreference = "Stop"

# Normalizes a path for comparison: forward slashes to backslashes, no trailing separator.
function ConvertTo-HarnessHookPath {
    param([string]$Path)
    $p = $Path.Trim().Replace("/", "\")
    while ($p.Length -gt 3 -and $p.EndsWith("\")) { $p = $p.Substring(0, $p.Length - 1) }
    return $p
}

# Returns @{ Allow = $true/$false; Reason = text } for one hook input.
function Get-HarnessCwdDecision {
    param([string]$Cwd, [string]$Command, [string]$ProjectDir)

    if ([string]::IsNullOrWhiteSpace($Command)) { return @{ Allow = $true; Reason = "no command" } }
    if ($Command -notmatch '(?i)harness\.ps1') { return @{ Allow = $true; Reason = "not a harness.ps1 command" } }
    if ([string]::IsNullOrWhiteSpace($Cwd) -or [string]::IsNullOrWhiteSpace($ProjectDir)) {
        return @{ Allow = $true; Reason = "no directory to compare" }
    }

    # A directory change in the same command line, before the harness command.
    $cdWord = '(?i)(^|[;&|(]|\r|\n)\s*(cd|chdir|pushd|sl|set-location|push-location)(\s|$)'
    if ($Command -match $cdWord) {
        return @{ Allow = $false; Reason = "the command line changes the directory in a command that runs harness.ps1" }
    }

    $here = ConvertTo-HarnessHookPath $Cwd
    $root = ConvertTo-HarnessHookPath $ProjectDir
    if (-not [string]::Equals($here, $root, [System.StringComparison]::OrdinalIgnoreCase)) {
        return @{ Allow = $false; Reason = "the shell is not in the harness root" }
    }
    return @{ Allow = $true; Reason = "the shell is in the harness root" }
}

if ($MyInvocation.InvocationName -ne ".") {
    $exitCode = 0
    try {
        $raw = [Console]::In.ReadToEnd()
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $in = $raw | ConvertFrom-Json
            $command = $null
            if ($null -ne $in.tool_input) { $command = [string]$in.tool_input.command }
            $decision = Get-HarnessCwdDecision -Cwd ([string]$in.cwd) -Command $command -ProjectDir ([string]$env:CLAUDE_PROJECT_DIR)
            if (-not $decision.Allow) {
                [Console]::Error.WriteLine("Blocked by the harness hook: " + $decision.Reason + ". Run every harness.ps1 command from the harness root: do not change the shell's directory first (a target may ship its own scripts/harness.ps1). Run target commands in a subshell, for example ( cd <target> && <command> ).")
                $exitCode = 2
            }
        }
    }
    catch {
        $exitCode = 0
    }
    exit $exitCode
}
