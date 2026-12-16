# Buslinien Assistent — iOS (iPhone & iPad)

Native SwiftUI + MapLibre 3D iOS app with full feature parity and 1:1 Firebase cloud sync with the Android app.

## Features
- **1:1 Cloud Sync with Android:** Same Firebase Auth & Firestore (`users/{uid}/routesV2`, `users/{uid}/dienstplans`, `favoriteRouteIds`, `problemReports`) with GZIP + Base64 codec and pagination.
- **3D MapLibre Driving Cockpit:** OpenFreeMap Day/Night styles, 3D extruded buildings, multi-layer blue route ribbon, realistic 3D traffic lights (`Ampel`), Haltestelle badges, zero-skid cornering physics, 3D dart & 3D bus toggle, and simulation mode (`1x / 2x / 4x`).
- **Smart Roundabouts & Calm German Voice (`AVSpeechSynthesizer`):** Explicit + geometric roundabout detection, roundabout suppression zone, street-continuity turn filtering, and non-repeating 2-stage German voice guidance (`PREVIEW` + `EXECUTE`).
- **All Screens Included:** Auth, Home Lines Hub + OSM Line Import, Live GPS Route Recorder, Dienstplan Timetable & Editor, Driver Profile (`Fahrerausweis`), My Reports, and Admin Reports.

## Building Without a Mac (GitHub Actions — Free!)
1. Push this repository to GitHub (private or public).
2. Open the **Actions** tab on GitHub → select **Build iOS (Buslinien Assistent)** → click **Run workflow**.
3. Wait ~5 minutes for GitHub's `macos-15` runner to generate the Xcode project, run unit tests, and build **`BuslinienAssistent-unsigned.ipa`**.
4. Download **`BuslinienAssistent-iOS-IPA`** from the workflow Artifacts.
5. Install on your iPhone from Windows using **Sideloadly** or **AltStore** (free Apple ID) — or upload to **Codemagic / App Store Connect** with an Apple Developer account.
