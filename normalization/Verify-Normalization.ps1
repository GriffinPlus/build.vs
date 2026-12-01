<#
.SYNOPSIS
    Verifies that the uncommitted changes of a repository differ from HEAD only in BOM and line endings.

.DESCRIPTION
    Compares every file that differs from HEAD with its committed version. Both sides are canonicalized (BOM removed,
    CRLF replaced by LF, Windows-1252 content decoded) before the comparison, so a file that only differs in encoding
    or line endings counts as "only BOM/EOL differences".

    Every other file is listed under "Other differences". After running Normalize-TextFiles.ps1 this list must contain
    only the files you changed on purpose (.gitattributes, .editorconfig, code fixes); anything else means the content
    of a file was altered and must be investigated before committing.

.PARAMETER RepoPath
    Root directory of the Git repository.

.PARAMETER IgnorePaths
    Repository-relative paths (forward slashes) that are expected to differ and are not listed.

.EXAMPLE
    pwsh -NoProfile -Command '& .\build.vs\normalization\Verify-Normalization.ps1 -RepoPath . -IgnorePaths @(".gitattributes")'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)] [string] $RepoPath,
    [string[]] $IgnorePaths = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Runs git and returns its raw standard output. Reading the bytes avoids the console code page, which would garble
# non-ASCII paths, and avoids any conversion of blob content.
function Invoke-GitBytes([string] $Arguments) {
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo('git', $Arguments)
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $process = [System.Diagnostics.Process]::Start($startInfo)
    $buffer = New-Object System.IO.MemoryStream
    $process.StandardOutput.BaseStream.CopyTo($buffer)
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) {
        throw "git $Arguments failed with exit code $($process.ExitCode)."
    }
    return , $buffer.ToArray()
}

function Get-CanonicalText([byte[]] $Bytes) {
    $hasBom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
    $offset = if ($hasBom) { 3 } else { 0 }
    try {
        $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($Bytes, $offset, $Bytes.Length - $offset)
    }
    catch [System.Text.DecoderFallbackException] {
        $text = [System.Text.Encoding]::GetEncoding(1252).GetString($Bytes)
    }
    return $text.Replace("`r`n", "`n")
}

Push-Location -LiteralPath $RepoPath
try {
    # Submodules are no files; their content is verified in their own repository.
    $output = [System.Text.Encoding]::UTF8.GetString((Invoke-GitBytes 'diff --name-only -z --ignore-submodules HEAD'))
    $identical = 0
    $differences = New-Object System.Collections.Generic.List[string]
    foreach ($path in $output.Split([char]0, [System.StringSplitOptions]::RemoveEmptyEntries)) {
        if ($IgnorePaths -contains $path) {
            continue
        }
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            $differences.Add("Missing: $path")
            continue
        }
        # Raw blob bytes from HEAD, without any EOL conversion.
        $old = Get-CanonicalText (Invoke-GitBytes "cat-file blob ""HEAD:$path""")
        $new = Get-CanonicalText ([System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $path).Path))
        if ($old -ceq $new) {
            $identical++
        }
        else {
            $differences.Add("Content differs: $path")
        }
    }
    "Only BOM/EOL differences: $identical"
    "Other differences: $($differences.Count)"
    $differences | ForEach-Object { "  $_" }
}
finally {
    Pop-Location
}
