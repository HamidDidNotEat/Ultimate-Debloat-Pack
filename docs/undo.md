# How to undo UDP's changes

## Everything at once: Restore this PC

UDP creates a restore point named **"UDP (Ultimate Debloat Pack) <date> <time>"** before it changes anything. If System Protection was off on the system drive, UDP turns it on first.

1. Save your work in other programs.
2. Start UDP and click **Restore this PC** on the first page (from v0.1.20).
3. Choose the moment to go back to and click **Restore...**. Windows restarts and puts itself back. This takes 10 to 30 minutes: do not switch the PC off meanwhile.

![The window "Restore this PC"](images/restore.png)

- **Comes back:** Windows' settings, drivers and uninstalled desktop programs.
- **Goes away:** programs and updates installed after that moment, such as the browser UDP installed.
- **Stays as it is:** your documents, pictures and other files of your own.
- **Store apps** do not always come back, and some may not open at first. Start UDP again and use **Put apps back**.

UDP uses Windows' own System Restore for this. **Without UDP:** press Windows + R, type `rstrui` and choose the UDP restore point. **If Windows does not start normally:** boot into the recovery environment (hold Shift while clicking Restart) and choose *Troubleshoot > Advanced options > System Restore*.

### Is the restore point still there?

Windows deletes restore points by itself: **all of them at once when their room is full**, and old ones after a while. Their room is often only a few percent of the drive, and removing apps or one large Windows update can fill it. So UDP

- raises that limit to 10% of the drive (at least 10 GB, but never more than half of what is free). It is only a limit: it takes no space by itself. You can change it under Start > *Create a restore point* > *Configure*.
- looks at the end of the run whether the restore point still exists, and warns you if it does not.
- says so in the report after the restart, and on its first page every time you open it.

**Keep more than 20 GB free.** Windows 11 has a second feature, [point-in-time restore](https://learn.microsoft.com/windows/configuration/point-in-time-restore/), which is on by default on drives of 200 GB and more. It shares the same room, sets the limit to 2% of the drive, and removes the oldest restore points while 20 GB or less are free. You find it under *Settings > System > Recovery*, where you can also raise its maximum usage. It is a second way back, too: it keeps the state of the PC, your files included, for about 72 hours.

If the restore point is gone, you can still undo single parts, as described below.

## A removed app or program: put it back

UDP notes everything that gets uninstalled. Start UDP, click **Put apps back** on the first page and tick what you want back. Apps come back like new, without their old settings. More in [put-apps-back.md](put-apps-back.md).

## Tool by tool

| Tool | Undo |
|------|------|
| Win11Debloat | Run Win11Debloat again ([github.com/Raphire/Win11Debloat](https://github.com/Raphire/Win11Debloat)) and restore the registry backup it made. Removed apps: welcome page > **Put apps back**. |
| O&O ShutUp10++ | Open ShutUp10++ and use *Actions > Undo all changes*. |
| Bulk Crap Uninstaller | Welcome page > **Put apps back**. |
| Browser | Uninstall it from *Settings > Apps*. |
| Browser extension and language policies | Welcome page > **Revert browser policies created by UDP**, or `UDP.ps1 -RevertBrowserPolicies`. Only the entries UDP added are removed (see [browser.md](browser.md)). |
| Edge | Welcome page > **Put apps back**, or install it from [microsoft.com/edge](https://www.microsoft.com/edge). |
| NVCleanstall / NVIDIA driver | Install the standard driver from [nvidia.com/drivers](https://www.nvidia.com/drivers). Uninstall NVCleanstall from *Settings > Apps*. |
| Autoruns | Open Autoruns again and tick the entries you unticked. |

## What UDP leaves on the PC

- `%ProgramData%\UDP\logs\`: one log file per run, plus Win11Debloat's transcript. UDP opens this folder for you: *Open the logs folder*, at the bottom left of its window.
- `%ProgramData%\UDP\state.json`: the browser policies UDP created, so they can be reverted, and how far your last run got. **Please do not delete it**: without it UDP cannot undo those policies, continue a run that was cut off or show your before/after report.
- `%ProgramData%\UDP\apps\`: the list of installed and uninstalled apps, for *Put apps back*. It stays on your PC.
- `%ProgramData%\UDP\reports\`: your before/after reports.
- `%ProgramData%\UDP\ooshutup10.cfg`: your settings file for ShutUp10++, if you chose one.
- System Protection stays on, with the room for restore points described above.
- `%ProgramData%\UDP\TaskbarLayout.xml` and `DefaultAssociations.xml`: the files behind the taskbar and default apps policies, if you used those options.
- Programs you chose to keep: the browser, BCU in "Keep it installed" mode, NVCleanstall.

Everything else (downloads, portable tools) lives in `%TEMP%\UDP` and is deleted at the end of the run. Everybody can read `%ProgramData%\UDP`, but only administrators can change it, because UDP starts from there after a restart. You can delete it at any time, but revert the browser policies first if you want UDP to remove them for you.
