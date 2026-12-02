import { HttpStatus, Injectable } from '@nestjs/common';
import type { AppFlavor, AppRelease, InstallStatus, ReleaseChannel } from '@prisma/client';
import { AppError } from '../../common/errors/app-error';
import { AppConfig } from '../../config/config.service';
import { PrismaService } from '../../infra/prisma/prisma.service';
import { GithubSyncService } from './github-sync.service';

export interface UpdatesQuery {
  flavor: Exclude<AppFlavor, 'web'>;
  channel: ReleaseChannel;
  versionCode: number;
  abi?: string;
}

export interface InstallReport {
  deviceId: string;
  flavor: Exclude<AppFlavor, 'web'>;
  fromCode: number;
  toCode: number;
  status: InstallStatus;
  abi?: string;
  reason?: string;
}

/** ABI preference when the app does not say (old builds): the 64-bit APK runs on nearly every phone. */
const DEFAULT_ABI = 'arm64-v8a';
const HISTORY = 20;

/**
 * Section 12.3 manifest. Only the asking flavor's releases are ever returned; beta includes stable.
 * Per ABI (D-146): for each versionCode the row for the phone's ABI, else the "universal" one.
 */
@Injectable()
export class AppUpdatesService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly config: AppConfig,
    private readonly github: GithubSyncService,
  ) {}

  async manifest(q: UpdatesQuery) {
    const channels: ReleaseChannel[] = q.channel === 'beta' ? ['stable', 'beta'] : ['stable'];
    const abi = q.abi ?? DEFAULT_ABI;
    const rows = await this.prisma.appRelease.findMany({
      where: { flavor: q.flavor, isActive: true, channel: { in: channels }, abi: { in: [abi, 'universal'] } },
      orderBy: [{ versionCode: 'desc' }, { publishedAt: 'desc' }],
    });
    const byCode = new Map<number, AppRelease>();
    for (const r of rows) {
      const have = byCode.get(r.versionCode);
      if (!have || (have.abi === 'universal' && r.abi === abi)) byCode.set(r.versionCode, r);
    }
    const releases = [...byCode.values()].sort((a, b) => b.versionCode - a.versionCode);

    // The minimum is the newest STABLE release's, whatever the channel (same rule as the 426 guard).
    const stable = await this.prisma.appRelease.findFirst({
      where: { flavor: q.flavor, channel: 'stable', isActive: true },
      orderBy: { versionCode: 'desc' },
      select: { minSupportedCode: true },
    });
    const minSupported = stable?.minSupportedCode ?? 0;
    const latest = releases[0];
    const newer = releases.filter((r) => r.versionCode > q.versionCode);
    const mustUpdate = q.versionCode < minSupported || newer.some((r) => r.mandatory);

    return {
      current: { versionCode: q.versionCode, supported: q.versionCode >= minSupported },
      latest: latest ? this.full(latest) : null,
      updateAvailable: !!latest && latest.versionCode > q.versionCode,
      mustUpdate,
      minSupportedVersionCode: minSupported,
      history: releases.slice(1, HISTORY + 1).map((r) => ({
        versionName: r.versionName,
        versionCode: r.versionCode,
        channel: r.channel,
        publishedAt: r.publishedAt,
        mandatory: r.mandatory,
        features: r.features,
        improvements: r.improvements,
        fixes: r.fixes,
      })),
    };
  }

  private full(r: AppRelease) {
    return {
      id: r.id,
      versionName: r.versionName,
      versionCode: r.versionCode,
      channel: r.channel,
      abi: r.abi,
      publishedAt: r.publishedAt,
      sizeBytes: Number(r.sizeBytes),
      sha256: r.sha256,
      signingCertSha256: r.signingCertSha256,
      mandatory: r.mandatory,
      apkName: r.apkName,
      apkUrl: this.config.get('UPDATE_DOWNLOAD_PROXY') ? `${this.config.get('APP_BASE_URL')}/api/v1/app/updates/${r.id}/download` : r.apkUrl,
      features: r.features,
      improvements: r.improvements,
      fixes: r.fixes,
      notesMd: r.notesMd,
    };
  }

  async recordInstall(r: InstallReport) {
    const row = await this.prisma.appInstall.create({
      data: { deviceId: r.deviceId, flavor: r.flavor, fromCode: r.fromCode, toCode: r.toCode, status: r.status, abi: r.abi, reason: r.reason?.slice(0, 500) },
      select: { id: true },
    });
    return { id: row.id };
  }

  /**
   * UPDATE_DOWNLOAD_PROXY: streams the asset from a private releases repo with the token. GitHub
   * answers with a redirect to signed storage; fetch follows it and drops Authorization on the
   * cross-origin hop. The phone's Range header is passed through (resumable downloads).
   */
  async download(id: string, range?: string): Promise<Response> {
    if (!this.config.get('UPDATE_DOWNLOAD_PROXY')) throw new AppError('NOT_FOUND', 'Download proxy is off', HttpStatus.NOT_FOUND);
    const rel = await this.prisma.appRelease.findFirst({ where: { id, isActive: true }, select: { githubAssetId: true } });
    if (!rel?.githubAssetId) throw new AppError('NOT_FOUND', 'Release not found', HttpStatus.NOT_FOUND);
    const repo = this.config.get('GITHUB_RELEASES_REPO');
    const headers = this.github.headers({ Accept: 'application/octet-stream', ...(range && /^bytes=\d*-\d*$/.test(range) ? { Range: range } : {}) });
    const res = await this.github.fetchImpl(`https://api.github.com/repos/${repo}/releases/assets/${rel.githubAssetId}`, { headers, redirect: 'follow' });
    if (![200, 206, 416].includes(res.status)) {
      throw new AppError('UPSTREAM_ERROR', `Release asset unavailable (${res.status})`, HttpStatus.BAD_GATEWAY);
    }
    return res;
  }
}
