import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:iccms/core/config/app_flavor.dart';
import 'package:iccms/core/providers.dart';
import 'package:iccms/core/storage/secure_store.dart';
import 'package:iccms/core/updates/apk_installer.dart';
import 'package:iccms/core/updates/update_controller.dart';
import 'package:iccms/core/updates/update_downloader.dart';
import 'package:iccms/core/updates/update_models.dart';
import 'package:iccms/shared/screens/updates_screen.dart';

import '../helpers.dart';

final _apk = Uint8List.fromList(List.generate(300 * 1024, (i) => Random(i).nextInt(256)));
final _sha = sha256.convert(_apk).toString();
final _cert = 'ab' * 32;

/// Serves the APK bytes with Range support; can drop the connection once after N bytes.
class BytesServer implements HttpClientAdapter {
  BytesServer(this.bytes, {this.dropAfter, this.honorRange = true});
  final Uint8List bytes;
  int? dropAfter;
  final bool honorRange;
  final List<String?> ranges = [];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final range = o.headers[HttpHeaders.rangeHeader] as String?;
    ranges.add(range);
    var start = 0;
    if (honorRange && range != null) start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
    if (start > bytes.length) return ResponseBody.fromString('', 416);
    final body = bytes.sublist(start);
    final drop = dropAfter;
    dropAfter = null;
    Stream<Uint8List> stream() async* {
      if (drop != null) {
        yield body.sublist(0, drop);
        throw const SocketException('connection reset');
      }
      for (var i = 0; i < body.length; i += 64 * 1024) {
        yield body.sublist(i, min(i + 64 * 1024, body.length));
      }
    }

    return ResponseBody(stream(), start > 0 && honorRange ? 206 : 200, headers: {Headers.contentLengthHeader: ['${body.length}']});
  }

  @override
  void close({bool force = false}) {}
}

class FakeInstaller implements ApkInstaller {
  String? abiValue = 'arm64-v8a';
  int free = 1 << 30;
  bool canInstall = true;
  ApkInspection inspection = ApkInspection(
    readable: true,
    packageName: 'in.iccms.driver',
    ownPackage: 'in.iccms.driver',
    versionCode: 8,
    installedVersionCode: 7,
    certSha256: [_cert],
    installedCertSha256: [_cert],
  );
  final installs = <String>[];
  int settingsOpened = 0;
  final _events = StreamController<InstallEvent>.broadcast();
  void emit(InstallEvent e) => _events.add(e);

  @override
  Future<String?> abi() async => abiValue;
  @override
  Future<int> freeBytes(String path) async => free;
  @override
  Future<ApkInspection> inspect(String path) async => inspection;
  @override
  Future<bool> canRequestInstalls() async => canInstall;
  @override
  Future<void> openInstallSettings() async => settingsOpened++;
  @override
  Future<void> install(String path) async => installs.add(path);
  @override
  Stream<InstallEvent> get events => _events.stream;
}

Map<String, dynamic> manifest({int code = 8, bool must = false, String sha = '', String channel = 'stable', bool available = true}) => {
      'current': {'versionCode': 7, 'supported': !must},
      'latest': {
        'id': 'rel-$code', 'versionName': '1.1.0', 'versionCode': code, 'channel': channel, 'publishedAt': '2026-12-01T10:00:00Z',
        'sizeBytes': _apk.length, 'sha256': sha.isEmpty ? _sha : sha, 'signingCertSha256': _cert, 'mandatory': must,
        'apkUrl': 'https://downloads.example.invalid/iccms-driver-1.1.0-$code-arm64-v8a.apk',
        'features': ['Offline maps for the whole corridor'], 'improvements': ['Faster sync'], 'fixes': ['Crash on resume'], 'notesMd': '',
      },
      'updateAvailable': available,
      'mustUpdate': must,
      'history': [
        {'versionName': '1.0.0', 'versionCode': 7, 'publishedAt': '2026-11-01T10:00:00Z', 'features': ['First release'], 'improvements': [], 'fixes': []},
      ],
    };

class Rig {
  Rig({Map<String, dynamic>? m, BytesServer? apk, String? lastRun}) {
    manifestJson = m ?? manifest();
    server = apk ?? BytesServer(_apk);
    if (lastRun != null) store.values[UpdateKeys.lastRunCode] = lastRun;
    dir = Directory.systemTemp.createTempSync('iccms-upd');
    api = FakeAdapter((method, path, o) {
      if (method == 'GET' && path == '/app/updates') return (200, manifestJson);
      if (method == 'POST' && path == '/app/updates/installed') {
        reports.add((o.data as Map).cast<String, dynamic>());
        return (201, {'id': 'i'});
      }
      return (404, envelope('NOT_FOUND'));
    });
    container = ProviderContainer(overrides: [
      ...overridesFor(AppFlavor.driver, backend: FakeAuthBackend(), adapter: api, store: store).cast<Override>(),
      apkInstallerProvider.overrideWithValue(installer),
      updateDioProvider.overrideWithValue(Dio()..httpClientAdapter = server),
      updatesDirProvider.overrideWithValue(() async => dir),
    ]);
  }

  late Map<String, dynamic> manifestJson;
  late final BytesServer server;
  final installer = FakeInstaller();
  final store = MemorySecureStore();
  late final Directory dir;
  late final FakeAdapter api;
  final reports = <Map<String, dynamic>>[];
  late final ProviderContainer container;

  UpdateController get c => container.read(updateControllerProvider.notifier);
  UpdateState get s => container.read(updateControllerProvider);
  List<RequestOptions> get checks => api.requests.where((r) => r.path.endsWith('/app/updates')).toList();

  void dispose() {
    container.dispose();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

void main() {
  group('downloader', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('iccms-dl'));
    tearDown(() => dir.deleteSync(recursive: true));

    Future<File> run(BytesServer server, {int retries = 3}) => UpdateDownloader(Dio()..httpClientAdapter = server, maxRetries: retries, retryDelay: Duration.zero).download(
          url: 'https://x.invalid/a.apk',
          part: File('${dir.path}/8.apk.part'),
          target: File('${dir.path}/8.apk'),
          expectedSize: _apk.length,
        );

    test('resumes with a Range header after the connection drops', () async {
      final server = BytesServer(_apk, dropAfter: 100 * 1024);
      final f = await run(server);
      expect(server.ranges, [null, 'bytes=${100 * 1024}-']);
      expect(await sha256OfFile(f), _sha);
      expect(File('${dir.path}/8.apk.part').existsSync(), isFalse);
    });

    test('a server that ignores Range restarts from zero', () async {
      final server = BytesServer(_apk, dropAfter: 50 * 1024, honorRange: false);
      expect(await sha256OfFile(await run(server)), _sha);
    });

    test('a manual retry continues the kept part file', () async {
      final server = BytesServer(_apk, dropAfter: 120 * 1024);
      await expectLater(run(server, retries: 0), throwsA(isA<DownloadFailed>()));
      expect(File('${dir.path}/8.apk.part').lengthSync(), 120 * 1024);
      final f = await run(server);
      expect(server.ranges.last, 'bytes=${120 * 1024}-');
      expect(await sha256OfFile(f), _sha);
    });
  });

  group('APK checks (Section 12.4)', () {
    const ok = ApkInspection(readable: true, packageName: 'in.iccms.driver', ownPackage: 'in.iccms.driver', versionCode: 8, installedVersionCode: 7, certSha256: ['c1'], installedCertSha256: ['c1']);
    ApkInspection with_({String? pkg, int? code, List<String>? certs, bool readable = true}) => ApkInspection(
          readable: readable, packageName: pkg ?? ok.packageName, ownPackage: ok.ownPackage, versionCode: code ?? ok.versionCode,
          installedVersionCode: 7, certSha256: certs ?? ok.certSha256, installedCertSha256: ok.installedCertSha256);
    Incompatibility? check(ApkInspection i, {String cert = 'c1'}) => checkInspection(i, expectedVersionCode: 8, expectedCertSha256: cert);

    test('compatible', () => expect(check(ok), isNull));
    test('operator APK offered to the driver app → package', () => expect(check(with_(pkg: 'in.iccms.operator')), Incompatibility.package));
    test('signed with another key → signature', () => expect(check(with_(certs: ['other'])), Incompatibility.signature));
    test('not newer → version', () => expect(check(with_(code: 7)), Incompatibility.version));
    test('not what the manifest announced → version / manifestCert', () {
      expect(check(with_(code: 9)), Incompatibility.version);
      expect(check(ok, cert: 'zz'), Incompatibility.manifestCert);
    });
    test('unreadable', () => expect(check(with_(readable: false)), Incompatibility.unreadable));
  });

  group('update controller', () {
    late Rig r;
    tearDown(() => r.dispose());

    test('check sends flavor/channel/versionCode/abi and finds the update', () async {
      r = Rig();
      await r.c.check(force: true);
      expect(r.s.phase, UpdatePhase.available);
      expect(r.s.manifest!.latest!.versionCode, 8);
      expect(r.checks.single.queryParameters, {'flavor': 'driver', 'channel': 'stable', 'versionCode': 7, 'abi': 'arm64-v8a'});
    });

    test('an unknown ABI (emulator) is not sent; the server picks', () async {
      r = Rig();
      r.installer.abiValue = 'x86_64';
      await r.c.check(force: true);
      expect(r.checks.single.queryParameters.containsKey('abi'), isFalse);
    });

    test('automatic checks run at most every 6 hours', () async {
      r = Rig();
      await r.c.check(force: true);
      await r.c.check();
      expect(r.checks, hasLength(1));
      await r.c.check(force: true, manual: true);
      expect(r.checks, hasLength(2));
    });

    test('mustUpdate opens the blocking screen', () async {
      r = Rig(m: manifest(must: true));
      await r.c.check(force: true);
      expect(r.container.read(upgradeRequiredProvider), isTrue);
    });

    test('download → verify → readyToInstall', () async {
      r = Rig();
      await r.c.check(force: true);
      await r.c.download();
      expect(r.s.phase, UpdatePhase.readyToInstall, reason: '${r.s.error}');
      expect(File(r.s.apkPath!).existsSync(), isTrue);
      expect(r.reports, isEmpty);
    });

    test('wrong sha256 → deleted, "incompatible", reported REJECTED_INCOMPATIBLE', () async {
      r = Rig(m: manifest(sha: 'f' * 64));
      await r.c.check(force: true);
      await r.c.download();
      expect(r.s.phase, UpdatePhase.failed);
      expect(r.s.error, UpdateError.incompatible);
      expect(r.dir.listSync().whereType<File>(), isEmpty);
      expect(r.reports.single, containsPair('status', 'REJECTED_INCOMPATIBLE'));
      expect(r.reports.single, containsPair('reason', 'checksum'));
    });

    test('operator APK / other key → rejected with the reason', () async {
      for (final (insp, reason) in [
        (const ApkInspection(readable: true, packageName: 'in.iccms.operator', ownPackage: 'in.iccms.driver', versionCode: 8, installedVersionCode: 7), 'package'),
        (ApkInspection(readable: true, packageName: 'in.iccms.driver', ownPackage: 'in.iccms.driver', versionCode: 8, installedVersionCode: 7, certSha256: const ['ee'], installedCertSha256: [_cert]), 'signature'),
      ]) {
        r = Rig();
        r.installer.inspection = insp;
        await r.c.check(force: true);
        await r.c.download();
        expect(r.s.error, UpdateError.incompatible);
        expect(r.reports.single['reason'], reason);
        r.dispose();
      }
      r = Rig(); // for tearDown
    });

    test('low storage (needs size × 2) → no download', () async {
      r = Rig();
      r.installer.free = _apk.length;
      await r.c.check(force: true);
      await r.c.download();
      expect(r.s.error, UpdateError.lowStorage);
      expect(r.server.ranges, isEmpty);
    });

    test('install: asks for "install unknown apps", continues on return; Android result events', () async {
      r = Rig();
      r.installer.canInstall = false;
      await r.c.check(force: true);
      await r.c.download();
      await r.c.install();
      expect(r.installer.settingsOpened, 1);
      expect(r.s.needsPermission, isTrue);
      expect(r.installer.installs, isEmpty);

      r.installer.canInstall = true;
      await r.c.onResumed();
      expect(r.installer.installs.single, r.s.apkPath);
      expect(r.s.phase, UpdatePhase.installing);

      r.installer.emit(const InstallEvent(InstallStatus.aborted));
      await pumpEventQueue();
      expect(r.s.phase, UpdatePhase.readyToInstall);

      await r.c.install();
      r.installer.emit(const InstallEvent(InstallStatus.failure, '-4: INSTALL_FAILED_UPDATE_INCOMPATIBLE'));
      await pumpEventQueue();
      expect(r.s.error, UpdateError.installFailed);
      expect(r.reports.single, allOf(containsPair('status', 'FAILED'), containsPair('toCode', 8)));
    });

    test('first launch after an update: one-time sheet flag, SUCCEEDED report, old files removed', () async {
      r = Rig(lastRun: '6');
      File('${r.dir.path}/7.apk').writeAsBytesSync([1, 2, 3]);
      await r.c.onLaunch();
      await pumpEventQueue();
      expect(r.s.updatedFrom, 6);
      expect(r.reports.single, allOf(containsPair('status', 'SUCCEEDED'), containsPair('fromCode', 6), containsPair('toCode', 7), containsPair('deviceId', 'test-device-1')));
      expect(r.dir.listSync(), isEmpty);
      expect(r.store.values[UpdateKeys.lastRunCode], '7');

      r.c.dismissUpdatedSheet();
      await r.c.onLaunch();
      expect(r.s.updatedFrom, isNull);
      expect(r.reports, hasLength(1));
    });

    test('beta toggle is stored and asks for the beta channel', () async {
      r = Rig(m: manifest(channel: 'beta'));
      await r.c.setBeta(true);
      expect(r.store.values[UpdateKeys.beta], 'true');
      expect(r.checks.single.queryParameters['channel'], 'beta');
    });

    test('updateNow (mandatory screen): download, verify and install in one go', () async {
      r = Rig(m: manifest(must: true));
      await r.c.check(force: true);
      await r.c.updateNow();
      expect(r.installer.installs, hasLength(1));
      expect(r.s.phase, UpdatePhase.installing);
    });

    test('no installer (web / tests): nothing happens', () async {
      final c = ProviderContainer(overrides: overridesFor(AppFlavor.manager, backend: FakeAuthBackend(), adapter: FakeAdapter((_, _, _) => (500, null))).cast<Override>());
      addTearDown(c.dispose);
      await c.read(updateControllerProvider.notifier).onLaunch();
      await c.read(updateControllerProvider.notifier).check(force: true);
      expect(c.read(updateControllerProvider).phase, UpdatePhase.idle);
      r = Rig();
    });
  });

  group('screens', () {
    Future<Rig> pump(WidgetTester t, Widget screen, {Locale locale = const Locale('en'), double scale = 1.0, Map<String, dynamic>? m}) async {
      t.view.physicalSize = const Size(360, 740) * 3;
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      final r = Rig(m: m);
      addTearDown(r.dispose);
      await t.runAsync(() => r.c.check(force: true));
      await r.container.read(localeProvider.notifier).set(locale.languageCode);
      await t.pumpWidget(UncontrolledProviderScope(container: r.container, child: harness(screen, textScale: scale, locale: locale)));
      await t.pump(const Duration(milliseconds: 300));
      return r;
    }

    testWidgets('Updates screen: latest card with notes, history, beta toggle, download → install', (t) async {
      final r = await pump(t, const UpdatesScreen());
      expect(find.text('Version 1.1.0 is available'), findsOneWidget);
      expect(find.text('• Offline maps for the whole corridor'), findsOneWidget);
      expect(find.text('Version 1.0.0 (build 7)'), findsOneWidget);
      expect(find.byKey(const Key('beta-toggle')), findsOneWidget);
      await t.scrollUntilVisible(find.text('1.0.0 (7)'), 200);
      expect(find.text('1.0.0 (7)'), findsOneWidget);

      await t.scrollUntilVisible(find.byKey(const Key('update-download')), -200);
      expect(find.byKey(const Key('update-download')), findsOneWidget);
      // The button's action, run outside the fake-async zone: real file I/O started inside it
      // never completes in a widget test (the controller tests cover the flow itself).
      await t.runAsync(() => r.c.download());
      await t.pump();
      expect(r.s.phase, UpdatePhase.readyToInstall, reason: '${r.s.error}');
      expect(find.byKey(const Key('update-install')), findsOneWidget);
    });

    testWidgets('up to date: status + Check now', (t) async {
      await pump(t, const UpdatesScreen(), m: manifest(available: false));
      expect(find.text('You have the latest version'), findsOneWidget);
      expect(find.byKey(const Key('check-now')), findsOneWidget);
    });

    testWidgets('mandatory screen: release card, Update now and Exit only', (t) async {
      await pump(t, const UpdateRequiredScreen(), m: manifest(must: true));
      expect(find.text('Update required'), findsOneWidget);
      expect(find.byKey(const Key('update-download')), findsOneWidget);
      expect(find.text('Update now'), findsOneWidget);
      expect(find.byKey(const Key('update-exit')), findsOneWidget);
    });

    for (final locale in const [Locale('en'), Locale('hi'), Locale('mr')]) {
      testWidgets('text scale 2.0 · ${locale.languageCode}: updates, mandatory, updated sheet', (t) async {
        for (final w in <Widget>[const UpdatesScreen(), const UpdateRequiredScreen(), const Scaffold(body: UpdatedSheet(versionName: '1.1.0'))]) {
          await pump(t, w, locale: locale, scale: 2.0, m: manifest(must: w is UpdateRequiredScreen));
          expect(t.takeException(), isNull, reason: '$w');
        }
      });
    }
  });
}
