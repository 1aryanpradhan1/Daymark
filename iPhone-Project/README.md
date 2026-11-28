# Daymark

Daymark is a native Apple Health dashboard with a morning briefing, personal goals, and daily and long-term history. It starts without data. **Explore sample data** opens a labeled fictional preview. **Exit preview** returns to the previous data source.

## Use your own data on iPhone

1. Open `Daymark.xcodeproj` in Xcode 15 or later.
2. In the Daymark target’s **Signing & Capabilities** tab, select your development team. If needed, change the bundle identifier to a unique one. The provisioning profile needs the HealthKit capability.
3. Choose your connected iPhone on iOS 17 or later and run the project.
4. Tap **Connect Apple Health** and approve the kinds of records you want to see. Allow access to historical data if you want longer trends.

Daymark uses the iPhone HealthKit store, which receives synced Watch data. Daymark refreshes on foreground, at the selected five- or ten-minute interval while open, on demand, and when iOS grants a background refresh. Check read permissions in the Health app under your profile. Live walking uses the iPhone pedometer. Apple Watch data already synced to iPhone is available through the iPhone HealthKit store after you allow the relevant read permissions.

## Focus workspace

Use the sidebar or compact navigation to open **Screen Time**, **Calendar**, or **To-do List**. **Screen Time** includes a time-by-category chart, focus breakdown, and Mac Anki review analytics. **Research** lists papers and links from imported research briefs. **Settings** contains access, tracking, goals, sync, and Anki file selection.

### Activity

- On Mac, open **Settings** and switch on **Track active Mac apps**. Daymark records app switches and periodically checks for idle time while it runs. It pauses for locked screens or after 75 seconds without input, and skips long gaps such as sleep. It records app identities without screenshots, screen recordings, or keystrokes. Tracking begins with your first session.
- Optionally enable **Classify websites in supported browsers**. Allow macOS Automation for Safari, Chrome, Edge, Brave or Arc if prompted. Daymark records the hostname only. Other browsers and unsupported websites show as the app or remain unclassified.
- Brightspace, Anki, and similar course sites count as Classes. PubMed, arXiv and Zotero count as Research. Reddit, Instagram and similar apps and sites count as Distraction. Ambiguous activity stays Unclassified. Choose a category on a source row with a category menu to override it across history.
- Select a date and an hour to see its category split. Each hour bar uses the full hour as its scale. App/website activity and explicit task timers are separate measurements.
- Enable Apple Screen Time and **Share Across Devices** on Mac and iPhone with the same Apple Account. On Mac, add **Daymark** in **System Settings → Privacy & Security → Full Disk Access** and quit and reopen it. In **Daymark → Settings → Screen Time**, turn on **Import synced iPhone Screen Time**, choose the iPhone source by its recent app names, and select **Check iPhone Screen Time**.
- **Screen Time** has Combined, Mac, and iPhone views once import is enabled. App lists name the device. Combined sums device minutes, including overlaps, and can exceed 60 minutes in an hour. Phone activity feeds the Overview focus and productivity figures. The import records app focus only. Mac browser domains still come from the optional Mac website tracking setting.
- The Mac reads the selected device's local Biome stream every five or ten minutes while Daymark is running, according to **Settings → Sync**. Apple can deliver iPhone sessions hours late. Daymark places records at their original times and keeps up to 90 days on Mac. Imported phone activity stays on Mac.
- The optional Mac import reads activity Apple has already synced to macOS. The paired iPhone Shortcut automations also supply events to the combined hourly chart.
- In Xcode, sign both **Daymark** and **DaymarkScreenReport** with the same team. If you change the main bundle identifier, change the extension identifier to the same prefix plus `.screentime`. Screen Time requires Apple’s Family Controls capability and must be tested on a signed iPhone build. Apple requires separate approval for distribution of targets using Family Controls.

### Live iPhone app activity

- Open the Personal Team project `Daymark.xcodeproj` for app activity. Use the optional `Daymark-Safari.xcodeproj` with a signing team that supports App Groups and Family Controls to add Safari website tracking.
- Pair the updated iPhone and Mac builds. In Shortcuts → Automation → App, select an app, choose **Is Opened**, select **Run Immediately**, and add **Log Daymark App Event** with the app name and **Opened**. Repeat for **Is Closed** using the same app name. Include Safari if you want its website activity.
- The action attempts an encrypted transfer on the same local network. The app keeps a bounded backlog for later sync when it opens or iOS grants a background refresh. The hourly chart uses tracked app sessions for a date once available. Older focus-log sessions remain accessible for other dates. On iPhone, Settings → Screen Time shows the latest shortcut recorded. On Mac, the same settings section shows the latest iPhone shortcut received.
- If using the Safari build, register the shared App Group `group.app.daymark.personalhealth` for the containing app and website extension. In iPhone Settings → Apps → Safari → Extensions, enable **Daymark Website Activity** and allow the sites you want to track. It records hostnames and timing. When site data is missing, Safari time is labeled Safari. Private tabs are excluded.

### Planner

Create tasks with a category, estimate, optional due date, and optional planned start. Start or stop each timer to compare elapsed time with the estimate. Only one task timer can run at once. A running timer measures wall-clock time until you stop it, even if you quit Daymark. Daymark offers a typical duration after three completed and timed tasks in the same category. A scheduled task can create a time block in a selected writable Apple Calendar after review. Tasks and activity history are stored locally. A live task timer runs on the device that started it. Completed sessions merge with the paired device on sync.

### Calendar and ChatGPT

1. Choose **Settings → Connect Apple Calendar** and grant full access. Daymark shows the calendars available on the device, including those Apple Calendar has synced. Open **Calendar** and use Day/Week/Month, the calendar filters, and date or period navigation. Week and Day show an all-day band and timed blocks with separate lanes for overlapping events.
2. Choose **Plan with ChatGPT** and describe what to schedule. Optionally include visible event titles and times so ChatGPT can refer to existing events. Notes, attendees, and locations are excluded from the generated prompt.
3. Copy the prompt into your ChatGPT account and paste its JSON reply into Daymark. This workflow uses your existing ChatGPT session and requires no API key.
4. Review or edit the proposals, select a destination calendar for new events, and apply the batch. Existing events stay in their own calendars. A recurring event update edits the selected occurrence. If an existing event changed while you were drafting, refresh and review again. Daymark accepts creates and updates through this workflow.

### Anki on Mac

**Anki analytics** under **Screen Time** reads the local SQLite collection in read-only mode. It shows today's scheduled reviews and learning cards, answers completed, mature and young retention, seconds per timed answer, and study time today and across all available history. The large study heatmap shows six weeks at a time and can be paged. Hover or select a history date for its study workload. Upcoming reviews uses a 30-day bar chart with a large detail card that follows the hovered or selected bar. Today includes overdue cards. It does not simulate future changes to the schedule or apply Anki’s daily caps. Retention uses the first scheduled review on each card during the Anki day, grouping by the prior interval. Mature starts at 21 days and young runs from one to 20 days. Hard, Good and Easy count as passes. Analytics are scoped to **AnKing Step Deck** and **reviews**, including descendants. Filtered cards can match their current or original deck. Study history is attributed to the card’s currently available deck, so history of deleted or moved cards may be incomplete.


Daymark saves the last successful analytics snapshot. The refresh cutoff is 9 PM local time. A cached snapshot stays visible if Anki is closed. Opening Screen Time, or opening Anki while Screen Time is visible, checks whether the cutoff has passed.

## Briefings and agenda

Overview shows the date’s Calendar agenda, nightly insight, and sleep-stage summary. The Research tab extracts paper links from saved research briefs. Paste a ChatGPT result into Daymark, or choose a folder in **Settings → ChatGPT briefings**. Drop Markdown or plain-text files named `YYYY-MM-DD-insights.md` or `YYYY-MM-DD-research.md` into that folder. Daymark checks for new files when it refreshes. A connected ChatGPT task needs to deliver its output to that folder, or the user can paste the result manually. The app does not sign into ChatGPT.

Drag across times in the Calendar day or week view to draft an event in 15-minute increments. Review the time and title before saving. Daymark selects the writable Google calendar when Apple Calendar exposes `aryboi911@gmail.com` as its title or source. If Apple displays a different label, select the intended calendar once in the event sheet.

The default Mac briefing inbox is `~/Library/Application Support/Daymark/Briefing Inbox`. A scheduled producer with access to the same folder can save Markdown there using the exact dated filename. For cloud-only ChatGPT tasks, choose a shared folder the task can write to and mount it on the Mac before selecting it in Daymark. Daymark checks on refresh. On this Mac it also reads the nightly tips from `~/Documents/Codex/2026-11-20/new-chat-2/outputs/tips/YYYY-MM-DD.md` and the research update from `~/Documents/Codex/2026-11-22/new-chat/outputs/research/YYYY-MM-DD.json`. Nightly Insights uses today’s date in New York, and Research uses the newest valid dated JSON file. Both panels work independently of the dashboard date picker.

Health Trends offers Previous and Next buttons around the metric picker. The optional rolling line uses observed samples only, adapts its window to the date range, and breaks across long gaps. Overview goal history has week navigation. Hover or click an hour in Activity by hour on Overview or Exercise to see associated step, exercise, distance, calorie, heart rate, and workout records when available. Screen Time hour selections show apps and websites. Anki activity is included in Classes. Imported XML groups samples by recording start time. Received Health detail is retained on Mac.

Daily Metrics shows public adult reference values, including resting pulse and breathing ranges, typical pulse oximetry, and CDC adult sleep guidance. Individual Watch readings and trends are not diagnoses. [MedlinePlus vital signs](https://medlineplus.gov/ency/article/002341.htm), [MedlinePlus pulse oximetry](https://medlineplus.gov/lab-tests/pulse-oximetry/), and [CDC sleep recommendations](https://www.cdc.gov/sleep/about/).

## Ongoing iPhone–Mac sync and local history

1. On Mac, choose **Settings → iPhone–Mac pairing → Start pairing**.
2. Open the same pairing page in Daymark for iPhone, enter the Mac code, and allow Local Network access if prompted. Connect Apple Health on iPhone to include Health data.
3. Keep the devices on the same local network. Daymark sends updates once connected and on the refresh interval. Choose five or ten minutes in Settings, or use **Refresh and sync now**.

Daymark saves the pairing code in the device’s Keychain. It reconnects when the apps reopen. Keep Background App Refresh enabled for iPhone Daymark and leave the Mac app running and awake. HealthKit notifications and iOS app refresh can wake Daymark in the background. It reads recent Health changes and tries an encrypted local-network transfer to the paired Mac. The system chooses the actual wake time and can defer reads when data is locked. If a background transfer is unavailable, foreground sync refreshes the data on the next launch. Swipe-quitting can prevent background wakes until Daymark is opened again. The iPhone sends Apple Health summaries, recorded sleep and workouts covering up to one year, plus today’s hourly activity and walking details. The Mac replaces the saved snapshot on refresh and retains archived hourly records by date, within the supported history window. Shared tasks, completed task sessions, classifications, goals, and the latest 90 days of tracked Mac activity and short Anki day summaries sync both ways. Concurrent task changes use the most recent timestamp and preserve deletions. Apple Calendar syncs through its own calendar accounts. The combined Screen Time chart uses Daymark-tracked Mac activity and paired iPhone app events. On macOS, the optional iPhone import can also read older app activity from the selected device’s local Apple activity log.

Daymark saves activity history, imported and synced Health summaries, tasks, completed and running timers, goals, calendar filters, and view preferences on the device. Health summary files are excluded from backups. The phone can reread HealthKit when available. **Stop sync** clears the pairing on this device and removes its persisted received Health snapshot. Daymark saves a timestamp with synced Health so you can distinguish updated data from the most recent saved copy.

## Health scores and goal check-in

Overview leads with sleep, calendar, and nightly insights from 3 to 11 AM, with productivity from 11 AM to 7 PM, and with Daymark scores from 7 PM to 3 AM. The Anki snapshot appears at the bottom of Overview. The selected date controls which records are shown.

The Overview goal chart is pinned to the seven calendar days ending today. Selecting a date only changes the selected data. Each goal shows a check when met, a circle when below the goal, and a dash when data is unavailable.

Daymark reads Apple Health measurements when the device and data source supply them. Scores show the available inputs and the effective weighting. Proprietary Apple scores are separate from Daymark’s formulas. Baseline comparisons generally use at least seven readings in the preceding 28 days. Sparse gait, workout and cardio measurements can use at least three readings within 90 days.

| Score | Inputs when available |
| --- | --- |
| Daily overall | Sleep and recovery (50), exercise (45), and routine consistency (5). Requires both main scores. |
| Sleep & recovery | Recorded sleep (65), heart and recovery signals (25), and vitals consistency (10). Requires sleep data. |
| Exercise | Exercise and workouts (60), movement (20), walking (8), cardio fitness (7), and sport consistency (5). Requires a score for exercise and workouts. |
| Productivity | Weighted focus share (50), distraction control (25), and unique Anki cards studied (25). A configured Anki card goal is used when available, otherwise the target is 100. |

The points in parentheses are relative weights. Missing optional groups are omitted, so their weights are redistributed across available groups. Tap a score to expand its input breakdown.

Scores summarize patterns in recorded data. A consistency score measures how close a reading is to your usual value. It does not assess whether that value is healthy.

## Import an Apple Health export on Mac or iPhone

On iPhone, open **Health → profile picture → Export All Health Data**. Save and unzip the archive, then choose its **export.xml** in Daymark’s **Import Apple Health XML** file picker. The import is read and saved on-device. For updated history on Mac, import a new export. Use **Go to latest recorded date** if the latest export is older than today.

- Live data uses HealthKit’s statistics. For an XML export, Daymark deduplicates identical records from each source and chooses one source per metric per day to avoid summing Watch and iPhone activity. It prefers Watch, then iPhone, then other sources. Among equal-ranked sources it chooses the one with more samples. Imported totals can differ from Apple Health when its totals combine sources, and imported hours group samples by their start time.
- A blank means the app has no readable measurements for that metric and date. Observed zeroes remain zero. A missing calorie component leaves the total blank. Today’s recorded numbers can still be partial.
- The sleep briefing compares the selected date with the median of prior recorded sleep durations from the preceding 28 calendar days. It requires seven recorded prior nights, skips missing values, and never uses today’s sleep in today’s baseline. Sleep stages are totaled across the 6 PM–6 PM local window, counting overlapping intervals once.
- Goals can be set for sleep, steps, active calories, and exercise time. The week view reports goals reached out of goals with actual data.
- Live, imported, and fictional data are separate. Daymark sends no data to a service. Goals and saved live walks are stored locally. CSV export writes daily totals to the location you choose.

## Checks

```sh
swiftc Sources/PhoneUsage.swift Sources/Models.swift Sources/HealthExport.swift Sources/WellnessScores.swift Sources/FocusModels.swift Sources/NearbySync.swift Checks/AnalysisChecks.swift -o /tmp/daymark-check
/tmp/daymark-check
```

```sh
swiftc Sources/PhoneUsage.swift Sources/FocusModels.swift Sources/CalendarPlanner.swift Sources/DaymarkTheme.swift Sources/ScheduleGrid.swift Checks/FocusChecks.swift -o /tmp/daymark-focus-check
/tmp/daymark-focus-check
```

The Screen Time import decoder is adapted from SonyCore's biome-screentime-exporter under the MIT License. See `Resources/SonyCore-Biome-LICENSE.txt`.

```sh
swiftc Sources/PhoneUsage.swift Sources/FocusModels.swift Sources/ScreenTimeImport.swift Checks/ScreenTimeImportChecks.swift -o /tmp/daymark-screen-time-check
/tmp/daymark-screen-time-check
```

The macOS app is built for Apple silicon, macOS 14 or later. To compile it from source, use `swiftc Sources/*.swift -o /tmp/Daymark` on a Mac.
