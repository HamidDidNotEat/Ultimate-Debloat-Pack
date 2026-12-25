# Before/after report

UDP can show what a run changed on your PC. The option is on the summary page and is ticked by default.

## How it works

1. **Before:** when you click Start, and before anything is changed, UDP measures the PC.
2. **The run:** every step runs as usual. When the run starts, UDP keeps a copy of itself in `C:\ProgramData\UDP\app` and registers a one-time task, `\UDP\Open UDP after the restart`. The task runs at your next sign-in, with administrator rights and no prompt. It is there from the start because Windows can also restart in the middle of a run: UDP then offers to continue with the steps that are left (see [order-of-operations.md](order-of-operations.md)). If you run UDP again before the restart, the first measurement is kept, so the report shows what both runs changed.
3. **After the restart:** about 10 seconds after you sign in, UDP starts. A small "UDP is starting" window shows at once, then the "What changed" window. UDP removes the task when you close that window. If Windows restarts once more before that, the report comes back.
4. **Waiting:** UDP waits until Windows has settled: the PC has been on for at least 4 minutes and the processor has stayed below 25% for 30 seconds. After 10 minutes it measures anyway. Meanwhile it reads the processor load and the RAM in use every 5 seconds, in the background, so the window stays responsive even while Windows is busy.
5. **After:** UDP measures again, shows the comparison, and saves it in `C:\ProgramData\UDP\reports` as `report_<date>.json` and `report_<date>.txt`. Then it deletes its copy in `C:\ProgramData\UDP\app`.
6. **Measure again:** right after a debloat, Windows keeps working in the background for a while (search index, antivirus scan of the changed files, finishing app removals), and that holds RAM. If the PC was still busy, click **Measure again** a few minutes later: UDP reads the RAM for 30 seconds, measures everything again and saves a new report.

Later, the welcome page shows when UDP last ran and has a button to open that report again. *Measure again* is offered there too, as long as the same UDP version took the "before" measurement.

## What is measured

| Measurement | How |
|-------------|-----|
| Running processes | Number of processes |
| RAM in use | As Task Manager's *In use*: total memory minus available memory minus the modified list. It is the middle value (median) of several readings, so a short spike does not count: 3 readings before the run, the readings of the last 30 seconds after it |
| Running services | Windows services in the *Running* state |
| Startup entries | Values in the `Run` keys (machine and user) plus files in the Startup folders |
| Desktop programs | Entries in *Settings > Apps* (uninstall entries that are not hidden components or updates) |
| Store apps | Installed Store packages, not frameworks or Windows system components |
| Free disk space | Free space on the system drive |

## How fair is the comparison?

- **The counts are exact:** apps, programs, startup entries and services. They change only because of what was removed or switched off.
- **RAM and processes depend on timing.** The "before" measurement is taken when you click Start, at whatever point you started UDP. A PC that has been on for hours, with programs open, uses more RAM. The "after" measurement is taken right after a restart, while Windows may still be busy with the changes, which makes the saving look smaller than it is. The report shows how long Windows had been running each time.
- **For the fairest RAM comparison:** restart the PC, wait a few minutes without opening anything, then start UDP. After the run, if the first "after" figure looks high, use *Measure again* a few minutes later.

## Turning it off

Untick *After the restart, show what changed* on the summary page. UDP then removes its task at the end of the run. If you change your mind after a run, delete the task `\UDP\Open UDP after the restart` in Task Scheduler.

## state.json

`C:\ProgramData\UDP\state.json` stores the "before" measurement and how far your last run got, together with the browser policies UDP can undo. Please do not delete it: without it UDP cannot show the report, continue a run that was cut off or undo those policies. If the file is ever damaged, UDP keeps a copy as `state.json.damaged`.
