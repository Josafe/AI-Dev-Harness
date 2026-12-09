# Shared file policy (Phase 8 FR-804, XR-04).
#
# The one definition of the lists that decide which files of a target the harness may
# list, read or accept as a proposal path. Before Phase 8 each list was copied in
# scan-repository.ps1, build-context.ps1 and lib\proposal.ps1; those files now take
# them from here and hold no copy (test-file-policy.ps1 checks it).
#
# Dot-sourced by scan-repository.ps1 and build-context.ps1 (from their lib\ folder) and
# by lib\cli.ps1 before lib\proposal.ps1. Each function returns a new array, so a
# caller cannot change the lists of another caller.
#
#   Get-HarnessFilePolicyExcludedDirectories     directory names skipped at any depth, any case
#   Get-HarnessFilePolicySensitivePatterns       regexes on the file name; a match is never listed,
#                                                read or accepted
#   Get-HarnessFilePolicyAllowedExtensions       the text types the context and a proposal accept
#   Get-HarnessFilePolicyAllowedSpecialNames     file names accepted without an allowed extension
#   Get-HarnessFilePolicyProtectedFirstSegments  D-520 protected tooling paths: first segment
#   Get-HarnessFilePolicyProtectedNames          D-520 protected tooling paths: any segment
#
# XR-04: the policy may be extended but never weakened. test-file-policy.ps1 pins the
# Phase 8 minimum lists: removing an excluded directory, a sensitive pattern or a
# protected path fails it.
#
# Data and pure functions only (NFR-503 style): no file access, no process or job start,
# no Invoke-Expression, no script block creation, no dot-source or call operator.
# PowerShell 5.1, ASCII only.

function Get-HarnessFilePolicyExcludedDirectories {
    return @(
        ".git", "node_modules", "vendor", "dist", "build", "coverage", ".next", ".nuxt", ".output",
        ".venv", "venv", "__pycache__", "bin", "obj", "logs", ".aws", ".ssh", ".kube", ".azure",
        # Phase 8 FR-806 item 2 (D-805). Upload and personal-data folders (uploads, media,
        # storage) are not excluded by name: the same names hold source in other projects.
        ".svelte-kit", ".turbo", ".cache", ".parcel-cache", ".pytest_cache", ".mypy_cache", ".tox",
        ".terraform", "target"
    )
}

function Get-HarnessFilePolicySensitivePatterns {
    return @(
        '(?i)^\.env(?:$|\.)',
        '(?i).*\.(?:pem|key|p12|pfx|ppk)$',
        '(?i)^(?:id_rsa|id_ed25519)(?:\.|$)',
        '(?i).*\.(?:bak|backup|tmp|swp)$',
        '(?i)^(?:credentials|secrets)(?:\..*)?$',
        '(?i)^\.(?:npmrc|pypirc|netrc)$',
        # Phase 8 FR-806 item 1 (D-805). .env.example and .env.sample stay sensitive: they
        # match the first pattern (FR-806 item 3).
        '(?i)^wp-config\.php$',
        '(?i)^\.htpasswd$',
        '(?i).*\.(?:keystore|jks|p8)$',
        '(?i).*\.(?:tfvars|tfstate)$',
        '(?i)^service-account.*\.json$',
        '(?i).*\.(?:sqlite|sqlite3|db|dump)$'
    )
}

function Get-HarnessFilePolicyAllowedExtensions {
    return @(
        ".md", ".txt", ".json", ".yaml", ".yml", ".toml", ".xml",
        ".html", ".css", ".scss", ".js", ".jsx", ".ts", ".tsx",
        ".vue", ".php", ".py", ".ps1", ".sh", ".sql", ".go",
        ".rs", ".java", ".cs", ".c", ".cpp", ".h", ".hpp",
        ".rb", ".swift", ".kt", ".dart",
        # Phase 8 FR-805 (D-805). Lock and data files (.lock, .csv, .sqlite, .db) are not added.
        ".mjs", ".cjs", ".mts", ".cts", ".svelte", ".astro", ".htm",
        ".ejs", ".hbs", ".njk", ".jinja", ".j2", ".twig",
        ".graphql", ".gql", ".prisma", ".ini", ".cfg"
    )
}

function Get-HarnessFilePolicyAllowedSpecialNames {
    return @(".gitignore", "Dockerfile", "Makefile",
        # Phase 8 FR-805 (D-805).
        "Procfile", ".dockerignore", ".editorconfig", ".nvmrc", ".python-version")
}

function Get-HarnessFilePolicyProtectedFirstSegments {
    return @(".claude", ".github", ".vscode", ".devcontainer", ".husky")
}

function Get-HarnessFilePolicyProtectedNames {
    return @("CLAUDE.md", "CLAUDE.local.md", "AGENTS.md", ".mcp.json", ".gitattributes", ".gitmodules")
}
