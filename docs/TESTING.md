# Testing

## Commands
| Area | Command |
|------|---------|
| Backend | `cd server && npm run lint && npm test` |
| ML | `cd ml/service && pip install -r requirements.txt -r requirements-dev.txt && pytest -q` |
| Mobile | `cd client && flutter analyze && flutter test` |
| Isolation | `bash scripts/check_flavor_isolation.sh` |
| Secrets | `bash scripts/secret_scan.sh` |

## Results

### M1 — 2026-11-13
The M1 test suite was **not run**, by user instruction (D-26). What was actually run during development:

| Check | Result |
|-------|--------|
| `server`: `npm run build` (tsc) | Pass |
| `client`: `flutter analyze` | Pass (no issues) |
| `scripts/check_flavor_isolation.sh` | Pass |
| `scripts/secret_scan.sh` | Pass |

**Deferred M1 checks (NOT RUN):**
- `docker compose -f deploy/docker-compose.dev.yml up -d` all healthy (Docker not installed)
- `curl :3000/api/v1/health` → 200
- ML `/health` → 200 with token, 401 without (`ml/service/tests/test_health.py` written, not run)
- `flutter test` (`client/test/flavor_routers_test.dart` written, not run)
- `flutter build apk --debug --flavor driver|operator|manager`
- Isolation script fails on a deliberate bad import

### M2 — 2026-11-13
| Check | Result |
|-------|--------|
| `prisma validate` | Pass |
| `prisma migrate diff --from-empty` → init migration | Generated: 36 tables |
| `prisma generate` + `npm run build` | Pass |
| `eslint` on src + seed | Pass |
| `tsc --strict` on `prisma/seed.ts` | Pass |

**Deferred M2 checks (NOT RUN — no dev database credentials):**
- `prisma migrate reset` on a clean DB
- seed twice → no duplicates
- as `iccms_app`: `UPDATE trace_events` → permission denied, `INSERT` → ok
- unique constraints (batch code, tag uid) enforced
- required indexes present (`pg_indexes`)

### M3 — 2026-11-13
`cd server && npm test`: **5 suites, 78 tests, all pass.** `npm run build` and `eslint` also pass.

| Suite | Covers |
|-------|--------|
| `common/auth/jwt-verifier.spec.ts` | JWKS verification: valid, issuer normalisation, expired, wrong issuer, wrong audience, tampered payload, unknown key, garbage (AUTH-05) |
| `modules/hooks/hook-verifier.spec.ts` | Send SMS Hook: valid, bad signature, modified body, stale timestamp, other secret, missing fields, missing headers; E.164 + OTP template (AUTH-08) |
| `modules/sms/sms-provider.spec.ts` | httpSMS request shape; **no retry on 5xx/4xx** (1 call); 2 retries on network error (3 calls); recovery after a network error |
| `common/guards/guards.spec.ts` | Flavor x role matrix (4 x 4); RolesGuard route groups x roles; 426 gate (below/at min, exempt paths, no header, cache) |
| `modules/remote-config/config-keys.spec.ts` | Config value schemas; hook rate limiter 5/hour/phone |

**Deferred M3 checks (NOT RUN; need a Supabase dev project and a database):**
- e2e with real Supabase tokens: unregistered -> 403 `NOT_REGISTERED`, disabled -> 403, wrong app -> 403, unverified email -> only `/me`, driver second device -> 409
- full permission matrix over HTTP; 426 over HTTP; masters bundle 304 with ETag over HTTP
- admin-created phone user logs in by OTP; invited email user receives the mail
- API boot (needs a reachable Postgres)

### M4 — 2026-11-13
`cd server && npm test`: **13 suites, 140 tests, all pass.** `npm run build` and `eslint` pass.

| Suite | M4 test item covered |
|-------|----------------------|
| `common/hashing/hashing.spec.ts` | Chain verifies; still verifies after jsonb-style key reordering; **tampered payload → invalid at that seq**; re-hashed row caught by the next link; deleted event; changed timestamp; trace signature accept/reject (wrong code, key, length, type) |
| `modules/batches/batch-rules.spec.ts` | **Edit at 29 min ok, 30 ok, 31 refused**; IST day for codes; code format; fish core temp −2..+10; fish vs produce field rules |
| `modules/batches/batches.service.spec.ts` | **Operator from another site → 403**; 31 min → 409 `EDIT_WINDOW_CLOSED` with no write; 29 min → applied; offline edit by device times; idempotent create replay; same UUID from another user → 409 |
| `modules/storage/storage-rules.spec.ts` | **Fish → blast chiller, banana → ripening chamber, spinach → blast chiller**; grade C → cold room + sell first; unit ranking (type, capacity, temperature, active, best fit) |
| `modules/files/files.spec.ts` | **Presign rejects wrong type (400) / size (413)**; uploader signed into the PUT; attach refuses wrong purpose, missing object, other user's upload; download access |
| `modules/sync/sync.service.spec.ts` | **Duplicate op → same result, handler called once, one row**; 4xx stored, 5xx not stored; payload validation; role rules; UNSUPPORTED not stored; foreign clientOpId |
| `modules/public-pages/trace-view.spec.ts` | Labels for every event type; no tag UIDs, keys or user ids on the public page |
| `config/env.schema.spec.ts` | Empty `KEY=` values treated as unset; short trace key fails fast |

**Deferred M4 checks (NOT RUN; need Postgres + S3):**
- Tamper a `trace_events` row as the master DB user, then `/t/:code/verify` → `valid:false` (logic covered by unit tests above)
- Invalid signature → 404 over HTTP
- Full batch lifecycle through the API; concurrent code allocation; storage capacity under concurrency
- Trace page rendered on a phone browser

### M5 — 2026-11-13
**ML service** (`cd ml/service && .venv/Scripts/python -m pytest -q`, Python 3.10 locally, D-60): **45 passed.**

| File | Covers |
|------|--------|
| `tests/test_vision_logic.py` | Grade rule: no defect → A; small defect → B; defects summing to 10 % → C; rot/mould → C; area relative to the item; no fresh box → whole image; nothing detected → A with confidence 0; batch = worst image. Letterbox; decoder maps boxes back; confidence 0.35 cut; class-wise NMS 0.5; class-count mismatch |
| `tests/test_shelf_life.py` | **Q10 returns ≥ 0 and finite for all 10 seed products** over 7 temperatures × 4 ages; formula checks; curve half at total life; Cox at mean covariates = baseline median; elapsed subtraction + clamp; temperature coefficient shortens life; censoring flag; wrong feature list refused; fallback when no Cox |
| `tests/test_api.py` | Token on every route; shelf life Q10 contract; **200 items answer in < 1 s** (local laptop); validation; registered Cox model is used; **vision 503 without a model**; vision contract end to end with a tiny constant-output ONNX model through the real loader, decoder and grade rule; **wrong sha256 → model not loaded**; exactly 3 URLs |
| `tests/test_health.py` | 200 with token, 401 without, unset token rejects all |

**Backend** (`cd server && npm test`): **15 suites, 162 tests, all pass.** New: `grading/grading.spec.ts` (photo selection; ML call shape; AUTO grade + batch + trace + shelf-life recompute; missing photos 409; ML down/no model → 503 with nothing stored; unreadable photo 422; shelf-life failure does not undo the grade; dispute once; resolve → MANUAL row; resolve guards), `shelf-life/shelf-life.spec.ts` (backend Q10 = ML numbers; ≥ 2 h trace rule; request shape; ML down → backend Q10; finished batches skipped; ML client token + error mapping).

**Model metrics: NOT MEASURED.** No vision dataset or shelf-life observations exist yet, so there is no YOLOv8 or Cox model (D-57).
| Target | Status |
|--------|--------|
| ML-01 mAP@0.5 ≥ 0.80, grade accuracy ≥ 85 % | Not measured: no model trained |
| SYN-05 / ML-01 grading ≤ 3 s end to end (`--cpus 2` Docker) | Not measured: no model, Docker not installed |
| ML-02 Cox C-index ≥ 0.75, error ≤ ±12 h | Not measured: no data; **Q10 fallback is the active method** |
| ML-02 fallback returns ≥ 0 for every product | **Pass** (unit test above) |
| Shelf-life answer < 1 s | **Pass** locally for 200 items (not on EC2-like CPU) |

**Deferred M5 checks (NOT RUN):** backend e2e against the real ML container; latency on a `t3.large`-equivalent; a batch with 3 photos graded through the API (needs a model, S3 and a database).

### M6 — 2026-11-13
**ML service:** `pytest -q` → **74 passed** (Python 3.10 locally). **Backend:** `npm test` → **16 suites, 168 tests, all pass**; build + lint pass.

| File | Covers |
|------|--------|
| `tests/test_routing.py` | Haversine sanity (Mumbai–Pune ≈ 120 km), peak/night speed factor, OSRM + Google parsing (mocked), fallback to haversine; route evaluation (waiting, lateness, overload, spoilage, wrong vehicle, shift end); encode/decode with fixed prefix; prefix + `mustKeepVehicle` kept; **property test: 50 random instances with a planted feasible plan → GA result has 0 overload and 0 lateness on all 50**; GA ≥ 10 % shorter than the manual order; API contract; **REPLAN 10 vehicles / 50 stops < 10 s**; OR-Tools baseline contract; 4 validation errors |
| `tests/test_forecast.py` | Simulator determinism; festival uplift; feature shapes; seasonal naive; MAPE; Open-Meteo parse + fallback; API without a model (SEASONAL_NAIVE, 7 days, lower ≤ pred ≤ upper); provided vs simulated history; validation; a real LightGBM model registered as a multi-file model is used; bad hash → not loaded |
| `server/src/modules/forecast/forecast.spec.ts` | IST "tomorrow"; newest-run-per-day selection; next 02:00 IST; run → ML request shape + 14 rows stored under one run id; ML failure → 503, nothing stored; one background job at a time |

**Measured — demand forecast (ML-03, target MAPE < 15 %).** `ml/training/forecast/train_forecast.py`, data **simulated** (Section 2): 60 series (6 sites × 10 products), 2023-01-01…2025-12-31, time split by origin (test origins 2025-09-25…2025-12-24, validation the 3 months before), 38,220 test forecasts. File: `ml/training/forecast/metrics-m06.json`.
| Model | Test MAPE |
|-------|-----------|
| Ensemble (LSTM weight 0.1, chosen on validation) | **8.79 %** |
| LightGBM | 8.73 % |
| LSTM | 10.33 % |
| Seasonal naive | 11.29 % |
80 % interval (±14.0 %) covered **79.8 %** of test actuals. Note: on test the ensemble is 0.06 points worse than LightGBM alone; the weight was not re-tuned on test. **These numbers are on simulated data and say nothing yet about real sales.** The trained model served a real `ENSEMBLE` forecast through the API (28 rows, 24 ms); it is not registered in `registry.json` (D-72).

**Measured — route optimiser (ML-04).** `ml/training/routing/benchmark.py`, laptop CPU, GA time limit 8 s, OR-Tools 30 s. File: `ml/training/routing/metrics-m06.json`.
| Case | GA | OR-Tools | Gap (distance) |
|------|----|----------|----------------|
| C101-like (synthetic, 100 customers) | 1599.7 (2.4 s; 8.5 late-min, same as OR-Tools) | 1409.2 (31 s) | +13.5 % |
| R101-like (synthetic) | 2305.1, feasible (3.3 s) | 2042.1, feasible (30 s) | +12.9 % |
| RC101-like (synthetic) | 2086.3, feasible (1.9 s) | 1822.6, feasible (30 s) | +14.5 % |
Real Solomon files were **not** used (not downloaded; place them in `ml/training/data/routing/` and re-run). Before the memetic polish (D-69) the gaps were +93 %, +84 %, +82 %.
| ML-04 target | Measured |
|--------------|----------|
| Replan < 10 s, 10 vehicles / 50 stops | **0.81 s** (benchmark), < 10 s in the API test |
| ≥ 10 % distance saving vs manual order | **57.1 %** (Chh. Sambhajinagar synthetic case: GA 884.6 km feasible vs manual 2060.3 km with 4,582 late-min) |

**Deferred M6 checks (NOT RUN):** forecasts stored for all seeded centres/products through the API (needs a database); routing with OSRM/Google against live services.

### M7 — 2026-11-13
`cd server && npm test` → **21 suites, 210 tests, all pass.** Build + lint pass.

| File | M7 test item covered |
|------|----------------------|
| `planning/fefo.spec.ts` | **FEFO picks the lowest shelf life first**; < 24 h → nearest centre; otherwise largest need; whole batches; spoiled/other products skipped; shortfall |
| `trips/trips.spec.ts` | **Cannot start without pre-check (409)**; **second device → 409**; one active trip per driver/vehicle; foreign driver 403; start side effects (device bind, vehicle IN_USE, IN_TRANSIT + DEPARTED, managers notified); wrong batch on load → 409 with ids; operator only at depot; **SOS → CRITICAL alert + managers + SMS with maps link**; SOS replay idempotent; **order approval is MANAGER/ADMIN only** (route metadata); PoD rules; **PoD PARTIAL → PARTIALLY_DELIVERED + DELIVERED trace (outcome PARTIAL)**, stop/order/trip completion with CO₂ factor; REJECTED path; wrong crate → 409 TAG_MISMATCH; batch code accepted as scan; PoD replay |
| `trips/trip-rules.spec.ts` | Setpoint intersection; fish + banana incompatible; pre-check codes; status machine; CO₂; maps link |
| `integrations/integrations.spec.ts` | HMAC accept / prefix / tampered / other key / garbage / missing; **bad HMAC → 401, nothing imported**; unknown/disabled key 401 via SHA-256 lookup; auth before validation; scope 403; **duplicate externalRef → DUPLICATE, no insert**; invalid row rejected; CSV BOM/CRLF/quotes + column mapping |
| `realtime/realtime.e2e.spec.ts` | **Real Socket.IO server + 3 clients: trip events reach only the trip's driver and managers, a user event only that user, manager events only managers; another driver cannot join the trip room; bad token and wrong app rejected** |
| `sync/sync.service.spec.ts` | + LOAD / ROUTE_ACCEPT / POD routing and role rules |

**Deferred M7 checks (NOT RUN; need Postgres + the ML container):** "a seeded day goes forecast → orders → approved → trips → loaded → started → delivered through the API"; concurrent code allocation; ERP request over HTTP with a real key.

### M8 — 2026-11-14
`cd server && npm test` → **25 suites, 245 tests, all pass.** Build + lint pass.

| File | M8 test item covered |
|------|----------------------|
| `telemetry/packet.spec.ts` | Binary decode of a packet produced by `simulator/sim.py` (byte-identical fixture); TS encode = Python encode; **bad CRC / length / version → dropped with reason**; JSON packets; out-of-range and device mismatch |
| `telemetry/thresholds.spec.ts` | Strictest limits across mixed cargo; breach start → RAISE only after the persistence window; **exactly one alert per breach**; recovery; shock cooldown; exposure accumulation with the 5-min gap cap |
| `alerts/alerts.spec.ts` | raise → realtime + Kafka event + driver push (SMS only when push fails) + managers (email only to verified addresses) + escalation job; escalate only while OPEN; driver may ack only own trip's alerts; ack removes the escalation job; SMS gateway down after 3 failures raises `SMS_GATEWAY_DOWN` |
| `workers/workers.spec.ts` | Telemetry writer → Influx points + latency samples; threshold processor → shelf-life recompute on breach; exposure flush; tiering CSV + archive key; device offline check |
| `sync`, `trips` specs | `GPS_POINTS` (driver, trip IN_PROGRESS) and `ALERT_ACK`; `cargoStatus` includes the last reading |

**Live dev stack** (Docker 29.9.3: Postgres 16 on :5433, Redis 7.4, Kafka 3.8.1 KRaft, Mosquitto 2.0.20, InfluxDB 2.7, ml): migrations applied; **seed run twice → identical counts** (sites 6, storage units 11, products 10, users 6, vehicles 3, devices 3, buyers 6, config 10), so the seed is idempotent.

**Pipeline test** `server/test/pipeline/run.ts`, worker running with `TELEMETRY_TIME_SCALE=60`:

| Step | Target | Run 1 | Run 2 |
|------|--------|-------|-------|
| sensor → Influx p95, 1,000 packets (SRV-02) | ≤ 500 ms | **FAIL 3,546 ms** | **FAIL 6,362 ms** |
| breach → shelf-life estimate stored (SYN-04) | ≤ 5 s | PASS 110 ms | PASS 152 ms |
| alert after (scaled) 15-min window, no duplicates (SYN-07) | exactly 1 | PASS 1 | PASS 1 |
| escalation after (scaled) 5-min ack timeout (DA-FR-07) | ESCALATED | PASS | PASS |
| binary packet with bad CRC dropped and counted | +1 | PASS 0 → 1 | PASS 1 → 2 |
| 500 devices × 10 packets, zero loss (seq count in Influx) | 5,000 | **crashed: MQTT `connack timeout`** | **PASS 5,000 / 5,000** |
| tiering export file created | file exists | not reached | PASS |

**Run 1 → run 2 fix (connack timeout):** a probe showed that through `localhost` only 235 MQTT connections succeeded before timing out; through `127.0.0.1`, all **500 connected in 1.8 s**. On Windows `localhost` resolves to `::1` first, and Docker Desktop's IPv6 port forwarding stalls under load. Fix: all backend service URLs and the Kafka EXTERNAL advertised listener now use `127.0.0.1` (D-96).

**Latency: not met; fix written but NOT re-run.** A breakdown probe on a warm worker measured:
- publish → bridge: p95 **70 ms**
- publish → Kafka consumer: p95 **222 ms**
- writer metric (`now − packet ts`): p95 **1,268 ms**

The writer metric cannot resolve 500 ms, because packet time is whole seconds (`u32 epoch_s`), which adds 0–999 ms of rounding to every sample. The 3.5–6.4 s runs were also cold: the first traffic after a worker start paid for Kafka producer init (`InitProducerId` while the coordinator was loading).

The following changes are in the code: the producer and topics now connect at worker start (`KafkaService.warmUp`); consumers wait at most 100 ms (was 250); there is a new millisecond-accurate metric `metrics:latency:bridge_to_influx_ms`; and step 1 now times publish → bridge itself, excludes one 50-packet warm-up round, and checks p95(publish→bridge) + p95(bridge→Influx) ≤ 500 ms. **This version of step 1 has not been run** (skipped on 2026-11-14: no live sensors). SRV-02 is therefore **not verified**.

**Deferred M8 checks (NOT RUN):** SRV-02 rerun as above; FCM push and SMTP email to real devices/addresses (no Firebase credentials / SMTP configured: channels skipped, SMS on the console provider); Socket.IO events across two API instances through the Redis adapter; the simulator scenarios against the stack.

### M9 — 2026-11-14
`cd server && npm test` → **27 suites, 282 tests, all pass.** Build + lint pass.

| File | M9 test item covered |
|------|----------------------|
| `incidents/rules.spec.ts` | Classifier (reefer OFF / fast warming → REEFER_FAILURE, slow drift → TEMP_DRIFT, driver reports, SOS ignored); slope; spoilage gate; DELAY feasibility; **buyer closed at ETA / wrong product / grade too low / inactive / no capacity / unreachable → excluded with the reason**; opening hours in IST incl. past midnight; ranking (discount, ETA; nearest for cold storage); rescue matching; reefer pull-down rate, window starts, 30 % flag; excursions, CTE mapping, report ranges; CSV escaping incl. formula injection; Kafka trigger mapping |
| `incidents/incidents.spec.ts` | Engine on an in-memory Prisma: **reefer_failure → cold storage when reachable, else rescue (two-trip replan), else buyer**; **offer expiry → next buyer**; **all rejected → MANUAL + CRITICAL alert with SMS**; accepted offer → DIVERTED + DIVERSION route, resolved at the drop; **temp_drift_recoverable → DRIVER_FIX → RESOLVED without diversion**; not recovered → SPOILAGE_RISK; escalation during a driver fix; one incident per trip; DELAY → REPLAN → resolved on accept; **decision log complete**. OffersService: only the token hash stored, SMS link, timeout job; **reused / expired token → 410**, unknown → 404 |
| `trips/trips.spec.ts` | + PoD at a RESCUE_DROP hands batches to the rescue trip (RESCUED, IN_TRANSIT, rescue pickup completed), whole batches only |

**Live dev stack** (API + worker on the Docker stack, worker at `TELEMETRY_TIME_SCALE=60`, real MQTT packets in the simulator's binary format, console SMS): `server/test/incidents/run.ts` → **26 / 26 checks pass** (second run; the first run had 25 / 26, see below).

| Scenario | Checks (all PASS) |
|----------|-------------------|
| 1 reefer_failure, cold storage reachable | REEFER_FAILURE; offer to the nearest cold storage (Waluj); buyer SMS has the 43-char link; public page 200; accept 200; **reused token 410**; route v2 PROPOSED with `COLD_STORAGE_DROP` first, 509 ms after the accept (route only after acceptance); both batches DIVERTED + 2 hash-chained DIVERTED events; driver silent for `ackMinutes` → managers texted; decision log CLASSIFIED → COLD_STORAGE_SEARCH → OFFER_SENT → OFFER_ACCEPTED → ROUTE_PROPOSED |
| 2 reefer_failure, no cold storage | RESCUE_PICKUP by the truck ~4 km away; failing trip's new route starts with `RESCUE_DROP`, rescue trip's with `RESCUE_PICKUP` |
| 3 reefer_failure, no cold storage, no rescue | Excluded with reasons: closed (CLOSED_AT_ETA), tomato-only (PRODUCT_NOT_ACCEPTED), grade-A-only (GRADE_TOO_LOW); first offer to CIDCO (20 %); reject on the page; same token again → 410; next buyer offered; it expires → none left → MANUAL; CRITICAL alert + manager SMS; **expired token → 410** |
| 4 temp_drift_recoverable | TEMP_DRIFT → DRIVER_FIX alert to the driver; temperature back to 3 °C → re-check → RESOLVED, 0 offers, log CLASSIFIED → DRIVER_FIX → DRIVER_FIX_RECOVERED |
| 5 reports | **Compliance 1-min log equals an independent per-minute average of the raw InfluxDB readings** (36 raw points, 2 minutes); excursion minutes and min/max agree with the raw data; HTML and CSV render; traceability CSV lists the DIVERTED SHIPPING events |

No ERROR lines in the API or worker logs during the run.

**First live run: 25 / 26.** "Expired token → 410" failed because the test read offer links only from the worker log, but the offer after a buyer's reject is sent by the API process (the reject is handled there). The test now reads both logs and accepts a token only if its SHA-256 matches an offer created in that scenario; no product change was needed.

**Bugs found while preparing the live test (fixed):** the classifier's slope was measured in real time, so at time scale 60 a slow drift looked 60× faster and would have been a reefer failure (D-115); unit tests picked up `TELEMETRY_TIME_SCALE=60` from `.env` through Prisma (D-114).

**Deferred M9 checks (NOT RUN):** driver accepting the proposed route and PoD at the diversion / handover stop through the API (needs a Supabase login; covered by unit tests); the reefer-health job on real pull-down data (needs ≥ 20 min per window and 4 weeks of history; unit-tested only); `/reports/*` and `/incidents/*` over HTTP with a manager token (the report service was run directly against the stack); real SMS delivery to buyers (console provider).

### M10 — 2026-11-15
`cd client && flutter analyze` → **no issues**. `flutter test` → **92 tests, all pass** (Flutter 3.44.0 on Windows).

| File | M10 test item covered |
|------|----------------------|
| `test/core/utils_test.dart` | **Validators** (Indian mobile, OTP, email, password, numeric ranges from the products master with decimal comma); **backoff** 5 s doubling to the 30-min cap, jitter bounds; transient vs permanent errors; **single flight** (10 callers → 1 run) |
| `test/core/api_client_test.dart` | Section 6.1 headers + bearer; **token refresh single-flight: 10 concurrent 401s → 1 refresh, each request retried once**; no second retry after a failed refresh; GET retried 3× with backoff, POST never; error envelope → AppException; 426 → UpgradeRequired; WRONG_APP_FOR_ROLE / SESSION_ON_OTHER_DEVICE → SessionRevoked |
| `test/core/sync_engine_test.dart` | **Outbox ordering** by capture time (not insertion); chunks of 50; **airplane mode → reconnect, including a lost response → synced exactly once** (server de-duplicates on clientOpId, the client deletes only after APPLIED); **retry/backoff** schedule; REJECTED → needs attention and holds back only that entity; UNSUPPORTED stays queued; permanent 4xx → attention; files upload first and their S3 key replaces the placeholder, a failed file blocks only its op; write + enqueue are one transaction; concurrent runs share one pass; pending-count stream; discard only rejected ops |
| `test/core/database_encryption_test.dart` | **SQLCipher**: no SQLite header / plaintext on disk, reopens with its key, a wrong key fails at open |
| `test/core/theme_test.dart` | **WCAG AA ≥ 4.5:1 for every text/background pair in use, light and dark** (30 pairs); contrast math against reference values; every flavor builds light + dark with its own accent and button height; **no `Color(0x` outside `lib/core/theme`** |
| `test/session_test.dart` | `/me/session` → `/me` → SignedIn; **wrong-role login (server 403 WRONG_APP_FOR_ROLE, or a role the app does not allow) → signed out with a clear reason, also through the real UI** (phone → OTP → back on login with the message); NOT_REGISTERED / SESSION_ON_OTHER_DEVICE; **session survives a restart offline** (cached profile, driver/operator only); unconfirmed manager email → verify screen; 401 mid-session → one refresh; revocation during use; each flavor lands on its own home with its own module tag |
| `test/text_scale_test.dart` | **Widget tests at text scale 2.0 on a 360×640 dp phone, in English, Hindi and Marathi**: phone login, OTP with an error, manager login (dark), verify email, settings with pending changes, sync queue with "needs attention", flavor home, update-required, async error / empty, status chips, skeletons — no overflow |

**Builds (measured):**

| Check | Result |
|-------|--------|
| `scripts/build_apk.sh <flavor> dev` (release, obfuscated, android-arm + arm64) | driver 44.2 MB, operator 44.2 MB, manager 43.7 MB — all three built. Signed with the **debug** key (no upload keystore yet) |
| `scripts/verify_apk_isolation.sh` | **OK for all 3** — each `libapp.so` (arm64-v8a and armeabi-v7a) contains only its own `iccms-module-<flavor>` tag |
| `scripts/check_flavor_isolation.sh` | OK |
| APK badging (`aapt2 dump badging`) | `in.iccms.driver` "I-CCMS Driver", `in.iccms.operator` "I-CCMS Operator", `in.iccms.manager` "I-CCMS Control Tower"; per-flavor permissions as Section 11 (+ INTERNET, network state, wake lock, vibrate, FCM receive from plugins; biometric permissions removed) |
| `flutter build web -t lib/main_manager.dart --base-href /console/` | Built (45 MB incl. CanvasKit). Served locally and opened in a browser: login screen renders (dark theme, indigo accent), switching to Hindi re-renders the screen in Devanagari, the console logs "Supabase not configured" as expected |

**Found and fixed during the milestone:** pinned versions did not resolve against Flutter 3.44's own pins (intl, meta) → D-117; drift's default integer dates dropped milliseconds (capture-order sorting) → ISO text dates; dark-theme SOS / filled-secondary text was 2.4:1 and 1.8:1 (white or theme text on light status colours) → choose white or dark ink by contrast; the error card overflowed by 7 px in Hindi at 2.0 → scrollable; after a wrong-role OTP login the app stayed on the OTP screen, so the reason was never shown → back to login; a revoked session was signed out twice → idempotent; AGP 9 rejected `resValue` → `buildFeatures.resValues`; `flutter_local_notifications` 23 needs Android SDK 37 → 22.3.3 (D-122); the isolation script's loose pattern gave a false failure on the manager ARMv7 binary → exact tags (D-127).

**Deferred M10 checks (NOT RUN):**
- **Install side by side on one device:** the AVD (`my_android_emulator`, Android 16 x86_64) did not finish booting headless from this session (stuck after loading the system image, WHPX available); no phone was connected. Run `adb install dist/iccms-driver-0.1.0-1.apk` (and operator, manager) on a phone.
- **Google sign-in on the release manager APK**, real phone OTP / email login, session refresh after 1 h, airplane-mode write on a device: need the Supabase dev project, the Google OAuth Android clients (debug + release SHA-1) and the upload keystore — none exist yet. The same flows are covered by unit/widget tests against fakes.
- FCM push / Crashlytics on a device: no Firebase project configured.
- Hindi and Marathi strings need a native-speaker review (D-124).

### M11 — 2026-11-15
`cd client && flutter analyze` → **no issues**. `flutter test` → **142 tests, all pass** (50 new). `cd server && npx jest` → **285 pass** (3 new, `src/modules/operator/operator.spec.ts`); `tsc --noEmit` clean.

| File | M11 test item covered |
|------|----------------------|
| `test/operator/operator_units_test.dart` | NFC UID → hex; tag value normalisation (trace URL `/t/<code>` → code, server pattern); keyboard-wedge buffer (300 ms gap, Enter submits); **photo compression ≤ 1280 px long side and ≤ 500 KB** (quality steps, then shrink); spoken numbers (digits, Devanagari digits, decimal / minus words in EN/HI/MR, decimal comma; number words and other text → null); offline storage path = the server rule (fish → blast chiller, climacteric → ripening, grade C → cold room + sell first); label bytes (ESC/POS with code, product and the trace-URL QR) |
| `test/operator/wizard_flow_test.dart` | Against a scripted backend (idempotent `/sync`, presign + S3 PUT): **online fish batch end to end** (details → NFC tag → 3 photos → grade A → storage BC-1 → label → done); **offline: register with the network off (storage path from cached masters, label "after sync", batch listed as not synced), then reconnect → the 5 ops applied once in capture order, outbox empty, the queued grade runs, a second pass sends nothing**; **grading 503 (no model) → "Grading queued"**, the batch is on the server and the grade stays in the local queue; **kill mid-wizard → resume from Home at the same step** |
| `test/operator/operator_text_scale_test.dart` | **Every operator screen at text scale 2.0 on 360×640 dp in EN, HI and MR** (36 cases): home with a draft, fish + produce forms, wizard steps 2–7 resumed, receive scan, load truck with the wrong-batch warning, batch list — no overflow |
| `test/core/sync_engine_test.dart` | + a forced pass ignores the retry backoff (D-134) |
| `server/src/modules/operator/operator.spec.ts` | Summary counts by IST day at the operator's site; trips with allocated batches of the current route version + loaded ids; no site → 422 `NO_SITE` |

**Builds (measured):**

| Check | Result |
|-------|--------|
| `scripts/build_apk.sh <flavor> dev` | release, obfuscated, arm + arm64: **operator 53.8 MB, driver 53.8 MB, manager 53.3 MB** — all three built (debug-key signed, no upload keystore yet). Was 44 MB in M10: the bundled ML Kit barcode engine (`libbarhopper_v3.so`, 7.8 MB for arm + arm64) and CameraX are in every flavor (D-139). Before the ABI fix the APKs were 59.7 MB (x86_64 libraries) |
| `scripts/verify_apk_isolation.sh` | **OK for all 3** (arm64-v8a and armeabi-v7a `libapp.so` each contain only their own module tag) |
| Permissions (`aapt2 dump badging`) | After D-140: operator CAMERA, NFC, BLUETOOTH_CONNECT, BLUETOOTH_SCAN, BLUETOOTH + BLUETOOTH_ADMIN (≤ API 30), RECORD_AUDIO; driver ACCESS_FINE_LOCATION, FOREGROUND_SERVICE(_LOCATION), POST_NOTIFICATIONS, RECORD_AUDIO, CAMERA; manager POST_NOTIFICATIONS — as Section 11, plus INTERNET, REQUEST_INSTALL_PACKAGES, network state, wake lock, vibrate, FCM receive. No storage permission in any flavor |

**Found and fixed during the milestone:**
- The grade step read localisations from `initState` (assertion in the widget test) → started after the first frame.
- Home showed a stale "resume" card after the wizard moved on → one shared draft provider, refreshed on every save.
- The "storage assigned" snackbar covered the pinned Next button at text scale 2.0 → removed (the step itself shows the result).
- **After a long offline period, queued ops waited up to 30 min after the network came back** (retry backoff) → reconnect / resume / "Sync now" force a pass (D-134). Found by the offline wizard test.
- `permission_handler` 14.x and `flutter_local_notifications` 23 need Android SDK 37 → dropped / pinned (D-129).
- **Plugins leaked permissions**: the first M11 build gave the driver and manager APKs camera, microphone and Bluetooth, and all three storage access → removed per flavor (D-140).
- Plugin AARs shipped x86_64 libraries in arm-only release APKs (ML Kit 5.6 MB): Flutter's Gradle plugin sets arm + arm64 + x86_64, and a release-only `abiFilters` was unioned with it (measured: no change) → `abiFilters` from Flutter's `-Ptarget-platform` (D-140): 59.7 → 53.8 MB.
- The first build hung for 12 min with no output: Gradle fetching the new plugins' Maven artifacts from the sandboxed shell stalled; outside the sandbox the same resolution took 5 min. Gradle's template heap (8 GB) on this 7.8 GB PC then made the machine swap and a test run wedge → `-Xmx3G`.

**Deferred M11 checks (NOT RUN — no phone or emulator here, no Supabase login, no vision model):**
- "A new fish batch is registered, tagged, graded, stored and labelled in < 60 s by an operator" — needs a person and a phone; the flow is covered end to end by `wizard_flow_test.dart` only.
- Real NFC tag read (NTAG / ISO 15693), QR scan from the camera, UHF wedge reader, photo capture and the on-device compressed size, voice input in HI/MR, Bluetooth printing on a 58 mm printer, gloves / big-target use outdoors.
- A real grade: no vision model is registered (D-57), so grading returns 503 and stays queued.
- Operator endpoints against the live dev stack (needs a Supabase JWT).
- Hindi and Marathi strings need a native-speaker review.

### M12 — 2026-11-15
`cd client && flutter analyze` → **no issues**. `flutter test` → **197 tests, all pass** (55 new). `cd server && npx jest` → **290 pass** (5 new); `tsc --noEmit` and eslint on the changed modules clean. `scripts/check_flavor_isolation.sh` OK.

| File | M12 test item covered |
|------|----------------------|
| `test/driver/driver_units_test.dart` (18) | GPS journal: drained once oldest first; a fix appended during a drain goes to the next drain; a failed store keeps the points; a line cut by a killed process is skipped; JSON = the server's point with its clamps. **Speed lock with mocked speed**: locks > 10 km/h, junction stops keep it, unlocks after 8 s slow, inaccurate / speedless fixes never unlock. Corridor tiles: coarse zooms first, every stop covered, band ≪ bounding box. Tile cache: hit without network, offline miss fails, eviction above the cap, prefetch stops at the byte budget. **Alarm: loops 2 min, then ring + voice every 30 s, silent after the ack** (fake clock). PoD rules = server `checkOutcome`. Trip / proposal / cargo models |
| `test/driver/driver_flow_test.dart` (4) | Real screens + outbox + sync engine + API client against a scripted backend. **Full trip**: pre-check refused with the allowed range, then passes → Start (tracking, then device binding) → Navigate opens Google Maps for the next stop → GPS fixes → **network off** → Arrive → crate scans (a crate not on the truck refused) → partial line 60 / 80 kg + reason → receiver, signature, photo → done on the phone → **reconnect: STOP_ARRIVE before POD, GPS_POINTS, 2 uploads, each applied once, a second pass sends nothing**. **Critical alert** through the realtime event (1 s, not the 60 s poll) → full screen, alarm + voice → Acknowledge stops it and ALERT_ACK reaches the server. **Diversion reroute**: old vs new stop, +11.2 km, no Decline → **accepted offline**, navigation switches to the new stop, ROUTE_ACCEPT synced later. **Speed lock** at 42 km/h: incident button blocked, Navigate and SOS work (SOS synced at once), unlocks after stopping |
| `test/driver/driver_text_scale_test.dart` (33) | **Every driver screen at text scale 2.0 on 360×640 dp in EN, HI and MR**: today, pre-check, active trip, active trip under the speed lock, cargo, alert, reroute, incident, stop (arrive), PoD with a partial line, history — no overflow |
| `server/src/modules/sync/sync.service.spec.ts` (+2) | STOP_ARRIVE: driver only, replayed before the POD of the same stop; GPS_POINTS after completion: in-trip points written, later ones dropped |
| `server/src/modules/trips/trips.spec.ts` (+3) | Route proposal: old / new stops with names, extra km, `canDecline` false for a diversion, true for a delay; trip detail: per-stop `batchIds` (null for open drops), batch `tagUids` |

**Builds (measured):**

| Check | Result |
|-------|--------|
| `scripts/build_apk.sh <flavor> dev` (release, obfuscated, one APK per ABI, D-146) | **driver arm64-v8a 32.1 MB, armeabi-v7a 27.0 MB**; operator 32.1 / 27.0 MB; manager 31.8 / 26.8 MB. **DA-NFR APK < 40 MB: met** for both driver APKs (the M11 universal APK was 53.8 MB). Debug-key signed (no upload keystore) |
| `scripts/verify_apk_isolation.sh` | **OK for all 6 APKs** |
| Permissions + components (`aapt2 dump badging` / `xmltree`) | driver: ACCESS_FINE + COARSE_LOCATION, FOREGROUND_SERVICE(_LOCATION), POST_NOTIFICATIONS, RECORD_AUDIO, CAMERA; the trip service with `foregroundServiceType=location`; no boot receiver, no geolocator service. operator: as M11. manager: POST_NOTIFICATIONS only. Operator + manager: no foreground service, receivers or geolocator service. All: + INTERNET, REQUEST_INSTALL_PACKAGES, network state, wake lock, vibrate, FCM. Each APK packages only its own ABI; versionCode 1 on both ABIs |

**Found and fixed during the milestone:**
- **Sync role check failed open**: an op type missing from the role map was accepted from any role (STOP_ARRIVE from an operator) → complete map, fail closed (D-148). Found by a negative test.
- **Valid GPS rejected after the last PoD**: points synced after the trip completed came back REJECTED → kept inside the trip span (D-149).
- The PoD line card overflowed by 40 px once the partial fields appeared (AppCard's IntrinsicHeight under-measures text fields with counters) → no intrinsic sizing there.
- The incident grid clipped labels at text scale 2.0 (5.5 / 50 px) → tiles sized to their text.
- The alert / proposal poll and the GPS drain kept running after the trip screen closed → auto-dispose.
- Plugin manifests (flutter_foreground_task, geolocator) added a foreground service, a boot receiver and RECEIVE_BOOT_COMPLETED to every flavor → removed per flavor (D-145).
- `--split-per-abi` would add 1000 / 2000 to the versionCode (breaks the update API and the 426 check) → one build per ABI (D-146).
- **`build_apk.sh` wrote unopenable file names since M10**: Windows Python prints CRLF, so the versionCode read from `release/versions.json` carried a carriage return into `dist/iccms-<flavor>-<ver>-<code>….apk`; the shell showed the name, Windows tools could not open it (the isolation script read the version the same way, so it still matched). → CR stripped in both scripts, the files renamed, then checked with `aapt2` (both ABIs have versionCode 1). Earlier milestones blamed this on the sandbox.

**Deferred M12 checks (NOT RUN — no phone, no emulator boot, no Supabase login, no live sensors):**
- Simulator `reefer_failure` → alert on the phone ≤ 10 s, ack stops escalation, the reroute appears and navigation switches: covered against a scripted backend only (flow test); the M9 live engine run produced the proposals, but not on a phone.
- Offline trip with airplane mode for 20 min on a device; real GPS in the foreground service with the app swiped away.
- Cold start < 3 s on a 2–3 GB device, 60 fps (performance overlay), battery drain over 1 h (< 5 %/h).
- Real TTS voices in hi-IN / mr-IN, the alarm on the ALARM stream with the screen off, microphone, camera, NFC crate scans, Google Maps hand-off.
- Tile corridor prefetch (needs a tile provider that allows bulk download; off with the OSM default, D-143); the ~15 KB per tile estimate is not measured.
- "A full simulated trip with one incident and diversion completed from the driver phone" (M12 done-when): needs the phone + Supabase login.
- Hindi and Marathi strings need a native-speaker review.

### M13 — 2026-11-15
`cd client && flutter analyze` → **no issues**. `flutter test` → **253 tests, all pass** (56 new). `cd server && npx jest` → **314 pass** (24 new); `tsc --noEmit` and eslint on the changed modules clean. `scripts/check_flavor_isolation.sh` OK.

| File | M13 test item covered |
|------|----------------------|
| `test/manager/manager_flow_test.dart` (5) | Real screens + API client against a scripted backend. **Planning flow**: run planner (needs table + 2 drafts) → edit a draft's quantity (PATCH body checked) → approve all → build routes from the depot → assign driver + vehicle (POST body checked). **MANAGER never sees the admin destinations and `/admin/*` URLs redirect to the dashboard, with no admin call made**; ADMIN sees and opens Users. **Live alert**: an injected `alert.raised` shows on the dashboard within 1 s of test time (not the 60 s poll) and the critical-alert KPI refreshes; `vehicle.position` moves a marker. **Charts match the API**: the trip chart has exactly the API's points and the band limits 0 / 4 °C, "1 of 12 readings outside"; the forecast chart's 7 bars and whiskers equal predicted / lower / upper. Phone layout: bottom bar + More (no admin items for a manager); incident detail with log, offers and a manual REPLAN |
| `test/manager/manager_text_scale_test.dart` (51) | **Every control-tower screen at text scale 2.0 on 360×640 dp in EN, HI and MR** (dashboard, trips, trip detail with chart, alerts, incident, forecast, planning after a run, approvals, buyers, buyer form, reports, users, user form, masters, product form, remote config, More) — no overflow |
| `test/session_test.dart` | The manager flavor now lands on the dashboard (scrolls the list in code: a drag over the map is taken by the map) |
| `server/src/modules/control/control.spec.ts` (4) | KPIs with their defining queries (IST day, < 12 h, open-drop types), positions from the last reading, no Redis → positions null; drivers with their current trip; releases (BigInt size → number, unknown flavor ignored); MANAGER / ADMIN only |
| `server/src/modules/control/admin-routes.spec.ts` (18) | **The real RolesGuard on all 17 admin routes behind the console's admin screens: MANAGER → 403 FORBIDDEN_ROLE, ADMIN allowed**; control reads refused to DRIVER / OPERATOR |
| `server/src/modules/users/users-list.spec.ts` (2) | User list filters, search, paging, no Supabase uid selected; ADMIN only |

**Builds and browser (measured):**

| Check | Result |
|-------|--------|
| `flutter build web --release -t lib/main_manager.dart --base-href /console/` | Built in 187 s; `main.dart.js` 4.4 MB. Wasm dry run: third-party lints only (flutter_tts, socket_io_common, D-160) |
| Console in a real browser (served locally under `/console/`, built-in browser) | **1280×800: renders** (sign-in screen, dark theme, EN / हिन्दी / मराठी picker), **375×812 phone: renders**, no console errors. Not signed in: no Supabase project (see below) |
| `scripts/build_apk.sh manager dev` | arm64-v8a **31.8 MB**, armeabi-v7a **26.8 MB** (fl_chart is pure Dart, no native size); isolation OK for both; permissions unchanged (notifications only). `dist/` files now open in Windows tools directly (the M12 CR fix) |

**Found and fixed during the milestone:**
- Every dialog disposed its text controllers as soon as `showDialog` returned, while the dialog was still animating out → crash on Save; dialogs now own their controllers (`TextFieldsDialog`).
- The forecast screen called `setState(() => _rows = future)`, which hands a Future to setState → error on the first site + product pick.
- The rail wrapper (scroll view + IntrinsicHeight) cannot lay out a NavigationRail → `NavigationRail(scrollable: true)`; the "no position" card on the map had no width bound.
- Text scale 2.0: title + status-chip rows, a date button in the app bar, section headers with long buttons, dropdowns without `isExpanded`, trailing chips in list tiles and the fixed-size map marker label overflowed (up to 257 px) → wrapping layouts, expanded dropdowns, chips under the text, scaled-down marker label.
- No user list endpoint existed → `GET /admin/users` (D-152).
- Keys that already existed with another meaning (`assigned` = operator storage, `disputeReason` = operator form label) → new manager keys.

**Deferred M13 checks (NOT RUN):**
- A manager runs a whole day (plan → monitor → incident → reports) from the APK and the web console on the live stack: needs a Supabase dev project and a signed-in manager; the screens and calls are covered against a scripted backend only.
- A live alert from the incident engine reaching a real dashboard within 5 s (the realtime path is tested with an injected event; the M9 live run measured the server side).
- The deploy step of `release-console.yml` (no host until M14) and Google sign-in on the console.
- Hindi and Marathi strings need a native-speaker review.

### M14 — 2026-12-02
**Not provisioned (D-170):** no AWS account, domain, Supabase project or gateway phone exists yet, so every live test of the milestone is deferred. What was run is the infrastructure code itself, locally:

| Check | Result |
|-------|--------|
| `deploy/prod_check/run.sh` — the **production** compose file on this PC (override swaps only CloudWatch logging → json-file and RDS → Postgres 16) | **16 / 16 pass**: images built; `roles.sql` on a fresh Postgres as the master user before any table exists (as on a new RDS); `prisma migrate deploy` (4 migrations) and seed **as `iccms_migrator`**; **W-4**: `iccms_app` may INSERT/SELECT `trace_events`, UPDATE / DELETE → permission denied, cannot create tables, can UPDATE ordinary tables; all 8 services healthy with `NODE_ENV=production` (env schema: httpsms provider, no time scaling); `/api/v1/health/ready` 200 (db, ml); worker up; a device publishes over **MQTT TLS** (private CA) → bridge → Kafka → **InfluxDB has its points** (mapped to the vehicle); a TLS client without credentials is refused; plain 1883 is not reachable from the host |
| `docker compose -f docker-compose.prod.yml config` (EC2 paths) | awslogs group per service, memory limits as Section 17.5 (api/worker 768m, ml 1.5g, kafka/influx 1g, redis 256m, mosquitto 64m), `restart: unless-stopped`; published: only `127.0.0.1:3000` and `8883` |
| httpSMS override against upstream's own compose file (fetched) | only `127.0.0.1:8100` (API) and `127.0.0.1:3100` (web) published; upstream Postgres 5435 / Redis 6379 closed; DB password from SSM; API on `iccms_net` as `httpsms-api` |
| `nginx -t` (nginx 1.27) on `iccms.conf` + `httpsms.conf` with a test domain and certificate, and on the HTTP-only bootstrap cut | syntax ok, test successful |
| shellcheck 0.10 (`-S warning`) on all 13 deploy scripts | clean |
| Backend images | `iccms-server` (runtime, user `node`) 900 MB; `iccms-server-migrate` 1.49 GB |

**Found and fixed:**
- **Migrations could not run as `iccms_migrator`** ("permission denied for database iccms": `CREATE SCHEMA IF NOT EXISTS` needs CREATE on the database) → granted in `roles.sql` (D-169). Every earlier database migrated as a superuser, so nothing had shown it.
- **`server_setup.sh` would not have parsed**: an apostrophe inside `${CERT_EMAIL:?…}` opened a quote (shellcheck SC1078).
- `render_env.sh`: a missing secret inside `$(…)` in a command's arguments would not stop the script (URL with an empty password); `jq @tsv` would mangle multi-line JSON → values assigned first, carried base64 (D-163).
- certbot names the one certificate after its first domain (`api.`), so a hook filtering on `mqtt.` would never run → the hook copies whatever lineage renewed.
- `/opt/iccms` at 750 would have stopped Nginx serving the console → 755 (`.env` stays 600).
- A step's own `env` is invisible to its `if:` in GitHub Actions → `DEPLOY_HOST` at job level in `release-console.yml`.
- The stock httpSMS compose publishes Postgres / Redis / API / web on every interface → override (D-162).
- Local-only: Windows reserves TCP 8822–8921 (the TLS port is a variable for the check, 8883 in production); the Postgres image reports healthy before it listens on TCP during first-start init (TCP healthcheck); my own check script had a `pipefail` false negative and published before the bridge's first subscription — fixed, then the full run passed.

**Deferred M14 checks (NOT RUN — not provisioned):** HTTPS `/health/ready` with a valid certificate (curl + `openssl s_client`); RDS unreachable from the internet; `iccms_app` permissions on RDS; simulator → `mqtts://mqtt.<domain>:8883` → Influx on the server; push from production; httpSMS 202 + SMS received; phone OTP through Supabase → hook → httpSMS → SIM (time tap → SMS); Google sign-in + email verification on the manager APK and console; `sms.<domain>` dashboard blocked from another IP; gateway phone off → clean OTP failure + "SMS gateway down" alert; deploy of a new tag + forced health failure rolls back; backup in S3; **restore drill**; alarm test email; autocannon p95 < 300 ms; "all three APKs (prod env) work against the live server".

### M15 — 2026-12-02
| Check | Result |
|-------|--------|
| Backend unit tests (`npx jest`) | **339 / 339 pass** (32 suites; +25: release metadata parser, notes sections, GitHub sync — ETag/304, Link pages, deactivation only after a complete list, drafts / bad metadata / missing or wrong-size assets / prerelease mismatch skipped —, manifest — flavor isolation, beta ⊇ stable, ABI → universal fallback, mustUpdate rules, proxy URL —, download proxy Range pass-through / 404 / 502, install reports, webhook HMAC, env schema); `npm run lint` clean |
| Live API on the dev stack (Postgres + Redis + Kafka, two seeded releases) | `GET /app/updates` stable (latest 0.2.0, `mustUpdate` true below min 2) and beta (0.3.0 prerelease offered); `flavor=web` → 400; a request with `X-App-Version-Code: 1` → **426**; `POST /installed` → 201; download proxy off → 404; webhook with a correct HMAC → 202 queued, wrong → 401. Test rows removed afterwards |
| `scripts/release.sh` + `release_meta.py` in a scratch clone | prepare (versions.json bump, beta, min-supported), `--tag` refused with placeholder notes, commit `release(driver): v0.2.0 (2)` with no trailer + annotated tag, second prepare refused (`--min-supported` above the code); the generated release body **parses in the backend parser** (2 ABI assets, features). Shellcheck clean |
| `actionlint` 1.7.7 on `release-android.yml` | clean (it found `vars.GITHUB_RELEASES_REPO`: GitHub forbids the `GITHUB_` prefix → `RELEASES_REPO`, D-176) |
| Flutter (`flutter analyze`, `flutter test`) | analyze clean; **281 / 281 pass** (+28: resumable download — resume with Range after a drop, server ignoring Range, manual retry continues the part file —; APK checks — operator APK → package, other key → signature, not newer → version, manifest cert —; controller — query incl. ABI (x86_64 left out), 6-hour throttle, mustUpdate → blocking screen, download → verify → ready, wrong SHA-256 → deleted + REJECTED_INCOMPATIBLE report, low storage, "install unknown apps" round-trip, aborted / failed install events, first launch after update → sheet + SUCCEEDED + old files removed, beta toggle, updateNow —; Updates / mandatory screens and the updated sheet at text scale 2.0 in EN/HI/MR) |
| Release build with the plugin | driver release build with the plugin: arm64-v8a 32.1 MB, armeabi-v7a 27.0 MB (debug-signed, no upload key yet), binary isolation OK, REQUEST_INSTALL_PACKAGES and the plugin present, apksigner prints the line the workflow parses. The first build failed to compile `ApkInstallerPlugin.kt` (a lambda returning `Unit?` passed as `Runnable`) — fixed |

**Found and fixed:**
- **M14 scripts were not executable on Linux:** every `*.sh` was tracked as `100644` (created on Windows). On the EC2 host the cron jobs (`disk_check`, `backup_db`, `backup_influx`), `server_setup.sh` → `render_env.sh`, `deploy.sh` → `render_env.sh` and the `deploy.yml` SSH call would all have failed with "Permission denied". Every tracked `*.sh` now has the executable bit in Git; the release workflow also calls its scripts with `bash`.
- Workflow variable named `GITHUB_RELEASES_REPO` (rejected by GitHub) → `RELEASES_REPO`.
- Kotlin compile error in the plugin (above).
- `release_meta.py` first wrote `versions.json` with different spacing, and the first commit body ("Channel: beta. …") was parsed by Git as a trailer → fixed before use.

**Deferred M15 checks (NOT RUN — no phone, no releases repository, no production server; D-177):** install driver v1.0.0 → publish v1.0.1 → in-app update in place without uninstall, data kept; interrupted download resumes on a real network; wrong SHA-256 rejected on a phone; operator APK offered to the driver app rejected; APK signed with another key rejected; mandatory release blocks use + the 426 path on a phone; beta toggle with a real prerelease; GitHub API calls within limits (304s in the worker log); the end-to-end regression of all workflows against production; "one real update per flavor delivered through the app".

## Summary (end of M15)
| Area | Automated tests | Run live here | Not run yet |
|------|-----------------|---------------|-------------|
| Backend | 339 unit tests, lint | dev Docker stack: pipeline (M8), incident engine 26/26 (M9), update API (M15) | Supabase logins, S3 uploads, SRV-02 latency re-run |
| ML service | pytest (M5/M6) | forecast + routing benchmarks on simulated / synthetic data | trained vision and shelf-life models (no datasets) |
| Apps | 281 Flutter tests (unit, flow, text scale 2.0 × 3 languages) | release builds + binary isolation | everything on a phone (M10–M13, M15) |
| Infrastructure | — | production compose locally 16/16 (M14) | AWS provisioning and all live M14 checks |

## Measured metrics
- M8 pipeline (dev stack on one Windows PC, time scale 60): breach → shelf life 110–152 ms; 500 devices × 10 packets → 5,000 / 5,000 stored; warm publish → Kafka p95 222 ms. Sensor → Influx p95 **not verified** (see M8).
- M9 incident engine (dev stack, time scale 60): diversion route proposed 217–509 ms after a buyer accepts; 26 / 26 live checks.
- M12 release APK sizes (one per ABI, obfuscated): driver arm64-v8a 32.1 MB / armeabi-v7a 27.0 MB, operator 32.1 / 27.0 MB, manager 31.8 / 26.8 MB — driver target < 40 MB met.
- M11 release APK sizes (arm + arm64, obfuscated): operator 53.8 MB, driver 53.8 MB, manager 53.3 MB. The driver target (< 40 MB, M12) is further away: ML Kit barcode (7.8 MB) + CameraX are now in every flavor. Options for M12: per-ABI splits, or the unbundled (Play services) barcode model.
- M10 release APK sizes (arm + arm64, obfuscated, M10 screens only): driver 44.2 MB, operator 44.2 MB, manager 43.7 MB. The M12 target (driver < 40 MB) is not met yet; per-ABI splits would roughly halve each file.

## Known issues
- The M15 updater has not yet installed a real APK on a phone: the PackageInstaller session, the confirm dialog and the status broadcast are verified only by compiling, not by running (TESTING.md M15).
- kafkajs prints `TimeoutNegativeWarning: -17946… is a negative number` from `RequestQueue.scheduleCheckPendingRequests` (its default `throttledUntil = -1`). Harmless, Node clamps it to 1 ms; third-party issue, not fixed here.
- kafkajs logs `The group coordinator is not available` / `coordinator is loading` for a few seconds after Kafka starts; consumers retry and join.
- On Windows use `127.0.0.1`, not `localhost`, for services published by Docker Desktop (see M8).
