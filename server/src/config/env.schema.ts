import { z } from 'zod';

/**
 * Environment schema (Section 17). Variables needed from M1 are required;
 * the rest stay optional until the milestone that uses them makes them required.
 */
export const envSchema = z
  .object({
    NODE_ENV: z.enum(['development', 'test', 'production']).default('development'),
    PORT: z.coerce.number().int().positive().default(3000),
    APP_BASE_URL: z.string().url().default('http://localhost:3000'),
    CORS_ORIGINS: z.string().default(''),
    LOG_LEVEL: z.enum(['fatal', 'error', 'warn', 'info', 'debug', 'trace']).default('info'),
    DATABASE_URL: z.string().startsWith('postgresql://'),
    MIGRATION_DATABASE_URL: z.string().optional(),
    ML_SERVICE_URL: z.string().url().default('http://localhost:8000'),
    ML_INTERNAL_TOKEN: z.string().min(8),
    SUPABASE_URL: z.string().url(),
    // Defaults to ${SUPABASE_URL}/auth/v1/.well-known/jwks.json
    SUPABASE_JWKS_URL: z.string().url().optional(),
    SUPABASE_SERVICE_ROLE_KEY: z.string().optional(),
    SUPABASE_SEND_SMS_HOOK_SECRET: z.string().optional(),
    TRACE_SIGNING_KEY: z.string().min(32, 'TRACE_SIGNING_KEY must be at least 32 characters'),
    OFFER_TOKEN_SECRET: z.string().optional(),
    AWS_REGION: z.string().default('ap-south-1'),
    S3_BUCKET: z.string().optional(),
    // Dev only: MinIO/localstack endpoint (path-style). Production uses the regional AWS endpoint.
    S3_ENDPOINT: z.string().url().optional(),
    SMS_PROVIDER: z.enum(['console', 'httpsms']).default('console'),
    HTTPSMS_API_URL: z.string().url().optional(),
    HTTPSMS_API_KEY: z.string().optional(),
    HTTPSMS_FROM_NUMBER: z.string().optional(),
    HTTPSMS_WEBHOOK_SECRET: z.string().optional(),
    SMTP_HOST: z.string().optional(),
    SMTP_PORT: z.coerce.number().int().optional(),
    SMTP_USER: z.string().optional(),
    SMTP_PASS: z.string().optional(),
    SMTP_FROM: z.string().optional(),
    // M8 pipeline. Optional in the schema; each client checks its own variable when it starts.
    REDIS_URL: z.string().startsWith('redis').optional(),
    KAFKA_BROKERS: z.string().optional(), // comma-separated host:port
    INFLUX_URL: z.string().url().optional(),
    INFLUX_TOKEN: z.string().optional(),
    INFLUX_ORG: z.string().default('iccms'),
    INFLUX_BUCKET: z.string().default('telemetry'),
    MQTT_URL: z.string().optional(), // mqtt://host:1883 (dev) | mqtts://host:8883
    MQTT_BRIDGE_USERNAME: z.string().optional(),
    MQTT_BRIDGE_PASSWORD: z.string().optional(),
    FIREBASE_CREDENTIALS_JSON: z.string().optional(), // service-account JSON, raw or base64
    // Pipeline tests only: 60 = one config minute lasts one second. Refused in production.
    TELEMETRY_TIME_SCALE: z.coerce.number().positive().max(3600).default(1),
    // Dev: where the tiering job writes archives when S3_BUCKET is not set.
    TIERING_LOCAL_DIR: z.string().optional(),
    // M15 in-app updates (Section 12). Fine-grained, read-only token on the releases repo.
    // (Empty values, as render_env.sh writes before SSM has one, are dropped by loadEnv.)
    GITHUB_TOKEN: z.string().optional(),
    GITHUB_RELEASES_REPO: z
      .string()
      .regex(/^[\w.-]+\/[\w.-]+$/, 'GITHUB_RELEASES_REPO must be owner/name')
      .optional(),
    GITHUB_WEBHOOK_SECRET: z.string().min(16).optional(),
    // true = phones download through GET /app/updates/:id/download (private releases repo)
    UPDATE_DOWNLOAD_PROXY: z
      .enum(['true', 'false'])
      .default('false')
      .transform((v) => v === 'true'),
  })
  .superRefine((env, ctx) => {
    if (
      env.SMS_PROVIDER === 'httpsms' &&
      !(env.HTTPSMS_API_URL && env.HTTPSMS_API_KEY && env.HTTPSMS_FROM_NUMBER)
    ) {
      ctx.addIssue({
        code: 'custom',
        path: ['SMS_PROVIDER'],
        message: 'httpsms needs HTTPSMS_API_URL, HTTPSMS_API_KEY and HTTPSMS_FROM_NUMBER',
      });
    }
    if (env.NODE_ENV === 'production' && env.TELEMETRY_TIME_SCALE !== 1) {
      ctx.addIssue({ code: 'custom', path: ['TELEMETRY_TIME_SCALE'], message: 'time scaling is for pipeline tests only' });
    }
    if (env.UPDATE_DOWNLOAD_PROXY && !(env.GITHUB_TOKEN && env.GITHUB_RELEASES_REPO)) {
      ctx.addIssue({
        code: 'custom',
        path: ['UPDATE_DOWNLOAD_PROXY'],
        message: 'the download proxy needs GITHUB_TOKEN and GITHUB_RELEASES_REPO',
      });
    }
    if (env.NODE_ENV === 'production' && env.SMS_PROVIDER === 'console') {
      ctx.addIssue({
        code: 'custom',
        path: ['SMS_PROVIDER'],
        message: 'console SMS provider is not allowed in production',
      });
    }
  });

export type Env = z.infer<typeof envSchema>;

let cached: Env | undefined;

/** Parses process.env once; exits with a readable list of problems (fail fast). */
export function loadEnv(source: NodeJS.ProcessEnv = process.env): Env {
  if (cached && source === process.env) return cached;
  // `KEY=` lines in .env arrive as "", which would fail .url()/.min(); treat them as unset.
  const cleaned = Object.fromEntries(Object.entries(source).filter(([, v]) => v !== undefined && v.trim() !== ''));
  const parsed = envSchema.safeParse(cleaned);
  if (!parsed.success) {
    const lines = parsed.error.issues.map((i) => `  - ${i.path.join('.')}: ${i.message}`);
    console.error(`Invalid environment configuration:\n${lines.join('\n')}`);
    process.exit(1);
  }
  if (source === process.env) cached = parsed.data;
  return parsed.data;
}
