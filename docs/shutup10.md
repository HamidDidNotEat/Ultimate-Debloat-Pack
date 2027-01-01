# O&O ShutUp10++

- **Author:** O&O Software GmbH
- **Source:** <https://www.oo-software.com/en/shutup10> (freeware)
- **How UDP gets it:**
  - First choice: the vendor's direct download `https://dl5.oo-software.com/files/ooshutup10/OOSU10.exe`. It must be Authenticode-signed by **O&O Software GmbH**. A copy that is not is deleted and downloaded once more, then winget is tried; it is never run. If that does not work either, the step fails and offers *Try again*.
  - Fallback: winget package `OO-Software.ShutUp10`, uninstalled again at the end.
  - It is portable, so the direct download leaves nothing installed. Set `preferredSource` to `"winget"` in `config/tools.json` to try winget first.

## What it does

ShutUp10++ shows Windows privacy, telemetry and app-permission settings as a list of switches. Each setting carries a recommendation:

- **Green (recommended):** safe for almost everyone.
- **Yellow (limited recommendation):** read the description first.
- **Red (not recommended):** can turn off features you use (for example parts of Windows Update, OneDrive or the Store).

## Modes in UDP

**GUI (default).** UDP shows a short guide, opens ShutUp10++ in English, and continues automatically when you close it. Suggested use:
1. *Actions > Apply only recommended settings*.
2. Optionally review the yellow items one by one.
3. If ShutUp10++ offers to create a restore point, you can decline: UDP already made one.
4. Close ShutUp10++ with the X. If it offers its Premium edition, click *No, thanks*. If it says that a restart is needed, do **not** click *Restart Windows*: UDP restarts once, at the end. UDP continues automatically.

These steps stay on screen next to ShutUp10++ while you use it:

![The instructions next to the tool](images/instructions.png)

**Do I need to save?** No. Each switch is applied as soon as you click it; there is no Save button.

**Silent (with your own settings).** UDP runs `OOSU10.exe <your file>.cfg /quiet`, the syntax that ShutUp10++ writes into the header of the files it exports.

1. Run UDP once with ShutUp10++ in GUI mode, or run `OOSU10.exe` yourself, and set everything up the way you like.
2. Use *File > Export settings* and save the file, in your documents for example.
3. Next time, tick **Apply my exported settings silently** on UDP's ShutUp10++ page and click **Choose file...**.

UDP checks that it is a settings file of ShutUp10++ and says how many settings are in it. It keeps a copy in `%ProgramData%\UDP`, so the file is still there next time, also when you start UDP with the short command. *Remove this file* deletes that copy. If you did not choose a file, UDP also uses `config\ooshutup10.cfg` in its own folder, for people who keep their own copy of UDP.

You cannot drag the file onto UDP: Windows blocks that for programs that run as administrator, and UDP does not weaken that protection.

O&O does not publish the settings file format or the list of setting IDs, so UDP **does not ship a settings file** and invents nothing.

## Language

UDP starts ShutUp10++ with `/lang:en`, so it opens in English like UDP's guide, whatever the language of Windows. The switch comes from ShutUp10++'s own command-line help (`/lang:<code>`, with the example `OOSU10.exe MySettings.cfg /quiet /lang:en`). Without it, ShutUp10++ follows the Windows display language. You can change its language in its *View* menu.

## How to undo

- Open ShutUp10++ again and use *Actions > Undo all changes*.
- Or use the System Restore point UDP created at the start.
