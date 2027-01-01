# Win11Debloat

- **Author:** Raphire
- **Source:** <https://github.com/Raphire/Win11Debloat> (MIT license)
- **How UDP gets it:** the GitHub release that this version of UDP was tested with (2026.12.28-r2), downloaded when the run reaches this step and checked against the SHA256 in `config/tools.json`. There is no winget package, and the script is not Authenticode-signed. Until version 0.1.20, UDP took the latest release and the checksum published with it: whoever could change the one could change the other too.
- **Log:** Win11Debloat's own transcript goes to `%ProgramData%\UDP\logs\Win11Debloat`, in a folder for each run.

## What it does

Win11Debloat removes preinstalled Store (Appx) apps and applies registry tweaks for privacy and usability: telemetry, ads, suggestions, Bing in search, Copilot, Recall and more. It works on Windows 11 and Windows 10; options that only exist on one version are skipped automatically.

## Two ways to run it

### Recommended settings (default)

UDP runs Win11Debloat by itself, with no window, using its own default preset (`Config/DefaultSettings.json`). Its output is streamed into UDP's log panel. The preset:
- turns off telemetry and targeted ads, tips and suggestions, lock screen tips and Edge ads
- turns off Bing web results and Store suggestions in search
- turns off Copilot, Recall, Click to Do and the AI service auto-start
- turns off widgets and hides the Chat icon
- shows file extensions and hides 3D Objects
- turns off network access during Modern Standby

With **Also remove the apps Win11Debloat recommends removing** ticked (the default), it also removes preinstalled apps. The recommended list has about 80 apps: news, weather, games and social apps, but also Clock, Sticky Notes, Microsoft To Do, Teams, Sound Recorder, Quick Assist and Spotify. During the run, UDP shows the ones that are on this PC, each with a tick box, and passes only the ticked ones to Win11Debloat. **Keep all apps** applies the settings and removes none.

The Copilot app and the widgets are not in that list: turning them off is part of the recommended settings, and that removes them too. If Copilot was installed for one user only, Win11Debloat cannot remove it at once: it then goes at the next sign-in, and UDP says so.

Afterwards UDP looks which of these apps are still there. If one is, or if a setting could not be applied, the step ends as **Partial** and names it.

If UDP cannot read Win11Debloat's app list, it cannot show you which apps would go. Then no app is removed, and UDP says so.

| Choice | Arguments |
|--------|-----------|
| Recommended settings and the apps you ticked | `-Silent -RunDefaultsLite -RemoveApps -Apps <ids> -Language en-US` |
| Recommended settings, no app removal | `-Silent -RunDefaultsLite -Language en-US` |

### Win11Debloat's own window

UDP opens Win11Debloat's own window and waits until you close it. You see every app and every setting, with Raphire's descriptions, in English like UDP's guide. Before it opens, UDP shows a short guide:

1. On the first page, leave **Current User** selected, then click **Default Mode** to start from Win11Debloat's recommended choices, or **Custom Mode** to choose everything yourself.
2. **App Removal:** tick the apps to remove. Leave Microsoft Edge alone: UDP's Edge removal step handles it.
3. **System Tweaks:** tick the settings to change. Do not tick *Forcefully uninstall Microsoft Edge*.
4. **Deployment Settings:** untick *Create a system restore point*, because UDP already created one. Leave *Create a registry backup* ticked.
5. Click **Apply Changes** and wait until Win11Debloat shows *Completed Successfully*.
6. Close Win11Debloat's window. UDP then continues with the next step.

These instructions stay on screen next to Win11Debloat. When you close it, UDP reads what Win11Debloat wrote into its log and looks itself whether the apps are gone. It names what did not work, also when Win11Debloat reports success.

How UDP starts it: `powershell.exe -WindowStyle Minimized -File Win11Debloat.ps1 -Language en-US -LogPath <log folder>`. Win11Debloat opens its window when it gets no option other than its *control* parameters (`-Language`, `-LogPath`, `-WhatIf` and a few others), and exits when the window is closed. Its console starts minimized, as Win11Debloat's own launcher does: it shows details while Win11Debloat works and closes with it.

## Language

UDP passes `-Language en-US` in both modes, so Win11Debloat is in English like UDP and its guide, whatever the language of Windows. Without it, Win11Debloat follows the Windows display language (it has 13 languages). UDP does not change the language saved in Win11Debloat's own settings.

## Before it runs

UDP reads the parameter list of the downloaded `Win11Debloat.ps1`. If it does not know one of the options that UDP uses, Win11Debloat is not started and the step fails: without its main options it would open its window in a run that nobody can see. Before UDP moves to a newer release, the self-tests check its options, its exit codes, the lines UDP reads in its output, its app list, and every button name in UDP's guide.

## Switches UDP never passes

- `-RunDefaults`: it removes every recommended app without asking.
- `-ForceRemoveEdge`: UDP's own Edge removal step handles Edge, with ave9858's `UninstallEdge.ps1` (see [edge-removal.md](edge-removal.md)). Win11Debloat's option uses an older form of the same method, without the step ave9858 added in October 2026 for current Windows versions.
- `-CreateRestorePoint`: UDP has already created one. The default preset still asks for a restore point, but Win11Debloat skips it when one was made in the last 24 hours.
- `-CLI`, `-Sysprep`, `-User`, `-Config`, `-RunSavedSettings`: not used by UDP.

Win11Debloat has no reboot prompt. With the recommended settings it restarts Explorer at the end, so the screen may flicker. UDP makes sure Explorer is running again afterwards.

## Dry run

- **Recommended settings:** UDP passes `-WhatIf`, Win11Debloat's own preview mode. It prints what it would change and changes nothing. The recommended apps found on this PC are only written to the log.
- **Own window:** UDP downloads and checks Win11Debloat, then logs the command it would run. The window is not opened.

## Risks

- A removed app is gone until you put it back.
- Some tweaks hide features you might use (widgets, Copilot, Start recommendations).

## How to undo

- Win11Debloat saves a registry backup before it changes anything. Run Win11Debloat again and use its restore-backup option.
- Removed apps: start UDP and click [Put apps back](put-apps-back.md) on the first page.
- Or use the System Restore point UDP created at the start.
