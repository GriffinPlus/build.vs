# Normalizing a Repository to UTF-8 and LF

build.vs defines one encoding and one line ending for all text files of a product repository. This guide converts an
existing repository to these rules, in the order that keeps every commit buildable and the tests green. It is based
on the conversion of lib.SAF (commit `92578e7` there) and build.vs (commit `caa3bae`).

Plan about half a day for a medium-sized repository, most of it for building, testing and fixing tests.

## Contents

1. [Target State](#target-state)
2. [Prerequisites](#prerequisites)
3. [The Scripts](#the-scripts)
4. [Step by Step](#step-by-step)
5. [After the Merge](#after-the-merge)
6. [Pitfalls and Lessons Learned](#pitfalls-and-lessons-learned)
7. [Useful Commands](#useful-commands)


## Target State

| Files | Encoding | Line ending | Defined in |
|---|---|---|---|
| All text files | UTF-8 without BOM | LF | `.editorconfig` (`[*]`), `.gitattributes` (`* text=auto eol=lf`) |
| PowerShell (`.ps1`, `.psm1`, `.psd1`) | UTF-8 **with** BOM | LF | `.editorconfig` |
| Batch files (`.bat`, `.cmd`) | UTF-8 without BOM | **CRLF** | `.editorconfig`, `.gitattributes` |
| Binary files, files written by external tools | unchanged | unchanged | `.gitattributes` (`binary` / `-text`), nested `.editorconfig` |

Why the exceptions:

- **PowerShell:** Windows PowerShell 5.1 reads a script without BOM as ANSI and corrupts non-ASCII characters. The BOM
  exception goes away once all scripts run on PowerShell 7 (`TODO(PowerShell 7)` in `.editorconfig`).
- **Batch files:** `cmd.exe` mis-parses labels and `goto` in files with LF line endings.

How the rules are enforced:

- `.gitattributes` makes Git store text files with LF and check them out with LF on **every** machine. `eol=lf`
  overrides each developer's `core.autocrlf` setting.
- `.editorconfig` makes editors (Visual Studio, VS Code, Rider) write new and changed files with the right encoding
  and line ending. The shared `.editorconfig` lives in build.vs; **the build copies it to the repository root**
  (`CopilotInstructions.targets`). Never edit the copy. Repository-specific exceptions go into a nested `.editorconfig`
  (e.g. `src/.editorconfig`) without `root = true`.


## Prerequisites

- **build.vs at commit `e2423d70` or later.** It contains the shared `.editorconfig` / `.gitattributes`
  rules, PreBuildWizard v3.2.1 and the fixed output file list.
  > [!CAUTION]
  > PreBuildWizard before v3.2.1 rewrites every `.csproj` and `CommonAssemblyInfo` **with a BOM** on each run of
  > `Build.ps1`. Never run a local build with an older build.vs after the conversion.
- **PowerShell 7** (`pwsh`) to run the scripts. Windows PowerShell 5.1 works as well, but the commands below use
  `pwsh`.
- **A clean working tree** on a fresh branch from `master` (`git status` shows nothing).
- **Announce the conversion to the team.** The normalization commit touches nearly every file. Ask the team to merge
  what they can beforehand. Branches that stay open need the procedure in
  [Updating Open Branches](#updating-open-branches).


## The Scripts

Both scripts live in this folder. Run them from the repository root.

| Script | Purpose |
|---|---|
| `Normalize-TextFiles.ps1` | Converts every file Git treats as text to the target state. Skips `binary` / `-text` files. Transcodes Windows-1252 files to UTF-8. Supports `-WhatIf` (dry run), `-ExcludeRegex` (do not touch) and `-KeepBomRegex` (keep the current BOM state, still convert line endings). Lists every file whose BOM `-KeepBomRegex` kept. |
| `Verify-Normalization.ps1` | Compares every changed file with `HEAD` after removing BOM and CRLF on both sides. Files that differ in more than that are listed under "Other differences". Submodules are skipped; verify them in their own repository. |

The regular expressions are matched case-insensitively against the repository-relative path with forward slashes
(e.g. `src/Foo/TestData/input.txt`). A pattern matches anywhere in the path: `'/resources/'` also matches
`src/Foo/Resources/Templates/mail.html`. Anchor patterns narrowly, preferably to file extensions (`'\.tmc$'`).

> [!IMPORTANT]
> Array parameters only work with `pwsh -Command`. `pwsh -File` passes `@(...)` as a single string:
>
> ```powershell
> pwsh -NoProfile -Command '& .\build.vs\normalization\Normalize-TextFiles.ps1 -RepoPath . -KeepBomRegex @("\.tsproj$", "\.tmc$")'
> ```

Both scripts are repeatable. You can discard a conversion (`git restore .`) and run it again at any time, e.g. after
adjusting the exception rules.


## Step by Step

### Step 1: Update build.vs

```powershell
git switch -c chore/normalize-text-files
git submodule update --remote build.vs     # or check out the desired build.vs commit in the submodule
```

Build the solution once in Visual Studio. This copies the shared `.editorconfig` to the repository root. Commit the
submodule bump together with the normalization commit later (step 10), or separately beforehand.

### Step 2: Take Inventory

Find out what the repository contains before changing anything. Each finding leads to an exception rule (step 4) or a
code fix (step 7).

1. **Current line endings in the index and working tree:**
   ```powershell
   git ls-files --eol | ForEach-Object { ($_ -split '\s+')[0] } | Group-Object | Select-Object Count, Name
   ```
   `i/crlf` means CRLF is **stored** in the repository. For text files, the normalization then changes every line
   (relevant for open branches). `i/-text` files are binary and stay untouched. `i/lf` with `w/crlf` only comes from
   `core.autocrlf`.
2. **Dry run of the conversion.** It lists the files that would change, the Windows-1252 files (transcoded), the
   files in neither encoding (left unchanged) and lone carriage returns:
   ```powershell
   pwsh -NoProfile -Command '& .\build.vs\normalization\Normalize-TextFiles.ps1 -RepoPath . -WhatIf' > $env:TEMP\normalize-dryrun.txt
   ```
3. **Files written by external tools.** Look for file types an external program writes and reads, e.g. TwinCAT
   (`.tsproj`, `.plcproj`, `.TcPOU`, `.TcDUT`, `.TcGVL`, `.TcTTO`, `.TcTLO`, `.tmc`), designer and generator output,
   license or certificate files. Ask the owners if unsure.
4. **Test data whose bytes matter.** Input or expected files that tests compare byte by byte, files that test BOM or
   line-ending handling, files passed to external tools (PDF, OCR, …). Typical folders: `TestData`, `Resources`.
   A BOM rarely matters: `StreamReader`, `File.ReadAllText()` and `System.Text.Json` skip it. Only code that
   decodes the bytes itself (`Encoding.UTF8.GetString()`) or compares bytes sees it, and that code usually works
   *better* without a BOM. Find the reading code before you keep a BOM.
5. **Code that mixes line endings.** These tests only pass today because `core.autocrlf` checks the source files out
   with CRLF:
   - Multi-line raw or verbatim string literals (`"""…"""`, `@"…"`, C++ `R"(…)"`). The literal takes the line
     endings of the **source file** at compile time, so it changes from CRLF to LF.
   - Expected texts (literals, golden files) compared with output written by `Environment.NewLine`,
     `AppendLine()`, `WriteLine()` or `"\r\n"`. That output stays CRLF on Windows.
   ```powershell
   git grep -n -E '"""|@"' -- '*.cs' | Select-String -Pattern 'Assert|Expected|expected' | Select-Object -First 50
   git grep -n -E 'Environment\.NewLine|AppendLine\(|\\r\\n' -- '*.cs' '*.cpp' '*.h'
   ```
6. **Scripts and generators that write files.** In Windows PowerShell 5.1, `Out-File`, `Set-Content` and `>` write
   UTF-16 or UTF-8 **with** BOM. `[Environment]::NewLine` writes CRLF. Every such writer would undo the
   conversion on the next run:
   ```powershell
   git grep -n -E 'Out-File|Set-Content|Add-Content|WriteAllText|WriteAllLines|StreamWriter' -- '*.ps1' '*.psm1' '*.cs'
   ```

### Step 3: Record a Baseline

Build the solution and run **all** tests before the conversion (see the testing rules of the repository). Write down
the failing test names, including flaky ones. After the conversion you compare against this list, not against
"all green".

### Step 4: Configure the Exceptions

1. **Repository `.gitattributes`.** Put this at the **top** of the file. Later rules override earlier ones for their
   paths, so existing `binary` / LFS rules further down keep working:
   ```gitattributes
   # Text files are stored and checked out with LF on every machine, regardless of core.autocrlf.
   # Must stay first: later rules (binary, LFS) override it for their paths.
   * text=auto eol=lf

   # cmd.exe mis-parses labels and goto in batch files with LF line endings.
   *.bat text eol=crlf
   *.cmd text eol=crlf
   ```
2. **Files that must keep their exact bytes** (including CRLF): mark them as `binary` (or `-text`) in `.gitattributes`.
   Git and the script then leave them alone:
   ```gitattributes
   src/Foo.Tests/TestData/crlf-input/** binary
   ```
3. **Files written by external tools:** add a nested `.editorconfig` (e.g. `src/.editorconfig`) so editors do not
   rewrite them. Pass their extensions to `-KeepBomRegex`, so they lose their CRLF but keep their BOM state:
   ```editorconfig
   # TwinCAT project files are written by TwinCAT XAE; editors must not change their encoding or line endings.
   [*.{tsproj,plcproj,TcPOU,TcDUT,TcTTO,TcGVL,TcTLO,tmc}]
   charset = unset
   end_of_line = unset
   ```
   If a tool cannot read LF, mark its files as `binary` instead.
4. **Files that are proven to need their BOM** (step 2.4): add them to `-KeepBomRegex` with the narrowest possible
   pattern. Do **not** add whole folders such as `'/testdata/'` or `'/resources/'` "just in case". Production
   resources (mail templates, XAML, schemas) end up in folders with these names and would silently keep their BOM.
   If unsure, remove the BOM and let the tests decide.
5. **Files the script must not touch at all** (rare): `-ExcludeRegex`.

lib.SAF finally used `-KeepBomRegex @('\.(tsproj|plcproj|tcpou|tcdut|tctto|tcgvl|tctlo|tmc)$')` and marked the TwinCAT
boot folders and the PDF rasterizer resources as `binary`. The first run also kept the BOM in `/testdata/` and
`/resources/` folders. That left 69 files with a BOM (mail templates, XAML, schema test data), which needed a
follow-up commit (`3bb1347` there). None of them needed the BOM.

### Step 5: Convert and Verify

```powershell
pwsh -NoProfile -Command '& .\build.vs\normalization\Normalize-TextFiles.ps1 -RepoPath . -KeepBomRegex @(...)'
pwsh -NoProfile -Command '& .\build.vs\normalization\Verify-Normalization.ps1 -RepoPath . -IgnorePaths @(".gitattributes", "src/.editorconfig")'
```

Check the output:

- **"Other differences: 0"** in the verification. Any listed file was changed beyond BOM and line endings. Find out
  why before continuing. Only the configuration files you edited on purpose may differ.
- **"Transcoded from Windows-1252"**: open each file and check that umlauts and special characters look right. If a
  file was actually in another code page (e.g. OEM 850), restore it and convert it by hand.
- **"Neither UTF-8 nor Windows-1252"**: convert by hand or mark as `binary`.
- **"Lone CR kept"**: carriage returns without LF are content. Decide case by case.
- **"BOM kept by KeepBomRegex"**: every file listed here keeps its BOM. Check that each one really needs it
  (step 4.4). A file you did not expect means the pattern is too broad.

Reference values from lib.SAF (≈3,850 files): 3,094 changed, 2,325 BOMs removed, 4 BOMs added (PowerShell),
14 files transcoded; the follow-up commit removed 69 more BOMs and kept 8 (TwinCAT).

`git status` may show files as modified whose content Git considers unchanged (only the line ending in the working
tree changed). That is expected; the staging in step 10 sorts it out.

### Step 6: Build and Test

Rebuild **everything** (not incremental). Raw string literals change only when the file is recompiled. Then run all
tests and compare with the baseline from step 3. New failures are almost always line-ending mismatches from step 2.5.

### Step 7: Fix the Code

Fix the root cause, never by converting the test data back to CRLF:

| Failure | Fix |
|---|---|
| Test compares an LF literal / golden file with CRLF output of the production code | In the test: `Assert.Equal(expected.ReplaceLineEndings(), actual)` |
| Production code mixes a raw literal (now LF) with `AppendLine()` / `"\r\n"` (CRLF) in one output | In the production code: emit one line ending consistently, e.g. `literal.ReplaceLineEndings()` and `AppendLine()` |
| Test asserts on a BOM or CRLF in test data the conversion changed | Mark the test data as `binary` in `.gitattributes`, restore it (`git restore <path>`) |
| Script or generator writes BOM / CRLF (step 2.6) | Write with `[System.IO.File]::WriteAllText(path, text, (New-Object System.Text.UTF8Encoding($false)))` and `"`n"` |

**Keep each fix a separate, green commit before the normalization commit.** The fixes do not depend on the
conversion (`ReplaceLineEndings()` works with either line ending), so they can be committed on the unconverted tree:

1. Note the needed fixes from the converted tree, then discard the conversion: `git restore .` (your configuration
   edits from step 4 are lost too; keep a copy or commit them in a temporary commit).
2. Implement the fixes on the unconverted tree, run the tests, commit each fix (`fix(...)` for production code,
   `test(...)` for tests).
3. Repeat steps 4 and 5. The scripts produce the same result again.

### Step 8: Control Build with Build.ps1

Run the local build script once (`.\Build.ps1`). Afterwards `git status` may only show the version lines in
`CommonAssemblyInfo.*`, which PreBuildWizard updates on every local build. If `.csproj` files or other files show up,
or any file got a BOM back (see [Useful Commands](#useful-commands)), a tool in the build writes the wrong encoding.
Fix that before committing. Discard the version change with `git restore src/CommonAssemblyInfo.*`.

### Step 9: Check Visual Studio

Do a few everyday actions and check that no BOM or CRLF comes back:

- Add a new class, edit a `.resx` file in the designer, add a NuGet package, save the solution.
- Check the touched files with the commands in [Useful Commands](#useful-commands).

Visual Studio follows `.editorconfig` for files it writes through the editor. A designer or tool that ignores it is
found here, not after the merge.

### Step 10: Commit the Normalization

```powershell
git add --renormalize .   # stores every text file with LF, also those whose working-tree file did not change
git add -A
git status                # only the conversion, the configuration and the build.vs submodule bump
git commit
```

```text
chore(build): Normalize text files to UTF-8 without BOM and LF

Converts all text files to UTF-8 without BOM and LF line endings as
defined by the shared .editorconfig of build.vs. PowerShell files keep
a BOM for Windows PowerShell 5.1; batch files are checked out with CRLF.
Windows-1252 files are transcoded to UTF-8.

The commit contains no functional change and is listed in
.git-blame-ignore-revs once merged.
```

Then open the pull request. Reviewers cannot read a diff of thousands of files. Point them to the verification
output ("Other differences: 0") and the separate fix commits instead.


## After the Merge

### Ignore the Commit in git blame

After the pull request is merged, add a `.git-blame-ignore-revs` file at the repository root in a separate commit. Use
the **full** hash of the normalization commit **as it is on `master`**. A squash or rebase merge creates a new hash,
so take it from `master`, not from the branch:

```text
# Commits that git blame skips, typically bulk formatting or encoding changes without functional impact.
#
# Enable once per clone:
#   git config blame.ignoreRevsFile .git-blame-ignore-revs
#
# Only full 40-character hashes of commits on master are listed here. A hash changes when a commit is rebased or
# squashed, so add a commit only after it has been merged.

# chore(build): Normalize text files to UTF-8 without BOM and LF
<full 40-character hash>
```

Commit message: `chore(build): Ignore normalization commit in git blame`.

Every developer enables it once per clone, **without** `--global`. With `--global`, `git blame` fails in every
repository that has no such file:

```powershell
git config blame.ignoreRevsFile .git-blame-ignore-revs
```

Visual Studio and the git command line honor the setting. The Azure DevOps web blame ignores it.

### Refresh Existing Working Copies

After pulling the normalization, a working copy that was checked out with `core.autocrlf=true` keeps CRLF in all
files whose stored content did not change. In lib.SAF these were about 1,000 files. Git does not rewrite them, and
they keep CRLF until they are touched. Every developer refreshes the working copy once:

```powershell
git status                     # must be clean: commit or stash your changes first!
git rm -r --cached -q .
git reset --hard
```

> [!WARNING]
> `git reset --hard` discards uncommitted changes. Only run it on a clean working tree.

Afterwards `git ls-files --eol` shows `w/crlf` only for batch files and files marked as `binary` / `-text`.

### Updating Open Branches

A branch that was started before the normalization merges `master` as usual. Git usually merges without conflicts,
because the normalization only changes line endings, the BOM in the first line and transcoded characters. Conflicts
appear only where the branch changed exactly these lines. **The result is not normalized**, though. Files the
branch changed keep their old line endings in the index, and files the branch added keep their BOM. So after the
merge:

```powershell
git merge -X renormalize master     # ignores differences in line endings only while merging
pwsh -NoProfile -Command '& .\build.vs\normalization\Normalize-TextFiles.ps1 -RepoPath . -KeepBomRegex @(...)'
git add --renormalize .
git add -A
git commit -m "chore(build): Normalize text files merged from master"
```

Use the same `-KeepBomRegex` as for the normalization commit. Then build and test the branch as usual.


## Pitfalls and Lessons Learned

- **`core.autocrlf` hid line-ending bugs.** Tests comparing literals with `Environment.NewLine` output passed only
  because the sources were checked out with CRLF. With `eol=lf` they fail on every machine, which is correct. Fix them
  as in step 7. Do not weaken `.gitattributes`.
- **Tools that write files re-add BOMs.** PreBuildWizard before v3.2.1 did this to every `.csproj`. Windows
  PowerShell 5.1 does it with `Out-File` / `Set-Content`. AI edit tools and some editors do it to new files. After
  generating or editing files, check them (see [Useful Commands](#useful-commands)).
- **Raw string literals depend on the source file.** A multi-line literal is LF after the conversion. Rebuild fully
  before judging test results.
- **Windows-1252 files exist even in "UTF-8" repositories.** They usually show up as garbled umlauts in comments or
  test data. The script transcodes them; check each one.
- **Tool-owned files need explicit exceptions** in `.gitattributes`, the nested `.editorconfig` and `-KeepBomRegex`.
  Otherwise the next save in the tool or editor reverts or breaks them.
- **Broad `-KeepBomRegex` patterns hide files.** In lib.SAF, `'/resources/'` and `'/testdata/'` kept the BOM in
  69 files, including production mail templates and XAML resources. Nobody noticed until a colleague found them. Keep
  the patterns narrow and check the "BOM kept by KeepBomRegex" list (step 5). After the commit, run the BOM census
  in [Useful Commands](#useful-commands); it should list only the files you kept on purpose.
- **The blame-ignore hash must be the one on `master`.** Add it only after the merge.
- **Array parameters need `pwsh -Command`.** With `-File`, the exception list silently becomes one string that
  matches nothing.


## Useful Commands

Files with a BOM (except PowerShell files). The list also contains the files kept on purpose with `-KeepBomRegex`:

```powershell
git ls-files -z | ForEach-Object { $_ -split "`0" } | Where-Object { $_ -and $_ -notmatch '\.(ps1|psm1|psd1)$' -and (Test-Path -LiteralPath $_ -PathType Leaf) } |
    Where-Object { $b = [System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $_)); $b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF }
```

Text files stored or checked out with CRLF (except batch files and `-text` files):

```powershell
git ls-files --eol | Where-Object { $_ -match '[iw]/crlf' -and $_ -notmatch '-text|binary|eol=crlf' }
```

Encoding and line ending of a single file:

```powershell
$b = [System.IO.File]::ReadAllBytes((Resolve-Path .\path\to\file)); $t = [System.Text.Encoding]::UTF8.GetString($b)
"BOM=$($b.Length -ge 3 -and $b[0] -eq 0xEF) CRLF=$($t.Contains("`r`n"))"
```
