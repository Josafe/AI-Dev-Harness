<#
.SYNOPSIS
    PreToolUse hook (D-601, RK-408): refuses a harness.ps1 command when the shell is not in the harness root,
    and (Phase 7, D-705) any command that names the remote opt-in file.

.DESCRIPTION
    Claude Code starts this script for every Bash and PowerShell tool call (Phase 8 D-804):
    the entry in .claude/settings.json has no "if" filter, because the live probe of package F
    showed that a Bash "if" filter is case-sensitive, so a mixed-case spelling slipped past it.
    Every match below ignores case. The cost is one PowerShell start per shell command; a
    command that names neither harness.ps1 nor the opt-in file is let through at once.
    A command whose text names "remote-optin" (ignoring case) is refused first, wherever the
    shell is (FR-713 item 6, FR-717): the opt-in file is the owner's to write. The call arrives as JSON
    on standard input: cwd (the shell's current directory when the call is made),
    tool_input.command and, in the environment, CLAUDE_PROJECT_DIR (the harness root).

    Exit 2 with a message on standard error blocks the call. Exit 0 lets it go on to the
    normal permission rules. Every internal doubt (no input, bad JSON, no cwd, no project
    directory) exits 0: the text rule in CLAUDE.md stays the first control, and a broken
    hook must never block every tool call (RK-611).

    A desktop-app worktree session has CLAUDE_PROJECT_DIR set to the main checkout. The hook
    therefore also allows a cwd that is the top level of a git worktree of the same repository
    (equal git common dir, read-only git calls with a timeout). A target is another
    repository, so its own scripts/harness.ps1 is still refused. If git is missing or fails,
    the refusal stands, as before.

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

# Runs one read-only git query in a folder, bounded by a timeout. Returns the first output
# line, or $null on any doubt (git missing, exit code not 0, timeout, no output, exception).
function Invoke-HarnessHookGit {
    param([string]$GitExe, [string]$Dir, [string[]]$GitArgs, [int]$TimeoutMs = 5000)
    try {
        if ([string]::IsNullOrWhiteSpace($GitExe) -or -not (Test-Path -LiteralPath $Dir -PathType Container)) { return $null }
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $GitExe
        $psi.Arguments = '-c core.fsmonitor=false -C "' + $Dir + '" ' + ($GitArgs -join ' ')
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        try {
            $p.StandardInput.Close()
            if (-not $p.WaitForExit($TimeoutMs)) { try { $p.Kill() } catch { }; return $null }
            $out = $p.StandardOutput.ReadToEnd()
            $null = $p.StandardError.ReadToEnd()
            if ($p.ExitCode -ne 0) { return $null }
        }
        finally { $p.Dispose() }
        $line = ($out -split "\r?\n" | Select-Object -First 1)
        if ([string]::IsNullOrWhiteSpace($line)) { return $null }
        return $line.Trim()
    }
    catch { return $null }
}

# Normalizes a git-printed absolute path for an ordinal, case-insensitive comparison.
function ConvertTo-HarnessHookFullPath {
    param([string]$Path)
    try { return (ConvertTo-HarnessHookPath ([System.IO.Path]::GetFullPath($Path.Trim().Replace("/", "\")))) }
    catch { return $null }
}

# True only when Cwd is the top level of a git worktree whose repository (git common dir) is
# the one of ProjectDir. Any doubt gives $false, so the caller keeps its refusal.
function Test-HarnessHookSameRepoWorktree {
    param([string]$Cwd, [string]$ProjectDir, [string]$GitExe = "git")
    $common = Invoke-HarnessHookGit $GitExe $Cwd @("rev-parse", "--path-format=absolute", "--git-common-dir")
    if ($null -eq $common) { return $false }
    $top = Invoke-HarnessHookGit $GitExe $Cwd @("rev-parse", "--show-toplevel")
    if ($null -eq $top) { return $false }
    $rootCommon = Invoke-HarnessHookGit $GitExe $ProjectDir @("rev-parse", "--path-format=absolute", "--git-common-dir")
    if ($null -eq $rootCommon) { return $false }
    $a = ConvertTo-HarnessHookFullPath $common
    $b = ConvertTo-HarnessHookFullPath $rootCommon
    $t = ConvertTo-HarnessHookFullPath $top
    $h = ConvertTo-HarnessHookFullPath $Cwd
    if ($null -eq $a -or $null -eq $b -or $null -eq $t -or $null -eq $h) { return $false }
    if (-not [string]::Equals($a, $b, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    return [string]::Equals($t, $h, [System.StringComparison]::OrdinalIgnoreCase)
}

# Returns @{ Allow = $true/$false; Reason = text } for one hook input.
# GitExe is a test seam: the git program used for the worktree check.
function Get-HarnessCwdDecision {
    param([string]$Cwd, [string]$Command, [string]$ProjectDir, [string]$GitExe = "git")

    if ([string]::IsNullOrWhiteSpace($Command)) { return @{ Allow = $true; Reason = "no command" } }
    # Phase 7 FR-713 item 6, FR-717 (D-705): any command that names the remote opt-in file is
    # refused, ignoring case and wherever the shell is. Only the owner writes that file, outside
    # Claude Code. This rule comes first: it does not depend on harness.ps1 or the directory.
    if ($Command -match '(?i)remote-optin') {
        return @{ Allow = $false; Kind = "remote-optin"; Reason = "the command names the remote opt-in file (remote-optin); only the owner writes it, outside Claude Code (D-705)" }
    }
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
        # A desktop-app worktree session: CLAUDE_PROJECT_DIR is the main checkout, the shell is in
        # the root of a worktree of the same repository (its own copy of the harness).
        if (Test-HarnessHookSameRepoWorktree -Cwd $Cwd -ProjectDir $ProjectDir -GitExe $GitExe) {
            return @{ Allow = $true; Reason = "the shell is in the root of a git worktree of the harness repository" }
        }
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
            if (-not $decision.Allow -and $decision.Kind -ceq "remote-optin") {
                [Console]::Error.WriteLine("Blocked by the harness hook: " + $decision.Reason + ". Do not read, write or name the opt-in file; ask the owner to edit it themselves.")
                $exitCode = 2
            }
            elseif (-not $decision.Allow) {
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
