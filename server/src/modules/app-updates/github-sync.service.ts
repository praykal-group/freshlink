import { Inject, Injectable, Logger } from '@nestjs/common';
import type Redis from 'ioredis';
import { AppConfig } from '../../config/config.service';
import { PrismaService } from '../../infra/prisma/prisma.service';
import { REDIS } from '../../infra/redis/redis.module';
import { parseReleaseMetadata, parseReleaseNotes, ReleaseMetadataError } from './release-metadata';

/** The parts of a GitHub release (REST v3) the sync reads. */
export interface GhAsset {
  id: number;
  name: string;
  size: number;
  state?: string;
  browser_download_url: string;
}
export interface GhRelease {
  id: number;
  tag_name: string;
  draft: boolean;
  prerelease: boolean;
  body: string | null;
  published_at: string | null;
  assets: GhAsset[];
}

export interface SyncResult {
  notModified?: boolean;
  skipped?: string;
  releases: number;
  upserted: number;
  deactivated: number;
  invalid: string[];
}

const ETAG_KEY = 'iccms:github:releases:etag';
/** A full re-read at least once a day even if GitHub keeps answering 304. */
const ETAG_TTL_S = 24 * 3600;
const MAX_PAGES = 10;
export const GITHUB_SYNC_JOB = 'github-release-sync';

/**
 * Section 12.2 step 3: GitHub Releases → app_releases. Runs from the webhook (queued) and every
 * 15 min as a BullMQ job. Page 1 is requested with If-None-Match: a 304 does not count against the
 * 5,000/h limit and means nothing changed. Phones never call GitHub (they read /app/updates).
 */
@Injectable()
export class GithubSyncService {
  private readonly logger = new Logger(GithubSyncService.name);
  /** Swapped in tests. */
  fetchImpl: typeof fetch = (...a) => fetch(...a);

  constructor(
    private readonly config: AppConfig,
    private readonly prisma: PrismaService,
    @Inject(REDIS) private readonly redis: Redis,
  ) {}

  get configured(): boolean {
    return !!(this.config.get('GITHUB_TOKEN') && this.config.get('GITHUB_RELEASES_REPO'));
  }

  headers(extra: Record<string, string> = {}): Record<string, string> {
    return {
      Accept: 'application/vnd.github+json',
      Authorization: `Bearer ${this.config.get('GITHUB_TOKEN')}`,
      'X-GitHub-Api-Version': '2022-11-28',
      'User-Agent': 'iccms-update-sync',
      ...extra,
    };
  }

  async sync(force = false): Promise<SyncResult> {
    const empty: SyncResult = { releases: 0, upserted: 0, deactivated: 0, invalid: [] };
    if (!this.configured) return { ...empty, skipped: 'GITHUB_TOKEN / GITHUB_RELEASES_REPO not set' };

    const repo = this.config.get('GITHUB_RELEASES_REPO')!;
    const etag = force ? null : await this.redis.get(ETAG_KEY);
    let url: string | null = `https://api.github.com/repos/${repo}/releases?per_page=30`;
    const releases: GhRelease[] = [];
    let firstEtag: string | null = null;
    for (let page = 0; url && page < MAX_PAGES; page++) {
      const res: Response = await this.fetchImpl(url, { headers: this.headers(page === 0 && etag ? { 'If-None-Match': etag } : {}) });
      this.logRate(res);
      if (page === 0 && res.status === 304) {
        this.logger.log({ msg: 'github releases not modified (304)' });
        return { ...empty, notModified: true };
      }
      if (!res.ok) throw new Error(`GitHub releases ${res.status}: ${(await res.text()).slice(0, 200)}`);
      if (page === 0) firstEtag = res.headers.get('etag');
      releases.push(...((await res.json()) as GhRelease[]));
      url = nextLink(res.headers.get('link'));
    }
    // A cut-off list (more than MAX_PAGES pages) must not deactivate the releases it did not read.
    const complete = url === null;

    const result = await this.apply(releases, complete);
    if (firstEtag) await this.redis.set(ETAG_KEY, firstEtag, 'EX', ETAG_TTL_S);
    this.logger.log({ msg: 'github releases synced', ...result });
    return result;
  }

  /** Upserts one row per (release, ABI); deactivates rows whose release or asset is gone. */
  async apply(releases: GhRelease[], complete: boolean): Promise<SyncResult> {
    const result: SyncResult = { releases: releases.length, upserted: 0, deactivated: 0, invalid: [] };
    const seen = new Set<string>();
    const proxy = this.config.get('UPDATE_DOWNLOAD_PROXY');

    for (const rel of releases) {
      if (rel.draft || !rel.published_at) continue;
      let meta;
      try {
        meta = parseReleaseMetadata(rel.body);
      } catch (e) {
        if (e instanceof ReleaseMetadataError) {
          result.invalid.push(`${rel.tag_name}: ${e.message}`);
          continue;
        }
        throw e;
      }
      if ((meta.channel === 'beta') !== rel.prerelease) {
        result.invalid.push(`${rel.tag_name}: channel ${meta.channel} but prerelease=${rel.prerelease}`);
        continue;
      }
      const notes = parseReleaseNotes(rel.body);
      for (const a of meta.assets) {
        const gh = rel.assets.find((x) => x.name === a.name && (x.state ?? 'uploaded') === 'uploaded');
        if (!gh) {
          result.invalid.push(`${rel.tag_name}: asset ${a.name} missing`);
          continue;
        }
        if (gh.size !== a.sizeBytes) {
          result.invalid.push(`${rel.tag_name}: ${a.name} is ${gh.size} bytes, metadata says ${a.sizeBytes}`);
          continue;
        }
        const data = {
          flavor: meta.flavor,
          channel: meta.channel,
          versionName: meta.versionName,
          versionCode: meta.versionCode,
          minSupportedCode: meta.minSupportedVersionCode,
          mandatory: meta.mandatory,
          notesMd: notes.notesMd,
          features: notes.features,
          improvements: notes.improvements,
          fixes: notes.fixes,
          // with the proxy the URL is built per request (/app/updates/:id/download)
          apkUrl: proxy ? '' : gh.browser_download_url,
          apkName: a.name,
          sha256: a.sha256,
          sizeBytes: BigInt(a.sizeBytes),
          signingCertSha256: meta.signingCertSha256,
          githubAssetId: BigInt(gh.id),
          publishedAt: new Date(rel.published_at),
          isActive: true,
        };
        try {
          await this.prisma.appRelease.upsert({
            where: { githubReleaseId_abi: { githubReleaseId: BigInt(rel.id), abi: a.abi } },
            create: { githubReleaseId: BigInt(rel.id), abi: a.abi, ...data },
            update: data,
          });
        } catch (e) {
          // P2002: the same flavor/channel/versionCode/abi already came from another release
          if ((e as { code?: string }).code === 'P2002') {
            result.invalid.push(`${rel.tag_name}: ${meta.flavor} ${meta.versionCode} ${a.abi} already published by another release`);
            continue;
          }
          throw e;
        }
        seen.add(`${rel.id}:${a.abi}`);
        result.upserted++;
      }
    }

    if (complete) {
      const active = await this.prisma.appRelease.findMany({ where: { isActive: true }, select: { id: true, githubReleaseId: true, abi: true } });
      const gone = active.filter((r) => !seen.has(`${r.githubReleaseId}:${r.abi}`)).map((r) => r.id);
      if (gone.length) {
        result.deactivated = (await this.prisma.appRelease.updateMany({ where: { id: { in: gone } }, data: { isActive: false } })).count;
      }
    }
    for (const msg of result.invalid) this.logger.warn({ msg: 'github release skipped', reason: msg });
    return result;
  }

  private logRate(res: Response) {
    const left = res.headers.get('x-ratelimit-remaining');
    if (left !== null && Number(left) < 500) this.logger.warn({ msg: 'github rate limit low', remaining: Number(left) });
  }
}

/** `Link: <…?page=2>; rel="next", <…>; rel="last"` → the next URL. */
export function nextLink(link: string | null): string | null {
  if (!link) return null;
  for (const part of link.split(',')) {
    const m = /<([^>]+)>\s*;\s*rel="next"/.exec(part);
    if (m) return m[1];
  }
  return null;
}
