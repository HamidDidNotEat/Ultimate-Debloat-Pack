# Bulk Crap Uninstaller (BCU)

- **Author:** Marcin Szeniak (Klocman)
- **Source:** <https://github.com/BCUninstaller/Bulk-Crap-Uninstaller> (the repository moved there from `Klocman/Bulk-Crap-Uninstaller`), website <https://www.bcuninstaller.com/>, Apache-2.0 license
- **winget ID:** `Klocman.BulkCrapUninstaller`

## What it does

BCU lists every classic desktop program on the PC (OEM utilities, trial antivirus, old software). You can uninstall several at once, and BCU then finds the leftovers: registry keys, folders and shortcuts. It complements Win11Debloat, which handles the built-in Store apps.

**UDP never uninstalls anything by itself and ships no uninstall list.** BCU is interactive only: UDP shows a guide, opens BCU, and continues when you close it.

## Modes in UDP

**Run once (default).** UDP downloads the portable build of the GitHub release it was tested with (v6.3, `BCUninstaller_6.3.0_portable.7z`), uses it, and deletes it at the end.
- The archive is extracted with Windows' built-in `tar.exe`. Windows 11's `tar.exe` includes the LZMA library needed for `.7z`.
- On Windows 10, the older `tar.exe` may not have it. Then UDP installs BCU with winget for this run and uninstalls it at the end.

**Keep it installed** installs BCU with winget, and it stays installed. UDP only starts an installed BCU from a folder that other programs cannot change, such as `C:\Program Files`.

BCU only exists for 64-bit and ARM PCs, so the step is not available on a 32-bit Windows.

## Language

BCU opens in English, like UDP's guide, whatever the language of Windows. Before BCU starts, UDP sets its `Language` setting to `en-US` in `BCUninstaller.settings`, the XML file where BCU keeps its settings: next to `BCUninstaller.exe`, or next to its launcher when the exe is one of the `win-x64` / `win-arm64` builds below it.
- **Run once:** the file is new and is deleted with the portable build at the end.
- **Keep it installed:** only `Language` changes; your other BCU settings are kept. If you had chosen another language, UDP puts it back when you close BCU.

BCU throws away a settings file that has no `MiscVersion` element, so a new file gets an empty one, which BCU accepts. This follows `Program.PrepareSettings` and `CultureConfigurator` in BCU's source.

## Integrity: a documented exception

BCU's binaries are **not Authenticode-signed** (checked on v6.3), so UDP cannot verify a publisher signature. Instead:
- **Portable:** the release UDP was tested with (v6.3) is stored with its SHA256 in `config/tools.json`, and UDP only uses that file. One that does not match is deleted and downloaded once more; if it fails again, it is never run, and the step fails and offers *Try again*.
- **Installed:** winget checks the installer hash from its manifest.

This exception is recorded in the `integrity.notes` of the `bcu` entry in `config/tools.json`.

## How to use it (shown again before BCU opens)

1. Tick the programs you want to remove and click **Uninstall**.
2. When BCU offers to look for leftovers, let it scan. BCU rates every leftover:
   - **Very good:** remove these.
   - **Good:** check them yourself before removing.
   - **Questionable** and **Bad:** leave them alone.
3. Keep **Show system components** and **Show protected items** switched off in the filter options on the left. They are off by default and hide entries that should not be removed.
4. You do not need BCU's startup manager: startup entries are reviewed later in Autoruns.
5. Close BCU with the X. UDP continues automatically.

**Do I need to save?** No. Each uninstall happens right away; leftovers are deleted when you click **Delete selected** in the leftover window.

## Do NOT uninstall here

- GPU, chipset, audio or network drivers
- Microsoft Visual C++ Redistributables, .NET and DirectX runtimes
- Microsoft Edge WebView2 Runtime (many apps need it)
- Microsoft Edge itself (UDP removes it in a later step and keeps WebView2)
- Microsoft 365 or Office, if you use Word, Excel, Outlook or OneNote
- Game anti-cheat services (Easy Anti-Cheat, BattlEye, Riot Vanguard, ...), or games stop launching

## Why it runs third

- **After Win11Debloat:** the program list is already shorter.
- **Before the new browser is installed:** the browser cannot be removed by mistake.
- **Before Autoruns:** Autoruns then shows only the startup entries that are left.

## How to undo

UDP notes what you uninstall. Start UDP and click [Put apps back](put-apps-back.md) on the first page to install a program again. It comes back like new, without its old settings. Or use the System Restore point UDP created at the start.
