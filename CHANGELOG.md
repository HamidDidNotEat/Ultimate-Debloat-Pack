# Changelog

All notable changes to Ultimate Debloat Pack are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.21-test5] - 2027-01-01 - NOT TESTED

> **This is a test version, not tested on a real PC yet.** It passes UDP's own tests, but nobody has done a real run with it. Please use the [latest release](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/releases/latest): the start command installs that one.

Three reviewers went through all of test4, line by line. This version fixes what they found, and what they found when they checked the fixes. Most of it was in v0.1.20 too.

### Safer

- **UDP and its tools no longer run from a folder that other programs can change.** They used to run as administrator from the temporary folder of your account, so any program in that account could have swapped a file between the check and the start. Now everything is copied into a new folder that only administrators can change, and checked again there.
- **The same goes for everything UDP starts:** setups unpack into a protected folder instead of your temporary one, winget is started from the place only Windows can change, and an installed NVCleanstall or Bulk Crap Uninstaller only from a folder that other programs cannot change.
- **Win11Debloat and Bulk Crap Uninstaller are pinned** to the release UDP was tested with, by a checksum that is part of UDP. Before, UDP took the latest release and the checksum from the same page.
- **Win11Debloat could remove all its recommended apps without asking,** when UDP could not read its list of apps. Now it removes none then.
- **A folder in `C:\ProgramData` that no administrator has made is not trusted.** UDP moves it aside. And whatever `state.json` says, UDP only reverts policies in the places where it sets them itself, and only uninstalls tools that it does install for one run.
- **Signed in with an account that is not an administrator?** UDP then runs with the account whose password you gave, and would clean up that one. It now says so and lets you stop.
- Only the program that was checked is unpacked from an archive, not the files next to it.
- Releases are only published when all tests have passed, and carry proof of where they were built.

### UDP only says what it has checked

- **A tool that failed its safety check counts as failed,** with *Try again*. It was called skipped, and the last page said "All done".
- **The last page** says "All done" only when everything has worked, and only promises a restore point when there is one.
- **The report no longer takes credit for a restart.** RAM, processes and services are only called better when the PC was freshly started both times. What Windows does not say is left out instead of shown as zero, and UDP says so if Windows was not restarted at all.
- **Restore this PC** says which restore point undoes what: the last run, or several. A run that is continued keeps the restore point from its beginning.
- **The revert of the browser policies** leaves alone what somebody has changed since, names what Windows did not let go, and keeps to the dry run.
- Win11Debloat, Put apps back, the extensions, ShutUp10++ with your own file and removing Edge: each result says what was really found afterwards. If WebView2 is missing after removing Edge, UDP says how to get it back.

### Fixed

- **One error in a window closed UDP,** in the middle of a run too. Now it is written to the log, said once, and UDP stays open.
- **UDP could not start** when one entry in Windows' list of programs was damaged, and waited forever when Windows did not answer a question about the PC.
- **"Stop" and "Close it right now" ended only one program** and left the installer behind it running. UDP then started the same installation again, or the browser's own setup. Now UDP ends what the program has started too, and the run can be continued later.
- **Chrome or Firefox installed for your account only** was not found, so the step failed.
- **Win11Debloat 2026.12.28:** when one of its changes failed, UDP called the whole step failed. Without winget, its own window opened without its warnings.
- **Closing the report before it was ready** lost it, and so did a "No" to continuing a run. Now the first page has a button for it.
- **A tool that UDP installed for one run only** stayed on the PC when it could not be removed at once. UDP now tries again next time, and the last page names it.
- NVCleanstall: UDP went on while NVIDIA's setup was still working.
- A start that an antivirus or a company's rule stops now says so. So do Smart App Control and Windows versions that UDP does not support.
- Special letters in the output of tools, dates in some Windows languages, lines that were missing in the log, a program of yours that had the same name as a tool, small screens, and about forty smaller things.

### Added

- **Do it for real:** one button after a dry run.
- *Next* on the first page says what is missing, instead of being grey.
- The Edge page says what to do about passwords and PDF files first.
- Old logs and reports are deleted after 90 days. The newest ones stay.
- `tests/Test-Safety.ps1`, and tests in Turkish and Thai.

### Removed

- **The policy for the default apps.** Windows only follows it on PCs in a company domain. UDP opens the right page in Settings instead. The revert still removes the policy that an earlier version has set.

## [0.1.21-test4] - 2026-12-31 - NOT TESTED

> **This is a test version, not tested on a real PC yet.** It passes UDP's own tests, but nobody has done a real run with it. Please use the [latest release](https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/releases/latest): the start command installs that one.

### Added

- **Put apps back knows every app Win11Debloat can remove.** All 164 were checked against the Microsoft Store: UDP installs those that are still there, or opens their Store page where winget is not allowed to. *Show all apps* and the search also offer the ones that were removed before UDP kept a list.
- **Apps that cannot come back are marked before they are removed.** The Store no longer offers some old apps, such as Maps, Paint 3D or Skype. UDP does not tick them any more, and names the ones on your PC before Win11Debloat's own window opens.
- **The before/after report shows how much space restore points take**, because they can be the reason for less free space after a run.
- **After Windows updates,** UDP's first page lists the updates since your last report, names the apps, programs and startup entries that came or went since then, and says which update an app possibly came from.
- The last page names the apps that were uninstalled, and the result of Win11Debloat's own window names the ones you chose there.

### Fixed

- **Win11Debloat 2026.12.28:** UDP reads its new app list, so Copilot is handled as before and not offered as one of the apps to choose.
- **UDP's last page did not match what Win11Debloat had said,** because Win11Debloat counts every part of the widgets and also empty leftovers such as Dev Home. The last page now names them, so the numbers add up, and it counts like the first page.
- The report counted empty leftovers of discontinued apps, such as Dev Home, as installed apps.

## [0.1.20] - 2026-12-28

The biggest update so far. You can go back: *Restore this PC* undoes everything, *Put apps back* returns single apps. The instructions stay on screen while you work, every step says what it is doing, and many of the failures that seemed random are fixed.

### Added

- **Restore this PC.** A button on the first page goes back to the restore point from before UDP's changes: choose the moment, confirm, and Windows restarts and puts itself back. The window also says what comes back, what does not, and how to undo only a part. After the restore, UDP tells you whether it worked.
  - If Windows has updated itself since that moment, UDP restarts the PC into Windows' recovery menu instead and shows the steps for it. Microsoft advises this, because such a restore can end in a blue screen when it is started from inside Windows.
  - Restore points that Windows made after UDP's changes are marked: going back to them would undo nothing.
- **UDP asks you to let Windows finish its updates first** when one is being installed or waits for a restart.
- **The instructions stay on screen while you work in a tool.** They used to disappear when the tool opened. Now they stay in a blue window on the right side of the screen, in front of the others, and close together with the tool. The window is at eye level and blinks when it appears, so you cannot miss it. The tool's own window is moved aside if they overlap. The steps you do in Windows' settings are shown the same way.
- **Every step says what it is doing**, in a small grey line under its name, such as "Installing Mozilla Firefox (0:45)". The line turns blue when it is your turn, so a step that waits for you no longer looks as if it were stuck.
- **Your settings file for ShutUp10++** can be chosen with a button. UDP checks it, says how many settings are in it, and keeps a copy for next time. Before, it had to be saved under a fixed name in UDP's folder, which did not work with the start command.
- **Open the logs folder**, a button that is always there at the bottom left. The folder is hidden in Windows.
- The first page now says how to come back: opening UDP again with the same command is the way to the logs, *Put apps back* and *Restore this PC*.
- **Put apps back.** UDP now notes every app and program that gets uninstalled, by its own tools or in another way. *Put apps back* on the first page lists them and installs the ticked ones again from their official source.
  - Common apps that are missing on the PC are offered too, such as Microsoft 365, OneNote, the Microsoft Store, WebView2 or the Xbox parts that games need. This helps when something was uninstalled before UDP kept a list.
  - The old "OneNote for Windows 10", which can only show notes since October 2025, comes back as today's OneNote. Microsoft 365 comes back with the same edition and languages.
  - See [docs/put-apps-back.md](docs/put-apps-back.md).
- **You choose which apps go.** With Win11Debloat's recommended settings, UDP now shows the recommended apps it finds on this PC, each with a tick box, before anything is removed. The page used to say "games, news, weather and similar", but the list also has Clock, Sticky Notes, To Do, Teams, Spotify and others.
- **A run can be continued.** UDP saves every step as it goes. If Windows restarts in the middle, UDP opens again after the sign-in and offers to do the steps that are left.
- **"Try again"** when a step or the restore point fails.
- **Progress and a way out.** The Run page shows how far a download is, with a button to skip it. If a tool opens no window, or shows no sign of life, UDP offers to stop waiting.
- **New result "Partial"** for a step that finished although some of its changes did not work. UDP names the apps that are still there.
- `tests/Test-Failures.ps1` checks all of this with a small web server that misbehaves on purpose.

### Fixed

- **Windows could delete the restore point without anybody noticing.** It deletes all of them at once when their room is full, and one monthly Windows update can fill it. UDP now gives them more room (10% of the drive, between 20 and 50 GB, at most half of what is free), also in the settings of Windows 11's point-in-time restore, which would otherwise take that room back after the next start. It checks at the end of the run and every time it opens whether its restore point still exists, and warns you if it does not.
- **Win11Debloat's own window:** UDP only knew that it was opened and closed. It now reads what Win11Debloat did, checks that the apps are gone, and says so if you closed it without applying anything.
- **Default browser:** UDP opens the browser's own page in Settings, calls it what Windows calls it ("Firefox", not "Mozilla Firefox"), and goes on by itself as soon as it is the default. The steps are shown in UDP's own window first, like those of every tool.
- **Downloads that broke off were taken for complete**, failed the safety check, and the tool was skipped. A file now counts only when every byte has arrived; a broken download continues where it stopped, a server that is silent for 30 seconds is asked again, and a damaged file is downloaded once more.
- **GitHub's limit of 60 requests an hour** could stop Win11Debloat, Bulk Crap Uninstaller and the start command. The latest versions are now found without it.
- **The start command** no longer falls back to an unchecked copy of the main branch, tries again when a download fails, and uses a new folder for every start.
- **winget errors that pass by themselves** are tried once more. That includes the "internal error" winget gives when another program uses it at the same moment: UDP took it for "there is no winget" until it was opened again, and could have removed a tool of yours after the run, thinking that it had installed it itself.
- **Win11Debloat's own window never opened** on PCs without winget.
- **Two open UDPs deleted each other's files.** Only one can be open now.
- **No internet at the start** switched the steps off for good. They now come back as soon as the PC is online, and the summary names the ones that are waiting.
- **Two runs before one restart:** the before/after report only showed what the second one changed. It now shows both.
- **Default browser:** the policy UDP used only works on PCs joined to a company domain, so on other PCs nothing happened. UDP opens Settings there.
- ShutUp10++'s guide warns about its "Restart Windows" button.
- A double-click on Next could start the run. The window did not fit small screens. Bulk Crap Uninstaller could not be unpacked under some user names. Closing UDP during a run skipped the cleanup. The revert left empty registry keys behind. A dry run said that the browser was installed. A button pressed twice could answer the next question too, so a tool was skipped by itself.

### Changed

- `C:\ProgramData\UDP` can only be changed by administrators, because UDP starts from there after a restart.
- The one-time task is now called `\UDP\Open UDP after the restart` and is created when a run starts.
- A tool that ends at once without showing a window counts as failed.

## [0.1.19] - 2026-12-05

### Changed

- **Less waiting between tools.** While a step runs (Win11Debloat, or you working in ShutUp10++), UDP now prepares the tools of the next steps in the background: it downloads and checks ShutUp10++ and Autoruns, and downloads, checks and unpacks Bulk Crap Uninstaller in *Run once* mode. When their step starts, they are usually ready. Before, each tool was downloaded and unpacked only when its step started (for BCU: 100 MB plus about 8 seconds of unpacking).
  - Only work that changes nothing on the PC is done ahead: never a winget install or a setting.
  - **Checked twice:** right before a prepared tool runs, UDP checks again that every file in its program folder is exactly as it was when it was verified (SHA256 of each file, and no file added). If anything changed, the step is skipped for safety.
  - If a tool is still being prepared, its step waits for it; if preparing failed, the step gets the tool itself, as before.
  - The background thread starts after the "before" measurement, so it does not count in the before/after report, and its log lines start with `[background]`.

## [0.1.18] - 2026-12-05

### Changed

- **UDP shows itself at once.** After you accept the administrator prompt, a small "UDP is starting" window appears straight away, while UDP loads and checks the PC; it closes when UDP's window is ready. Before, nothing was on screen for several seconds, longer on a new or busy PC.
- **Checking the PC is about a second faster.** The processor type (x64 or ARM) is read from the registry instead of asking WMI, which took a second or more.
- **After the restart, the report comes back sooner.** UDP starts 10 seconds after you sign in instead of a minute, shows the "UDP is starting" window at once, and removes its one-time task with `schtasks.exe` instead of a PowerShell module that can take several seconds to load right after sign-in.
- **The report window no longer freezes while it waits.** It used to ask Windows for the processor load every 5 seconds in a way that took about a second each time (and several seconds for the first reading after a restart), and the window could not respond meanwhile. These readings now come from the raw performance counters, on a background thread.
- **UDP comes back in front when it needs you.** When you close a tool, or when the next guide or question appears, UDP's window is restored if it was minimized and brought in front of other windows. Before, the next guide could wait hidden behind other windows.

## [0.1.17] - 2026-12-05

### Added

- **The log now shows where the time goes.** Until now, a slow run could not be told apart from long work in the tools' windows.
  - For each tool you work in (Win11Debloat's own window, ShutUp10++, Bulk Crap Uninstaller, NVCleanstall, Autoruns): how long it took to show its window, and how long it stayed open. If a tool shows no window after 30 seconds, the log says so.
  - When UDP's own window appears: how long that took, split into PowerShell's start, loading UDP and checking the PC.
  - For tools that run by themselves (Win11Debloat's recommended settings, winget installs, Edge removal): how long each one ran.
  - UDP sees the windows through Windows UI Automation, which is part of .NET. Nothing is compiled at run time, and window titles are not written to the log.

## [0.1.16] - 2026-12-05

### Changed

- **Every tool opens in English, like UDP, whatever the language of Windows.** On a PC set to another language, the tools used to open in that language while UDP and its guides are in English, so the button names in the guides did not match what you saw.
  - **Win11Debloat:** started with `-Language en-US`, in its own window and with the recommended settings.
  - **O&O ShutUp10++:** started with `/lang:en`, the switch from its own command-line help.
  - **Bulk Crap Uninstaller:** its `Language` setting is set to `en-US` before it starts. With *Keep it installed*, your other BCU settings are kept.
  - **Chrome and Brave:** English is set as their *recommended* language (policy `ApplicationLocaleValue`), so they open in English and you can still choose another language in their settings. *Revert browser policies created by UDP* removes it.
  - **Firefox** was already installed in English. Autoruns and NVCleanstall only exist in English.
- Your Windows language itself is not changed.

## [0.1.15] - 2026-12-04

### Changed

- **Win11Debloat can open in its own window.** On the Win11Debloat page, choose *Choose everything yourself in Win11Debloat's own window*: UDP shows a short guide, opens Win11Debloat's window and waits until you close it. You see every app and every setting, with Raphire's own descriptions, in your Windows language (Win11Debloat has 13 languages). UDP's own list only showed a selection of Win11Debloat's options.
- *Recommended settings* stays the default and still runs by itself without a window. A box chooses whether it also removes Win11Debloat's recommended selection of apps.
- **UDP starts faster.** It no longer downloads Win11Debloat at start-up to build its app list: Win11Debloat is downloaded when the run reaches its step.
- UDP keeps only Windows PowerShell's own module folders, as Win11Debloat's own launcher does, so modules from PowerShell 7 cannot get in the way.

### Removed

- UDP's own list of Win11Debloat options and its app list. Both are in Win11Debloat's own window, complete and up to date.

## [0.1.14] - 2026-12-04

### Fixed

- **The before/after report showed less RAM saved than the PC really saved.** Right after a debloat, Windows keeps working in the background for a few minutes (search index, antivirus scan of the changed files, finishing app removals) and that holds RAM, so the "after" figure was taken too early and was too high. UDP now waits until the processor has been calm for 30 seconds instead of 15, and uses the middle value of the RAM readings of those 30 seconds, so a short spike does not count.
- RAM in use is now read the way Task Manager shows it (*In use*, without the modified list), so the report matches what you see there. The "before" figure is the middle value of 3 readings.

### Added

- **Measure again** button in the report: it reads the RAM for 30 seconds, measures everything again and saves a new report. Use it when Windows was still busy at the first measurement. It is also offered when you open the last report from the welcome page.

## [0.1.13] - 2026-11-13

### Fixed

- **Edge removal works with current versions of Edge.** AveYo's `Edge_Removal.bat`, which UDP used until now, cannot remove Edge 120 or newer: Edge's uninstaller refuses outside the European Economic Area, the script still prints "EDGE REMOVED!", and UDP then reported the step as failed. UDP now uses ave9858's `UninstallEdge.ps1` (public domain), pinned to its revision of 27 October 2026 and checked against its SHA256. It runs Edge's own uninstaller in a way the uninstaller accepts in every country, and it does not touch WebView2 or Edge Update.
- The 5-minute wait added in 0.1.1 was based on a wrong diagnosis: Edge was not being removed at all. UDP still waits, because Edge's uninstaller can still be finishing when the script returns, but no longer when the script stops with an error.
- **If an earlier UDP version ran the Edge step on your PC**, Edge is most likely still installed, and opening it shows a tiny empty window: that is the link redirect AveYo's script installs. Run the Edge step of 0.1.13 to finish the removal. The redirect itself (`C:\Scripts\OpenWebSearch.cmd`) is left as it is; [docs/edge-removal.md](docs/edge-removal.md#leftovers-from-udp-0112-and-earlier) explains how to remove it.

### Changed

- When Edge removal fails, the log ends with the last lines of Edge's own uninstaller log, so the reason is visible.
- Your antivirus may report `dllhost.exe` in `C:\Windows\SystemTemp` during Edge removal: it is the script's temporary copy of `cmd.exe`, deleted right afterwards. The Edge page says so.

### Removed

- The "Widgets" and "Gaming Services" options on the Edge removal page. They only existed in AveYo's script. Win11Debloat's recommended settings already turn widgets off.

## [0.1.12] - 2026-11-07

### Fixed

- **Win11Debloat and Bulk Crap Uninstaller failed with "The term 'Get-FileHash' is not recognized" on some Windows builds** (seen on Windows 11 build 26300). In Windows PowerShell, `Get-FileHash` is a script function of a Windows module rather than a built-in command, and that build does not have it. UDP and the one-liner's `Get.ps1` now calculate SHA256 checksums with .NET directly, which works on every Windows version. The same problem also stopped the Win11Debloat app list from loading at start-up.

## [0.1.11] - 2026-11-07

### Fixed

- **The privacy extensions on the browser page are readable.** Each one now says what it does, for example "uBlock Origin Lite: blocks ads and trackers", instead of showing its store ID in brackets, which looked like random letters. The ID still appears when you point at an extension, and in the log.
- **No more ticked-but-greyed extensions.** When "Install privacy extensions" is unticked, the extension list and its explanation are hidden. Before, the extensions stayed ticked but greyed out, as if they would be installed.

## [0.1.10] - 2026-11-05

### Changed

- The disclaimer (README and welcome page) no longer asks you to test UDP in a virtual machine first. It still says that UDP changes system settings, that it creates a restore point first, and that some changes cannot be undone by UDP itself. The "I agree" checkbox no longer mentions a VM snapshot.

## [0.1.9] - 2026-11-05

### Added

- **A short start command and a website.** Start UDP with `irm https://hamiddidnoteat.github.io/udp | iex`, or visit https://hamiddidnoteat.github.io for the command (with a copy button), screenshots and links. The short command loads the same `Get.ps1` from this repository, so the download is still checked against the release's `SHA256SUMS`.

### Changed

- The README, the release notes and `Get.ps1` show the short command. The long GitHub command still works.

## [0.1.8] - 2026-11-05

### Added

- **Before/after report.** When a run starts, UDP measures the PC: running processes, RAM in use, running services, startup entries, desktop programs, Store apps and free disk space. After the restart it opens once by itself (a one-time task at the next sign-in that removes itself), waits until Windows has settled, measures again and shows what changed. Reports are saved in `%ProgramData%\UDP\reports` (JSON and text).
- The summary page has an option to turn the report off.
- The welcome page shows when UDP last ran, with a button to open its report, and explains why `%ProgramData%\UDP\state.json` must not be deleted.

## [0.1.7] - 2026-11-05

### Added

- **The new browser becomes the default for every link and file type it registers** (for example http, https, .html, .pdf, .svg, .webp), not only for web links. UDP uses Windows' default associations policy (the method documented for organisations) with every association marked `Suggested`, so Windows applies it once, at the next sign-in, and you can still choose other default apps later.
- A clear explanation on the browser page of how the taskbar and default apps options work, and how to remove them.
- Available on Windows 11 22H2 or later, on Pro, Enterprise and Education. On Windows Home, or with the option unticked, UDP opens Settings > Default apps as before.
- "Revert browser policies created by UDP" also removes this policy.

## [0.1.6] - 2026-11-05

### Added

- **Edge is replaced by the new browser on the taskbar.** UDP sets the taskbar layout policy built into Windows (the method documented for organisations): Edge's pin is removed, and File Explorer, the new browser and the Microsoft Store are pinned. Windows applies it at the next sign-in. Every pin can still be unpinned, and Windows does not put it back.
- Available on Windows 11 24H2 from build 26100.4484, 22H2/23H2 from build 22621/22631.5549, and later. On older versions the option is unavailable.
- "Revert browser policies created by UDP" also removes this taskbar policy.

## [0.1.5] - 2026-11-05

### Added

- **Choose which apps Win11Debloat removes.** The Win11Debloat page lists the apps found on this PC, from Win11Debloat's own list in the release that will run, grouped by its recommendation: safe to remove, optional, not recommended. The list starts with Win11Debloat's recommended selection; "Recommended selection" and "Select none" reset it, and apps that are not installed can be shown too. Point at an app to see what it is.
- Recommended settings work with your own app choice: UDP then runs Win11Debloat with `-RunDefaultsLite -RemoveApps -Apps <your list>`.

### Changed

- The custom options no longer include "Remove the default selection of apps" and "Remove the Xbox app and Xbox Game Bar": the app list covers both.
- Microsoft Edge is never offered in the app list. UDP's own Edge removal step handles it.
- Win11Debloat is downloaded and verified once, when UDP starts, and reused for the run.

## [0.1.4] - 2026-11-05

### Added

- **Autoruns guide: what is usually safe to switch off** (chat apps and game launchers you open yourself, music apps, unused cloud sync, meeting apps, update checkers of rarely used apps, leftovers) **and what to leave on** (hardware makers' software, security software, anti-cheat, drivers, anything you do not recognise).

## [0.1.3] - 2026-11-05

### Changed

- **Clearer guides before each tool opens.** The guides for ShutUp10++, Bulk Crap Uninstaller, NVCleanstall and Autoruns now have headings, numbered steps, a "Do I need to save?" answer and what to do when you are done. For example, Autoruns has no Save button: unticking an entry is enough.
- The guides are shown formatted (headings, numbered steps, highlighted notes) in a wider panel, and the log folds away while a guide is open.

## [0.1.2] - 2026-11-05

### Added

- **Edge removal cleans up Edge's shortcuts.** Once Edge is gone, UDP removes the **Microsoft Edge** shortcuts left on the desktop (yours and the all-users one) and in the Start menu. They only opened a small empty window. Only shortcuts pointing to Edge's `msedge.exe` are removed.
- Running UDP again on a PC where Edge was already removed now cleans up those leftover shortcuts too.

## [0.1.1] - 2026-11-05

### Fixed

- **Edge removal no longer reports "Failed" when Edge was removed.** Edge's own uninstaller keeps running in the background after AveYo's script ends, and UDP checked too early. UDP now waits up to 5 minutes for it to finish, then checks both Edge's entry in *Settings > Apps* and `msedge.exe`. When something is really left, the log says exactly what.
- Terminal colour codes printed by some tools no longer appear as garbage characters in the log.

## [0.1.0] - 2026-11-05

First public release.

### Added

- **Wizard:** WPF wizard driven by Windows PowerShell 5.1, with a welcome page and disclaimer, one page per tool, a summary, a run page with progress and an embedded log panel, and a results page with a single restart.
- **Runner:** steps run in a background runspace, so the window stays responsive. A failed step asks whether to continue or stop instead of ending the run.
- **Dry-run mode** (`-DryRun` or the welcome-page checkbox).
- **Restore point** before any change. System Protection on the system drive is switched on if needed, and the 24-hour restore point limit is handled.
- **Steps:** Win11Debloat (recommended defaults or custom options, never `-ForceRemoveEdge`), O&O ShutUp10++ (its own window, or silent with your exported file), Bulk Crap Uninstaller (interactive, run once or keep installed), alternative browser (Firefox, Chrome or Brave, optional privacy extensions through the `ExtensionSettings` policy, with a revert option), Edge removal with AveYo's script (WebView2 always kept), NVCleanstall (NVIDIA GPUs only) and Autoruns.
- **`config/tools.json`:** the single file with every source, winget ID, expected signer and integrity method.
- **Verification:** Authenticode signer checks for signed tools; SHA256 checks for Win11Debloat (release `SHA256SUMS`), Bulk Crap Uninstaller (GitHub asset digest) and the pinned Edge removal script.
- **Launchers:** `Run-UDP.bat`, and `Get.ps1` for the one-liner, which verifies the release zip against its `SHA256SUMS`.
- **Repository:** logo, README with badges, contributing guide, security policy, code of conduct, issue and pull request templates, test workflow on every push, and release notes taken from this changelog.
- **Documentation:** one page per tool, order of operations and an undo guide.
- **Tests:** `tests/Test-UDP.ps1` checks syntax, encoding, config, XAML, online compatibility and a headless dry run.

### Known issues

Found during the first virtual machine test, planned for the next releases:

- Edge removal can report "Failed" although Edge was removed: the result is checked before Edge's own uninstaller has finished.
- Edge shortcuts (desktop, Start menu) stay behind after Edge removal and open an empty window.

[Unreleased]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.20...HEAD
[0.1.20]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.19...v0.1.20
[0.1.19]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.18...v0.1.19
[0.1.18]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.17...v0.1.18
[0.1.17]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.16...v0.1.17
[0.1.16]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.15...v0.1.16
[0.1.15]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.14...v0.1.15
[0.1.14]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.13...v0.1.14
[0.1.13]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.12...v0.1.13
[0.1.12]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.11...v0.1.12
[0.1.11]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.10...v0.1.11
[0.1.10]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.9...v0.1.10
[0.1.9]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.8...v0.1.9
[0.1.8]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.7...v0.1.8
[0.1.7]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.6...v0.1.7
[0.1.6]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/HamidDidNotEat/Ultimate-Debloat-Pack/releases/tag/v0.1.0
