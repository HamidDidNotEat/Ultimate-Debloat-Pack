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
- **More than one run of UDP?** Each has its own restore point, and the list says which is which. The newest undoes only the last run; an older one undoes all runs since then.
- **Store apps** do not always come back, and some may not open at first. Start UDP again and use **Put apps back**.

UDP uses Windows' own System Restore for this. **Without UDP:** press Windows + R, type `rstrui` and choose the UDP restore point. **If Windows does not start normally,** use the recovery menu, as described next.

### If Windows has updated itself since then

Going back to a moment before a Windows update can end in a blue screen when it is started from inside Windows. [Microsoft documents this](https://learn.microsoft.com/windows/win32/sr/restore-points) for Windows 10 and says to use the recovery menu instead. UDP notices such an update and then restarts the PC into that menu:

1. Take a photo of the steps first: UDP cannot be open there.
2. In the blue menu, choose *Troubleshoot > Advanced options > System Restore*. The menu is in the language of Windows, and may ask for your keyboard first.
3. An encrypted drive asks for its recovery key. You find it at [aka.ms/myrecoverykey](https://aka.ms/myrecoverykey), for example on your phone.
4. Click *Next*, choose the UDP restore point, then *Next* and *Finish*.

By hand, you get to this menu by holding Shift while you click *Restart* in the Start menu, or with `reagentc /boottore` in Terminal (administrator) and a restart. The second way also works over Remote Desktop and in the window of a virtual machine. *Continue* leaves the menu without changing anything.

### Is the restore point still there?

Windows deletes restore points by itself: **all of them at once when their room is full**, and old ones after a while. Their room is often only 2 to 5% of the drive. On our test PC, one monthly Windows update filled it within minutes, and the restore point was gone 46 minutes after UDP had made it. So UDP

- raises that limit to 10% of the drive: at least 20 GB, at most 50 GB, and never more than half of what is free. It takes no space at once, but over time Windows can use all of it. The result of the restore point says what the limit was before. You can lower it under Start > *Create a restore point* > *Configure*.
- raises the maximum of Windows 11's *point-in-time restore* as well (*Settings > System > Recovery*). That feature uses the same room, is on by default on drives of 200 GB and more, and sets the limit back to its own maximum, 2% of the drive, after every start.
- looks at the end of the run whether the restore point still exists, and warns you if it does not.
- says so in the report after the restart, and on its first page every time you open it.

**Before you run UDP:** let Windows finish its updates (*Settings > Windows Update*, then Start > Power > *Update and restart*), and keep more than 20 GB free. The restore point then lasts longer, and going back is simpler.

If the restore point is gone, you can still undo single parts, as described below. Within about 72 hours there can be another way back: [point-in-time restore](https://learn.microsoft.com/windows/configuration/point-in-time-restore/) keeps the whole state of the PC, your own files included, and is started from the recovery menu under *Troubleshoot*.

## A removed app or program: put it back

UDP notes everything that gets uninstalled. Start UDP, click **Put apps back** on the first page and tick what you want back. Apps come back like new, without their old settings. More in [put-apps-back.md](put-apps-back.md).

## Tool by tool

| Tool | Undo |
|------|------|
| Win11Debloat | Run Win11Debloat again ([github.com/Raphire/Win11Debloat](https://github.com/Raphire/Win11Debloat)) and restore the registry backup it made. Removed apps: welcome page > **Put apps back**. |
| O&O ShutUp10++ | Open ShutUp10++ and use *Actions > Undo all changes*. |
| Bulk Crap Uninstaller | Welcome page > **Put apps back**. |
| Browser | Uninstall it from *Settings > Apps*. |
| Browser extension and language policies | Welcome page > **Revert browser policies created by UDP**, or `UDP.ps1 -RevertBrowserPolicies`. Only the entries UDP added, and nobody has changed since, are removed (see [browser.md](browser.md)). |
| Edge | Welcome page > **Put apps back**, or install it from [microsoft.com/edge](https://www.microsoft.com/edge). |
| NVCleanstall / NVIDIA driver | Install the standard driver from [nvidia.com/drivers](https://www.nvidia.com/drivers). Uninstall NVCleanstall from *Settings > Apps*. |
| Autoruns | Open Autoruns again and tick the entries you unticked. |

## What UDP leaves on the PC

- `%ProgramData%\UDP\logs\`: one log file per start, plus Win11Debloat's transcripts. UDP opens this folder for you: *Open the logs folder*, at the bottom left of its window. Logs and reports older than 90 days are deleted, except for the newest ones.
- `%ProgramData%\UDP\state.json`: the browser policies UDP created, so they can be reverted, tools that still have to be removed after a run, and how far your last run got. **Please do not delete it**: without it UDP cannot undo those policies, continue a run that was cut off or show your before/after report. `state.json.bak` is the version before it.
- `%ProgramData%\UDP\apps\`: the list of installed and uninstalled apps, for *Put apps back*, and the list from your last report, to compare with after Windows updates. They stay on your PC.
- `%ProgramData%\UDP\reports\`: your before/after reports.
- `%ProgramData%\UDP\ooshutup10.cfg`: your settings file for ShutUp10++, if you chose one.
- System Protection stays on, with the room for restore points described above, also in the settings of point-in-time restore.
- `%ProgramData%\UDP\TaskbarLayout.xml`: the file behind the taskbar policy, if you used that option. `DefaultAssociations.xml`: the same for the default apps, only from UDP 0.1.7 to 0.1.20.
- Programs you chose to keep: the browser, BCU in "Keep it installed" mode, NVCleanstall.

Everything else is deleted when UDP closes: UDP itself runs from `%ProgramData%\UDP-run-<random>`, downloads and portable tools are in `%ProgramData%\UDP\work`, and what they unpack is in `%ProgramData%\UDP\temp`. Everybody can read these folders, but only administrators can change them, because what is in them runs with administrator rights. You can delete `%ProgramData%\UDP` at any time, but revert the browser policies first if you want UDP to remove them for you.

If a folder or a file with one of these names was there before and was not made by an administrator, UDP does not use it: it renames it to `...not-trusted` and says so in the log.
