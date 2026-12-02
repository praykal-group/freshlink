import { createHmac } from 'node:crypto';
import { AppUpdatesService } from './app-updates.service';
import { type GhRelease, GithubSyncService, nextLink } from './github-sync.service';
import { verifyGithubSignature } from './github-webhook.controller';
import { parseReleaseMetadata, parseReleaseNotes } from './release-metadata';

const SHA = 'a'.repeat(64);
const CERT = 'AB:'.repeat(31) + 'AB';

function meta(over: Record<string, unknown> = {}) {
  return {
    flavor: 'driver',
    versionName: '1.3.0',
    versionCode: 13,
    minSupportedVersionCode: 10,
    mandatory: false,
    channel: 'stable',
    signingCertSha256: CERT,
    applicationId: 'in.iccms.driver',
    assets: [
      { abi: 'arm64-v8a', name: 'iccms-driver-1.3.0-13-arm64-v8a.apk', sha256: SHA, sizeBytes: 100 },
      { abi: 'armeabi-v7a', name: 'iccms-driver-1.3.0-13-armeabi-v7a.apk', sha256: 'b'.repeat(64), sizeBytes: 90 },
    ],
    ...over,
  };
}
const NOTES = '### New features\n- Offline maps\n- …\n\n### Improvements\n- Faster sync\n\n### Bug fixes\n- Crash on resume\n';
const body = (m: object, notes = NOTES) => `${notes}\n<!-- iccms-release ${JSON.stringify(m)} -->\n`;

describe('release metadata (Section 12.2)', () => {
  it('reads per-ABI assets and normalises the certificate digest', () => {
    const m = parseReleaseMetadata(body(meta()));
    expect(m.assets.map((a) => a.abi)).toEqual(['arm64-v8a', 'armeabi-v7a']);
    expect(m.signingCertSha256).toBe('ab'.repeat(32));
  });

  it('reads the single-APK form as one universal asset', () => {
    const m = parseReleaseMetadata(body(meta({ assets: undefined, sha256: SHA, sizeBytes: 5 })));
    expect(m.assets).toEqual([{ abi: 'universal', name: 'iccms-driver-1.3.0-13.apk', sha256: SHA, sizeBytes: 5 }]);
  });

  it.each([
    [{ applicationId: 'in.iccms.operator' }, 'applicationId'],
    [{ minSupportedVersionCode: 14 }, 'minSupportedVersionCode'],
    [{ flavor: 'web', applicationId: 'x' }, 'flavor'],
    [{ assets: undefined }, 'assets'],
    [{ signingCertSha256: 'abc' }, 'signingCertSha256'],
  ])('rejects %j', (over, field) => {
    expect(() => parseReleaseMetadata(body(meta(over)))).toThrow(field);
  });

  it('rejects a body without the comment or with broken JSON', () => {
    expect(() => parseReleaseMetadata('notes only')).toThrow('no iccms-release');
    expect(() => parseReleaseMetadata('<!-- iccms-release {"a":} -->')).toThrow('not valid JSON');
  });

  it('splits notes into sections, skipping template placeholders', () => {
    const n = parseReleaseNotes(body(meta()));
    expect(n).toMatchObject({ features: ['Offline maps'], improvements: ['Faster sync'], fixes: ['Crash on resume'] });
    expect(n.notesMd).not.toContain('iccms-release');
  });
});

// ---------------------------------------------------------------------------------------------

function release(id: number, m: ReturnType<typeof meta>, over: Partial<GhRelease> = {}): GhRelease {
  return {
    id,
    tag_name: `${m.flavor}-v${m.versionName}`,
    draft: false,
    prerelease: m.channel === 'beta',
    body: body(m),
    published_at: '2026-12-01T10:00:00Z',
    assets: (m.assets ?? []).map((a, i) => ({ id: id * 10 + i, name: a.name, size: a.sizeBytes, state: 'uploaded', browser_download_url: `https://github.com/o/r/releases/download/x/${a.name}` })),
    ...over,
  };
}

function jsonRes(data: unknown, init: { status?: number; headers?: Record<string, string> } = {}) {
  return new Response(init.status === 304 ? null : JSON.stringify(data), { status: init.status ?? 200, headers: init.headers });
}

function setupSync(env: Record<string, unknown> = {}) {
  const config = { get: (k: string) => ({ GITHUB_TOKEN: 't', GITHUB_RELEASES_REPO: 'o/r', UPDATE_DOWNLOAD_PROXY: false, ...env })[k] };
  const rows: { id: string; githubReleaseId: bigint; abi: string; isActive: boolean }[] = [];
  const prisma = {
    appRelease: {
      upsert: jest.fn(async (a: { where: { githubReleaseId_abi: { githubReleaseId: bigint; abi: string } } }) => {
        const k = a.where.githubReleaseId_abi;
        if (!rows.some((r) => r.githubReleaseId === k.githubReleaseId && r.abi === k.abi)) rows.push({ id: `r${rows.length}`, ...k, isActive: true });
      }),
      findMany: jest.fn(async () => rows.filter((r) => r.isActive)),
      updateMany: jest.fn(async (a: { where: { id: { in: string[] } } }) => {
        let count = 0;
        for (const r of rows) if (a.where.id.in.includes(r.id)) { r.isActive = false; count++; }
        return { count };
      }),
    },
  };
  const store = new Map<string, string>();
  const redis = { get: jest.fn(async (k: string) => store.get(k) ?? null), set: jest.fn(async (k: string, v: string) => store.set(k, v)) };
  const svc = new GithubSyncService(config as never, prisma as never, redis as never);
  const fetchMock = jest.fn();
  svc.fetchImpl = fetchMock as never;
  return { svc, prisma, rows, redis, store, fetchMock };
}

describe('GitHub release sync', () => {
  it('does nothing without a token / repo', async () => {
    const { svc, fetchMock } = setupSync({ GITHUB_TOKEN: undefined });
    expect((await svc.sync()).skipped).toBeDefined();
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('upserts one row per ABI, stores the ETag and sends it next time (304 = no work)', async () => {
    const { svc, prisma, fetchMock, store } = setupSync();
    fetchMock.mockResolvedValueOnce(jsonRes([release(1, meta())], { headers: { etag: 'W/"e1"' } }));
    const r = await svc.sync();
    expect(r).toMatchObject({ releases: 1, upserted: 2, deactivated: 0, invalid: [] });
    const created = prisma.appRelease.upsert.mock.calls[0][0] as unknown as { create: Record<string, unknown> };
    expect(created.create).toMatchObject({ abi: 'arm64-v8a', versionCode: 13, minSupportedCode: 10, features: ['Offline maps'], sizeBytes: 100n, githubAssetId: 10n });
    expect(store.get('iccms:github:releases:etag')).toBe('W/"e1"');

    fetchMock.mockResolvedValueOnce(jsonRes(null, { status: 304 }));
    expect(await svc.sync()).toMatchObject({ notModified: true });
    expect(fetchMock.mock.calls[1][1].headers['If-None-Match']).toBe('W/"e1"');
    expect(prisma.appRelease.upsert).toHaveBeenCalledTimes(2);
  });

  it('follows Link pages and deactivates releases and assets that are gone', async () => {
    const { svc, rows, fetchMock } = setupSync();
    fetchMock.mockResolvedValueOnce(jsonRes([release(1, meta()), release(2, meta({ versionName: '1.2.0', versionCode: 12, assets: [{ abi: 'arm64-v8a', name: 'a.apk', sha256: SHA, sizeBytes: 1 }] }))]));
    await svc.sync();
    expect(rows.filter((r) => r.isActive)).toHaveLength(3);

    // release 2 deleted; release 1 lost its v7a asset; page 2 brings release 3
    const r1 = release(1, meta({ assets: [meta().assets[0]] }));
    fetchMock
      .mockResolvedValueOnce(jsonRes([r1], { headers: { link: '<https://api.github.com/repos/o/r/releases?per_page=30&page=2>; rel="next"' } }))
      .mockResolvedValueOnce(jsonRes([release(3, meta({ versionName: '1.1.0', versionCode: 11, assets: [{ abi: 'universal', name: 'u.apk', sha256: SHA, sizeBytes: 1 }] }))]));
    const r = await svc.sync(true);
    expect(fetchMock.mock.calls[2][0]).toContain('page=2');
    expect(r.deactivated).toBe(2);
    expect(rows.filter((x) => x.isActive).map((x) => `${x.githubReleaseId}:${x.abi}`).sort()).toEqual(['1:arm64-v8a', '3:universal']);
  });

  it('skips drafts, bad metadata, missing or wrong-size assets and channel/prerelease mismatches', async () => {
    const { svc, fetchMock } = setupSync();
    const m = meta();
    fetchMock.mockResolvedValueOnce(
      jsonRes([
        release(1, m, { draft: true }),
        release(2, m, { body: 'no metadata' }),
        release(3, m, { assets: [] }),
        release(4, m, { assets: release(4, m).assets.map((a) => ({ ...a, size: a.size + 1 })) }),
        release(5, meta({ channel: 'beta' }), { prerelease: false }),
      ]),
    );
    const r = await svc.sync();
    expect(r.upserted).toBe(0);
    expect(r.invalid).toHaveLength(1 + 2 + 2 + 1);
  });

  it('does not deactivate anything from a list it could not read to the end', async () => {
    const { svc, fetchMock, prisma } = setupSync();
    const more = { headers: { link: '<https://x/next>; rel="next"' } };
    for (let i = 0; i < 10; i++) fetchMock.mockResolvedValueOnce(jsonRes([], more));
    await svc.sync();
    expect(fetchMock).toHaveBeenCalledTimes(10);
    expect(prisma.appRelease.updateMany).not.toHaveBeenCalled();
  });

  it('parses Link headers', () => {
    expect(nextLink('<a>; rel="prev", <b>; rel="next"')).toBe('b');
    expect(nextLink('<a>; rel="last"')).toBeNull();
    expect(nextLink(null)).toBeNull();
  });
});

// ---------------------------------------------------------------------------------------------

interface Row {
  id: string; flavor: string; channel: string; abi: string; versionCode: number; versionName: string; minSupportedCode: number;
  mandatory: boolean; isActive: boolean; publishedAt: Date; sizeBytes: bigint; apkUrl: string; githubAssetId: bigint | null;
}
let seq = 0;
const row = (o: Partial<Row>): Row => ({
  id: `00000000-0000-4000-8000-${String(++seq).padStart(12, '0')}`, flavor: 'driver', channel: 'stable', abi: 'arm64-v8a', versionCode: 1, versionName: '1.0.0',
  minSupportedCode: 1, mandatory: false, isActive: true, publishedAt: new Date('2026-12-01'), sizeBytes: 10n, apkUrl: 'https://gh/x.apk', githubAssetId: 7n, ...o,
});

function setupManifest(rows: Row[], env: Record<string, unknown> = {}) {
  type W = { flavor: string; isActive: boolean; channel: string | { in: string[] }; abi?: { in: string[] } };
  const match = (r: Row, w: W) =>
    r.flavor === w.flavor && r.isActive === w.isActive &&
    (typeof w.channel === 'string' ? r.channel === w.channel : w.channel.in.includes(r.channel)) &&
    (!w.abi || w.abi.in.includes(r.abi));
  const byCode = (a: Row, b: Row) => b.versionCode - a.versionCode;
  const prisma = {
    appRelease: {
      findMany: jest.fn(async ({ where }: { where: W }) => rows.filter((r) => match(r, where)).sort(byCode)),
      findFirst: jest.fn(async ({ where }: { where: W & { id?: string } }) =>
        where.id ? rows.find((r) => r.id === where.id && r.isActive) ?? null : rows.filter((r) => match(r, where)).sort(byCode)[0] ?? null),
    },
    appInstall: { create: jest.fn(async () => ({ id: 'i1' })) },
  };
  const config = { get: (k: string) => ({ UPDATE_DOWNLOAD_PROXY: false, APP_BASE_URL: 'https://api.iccms.test', GITHUB_RELEASES_REPO: 'o/r', ...env })[k] };
  const github = { headers: (x: object) => ({ Authorization: 'Bearer t', ...x }), fetchImpl: jest.fn() };
  return { svc: new AppUpdatesService(prisma as never, config as never, github as never), prisma, github };
}

describe('update manifest (Section 12.3)', () => {
  const rows = [
    row({ versionCode: 10, versionName: '1.0.0' }),
    row({ versionCode: 11, versionName: '1.1.0', mandatory: true }),
    row({ versionCode: 12, versionName: '1.2.0', minSupportedCode: 10 }),
    row({ versionCode: 13, versionName: '1.3.0-beta', channel: 'beta', minSupportedCode: 12 }),
    row({ versionCode: 12, versionName: '1.2.0', abi: 'universal' }),
    row({ versionCode: 9, versionName: '0.9.0', abi: 'universal' }),
    row({ flavor: 'operator', versionCode: 50 }),
    row({ versionCode: 14, isActive: false }),
  ];

  it('stable: latest stable for the ABI, history, never another flavor or an inactive row', async () => {
    const { svc } = setupManifest(rows);
    const m = await svc.manifest({ flavor: 'driver', channel: 'stable', versionCode: 12, abi: 'arm64-v8a' });
    expect(m.latest).toMatchObject({ versionCode: 12, abi: 'arm64-v8a', sizeBytes: 10 });
    expect(m.updateAvailable).toBe(false);
    expect(m.history.map((h) => h.versionCode)).toEqual([11, 10, 9]);
    expect(m.current).toEqual({ versionCode: 12, supported: true });
  });

  it('beta includes stable and offers the prerelease; the minimum stays the stable one', async () => {
    const { svc } = setupManifest(rows);
    const m = await svc.manifest({ flavor: 'driver', channel: 'beta', versionCode: 12, abi: 'arm64-v8a' });
    expect(m.latest).toMatchObject({ versionCode: 13, channel: 'beta' });
    expect(m.updateAvailable).toBe(true);
    expect(m.minSupportedVersionCode).toBe(10);
    expect(m.mustUpdate).toBe(false);
  });

  it('mustUpdate: below the stable minimum, or a newer mandatory release in between', async () => {
    const { svc } = setupManifest(rows);
    expect((await svc.manifest({ flavor: 'driver', channel: 'stable', versionCode: 9 })).mustUpdate).toBe(true); // < min 10
    expect((await svc.manifest({ flavor: 'driver', channel: 'stable', versionCode: 10 })).mustUpdate).toBe(true); // 11 mandatory
    expect((await svc.manifest({ flavor: 'driver', channel: 'stable', versionCode: 11 })).mustUpdate).toBe(false);
  });

  it('falls back to the universal APK when the ABI has none', async () => {
    const { svc } = setupManifest(rows);
    const m = await svc.manifest({ flavor: 'driver', channel: 'stable', versionCode: 1, abi: 'armeabi-v7a' });
    expect(m.latest).toMatchObject({ versionCode: 12, abi: 'universal' });
  });

  it('no releases → latest null, supported', async () => {
    const { svc } = setupManifest([]);
    expect(await svc.manifest({ flavor: 'manager', channel: 'stable', versionCode: 1 })).toMatchObject({ latest: null, mustUpdate: false, current: { supported: true } });
  });

  it('with the download proxy the apkUrl points at our API', async () => {
    const { svc } = setupManifest(rows, { UPDATE_DOWNLOAD_PROXY: true });
    const m = await svc.manifest({ flavor: 'driver', channel: 'stable', versionCode: 1 });
    expect(m.latest!.apkUrl).toBe(`https://api.iccms.test/api/v1/app/updates/${m.latest!.id}/download`);
  });

  it('download proxy: off → 404; passes Range through to the asset API', async () => {
    const off = setupManifest(rows);
    await expect(off.svc.download(rows[0].id)).rejects.toMatchObject({ status: 404 });

    const on = setupManifest(rows, { UPDATE_DOWNLOAD_PROXY: true });
    on.github.fetchImpl.mockResolvedValue(new Response('abc', { status: 206, headers: { 'content-range': 'bytes 5-7/8' } }));
    const res = await on.svc.download(rows[0].id, 'bytes=5-');
    expect(res.status).toBe(206);
    const [url, init] = on.github.fetchImpl.mock.calls[0];
    expect(url).toBe('https://api.github.com/repos/o/r/releases/assets/7');
    expect(init.headers).toMatchObject({ Accept: 'application/octet-stream', Range: 'bytes=5-' });

    on.github.fetchImpl.mockResolvedValue(new Response('x', { status: 404 }));
    await expect(on.svc.download(rows[0].id)).rejects.toMatchObject({ status: 502 });
  });

  it('records install reports, reason capped', async () => {
    const { svc, prisma } = setupManifest([]);
    await svc.recordInstall({ deviceId: 'dev-1', flavor: 'driver', fromCode: 12, toCode: 13, status: 'REJECTED_INCOMPATIBLE', reason: 'x'.repeat(900) });
    const data = (prisma.appInstall.create.mock.calls[0] as unknown as [{ data: { reason: string; status: string } }])[0].data;
    expect(data.status).toBe('REJECTED_INCOMPATIBLE');
    expect(data.reason).toHaveLength(500);
  });
});

describe('GitHub webhook signature', () => {
  const raw = Buffer.from('{"action":"published"}');
  const sig = 'sha256=' + createHmac('sha256', 'secret-0123456789').update(raw).digest('hex');
  it('accepts the right HMAC and rejects anything else', () => {
    expect(verifyGithubSignature('secret-0123456789', raw, sig)).toBe(true);
    expect(verifyGithubSignature('other-secret-0123', raw, sig)).toBe(false);
    expect(verifyGithubSignature('secret-0123456789', Buffer.from('{}'), sig)).toBe(false);
    expect(verifyGithubSignature('secret-0123456789', raw, undefined)).toBe(false);
    expect(verifyGithubSignature('secret-0123456789', raw, 'sha256=abc')).toBe(false);
  });
});
