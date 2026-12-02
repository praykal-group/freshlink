import { loadEnv } from './env.schema';

const base = {
  DATABASE_URL: 'postgresql://u:p@localhost:5432/db',
  ML_INTERNAL_TOKEN: 'dev-internal-token',
  SUPABASE_URL: 'https://abc.supabase.co',
  TRACE_SIGNING_KEY: 'x'.repeat(32),
};

describe('loadEnv', () => {
  it('treats empty KEY= lines as unset (copied .env.example boots)', () => {
    const env = loadEnv({ ...base, S3_ENDPOINT: '', S3_BUCKET: '', SUPABASE_JWKS_URL: '  ' });
    expect(env.S3_ENDPOINT).toBeUndefined();
    expect(env.S3_BUCKET).toBeUndefined();
    expect(env.SUPABASE_JWKS_URL).toBeUndefined();
  });

  it('fails fast on a short trace key', () => {
    const exit = jest.spyOn(process, 'exit').mockImplementation((() => {
      throw new Error('exit');
    }) as never);
    const err = jest.spyOn(console, 'error').mockImplementation(() => undefined);
    expect(() => loadEnv({ ...base, TRACE_SIGNING_KEY: 'short' })).toThrow('exit');
    expect(err.mock.calls[0][0]).toContain('TRACE_SIGNING_KEY');
    exit.mockRestore();
    err.mockRestore();
  });

  it('M15 update settings: empty = off; the proxy needs a token and a repo', () => {
    const env = loadEnv({ ...base, GITHUB_TOKEN: '', GITHUB_RELEASES_REPO: '', GITHUB_WEBHOOK_SECRET: '', UPDATE_DOWNLOAD_PROXY: '' });
    expect(env.GITHUB_RELEASES_REPO).toBeUndefined();
    expect(env.UPDATE_DOWNLOAD_PROXY).toBe(false);
    expect(loadEnv({ ...base, GITHUB_TOKEN: 't', GITHUB_RELEASES_REPO: 'org/releases', UPDATE_DOWNLOAD_PROXY: 'true' }).UPDATE_DOWNLOAD_PROXY).toBe(true);
    const exit = jest.spyOn(process, 'exit').mockImplementation((() => {
      throw new Error('exit');
    }) as never);
    const err = jest.spyOn(console, 'error').mockImplementation(() => undefined);
    expect(() => loadEnv({ ...base, UPDATE_DOWNLOAD_PROXY: 'true' })).toThrow('exit');
    expect(() => loadEnv({ ...base, GITHUB_RELEASES_REPO: 'not-a-repo' })).toThrow('exit');
    exit.mockRestore();
    err.mockRestore();
  });
});
