# MCP servers for GitHub Copilot

build.vs registers the [Roslyn CodeLens MCP server](https://github.com/MarcelRoozekrans/roslyn-codelens-mcp) for every C# solution
that uses it. The server gives Copilot agents semantic code navigation (definitions, references, callers, type hierarchies, …) from
Roslyn instead of text search and file reads.

Only an evaluated version is used, and only the tools cleared by the evaluation: the server is started with `--tools`, so it offers
no other tool. The evaluation suite lives in lib.SAF
(`tools/RoslynCodeLensEvaluation`, results in `EVALUATION.md`); how agents use the tools is defined in the section
"Code Navigation Tools" of [base.instructions.md](../.github/instructions/base.instructions.md).

| File | Content |
|---|---|
| `roslyn-codelens.json` | Pinned package version, cleared tools (`cleared`) and tools cleared as hint providers (`hintProviders`) |
| `McpServers.targets` | Target `SyncMcpServers`, imported by `Directory.Build.targets` for C# projects |
| `SyncMcpServers.ps1` | Writes the server entry into the MCP configuration of Visual Studio and VS Code |

## Setup (once per developer)

1. Install the **.NET 10 SDK** or later. The server is started with `dnx`, which ships with it; the repositories themselves may
   target older frameworks.
2. Remove a manual `roslyn-codelens` entry from `%USERPROFILE%\.mcp.json` if you registered the server yourself before. It would
   start a second, unpinned server.
3. Open the solution in Visual Studio (or run `dotnet build <solution>` once). The build writes the MCP configuration (see
   [How it works](#how-it-works)). The first start of a server version downloads the package from nuget.org.
4. **Visual Studio:** in the Copilot Chat (agent mode) open **Tools**. The server `roslyn-codelens` appears disabled; enable it
   with all its tools. **VS Code** needs no step.

**After a version update** (new `roslyn-codelens.json` in build.vs), check the tool picker of Visual Studio again: it disables new
tools and may reset the selection when the tool list of the server changes. All tools the server offers are cleared, so enable
all of them.

## How it works

The target `SyncMcpServers` runs before `BeforeBuild` and `CoreCompile`. Visual Studio and C# Dev Kit run `CoreCompile` in their
design-time builds, so opening the solution is enough. The script writes the entry `roslyn-codelens` with the pinned version, the
full path of the solution being built and the tools of `cleared` and `hintProviders` (option `--tools`) into:

| File | Client | Section |
|---|---|---|
| `<solution folder>\.vs\mcp.json` | Visual Studio | `servers` |
| `<repository root>\.mcp.json` | VS Code | `mcpServers` |

- Other servers and settings in these files are kept; only the entry `roslyn-codelens` is replaced. The files are rewritten as plain
  JSON, so comments in them are not supported.
- A file is written only when its content changes, and atomically. A stamp in `<repository root>\.vs\BuildVs.McpServers` makes the
  target incremental; it runs again when `roslyn-codelens.json` or the script changes, or when the solution path changes (e.g. a
  moved or copied repository).
- The files contain the **absolute** solution path (Visual Studio offers no workspace variable for MCP servers), so they differ per
  developer and are never committed.
- In a repository with several solutions, `.mcp.json` points to the solution built last.
- The target is skipped when no solution is built (single project), on non-Windows hosts, when the environment variable `CI` is
  `true`, and when `BuildVs_SyncMcpServers` is `false`. A failure is reported as a build warning and never breaks the build.

## Requirements for consumer repositories

- The `.gitignore` excludes `.vs/` and `/.mcp.json`.
- build.vs is a direct subfolder of the repository root. Otherwise set `BuildVs_RepoRoot` (repository root with trailing slash) in
  `Directory.Build.props`.
- A repository that does not want the server sets `<BuildVs_SyncMcpServers>false</BuildVs_SyncMcpServers>` in
  `Directory.Build.props`.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| Build warning "… is not valid JSON, so the 'roslyn-codelens' entry was not written" | The existing configuration file cannot be parsed. Fix or delete it; the next build writes it again. |
| Build warning that the file to be replaced cannot be removed | A client (e.g. VS Code) held the configuration file open while it was written. Nothing was changed; build again. |
| No `.vs\mcp.json` / `.mcp.json` after building | A single project was built (no solution), or `CI` is `true`. Build the solution. |
| Configuration is outdated | Delete `<repository root>\.vs\BuildVs.McpServers` and build again. |
| Server does not start | Check `dotnet --version` (10 or later) and access to nuget.org for the first start of a version. |
| Server stops with "Unknown tool(s) for --tools: …" | `roslyn-codelens.json` names a tool the pinned version does not have (typo, or renamed upstream). Fix the list; the suite in lib.SAF checks it against the server. |
| Server is missing in the tool picker | Visual Studio starts a newly registered server disabled; enable it in **Tools**. |

## Updating the pinned version

A new version is evaluated with the suite in lib.SAF first (see `tools/RoslynCodeLensEvaluation/README.md`, "Evaluating a new server
version"). Only then are `version`, `cleared` and `hintProviders` in `roslyn-codelens.json` changed, together with the section "Code
Navigation Tools" of the shared instructions. Never add a tool to these lists without the evaluation: tools that are not cleared
have silent gaps or nondeterministic answers.
