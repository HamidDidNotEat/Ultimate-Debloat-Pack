# Put apps back

Needs UDP v0.1.20 or newer.

UDP notes what gets uninstalled and can install it again. Start UDP and click **Put apps back** on the first page, tick what you want, and click **Put back**.

![The window "Put apps back"](images/put-apps-back.png)

## What UDP notes

UDP looks at the installed apps when it opens, before a run, after every step and after the restart. What is missing since the last look was uninstalled. UDP notes its name, the date and the tool that did it.

- Desktop programs and Store apps count, whichever way they were uninstalled: also in Windows Settings, between two starts of UDP.
- An update is not an uninstall. An app that is back leaves the list by itself.
- UDP does not notice Windows features you turn off, or programs that have no entry in *Settings > Apps*.

**Not in the list?** shows common apps that are not on this PC, such as Microsoft 365, OneNote, the Microsoft Store, OneDrive, Teams, WebView2, the Visual C++ runtimes, or the Xbox parts that games need. They help when something was uninstalled before UDP kept a list. **Show all apps** and the search add every other app that [Win11Debloat](win11debloat.md) can remove and the Store still has.

**Some apps cannot come back.** The Microsoft Store does not offer them any more, for example Maps, Paint 3D, 3D Viewer, Skype or the old MSN apps, so nobody can download them again. UDP marks them before they are removed and does not tick them. Before Win11Debloat's own window opens, UDP names the ones that are on your PC.

## Where the apps come from

| What | Source | Check |
|------|--------|-------|
| Store apps | Microsoft Store, through winget | Microsoft Store |
| Programs that winget has | winget | winget's hash |
| Microsoft 365 and other Office programs | Microsoft's own setup, from `officecdn.microsoft.com` | Signed by **Microsoft Corporation** |
| A few Store apps that winget may not install, such as Solitaire | UDP opens their page in the Microsoft Store | Microsoft Store |
| Everything else | UDP cannot install it. It opens the maker's website if the program left one, or Steam for a Steam game | |

The sources and IDs are in [`config/apps.json`](../config/apps.json).

## Microsoft 365 and OneNote

- **OneNote often comes as a part of Microsoft 365.** Uninstalling Microsoft 365 then removes OneNote too. You can put back all of Microsoft 365, or only OneNote: it is free and works alone.
- **The old "OneNote for Windows 10" can only show notes since October 2025.** Putting it back would not help, so UDP installs today's OneNote. Sign in with the account your notes belong to.
- **"Microsoft 365 Copilot"** (formerly "Microsoft 365" or "Office") is only a start page. Word, Excel and OneNote are not part of it.
- **Microsoft 365** means Word, Excel, PowerPoint, Outlook and OneNote. UDP installs the same edition and languages that were on the PC. It downloads a few GB without showing how far it is, which can take 10 to 30 minutes. Then open Word and sign in with the account that has your subscription.
- **OneDrive and Teams** are not installed with it. They have their own entries.
- **Office from a company or school** has to be installed by them. UDP opens your Microsoft account page instead.

## Good to know

- **UDP looks itself whether an app is back.** If winget reports success but Windows does not list the app, UDP says so and keeps it on the list. If Windows does not say, UDP says that too.
- **Back, but switched off?** Tools such as ShutUp10++ can switch an app off with a Windows setting, for example OneDrive or the widgets. UDP then tells you, because installing the app again does not change that setting.
- **The widgets** on the taskbar are three packages. UDP shows them as one line and brings all three back.
- An app comes back like new. Its settings, and files that were only kept inside it, are not restored.
- UDP runs with administrator rights, and a few setups refuse that. UDP then says so and offers the app's own page.
- Without winget, UDP opens the apps' pages in the Microsoft Store instead.
- One app that fails does not stop the others. It stays on the list.
- With *Dry run* ticked, UDP only writes to the log what it would install.
- The list is in `C:\ProgramData\UDP\apps`, one file per Windows user, and stays on your PC. To find a Store app again, UDP asks Microsoft's Store catalogue for that app.
