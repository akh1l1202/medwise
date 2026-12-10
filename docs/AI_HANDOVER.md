# MedWise — Comprehensive AI Agent Handover & Project Context

> **Last Updated:** December 10, 2026  
> **Repository:** `D:\GitHub\medwise` (`origin`: `https://github.com/akh1l1202/medwise.git`, branch `main`)  
> **Latest Committed `HEAD`:** `19f87ad` (`Update .gitignore`)  
> **Companion Documents:** [`docs/ISSUES_TRACKER.md`](./ISSUES_TRACKER.md) · [`docs/PRD.md`](./PRD.md) · [`docs/TECHNICAL_ARCHITECTURE.md`](./TECHNICAL_ARCHITECTURE.md)

---

## 1. Executive Summary & Product Vision

**MedWise** is a Flutter (Dart) mobile healthcare application built for Indian households. Its primary goals are:

1. **Prevent Duplicate Chemist Purchases (Chemist Counter "Smart Buy"):** Compare prescribed medicines against home inventory by **active salt equivalence** (e.g., *Dolo 650 ↔ Crocin 650 = Paracetamol 650mg*) and recommend exact remaining quantities to buy.
2. **Digital Home Medicine Cabinet:** Track quantities, expiry dates, physical storage locations (*Living Room Drawer*, *Fridge Door*, etc.), 28-day opened-bottle sterility countdowns for drops/syrups, and pairwise **clinical drug interactions** offline (`assets/data/drug_interactions.json`).
3. **Crop-First Prescription & Packaging Scanner:** Capture/select a photo of either a **doctor prescription slip** (handwritten or printed) or **medicine packaging/blister foil**, let the user freely crop & rotate the relevant area, send only the cropped image for extraction, cross-reference against the bundled 246k Indian medicine catalog, and present a Human-in-the-Loop review screen.
4. **Dose Adherence & Escalating Reminders:** Schedule daily intakes, enforce prescribed daily limits, automatically decrement cabinet stock when marked **Taken**, and send escalating reminders if doses go unmarked.

---

## 2. CRITICAL NOTE: Guidelines Conflict (`AGENTS.md` vs. Latest User Directives)

Before making any changes, read this reconciliation carefully:

| Topic | Legacy Rule in `AGENTS.md` | **Current Active User Directive (Supersedes `AGENTS.md`)** |
|---|---|---|
| **OCR / Scanning Engine** | Restrict Google ML Kit OCR to printed packaging; use FTS5 autocomplete for handwritten slips. | **ML Kit OCR was completely removed** by explicit user request. Both **Prescriptions** and **Medicine Packaging** now use **Crop → Gemini Vision API (`google_generative_ai`) → Local 246k DB verification**. |
| **User-Facing AI Branding** | *(Not covered)* | **Pending Issue 13:** Remove **all** user-facing mentions of `"Gemini"`, `"AI"`, `"Gemini Vision"`, the `Gemini Vision AI` trust chip, and the API key override UI/dialog. Keep the Gemini API integration strictly invisible behind the scenes. |
| **Issue Execution & Git Commits** | *(Not covered)* | **Strict One-by-One Gatekeeper Rule:** Resolve **Issues 12–19** strictly one at a time. After fixing an issue, report root cause, changes, and test results, wait for user verification, and **commit each fix individually after verification**. |

> **Note on Uncommitted Work:** All dataset refinement + Gemini Vision replacement changes are currently **uncommitted in the working tree** (see Section 4). Do not overwrite or discard them.

---

## 3. Tech Stack, Design System & Architecture

* **Framework:** Flutter (Dart SDK `^3.12.1`)
* **State Management:** `flutter_riverpod` (`AsyncNotifier`, `StateNotifier`, `Provider`, `FutureProvider`) with Repository pattern.
* **Key Packages ([`pubspec.yaml`](../pubspec.yaml)):**
  * `sqflite` / `sqflite_common_ffi` (SQLite + FTS5 full-text search on mobile & Windows test runner)
  * `google_generative_ai: ^0.4.7` (Structured JSON Schema Vision extraction)
  * `image_picker: ^1.1.2` (Camera & Gallery capture)
  * `string_similarity: ^2.0.0` (Dice's Coefficient matching against 246k catalog)
  * `flutter_local_notifications: ^17.2.1` + `timezone: ^0.9.3` (Scheduled dose notifications)
  * `local_auth: ^2.2.0`, `uuid: ^4.4.0`, `intl: ^0.19.0`, `flutter_spinkit: ^5.2.1`
* **Design Tokens ([`lib/core/constants/app_colors.dart`](../lib/core/constants/app_colors.dart)):**
  * Primary: Deep Emerald Teal (`#0F766E` / `#14B8A6`)
  * Background / Surface: Soft Slate Gray (`#F8FAFC`) with Crisp White cards (`#FFFFFF`, `20px` radius, layered soft drop shadows)
  * Semantics: Green (`#10B981` Safe / High Confidence `>= 90%`), Amber (`#F59E0B` Caution / Medium `70–89%`), Red (`#EF4444` Conflict / Expired / Low `< 70%`)

---

## 4. Current Repository & Working Tree State

### 4.1 Committed History (`HEAD = 19f87ad`)
* `16b9a5d` – `b1eee5c`: Core MedWise architecture, SQLite catalog + cabinet DBs, fuzzy matcher, prescription & packaging OCR, drug interaction engine.
* `746534f` – `26e865b`: Non-prescription rejection, free 4-point perspective quadrilateral cropper (`ImageCropperService` + `PrescriptionCropScreen`).
* `d45fed5` – `699445d`: **Issues 1–11 completed & committed** (see Section 6).
* `19f87ad`: Updated `.gitignore` to ignore `.env` and `assets/config/.env`.

### 4.2 Current Uncommitted Changes on Disk (Verified Passing `flutter analyze` & All 27 Tests)
Since `19f87ad`, two major milestones have been implemented in the working tree (not yet committed):

1. **Refined Indian Medicines Database (`indian_medicines.db` & `tool/build_full_database.py`):**
   * **Background investigation:** User asked about [`junioralive/Indian-Medicine-Dataset`](https://github.com/junioralive/Indian-Medicine-Dataset) and scraping Tata 1mg. Byte-for-byte comparison proved our source CSV (`%USERPROFILE%\Downloads\A_Z_medicines_dataset_of_India.csv`, 253,973 rows) is **100% identical** to `junioralive/DATA/indian_medicine_data.csv`. Both missed household OTC staples like **Livogen** because 1mg partitions `/drugs-all-medicines` (Rx) separately from `/otc/` (supplements).
   * **Schema refinement ([`tool/build_full_database.py`](../tool/build_full_database.py)):**
     * Dropped unused/empty columns: `price(₹)`, `Is_discontinued` (kept only as filter), `type` (`"allopathy"` on every row), `manufacturer_name`, and `common_symptoms` (previously empty across all rows).
     * Added `pack_quantity INTEGER NOT NULL` parsed from `pack_size_label` (default `10`; 38.4% of active medicines have non-10 strip/pack sizes like `5`, `15`, `20`, `30`).
     * Injected **39 curated Indian OTC staples** (Livogen Adult/Z/XT/Tonic/Kids Drops, Becosules range, Digene, Gelusil, Neurobion Forte/Plus, Supradyn, Revital H, Shelcal 500/HD/XT, D-Rise 60K, Evion, Limcee, Celin, Volini, Moov, Cremaffin, Dulcoflex, Otrivin, Liv.52, Septilin).
     * **Final DB stats:** **246,107 records**; raw size reduced from **44.87 MB → 39.54 MB**; APK Deflate-compressed size reduced from **16.82 MB → 12.62 MB**.
   * Updated [`MedicineRecord`](../lib/features/medicine_catalog/data/models/medicine_record.dart) (removed `manufacturer`, added `packQuantity`), [`MedicineCatalogRepository`](../lib/features/medicine_catalog/data/repositories/medicine_catalog_repository.dart), and [`AddMedicineScreen`](../lib/features/cabinet/presentation/screens/add_medicine_screen.dart).

2. **Full Migration from ML Kit OCR to Crop-First Gemini Vision API:**
   * Removed `google_mlkit_text_recognition` from `pubspec.yaml` and deleted `ocr_scanner_service.dart`, `fuzzy_matcher_service.dart`, `prescription_scanner_service.dart`, `expiry_detection_test.dart`, `fuzzy_matcher_test.dart`, `prescription_scanner_test.dart`.
   * Added `<uses-permission android:name="android.permission.INTERNET"/>` to [`AndroidManifest.xml`](../android/app/src/main/AndroidManifest.xml).
   * Added `app_settings` table in [`CabinetDbHelper`](../lib/core/database/cabinet_db_helper.dart) (bumped DB version `1 → 2`).
   * Created [`GeminiConfigService`](../lib/core/config/gemini_config_service.dart) + [`GeminiApiKeyDialog`](../lib/core/config/gemini_api_key_dialog.dart):
     * **Model fallback chain** (chosen based on verified Google AI Studio Free Tier limits): `gemini-3.5-flash-lite` (500 RPD / 15 RPM) → `gemini-3.1-flash-lite` (500 RPD) → `gemini-3.8-flash` (20 RPD). *(Note: `gemini-3.1-flash-lite` intermittently returned 503 during testing, confirming the need for `3.5-flash-lite` primary + fallback).*
     * **Secret safety:** Local key (`AQ.Ab8••••••x4_w`) lives in gitignored `.env` and `assets/config/.env`; [`assets/config/.env.example`](../assets/config/.env.example) is tracked. **NEVER write any raw API key into tracked source/doc files.**
   * Created [`GeminiVisionScannerService`](../lib/features/ocr_ingestion/domain/services/gemini_vision_scanner_service.dart):
     * Uses structured JSON schema (`Schema.object`) via `google_generative_ai` (`v1beta`).
     * Supports both `VisionScanMode.prescription` and `VisionScanMode.packaging`, multi-item extraction, `totalUnitsPrescribed` calculation (with Dart fallback check against `frequency × days`), and Dice's Coefficient cross-referencing against the 246k catalog.
   * Updated [`OcrScanResult`](../lib/features/ocr_ingestion/data/models/ocr_scan_result.dart) & [`PrescriptionItemCandidate`](../lib/features/ocr_ingestion/data/models/prescription_item_candidate.dart). Restricted `DocumentType` enum to strictly 4 values: `medicalPrescription`, `medicinePackaging`, `nonPrescriptionDocument`, `unrecognizedDocument`.
   * Updated [`OcrScannerScreen`](../lib/features/ocr_ingestion/presentation/screens/ocr_scanner_screen.dart), [`PrescriptionScanModal`](../lib/features/chemist_counter/presentation/widgets/prescription_scan_modal.dart), [`PrescriptionCropScreen`](../lib/features/ocr_ingestion/presentation/screens/prescription_crop_screen.dart), and [`OcrReviewController`](../lib/features/ocr_ingestion/presentation/controllers/ocr_review_controller.dart).
   * Added [`test/gemini_vision_scanner_test.dart`](../test/gemini_vision_scanner_test.dart) and updated [`test/chemist_counter_overflow_test.dart`](../test/chemist_counter_overflow_test.dart).
   * Updated [`docs/ISSUES_TRACKER.md`](./ISSUES_TRACKER.md) with **Issues 12–19**.

---

## 5. Database Schemas & File Map

### 5.1 Bundled Read-Only Pharmacopoeia DB (`assets/database/indian_medicines.db`)
Opened via [`BundledDbHelper`](../lib/core/database/bundled_db_helper.dart) (copies asset to app docs dir if missing or byte-length differs):
```sql
CREATE TABLE medicines (
    id INTEGER PRIMARY KEY,
    brand_name TEXT NOT NULL,
    active_salt TEXT NOT NULL,
    strength TEXT,
    dosage_form TEXT NOT NULL,
    pack_quantity INTEGER NOT NULL
);
CREATE VIRTUAL TABLE medicines_fts USING fts5(
    brand_name, active_salt, content='medicines', content_rowid='id'
);
```

### 5.2 User Local Database (`medwise_user.db`, Version 2)
Managed by [`CabinetDbHelper`](../lib/core/database/cabinet_db_helper.dart):
* `family_profiles`: `id`, `name`, `relation`, `allergies`, `is_primary`
* `cabinet_items`: `id`, `brand_name`, `active_salt`, `strength`, `form`, `quantity_remaining`, `printed_expiry`, `opened_on_date`, `is_opened`, `storage_location`, `symptom_tags`, `profile_id`, `created_at`
* `intake_schedules`: `id`, `cabinet_item_id`, `profile_id`, `time_of_day`, `meal_relation`, `dose_amount`, `is_antibiotic`, `course_total_days`, `course_current_day`
* `app_settings`: `key`, `value`

### 5.3 Codebase Directory Map
* **App Entry & Shell:** [`lib/main.dart`](../lib/main.dart), [`lib/app.dart`](../lib/app.dart) (4 tabs: Cabinet, Chemist Buy, Scan Strip, Adherence)
* **Core:** [`lib/core/config/`](../lib/core/config/), [`lib/core/constants/`](../lib/core/constants/), [`lib/core/database/`](../lib/core/database/), [`lib/core/theme/`](../lib/core/theme/), [`lib/core/utils/`](../lib/core/utils/)
* **Features:**
  * [`lib/features/cabinet/`](../lib/features/cabinet/): Cabinet CRUD, 28-day sterility & printed expiry calculations, `DoseDepletionService`, `CabinetScreen`, `AddMedicineScreen`, `MedicineCard`, `MedicineDetailSheet`, `EmergencySearchDialog` *(pending removal in Issue 12)*
  * [`lib/features/chemist_counter/`](../lib/features/chemist_counter/): `SaltEquivalenceService`, `ChemistCounterScreen`, `PrescriptionScanModal`, `ChemistCartItem`, `SmartBuyResult`
  * [`lib/features/ocr_ingestion/`](../lib/features/ocr_ingestion/): `GeminiVisionScannerService`, `ImageCropperService` (4-corner bilinear perspective warp + 90° rotation), `OcrScannerScreen`, `PrescriptionCropScreen`, `OcrReviewController`
  * [`lib/features/medicine_catalog/`](../lib/features/medicine_catalog/): `MedicineRecord`, `MedicineCatalogRepository`, `CatalogSearchService`
  * [`lib/features/notifications/`](../lib/features/notifications/): `AdherenceScreen`, `NotificationAlarmService`
  * [`lib/features/drug_interactions/`](../lib/features/drug_interactions/): Offline pairwise interaction check from `assets/data/drug_interactions.json`
  * [`lib/features/profiles/`](../lib/features/profiles/): Multi-profile support (`profile-primary-self` default)

---

## 6. Past Issues Resolved (Committed History Summary)

| # | Summary | Outcome |
|---|---|---|
| **1** | Remove "Estimated Pharmacy Savings" ticker & rupee estimates | 🟢 Completed (`d45fed5`) |
| **2** | Visual overhaul (Emerald Teal theme, shadows, rounded cards, micro-dashboard) | 🟢 Completed (`f81024f`) |
| **3** | Fix keyboard & header pixel overflow on 2AM Quick Finder dialog | 🟢 Completed (`0e36e59`) — *(now slated for full removal in Issue 12)* |
| **4** | Remove static "Demo Data" button & `DemoDataSeeder` | 🟢 Completed (`bb76893`) |
| **5** | Form-aware quantities in Chemist Counter (1 unit for syrups/liquids/tubes, stepper) | 🟢 Completed (`c6c7115`) |
| **6** | Fix bottom pixel overflow when focusing Chemist Counter search bar | 🟢 Completed (`5003087`) |
| **7** | Remove duplicate AppBar "Scan Slip" icon button on Chemist Counter | 🟢 Completed (`c0d65c6`) |
| **8** | Dynamically wrap `PrescriptionScanModal` initial height (~50%) instead of 88% void | 🟢 Completed (`7ebad3d`) |
| **9** | Add 90° anti-clockwise rotate & style dual Teal rotate buttons on Crop screen | 🟢 Completed (`3018644`, `4617233`) |
| **10** | Structured dosage parsing (`101`, `111`, `001`, days, meal timing, liquid defaults) | 🟢 Completed (`e97efe1`) |
| **11** | Architecture & feasibility report for Gemini Vision OCR (`docs/GEMINI_VISION_HYBRID_OCR_FEASIBILITY.md`) | 🟢 Completed (`699445d`) |

---

## 7. Active Sprint Backlog (`Issues 12–19`) & Technical Notes for Next Agent

All remaining work is tracked in [`docs/ISSUES_TRACKER.md`](./ISSUES_TRACKER.md). Below are the exact files, root causes already inspected, and implementation guidance:

### Issue 12 — Remove "2AM Quick Finder" (`EmergencySearchDialog`)
* **Where:** [`cabinet_screen.dart`](../lib/features/cabinet/presentation/screens/cabinet_screen.dart) (`_showEmergencyDialog` + `⚡ 2AM Quick` AppBar action), [`emergency_search_dialog.dart`](../lib/features/cabinet/presentation/widgets/emergency_search_dialog.dart), [`test/emergency_search_dialog_test.dart`](../test/emergency_search_dialog_test.dart). Also audit dead `findBySymptom` / [`catalog_search_service.dart`](../lib/features/medicine_catalog/domain/services/catalog_search_service.dart).

### Issue 13 — Remove All Gemini/AI Branding, Trust Tile & Key Override UI
* **Where:**
  * [`ocr_scanner_screen.dart`](../lib/features/ocr_ingestion/presentation/screens/ocr_scanner_screen.dart): Remove `Gemini Vision AI` trust chip (keep only `Crop First` & `246k Salt Verify`), remove `Icons.vpn_key_outlined` AppBar button & `Configure API Key` buttons, replace `"AI Strip & Box Scanner"`, `"Gemini AI"`, `"Gemini Vision Result"`, `"AI Extracted • Manual Check"` with clean neutral copy (e.g., `"Strip & Box Scanner"`, `"Scan Result"`, `"Smart Scanner"`).
  * [`prescription_scan_modal.dart`](../lib/features/chemist_counter/presentation/widgets/prescription_scan_modal.dart): Remove key icon button, `showGeminiApiKeyDialog` calls, and all `"Gemini"` / `"AI"` wording in header, prompt, loading spinner, and error messages.
  * [`prescription_crop_screen.dart`](../lib/features/ocr_ingestion/presentation/screens/prescription_crop_screen.dart): Replace `"Gemini AI"` in `tipText` with neutral copy.
  * Delete [`gemini_api_key_dialog.dart`](../lib/core/config/gemini_api_key_dialog.dart) and simplify [`GeminiConfigService`](../lib/core/config/gemini_config_service.dart) if override UI is removed (keep `.env` / `--dart-define` resolution working silently).

### Issue 14 — Fix Catalog Search Ranking (`dolo` → `Dolo 650` first, not `Aeldolo 650`)
* **Root Cause:** [`MedicineCatalogRepository.searchMedicines`](../lib/features/medicine_catalog/data/repositories/medicine_catalog_repository.dart#L32-L38) executes `WHERE medicines_fts MATCH ? LIMIT ?` **with no `ORDER BY` ranking**, and the fallback `LIKE '%query%'` orders purely alphabetically (`Aeldolo` < `Aldoloc` < `Dolo`). Also verify how SQLite FTS5 matches `dolo*` against `indian_medicines.db` (e.g., whether punctuation/substrings or fallback query runs, or if `LIMIT 20` cuts off exact matches before sorting).
* **Fix Goal:** Fetch a wider candidate pool or rank directly in SQL/Dart by relevance tier:
  1. Exact brand match (`LOWER(brand_name) = LOWER(query)`)
  2. Starts with query (`LOWER(brand_name) LIKE LOWER(query || '%')`)
  3. Any word in `brand_name` starts with query (`LOWER(brand_name) LIKE LOWER('% ' || query || '%')`)
  4. Shorter brand name length + alphabetical tie-breaker (so `Dolo 650 Tablet` beats `Dolo-650 Drop` or `Aeldolo 650`).

### Issue 15 — Fix Pixel Overflows & Clipped Text
* **Diagnosed Root Causes:**
  1. **Cabinet Overview ([`cabinet_screen.dart`](../lib/features/cabinet/presentation/screens/cabinet_screen.dart#L473-L556)):** 3 horizontal `_buildMetricTile` items place a 32px icon next to text inside narrow 1/3-width columns, clipping `"Low Stock"` / `"Expired / Alert"` with ellipsis. Refactor into centered vertical/stacked metric cards or compact layout so full labels render cleanly at 360px width.
  2. **Add to Cabinet (`16px` right overflow in [`add_medicine_screen.dart`](../lib/features/cabinet/presentation/screens/add_medicine_screen.dart#L226-L232)):** `DropdownButtonFormField<String>` inside a half-width `Row` lacks `isExpanded: true`, causing `'Ophthalmic Drop'` / `'Nasal Spray'` + caret to overflow right by 16px. Add `isExpanded: true` (and `overflow: TextOverflow.ellipsis` on items) and audit all rows.
  3. **Strip & Box Scanner ([`ocr_scanner_screen.dart`](../lib/features/ocr_ingestion/presentation/screens/ocr_scanner_screen.dart)):** Same missing `isExpanded: true` on `DropdownButtonFormField<String>` for `_selectedLocation` (`'Living Room Drawer'`) and `_selectedForm`, plus audit header/review rows at `360x640`.
* **Verification:** Add widget overflow tests at `360x640` (and high textScaleFactor if helpful) checking `tester.takeException() == null`.

### Issue 16 — Optional Expiry on Prescription Sync, `15 tabs (in 1 strip) × 2 strips`, & SOS 1-Strip Default
* **Diagnosed Gaps:**
  1. [`ChemistCounterScreen._syncPurchasedToCabinet`](../lib/features/chemist_counter/presentation/screens/chemist_counter_screen.dart#L113) currently **hardcodes `printedExpiry: '12/2027'`** when adding purchased medicines! Must prompt user whether to enter an Expiry Date (`MM/YYYY`) for each added item (or skip to leave unmarked as `'Unspecified'`, never a fabricated date).
  2. Propagate catalog `packQuantity` (tabs per strip) into [`ChemistCartItem`](../lib/features/chemist_counter/data/models/chemist_cart_item.dart) and [`PrescriptionItemCandidate`](../lib/features/ocr_ingestion/data/models/prescription_item_candidate.dart) so cards/confirmations display strip math clearly (e.g., `15 tabs (in 1 strip) × 2 strips = 30 tabs` when applicable).
  3. For **SOS / PRN** medicines (`frequency` is `SOS` / `PRN`), set default quantity to **1 full strip** (`packQuantity`, e.g., 10 or 15 tablets) instead of `1` tablet (update both `GeminiVisionScannerService` prompt/resolution and manual/edit flows).

### Issue 17 — Detect Existing Cabinet Medicine When Adding & Support Top-Up Quantity
* **Goal:** While adding a medicine (in [`AddMedicineScreen`](../lib/features/cabinet/presentation/screens/add_medicine_screen.dart) and/or purchase flows), compare brand name / active salt + strength against `cabinetNotifierProvider`.
* **Behavior:** If a match already exists in the cabinet, show a tappable card/banner: `"Already Present in your Cabinet: <Brand Name>"`. When tapped, reveal the currently available quantity in cabinet and let the user specify how many units/strips they are adding/buying to increment and update the existing [`CabinetItem`](../lib/features/cabinet/data/models/cabinet_item.dart).

### Issue 18 — Enforce Prescribed Daily Dose Limits on Adherence
* **Diagnosed Root Cause:** [`AdherenceScreen._recordDose`](../lib/features/notifications/presentation/screens/adherence_screen.dart#L18-L34) and [`DoseDepletionService.markDoseTaken`](../lib/features/cabinet/domain/services/dose_depletion_service.dart) have no daily tracking—tapping **"Taken"** 10 times immediately drains an entire strip in one sitting.
* **Fix Goal:** Add a `dose_logs` table (in `CabinetDbHelper` v3) recording `schedule_id`, `taken_date` (`YYYY-MM-DD`), `doses_taken`, `last_taken_at`. Enforce daily limit according to the schedule/prescription so once a scheduled slot (or daily max) is marked Taken today, the button shows `"Taken Today ✓"` (disabled) and refuses further decrements until the next day/slot.

### Issue 19 — Custom Time Picker, Exact Alarm Wiring & Grouped Escalating Missed-Dose Follow-Ups
* **Diagnosed Root Causes (Verified in Code):**
  1. [`AdherenceScreen._showAddScheduleDialog`](../lib/features/notifications/presentation/screens/adherence_screen.dart#L75-L82) uses a hardcoded 5-item dropdown (`['08:00', '13:00', '16:00', '20:30', '22:00']`) instead of `showTimePicker`.
  2. [`AdherenceScreen`](../lib/features/notifications/presentation/screens/adherence_screen.dart#L123-L125) saves schedules to SQLite **without ever calling [`NotificationAlarmService.scheduleDoseAlarm`](../lib/features/notifications/services/notification_alarm_service.dart#L65)**!
  3. [`NotificationAlarmService`](../lib/features/notifications/services/notification_alarm_service.dart):
     * Calls `tz.initializeTimeZones()` without calling `tz.setLocalLocation(...)` (falls back to UTC instead of device local timezone like `Asia/Kolkata`!).
     * References `RawResourceAndroidNotificationSound('notification')`, which does **not exist** in `android/app/src/main/res/raw/`.
     * Does not request Android 13+ `POST_NOTIFICATIONS` or Android 12+ `requestExactAlarmsPermission()` at runtime.
* **Fix Goal:**
  * Replace fixed dropdown with `showTimePicker`.
  * Fix timezone resolution (`tz.setLocalLocation` / `flutter_timezone` or offset-based TZ fallback), permissions, and sound/alarm attributes so scheduled notifications actually fire reliably at exact times.
  * Implement **escalating missed-dose follow-ups** if unmarked: **+1h**, **+2h**, **+3h**, and **11:00 PM** (*"Did you miss your medicine or did you forget to mark it?"*), **grouping multiple pending medicines** due/missed in the same window into one single notification, and automatically cancelling/resyncing pending follow-ups when doses are marked **Taken**.

---

## 8. Working Protocol & Commands for Next Agent

1. **Follow [`docs/ISSUES_TRACKER.md`](./ISSUES_TRACKER.md) strictly one issue at a time:**
   * Inspect & fix only the current approved issue (starting with **Issue 12** once user says go).
   * Update [`docs/ISSUES_TRACKER.md`](./ISSUES_TRACKER.md) status & detailed remediation log (`Root Cause`, `Changes Made`, `Redundant Code Removed`, `Verification Status`).
   * Wait for user verification before committing and moving to the next issue!
2. **Keep `.env` & `assets/config/.env` private:** Never stage or expose raw API keys in commits or docs.
3. **Standard Verification Commands:**
   ```powershell
   flutter analyze
   flutter test
   # Optional DB rebuild (reads %USERPROFILE%\Downloads\A_Z_medicines_dataset_of_India.csv):
   python tool/build_full_database.py
   # Optional APK build:
   flutter build apk --debug
   ```
4. **Current Baseline Status (Before Starting Issue 12):**
   * `flutter analyze`: **0 issues found**.
   * `flutter test`: **27/27 tests passed** across all 7 test files under `test/`.
