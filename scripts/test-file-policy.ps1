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

    Package C (FR-807, AC-805, NFR-806): the secret formats (distinct ids, case-sensitive
    patterns, the A-802 list pinned); a runtime fake value of each format
    (tests\lib\secret-fixtures.ps1) matches that format alone; no committed file of the
    repository holds a full match of any format; through 'context -Include' each fake
    value is refused (exit 2, context_invalid, secret_detected, path, line, format id) and
    a canary search of the console, the manifest, runs\<id>\ and logs\ finds neither the
    value nor its line; the look-alike file passes. The develop -Include cases are in
    test-harness-develop.ps1.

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
. (Join-Path $scriptsDirectory "..\tests\lib\secret-fixtures.ps1")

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
        "Get-HarnessFilePolicyAllowedSpecialNames,Get-HarnessFilePolicyDependencyPatterns,Get-HarnessFilePolicyBuildConfigPatterns," +
        "Get-HarnessFilePolicyProtectedFirstSegments,Get-HarnessFilePolicyProtectedNames," +
        "Get-HarnessFilePolicySecretFormats") "functions"
}

Test-Case "FR-804 each list is a non-empty list of distinct strings (any case), and each call returns a new array" {
    foreach ($fn in @("Get-HarnessFilePolicyExcludedDirectories", "Get-HarnessFilePolicySensitivePatterns", "Get-HarnessFilePolicyAllowedExtensions",
            "Get-HarnessFilePolicyAllowedSpecialNames", "Get-HarnessFilePolicyDependencyPatterns", "Get-HarnessFilePolicyBuildConfigPatterns",
            "Get-HarnessFilePolicyProtectedFirstSegments", "Get-HarnessFilePolicyProtectedNames")) {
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
    foreach ($pattern in @(Get-HarnessFilePolicySensitivePatterns) + @(Get-HarnessFilePolicyDependencyPatterns) + @(Get-HarnessFilePolicyBuildConfigPatterns)) {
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

# FR-810 (package E): the names of the spec, one sample each (wildcards with a middle part).
$pinDependencySamples = @("package.json", "package-lock.json", "pnpm-lock.yaml", "yarn.lock", "requirements.txt", "requirements-dev.txt", "pyproject.toml",
    "poetry.lock", "Pipfile", "Pipfile.lock", "composer.json", "composer.lock", "Gemfile", "Gemfile.lock", "go.mod", "go.sum", "Cargo.toml", "Cargo.lock")
$pinBuildSamples = @("Makefile", "Dockerfile", "docker-compose.yml", "docker-compose.override.yml", "conftest.py", "pytest.ini", "setup.cfg", "tox.ini",
    "jest.config.js", "vitest.config.ts", "vite.config.ts", "webpack.config.js")
$notFlaggedSamples = @("app.json", "package.jsonx", "my-package.json", "requirements.md", "main.py", "index.ts", "config.ts", "vite.ts", "Dockerfile.md", "cargo.txt")

function Test-NameMatchesAny {
    param([string]$Name, [string[]]$Patterns)
    foreach ($pattern in $Patterns) { if ([regex]::IsMatch($Name, $pattern)) { return $true } }
    return $false
}

Test-Case "FR-810 pin: every dependency and build name of the spec matches its list and not the other; look-alike names match neither" {
    $dependency = @(Get-HarnessFilePolicyDependencyPatterns)
    $build = @(Get-HarnessFilePolicyBuildConfigPatterns)
    $problems = New-Object 'System.Collections.Generic.List[string]'
    foreach ($name in $pinDependencySamples) {
        if (-not (Test-NameMatchesAny -Name $name -Patterns $dependency)) { $problems.Add("not a dependency name: " + $name) }
        if (Test-NameMatchesAny -Name $name -Patterns $build) { $problems.Add("also a build name: " + $name) }
    }
    foreach ($name in $pinBuildSamples) {
        if (-not (Test-NameMatchesAny -Name $name -Patterns $build)) { $problems.Add("not a build name: " + $name) }
        if (Test-NameMatchesAny -Name $name -Patterns $dependency) { $problems.Add("also a dependency name: " + $name) }
    }
    foreach ($name in $notFlaggedSamples) {
        if ((Test-NameMatchesAny -Name $name -Patterns $dependency) -or (Test-NameMatchesAny -Name $name -Patterns $build)) { $problems.Add("flagged: " + $name) }
    }
    Assert-True ($problems.Count -eq 0) ($problems -join "; ")
}

Test-Case "FR-810 Get-HarnessProposalFlagCode: the code by file name at any depth and any case; a backslash path works; empty is none" {
    Assert-Equal (Get-HarnessProposalFlagCode -Path "package.json") "dependency_file_changed" "package.json"
    Assert-Equal (Get-HarnessProposalFlagCode -Path "apps/web/Package.JSON") "dependency_file_changed" "nested, any case"
    Assert-Equal (Get-HarnessProposalFlagCode -Path ("apps" + [char]92 + "api" + [char]92 + "go.sum")) "dependency_file_changed" "backslashes"
    Assert-Equal (Get-HarnessProposalFlagCode -Path "src/vite.config.ts") "build_config_changed" "vite.config.ts"
    Assert-Equal (Get-HarnessProposalFlagCode -Path "docker/Dockerfile") "build_config_changed" "Dockerfile"
    Assert-True ($null -eq (Get-HarnessProposalFlagCode -Path "src/package/index.js")) "a folder named like a manifest is not a flag"
    Assert-True ($null -eq (Get-HarnessProposalFlagCode -Path "src/app.js")) "app.js"
    Assert-True ($null -eq (Get-HarnessProposalFlagCode -Path "")) "empty"
}

# ---------------------------------------------------------------------------
Write-Host "=== FR-807 the secret formats (A-802) and the repository (AC-805 static part) ===" -ForegroundColor Cyan
# ---------------------------------------------------------------------------

# The Phase 8 package C formats (A-802). XR-04: a later edit may add one, never drop one.
$pinSecretFormatIds = @('pem-private-key', 'aws-access-key-id', 'github-token', 'github-fine-grained-pat', 'gitlab-access-token',
    'stripe-secret-key', 'stripe-webhook-secret', 'anthropic-admin-key', 'slack-token',
    'anthropic-api-key', 'openai-project-key', 'openai-service-account-key', 'openai-admin-key')

# "<path> line <n> <id>" of every match of every format in a text (never the text itself).
function Get-SecretHits {
    param([string]$Text, [string]$Label)
    $hits = New-Object 'System.Collections.Generic.List[string]'
    foreach ($format in @(Get-HarnessFilePolicySecretFormats)) {
        foreach ($match in [regex]::Matches($Text, [string]$format.pattern)) {
            $hits.Add($Label + " line " + $Text.Substring(0, $match.Index).Split([char]10).Count + " " + $format.id)
        }
    }
    return @($hits)
}

Test-Case "FR-807 the secret formats: distinct kebab-case ids, each pattern a case-sensitive .NET regex, each call a new array; every A-802 format is still listed (pin)" {
    $formats = @(Get-HarnessFilePolicySecretFormats)
    Assert-True ($formats.Count -gt 0) "no format"
    $seen = @{}
    foreach ($format in $formats) {
        Assert-True ($format -is [hashtable]) "a format is not a hashtable"
        Assert-Equal ((@($format.Keys) | Sort-Object) -join ",") "id,pattern" "keys of a format"
        $id = [string]$format.id
        Assert-True ($id -cmatch '\A[a-z0-9]+(?:-[a-z0-9]+)*\z') ("id not kebab-case: " + $id)
        Assert-True (-not $seen.ContainsKey($id)) ("id twice: " + $id)
        $seen[$id] = $true
        [void](New-Object System.Text.RegularExpressions.Regex([string]$format.pattern))
        Assert-True (-not ([string]$format.pattern).Contains("(?i")) ("case-insensitive pattern: " + $id)
    }
    $first = Get-HarnessFilePolicySecretFormats
    $first[0].pattern = "changed-by-a-caller"
    Assert-True ((@(Get-HarnessFilePolicySecretFormats))[0].pattern -cne "changed-by-a-caller") "the formats are shared between calls"
    $missing = @(Get-Missing -Required $pinSecretFormatIds -Actual @($formats | ForEach-Object { [string]$_.id }))
    Assert-True ($missing.Count -eq 0) ("formats dropped: " + ($missing -join " "))
}

Test-Case "AC-805 every format has a runtime fake value (tests\lib\secret-fixtures.ps1) that matches it alone at its line; the look-alike text matches none" {
    $ids = @(@(Get-HarnessFilePolicySecretFormats) | ForEach-Object { [string]$_.id })
    Assert-Equal (@(Get-FakeSecretFormatIds) -join ",") ($ids -join ",") "fixture ids"
    foreach ($id in $ids) {
        $fixture = New-FakeSecretFixture -Id $id
        Assert-Equal ((Get-SecretHits -Text $fixture.Text -Label "f") -join ";") ("f line " + $fixture.LineNumber + " " + $id) ($id + ": hits")
    }
    Assert-Equal ((Get-SecretHits -Text (New-FakeSecretLookAlikeText) -Label "look-alike") -join ";") "" "look-alike hits"
}

Test-Case "AC-805 owner decision 2026-12-10: the EC, DSA and PGP private-key headers are caught by pem-private-key at their line; a PUBLIC KEY and a PGP PUBLIC KEY BLOCK header are not" {
    foreach ($variant in @(Get-FakePemVariants)) {
        $fixture = New-FakeSecretFixture -Id "pem-private-key" -Variant $variant
        Assert-Equal ((Get-SecretHits -Text $fixture.Text -Label "f") -join ";") ("f line " + $fixture.LineNumber + " pem-private-key") ($variant + ": hits")
    }
    $dashes = "-" * 5
    foreach ($header in @(($dashes + "BEGIN " + "PUBLIC" + " KEY" + $dashes), ($dashes + "BEGIN " + "EC " + "PUBLIC" + " KEY" + $dashes), ($dashes + "BEGIN " + "PGP " + "PUBLIC" + " KEY BLOCK" + $dashes), ($dashes + "BEGIN " + "PGP " + "MESSAGE" + $dashes))) {
        Assert-Equal ((Get-SecretHits -Text ($header + "`n") -Label "n") -join ";") "" "a non-private header matched"
    }
    Assert-Equal @(New-FakeSecretFixture -Id "pem-private-key" -Variant "RSA").Count 1 "default variant still builds"
}

Test-Case "AC-805 static: no committed file of the repository holds a full match of any secret format" {
    $repositoryRoot = Split-Path -Parent $scriptsDirectory
    # The committed files (git ls-files, read-only); without git, the four committed folders.
    $files = $null
    if (Get-Command git -ErrorAction SilentlyContinue) {
        $previous = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try { $listed = & git -C $repositoryRoot --no-optional-locks ls-files -z --cached 2>$null; $gitExit = $LASTEXITCODE }
        finally { $ErrorActionPreference = $previous }
        if ($gitExit -eq 0) {
            $files = @(($listed -join '') -split "`0" | Where-Object { $_ } | ForEach-Object { Join-Path $repositoryRoot $_ } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
        }
    }
    if ($null -eq $files) {
        $files = @()
        foreach ($folder in @("scripts", "tests", "docs", "specs")) {
            $directory = Join-Path $repositoryRoot $folder
            if (Test-Path -LiteralPath $directory) { $files += @(Get-ChildItem -LiteralPath $directory -File -Recurse | ForEach-Object { $_.FullName }) }
        }
    }
    Assert-True ($files.Count -gt 0) "no file listed"
    $hits = New-Object 'System.Collections.Generic.List[string]'
    foreach ($file in $files) {
        foreach ($hit in @(Get-SecretHits -Text ([System.IO.File]::ReadAllText($file)) -Label $file.Substring($repositoryRoot.Length + 1))) { $hits.Add($hit) }
    }
    Assert-True ($hits.Count -eq 0) ("full matches: " + ($hits -join "; "))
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

    # -----------------------------------------------------------------------
    # AC-805: a second target with one file per secret format (a fake value built at run
    # time) and one look-alike file, through 'context -Include'.
    # -----------------------------------------------------------------------

    $secretTarget = Join-Path $tempRoot "secret-target"
    $secretFixtures = @(Get-FakeSecretFormatIds | ForEach-Object { New-FakeSecretFixture -Id $_ })
    foreach ($fixture in $secretFixtures) {
        $full = Join-Path $secretTarget ("src\secret-" + $fixture.Id + ".js")
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($full))
        [System.IO.File]::WriteAllText($full, $fixture.Text, $utf8)
    }
    $pemVariantFixtures = @(Get-FakePemVariants | ForEach-Object { New-FakeSecretFixture -Id "pem-private-key" -Variant $_ })
    $variantIndex = 0
    foreach ($fixture in $pemVariantFixtures) {
        [System.IO.File]::WriteAllText((Join-Path $secretTarget ("src\secret-pem-" + @(Get-FakePemVariants)[$variantIndex].ToLowerInvariant() + ".js")), $fixture.Text, $utf8)
        $variantIndex++
    }
    $lookAlikeText = New-FakeSecretLookAlikeText
    [System.IO.File]::WriteAllText((Join-Path $secretTarget "src\lookalike.js"), $lookAlikeText, $utf8)
    $logsDirectory = Join-Path $harnessRoot "logs"

    # One command in process with every output stream captured (the console text).
    function Invoke-CliConsole {
        param([string]$Command, [hashtable]$Options)
        $result = @{}
        $all = @(Invoke-HarnessCli -Command $Command -Options $Options -Result $result *>&1)
        $console = @($all | ForEach-Object { if ($_ -is [System.Management.Automation.InformationRecord]) { [string]$_.MessageData } else { [string]$_ } })
        $lines = @($all | Where-Object { $_ -is [string] } | ForEach-Object { [string]$_ })
        $run = [pscustomobject]@{ ExitCode = $result.exitCode; Lines = $lines; Console = ($console -join "`n"); RunPath = $null; Manifest = $null; ManifestText = "" }
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].StartsWith("MANIFEST: ", [System.StringComparison]::Ordinal)) {
            $manifestPath = $lines[$lines.Count - 1].Substring(10)
            $run.RunPath = [System.IO.Path]::GetDirectoryName($manifestPath)
            $run.ManifestText = [System.IO.File]::ReadAllText($manifestPath)
            $run.Manifest = $run.ManifestText | ConvertFrom-Json
        }
        return $run
    }

    # The canary search of AC-805: the console, the manifest, every file of runs\<id>\ and
    # every file of logs\ hold none of the fixture's canaries (the value, its line).
    function Assert-NoCanary {
        param($Run, $Fixture)
        $places = New-Object 'System.Collections.Generic.List[object]'
        $places.Add(@("console", $Run.Console))
        $places.Add(@("manifest", $Run.ManifestText))
        foreach ($directory in @($Run.RunPath, $logsDirectory)) {
            if ([string]::IsNullOrEmpty($directory) -or -not [System.IO.Directory]::Exists($directory)) { continue }
            foreach ($file in @(Get-ChildItem -LiteralPath $directory -Recurse -Force -File)) { $places.Add(@($file.FullName, [System.IO.File]::ReadAllText($file.FullName))) }
        }
        foreach ($place in $places) {
            $i = 0
            foreach ($canary in @($Fixture.Canaries)) {
                $i++
                Assert-True (-not ([string]$place[1]).Contains([string]$canary)) ($Fixture.Id + ": canary " + $i + " found in " + $place[0])
            }
        }
    }

    function Assert-SecretRefused {
        param($Run, $Fixture, [string]$Relative)
        $what = $Fixture.Id
        Assert-Equal $Run.ExitCode 2 ($what + ": exit code")
        $expected = "secret_detected: " + $Relative + " line " + $Fixture.LineNumber + " matches the secret format '" + $Fixture.Id + "'"
        $errors = @($Run.Lines | Where-Object { $_.StartsWith("ERROR: ", [System.StringComparison]::Ordinal) })
        Assert-Equal $errors.Count 1 ($what + ": ERROR lines")
        Assert-True ($errors[0].StartsWith("ERROR: context_invalid: " + $expected, [System.StringComparison]::Ordinal)) ($what + ": ERROR line '" + $errors[0] + "'")
        Assert-Equal $Run.Manifest.error.category "context_invalid" ($what + ": manifest error category")
        Assert-True (([string]$Run.Manifest.error.message).StartsWith($expected, [System.StringComparison]::Ordinal)) ($what + ": manifest error message")
        $stage = @($Run.Manifest.stages | Where-Object { $_.id -ceq "context" })
        Assert-Equal $stage[0].status "failed" ($what + ": context stage status")
        Assert-True (-not [System.IO.File]::Exists((Join-Path $Run.RunPath "inputs\context.txt"))) ($what + ": a context.txt was written")
    }

    Test-Case "AC-805 context -Include (owner decision 2026-12-10): a file with an EC, a DSA or a PGP private-key header exits 2 context_invalid secret_detected with the path, line and the id pem-private-key; no canary in the console, manifest, runs\<id>\ or logs\" {
        $variants = @(Get-FakePemVariants)
        for ($i = 0; $i -lt $variants.Count; $i++) {
            $relative = "src/secret-pem-" + $variants[$i].ToLowerInvariant() + ".js"
            $run = Invoke-CliConsole "context" @{ TargetPath = $secretTarget; Include = $relative }
            Assert-SecretRefused $run $pemVariantFixtures[$i] $relative
            Assert-NoCanary $run $pemVariantFixtures[$i]
        }
    }

    Test-Case "AC-805 context -Include: a file with a fake value of each format exits 2 context_invalid secret_detected with the path, line and format id; no canary in the console, manifest, runs\<id>\ or logs\" {
        foreach ($fixture in $secretFixtures) {
            $relative = "src/secret-" + $fixture.Id + ".js"
            $run = Invoke-CliConsole "context" @{ TargetPath = $secretTarget; Include = $relative }
            Assert-SecretRefused $run $fixture $relative
            Assert-NoCanary $run $fixture
        }
    }

    Test-Case "AC-805 context -Include: a clean file first does not hide a secret in the next file" {
        $fixture = $secretFixtures[2]
        $relative = "src/secret-" + $fixture.Id + ".js"
        $run = Invoke-CliConsole "context" @{ TargetPath = $secretTarget; Include = ("src/lookalike.js," + $relative) }
        Assert-SecretRefused $run $fixture $relative
        Assert-NoCanary $run $fixture
    }

    Test-Case "AC-805 context -Include: the look-alike file (prefixes without the full format) passes" {
        $run = Invoke-CliConsole "context" @{ TargetPath = $secretTarget; Include = "src/lookalike.js" }
        Assert-Equal $run.ExitCode 0 ("look-alike exit code (" + ($run.Lines -join " | ") + ")")
        $context = [System.IO.File]::ReadAllText((Join-Path $run.RunPath "inputs\context.txt"), $utf8)
        Assert-True ($context.Contains($lookAlikeText.TrimEnd())) "the look-alike text is in context.txt"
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
