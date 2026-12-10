# Fake values of the FR-807 secret formats (Phase 8 package C, AC-805), for the suites
# test-file-policy.ps1 and test-harness-develop.ps1.
#
# Every value is built at run time: each prefix is split into two literals and the rest
# is random, so no committed file of the repository holds a full match of any format
# (test-file-policy.ps1 checks it). GitHub push protection and secret scanners would
# otherwise block the owner's push or flag the repository. Never write a whole fake
# value here, in a fixture or in a report.
#
#   New-FakeSecretFixture -Id <format id>   { Id, Text, LineNumber, Canaries[] }: the text
#                                           of a .js file whose line LineNumber holds a
#                                           fake value of the format; Canaries are the
#                                           value and the whole line (and for PEM the
#                                           body line), which no output may contain
#   New-FakeSecretFixture -Id pem-private-key -Variant <RSA|EC|DSA|PGP>   the PEM header variant
#   Get-FakePemVariants                     the variants besides the default RSA one
#   Get-FakeSecretFormatIds                 the ids this file can build, in order
#   New-FakeSecretLookAlikeText             a .js text of near misses: each documented
#                                           prefix without the full format, and a PEM
#                                           public-key header; it must pass the scan
#
# PowerShell 5.1, ASCII only.

$script:FakeSecretRandom = New-Object System.Random

function Get-FakeSecretRandomText {
    param([string]$Alphabet, [int]$Length)
    $builder = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $Length; $i++) { [void]$builder.Append($Alphabet[$script:FakeSecretRandom.Next($Alphabet.Length)]) }
    return $builder.ToString()
}

$script:FakeSecretUpper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'
$script:FakeSecretAlnum = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
$script:FakeSecretDigits = '0123456789'

function Get-FakeSecretFormatIds {
    return @('pem-private-key', 'aws-access-key-id', 'github-token', 'github-fine-grained-pat', 'gitlab-access-token',
        'stripe-secret-key', 'stripe-webhook-secret', 'anthropic-admin-key', 'anthropic-api-key', 'openai-project-key',
        'openai-service-account-key', 'openai-admin-key', 'slack-token')
}

# The header variants of the pem-private-key format besides the default RSA one: the EC and
# DSA PEM headers and the PGP private key block (owner decision 2026-12-10).
function Get-FakePemVariants {
    return @('EC', 'DSA', 'PGP')
}

function New-FakeSecretFixture {
    param([Parameter(Mandatory = $true)][string]$Id, [string]$Variant = 'RSA')

    $alnum = $script:FakeSecretAlnum
    $dashes = '-' * 5
    $marker = 'canary' + (Get-FakeSecretRandomText -Alphabet $script:FakeSecretDigits -Length 8)
    $extra = @()
    switch ($Id) {
        'pem-private-key' {
            if (@('RSA', 'EC', 'DSA', 'PGP') -cnotcontains $Variant) { throw "New-FakeSecretFixture: unknown PEM variant '$Variant'" }
            $label = $Variant + ' ' + 'PRIVATE' + ' KEY'
            if ($Variant -ceq 'PGP') { $label = $label + ' BLOCK' }
            $value = $dashes + 'BEGIN ' + $label + $dashes
            $line = $value
            $body = 'MII' + (Get-FakeSecretRandomText -Alphabet $alnum -Length 61)
            $extra = @($body)
            $lines = @(('// fixture ' + $marker), 'export const pem = `', $line, $body, ($dashes + 'END ' + $label + $dashes), '`;')
            return [pscustomobject]@{ Id = $Id; Text = (($lines -join "`r`n") + "`r`n"); LineNumber = 3; Canaries = @($value, $body) }
        }
        'aws-access-key-id' { $value = 'AK' + 'IA' + (Get-FakeSecretRandomText -Alphabet $script:FakeSecretUpper -Length 16) }
        'github-token' { $value = 'gh' + 'p_' + (Get-FakeSecretRandomText -Alphabet $alnum -Length 36) }
        'github-fine-grained-pat' { $value = 'github' + '_pat_' + (Get-FakeSecretRandomText -Alphabet $alnum -Length 22) + '_' + (Get-FakeSecretRandomText -Alphabet $alnum -Length 59) }
        'gitlab-access-token' { $value = 'gl' + 'pat-' + (Get-FakeSecretRandomText -Alphabet ($alnum + '_-') -Length 20) }
        'stripe-secret-key' { $value = 'sk' + '_live_' + (Get-FakeSecretRandomText -Alphabet $alnum -Length 24) }
        'stripe-webhook-secret' { $value = 'wh' + 'sec_' + (Get-FakeSecretRandomText -Alphabet $alnum -Length 32) }
        'anthropic-admin-key' { $value = 'sk-ant-' + 'admin01-' + (Get-FakeSecretRandomText -Alphabet ($alnum + '_-') -Length 40) }
        'anthropic-api-key' { $value = 'sk-ant-' + 'api03-' + (Get-FakeSecretRandomText -Alphabet ($alnum + '_-') -Length 40) }
        'openai-project-key' { $value = 'sk-' + 'proj-' + (Get-FakeSecretRandomText -Alphabet ($alnum + '_-') -Length 48) }
        'openai-service-account-key' { $value = 'sk-' + 'svcacct-' + (Get-FakeSecretRandomText -Alphabet ($alnum + '_-') -Length 48) }
        'openai-admin-key' { $value = 'sk-' + 'admin-' + (Get-FakeSecretRandomText -Alphabet ($alnum + '_-') -Length 48) }
        'slack-token' { $value = 'xo' + 'xb-' + (Get-FakeSecretRandomText -Alphabet $script:FakeSecretDigits -Length 12) + '-' + (Get-FakeSecretRandomText -Alphabet $script:FakeSecretDigits -Length 12) + '-' + (Get-FakeSecretRandomText -Alphabet $alnum -Length 24) }
        default { throw "New-FakeSecretFixture: unknown format id '$Id'" }
    }
    $line = 'export const setting = "' + $value + '"; // ' + $marker
    $lines = @(('// fixture ' + $marker), 'export const region = "region-1";', 'export const mode = "test";', $line, 'export default setting;')
    return [pscustomobject]@{ Id = $Id; Text = (($lines -join "`r`n") + "`r`n"); LineNumber = 4; Canaries = @($value, $line) + $extra }
}

function New-FakeSecretLookAlikeText {
    $dashes = '-' * 5
    $nearMisses = @(
        ($dashes + 'BEGIN ' + 'PUBLIC' + ' KEY' + $dashes),
        ($dashes + 'BEGIN ' + 'PGP ' + 'PUBLIC' + ' KEY BLOCK' + $dashes),
        ('BEGIN ' + 'PRIVATE' + ' KEY'),
        ('AK' + 'IA' + 'abcdefghijklmnop'),
        ('AK' + 'IA' + 'SHORT12'),
        ('gh' + 'p_' + 'short'),
        ('github' + '_pat_' + 'short'),
        ('gl' + 'pat-' + 'short'),
        ('sk' + '_live_' + 'short'),
        ('pk' + '_live_' + (Get-FakeSecretRandomText -Alphabet $script:FakeSecretAlnum -Length 24)),
        ('wh' + 'sec_' + 'short'),
        ('sk-ant-' + 'admin'),
        ('sk-ant-' + 'api03-' + 'short'),
        ('sk-' + 'proj-' + 'short'),
        ('sk-' + 'svcacct-' + 'short'),
        ('sk-' + 'admin-' + 'short'),
        ('sk-' + 'abcdefghijklmnopqrstuvwxyz0123456789'),
        ('xo' + 'xb-' + '123')
    )
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add('// Look-alike text: documented prefixes without the full format.')
    $i = 0
    foreach ($nearMiss in $nearMisses) { $i++; $lines.Add('export const nearMiss' + $i + ' = "' + $nearMiss + '";') }
    return (($lines -join "`r`n") + "`r`n")
}
