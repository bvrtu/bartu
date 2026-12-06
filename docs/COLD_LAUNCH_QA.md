# Cold launch measurement

Release Gate A, Phase 3. Measured 2026-09-30 on a 14" MacBook Pro (M5 Pro),
macOS 27.0, Debug build of `release-gate-a`. The Debug build is used because
its signature holds the Accessibility grant, so capture arming can be
measured.

## Methodology

**Clock origin.** Every time is in milliseconds since the kernel's process
start time (`sysctl KERN_PROC_PID` → `p_starttime`). It is logged by
`LaunchTimeline` as `[Launch] +N ms <milestone>`, once per launch:

| Milestone | Where |
|---|---|
| didFinishLaunching entered | first line of `applicationDidFinishLaunching` |
| app ready | `applicationDidFinishLaunching` returned (status item, environment, settings applied) |
| idle notch interaction ready | proximity monitor installed its mouse monitors |
| notification capture armed | AX observers attached to Notification Center (state running) |

**Cold-ish runs.**
- Each run launches a **new copy** of the app made with `ditto --nocache`.
  The app's binaries and resources are not in the buffer cache, and the path
  has no dyld or LaunchServices history.
- System frameworks stay warm, as on any real launch.
- A true cold boot (after `purge`) was not possible, because `purge` needs
  an administrator password.
- Run 1 of the batch is the coldest: it was the first launch after a fresh
  build.

**Warm runs.**
- The same bundle, relaunched right after quitting.
- 5 runs of each kind; each run waits 7 s, then the app is quit.
- Script: `launch-qa.sh` (job scratch; the steps are exactly as above).

## Results (ms from process start)

| Milestone | Cold median | Cold min | Cold max | Warm median | Warm min | Warm max |
|---|---|---|---|---|---|---|
| didFinishLaunching entered | 334 | 314 | 642 | 98 | 93 | 266 |
| idle notch interaction ready | 349 | 328 | 657 | 112 | 105 | 282 |
| app ready | **477** | 449 | 796 | **282** | 232 | 411 |
| notification capture armed | **502** | 470 | 821 | **307** | 256 | 434 |

Raw values, in the order `didFinishLaunching / interaction / ready / capture`:

- **Cold:**
  - 642 / 657 / 796 / 821
  - 354 / 370 / 506 / 529
  - 314 / 328 / 449 / 470
  - 329 / 342 / 477 / 502
  - 334 / 349 / 472 / 496
- **Warm:**
  - 266 / 282 / 411 / 434
  - 93 / 105 / 232 / 256
  - 98 / 112 / 248 / 274
  - 94 / 107 / 282 / 307
  - 102 / 118 / 296 / 319

## Findings

**Idle notch interaction** is ready about 15 ms after didFinishLaunching.
It is almost the first thing the app does.

**Notification capture** is armed about 25 ms after the app is ready, and
well under a second from a cold start.

**Main-thread time inside didFinishLaunching** is about 135–180 ms. The
largest single block, about 100–150 ms, comes from the startup status
probes. They run between the Accessibility-settings snapshot and the
`[Status] power=… cameras=… inputs=…` line:

- camera and microphone device enumeration (CoreAudio / AVFoundation)
- the Focus database probe
- power state

**Candidate to defer:** the camera and microphone enumeration could run
after "app ready". It isn't needed for notification capture or for idle
interaction. **Not changed in this gate**, because this is measurement
first and there is no regression.

**Already off the launch path:**
- icon prewarming and App Store lookups (start about 1–2 s after launch,
  paced)
- the application-name index (about 250 ms after capture is armed)
- the mirrored-app catalog (opt-in, off)
- weather and calendar (lazy; on first use)
- integration scanning (Settings only)

**Migration check** at launch is one marker read (it runs once, then only
reads the marker). It doesn't show up in the timings.

**Clipboard history** loads with the store at environment creation. This
is included in "app ready" and is small for the current history.
