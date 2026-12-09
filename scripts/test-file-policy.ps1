<#
.SYNOPSIS
    Offline suite of the shared file policy (Phase 8 package B: FR-804, FR-805, FR-806;
    AC-803 pin part, AC-804).

.DESCRIPTION
    Three parts:
      - lib\file-policy.ps1 itself: data and pure functions only (no command, no method
        call, no .NET type use), ASCII only, every list a list of distinct strings;
      - the pin (FR-804 item 3, XR-04): the Phase 8 minimum lists are literal tables
        here; a later edit that removes an excluded directory, a sensitive pattern, a
        protected path, an FR-805 type, or adds a lock or data type, fails. Sample names
        prove each sensitive pattern still matches what it is for, .env.example and
        .env.sample included (FR-806 item 3);
      - AC-804, a temp target with one file of each new type and special name, one file of
        each new sensitive name and one file in each new excluded folder, through the real
        scan-repository.ps1 and build-context.ps1 of a temporary harness copy (the CLI
        commands 'scan' and 'context -Include' in process) and through the proposal
        validator of lib\proposal.ps1 (the functions of the proposal-parse stage): the
        scan lists the first group only; 'context' accepts the first group and refuses
        every sensitive or excluded file with context_invalid; build-context.ps1 refuses
        every sensitive name by its own guard even when a manifest lists it; a proposal
        path of the first group is accepted and a sensitive or excluded one is
        path_excluded; a new-type file with a NUL byte is refused by both.

    The test of the static part of AC-803 (no list literal left in the three scripts) is
    in test-proposal.ps1, where it replaced the list-equality check (FR-804 item 2).

    Offline: no model, no network, no git; writes only under TEMP (the temporary harness
    and target are removed at the end). Expected values are literal tables of the spec.
#>
param()

$ErrorActionPreference = "Stop"

$scriptsDirectory = $PSScriptRoot
$policyPath = Join-Path $scriptsDirectory "lib\file-policy.ps1"
foreach ($path in @($policyPath, (Join-Path $scriptsDirectory "lib\proposal.ps1"), (Join-Path $scriptsDirectory "lib\cli.ps1"),
        (Join-Path $scriptsDirectory "harness.ps1"), (Join-Path $scriptsDirectory "scan-repository.ps1"), (Join-Path $scriptsDirectory "build-context.ps1"))) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required path not found: $path" }
}

. $policyPath
. (Join-Path $scriptsDirectory "lib\proposal.ps1")

$utf8 = New-Object System.Text.UTF8Encoding($false)
$script:passed = 0
$script:failed = 0
$script:failedNames = New-Object 'System.Collections.Generic.List[string]'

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

function Assert-Equal {
    param($Actual, $Expected, [string]$What)
    if ([string]$Actual -cne [string]$Expected) { throw ($What + ": expected '" + $Expected + "', got '" + $Actual + "'") }
}

# Entries of $Required that $Actual lacks (exact, ordinal).
function Get-Missing {
    param([string[]]$Required, [string[]]$Actual)
    $missing = New-Object 'System.Collections.Generic.List[string]'
    foreach ($entry in $Required) {
        $found = $false
        foreach ($have in $Actual) { if ([string]::Equals($entry, $have, [System.StringComparison]::Ordinal)) { $found = $true } }
        if (-not $found) { $missing.Add($entry) }
    }
    return @($missing)
}

function Test-SensitiveName {
    param([string]$Name)
    foreach ($pattern in @(Get-HarnessFilePolicySensitivePatterns)) {
        if ([System.Text.RegularExpressions.Regex]::IsMatch($Name, $pattern)) { return $true }
    }
    return $false
}

function Test-AllowedType {
    param([string]$Name)
    $extension = [System.IO.Path]::GetExtension($Name)
    foreach ($e in @(Get-HarnessFilePolicyAllowedExtensions)) { if ([string]::Equals($extension, $e, [System.StringComparison]::OrdinalIgnoreCase)) { return $true } }
    foreach ($s in @(Get-HarnessFilePolicyAllowedSpecialNames)) { if ([string]::Equals($Name, $s, [System.StringComparison]::OrdinalIgnoreCase)) { return $true } }
    return $false
}

# ---------------------------------------------------------------------------
# The Phase 8 minimum lists (literal tables of the spec: Context "The lists today",
# FR-805, FR-806, D-520). XR-04: extended, never weakened.
# ---------------------------------------------------------------------------

$pinExcludedDirectories = @(
    ".git", "node_modules", "vendor", "dist", "build", "coverage", ".next", ".nuxt", ".output",
    ".venv", "venv", "__pycache__", "bin", "obj", "logs", ".aws", ".ssh", ".kube", ".azure",
    ".svelte-kit", ".turbo", ".cache", ".parcel-cache", ".pytest_cache", ".mypy_cache", ".tox", ".terraform", "target"
)
$pinSensitivePatterns = @(
    '(?i)^\.env(?:$|\.)',
    '(?i).*\.(?:pem|key|p12|pfx|ppk)$',
    '(?i)^(?:id_rsa|id_ed25519)(?:\.|$)',
    '(?i).*\.(?:bak|backup|tmp|swp)$',
    '(?i)^(?:credentials|secrets)(?:\..*)?$',
    '(?i)^\.(?:npmrc|pypirc|netrc)$',
    '(?i)^wp-config\.php$',
    '(?i)^\.htpasswd$',
    '(?i).*\.(?:keystore|jks|p8)$',
    '(?i).*\.(?:tfvars|tfstate)$',
    '(?i)^service-account.*\.json$',
    '(?i).*\.(?:sqlite|sqlite3|db|dump)$'
)
$pinProtectedFirstSegments = @(".claude", ".github", ".vscode", ".devcontainer", ".husky")
$pinProtectedNames = @("CLAUDE.md", "CLAUDE.local.md", "AGENTS.md", ".mcp.json", ".gitattributes", ".gitmodules")
$pinAllowedExtensions = @(
    ".md", ".txt", ".json", ".yaml", ".yml", ".toml", ".xml", ".html", ".css", ".scss", ".js", ".jsx", ".ts", ".tsx",
    ".vue", ".php", ".py", ".ps1", ".sh", ".sql", ".go", ".rs", ".java", ".cs", ".c", ".cpp", ".h", ".hpp",
    ".rb", ".swift", ".kt", ".dart",
    ".mjs", ".cjs", ".mts", ".cts", ".svelte", ".astro", ".htm", ".ejs", ".hbs", ".njk", ".jinja", ".j2", ".twig",
    ".graphql", ".gql", ".prisma", ".ini", ".cfg"
)
$pinAllowedSpecialNames = @(".gitignore", "Dockerfile", "Makefile", "Procfile", ".dockerignore", ".editorconfig", ".nvmrc", ".python-version")

# FR-805: lock and data files are not added.
$notAllowedTypes = @("yarn.lock", "Cargo.lock", "data.csv", "app.sqlite", "app.db")

# Each sensitive pattern, with the names it is for (FR-806, the Phase 3 list), in mixed case.
$sensitiveSamples = @(
    ".env", ".env.local", ".ENV.production", ".env.example", ".env.sample",
    "server.pem", "tls.KEY", "cert.p12", "cert.pfx", "putty.ppk",
    "id_rsa", "id_rsa.pub", "ID_ED25519", "id_ed25519.pub",
    "a.bak", "a.backup", "a.tmp", ".a.swp",
    "credentials", "credentials.json", "SECRETS", "secrets.yaml",
    ".npmrc", ".pypirc", ".netrc",
    "wp-config.php", "WP-Config.PHP", ".htpasswd", ".HTPASSWD",
    "release.keystore", "store.jks", "AuthKey_ABC123.p8",
    "prod.tfvars", "x.auto.tfvars", "terraform.tfstate",
    "service-account.json", "Service-Account-ci.json",
    "app.sqlite", "app.sqlite3", "data.db", "DATA.DB", "backup.dump"
)

# The first group of AC-804: one name of each new type (FR-805).
$newExtensions = @(".mjs", ".cjs", ".mts", ".cts", ".svelte", ".astro", ".htm", ".ejs", ".hbs", ".njk", ".jinja", ".j2", ".twig", ".graphql", ".gql", ".prisma", ".ini", ".cfg")
$newSpecialNames = @("Procfile", ".dockerignore", ".editorconfig", ".nvmrc", ".python-version")
# One file of each new sensitive name (FR-806 item 1), and .env.example and .env.sample.
$newSensitiveNames = @("wp-config.php", ".htpasswd", "release.keystore", "store.jks", "AuthKey.p8", "prod.tfvars", "terraform.tfstate",
    "service-account-ci.json", "app.sqlite", "app.sqlite3", "data.db", "backup.dump", ".env.example", ".env.sample")
# The new excluded folders (FR-806 item 2).
$newExcludedDirectories = @(".svelte-kit", ".turbo", ".cache", ".parcel-cache", ".pytest_cache", ".mypy_cache", ".tox", ".terraform", "target")

# ---------------------------------------------------------------------------
Write-Host "=== FR-804 lib\file-policy.ps1 holds data and pure functions only ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Test-Case "FR-804 static: lib\file-policy.ps1 parses, is ASCII, has only function definitions at the top level, and calls no command, method or .NET type" {
    $bytes = [System.IO.File]::ReadAllBytes($policyPath)
    foreach ($b in $bytes) { if ($b -gt 0x7E -or ($b -lt 0x20 -and $b -ne 0x0D -and $b -ne 0x0A)) { throw ("non-ASCII or control byte " + $b) } }
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($policyPath, [ref]$tokens, [ref]$errors)
    Assert-Equal @($errors).Count 0 "parse errors"
    foreach ($statement in @($ast.EndBlock.Statements)) {
        Assert-True ($statement -is [System.Management.Automation.Language.FunctionDefinitionAst]) ("top-level statement is not a function: line " + $statement.Extent.StartLineNumber)
    }
    Assert-True ($null -eq $ast.BeginBlock -and $null -eq $ast.ProcessBlock -and $null -eq $ast.ParamBlock) "only an end block"
    $kinds = @(
        [System.Management.Automation.Language.CommandAst],
        [System.Management.Automation.Language.InvokeMemberExpressionAst],
        [System.Management.Automation.Language.MemberExpressionAst],
        [System.Management.Automation.Language.TypeExpressionAst],
        [System.Management.Automation.Language.ConvertExpressionAst],
        [System.Management.Automation.Language.ExpandableStringExpressionAst],
        [System.Management.Automation.Language.AssignmentStatementAst],
        [System.Management.Automation.Language.ScriptBlockExpressionAst]
    )
    foreach ($kind in $kinds) {
        $found = @($ast.FindAll({ param($n) $kind.IsInstanceOfType($n) }, $true))
        Assert-Equal $found.Count 0 ($kind.Name + " nodes")
    }
    $names = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
    Assert-Equal ($names -join ",") ("Get-HarnessFilePolicyExcludedDirectories,Get-HarnessFilePolicySensitivePatterns,Get-HarnessFilePolicyAllowedExtensions," +
        "Get-HarnessFilePolicyAllowedSpecialNames,Get-HarnessFilePolicyProtectedFirstSegments,Get-HarnessFilePolicyProtectedNames," +
        "Get-HarnessFilePolicySecretFormats") "functions"
}

Test-Case "FR-804 each list is a non-empty list of distinct strings (any case), and each call returns a new array" {
    foreach ($fn in @("Get-HarnessFilePolicyExcludedDirectories", "Get-HarnessFilePolicySensitivePatterns", "Get-HarnessFilePolicyAllowedExtensions",
            "Get-HarnessFilePolicyAllowedSpecialNames", "Get-HarnessFilePolicyProtectedFirstSegments", "Get-HarnessFilePolicyProtectedNames")) {
        $list = @(& $fn)
        Assert-True ($list.Count -gt 0) ($fn + " is empty")
        $seen = @{}
        foreach ($entry in $list) {
            Assert-True ($entry -is [string]) ($fn + " holds a non-string")
            $key = $entry.ToLowerInvariant()
            Assert-True (-not $seen.ContainsKey($key)) ($fn + " holds '" + $entry + "' twice")
            $seen[$key] = $true
        }
        $first = & $fn
        $first[0] = "changed-by-a-caller"
        Assert-True ((@(& $fn))[0] -cne "changed-by-a-caller") ($fn + " returns a shared array")
    }
    foreach ($pattern in @(Get-HarnessFilePolicySensitivePatterns)) {
        [void](New-Object System.Text.RegularExpressions.Regex($pattern))
        Assert-True ($pattern.StartsWith("(?i)", [System.StringComparison]::Ordinal)) ("pattern without (?i): " + $pattern)
    }
}

# ---------------------------------------------------------------------------
Write-Host "=== FR-804 item 3 / XR-04 the Phase 8 minimum lists (pin) ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

Test-Case "AC-803 pin: every Phase 8 excluded directory, sensitive pattern and protected path is still in the policy" {
    $problems = New-Object 'System.Collections.Generic.List[string]'
    foreach ($check in @(
            @{ Name = "excluded directories"; Pin = $pinExcludedDirectories; Have = @(Get-HarnessFilePolicyExcludedDirectories) },
            @{ Name = "sensitive patterns"; Pin = $pinSensitivePatterns; Have = @(Get-HarnessFilePolicySensitivePatterns) },
            @{ Name = "protected first segments"; Pin = $pinProtectedFirstSegments; Have = @(Get-HarnessFilePolicyProtectedFirstSegments) },
            @{ Name = "protected names"; Pin = $pinProtectedNames; Have = @(Get-HarnessFilePolicyProtectedNames) })) {
        $missing = @(Get-Missing -Required $check.Pin -Actual $check.Have)
        if ($missing.Count -gt 0) { $problems.Add($check.Name + " lack " + ($missing -join " ")) }
    }
    Assert-True ($problems.Count -eq 0) ($problems -join "; ")
}

Test-Case "AC-803 pin: every sample sensitive name matches a pattern (.env.example and .env.sample stay sensitive)" {
    $notMatched = @($sensitiveSamples | Where-Object { -not (Test-SensitiveName $_) })
    Assert-True ($notMatched.Count -eq 0) ("not sensitive: " + ($notMatched -join " "))
}

Test-Case "AC-804 pin: the FR-805 types and names are allowed; lock and data files are not; no FR-805 name is sensitive" {
    $missing = @(Get-Missing -Required $pinAllowedExtensions -Actual @(Get-HarnessFilePolicyAllowedExtensions)) +
        @(Get-Missing -Required $pinAllowedSpecialNames -Actual @(Get-HarnessFilePolicyAllowedSpecialNames))
    Assert-True ($missing.Count -eq 0) ("not allowed: " + ($missing -join " "))
    $allowedData = @($notAllowedTypes | Where-Object { Test-AllowedType $_ })
    Assert-True ($allowedData.Count -eq 0) ("lock or data type allowed: " + ($allowedData -join " "))
    $firstGroup = @($newExtensions | ForEach-Object { "file" + $_ }) + $newSpecialNames
    $sensitive = @($firstGroup | Where-Object { Test-SensitiveName $_ })
    Assert-True ($sensitive.Count -eq 0) ("sensitive: " + ($sensitive -join " "))
}

# ---------------------------------------------------------------------------
Write-Host "=== AC-804 temp target: scan, context -Include, build-context.ps1, proposal paths ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

# In-process guard: nothing below may reach the network.
$script:restViolations = 0
function Invoke-RestMethod {
    $script:restViolations++
    throw "violation: Invoke-RestMethod was called by an in-process case"
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("ai-harness-file-policy-" + [guid]::NewGuid().ToString("N").Substring(0, 12))
$harnessRoot = Join-Path $tempRoot "harness"
$targetRoot = Join-Path $tempRoot "web-target"
$originalPath = $env:Path
$originalHarnessRoot = $env:AI_HARNESS_TEST_HARNESS_ROOT

function Write-TargetFile {
    param([string]$Relative, [string]$Text)
    $full = Join-Path $targetRoot ($Relative.Replace('/', '\'))
    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($full))
    [System.IO.File]::WriteAllText($full, $Text, $utf8)
}

try {
    # The temporary harness: the real scripts of this checkout, so the CLI's runs\ and
    # logs\ are written under TEMP, never in the repository.
    [void][System.IO.Directory]::CreateDirectory((Join-Path $harnessRoot "scripts\lib"))
    foreach ($name in @("harness.ps1", "scan-repository.ps1", "build-context.ps1")) {
        Copy-Item -LiteralPath (Join-Path $scriptsDirectory $name) -Destination (Join-Path $harnessRoot "scripts\$name")
    }
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $scriptsDirectory "lib") -File)) {
        Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $harnessRoot "scripts\lib\$($file.Name)")
    }
    $binDirectory = Join-Path $tempRoot "bin"
    [void][System.IO.Directory]::CreateDirectory($binDirectory)

    # The target.
    $firstGroup = New-Object 'System.Collections.Generic.List[string]'
    foreach ($extension in $newExtensions) { $firstGroup.Add("web/file" + $extension) }
    foreach ($special in $newSpecialNames) { $firstGroup.Add($special) }
    foreach ($relative in $firstGroup) { Write-TargetFile $relative ("WEB-TYPE-TEXT " + $relative + "`r`n") }
    $sensitiveFiles = @($newSensitiveNames | ForEach-Object { "config/" + $_ })
    foreach ($relative in $sensitiveFiles) { Write-TargetFile $relative "SENSITIVE-FILE-TEXT`r`n" }
    $excludedFiles = New-Object 'System.Collections.Generic.List[string]'
    foreach ($directory in $newExcludedDirectories) {
        $excludedFiles.Add($directory + "/inside.js")
        $excludedFiles.Add("src/" + $directory + "/deeper.js")
    }
    foreach ($relative in $excludedFiles) { Write-TargetFile $relative "EXCLUDED-FOLDER-TEXT`r`n" }
    $binaryFile = "web/binary.mjs"
    Write-TargetFile $binaryFile ("export const a = 1;" + [char]0 + "`r`n")

    $env:Path = $binDirectory
    $env:AI_HARNESS_TEST_HARNESS_ROOT = $harnessRoot
    . (Join-Path $harnessRoot "scripts\lib\cli.ps1")

    function Invoke-Cli {
        param([string]$Command, [hashtable]$Options = @{})
        $merged = [ordered]@{ TargetPath = $targetRoot }
        foreach ($key in $Options.Keys) { $merged[$key] = $Options[$key] }
        $result = @{}
        $lines = @(Invoke-HarnessCli -Command $Command -Options $merged -Result $result 6>$null 3>$null | ForEach-Object { [string]$_ })
        $runPath = $null
        $manifest = $null
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal)) {
            $manifestPath = $lines[$lines.Count - 1].Substring(10)
            $runPath = [System.IO.Path]::GetDirectoryName($manifestPath)
            $manifest = [System.IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
        }
        return [pscustomobject]@{ ExitCode = $result.exitCode; Lines = $lines; RunPath = $runPath; Manifest = $manifest }
    }

    function Assert-ContextInvalid {
        param($Run, [string]$What, [string]$MessagePart)
        Assert-Equal $Run.ExitCode 2 ($What + ": exit code (" + ($Run.Lines -join " | ") + ")")
        $errors = @($Run.Lines | Where-Object { $_.StartsWith("ERROR: context_invalid: ", [System.StringComparison]::Ordinal) })
        Assert-Equal $errors.Count 1 ($What + ": ERROR: context_invalid lines")
        Assert-True ($errors[0].Contains($MessagePart)) ($What + ": message '" + $errors[0] + "' lacks '" + $MessagePart + "'")
        Assert-Equal $Run.Manifest.error.category "context_invalid" ($What + ": manifest error category")
        Assert-True (-not [System.IO.File]::Exists((Join-Path $Run.RunPath "inputs\context.txt"))) ($What + ": a context.txt was written")
    }

    Test-Case "AC-804 scan: lists every file of the first group (and the NUL file, whose content the scan does not read) and no sensitive file or file in a new excluded folder" {
        $run = Invoke-Cli "scan"
        Assert-Equal $run.ExitCode 0 ("scan exit code (" + ($run.Lines -join " | ") + ")")
        $scan = [System.IO.File]::ReadAllText((Join-Path $run.RunPath "inputs\scan.json"), $utf8) | ConvertFrom-Json
        $listed = @($scan.files | ForEach-Object { [string]$_.relativePath })
        [Array]::Sort($listed, [System.StringComparer]::Ordinal)
        $expected = @($firstGroup) + @($binaryFile)
        [Array]::Sort($expected, [System.StringComparer]::Ordinal)
        Assert-Equal ($listed -join " ") ($expected -join " ") "listed files"
    }

    Test-Case "AC-804 context -Include: the whole first group in one run is accepted; context.txt holds each file once" {
        $run = Invoke-Cli "context" @{ Include = (@($firstGroup) -join ",") }
        Assert-Equal $run.ExitCode 0 ("context exit code (" + ($run.Lines -join " | ") + ")")
        $context = [System.IO.File]::ReadAllText((Join-Path $run.RunPath "inputs\context.txt"), $utf8)
        foreach ($relative in $firstGroup) {
            $marker = "===== BEGIN FILE: " + $relative + " ====="
            $count = ([regex]::Matches($context, [regex]::Escape($marker))).Count
            Assert-Equal $count 1 ("BEGIN FILE lines of " + $relative)
            Assert-True ($context.Contains("WEB-TYPE-TEXT " + $relative)) ("the text of " + $relative)
        }
        Assert-True (-not $context.Contains("SENSITIVE-FILE-TEXT")) "a sensitive file reached the context"
        Assert-True (-not $context.Contains("EXCLUDED-FOLDER-TEXT")) "a file of an excluded folder reached the context"
    }

    Test-Case "AC-804 context -Include: each new sensitive name (and .env.example, .env.sample) is refused with context_invalid, no context.txt" {
        foreach ($relative in $sensitiveFiles) {
            Assert-ContextInvalid (Invoke-Cli "context" @{ Include = $relative }) $relative "File is not present in the repository manifest"
        }
    }

    Test-Case "AC-804 context -Include: a file in each new excluded folder (top level and nested) is refused with context_invalid" {
        foreach ($relative in $excludedFiles) {
            Assert-ContextInvalid (Invoke-Cli "context" @{ Include = $relative }) $relative "File is not present in the repository manifest"
        }
    }

    Test-Case "AC-804 context -Include: a new-type file with a NUL byte is refused with context_invalid (binary content)" {
        Assert-ContextInvalid (Invoke-Cli "context" @{ Include = $binaryFile }) $binaryFile "Binary content detected"
    }

    Test-Case "AC-804 build-context.ps1 refuses each sensitive name by its own guard, even when a manifest lists it" {
        $builder = Join-Path $harnessRoot "scripts\build-context.ps1"
        $direct = Join-Path $tempRoot "direct"
        [void][System.IO.Directory]::CreateDirectory($direct)
        $entries = @($sensitiveFiles | ForEach-Object { [pscustomobject]@{ relativePath = $_; name = [System.IO.Path]::GetFileName($_); extension = [System.IO.Path]::GetExtension($_); sizeBytes = 20 } })
        $manifestPath = Join-Path $direct "scan.json"
        $manifestJson = [pscustomobject]@{ schemaVersion = 1; rootPath = $targetRoot; files = $entries } | ConvertTo-Json -Depth 5
        [System.IO.File]::WriteAllText($manifestPath, $manifestJson, $utf8)
        foreach ($relative in $sensitiveFiles) {
            $output = Join-Path $direct "context.txt"
            $message = ""
            try { & $builder -ManifestFile $manifestPath -Include @($relative) -OutputFile $output 6>$null | Out-Null }
            catch { $message = $_.Exception.Message }
            Assert-True ($message.StartsWith("Sensitive or excluded file cannot be included", [System.StringComparison]::Ordinal)) ($relative + ": '" + $message + "'")
            Assert-True (-not [System.IO.File]::Exists($output)) ($relative + ": output written")
        }
    }

    # The proposal-parse stage: ConvertFrom-HarnessProposalText then Test-HarnessProposal
    # (lib\proposal.ps1), on a proposal that creates one file in a folder that does not exist.
    function New-ProbeProposal {
        param([string]$Path, [string]$Content)
        $lines = @("SUMMARY:", "Adds one file.", "", ("FILE: " + $Path), '```text', $Content, '```', "",
            "CHANGES TO EXISTING FILES:", "None", "", "ASSUMPTIONS:", "None", "", "RISKS:", "None", "",
            "OPEN QUESTIONS:", "None", "", "SUGGESTED VERIFICATION (NOT EXECUTED):", "None", "")
        $proposal = ConvertFrom-HarnessProposalText -Text ($lines -join "`n")
        return (Test-HarnessProposal -Proposal $proposal -TargetRoot $targetRoot -ContextFiles @())
    }

    function Get-Codes {
        param($Items)
        return ((@($Items | ForEach-Object { [string]$_.code }) | Sort-Object -Unique) -join ",")
    }

    Test-Case "AC-804 proposal-parse: a create of each first-group type is valid" {
        foreach ($relative in $firstGroup) {
            $path = "new/" + $relative
            $p = New-ProbeProposal $path "plain text"
            Assert-Equal (Get-Codes $p.parseErrors) "" ($path + ": parse errors")
            Assert-Equal (Get-Codes $p.validationErrors) "" ($path + ": validation errors")
            Assert-Equal (Get-HarnessProposalStatus -Proposal $p) "valid" ($path + ": status")
        }
    }

    Test-Case "AC-804 proposal-parse: each sensitive name and each path through a new excluded folder is path_excluded" {
        foreach ($path in @($sensitiveFiles | ForEach-Object { "new/" + $_ }) + @($excludedFiles | ForEach-Object { "new/" + $_ })) {
            $p = New-ProbeProposal $path "plain text"
            Assert-Equal (Get-Codes $p.validationErrors) "path_excluded" ($path + ": validation errors")
            Assert-Equal (Get-HarnessProposalStatus -Proposal $p) "invalid" ($path + ": status")
            $issue = Test-HarnessProposalPathPolicy -Path $path
            Assert-True ($null -ne $issue) ($path + ": rule 3 accepted it")
        }
    }

    Test-Case "AC-804 proposal-parse: a new-type file whose content holds a NUL is refused (content_binary)" {
        $p = New-ProbeProposal "new/web/binary.mjs" ("export const a = 1;" + [char]0)
        Assert-Equal (Get-Codes $p.validationErrors) "content_binary" "validation errors"
        Assert-Equal (Get-HarnessProposalStatus -Proposal $p) "invalid" "status"
    }

    Test-Case "AC-804 in-process cases never reached the network (Invoke-RestMethod shadow)" {
        Assert-Equal $script:restViolations 0 "violations"
    }
}
finally {
    $env:Path = $originalPath
    if ($null -eq $originalHarnessRoot) { Remove-Item Env:\AI_HARNESS_TEST_HARNESS_ROOT -ErrorAction SilentlyContinue }
    else { $env:AI_HARNESS_TEST_HARNESS_ROOT = $originalHarnessRoot }
    if ([System.IO.Directory]::Exists($tempRoot)) { Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ""
Write-Host "Passed: $script:passed"
Write-Host "Failed: $script:failed"
if ($script:failed -gt 0) {
    Write-Host ("FAILED_TESTS: " + ($script:failedNames -join " | "))
    Write-Host "STATUS: FAIL" -ForegroundColor Red
    exit 1
}
Write-Host "STATUS: PASS" -ForegroundColor Green
exit 0
