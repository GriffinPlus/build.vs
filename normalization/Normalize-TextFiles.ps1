<#
.SYNOPSIS
    Converts all text files of a Git repository to UTF-8 without BOM and LF line endings.

.DESCRIPTION
    Processes every file tracked by Git that Git treats as text. Files marked as binary or -text in .gitattributes
    are skipped. The rules match the shared .editorconfig of build.vs:

      - Encoding:    UTF-8 without BOM; PowerShell files (.ps1, .psm1, .psd1) get a BOM.
      - Line ending: LF; batch files (.bat, .cmd) keep their line endings (Git checks them out as CRLF).

    Files that are not valid UTF-8 are read as Windows-1252 and transcoded to UTF-8. A file that is valid in neither
    encoding (bytes undefined in Windows-1252, or a UTF-8 BOM followed by invalid UTF-8) is left unchanged and
    reported. Carriage returns that are not part of a CRLF pair are kept and reported.

    The script only rewrites files whose bytes change. Run it on a clean working tree (apart from the new
    .gitattributes / .editorconfig) so that Verify-Normalization.ps1 can tell its changes apart from others.

.PARAMETER RepoPath
    Root directory of the Git repository (or any directory inside it; only files below it are processed).

.PARAMETER ExcludeRegex
    Regular expressions matched against the repository-relative path (forward slashes); matching files are not touched.

.PARAMETER KeepBomRegex
    Regular expressions matched against the repository-relative path (forward slashes); matching files keep their
    current BOM state (a BOM is neither removed nor added), but their line endings are still converted. Use it only
    for files that need their BOM, e.g. files written by external tools that expect it. The expressions are matched
    case-insensitively anywhere in the path, so anchor them narrowly (e.g. '\.tmc$'). Every file whose BOM is kept
    this way is reported, so check that list for files matched by mistake.

.EXAMPLE
    pwsh -NoProfile -Command '& .\build.vs\normalization\Normalize-TextFiles.ps1 -RepoPath . -WhatIf'

    Lists the files that would change, without writing anything.

.EXAMPLE
    pwsh -NoProfile -Command '& .\build.vs\normalization\Normalize-TextFiles.ps1 -RepoPath . -KeepBomRegex @("\.(tsproj|tmc)$")'

    Array parameters only work with -Command; pwsh -File passes them as a single string.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)] [string] $RepoPath,
    [string[]] $ExcludeRegex = @(),
    [string[]] $KeepBomRegex = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$PowerShellFiles = '\.(ps1|psm1|psd1)$'
$BatchFiles = '\.(bat|cmd)$'
$StrictUtf8 = New-Object System.Text.UTF8Encoding($false, $true)

# Runs git and returns its raw standard output. Reading the bytes avoids the console code page, which would garble
# non-ASCII paths, and avoids any line ending conversion of the output.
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

$stats = [ordered]@{ Changed = 0; BomRemoved = 0; BomAdded = 0; BomKept = 0; EolConverted = 0; Transcoded = 0; Excluded = 0 }
$report = New-Object System.Collections.Generic.List[string]

Push-Location -LiteralPath $RepoPath
try {
    # -z: NUL-separated records with unquoted UTF-8 paths. Each record is "i/<eol> w/<eol> attr/<attributes><TAB><path>".
    $output = [System.Text.Encoding]::UTF8.GetString((Invoke-GitBytes 'ls-files --eol -z'))
    foreach ($record in $output.Split([char]0, [System.StringSplitOptions]::RemoveEmptyEntries)) {
        $info, $path = $record -split "`t", 2
        $index, $worktree, $attributes = $info -split '\s+', 3
        # Binary content ("-text") or attributes that disable text handling: never touch.
        if ($index -match '-text' -or $worktree -match '-text' -or $attributes -match '-text|binary') {
            continue
        }
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            continue
        }
        if ($ExcludeRegex | Where-Object { $path -match $_ }) {
            $stats.Excluded++
            continue
        }

        $fullPath = (Resolve-Path -LiteralPath $path).Path
        $bytes = [System.IO.File]::ReadAllBytes($fullPath)
        $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        $offset = if ($hasBom) { 3 } else { 0 }
        $transcoded = $false
        try {
            $text = $StrictUtf8.GetString($bytes, $offset, $bytes.Length - $offset)
        }
        catch [System.Text.DecoderFallbackException] {
            # Bytes 0x81, 0x8D, 0x8F, 0x90 and 0x9D are undefined in Windows-1252, so such a file is not ANSI either.
            if ($hasBom -or ($bytes | Where-Object { $_ -in 0x81, 0x8D, 0x8F, 0x90, 0x9D })) {
                $report.Add("Neither UTF-8 nor Windows-1252, left unchanged: $path")
                continue
            }
            $text = [System.Text.Encoding]::GetEncoding(1252).GetString($bytes)
            $transcoded = $true
        }

        $newText = $text
        if ($path -notmatch $BatchFiles) {
            $newText = $text.Replace("`r`n", "`n")
            if ($newText.Contains("`r")) {
                $report.Add("Lone CR kept: $path")
            }
        }
        $wantBom = $path -match $PowerShellFiles
        if ($KeepBomRegex | Where-Object { $path -match $_ }) {
            if ($hasBom -and -not $wantBom) {
                $stats.BomKept++
                $report.Add("BOM kept by KeepBomRegex: $path")
            }
            $wantBom = $hasBom
        }

        if (-not $transcoded -and $newText -ceq $text -and $wantBom -eq $hasBom) {
            continue
        }

        if ($PSCmdlet.ShouldProcess($path, 'Normalize encoding and line endings')) {
            [System.IO.File]::WriteAllText($fullPath, $newText, (New-Object System.Text.UTF8Encoding($wantBom)))
        }
        $stats.Changed++
        if ($hasBom -and -not $wantBom) { $stats.BomRemoved++ }
        if (-not $hasBom -and $wantBom) { $stats.BomAdded++ }
        if (-not ($newText -ceq $text)) { $stats.EolConverted++ }
        if ($transcoded) {
            $stats.Transcoded++
            $report.Add("Transcoded from Windows-1252: $path")
        }
    }
}
finally {
    Pop-Location
}

$stats.GetEnumerator() | ForEach-Object { '{0,-13} {1}' -f $_.Key, $_.Value }
$report | ForEach-Object { $_ }
