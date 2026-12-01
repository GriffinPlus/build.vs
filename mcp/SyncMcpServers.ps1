<#
.SYNOPSIS
    Registers the pinned Roslyn CodeLens MCP server for the solution being built.

.DESCRIPTION
    Called by the SyncMcpServers target (McpServers.targets) on local builds, including design-time builds.
    Writes the server entry "roslyn-codelens" into two client configuration files:

      - <SolutionDir>\.vs\mcp.json   Visual Studio (key "servers")
      - <RepoRoot>\.mcp.json         VS Code and Copilot CLI (key "mcpServers")

    The server is started with --tools and the cleared tools and hint providers of the configuration, so it registers no
    other tool.

    Only the own entry is replaced; other servers in these files are kept. A file is only written when its content
    changes. Finally the stamp of this solution is written and the stamps of other solutions are deleted, so the target
    runs again when another solution of the repository is built.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)] [string] $ConfigPath,
    [Parameter(Mandatory = $true)] [string] $SolutionPath,
    [Parameter(Mandatory = $true)] [string] $VsConfigPath,
    [Parameter(Mandatory = $true)] [string] $RepoConfigPath,
    [Parameter(Mandatory = $true)] [string] $StampPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ServerName = 'roslyn-codelens'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
# Generated files use LF like all text files (.editorconfig); AppendLine() and [Environment]::NewLine would write CRLF.
$NewLine = "`n"

function Write-FileIfChanged([string] $Path, [string] $Content) {
    if ((Test-Path -LiteralPath $Path) -and ([System.IO.File]::ReadAllText($Path) -ceq $Content)) {
        return
    }

    $directory = [System.IO.Path]::GetDirectoryName($Path)
    [System.IO.Directory]::CreateDirectory($directory) | Out-Null

    # Write a temporary file and move it over the target, so a client never reads a half-written file.
    $temporary = "$Path.$PID.tmp"
    try {
        [System.IO.File]::WriteAllText($temporary, $Content, $Utf8NoBom)
        if (Test-Path -LiteralPath $Path) {
            # [NullString] passes a real null (no backup file); PowerShell would turn $null into an empty string.
            [System.IO.File]::Replace($temporary, $Path, [NullString]::Value)
        }
        else {
            [System.IO.File]::Move($temporary, $Path)
        }
    }
    finally {
        if (Test-Path -LiteralPath $temporary) {
            Remove-Item -LiteralPath $temporary -Force
        }
    }
}

function Format-Json([string] $Json) {
    # ConvertTo-Json of Windows PowerShell 5.1 aligns nested values far to the right. Re-indent its compressed output
    # with two spaces per level; characters inside strings, including escaped quotes, are copied unchanged.
    $builder = New-Object System.Text.StringBuilder
    $level = 0
    $isInString = $false
    for ($i = 0; $i -lt $Json.Length; $i++) {
        $character = $Json[$i]
        if ($isInString) {
            [void] $builder.Append($character)
            if ($character -eq '\') {
                $i++
                [void] $builder.Append($Json[$i])
            }
            elseif ($character -eq '"') {
                $isInString = $false
            }
            continue
        }

        switch ($character) {
            '"' {
                $isInString = $true
                [void] $builder.Append($character)
            }
            { $_ -eq '{' -or $_ -eq '[' } {
                $closing = if ($character -eq '{') { '}' } else { ']' }
                if ($i + 1 -lt $Json.Length -and $Json[$i + 1] -eq $closing) {
                    # Keep empty objects and arrays on one line.
                    [void] $builder.Append($character).Append($closing)
                    $i++
                }
                else {
                    $level++
                    [void] $builder.Append($character).Append($NewLine).Append('  ' * $level)
                }
            }
            { $_ -eq '}' -or $_ -eq ']' } {
                $level--
                [void] $builder.Append($NewLine).Append('  ' * $level).Append($character)
            }
            ',' {
                [void] $builder.Append($character).Append($NewLine).Append('  ' * $level)
            }
            ':' {
                [void] $builder.Append(': ')
            }
            default {
                [void] $builder.Append($character)
            }
        }
    }

    return $builder.ToString()
}

function Set-ServerEntry([string] $Path, [string] $SectionName, [object] $Entry) {
    $root = [pscustomobject]@{}
    if (Test-Path -LiteralPath $Path) {
        $text = [System.IO.File]::ReadAllText($Path)
        if ($text.Trim().Length -gt 0) {
            try {
                $root = $text | ConvertFrom-Json
            }
            catch {
                # The file may hold servers the developer added by hand; never replace it with only our entry.
                throw "'$Path' is not valid JSON, so the '$ServerName' entry was not written. Fix or delete the file. $($_.Exception.Message)"
            }
        }
    }

    if ($null -eq $root.PSObject.Properties[$SectionName]) {
        $root | Add-Member -NotePropertyName $SectionName -NotePropertyValue ([pscustomobject]@{})
    }

    $section = $root.$SectionName
    if ($null -ne $section.PSObject.Properties[$ServerName]) {
        $section.PSObject.Properties.Remove($ServerName)
    }
    $section | Add-Member -NotePropertyName $ServerName -NotePropertyValue $Entry

    $json = Format-Json ($root | ConvertTo-Json -Depth 20 -Compress)
    Write-FileIfChanged $Path ($json + $NewLine)
}

$config = [System.IO.File]::ReadAllText($ConfigPath) | ConvertFrom-Json

# The server rejects unknown tool names at startup, so a list that does not match the pinned version fails loudly.
$tools = (@($config.cleared) + @($config.hintProviders)) -join ','

# The property order is kept by ConvertTo-Json, which keeps the generated files readable and stable.
$entry = [ordered]@{
    type    = 'stdio'
    command = 'dnx'
    args    = @("$($config.package)@$($config.version)", '--yes', '--', $SolutionPath, '--tools', $tools)
}

# Projects build in parallel on several nodes, and all solutions of a repository share <RepoRoot>\.mcp.json. The mutex
# serializes the read-merge-write cycles, so no node overwrites the entries another node has just merged.
$mutex = New-Object System.Threading.Mutex($false, 'Local\BuildVs.SyncMcpServers')
$isOwned = $false
try {
    try {
        $isOwned = $mutex.WaitOne([TimeSpan]::FromSeconds(60))
    }
    catch [System.Threading.AbandonedMutexException] {
        # A previous build was killed while holding the mutex. The mutex is ours now, and the files are intact because
        # they are only ever replaced as a whole.
        $isOwned = $true
    }

    if (-not $isOwned) {
        throw "Timed out waiting for another build to finish writing the MCP configuration."
    }

    Set-ServerEntry $VsConfigPath 'servers' ([pscustomobject]$entry)
    Set-ServerEntry $RepoConfigPath 'mcpServers' ([pscustomobject]$entry)

    $stampDirectory = [System.IO.Path]::GetDirectoryName($StampPath)
    [System.IO.Directory]::CreateDirectory($stampDirectory) | Out-Null
    Get-ChildItem -LiteralPath $stampDirectory -Filter '*.stamp' | Remove-Item -Force
    [System.IO.File]::WriteAllText($StampPath, "$SolutionPath$NewLine", $Utf8NoBom)
}
finally {
    if ($isOwned) {
        $mutex.ReleaseMutex()
    }
    $mutex.Dispose()
}
