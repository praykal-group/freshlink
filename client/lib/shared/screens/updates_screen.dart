import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/l10n/l10n.dart';
import '../../core/providers.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_theme.dart';
import '../../core/updates/update_controller.dart';
import '../../core/updates/update_models.dart';
import '../widgets/app_button.dart';
import '../widgets/status.dart';

String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

/// Updates (Section 12.4): current version, beta toggle, the latest release with its notes, the
/// download/verify/install flow and earlier releases.
class UpdatesScreen extends ConsumerWidget {
  const UpdatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final s = ref.watch(updateControllerProvider);
    final c = ref.read(updateControllerProvider.notifier);
    final version = ref.watch(appVersionProvider);
    final t = Theme.of(context).textTheme;
    final latest = s.manifest?.latest;
    final time = DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag()).add_Hm();

    return Scaffold(
      appBar: AppBar(title: Text(l.updatesTitle)),
      body: ListView(padding: EdgeInsets.all(AppSpacing.screenPadding(context)), children: [
        Text(l.updatesCurrent(version.name, '${version.code}'), style: t.titleMedium),
        if (s.checkedAt != null) Text(l.updatesLastChecked(time.format(s.checkedAt!)), style: t.bodySmall?.copyWith(color: context.palette.textSecondary)),
        const SizedBox(height: AppSpacing.sm),
        SwitchListTile(
          key: const Key('beta-toggle'),
          contentPadding: EdgeInsets.zero,
          value: s.beta,
          title: Text(l.updatesBeta),
          subtitle: Text(l.updatesBetaHint),
          onChanged: s.busy ? null : c.setBeta,
        ),
        const SizedBox(height: AppSpacing.md),
        if (latest != null && s.manifest!.updateAvailable) ...[
          ReleaseCard(release: latest, mandatory: s.manifest!.mustUpdate),
          const SizedBox(height: AppSpacing.lg),
          const UpdateActionPanel(),
        ] else
          AppCard(
            status: s.phase == UpdatePhase.failed ? StatusLevel.critical : StatusLevel.safe,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                s.phase == UpdatePhase.checking ? l.updatesChecking : (s.phase == UpdatePhase.failed ? errorText(l, s) : l.updatesUpToDate),
                key: const Key('update-status'),
                style: t.bodyLarge,
              ),
              const SizedBox(height: AppSpacing.md),
              AppButton(
                key: const Key('check-now'),
                label: l.updatesCheckNow,
                icon: Icons.refresh_rounded,
                kind: AppButtonKind.tonal,
                busy: s.phase == UpdatePhase.checking,
                onPressed: s.busy ? null : () => c.check(force: true, manual: true),
              ),
            ]),
          ),
        if (s.manifest?.history.isNotEmpty ?? false) ...[
          const SizedBox(height: AppSpacing.xl),
          Text(l.updatesHistory, style: t.titleSmall),
          for (final h in s.manifest!.history)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text('${h.versionName} (${h.versionCode})'),
              subtitle: h.publishedAt == null ? null : Text(time.format(h.publishedAt!)),
              children: [ReleaseNotes(release: h)],
            ),
        ],
      ]),
    );
  }
}

String errorText(AppLocalizations l, UpdateState s) => switch (s.error) {
      UpdateError.network => l.updatesErrNetwork,
      UpdateError.lowStorage => l.updatesErrStorage(_mb((s.manifest?.latest?.sizeBytes ?? 0) * 2)),
      UpdateError.download => l.updatesErrDownload,
      UpdateError.incompatible => l.updatesErrIncompatible,
      UpdateError.installFailed => l.updatesErrInstall,
      null => '',
    };

class ReleaseCard extends StatelessWidget {
  const ReleaseCard({super.key, required this.release, this.mandatory = false});
  final ReleaseInfo release;
  final bool mandatory;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = Theme.of(context).textTheme;
    final date = release.publishedAt == null ? '' : DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag()).format(release.publishedAt!);
    return AppCard(
      status: mandatory ? StatusLevel.watch : StatusLevel.info,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(l.updatesNew(release.versionName), style: t.titleMedium),
        const SizedBox(height: AppSpacing.xs),
        Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.xs, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (date.isNotEmpty) Text(date, style: t.bodySmall),
          Text(l.updatesSize(_mb(release.sizeBytes)), style: t.bodySmall),
          if (mandatory) StatusChip(level: StatusLevel.watch, label: l.updatesMandatoryBadge),
          if (release.isBeta) StatusChip(level: StatusLevel.info, label: l.updatesBetaBadge),
        ]),
        const SizedBox(height: AppSpacing.sm),
        ReleaseNotes(release: release),
      ]),
    );
  }
}

class ReleaseNotes extends StatelessWidget {
  const ReleaseNotes({super.key, required this.release});
  final ReleaseInfo release;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = Theme.of(context).textTheme;
    Widget list(String title, List<String> items) => Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: t.labelLarge),
            for (final i in items) Padding(padding: const EdgeInsets.only(left: AppSpacing.sm, top: 2), child: Text('• $i', style: t.bodyMedium)),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (release.features.isNotEmpty) list(l.updatesNewFeatures, release.features),
      if (release.improvements.isNotEmpty) list(l.updatesImprovements, release.improvements),
      if (release.fixes.isNotEmpty) list(l.updatesFixes, release.fixes),
    ]);
  }
}

/// The phase-dependent part: Download → progress ring (% and MB/s) → verifying → Install → waiting.
class UpdateActionPanel extends ConsumerWidget {
  const UpdateActionPanel({super.key, this.onExit});

  /// Shown on the mandatory screen.
  final VoidCallback? onExit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final s = ref.watch(updateControllerProvider);
    final c = ref.read(updateControllerProvider.notifier);
    final t = Theme.of(context).textTheme;

    Widget status(String text, {double? value}) => Row(children: [
          SizedBox.square(
            dimension: 48,
            child: CircularProgressIndicator(key: const Key('update-progress'), value: value, strokeWidth: 4, semanticsLabel: text),
          ),
          const SizedBox(width: AppSpacing.lg),
          Expanded(child: Text(text, key: const Key('update-status'), style: t.bodyLarge)),
        ]);

    final Widget body = switch (s.phase) {
      UpdatePhase.downloading => status(
          '${l.updatesDownloading}\n${l.updatesSpeed('${((s.progress?.fraction ?? 0) * 100).round()}', ((s.progress?.bytesPerSecond ?? 0) / (1024 * 1024)).toStringAsFixed(1))}',
          value: s.progress?.fraction,
        ),
      UpdatePhase.verifying => status(l.updatesVerifying),
      UpdatePhase.installing => status(l.updatesInstalling),
      UpdatePhase.checking => status(l.updatesChecking),
      UpdatePhase.installed => Text(l.updatesInstalled, key: const Key('update-status'), style: t.bodyLarge),
      UpdatePhase.readyToInstall => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (s.needsPermission) Padding(padding: const EdgeInsets.only(bottom: AppSpacing.sm), child: Text(l.updatesPermission, style: t.bodyMedium)),
          AppButton(key: const Key('update-install'), label: l.updatesInstall, icon: Icons.install_mobile_rounded, onPressed: c.install),
        ]),
      UpdatePhase.failed => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(errorText(l, s), key: const Key('update-status'), style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error)),
          const SizedBox(height: AppSpacing.sm),
          AppButton(key: const Key('update-retry'), label: l.updatesRetry, icon: Icons.refresh_rounded, onPressed: c.updateNow),
        ]),
      UpdatePhase.idle || UpdatePhase.available => AppButton(
          key: const Key('update-download'),
          label: onExit == null ? l.updatesDownload : l.updatesUpdateNow,
          icon: Icons.download_rounded,
          onPressed: onExit == null ? c.download : c.updateNow,
        ),
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      body,
      if (onExit != null) ...[
        const SizedBox(height: AppSpacing.sm),
        AppButton(key: const Key('update-exit'), label: l.updatesExit, kind: AppButtonKind.outlined, onPressed: onExit),
      ],
    ]);
  }
}

/// Blocking screen (Section 12.4): after a 426 from any API call or a manifest with mustUpdate.
/// Only Update and Exit.
class UpdateRequiredScreen extends ConsumerStatefulWidget {
  const UpdateRequiredScreen({super.key});

  @override
  ConsumerState<UpdateRequiredScreen> createState() => _UpdateRequiredScreenState();
}

class _UpdateRequiredScreenState extends ConsumerState<UpdateRequiredScreen> {
  @override
  void initState() {
    super.initState();
    // A 426 can arrive before any check: fetch the manifest to know what to install.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final s = ref.read(updateControllerProvider);
      if (s.manifest?.latest == null && !s.busy) ref.read(updateControllerProvider.notifier).check(force: true, manual: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final s = ref.watch(updateControllerProvider);
    final supported = ref.read(updateControllerProvider.notifier).supported;
    final latest = s.manifest?.latest;
    final t = Theme.of(context).textTheme;
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: ListView(padding: EdgeInsets.all(AppSpacing.screenPadding(context)), children: [
            const SizedBox(height: AppSpacing.xl),
            Icon(Icons.system_update_rounded, size: 56, color: context.tokens.flavorAccent),
            const SizedBox(height: AppSpacing.lg),
            Text(l.updateRequiredTitle, style: t.headlineSmall, textAlign: TextAlign.center),
            const SizedBox(height: AppSpacing.sm),
            Text(l.updateRequiredBody, style: t.bodyLarge, textAlign: TextAlign.center),
            const SizedBox(height: AppSpacing.xl),
            if (latest != null) ...[ReleaseCard(release: latest, mandatory: true), const SizedBox(height: AppSpacing.lg)],
            if (supported && (latest != null || s.busy || s.phase == UpdatePhase.failed))
              UpdateActionPanel(onExit: () => SystemNavigator.pop())
            else
              AppButton(key: const Key('update-exit'), label: l.updatesExit, kind: AppButtonKind.outlined, onPressed: () => SystemNavigator.pop()),
          ]),
        ),
      ),
    );
  }
}

/// Wraps the app: the resume check (≤ every 6 h, Section 12.4), the "install unknown apps"
/// round-trip, and the one-time "Updated to vX" sheet on the first launch after an update.
class UpdateLifecycle extends ConsumerStatefulWidget {
  const UpdateLifecycle({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<UpdateLifecycle> createState() => _UpdateLifecycleState();
}

class _UpdateLifecycleState extends ConsumerState<UpdateLifecycle> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => ref.read(updateControllerProvider.notifier).onResumed());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(updateControllerProvider.select((s) => s.updatedFrom), (_, from) {
      if (from == null) return;
      final nav = ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      if (nav == null) return;
      final version = ref.read(appVersionProvider);
      ref.read(updateControllerProvider.notifier).dismissUpdatedSheet();
      showModalBottomSheet<void>(context: nav, showDragHandle: true, builder: (c) => UpdatedSheet(versionName: version.name));
    });
    return widget.child;
  }
}

class UpdatedSheet extends ConsumerWidget {
  const UpdatedSheet({super.key, required this.versionName});
  final String versionName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final t = Theme.of(context).textTheme;
    final latest = ref.watch(updateControllerProvider).manifest?.latest;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.lg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(l.updatesUpdatedTo(versionName), key: const Key('updated-sheet'), style: t.titleLarge),
          if (latest != null && latest.versionName == versionName) ...[
            const SizedBox(height: AppSpacing.md),
            Text(l.updatesWhatsNew, style: t.titleSmall),
            const SizedBox(height: AppSpacing.sm),
            ReleaseNotes(release: latest),
          ],
          const SizedBox(height: AppSpacing.md),
          AppButton(label: l.ok, onPressed: () => Navigator.pop(context)),
        ]),
      ),
    );
  }
}
