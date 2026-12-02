/// The update manifest from `GET /app/updates` (Section 12.3).
class ReleaseInfo {
  const ReleaseInfo({
    required this.id,
    required this.versionName,
    required this.versionCode,
    required this.channel,
    required this.publishedAt,
    required this.sizeBytes,
    required this.sha256,
    required this.signingCertSha256,
    required this.mandatory,
    required this.apkUrl,
    this.features = const [],
    this.improvements = const [],
    this.fixes = const [],
    this.notesMd = '',
  });

  final String id;
  final String versionName;
  final int versionCode;
  final String channel;
  final DateTime? publishedAt;
  final int sizeBytes;
  final String sha256;
  final String signingCertSha256;
  final bool mandatory;
  final String apkUrl;
  final List<String> features;
  final List<String> improvements;
  final List<String> fixes;
  final String notesMd;

  bool get isBeta => channel == 'beta';

  factory ReleaseInfo.fromJson(Map<String, dynamic> j) => ReleaseInfo(
        id: j['id'] as String? ?? '',
        versionName: j['versionName'] as String,
        versionCode: (j['versionCode'] as num).toInt(),
        channel: j['channel'] as String? ?? 'stable',
        publishedAt: DateTime.tryParse(j['publishedAt'] as String? ?? '')?.toLocal(),
        sizeBytes: (j['sizeBytes'] as num?)?.toInt() ?? 0,
        sha256: (j['sha256'] as String? ?? '').toLowerCase(),
        signingCertSha256: (j['signingCertSha256'] as String? ?? '').replaceAll(':', '').toLowerCase(),
        mandatory: j['mandatory'] as bool? ?? false,
        apkUrl: j['apkUrl'] as String? ?? '',
        features: _strings(j['features']),
        improvements: _strings(j['improvements']),
        fixes: _strings(j['fixes']),
        notesMd: j['notesMd'] as String? ?? '',
      );
}

List<String> _strings(Object? v) => v is List ? v.map((e) => '$e').toList() : const [];

class UpdateManifest {
  const UpdateManifest({required this.currentSupported, required this.latest, required this.updateAvailable, required this.mustUpdate, this.history = const []});

  final bool currentSupported;
  final ReleaseInfo? latest;
  final bool updateAvailable;
  final bool mustUpdate;

  /// Earlier releases (newest first); only version, date and notes are filled.
  final List<ReleaseInfo> history;

  factory UpdateManifest.fromJson(Map<String, dynamic> j) {
    final latest = j['latest'] as Map<String, dynamic>?;
    return UpdateManifest(
      currentSupported: (j['current'] as Map?)?['supported'] as bool? ?? true,
      latest: latest == null ? null : ReleaseInfo.fromJson(latest),
      updateAvailable: j['updateAvailable'] as bool? ?? false,
      mustUpdate: j['mustUpdate'] as bool? ?? false,
      history: [
        for (final h in (j['history'] as List? ?? const []).cast<Map<String, dynamic>>())
          ReleaseInfo.fromJson({'sha256': '', 'apkUrl': '', ...h}),
      ],
    );
  }
}

/// What the native installer read from a downloaded APK and from this app (Section 12.4).
class ApkInspection {
  const ApkInspection({
    required this.readable,
    this.packageName,
    this.versionCode,
    this.certSha256 = const [],
    this.ownPackage,
    this.installedVersionCode,
    this.installedCertSha256 = const [],
  });

  final bool readable;
  final String? packageName;
  final int? versionCode;
  final List<String> certSha256;
  final String? ownPackage;
  final int? installedVersionCode;
  final List<String> installedCertSha256;

  factory ApkInspection.fromMap(Map<Object?, Object?> m) => ApkInspection(
        readable: m['readable'] as bool? ?? false,
        packageName: m['packageName'] as String?,
        versionCode: (m['versionCode'] as num?)?.toInt(),
        certSha256: [for (final c in (m['certSha256'] as List? ?? const [])) '$c'.toLowerCase()],
        ownPackage: m['ownPackage'] as String?,
        installedVersionCode: (m['installedVersionCode'] as num?)?.toInt(),
        installedCertSha256: [for (final c in (m['installedCertSha256'] as List? ?? const [])) '$c'.toLowerCase()],
      );
}

/// Why a downloaded APK is refused (status REJECTED_INCOMPATIBLE).
enum Incompatibility { checksum, unreadable, package, version, signature, manifestCert }

/// Section 12.4 checks (2): same package, higher versionCode, same signing certificate as the
/// installed app, and the certificate the release metadata announced. null = compatible.
Incompatibility? checkInspection(ApkInspection r, {required int expectedVersionCode, required String expectedCertSha256}) {
  if (!r.readable) return Incompatibility.unreadable;
  if (r.packageName == null || r.packageName != r.ownPackage) return Incompatibility.package;
  final installed = r.installedVersionCode ?? 0;
  if (r.versionCode == null || r.versionCode! <= installed || r.versionCode != expectedVersionCode) return Incompatibility.version;
  final mine = r.installedCertSha256.toSet();
  final theirs = r.certSha256.toSet();
  if (theirs.isEmpty || mine.isEmpty || theirs.length != mine.length || !theirs.containsAll(mine)) return Incompatibility.signature;
  if (!theirs.contains(expectedCertSha256)) return Incompatibility.manifestCert;
  return null;
}
