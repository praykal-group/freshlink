# I-CCMS — AI-Based Logistics Management System for Fishery, Fruits & Vegetables

Tracks every perishable batch from the dock or farm to the buyer, keeps predicting its remaining shelf life, and diverts the cargo before it spoils.

## Problem and solution

Fish, fruit and vegetables spoil quickly when temperature, timing or handling go wrong, and the loss is usually discovered only at delivery. I-CCMS follows each **batch** end to end: it is registered and graded at the dock or farm, stored in the right chamber, planned onto trips from a demand forecast, and monitored in transit by an IoT pod. When the predicted shelf life drops below the time still needed to reach the buyer, an incident engine chooses a fix: tell the driver, divert to a backup buyer or cold storage, or send a rescue vehicle. Every step is written to a hash-chained, tamper-evident journey log that anyone can check with the QR code on the crate.

## Key features

- **Batch onboarding** (SYN-03, FO): catch / harvest profile, NFC / QR / UHF tags, Bluetooth labels, voice input in English, Hindi and Marathi, works offline.
- **Visual grading** (SYN-05): three guided photos → YOLOv8 grade A/B/C + defects (served as ONNX).
- **Storage decision**: blast chiller or ripening / ethylene-control chamber by product physiology.
- **Shelf life** (SYN-04): Cox proportional-hazards model recomputed when a threshold is crossed.
- **Demand forecast and planning**: 7-day forecast → FEFO draft orders → manager approval → genetic-algorithm route optimiser (DVRPTW, SYN-06).
- **Telemetry pipeline** (SYN-01): IoT pod (simulated) → MQTT over TLS → Kafka → InfluxDB; JSON and binary packets; threshold checks and exposure tracking.
- **Alerts** (SYN-07): push, SMS and email when an excursion lasts more than 15 minutes, with escalation.
- **Incidents and diversion** (SYN-08, W-1/W-2): driver fix / divert to a backup buyer or cold storage / rescue pickup; buyers accept offers from an SMS link, no app needed.
- **Driver app** (DA): trips, in-app map with offline tiles and a hand-off to Google Maps, live cargo status, loud alerts, reroutes, incidents, SOS, proof of delivery (scan + signature + photo).
- **Traceability** (SYN-09, W-4): hash-chained trace events (insert-only at the database level) and a signed public trace page per batch.
- **Control Tower**: live map and KPIs, alerts and incidents, forecasts, planning, buyers, reports, users and master data; the same code runs as the web console.
- **Offline-first field apps**: encrypted local database and an outbox that syncs each change exactly once.
- **In-app updates**: GitHub Releases → backend → verified, resumable APK download → Android's installer ([docs/UPDATE_SYSTEM.md](docs/UPDATE_SYSTEM.md)).

## Dashboards and roles

| Role | Client | Purpose |
|------|--------|---------|
| `DRIVER` | Driver APK | Trips, navigation, cargo status, alerts, reroutes, incidents, SOS, proof of delivery |
| `OPERATOR` | Operator APK | Batch registration, tagging, grading photos, storage, labels, receiving, loading |
| `MANAGER` | Control Tower APK + web console | Live monitoring, alerts / incidents, forecasts, planning and approvals, buyers, reports |
| `ADMIN` | Control Tower APK / web | Everything a manager can do + master data, users, remote config |
| Backup buyer / cold storage | No app: SMS link → server-rendered offer page | Accept or reject diversion offers |
| Consumer / retailer | No app: QR → server-rendered trace page | View the verified batch journey |

Each APK contains only its own dashboard's code; this is checked on the compiled binary (`scripts/verify_apk_isolation.sh`).

## Tech stack

| Layer | Technology |
|-------|-----------|
| Mobile + web console | Flutter 3.44 (Dart 3.12), Riverpod, go_router, drift + SQLCipher, flutter_map |
| Backend | NestJS 11 on Node.js 24 (TypeScript), Prisma 6, two processes: `api` and `worker` |
| Database | PostgreSQL 16 (AWS RDS in production) |
| Telemetry / messaging | Mosquitto MQTT (TLS), Apache Kafka (KRaft), InfluxDB 2.7, Redis 7 + BullMQ |
| ML service | Python 3.12, FastAPI, ONNX Runtime (YOLOv8, LSTM), lifelines (Cox PH), LightGBM, DEAP (GA), OR-Tools (baseline only) |
| Identity | Supabase Auth (Google, email + password, phone OTP); roles stay in our own database |
| Notifications | Firebase Cloud Messaging, SMTP, self-hosted httpSMS (Android SMS gateway) |
| Hosting | One AWS EC2 host (Docker Compose), RDS, S3, SSM Parameter Store, CloudWatch, Nginx + Let's Encrypt |
| CI / releases | GitHub Actions, GitHub Releases |

## Architecture

```
 IoT Simulator (Python) --MQTT/TLS:8883--> Mosquitto --bridge--> Kafka [truck-telemetry]
                                                               |      [quality-scans][order-transactions][alerts]
 Flutter APKs (driver/operator/manager) --HTTPS/WSS--> Nginx --> NestJS api (REST + Socket.IO)
 Flutter web console (manager) ----------HTTPS------> Nginx (/console static)       |
 Public trace / offer pages <------------HTTPS------- NestJS api (Handlebars)       |
                                                                                    v
 NestJS worker: kafka consumers (telemetry-writer, threshold-processor, exposure-aggregator, scan-consumer),
                BullMQ jobs (escalations, offer timeouts, shelf-life refresh, forecast nightly, reefer health,
                data tiering, GitHub release sync)
        |                 |                    |                     |
   RDS PostgreSQL     InfluxDB 2.7          Redis 7          ML service (FastAPI, internal only)
   (primary)          (telemetry ≤30d)      (queues/cache)    vision | shelf-life | forecast | routing
        S3 bucket (photos, PoD, voice, telemetry archive)     FCM / SMS / SMTP (notifications)
```

More: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/DATABASE.md](docs/DATABASE.md).

## Screenshots

To be added. Placeholders: `docs/screenshots/driver-trip.png`, `docs/screenshots/driver-alert.png`, `docs/screenshots/operator-batch-wizard.png`, `docs/screenshots/operator-grading.png`, `docs/screenshots/manager-dashboard.png`, `docs/screenshots/manager-planning.png`, `docs/screenshots/web-console.png`, `docs/screenshots/trace-page.png`.

## Folder structure

| Folder | What |
|--------|------|
| `server/` | NestJS backend: `src/modules/*` (one folder per domain module), `src/workers/` (Kafka consumers, BullMQ jobs), `prisma/` (schema, migrations, seed, `sql/roles.sql`), `views/` (trace and offer pages) |
| `client/` | Flutter: `lib/core/` (theme, network, storage, sync, auth, updates, …), `lib/shared/`, `lib/apps/{driver,operator,manager}/`, `lib/l10n/` (EN/HI/MR), `android/` (per-flavor manifests, `ApkInstallerPlugin.kt`) |
| `ml/` | `service/` (FastAPI inference, model registry), `training/` (vision, shelf life, forecast, routing) |
| `simulator/` | IoT pod simulator (`sim.py`, scenarios, binary packet format) |
| `deploy/` | dev and production Docker Compose, Mosquitto, Nginx, AWS provisioning, httpSMS, cron |
| `scripts/` | build, release, isolation check, deploy, backups, env rendering, secret scan |
| `release/` | `versions.json` (per flavor) and release notes |
| `docs/` | specification, status, decisions, testing, API, build, deployment, update system, logs |

## Prerequisites

| Tool | Version |
|------|---------|
| Node.js | 24 (see `server/package.json` `engines`) |
| Flutter / Dart | 3.44.0 / 3.12 (pinned in `client/pubspec.yaml`) |
| JDK | 17 (Android builds) |
| Android SDK | platform and build-tools installed by Android Studio / `sdkmanager` (BUILD_GUIDE.md) |
| Python | 3.12 (ML service, simulator, scripts) |
| Docker | Docker Desktop / Engine with Compose v2 |
| Git Bash | on Windows, for the `scripts/*.sh` |

## Local setup

```bash
# 1. Infrastructure (Postgres 5433, Redis, Kafka, InfluxDB, Mosquitto, ML service)
docker compose -p iccms-dev -f deploy/docker-compose.dev.yml up -d --wait

# 2. Backend
cd server
cp .env.example .env            # dev values; nothing secret is needed for a first run
npm ci
npx prisma migrate deploy       # schema
npx prisma db seed              # master data + demo records
npm run dev:api                 # http://localhost:3000/api/v1  (Swagger: /api/docs)
npm run dev:worker              # second terminal: MQTT bridge, Kafka consumers, scheduled jobs

# 3. ML service (if not using the container)
cd ml/service && pip install -r requirements.txt && uvicorn app.main:app --port 8000

# 4. Simulated trucks
pip install -r simulator/requirements.txt
python simulator/sim.py --devices 5 --scenario simulator/scenarios/normal.yaml --broker mqtt://localhost:1883

# 5. Apps (copy client/env/example.json to client/env/dev.json first)
cd client && flutter pub get
flutter run --flavor driver   -t lib/main_driver.dart   --dart-define-from-file=env/dev.json
flutter run --flavor operator -t lib/main_operator.dart --dart-define-from-file=env/dev.json
flutter run --flavor manager  -t lib/main_manager.dart  --dart-define-from-file=env/dev.json
flutter run -d chrome         -t lib/main_manager.dart  --dart-define-from-file=env/dev.json   # web console
```

Sign-in needs a Supabase project; until one exists the apps start on the login screen (BUILD_GUIDE.md §2, DEPLOYMENT.md).

## Environment configuration

- Backend: every variable, its meaning and default is in [`server/src/config/env.schema.ts`](server/src/config/env.schema.ts); dev values in `server/.env.example`; production values come from SSM Parameter Store ([docs/DEPLOYMENT.md](docs/DEPLOYMENT.md)). The API refuses to start with an invalid configuration.
- Apps: `client/env/<env>.json` holds public build values only ([docs/BUILD_GUIDE.md](docs/BUILD_GUIDE.md) §2).
- Never commit `.env*` (except `.env.example`), keystores, `key.properties`, `google-services.json`, model weights or datasets; `scripts/secret_scan.sh` checks before each commit.

## APK builds

```bash
scripts/build_apk.sh driver   prod     # dist/iccms-driver-<ver>-<code>-arm64-v8a.apk + -armeabi-v7a.apk
scripts/build_apk.sh operator prod
scripts/build_apk.sh manager  prod
scripts/verify_apk_isolation.sh driver # each APK contains only its own dashboard
```

Release signing uses `client/android/key.properties` (gitignored; BUILD_GUIDE.md §6). Without it Gradle signs with the debug key and warns.

## APK downloads and in-app updates

Releases are published by `.github/workflows/release-android.yml` to the GitHub Releases page of the releases repository configured as `RELEASES_REPO` (this repository's Releases page when it is not set). Each release has one APK per ABI, its SHA-256, and notes.

Once installed, the apps update themselves: they ask our backend (never GitHub directly) whether a newer release exists, download it with resume support, check its SHA-256, package name and signing certificate, and hand it to Android's own installer — the user always confirms, and data is kept. Releases can be marked beta (opt-in) or mandatory. Details: [docs/UPDATE_SYSTEM.md](docs/UPDATE_SYSTEM.md).

## AWS deployment

One EC2 host runs the Docker Compose stack (api, worker, ML, Kafka, Mosquitto with TLS on 8883, InfluxDB, Redis, httpSMS) behind Nginx with Let's Encrypt; PostgreSQL is RDS; uploads go to S3; secrets live in SSM; logs and alarms in CloudWatch. Provisioning, server setup, deploy with automatic rollback, backups and the restore drill are scripted: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md). As of M14 the infrastructure code is written and checked locally; **nothing has been provisioned yet**.

## Testing

```bash
cd server && npm test            # backend unit tests (Jest)
cd client && flutter test        # app unit, widget and flow tests (incl. text scale 2.0 in EN/HI/MR)
cd client && flutter analyze
cd ml/service && pytest          # ML service
deploy/prod_check/run.sh         # the production compose file, locally
```

Results per milestone, what was **not** run, measured metrics and known issues: [docs/TESTING.md](docs/TESTING.md).

## Milestones

| # | Milestone | Status |
|---|-----------|--------|
| M1 | Repository, architecture and tooling | Done |
| M2 | Database schema, migrations and seed | Done |
| M3 | Backend foundation, authentication and RBAC | Done (Supabase e2e not run) |
| M4 | Batches, files, storage path and traceability | Done (S3 not run) |
| M5 | ML I: vision grading and shelf life | Code done; **no trained models yet** |
| M6 | ML II: demand forecast and route optimiser | Done (simulated / synthetic data) |
| M7 | Orders, FEFO planning, trips and dispatch | Done |
| M8 | Telemetry pipeline, alerts and notifications | Done (SRV-02 latency not verified) |
| M9 | Incident engine, backup buyers, diversion and rescue | Done on the dev stack |
| M10 | Mobile foundation | Done (no device / real logins yet) |
| M11 | Operator APK | Done (phone checks pending) |
| M12 | Driver APK | Done (phone checks pending) |
| M13 | Control Tower APK + web console | Done (live manager day pending) |
| M14 | AWS infrastructure and deployment | Code done, **not provisioned** |
| M15 | In-app updates, GitHub releases, final QA, README | Code done; real-device update tests pending |

The authoritative, detailed table (with what each "pending" means) is [docs/PROJECT_STATUS.md](docs/PROJECT_STATUS.md).

## SDG mapping

- **SDG 2 — Zero Hunger:** less post-harvest and post-catch loss means more food reaches people.
- **SDG 3 — Good Health and Well-being:** temperature-controlled, traceable cargo lowers the risk of spoiled food being sold.
- **SDG 9 — Industry, Innovation and Infrastructure:** IoT, AI and cloud tooling for small cold-chain operators.
- **SDG 12 — Responsible Consumption and Production:** diversion and rescue turn would-be waste into sales.
- **SDG 13 — Climate Action:** shorter, optimised routes and less spoiled cargo reduce emissions per delivered kilogram.
- **SDG 14 — Life Below Water:** better-kept catch reduces the pressure to over-fish to cover losses.
- **SDG 15 — Life on Land:** less wasted produce means less land, water and fertiliser spent on food nobody eats.

## Licence notes

- No licence has been chosen for this repository yet; until one is added, all rights are reserved by the authors.
- **YOLOv8 (Ultralytics) is AGPL-3.0.** Using it in this academic project is accepted (D-18); a commercial or closed deployment would need an Ultralytics licence or a different model.
- **httpSMS** (NdoleStudio, AGPL-3.0) is self-hosted unmodified as a separate service.
- Map tiles: © OpenStreetMap contributors (ODbL); the apps show the attribution.
- Other dependencies keep their own licences (see `server/package.json`, `client/pubspec.yaml`, `ml/service/requirements.txt`).

## Contributing and maintenance

- **Branching:** `main` is always releasable; work on short-lived branches and merge through pull requests with green CI.
- **Commits:** `type(scope): summary` (e.g. `feat(m12): …`, `fix(sync): …`, `release(driver): v1.3.0 (13)`), with requirement IDs in the body where they apply.
- **Before each commit:** `scripts/secret_scan.sh`, the tests of what you changed, and the docs in `docs/` that the change affects (status, changelog, decisions, testing).
- **Releasing an APK:** `scripts/release.sh <flavor> <major|minor|patch>` → write the notes → `scripts/release.sh <flavor> --tag` → push the tag ([docs/UPDATE_SYSTEM.md](docs/UPDATE_SYSTEM.md)).
- **Deploying the backend:** tag and run `scripts/deploy.sh` / the `deploy` workflow ([docs/DEPLOYMENT.md](docs/DEPLOYMENT.md)).
- **Keystore warning:** keep two offline backups of the upload keystore and its passwords. If it is lost, installed apps can never be updated again — every user would have to uninstall (losing local data) and install a new app.

## Team and credits

To be added.
