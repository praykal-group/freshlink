import type { AppFlavor, ReleaseChannel } from '@prisma/client';
import { z } from 'zod';

/**
 * Release metadata (Section 12.2) carried in a GitHub Release body as an HTML comment:
 *   <!-- iccms-release {"flavor":"driver","versionName":"1.3.0","versionCode":13,...} -->
 * One release carries one APK per ABI (D-146), listed in `assets`. The older single-APK form
 * (top-level `sha256` + `sizeBytes`, asset `iccms-<flavor>-<ver>-<code>.apk`) is read as one
 * "universal" asset (D-171).
 */
export const APPLICATION_IDS: Record<Exclude<AppFlavor, 'web'>, string> = {
  driver: 'in.iccms.driver',
  operator: 'in.iccms.operator',
  manager: 'in.iccms.manager',
};
export const ABIS = ['arm64-v8a', 'armeabi-v7a', 'universal'] as const;
export type Abi = (typeof ABIS)[number];

const hex64 = z.string().regex(/^[0-9a-f]{64}$/i).transform((s) => s.toLowerCase());
/** apksigner prints the digest as plain hex; keytool style uses colons. Stored as lower-case hex. */
const certHex = z
  .string()
  .transform((s) => s.replace(/:/g, '').toLowerCase())
  .pipe(z.string().regex(/^[0-9a-f]{64}$/, 'signingCertSha256 must be a SHA-256 digest'));

const assetSchema = z.object({
  abi: z.enum(ABIS),
  name: z.string().regex(/^[\w.-]+\.apk$/),
  sha256: hex64,
  sizeBytes: z.number().int().positive(),
});

const metaSchema = z
  .object({
    flavor: z.enum(['driver', 'operator', 'manager']),
    versionName: z.string().regex(/^\d+\.\d+\.\d+$/),
    versionCode: z.number().int().positive(),
    minSupportedVersionCode: z.number().int().positive(),
    mandatory: z.boolean().default(false),
    channel: z.enum(['stable', 'beta']).default('stable'),
    signingCertSha256: certHex,
    applicationId: z.string(),
    assets: z.array(assetSchema).min(1).optional(),
    sha256: hex64.optional(),
    sizeBytes: z.number().int().positive().optional(),
  })
  .superRefine((m, ctx) => {
    if (m.minSupportedVersionCode > m.versionCode) {
      ctx.addIssue({ code: 'custom', path: ['minSupportedVersionCode'], message: 'cannot be above versionCode' });
    }
    if (m.applicationId !== APPLICATION_IDS[m.flavor]) {
      ctx.addIssue({ code: 'custom', path: ['applicationId'], message: `${m.flavor} must be ${APPLICATION_IDS[m.flavor]}` });
    }
    if (!m.assets && !(m.sha256 && m.sizeBytes)) {
      ctx.addIssue({ code: 'custom', path: ['assets'], message: 'assets[] or sha256 + sizeBytes is required' });
    }
    const abis = (m.assets ?? []).map((a) => a.abi);
    if (new Set(abis).size !== abis.length) ctx.addIssue({ code: 'custom', path: ['assets'], message: 'one asset per ABI' });
  });

export interface ReleaseAsset {
  abi: Abi;
  name: string;
  sha256: string;
  sizeBytes: number;
}

export interface ReleaseMetadata {
  flavor: Exclude<AppFlavor, 'web'>;
  versionName: string;
  versionCode: number;
  minSupportedVersionCode: number;
  mandatory: boolean;
  channel: ReleaseChannel;
  signingCertSha256: string;
  applicationId: string;
  assets: ReleaseAsset[];
}

export interface ReleaseNotes {
  features: string[];
  improvements: string[];
  fixes: string[];
  /** The body without the metadata comment. */
  notesMd: string;
}

export class ReleaseMetadataError extends Error {}

const COMMENT = /<!--\s*iccms-release\s+(\{[\s\S]*?\})\s*-->/;

export function parseReleaseMetadata(body: string | null | undefined): ReleaseMetadata {
  const m = COMMENT.exec(body ?? '');
  if (!m) throw new ReleaseMetadataError('no iccms-release comment');
  let json: unknown;
  try {
    json = JSON.parse(m[1]);
  } catch {
    throw new ReleaseMetadataError('iccms-release comment is not valid JSON');
  }
  const r = metaSchema.safeParse(json);
  if (!r.success) {
    throw new ReleaseMetadataError(r.error.issues.map((i) => `${i.path.join('.') || 'metadata'}: ${i.message}`).join('; '));
  }
  const { assets, sha256, sizeBytes, ...rest } = r.data;
  return {
    ...rest,
    assets: assets ?? [{ abi: 'universal', name: `iccms-${rest.flavor}-${rest.versionName}-${rest.versionCode}.apk`, sha256: sha256!, sizeBytes: sizeBytes! }],
  };
}

const SECTIONS: Record<string, keyof Omit<ReleaseNotes, 'notesMd'>> = {
  'new features': 'features',
  features: 'features',
  improvements: 'improvements',
  'bug fixes': 'fixes',
  fixes: 'fixes',
};

/** Splits the notes template (`### New features`, `### Improvements`, `### Bug fixes`) into lists. */
export function parseReleaseNotes(body: string | null | undefined): ReleaseNotes {
  const notesMd = (body ?? '').replace(COMMENT, '').replace(/\r\n/g, '\n').trim();
  const out: ReleaseNotes = { features: [], improvements: [], fixes: [], notesMd };
  let current: keyof Omit<ReleaseNotes, 'notesMd'> | undefined;
  for (const line of notesMd.split('\n')) {
    const heading = /^#{2,4}\s+(.+?)\s*$/.exec(line);
    if (heading) {
      current = SECTIONS[heading[1].toLowerCase()];
      continue;
    }
    const item = /^\s*[-*]\s+(.+?)\s*$/.exec(line);
    // template placeholders ("- …") are not shown
    if (current && item && !/^(…|\.\.\.|_?none_?)$/i.test(item[1])) out[current].push(item[1]);
  }
  return out;
}
