# Contributing to Ultimate Debloat Pack

Thanks for helping. Bug reports, tested fixes and documentation improvements are all welcome.

## Reporting a bug

[Open a bug report](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/issues/new?template=bug_report.yml) and attach the UDP log. UDP writes one log file per run in `C:\ProgramData\UDP\logs` (`UDP_<date>_<time>.log`); Win11Debloat's own log is in the `Win11Debloat` subfolder.

For security problems, do **not** open a public issue: see [SECURITY.md](SECURITY.md).

## Ground rules

These rules are what makes UDP trustworthy. Pull requests that break them will not be merged.

1. **Official sources only.** Never add a third-party binary or script to the repository. Every tool is downloaded at run time from its official source.
2. **Every source lives in [`config/tools.json`](config/tools.json)**: URL, winget ID, expected signer, integrity method, license and homepage. The apps UDP can put back are in [`config/apps.json`](config/apps.json). Code reads them from there; no URL is hard-coded elsewhere.
3. **Verify before running.** Signed programs must pass `Test-UdpSignature` with the expected publisher. Unsigned files are pinned to one exact file by its SHA256 in `tools.json`. A checksum that is published next to the file is not enough: whoever can change the one can change the other. The exception is documented in `tools.json`. Of an archive, only unpack what was checked.
4. **Never invent IDs, flags or file formats.** Check every winget ID, extension ID, command-line switch and config format against the tool's official documentation or source.
5. **No obfuscation.** Readable, commented code that anyone can audit. Avoid patterns that antivirus products flag (encoded commands, download-and-execute in memory).
6. **UDP never removes something on its own** when the tool is meant to be interactive (Bulk Crap Uninstaller, Autoruns).
7. **Nothing runs as administrator from a folder that others can change.** UDP runs from `%ProgramData%\UDP-run-<random>` and works in `%ProgramData%\UDP\work`; what it starts gets `%ProgramData%\UDP\temp` as its `%TEMP%` (see `src/Core/Start.ps1`). The person's own account counts as "others": all of their programs run with it. Never start anything by its name alone, nor from a path that came out of `HKCU`.
8. **Only say what was checked.** "Removed", "installed" and "done" are for what UDP has looked at itself. What it does not know, it says.

## Development setup

- Windows 10 or 11 with the built-in **Windows PowerShell 5.1**. UDP must not require PowerShell 7 or any external module.
- A virtual machine with snapshots for real runs (Hyper-V is included in Windows Pro). Never test changes on your main PC.

Run the self-tests before every commit. They change nothing on the system:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\tests\Test-UDP.ps1 -Online
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\tests\Test-Failures.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\tests\Test-Safety.ps1
```

`Test-Failures.ps1` checks what UDP does when something goes wrong (broken downloads, failing steps, a restart in the middle, apps that cannot be put back). `Test-Safety.ps1` checks what could do harm: the start as administrator, who may change UDP's folders, signatures, ending programs, the browser policies and their revert, restore points, and what UDP says at the end. `Test-UDP.ps1` checks the rest:

| Switch | What it adds |
|--------|--------------|
| *(none)* | Syntax of every script, ASCII encoding, names of functions and window controls, `tools.json`, `apps.json`, helpers, every XAML page |
| `-Online` | Downloads the pinned Edge script and the pinned Win11Debloat release and checks that UDP still understands them; looks up every ID in `apps.json` |
| `-DryRunSteps` | Runs every step in dry-run mode without the window (needs an elevated PowerShell) |

Every test file also knows `-Part <name>`, to run one group only (the groups can run side by side), and `-Culture tr-TR`, to run as on a Windows in another language. What the files share is in `tests/Common.ps1`. A new check should fail when you break what it checks: try that once.

The same tests run on every push and pull request, once a week, and before every release ([Tests workflow](.github/workflows/tests.yml)).

## Coding conventions

- **Windows PowerShell 5.1 compatible:** no ternary `? :`, no `??`, no `ForEach-Object -Parallel`, and `ConvertFrom-Json` has no `-AsHashtable`.
- **ASCII only** in `.ps1`, `.bat`, `.xaml`, `.json` and `.yml` files. Windows PowerShell 5.1 reads files without a byte order mark as ANSI, so any other character can break a script. The tests check this.
- **CRLF line endings** (enforced by `.gitattributes` and `.editorconfig`); `cmd.exe` needs them for `.bat` files.
- **Function names** start with a verb and `Udp`, for example `Get-UdpToolConfig` or `Invoke-UdpEdgeRemoval`.
- **Comments** explain *why*, not *what*. Match the style of the surrounding code.
- **Steps** live in `src/Steps/`, one file per tool, registered in `00-Catalog.ps1`. Each step provides `Test-...Available`, `Get-...Plan` and `Invoke-...`, and returns a `New-UdpStepResult`.
- **The UI thread** only talks to the background runner through `$Context.Sync` (see `src/Core/Runner.ps1`). Anything that can take longer than a moment runs on a thread (`Start-UdpBackground`), and every timer is made with `New-UdpTimer`: WPF never calls a timer again after an error in it.
- **Dates** in files and logs are written with `Format-UdpTime`: in some Windows languages the year has another number.

## Updating a tool source

1. Edit the tool's entry in `config/tools.json` (URL, winget ID, expected signer). For pinned tools these belong together: `url` + `revision` + `revisionDate` + `sha256` for the Edge removal script, `tag` + `asset` + `sha256` for Win11Debloat and Bulk Crap Uninstaller.
2. For a pinned tool, read what has changed since the pinned version. That is the point of pinning it.
3. Run the tests with `-Online`. They compare UDP's guide, options and messages with the new version, and they say when a newer one is out.
4. Test a real run in a VM.
5. Mention the change in `CHANGELOG.md` under *Unreleased*.

## Pull requests

- Keep each pull request focused on one change.
- Describe what you changed, why, and how you tested it (dry run, VM, which Windows build).
- Update the documentation (`README.md`, `docs/`) and `CHANGELOG.md` when behaviour changes.

## Releases (maintainers)

1. Set `project.version` in `config/tools.json`.
2. Move the *Unreleased* notes in `CHANGELOG.md` to a new version section and update the links at the bottom.
3. Commit to `main`, then tag and push: `git tag v0.1.1` and `git push origin main v0.1.1`.

The [Release workflow](.github/workflows/release.yml) runs all tests, checks that the tag matches `project.version` and is on `main`, builds `UDP.zip` and `SHA256SUMS`, records where they were built, and publishes the release with the notes from `CHANGELOG.md`. The one-liner then installs it.

Test versions live on the branch `pre-release` and have a version and a tag like `0.1.2-test1`, without the `v`, so nothing is published.
