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
#   Get-HarnessFilePolicySecretFormats           FR-807 secret formats { id, pattern } searched
#                                                in the text of each context file
#   Get-HarnessFilePolicyDependencyPatterns      FR-810 regexes on the file name: dependency manifests and
#                                                lock files (a proposal path that matches is flagged)
#   Get-HarnessFilePolicyBuildConfigPatterns     FR-810 regexes on the file name: build and test configuration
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

# Phase 8 FR-810 (D-808): generic file names that a proposal is flagged for, never refused
# for. A proposed file whose name matches the first list gets the warning
# dependency_file_changed, the second build_config_changed. The lists are regexes on the
# file name (the last path segment), anchored, any case; a name with a wildcard in the
# spec (requirements*.txt, docker-compose*.yml, jest.config.*) is written as a regex.
function Get-HarnessFilePolicyDependencyPatterns {
    return @(
        '(?i)^package\.json$', '(?i)^package-lock\.json$', '(?i)^pnpm-lock\.yaml$', '(?i)^yarn\.lock$',
        '(?i)^requirements.*\.txt$', '(?i)^pyproject\.toml$', '(?i)^poetry\.lock$',
        '(?i)^Pipfile$', '(?i)^Pipfile\.lock$', '(?i)^composer\.json$', '(?i)^composer\.lock$',
        '(?i)^Gemfile$', '(?i)^Gemfile\.lock$', '(?i)^go\.mod$', '(?i)^go\.sum$',
        '(?i)^Cargo\.toml$', '(?i)^Cargo\.lock$'
    )
}

function Get-HarnessFilePolicyBuildConfigPatterns {
    return @(
        '(?i)^Makefile$', '(?i)^Dockerfile$', '(?i)^docker-compose.*\.yml$', '(?i)^conftest\.py$',
        '(?i)^pytest\.ini$', '(?i)^setup\.cfg$', '(?i)^tox\.ini$', '(?i)^jest\.config\..+$',
        '(?i)^vitest\.config\..+$', '(?i)^vite\.config\..+$', '(?i)^webpack\.config\..+$'
    )
}

function Get-HarnessFilePolicyProtectedFirstSegments {
    return @(".claude", ".github", ".vscode", ".devcontainer", ".husky")
}

function Get-HarnessFilePolicyProtectedNames {
    return @("CLAUDE.md", "CLAUDE.local.md", "AGENTS.md", ".mcp.json", ".gitattributes", ".gitmodules")
}

# Phase 8 FR-807 (A-802, D-806): the high-confidence secret formats that the context stage
# searches in the text of every selected file, before any model call. A match refuses the
# run (context_invalid, secret_detected); the message names the file, the line and the
# id, never the text. Each pattern is the provider's documented prefix (or PEM label)
# followed by a minimum run of the token's characters, so a bare prefix in prose or code
# does not match. Case-sensitive. Generic patterns (a "password =" assignment) are not
# searched (FR-807 item 4). The sources and the date read are in
# docs\audits\2026-12-09-phase8-c.md.
#
#   id        stable name, shown in the refusal
#   pattern   .NET regex, searched in the whole text of the file
function Get-HarnessFilePolicySecretFormats {
    return @(
        # RFC 7468 sections 10 and 11; OpenSSL PEM_read_bio_PrivateKey(3); OpenSSH sshkey.c.
        # Owner decision 2026-12-10: also the EC and DSA headers (the traditional OpenSSL
        # forms) and the PGP private key block (RFC 4880 section 6.2, RFC 9580).
        @{ id = 'pem-private-key'; pattern = '-----BEGIN (?:(?:(?:RSA|DSA|EC|OPENSSH|ENCRYPTED) )?PRIVATE KEY|PGP PRIVATE KEY BLOCK)-----' },
        # AWS IAM unique ID prefixes AKIA (access key) and ASIA (temporary access key).
        @{ id = 'aws-access-key-id'; pattern = '(?<![A-Z0-9])(?:AKIA|ASIA)[A-Z0-9]{16}(?![A-Z0-9])' },
        # GitHub token formats: ghp_, gho_, ghu_, ghs_, ghr_ and github_pat_.
        @{ id = 'github-token'; pattern = '(?<![A-Za-z0-9_])gh[pousr]_[A-Za-z0-9]{36}' },
        @{ id = 'github-fine-grained-pat'; pattern = '(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{36}' },
        # GitLab token prefixes: glpat- (personal, project, group access tokens).
        @{ id = 'gitlab-access-token'; pattern = '(?<![A-Za-z0-9_-])glpat-[A-Za-z0-9_-]{20}' },
        # Stripe API keys: sk_ secret and rk_ restricted keys, live and test mode (a test
        # key is still a credential); whsec_ webhook signing secrets.
        @{ id = 'stripe-secret-key'; pattern = '(?<![A-Za-z0-9_])[rs]k_(?:live|test)_[A-Za-z0-9]{20}' },
        @{ id = 'stripe-webhook-secret'; pattern = '(?<![A-Za-z0-9_])whsec_[A-Za-z0-9+/]{24}' },
        # Anthropic Admin API keys (sk-ant-admin...).
        @{ id = 'anthropic-admin-key'; pattern = '(?<![A-Za-z0-9_-])sk-ant-admin[A-Za-z0-9_-]{20}' },
        # Owner decision O-C1 (2026-12-09), observed form, not documented: the providers
        # document no shape for these keys. Anthropic API keys (sk-ant-api, two digits, a
        # dash); OpenAI project (sk-proj-), service account (sk-svcacct-) and admin
        # (sk-admin-) keys. A bare sk- prefix is not searched: too many false positives.
        @{ id = 'anthropic-api-key'; pattern = '(?<![A-Za-z0-9_-])sk-ant-api[0-9]{2}-[A-Za-z0-9_-]{20}' },
        @{ id = 'openai-project-key'; pattern = '(?<![A-Za-z0-9_-])sk-proj-[A-Za-z0-9_-]{20}' },
        @{ id = 'openai-service-account-key'; pattern = '(?<![A-Za-z0-9_-])sk-svcacct-[A-Za-z0-9_-]{20}' },
        @{ id = 'openai-admin-key'; pattern = '(?<![A-Za-z0-9_-])sk-admin-[A-Za-z0-9_-]{20}' },
        # Slack bot (xoxb-), user (xoxp-) and app-level (xapp-) tokens.
        @{ id = 'slack-token'; pattern = '(?<![A-Za-z0-9_-])x(?:oxb|oxp|app)-[A-Za-z0-9-]{20}' }
    )
}
