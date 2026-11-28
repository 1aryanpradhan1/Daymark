# Daymark

Personal health, sleep, exercise, productivity, Anki, calendar, and research dashboard for macOS and iPhone, with local encrypted two-way sync.

## Features
- **Scores**: Daily overall, Sleep & recovery, Exercise (including objective HR zone, MET, and burn-rate intensity), and Productivity (focus share, distraction frequency/share with 10:30 PM & wake+30m exemptions, Anki due-share & new-card tracking).
- **Productivity**: Category time breakdown, hourly timeline, domain/app classification, manual offline time blocks, and Anki analytics.
- **Tasks & Calendar**: Task planner with live focus timer, daily task history snapshots, and Apple Calendar integration.
- **Briefings & Research**: Date-navigable nightly insights and curated research updates with search, section filters, and bookmarks.
- **Two-Way Sync**: Local Wi-Fi encrypted sync between Mac and iPhone for HealthKit, Screen Time, tasks, goals, Anki summaries, and briefings.

## Build for macOS (Apple Silicon, macOS 14+)
```bash
chmod +x build-mac.sh
./build-mac.sh
open build/Daymark.app
```
To install into `/Applications`:
```bash
cp -R build/Daymark.app /Applications/
```

## Build for iPhone (iOS 17+)
1. Open `iPhone-Project/Daymark.xcodeproj` in Xcode.
2. Select the **Daymark** target → **Signing & Capabilities** → choose your Apple ID / Personal Team.
3. Connect your iPhone and press **Run** (`Cmd + R`).
4. In Daymark **Settings → iPhone–Mac pairing**, pair your iPhone and Mac on the same Wi-Fi.

## First-Launch Date
Data and scores automatically start from the date you first open the app (`daymark.firstLaunchDate`).
