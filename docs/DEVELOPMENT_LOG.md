# Development Log

## M1 — Repository, Architecture and Tooling (2026-11-13)

**Implemented**
- Root: `.gitignore` (covers all Section 19.5 never-commit items), `.editorconfig`, `README.md` skeleton, `release/versions.json`.
- `server/` (NestJS, replaces the Vite/React template): `api` (`src/main.ts`) and `worker` (`src/worker.ts`) entry points, zod env schema with fail-fast (refuses `SMS_PROVIDER=console` in production), typed `AppConfig`, nestjs-pino logging with requestId + redaction, global error envelope filter (incl. Prisma P2002/P2025 mapping), `/api/v1/health` and `/api/v1/health/ready` (checks ML).
- `ml/service/`: FastAPI app with `X-Internal-Token` middleware (constant-time compare) and `/health`; Dockerfile; `models/registry.json`; pytest for 200/401.
- `client/` (Flutter): package renamed `iccms`, Android namespace `in.iccms.app`, 3 product flavors (`in.iccms.driver|operator|manager`) with app names and per-flavor permission manifests; `bootstrap.dart`, `main_{driver,operator,manager}.dart`, `apps/<flavor>/{router,module_tag}.dart`, `FlavorRouter` interface in `core/config`, folder skeleton for `core/` and `shared/`; widget test per flavor; `env/dev.json`.
- `deploy/docker-compose.dev.yml` (postgres + ml), `scripts/check_flavor_isolation.sh`, `scripts/secret_scan.sh`, `.github/workflows/ci.yml`.
- Docs from Section 18 created; DECISIONS D-01…D-30.

**Removed:** `server/` React template; `client/{ios,macos,linux,windows}`; `client/lib/main.dart`.

**Tests:** not run by user instruction. Build/analyze/scripts results are in TESTING.md.

**Limitations / pending:** Kafka, Redis, Mosquitto, InfluxDB not in the dev stack yet (D-26). Theme is a seed-colour placeholder until M10. No launcher icons per flavor yet (M10).

**Repro**
```bash
cd server && cp .env.example .env && npm install && npm run dev:api
cd ml/service && pip install -r requirements.txt && ML_INTERNAL_TOKEN=dev-internal-token uvicorn app.main:app --port 8000
cd client && flutter run --flavor driver -t lib/main_driver.dart --dart-define-from-file=env/dev.json
```

## M2 — Database Schema, Migrations and Seed (2026-11-13)

**Implemented**
- `server/prisma/schema.prisma`: 36 tables, 40 enums, indexes (incl. DESC and GIN) per Section 7.
- Migrations: `20261113000000_init` (generated offline), `20261113000100_constraints` (CHECKs, partial unique active-device index, trace_events revoke).
- `prisma/sql/roles.sql`: idempotent role creation, default privileges, insert-only `trace_events` for `iccms_app`.
- `prisma/seed.ts`: idempotent upserts for sites, storage units, products, users, vehicles, IoT devices, buyers, app_config.
- `src/infra/prisma/{prisma.service,prisma.module}.ts`, wired into api + worker; `/health/ready` now checks the DB; `DATABASE_URL` required.
- `deploy/influx/setup.sh`; npm scripts `db:migrate|deploy|reset|seed`.

**Files created:** `server/prisma/**`, `server/src/infra/prisma/*`, `deploy/influx/setup.sh`. **Modified:** `server/package.json`, `server/src/{app.module,worker.module}.ts`, `server/src/config/env.schema.ts`, `server/src/modules/health/health.service.ts`, docs.

**Tests:** static checks only; DB checks deferred (TESTING.md).

**Limitations / pending:** product limits are indicative values; migrations not yet applied to any database.

**Repro**
```bash
psql "$MASTER_URL" -v app_password=... -v migrator_password=... -f server/prisma/sql/roles.sql
cd server && DATABASE_URL=postgresql://iccms_migrator:...@localhost:5432/iccms npm run db:deploy && npm run db:seed
```

## M3 — Backend Foundation, Authentication and RBAC (2026-11-13)

**Implemented**
- `common/auth/`: `JwtVerifier` (jose, injected key source), `AuthUser`/`AppRequest`, decorators (`@Public`, `@Roles`, `@AllowUnverifiedEmail`, `@SkipDeviceCheck`, `@CurrentUser`), `Ownership` helpers.
- `common/guards/`: `VersionGateGuard`, `SupabaseAuthGuard`, `FlavorRoleGuard`, `DeviceGuard`, `RolesGuard`, `UserThrottlerGuard`, registered in that order.
- `common/interceptors/audit.interceptor.ts`; `common/cache/ttl-cache.ts` (TTL cache + rate limiter, D-35).
- `infra/supabase/supabase-admin.service.ts` (create phone user, invite email, ban/unban, email-confirmed lookup).
- Modules: `auth` (/me*), `users` (admin), `sms` (console + httpSMS), `hooks` (Supabase Send SMS Hook, httpSMS webhook), `masters` (CRUD + bundle/ETag), `remote-config` (typed keys).
- `main.ts`: raw body for hook signatures, Swagger (non-prod), trust proxy. Env: `SUPABASE_URL` required; httpSMS settings validated together.

**Tests:** 78 unit tests pass (TESTING.md). e2e deferred.

**Limitations / pending:** caches and rate limits are in-process (D-35); no Supabase project yet; the "SMS gateway down" alert is a log line until M8; API not booted (no DB credentials).

**Repro**
```bash
cd server && npm test
```

## M4 — Batches, Files, Storage Path and Traceability (2026-11-13)

**Implemented**
- `common/hashing/hashing.ts` (canonical JSON, record hash, trace hash, chain verify, trace signature); `common/pagination.ts`.
- `modules/trace` (append inside the caller's transaction with a batch row lock; verify; signed URL).
- `infra/s3/s3.service.ts`, `modules/files` (presign with signed uploader metadata, attach checks, download URL).
- `modules/storage` (path rules, unit ranking, atomic reserve/release/resize).
- `modules/batches` (create, list, detail, edit window, edit requests, tags, images, storage, receive, label, timeline, shelf life).
- `modules/sync` (ordered, idempotent outbox, role checks per op type).
- `modules/public-pages` + `views/trace.hbs` (served at `/t`, CSP, no PII).
- `infra/events/event-bus.service.ts` (quality-scans stub).

**Files modified:** `src/app.module.ts`, `src/main.ts` (prefix exclude for `/t`), `src/config/env.schema.ts`, `.env.example`, docs.

**Tests:** 140 unit tests pass (TESTING.md). DB/S3/phone checks deferred.

**Limitations / pending:** receive has no trip binding yet (D-50); receiving photos have no dimensions (D-46); events are not sent to Kafka until M8; temperature summary on the trace page is a placeholder until M8.

**Repro**
```bash
cd server && npm test
```

## M5 — ML Service I: Vision Grading and Shelf-Life (2026-11-13)

**Implemented**
- `ml/service/app/core/`: `registry.py` (active versions, sha256 check), `vision.py` (letterbox, YOLOv8 decode, NMS, grade rule, ONNX wrapper), `shelf_life.py` (Q10, Weibull curve, Cox from parameters), `images.py` (parallel, size-capped photo download), `state.py`, `errors.py`; `schemas/api.py`; routers `vision.py`, `shelf_life.py`; `main.py` (lifespan model loading, error handlers, `/v1/models`).
- `ml/training/`: `vision/train_yolo.py` + `data_{fish,produce}.yaml`, `shelf_life/train_cox.py`, `requirements-train.txt`, README, DATA_SOURCES templates.
- `scripts/register_model.py`, `scripts/fetch_models.py` + `.sh`.
- Backend: `infra/ml/ml-client.service.ts`; `modules/shelf-life` (service, Q10 copy, cargo-status stub); `modules/grading` (service, controller, photo selection); `BatchesService.loadForUser` made public; `FilesService.internalUrl`.

**Tests:** ML 45 pass; backend 162 pass (TESTING.md). Model metrics not measured (no data).

**Limitations / pending:** no datasets → no models (D-57); exposure-based shelf life waits for telemetry (M8, D-59); `cargo.status` is a log line until the realtime gateway (M7).

**Repro**
```bash
cd ml/service && python -m venv .venv && .venv/Scripts/pip install -r requirements.txt -r requirements-dev.txt && .venv/Scripts/python -m pytest -q
cd server && npm test
```

## M6 — ML Service II: Demand Forecast and Route Optimiser (2026-11-13)

**Implemented**
- `ml/service/app/core/routing/`: `travel.py`, `problem.py`, `ga.py` (DEAP GA + cheapest insertion + local search), `baseline.py` (OR-Tools); `schemas/routing.py`, `routers/routing.py`.
- `ml/service/app/core/forecast/`: `calendar.py`, `simulate.py`, `features.py`, `model.py`, `weather.py`; `schemas/forecast.py`, `routers/forecast.py`; registry supports multi-file models.
- `ml/training/forecast/`: `train_forecast.py`, `simulate_sales.py`, `agmarknet.py`, `open_meteo.py`; `ml/training/routing/`: `solomon.py`, `benchmark.py`; committed `metrics-m06.json` for both.
- `scripts/register_model.py` and `fetch_models.py` handle the forecast directory model.
- Backend: `infra/ml/ml.module.ts`; `modules/forecast` (service, controller); `workers/jobs/forecast.job.ts`; worker module wiring.

**Bugs found and fixed:** plain GA far behind OR-Tools on 100-customer instances → memetic polish (D-69); a test parsed `...Z` timestamps with Python 3.10 `fromisoformat` (test fixed); Dockerfile needed `libgomp1` for LightGBM.

**Tests:** ML 74 pass; backend 168 pass (TESTING.md).

**Limitations / pending:** Solomon results are on synthetic instances; forecast metrics are on simulated data; the trained forecast model is not registered (D-72); nightly job is a timer until BullMQ (D-71).

**Repro**
```bash
ml/service/.venv/Scripts/python ml/training/forecast/train_forecast.py --out ml/training/forecast/out
ml/service/.venv/Scripts/python ml/training/routing/benchmark.py --out ml/training/routing/out
cd ml/service && .venv/Scripts/python -m pytest -q
```

## M7 — Orders, FEFO Planning, Trips and Dispatch (2026-11-13)

**Implemented**
- `common/{geo,ist,codes}.ts` (haversine, IST days, locked code sequences).
- `modules/planning` (`fefo.ts`, service: run + buildRoutes, controller).
- `modules/orders` (service, controller incl. CSV import, `csv.ts`), `modules/integrations` (ERP endpoint, `signature.ts`, admin keys).
- `modules/trips` (`trip-rules.ts`, service, controller, DTOs), `modules/pod/pod.service.ts`.
- `modules/realtime` (gateway, service, emitter-only module for the worker); `CargoStatusNotifier` emits to trip rooms.
- `modules/sync`: new op types.

**Bugs found and fixed during the milestone:** ERP endpoint validated the body before authenticating (would return 400 instead of 401) → manual validation after the HMAC check; lint caught an unused destructure in the admin key listing.

**Tests:** 210 pass (TESTING.md).

**Limitations / pending:** SOS/alerts move into the alerts module in M8; incident handling in M9; realtime from the worker and telemetry wait for M8; end-to-end day run needs a database.

**Repro**
```bash
cd server && npm test
```

## M8 — Telemetry Pipeline, Alerts and Notifications (2026-11-14)

**Implemented**
- `deploy/docker-compose.dev.yml`: Kafka (KRaft), Redis, Mosquitto (`deploy/mosquitto/`: config, ACL, password-file entrypoint), InfluxDB; Postgres moved to host port 5433.
- `simulator/`: `sim.py`, 7 scenarios, `binary_format.md`.
- `infra/{redis,kafka,influx,queue}`; `common/time-scale.ts`; Redis throttler storage.
- `modules/telemetry` (packet codec, pure threshold engine, device context cache, trip series), `modules/alerts`, `modules/notifications` (push, mail, fallback chain); SMS gateway-down listener.
- Worker: `consumers/{mqtt-bridge,telemetry-writer,threshold-processor,exposure-aggregator}`, `jobs/{maintenance.worker,tiering}`; nightly forecast now a BullMQ cron (`forecast.job.ts` removed).
- Realtime: Redis adapter (API) + emitter (worker). Trips: telemetry endpoint, last reading in cargo status, SOS through alerts. Sync: `GPS_POINTS`, `ALERT_ACK`.
- `server/test/pipeline/run.ts`: live-stack pipeline test.

**Bugs found and fixed during the milestone**
- `minutesToMs` loaded the full env (process exit in unit tests) → reads `TELEMETRY_TIME_SCALE` directly.
- Throttler async options rejected `extraProviders` → inject `REDIS`.
- Duplicate `type` key in the Kafka alert payload; `Notice.data` type mismatch.
- First `compose up` was interrupted during `initdb`, leaving an empty, corrupt Postgres volume → removed that fresh volume and re-initialised.
- Worker crashed on first produce ("does not host this topic-partition", auto-create off) → topics are created before the first produce/subscribe.
- Load test: MQTT `connack timeout` after ~235 connections through `localhost` (::1 on Windows, Docker Desktop IPv6 forwarding) → `127.0.0.1` everywhere (D-96).
- SRV-02 measurement used whole-second packet time and a cold worker → producer warm-up at start, ms-accurate bridge → Influx metric, warm-up round in the test (D-99). **Not re-run.**

**Tests:** 245 unit tests pass; live pipeline run 2: 6 of 7 steps pass, latency not verified (TESTING.md, M8).

**Limitations / pending:** SRV-02 rerun; push/email untested without Firebase/SMTP; two-instance realtime not tested; simulator scenarios not run against the stack.

**Repro**
```bash
cd deploy && MOSQ_DEVICE_COUNT=500 docker compose -p iccms-dev -f docker-compose.dev.yml up -d
cd server && npx prisma migrate deploy && npx prisma db seed
cd server && npm run build && node --env-file=.env dist/worker.js   # .env with TELEMETRY_TIME_SCALE=60
cd server && node --env-file=.env -r ts-node/register/transpile-only test/pipeline/run.ts
```

## M9 — Incident Engine, Backup Buyers, Diversion and Rescue (2026-11-14)

**Implemented**
- `modules/incidents` (pure `incident-rules.ts`, engine service, controller, DTOs), `modules/buyers` (`buyer-rules.ts`, CRUD), `modules/diversions` (`offers.service.ts`, `rerouting.service.ts`, `rescue-rules.ts`, public `offer-page.controller.ts`), `modules/reports` (`report-rules.ts`, service, controller), `modules/maintenance/reefer-health.ts`.
- Worker: `consumers/incident-engine.ts`; jobs `offer-timeout`, `driver-fix-recheck`, `route-response` (alerts queue), `reefer-health` (Mondays 03:00 IST).
- Views `offer.hbs`, `compliance.hbs`; `common/csv-write.ts`; `TelemetryService.vehicleTemps`; shelf-life `onEstimate` hook; alerts `smsManagers` + `resolveBySystem`.
- Trips: order cancellation on route acceptance + incident hooks; PoD: rescue handover.
- Migration: `incidents.rescue_trip_id`.

**Bugs found and fixed during the milestone**
- Classifier slope in real time under the test time scale (would misclassify drift as reefer failure) → config time (D-115).
- Unit tests read `TELEMETRY_TIME_SCALE=60` from `.env` via Prisma → Jest setup pins 1 (D-114).
- Manager rescue override could only pick the nearest truck → any eligible truck, else 422 with the reason.
- Offer page said "1 batches" → singular/plural.
- Live test read offer links only from the worker log (the next offer after a reject is sent by the API) → reads both logs, token checked against the DB.

**Tests:** 282 unit tests; live run 26/26 (TESTING.md, M9).

**Limitations / pending:** driver acceptance and PoD through the API need a Supabase login; reefer health needs real weeks of data; real SMS delivery not tested.

**Repro**
```bash
cd server && npx prisma migrate deploy && npm run build
node --env-file=.env dist/main.js > api.log 2>&1 &
node --env-file=.env dist/worker.js > worker.log 2>&1 &     # .env with TELEMETRY_TIME_SCALE=60
WORKER_LOG=worker.log API_LOG=api.log node --env-file=.env -r ts-node/register/transpile-only test/incidents/run.ts
```

## M10 — Mobile Foundation: Core, Design System, Auth, Offline Sync (2026-11-15)

**Implemented** (`client/`, the spec's `mobile/`)
- `lib/core/`: `config` (flavors, env), `theme` (tokens, theme), `errors`, `utils` (validators, backoff, single flight), `network/api_client.dart`, `storage` (secure store, drift DB + SQLCipher connection, key), `sync` (outbox repository, engine, API, scheduler), `auth` (backend interface, Supabase backend, session controller), `realtime`, `push`, `l10n`, `router`, `providers.dart`.
- `lib/shared/`: widgets (button, status chips + card, text field, async view/skeleton/empty/error, offline banner) and screens (auth: phone, OTP, manager, verify email; app: splash, update required, flavor home, settings, sync queue).
- `lib/l10n/app_{en,hi,mr}.arb`; `lib/apps/<flavor>/router.dart`; `main_<flavor>.dart` without colour literals.
- Android flavors: manifests, icons, signing, desugaring; scripts and BUILD_GUIDE.md.

**Bugs found and fixed during the milestone:** see TESTING.md (M10): version resolution, millisecond dates, dark-theme contrast, Hindi overflow, wrong-role reason never shown after OTP, double sign-out, AGP 9 resValues, notifications plugin needing SDK 37, isolation-script false failure.

**Tests:** 92 Flutter tests; 3 release APKs + web console built; isolation verified.

**Limitations / pending:** no Supabase / Google / Firebase project or upload keystore yet, so real logins, push and the release-key Google sign-in are untested on a device; the emulator did not boot headless here; APKs are 44 MB (driver target < 40 MB in M12); HI/MR strings need review.

**Repro**
```bash
cd client && flutter pub get && dart run build_runner build --delete-conflicting-outputs && flutter analyze && flutter test
scripts/build_apk.sh driver dev && scripts/verify_apk_isolation.sh driver
```

## M11 — Operator APK (2026-11-15)

**Implemented**
- `server/src/modules/operator/`: `GET /operator/summary`, `GET /operator/trips` (D-131).
- `client/lib/core/`: `tags` (NFC, QR, keyboard-wedge UHF readers + value normalisation), `media/photo_compress.dart` (≤ 1280 px, ≤ 500 KB), `voice/voice_number.dart`, `printing/label_printer.dart` (ESC/POS 58 mm); `shared/widgets/qr_view.dart`; sync engine `force` pass (D-134).
- `client/lib/apps/operator/`: `data` (models, repository: masters cache, outbox writes, online calls, grading queue, wizard draft), `providers.dart`, `widgets`, `screens` (home, 7-step wizard, camera, batch list/detail, receive, load, printer setup), `router.dart`.
- Operator manifest permissions; plugin pins (D-129); 147 new strings in EN / HI / MR.

**Bugs found and fixed during the milestone:** see TESTING.md (M11): the grade step read localisations in `initState`; the home "resume" card showed a stale draft; the success snackbar covered the pinned Next button; after reconnecting, queued ops waited out the network backoff (up to 30 min); plugin manifests gave the driver and manager APKs camera / microphone / Bluetooth and every flavor storage access (D-140); x86_64 plugin libraries in arm-only release APKs (D-140).

**Tests:** 142 Flutter tests, 285 backend tests; 3 release APKs (53–54 MB) built, isolation and permissions verified (TESTING.md, M11).

**Limitations / pending:** no device here, so NFC, the Bluetooth printer, the camera, voice input and the "< 60 s per batch" timing are not measured on a phone; no vision model (grading returns 503 and stays queued, D-57); storage assignment and labels need the network (D-133); HI/MR strings need review.

**Repro**
```bash
cd server && npx jest src/modules/operator
cd client && flutter analyze && flutter test
scripts/build_apk.sh operator dev && scripts/verify_apk_isolation.sh operator
```

## M12 — Driver APK (2026-11-15)

**Implemented**
- `server/`: `STOP_ARRIVE` sync op; complete, fail-closed sync role table (D-148); late GPS kept inside the trip span (D-149); trip detail with per-stop `batchIds`, batch `tagUids`, buyer names; route proposals with stop rows, distance, extra km, `canDecline` (D-147).
- `client/lib/core/`: `location` (GPS fix, journal, speed lock, foreground-service tracker), `map` (corridor tiles, tile store, caching TileProvider, prefetch), `alarm/alert_alarm.dart`, `media/voice_recorder.dart`; Env `MAP_TILE_URL`, `MAP_TILE_PREFETCH`.
- `client/lib/apps/driver/`: `data` (models, repository: trip cache + offline overlay, outbox writes, online pre-check / start), `providers.dart` (trip, cargo poll, tracker, last fix, speed lock, GPS drain, alarm, attention = alerts + proposals), `widgets`, `screens` (today, pre-check, active trip, cargo + history, alert + reroute, incident, stop / PoD), `router.dart`.
- `shared/`: tag picker + camera screen moved from the operator app.
- Manifests per flavor (D-145); per-ABI builds (D-146); 140 strings EN / HI / MR.

**Bugs found and fixed during the milestone:** see TESTING.md (M12).

**Tests:** see TESTING.md (M12).

**Limitations / pending:** no phone here: alert ≤ 10 s on a device, 20-minute airplane-mode trip, cold start, 60 fps, 1-hour battery drain, real GPS / camera / microphone / TTS / NFC are not measured; tile prefetch is off with the default OSM tiles (D-143); M15 must add `abi` to the update API (D-146); HI/MR strings need review.

**Repro**
```bash
cd server && npx jest
cd client && flutter analyze && flutter test
scripts/build_apk.sh driver dev && scripts/verify_apk_isolation.sh driver
```

## M13 — Control Tower (Manager) APK + Web Console (2026-11-15)

**Implemented**
- `server/`: `modules/control` (dashboard KPIs + vehicle positions, drivers for assignment, releases list, D-151), `GET /admin/users` (D-152); role checks of every admin route the console calls.
- `client/lib/apps/manager/`: `data` (models, repository), `providers.dart` (live summary + alerts on realtime events, master pickers, admin flag), `shell.dart` (bottom bar / rail, More), `widgets`, `screens` (dashboard, trips + chart, alerts + incidents, forecast + planning, approvals + buyers, reports, releases, masters, users, remote config), `router.dart` (ShellRoute, admin redirects).
- `client/lib/core/files/` report save / share (native share sheet, web download); `ApiClient.put`; `fl_chart`, `web` pins; 167 strings EN / HI / MR.
- `.github/workflows/release-console.yml` (D-157).

**Bugs found and fixed during the milestone:** see TESTING.md (M13).

**Tests:** see TESTING.md (M13).

**Limitations / pending:** the console was opened in a real browser at 1280 px and phone width, but only up to the sign-in screen (no Supabase project, so no session); every screen behind it is covered by widget tests at both widths. "A manager runs a whole day from the APK and the web console" (done-when) needs a signed-in manager on the live stack. HI/MR strings need review. M15: `abi` on `app_releases` (D-159).

**Repro**
```bash
cd server && npx jest src/modules/control src/modules/users
cd client && flutter test test/manager
MSYS_NO_PATHCONV=1 flutter build web --release -t lib/main_manager.dart --dart-define-from-file=env/dev.json --base-href /console/
scripts/build_apk.sh manager dev && scripts/verify_apk_isolation.sh manager
```

## M14 — AWS Infrastructure and Production Deployment (2026-12-02)

**Implemented (not provisioned, D-170)**
- `server/Dockerfile` (runtime / migrate), `deploy/docker-compose.prod.yml`, `deploy/mosquitto/mosquitto.prod.conf` (TLS 8883, D-161), Nginx configs (D-165), `deploy/aws/*` (provisioning with confirmation, D-167; least-privilege role, D-166; alarms; server setup), httpSMS override (D-162), cron, scripts for env rendering (D-163), deploy with rollback, backups, disk metric, certificate hook; `deploy.yml`; `deploy/prod_check/` (D-164); DEPLOYMENT.md.

**Bugs found and fixed during the milestone:** see TESTING.md (M14) — notably migrations could not run as `iccms_migrator` on a fresh database (D-169) and `server_setup.sh` would not have parsed.

**Tests:** local production run 16/16, nginx -t, shellcheck (13 scripts), compose config of the production and httpSMS files (TESTING.md, M14).

**Limitations / pending:** nothing exists in AWS; every live M14 test is deferred until an AWS account, a domain, a Supabase project and a gateway phone exist. The backend runtime image is 900 MB (production dependencies incl. the AWS SDK and firebase-admin); trimming is possible later.

**Repro**
```bash
deploy/prod_check/run.sh                                   # local, no AWS
DOMAIN=… ALERT_EMAIL=… deploy/aws/provision.sh             # creates AWS resources (asks first)
```

## M15 — In-App Updates, GitHub Releases, Final QA and README (2026-12-02)

**Implemented**
- Backend: migration `20261202000000_app_updates_abi`; `src/modules/app-updates/` (release-metadata parser, GitHub sync service, manifest / install / proxy service and controller, webhook controller); worker schedule `github-release-sync`; env variables.
- Release tooling: `scripts/release.sh` (two steps, D-172), `scripts/release_meta.py`, `.github/workflows/release-android.yml` (D-176).
- App: `lib/core/updates/`, `android/.../ApkInstallerPlugin.kt` + `MainActivity`, `lib/shared/screens/updates_screen.dart`, settings entry, `/updates` route, splash / resume checks via `bootstrap.dart`.
- Docs: README (Section 22), UPDATE_SYSTEM.md, BUILD_GUIDE, API_DOCUMENTATION, TESTING (M15 + summary), DECISIONS D-171–D-177.

**Bugs found and fixed:** M14 scripts not executable on Linux; `GITHUB_` workflow variable name; plugin compile error; commit-body trailer parsing (TESTING.md M15).

**Tests:** backend 339, Flutter 281, live API run on the dev stack, release scripts in a scratch clone, actionlint, driver release build with the plugin: arm64-v8a 32.1 MB, armeabi-v7a 27.0 MB (debug-signed, no upload key yet), binary isolation OK, REQUEST_INSTALL_PACKAGES and the plugin present, apksigner prints the line the workflow parses.

**Limitations / pending:** no update has been installed on a phone and no real GitHub release exists; the Section 20 M15 device tests and the production regression wait for a phone, a releases repository, the upload keystore and the provisioned server (D-177).

**Repro**
```bash
cd server && npx jest src/modules/app-updates
cd client && flutter test test/updates
scripts/release.sh driver patch && scripts/release.sh driver --tag   # in a scratch clone
```
