import 'package:flutter/services.dart';

import 'update_models.dart';

/// Status from the Android PackageInstaller session (ApkInstallerPlugin.kt).
enum InstallStatus { pendingUserAction, success, failure, aborted }

class InstallEvent {
  const InstallEvent(this.status, [this.message]);
  final InstallStatus status;
  final String? message;
}

/// The native side of the updater (Section 12.4). A fake replaces it in tests.
abstract class ApkInstaller {
  /// The phone's primary ABI (Build.SUPPORTED_ABIS[0]).
  Future<String?> abi();
  Future<int> freeBytes(String path);
  Future<ApkInspection> inspect(String path);
  Future<bool> canRequestInstalls();

  /// Opens "Install unknown apps" for this app; the user comes back to the app afterwards.
  Future<void> openInstallSettings();

  /// Starts a session; Android shows its own confirmation. Results arrive on [events].
  Future<void> install(String path);
  Stream<InstallEvent> get events;
}

class MethodChannelApkInstaller implements ApkInstaller {
  static const _methods = MethodChannel('in.iccms.app/apk_installer');
  static const _events = EventChannel('in.iccms.app/apk_installer/events');

  @override
  Future<String?> abi() => _methods.invokeMethod<String>('abi');

  @override
  Future<int> freeBytes(String path) async => (await _methods.invokeMethod<int>('freeBytes', {'path': path})) ?? 0;

  @override
  Future<ApkInspection> inspect(String path) async =>
      ApkInspection.fromMap(await _methods.invokeMethod<Map<Object?, Object?>>('inspect', {'path': path}) ?? const {});

  @override
  Future<bool> canRequestInstalls() async => (await _methods.invokeMethod<bool>('canRequestInstalls')) ?? false;

  @override
  Future<void> openInstallSettings() => _methods.invokeMethod<void>('openInstallSettings');

  @override
  Future<void> install(String path) => _methods.invokeMethod<void>('install', {'path': path});

  @override
  late final Stream<InstallEvent> events = _events.receiveBroadcastStream().map((e) {
    final m = (e as Map).cast<Object?, Object?>();
    final status = InstallStatus.values.firstWhere((s) => s.name == m['status'], orElse: () => InstallStatus.failure);
    return InstallEvent(status, m['message'] as String?);
  }).asBroadcastStream();
}
