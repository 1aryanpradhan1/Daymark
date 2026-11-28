# Daymark

Personal health, sleep, exercise, productivity, Anki, calendar, and research dashboard for **macOS** and **iPhone**, with encrypted local Wi-Fi two-way sync.

---

## Features
- **Scores**: Daily overall, Sleep & recovery, Exercise (objective HR zone, MET effort, and burn-rate intensity), and Productivity (focus share, distraction frequency/share with 10:30 PM & wake+30m exemptions, Anki due-share & new-card tracking).
- **Productivity**: Category time breakdown, hourly timeline, app/website classification, manual offline time blocks, and Anki analytics.
- **Tasks & Calendar**: Task planner with live focus timer, daily task history snapshots, and Apple Calendar integration.
- **Briefings & Research**: Date-navigable nightly insights and curated research briefings with search, section filters, and bookmarks.
- **Two-Way Sync**: Local Wi-Fi encrypted sync between Mac and iPhone for Apple Health, iPhone Screen Time, tasks, goals, Anki summaries, and briefings.

---

## Step 1: Prerequisites & Installing Xcode

1. **Install Xcode** on your Mac (Apple Silicon, macOS 14+):
   - Open the **App Store** on your Mac, search for **Xcode**, and click **Get / Install** (free), **or** download it from [developer.apple.com/xcode](https://developer.apple.com/xcode/).
2. **Open Xcode once** after installation:
   - Accept the license agreement.
   - When prompted, install the **iOS** platform components/SDK.
3. **Install Command Line Tools** (if not already installed):
   ```bash
   xcode-select --install
   ```
4. **Add your Apple ID to Xcode** (for installing on your iPhone):
   - Open **Xcode → Settings (`Cmd + ,`) → Accounts**.
   - Click **+** → **Apple ID** and sign in with your Apple Account (a free Personal Team works—no paid Apple Developer account required).

---

## Step 2: Download Daymark

```bash
git clone https://github.com/1aryanpradhan1/Daymark.git
cd Daymark
```

---

## Step 3: Build & Install the Mac App

1. Run the build script:
   ```bash
   chmod +x build-mac.sh
   ./build-mac.sh
   ```
2. Move `Daymark.app` to Applications and open it:
   ```bash
   cp -R build/Daymark.app /Applications/
   open /Applications/Daymark.app
   ```
3. **Recommended Mac Permissions** (System Settings → Privacy & Security):
   - **Calendars**: Allow Daymark when prompted so your schedule appears.
   - **Local Network**: Allow Daymark when prompted so iPhone–Mac sync works.
   - **Full Disk Access** *(optional, for Apple Screen Time stream import)*: Add `/Applications/Daymark.app` in **System Settings → Privacy & Security → Full Disk Access**, then quit (`Cmd + Q`) and reopen Daymark.
   - **Automation** *(optional, for browser domain classification)*: Allow Daymark to query Safari/Chrome/Brave when prompted.

---

## Step 4: Build & Install the iPhone App

1. **Enable Developer Mode on your iPhone** (iOS 16+):
   - On your iPhone, go to **Settings → Privacy & Security → Developer Mode**, turn it **ON**, and restart your iPhone if prompted.
2. **Connect your iPhone to your Mac** via USB cable and tap **Trust** on your iPhone.
3. **Open the iOS Project in Xcode**:
   ```bash
   open iPhone-Project/Daymark.xcodeproj
   ```
4. **Configure Signing**:
   - Click **Daymark** at the top of the left sidebar → select the **Daymark** target → **Signing & Capabilities**.
   - Under **Team**, select your Apple ID (**Personal Team**).
   - If Xcode says the bundle identifier is already taken, change **Bundle Identifier** to something unique (e.g. `com.yourname.daymark`).
5. **Build & Run**:
   - At the top of Xcode, select your connected iPhone as the run destination.
   - Press **Run (`Cmd + R`)**.
6. **Trust the Developer Certificate on your iPhone** (first install only):
   - If iOS shows *"Untrusted Developer"*, go to **Settings → General → VPN & Device Management**, tap your Apple ID, and tap **Trust**.
   - Open **Daymark** on your iPhone and grant **Apple Health**, **Calendars**, and **Local Network** permissions when prompted.

> **Note:** Free Personal Team apps expire after **7 days**. To refresh the signature, connect your iPhone to your Mac and press `Cmd + R` in Xcode again (your data is preserved).

---

## Step 5: Pair Mac & iPhone

1. Make sure both your Mac and iPhone are on the **same Wi-Fi network**.
2. On **Mac**: Open Daymark → **Settings → Sync → iPhone–Mac pairing → Start pairing**. A 32-character pairing code will appear.
3. On **iPhone**: Open Daymark → **Settings → Sync → iPhone–Mac pairing**, enter the pairing code, and tap **Pair with Mac**.
4. Both devices will now auto-sync every **5 minutes** while active (and you can tap **Refresh and sync now** anytime).

---

## Step 6: Set Up iPhone Screen Time

Daymark prioritizes **Apple Screen Time (Share Across Devices)** and can also use **Shortcuts** automations as a fallback.

### Option A: Apple Screen Time (Recommended)
1. On both your **iPhone** and **Mac** (signed into the same Apple Account), open **Settings → Screen Time** and turn **Share Across Devices** **ON**.
2. On your **Mac**, grant **Full Disk Access** to `/Applications/Daymark.app`:
   - **System Settings → Privacy & Security → Full Disk Access** → click **+** and add `/Applications/Daymark.app`.
   - Quit (`Cmd + Q`) and reopen Daymark.
3. In Daymark on your **Mac**, go to **Settings → Activity & Screen Time**, enable **iPhone Screen Time**, and select your iPhone from the source dropdown.
4. Daymark automatically reads Apple's synced Biome stream, maps bundle IDs to app names, filters internal iOS UI overlays, and syncs the timeline to your iPhone. The Mac **Telemetry** pill shows the latest time your iPhone pushed a Screen Time update, and the iPhone **Telemetry** pill shows the last time your Mac synced.

### Option B: Shortcuts Automations (Optional Fallback)
If you prefer instant per-app logging without Share Across Devices, you can use Apple **Shortcuts** automations:

1. Open the **Shortcuts** app on your iPhone.
2. Tap the **Automation** tab at the bottom → tap **+** (top right).
3. Choose **App**.
4. Select the app you want to track (e.g., `Instagram`, `Reddit`, `Safari`, `AnkiMobile`).
5. Select **Is Opened** (uncheck *Is Closed* for this one), select **Run Immediately**, and tap **Next**.
6. Tap **New Blank Automation** → search for **Log Daymark App Event**.
7. Set:
   - **App name**: the exact app name (e.g. `Instagram`)
   - **Event**: `Opened`
8. Tap **Done**.
9. Repeat steps 2–8 for the **same app**, this time selecting **Is Closed**, **Run Immediately**, and setting **Event** to `Closed` with the **exact same App name**.

Repeat for each app you want tracked on your iPhone. Locking your phone triggers `Is Closed` automatically, so locked time is not counted.

---

## Step 7: Optional Integrations

- **Anki** (Mac): Daymark auto-detects your Anki collection in `~/Library/Application Support/Anki2`, or you can choose a `collection.anki2` file in **Settings → Calendar & Anki**. Anki stats refresh every **15 minutes** (and when Anki launches or on manual refresh).
- **Briefings & Research**: In **Settings → ChatGPT briefings**, choose a folder containing `YYYY-MM-DD-insights.md` or `YYYY-MM-DD-research.md` files.
- **First-Launch Date**: Scores and history automatically start from the date you first open Daymark (`daymark.firstLaunchDate`).

---

## Troubleshooting
- **"Waiting for your Mac/iPhone"**: Confirm both devices are on the same Wi-Fi, **Local Network** permission is enabled for Daymark on both devices, and tap **Settings → Refresh and sync now**.
- **Xcode build fails with Family Controls / Provisioning error**: Ensure `iPhone-Project/Daymark.entitlements` only includes `com.apple.developer.healthkit` and `com.apple.developer.healthkit.background-delivery` (already configured in this repo for Personal Teams).
