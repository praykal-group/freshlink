import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../providers.dart';
import 'apk_installer.dart';
import 'update_downloader.dart';
import 'update_models.dart';

/// Section 12.4 states.
enum UpdatePhase { idle, checking, available, downloading, verifying, readyToInstall, installing, installed, failed }

enum UpdateError { network, lowStorage, download, incompatible, installFailed }

class UpdateState {
  const UpdateState({
    this.phase = UpdatePhase.idle,
    this.manifest,
    this.progress,
    this.error,
    this.beta = false,
    this.checkedAt,
    this.updatedFrom,
    this.needsPermission = false,
    this.apkPath,
  });

  final UpdatePhase phase;
  final UpdateManifest? manifest;
  final DownloadProgress? progress;
  final UpdateError? error;
  final bool beta;
  final DateTime? checkedAt;

  /// Set on the first launch after an update: the versionCode the app came from (one-time sheet).
  final int? updatedFrom;
  final bool needsPermission;

  /// The verified APK, ready to install.
  final String? apkPath;

  bool get busy => const {UpdatePhase.checking, UpdatePhase.downloading, UpdatePhase.verifying, UpdatePhase.installing}.contains(phase);

  UpdateState copyWith({
    UpdatePhase? phase,
    UpdateManifest? manifest,
    DownloadProgress? progress,
    UpdateError? error,
    bool clearError = false,
    bool? beta,
    DateTime? checkedAt,
    int? updatedFrom,
    bool clearUpdatedFrom = false,
    bool? needsPermission,
    String? apkPath,
    bool clearApk = false,
  }) =>
      UpdateState(
        phase: phase ?? this.phase,
        manifest: manifest ?? this.manifest,
        progress: progress ?? this.progress,
        error: clearError ? null : (error ?? this.error),
        beta: beta ?? this.beta,
        checkedAt: checkedAt ?? this.checkedAt,
        updatedFrom: clearUpdatedFrom ? null : (updatedFrom ?? this.updatedFrom),
        needsPermission: needsPermission ?? this.needsPermission,
        apkPath: clearApk ? null : (apkPath ?? this.apkPath),
      );
}

class UpdateKeys {
  const UpdateKeys._();
  static const beta = 'iccms.updates.beta';
  static const lastCheck = 'iccms.updates.last_check';
  static const lastRunCode = 'iccms.updates.last_run_code';
}

/// Null where in-app updates do not apply (web console, iOS, desktop, tests). bootstrap() sets
/// the platform-channel installer on Android.
final apkInstallerProvider = Provider<ApkInstaller?>((_) => null);

ApkInstaller? platformApkInstaller() => !kIsWeb && defaultTargetPlatform == TargetPlatform.android ? MethodChannelApkInstaller() : null;

/// A plain client for the APK host (GitHub or the download proxy): never the API's auth headers.
final updateDioProvider = Provider<Dio>((ref) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(seconds: 60)));
  ref.onDispose(dio.close);
  return dio;
});

final updatesDirProvider = Provider<Future<Directory> Function()>((_) => () async {
      final d = Directory('${(await getApplicationSupportDirectory()).path}/updates');
      return d.create(recursive: true);
    });

final updateControllerProvider = NotifierProvider<UpdateController, UpdateState>(UpdateController.new);

const _autoCheckEvery = Duration(hours: 6);
const _knownAbis = {'arm64-v8a', 'armeabi-v7a'};

/// The updater: check (splash, resume ≤ every 6 h, manual) → download (resumable) → verify
/// (SHA-256, package, version, signing certificate) → install through Android's own dialog.
class UpdateController extends Notifier<UpdateState> {
  ApkInstaller? get _installer => ref.read(apkInstallerProvider);
  bool get supported => _installer != null;
  CancelToken? _cancel;
  String? _abi;

  @override
  UpdateState build() {
    final installer = ref.watch(apkInstallerProvider);
    final sub = installer?.events.listen(_onInstallEvent);
    ref.onDispose(() {
      sub?.cancel();
      _cancel?.cancel();
    });
    return const UpdateState();
  }

  /// Splash (Section 12.4): the post-update report, then a check. Never blocks start-up.
  Future<void> onLaunch() async {
    if (!supported) return;
    final store = ref.read(secureStoreProvider);
    final beta = await store.read(UpdateKeys.beta) == 'true';
    final last = int.tryParse(await store.read(UpdateKeys.lastRunCode) ?? '');
    final code = ref.read(appVersionProvider).code;
    _abi ??= await _installer!.abi();
    state = state.copyWith(beta: beta);
    if (last != null && last < code) {
      state = state.copyWith(updatedFrom: last);
      unawaited(_report(fromCode: last, toCode: code, status: 'SUCCEEDED'));
      unawaited(_clearDownloads());
    }
    if (last != code) await store.write(UpdateKeys.lastRunCode, '$code');
    await check(force: true);
  }

  void dismissUpdatedSheet() => state = state.copyWith(clearUpdatedFrom: true);

  /// App came back to the foreground: finish a permission round-trip, else the 6-hour check.
  Future<void> onResumed() async {
    if (!supported) return;
    if (state.needsPermission) {
      state = state.copyWith(needsPermission: false);
      if (await _installer!.canRequestInstalls()) return install();
      return;
    }
    await check();
  }

  Future<void> setBeta(bool on) async {
    await ref.read(secureStoreProvider).write(UpdateKeys.beta, '$on');
    state = state.copyWith(beta: on);
    await check(force: true, manual: true);
  }

  Future<void> check({bool force = false, bool manual = false}) async {
    if (!supported || state.busy) return;
    final store = ref.read(secureStoreProvider);
    final now = DateTime.now();
    if (!force) {
      final last = int.tryParse(await store.read(UpdateKeys.lastCheck) ?? '');
      if (last != null && now.difference(DateTime.fromMillisecondsSinceEpoch(last)) < _autoCheckEvery) return;
    }
    final before = state;
    state = state.copyWith(phase: UpdatePhase.checking, clearError: true);
    try {
      _abi ??= await _installer!.abi();
      final config = ref.read(flavorConfigProvider);
      final json = await ref.read(apiClientProvider).get('/app/updates', query: {
        'flavor': config.flavor.name,
        'channel': state.beta ? 'beta' : 'stable',
        'versionCode': ref.read(appVersionProvider).code,
        if (_knownAbis.contains(_abi)) 'abi': _abi,
      });
      final m = UpdateManifest.fromJson((json as Map).cast<String, dynamic>());
      await store.write(UpdateKeys.lastCheck, '${now.millisecondsSinceEpoch}');
      // a verified APK of the same version stays ready
      final ready = before.phase == UpdatePhase.readyToInstall && before.manifest?.latest?.versionCode == m.latest?.versionCode;
      state = state.copyWith(
        manifest: m,
        checkedAt: now,
        phase: ready ? UpdatePhase.readyToInstall : (m.updateAvailable ? UpdatePhase.available : UpdatePhase.idle),
      );
      if (m.mustUpdate) ref.read(upgradeRequiredProvider.notifier).require();
    } catch (e) {
      debugPrint('update check failed: $e');
      state = manual ? before.copyWith(phase: UpdatePhase.failed, error: UpdateError.network) : before;
    }
  }

  Future<void> download() async {
    final latest = state.manifest?.latest;
    if (!supported || latest == null || state.busy) return;
    final installer = _installer!;
    try {
      final dir = await ref.read(updatesDirProvider)();
      if (await installer.freeBytes(dir.path) < latest.sizeBytes * 2) {
        state = state.copyWith(phase: UpdatePhase.failed, error: UpdateError.lowStorage);
        return;
      }
      state = state.copyWith(phase: UpdatePhase.downloading, progress: DownloadProgress(0, latest.sizeBytes, 0), clearError: true, clearApk: true);
      _cancel = CancelToken();
      final file = await UpdateDownloader(ref.read(updateDioProvider)).download(
        url: latest.apkUrl,
        part: File('${dir.path}/${latest.versionCode}.apk.part'),
        target: File('${dir.path}/${latest.versionCode}.apk'),
        expectedSize: latest.sizeBytes,
        cancel: _cancel,
        onProgress: (p) => state = state.copyWith(progress: p),
      );

      state = state.copyWith(phase: UpdatePhase.verifying);
      if (await sha256OfFile(file) != latest.sha256) return _reject(file, latest, Incompatibility.checksum);
      final problem = checkInspection(await installer.inspect(file.path), expectedVersionCode: latest.versionCode, expectedCertSha256: latest.signingCertSha256);
      if (problem != null) return _reject(file, latest, problem);
      state = state.copyWith(phase: UpdatePhase.readyToInstall, apkPath: file.path);
    } on DownloadFailed catch (e) {
      debugPrint('update download failed: $e');
      state = state.copyWith(phase: UpdatePhase.failed, error: UpdateError.download);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) return;
      state = state.copyWith(phase: UpdatePhase.failed, error: UpdateError.download);
    } on Exception catch (e) {
      debugPrint('update failed: $e');
      state = state.copyWith(phase: UpdatePhase.failed, error: UpdateError.download);
    }
  }

  Future<void> _reject(File file, ReleaseInfo r, Incompatibility why) async {
    if (await file.exists()) await file.delete();
    state = state.copyWith(phase: UpdatePhase.failed, error: UpdateError.incompatible, clearApk: true);
    await _report(fromCode: ref.read(appVersionProvider).code, toCode: r.versionCode, status: 'REJECTED_INCOMPATIBLE', reason: why.name);
  }

  Future<void> install() async {
    final path = state.apkPath;
    final latest = state.manifest?.latest;
    if (!supported || path == null || latest == null) return;
    final installer = _installer!;
    if (!await installer.canRequestInstalls()) {
      state = state.copyWith(needsPermission: true);
      await installer.openInstallSettings();
      return;
    }
    state = state.copyWith(phase: UpdatePhase.installing, clearError: true);
    try {
      await installer.install(path);
    } on PlatformException catch (e) {
      state = state.copyWith(phase: UpdatePhase.failed, error: UpdateError.installFailed);
      await _report(fromCode: ref.read(appVersionProvider).code, toCode: latest.versionCode, status: 'FAILED', reason: e.message);
    }
  }

  /// Download (if needed) and install: the mandatory screen's single button.
  Future<void> updateNow() async {
    if (state.phase != UpdatePhase.readyToInstall) await download();
    if (state.phase == UpdatePhase.readyToInstall) await install();
  }

  void _onInstallEvent(InstallEvent e) {
    final to = state.manifest?.latest?.versionCode ?? 0;
    switch (e.status) {
      case InstallStatus.pendingUserAction:
        break;
      case InstallStatus.success:
        // usually not seen: Android replaces this process; the next launch reports SUCCEEDED
        state = state.copyWith(phase: UpdatePhase.installed);
      case InstallStatus.aborted:
        state = state.copyWith(phase: UpdatePhase.readyToInstall);
      case InstallStatus.failure:
        state = state.copyWith(phase: UpdatePhase.failed, error: UpdateError.installFailed);
        unawaited(_report(fromCode: ref.read(appVersionProvider).code, toCode: to, status: 'FAILED', reason: e.message));
    }
  }

  Future<void> _report({required int fromCode, required int toCode, required String status, String? reason}) async {
    try {
      await ref.read(apiClientProvider).post('/app/updates/installed', body: {
        'deviceId': ref.read(deviceIdProvider),
        'flavor': ref.read(flavorConfigProvider).flavor.name,
        'fromCode': fromCode,
        'toCode': toCode,
        'status': status,
        if (_knownAbis.contains(_abi)) 'abi': _abi,
        if (reason != null) 'reason': reason.length > 500 ? reason.substring(0, 500) : reason,
      });
    } catch (e) {
      debugPrint('install report failed: $e'); // best effort: never blocks the update itself
    }
  }

  /// After an update: the old APK and any part files are no longer needed.
  Future<void> _clearDownloads() async {
    try {
      final dir = await ref.read(updatesDirProvider)();
      await for (final f in dir.list()) {
        if (f is File) await f.delete();
      }
    } catch (_) {}
  }
}
