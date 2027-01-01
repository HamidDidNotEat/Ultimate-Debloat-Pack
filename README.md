<div align="center">

<img src="ui/logo.png" width="112" alt="Ultimate Debloat Pack logo">

# Ultimate Debloat Pack

**One wizard to debloat Windows 11 and 10, using only official tools.**

[![Latest release](https://img.shields.io/github/v/release/HamidDidNotEat/Ultimate-Debloat-Pack?label=release&color=2563EB)](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/releases/latest)
[![Tests](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/actions/workflows/tests.yml/badge.svg)](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/actions/workflows/tests.yml)
[![License: MIT](https://img.shields.io/github/license/HamidDidNotEat/Ultimate-Debloat-Pack?color=2563EB)](LICENSE)
![Windows 10 | 11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4?logo=windows&logoColor=white)
![PowerShell 5.1](https://img.shields.io/badge/PowerShell-5.1-5391FE?logo=powershell&logoColor=white)

[Website](https://hamiddidnoteat.github.io) &middot;
[Quick start](#quick-start) &middot;
[Features](#features) &middot;
[What's included](#whats-included) &middot;
[Safety](#safety-and-verification) &middot;
[Undo](#how-to-undo) &middot;
[FAQ](#faq) &middot;
[Contributing](CONTRIBUTING.md)

</div>

---

Ultimate Debloat Pack (UDP) runs a set of well-known debloat and privacy tools for you, one after another, from their official sources. A wizard explains each tool in plain language, you tick what you want, and UDP does the rest, so the whole process feels like a single app.

> [!WARNING]
> UDP changes system settings, removes apps and can remove Microsoft Edge. It creates a restore point first and notes what is uninstalled, but not everything can be undone: some Store apps cannot come back, and a program that is put back starts without its old settings. **Use it at your own risk:** UDP and the authors of the tools it runs give no warranty.

| Welcome | A tool page | During the run |
|:---:|:---:|:---:|
| ![Welcome page](docs/images/welcome.png) | ![Browser page](docs/images/tool-page.png) | ![Run page with a guide](docs/images/run.png) |

## Quick start

Open **PowerShell** as a normal user and run:

```powershell
irm https://hamiddidnoteat.github.io/udp | iex
```

UDP asks for administrator rights itself. If your account is not an administrator, see the [FAQ](#faq) first. **Keep this command:** opening UDP again is also how you put apps back, restore the PC or find the logs.

The short command loads [`Get.ps1`](Get.ps1) from this repository, which:
- downloads the [latest release](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/releases/latest)
- checks it against the `SHA256SUMS` file published with it
- starts UDP as administrator from a new folder that only administrators can change, and deletes that folder when UDP closes

Website: **https://hamiddidnoteat.github.io**

<details>
<summary>Other ways to start UDP</summary>

**Straight from GitHub,** without the website (same `Get.ps1`):

```powershell
irm https://raw.githubusercontent.com/HamidDidNotEat/Ultimate-Debloat-Pack/main/Get.ps1 | iex
```

**Download and double-click:** download `UDP.zip` from the [latest release](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/releases/latest), extract it, and double-click `Run-UDP.bat`.

**From a PowerShell window**, inside the extracted folder:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\UDP.ps1                         # wizard
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\UDP.ps1 -DryRun                 # preview only
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\UDP.ps1 -RevertBrowserPolicies  # undo browser policies
```

`-ExecutionPolicy Bypass` applies to that one process only; UDP never changes your system's execution policy.

</details>

**Requirements:** Windows 11, or Windows 10 (version 1809 or newer); Windows PowerShell 5.1 (built into Windows, PowerShell 7 is not needed); an internet connection; administrator rights. winget (App Installer) is recommended. Without it, UDP uses official direct downloads where they exist. UDP does not run on Windows Server, in Windows' S mode, or where Smart App Control or a company's rules restrict PowerShell.

## Features

> [!NOTE]
> **Two branches:** [`main`](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/tree/main) is the [latest release](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/releases/latest), the version the start command installs. [`pre-release`](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/tree/pre-release) has the test versions of the next one, which may not be tested on a real PC yet.
>
> **You are looking at the test version 0.1.21-test5. It has not been tested on a real PC yet, so please use the latest release.**

- **One app, one flow.** Every tool gets a page explaining what it does, what it changes, the risks and how to undo it. You choose; UDP runs everything in the right order.
- **Official sources only.** Nothing third-party is bundled. Every tool is downloaded at run time from the address in [`config/tools.json`](config/tools.json).
- **Verified before it runs.** Digital signatures are checked against the expected publisher. Tools without a signature are pinned to one exact file by its SHA256, which is part of UDP. A file that fails its check is deleted, downloaded once more, and never run if it fails again.
- **Nobody else can change it.** UDP and the tools run from folders that only administrators can change, so another program cannot swap a file between the check and the start.
- **Safety net first.** A System Restore point is created before any change. A failed step never ends the run: UDP asks whether to try again, continue or stop.
- **Restore this PC** (from v0.1.20). One button on the first page puts Windows back to how it was before UDP. UDP also makes sure that Windows keeps enough room for the restore point, tells you if Windows has deleted it, and leads you through Windows' recovery menu when an update makes that the safer way. [More](docs/undo.md)
- **Dry run.** See what would happen, without changing anything. If you like it, one button does the same for real.
- **Made for real connections.** Downloads that break off continue where they stopped, a silent server is not waited for forever, and you see the progress and can skip.
- **Picks up where it stopped.** If Windows restarts in the middle of a run, UDP opens again after you sign in and offers to do the rest.
- **One window at a time.** Silent tools run hidden with their output in UDP's log panel. Interactive tools come with step-by-step instructions that stay on screen next to the tool, and UDP continues by itself when you close it.
- **Ready when you are.** While you work in one tool, the next ones are downloaded and checked in the background, then checked again right before they run.
- **One restart.** UDP asks you to restart once, at the end. If a tool offers a restart in its own window before that, choose later.
- **One language.** UDP and every tool it opens are in English, whatever the language of Windows, so the guides match what you see.
- **Put apps back** (from v0.1.20). UDP notes everything that gets uninstalled. If you miss an app later, start UDP again and it installs the app from its official source. [More](docs/put-apps-back.md)
- **Before/after report.** UDP measures the PC when the run starts and once more after the restart, then shows what changed: processes, RAM, services, startup entries, programs, apps, disk space and what restore points take of it. A restart alone already frees RAM, so UDP only calls that an improvement when the PC was freshly started both times. After later Windows updates, the first page names the apps that came or went since then.
- **Readable code.** Windows PowerShell 5.1 and WPF, no external modules, no obfuscation, tested in CI.

## What's included

| Step | Tool | What it does | Mode | Default |
|:---:|------|--------------|------|:---:|
| 1 | [Win11Debloat](https://github.com/Raphire/Win11Debloat) by Raphire | Removes preinstalled Store apps; turns off telemetry, ads, suggestions, Copilot, Recall and more | Silent with its recommended settings, or its own window where you choose everything | On |
| 2 | [O&O ShutUp10++](https://www.oo-software.com/en/shutup10) | One list of Windows privacy settings, each with a recommendation | You choose in its window, or silent with your exported settings | On |
| 3 | [Bulk Crap Uninstaller](https://github.com/BCUninstaller/Bulk-Crap-Uninstaller) | Uninstalls desktop programs in bulk and cleans their leftovers | Interactive only: UDP never uninstalls anything by itself | On |
| 4 | [Firefox](https://www.mozilla.org/firefox/), [Chrome](https://www.google.com/chrome/) or [Brave](https://brave.com/) | Installs a browser, optionally with uBlock Origin (Lite) and Privacy Badger | Silent, then you confirm the default browser | On |
| 5 | [UninstallEdge.ps1](https://gist.github.com/ave9858/c3451d9f452389ac7607c99d45edecc6) by ave9858 | Removes Microsoft Edge in any country with Edge's own uninstaller, keeping WebView2 | Silent | Off |
| 6 | [NVCleanstall](https://www.techpowerup.com/nvcleanstall/) by TechPowerUp | Installs the NVIDIA driver with only the parts you choose | Interactive, NVIDIA GPUs only | Off |
| 7 | [Autoruns](https://learn.microsoft.com/sysinternals/downloads/autoruns) by Microsoft Sysinternals | Shows everything that starts with Windows so you can switch entries off | Interactive review | On |

Every tool has its own page in [`docs/`](docs/README.md).

## How it works

```mermaid
flowchart LR
    A[Checks] --> B[Wizard] --> C[Restore point]
    C --> D[Win11Debloat] --> E[ShutUp10++] --> F[Bulk Crap Uninstaller]
    F --> G[Browser] --> H[Edge removal] --> I[NVCleanstall] --> J[Autoruns]
    J --> K[Results and one restart]
```

- **Bulk Crap Uninstaller after Win11Debloat:** the program list is already shorter.
- **Bulk Crap Uninstaller before the new browser:** the browser cannot be removed by mistake.
- **Edge removal after the browser:** you are never left without a browser.
- **Autoruns last:** it only shows the startup entries left after all uninstalls.

More in [docs/order-of-operations.md](docs/order-of-operations.md).

## Safety and verification

| Tool | Source | Check before running |
|------|--------|----------------------|
| Win11Debloat | GitHub release, pinned to the one UDP was tested with | Pinned SHA256 |
| O&O ShutUp10++ | `dl5.oo-software.com` (winget fallback) | Signed by **O&O Software GmbH** |
| Bulk Crap Uninstaller | GitHub release (portable), pinned like Win11Debloat, or winget | Pinned SHA256 (BCU is not signed), or winget's hash |
| Firefox / Chrome / Brave | winget (official installer fallback) | winget's hash, or signed by **Mozilla Corporation** / **Google LLC** / **Brave Software, Inc.** |
| UninstallEdge.ps1 | ave9858's gist, pinned to one revision | Pinned SHA256 |
| NVCleanstall | winget (official page fallback) | winget's hash, or signed by **TechPowerUp LLC** |
| Autoruns | `download.sysinternals.com` (winget fallback) | Signed by **Microsoft Corporation** |
| Apps you put back | Microsoft Store and winget; Microsoft's own setup for Office | The Store's own check, winget's hash, or signed by **Microsoft Corporation** |

- **What the checks cannot do.** The checksum of `UDP.zip` comes from the same place as the file. It finds a damaged download, but not a release that somebody else published in the name of this project. Releases from v0.1.21 on carry proof that GitHub built them from this repository: `gh attestation verify UDP.zip --repo HamidDidNotEat/Ultimate-Debloat-Pack`.
- **Logs:** `%ProgramData%\UDP\logs\UDP_<date>_<time>.log`. The folder is hidden in Windows, so UDP has a button for it: *Open the logs folder*, at the bottom left. The logs also say how long UDP took to show its window, how long each tool took to open and stayed open, and how long each silent tool ran. Win11Debloat's own transcript goes to `%ProgramData%\UDP\logs\Win11Debloat`. Logs older than 90 days are deleted; the newest 30 always stay.
- **Temporary files:** UDP itself runs from `%ProgramData%\UDP-run-<random>`, downloads go to `%ProgramData%\UDP\work`, and what the tools unpack goes to `%ProgramData%\UDP\temp`. All of it is deleted when UDP closes; `temp` stays until the next start if a setup still runs from it.
- **Safe to run again** after a Windows feature update. Steps skip what is already done.
- **`%ProgramData%\UDP\state.json`:** remembers what UDP can undo (the browser policies it set) and how far your last run got. Please do not delete it. `state.json.bak` is the version before it, in case it is damaged.
- **`%ProgramData%\UDP\apps`:** the list of installed and uninstalled apps, for *Put apps back*. It stays on your PC.
- **`%ProgramData%\UDP\ooshutup10.cfg`:** your settings file for ShutUp10++, if you chose one.

## How to undo

| What | How |
|------|-----|
| Everything at once | Welcome page > **"Restore this PC"** (from v0.1.20), or Windows' own System Restore: press Windows + R, type `rstrui`, and pick "UDP (Ultimate Debloat Pack) ..." |
| Win11Debloat | Run Win11Debloat again and restore its registry backup; for removed apps, welcome page > "Put apps back" |
| ShutUp10++ | ShutUp10++ > Actions > Undo all changes |
| Bulk Crap Uninstaller | Welcome page > "Put apps back", or use the restore point |
| Browser policies (extensions, language, taskbar) | Welcome page > "Revert browser policies created by UDP", or `UDP.ps1 -RevertBrowserPolicies` |
| Edge | Welcome page > "Put apps back", or install it from [microsoft.com/edge](https://www.microsoft.com/edge) |
| NVCleanstall | Install the standard driver from [nvidia.com](https://www.nvidia.com/drivers) |
| Autoruns | Open Autoruns and tick the entry again |

Full guide: [docs/undo.md](docs/undo.md).

## FAQ

<details>
<summary><b>My account is not an administrator. What happens then?</b></summary>

Windows asks for the password of an administrator, and UDP then runs with *that* account. Settings and apps that belong to one person would be changed for the administrator, not for you. UDP notices this, says whose account it would clean up, and lets you stop.

To clean up your own account: make it an administrator for the time of the run (*Settings > Accounts > Other users*, signed in as the administrator), sign out and in again, and start UDP.
</details>

<details>
<summary><b>Why can't Edge be uninstalled normally outside the EEA?</b></summary>

Microsoft only lets you uninstall Edge in the European Economic Area, as part of complying with the EU Digital Markets Act. Everywhere else, including Switzerland, the UK and the US, Edge's uninstaller refuses. UDP runs ave9858's `UninstallEdge.ps1`, which starts Edge's own uninstaller in a way it accepts in every country. Up to version 0.1.12, UDP used AveYo's `Edge_Removal.bat`, which cannot remove Edge 120 or newer. See [docs/edge-removal.md](docs/edge-removal.md).
</details>

<details>
<summary><b>What is WebView2 and why is it kept?</b></summary>

WebView2 is a separate copy of the Edge engine that other apps use to show web content: Teams, Outlook, Widgets, many game launchers and installers. Removing it breaks those apps. UDP's Edge step only uninstalls the Edge browser, leaves WebView2 and its updater alone, and checks afterwards that WebView2 is still there. If it is not, UDP says so and how to get it back.
</details>

<details>
<summary><b>What should I do before I remove Edge?</b></summary>

- **Passwords and favourites:** export them in Edge, or let Edge sync them with your Microsoft account. They stay on the PC, but you cannot open them without Edge.
- **PDF files:** on most PCs Edge opens them. Firefox, Chrome and Brave can do that too: the first time you open a PDF afterwards, Windows asks which program to use.
</details>

<details>
<summary><b>Will Edge come back?</b></summary>

It can, after a major Windows feature update. Run UDP again: the Edge step skips itself when Edge is not installed. A few Windows links (some search results, widgets, help links) only open in Edge; without it, Windows says it needs an app to open them.
</details>

<details>
<summary><b>Why only one restart?</b></summary>

Several tools change settings that only apply after a restart. Restarting after each tool would interrupt the run, so UDP tells the tools that run by themselves not to restart and asks you once at the end. ShutUp10++ and a driver setup can offer a restart in their own window: choose later there. Should Windows restart in the middle anyway, UDP opens again after you sign in and offers to do the rest.
</details>

<details>
<summary><b>I removed an app and need it again, for example Microsoft 365 or OneNote.</b></summary>

Start UDP (v0.1.20 or newer) and click **Put apps back** on the first page. It lists what was uninstalled, and common apps that are missing on the PC. Tick what you want, and UDP installs it again.

OneNote often comes as a part of Microsoft 365 and is uninstalled with it, but it is free and also works alone. The old "OneNote for Windows 10" can only show notes since October 2025, so UDP installs today's OneNote instead. More in [docs/put-apps-back.md](docs/put-apps-back.md).
</details>

<details>
<summary><b>What do I lose without the NVIDIA App (NVCleanstall)?</b></summary>

DLSS Override, ShadowPlay (Instant Replay and recording) and Smooth Motion. NVIDIA Profile Inspector covers per-game driver settings and OBS Studio covers recording. You can install the NVIDIA App again at any time.
</details>

<details>
<summary><b>What are "managed" browser extensions?</b></summary>

With "Install privacy extensions" ticked, UDP sets the browser's own enterprise policy `ExtensionSettings` in `HKLM\SOFTWARE\Policies`. The browser installs the extensions by itself and shows "managed by your organization". That only means a policy is set on this PC; nothing is sent anywhere. UDP uses the mode `normal_installed`, so you can still disable the extensions.

- In Chrome, uBlock Origin no longer works (Manifest V2 was removed), so UDP installs uBlock Origin Lite.
- Brave already blocks ads with Shields, so extensions are off by default there.
</details>

<details>
<summary><b>Win11Debloat vs Bulk Crap Uninstaller: which removes what?</b></summary>

- **Win11Debloat** removes **Store (Appx) apps** that come with Windows (news, weather, games, but also Clock, Sticky Notes or Teams; UDP shows you the list first) and changes settings.
- **Bulk Crap Uninstaller** removes classic **desktop programs** (OEM tools, trial antivirus, old software) and cleans their leftovers.

They complement each other. UDP never uninstalls anything in BCU by itself.
</details>

<details>
<summary><b>My antivirus complains about the Edge removal step.</b></summary>

Edge removal scripts change protected parts of Windows, which some security products flag. The script UDP uses also starts Edge's uninstaller from a temporary copy of `cmd.exe` named `dllhost.exe` in `C:\Windows\SystemTemp`, which can look suspicious; it is deleted right afterwards. UDP only runs the exact file pinned in `tools.json`, checked by SHA256. If the step is blocked, it is marked as failed and the rest of the run continues.
</details>

<details>
<summary><b>Why are the tools in English when my Windows is not?</b></summary>

UDP's pages and step-by-step guides are in English and quote the tools' English button names, so UDP opens every tool in English too, whatever the language of Windows:

- **Win11Debloat:** started with `-Language en-US`.
- **ShutUp10++:** started with `/lang:en`, from its own command-line help.
- **Bulk Crap Uninstaller:** its `Language` setting is set to `en-US` before it starts.
- **Firefox:** UDP installs the English build.
- **Chrome and Brave:** English is set as their *recommended* language, so you can still choose another one in their settings.
- **Autoruns and NVCleanstall:** only exist in English.

Your Windows language itself is not changed.
</details>

<details>
<summary><b>Can I use ShutUp10++ silently?</b></summary>

Yes, with your own settings. O&O does not publish the file format, so UDP ships no settings file and invents no setting IDs. Run ShutUp10++ once in its window, set it up the way you like, and use *File > Export settings*. Next time, tick *Apply my exported settings silently* on UDP's ShutUp10++ page and choose that file. UDP keeps a copy of it for the times after that.
</details>

## Configuration

[`config/tools.json`](config/tools.json) holds every external source: name, description, official URL, winget ID, expected signer, integrity method, license and homepage, plus the browser extension IDs. Updating a link only requires editing this file. Three tools are pinned to one exact file, and their values belong together: `url`, `revision`, `revisionDate` and `sha256` for the Edge removal script; `tag`, `asset` and `sha256` for Win11Debloat and Bulk Crap Uninstaller. Each new version of them is tested before UDP uses it, so UDP can be some days behind.

## Development

```text
UDP.ps1               entry point: elevation, checks, wizard
Run-UDP.bat           double-click launcher
Get.ps1               one-liner bootstrap (verifies the release zip)
config/tools.json     every external source, ID, signer and checksum
config/apps.json      the apps UDP can put back, and where they come from
src/Start/Loader.ps1  first thing that runs as administrator: makes UDP's own folder and checks the files again
src/Core/             start, logging, downloads, integrity checks, winget, runner
src/Steps/            one file per tool, in execution order
src/UI/               WPF wizard and windows
ui/                   XAML window, pages, styles and logo
tests/                self-tests, also run in CI on every push and before every release
docs/                 one page per tool, order of operations, putting apps back, undo guide
```

Run the self-tests (they change nothing):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\tests\Test-UDP.ps1 -Online
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\tests\Test-Failures.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\tests\Test-Safety.ps1
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the coding rules, how to update a tool source and how releases are made.

## Roadmap

Planned for the next `v0.1.x` releases:

- [x] Edge removal: reliable result check (v0.1.1)
- [x] Edge removal: remove the leftover Edge shortcuts (v0.1.2)
- [x] Clearer step-by-step guides for the tools you work in (v0.1.3)
- [x] Autoruns: what is usually safe to switch off (v0.1.4)
- [x] Win11Debloat: choose exactly which apps to remove (v0.1.5)
- [x] Browser: replace Edge on the taskbar with the new browser (v0.1.6)
- [x] Browser: make it the default for every web file and link type (v0.1.7)
- [x] Before/after report after the restart (v0.1.8)
- [x] Edge removal that works with Edge 120 and newer (v0.1.13)
- [x] Report: RAM read like Task Manager, and a Measure again button (v0.1.14)
- [x] Win11Debloat: every option in its own window, and a faster start (v0.1.15)
- [x] Every tool in English, whatever the Windows language (v0.1.16)
- [x] Timings in the log, so a slow step can be pinned down (v0.1.17)
- [x] UDP shows itself at once, at the start and after the restart, and comes back in front when it needs you (v0.1.18)
- [x] The next tools are prepared in the background while you work in the current one (v0.1.19)
- [x] Put apps back, restoring the PC from UDP, instructions that stay on screen, downloads that survive a bad connection, and continuing a run after a restart (v0.1.20)
- [ ] Every app Win11Debloat can remove in *Put apps back*, what Windows updates changed, and restore points in the report (v0.1.21, written, not tested on a real PC yet)
- [ ] A safer start, tools pinned by their checksum, and results that only say what UDP has checked (v0.1.21, written, not tested on a real PC yet)

See the [CHANGELOG](CHANGELOG.md) for what each release changed.

## Credits

UDP only orchestrates other people's work. All credit for the tools goes to their authors:

- [Win11Debloat](https://github.com/Raphire/Win11Debloat) by Raphire (MIT)
- [O&O ShutUp10++](https://www.oo-software.com/en/shutup10) by O&O Software GmbH (freeware)
- [Bulk Crap Uninstaller](https://github.com/BCUninstaller/Bulk-Crap-Uninstaller) by Marcin Szeniak / Klocman ([bcuninstaller.com](https://www.bcuninstaller.com/), Apache-2.0)
- [UninstallEdge.ps1](https://gist.github.com/ave9858/c3451d9f452389ac7607c99d45edecc6) by ave9858 (CC0, public domain). Versions up to 0.1.12 used [Edge_Removal.bat](https://github.com/AveYo/fox) by AveYo.
- [NVCleanstall](https://www.techpowerup.com/nvcleanstall/) by TechPowerUp (freeware)
- [Autoruns](https://learn.microsoft.com/sysinternals/downloads/autoruns) by Mark Russinovich, Microsoft Sysinternals ([license](https://learn.microsoft.com/sysinternals/license-terms))
- [Mozilla Firefox](https://www.mozilla.org/firefox/), [Google Chrome](https://www.google.com/chrome/), [Brave](https://brave.com/)
- [uBlock Origin](https://github.com/gorhill/uBlock) and [uBlock Origin Lite](https://github.com/uBlockOrigin/uBOL-home) by Raymond Hill; [Privacy Badger](https://privacybadger.org/) by the EFF

## License

UDP's own code is released under the [MIT License](LICENSE).

Every tool UDP runs keeps its own license, and UDP downloads each one from its official source at run time; none of them is redistributed in this repository. When winget installs a package, UDP passes `--accept-package-agreements`: clicking Start on the summary page means you accept the license of each tool you selected.
