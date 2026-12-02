import { Controller, HttpCode, Inject, Logger, Post, Req, Res } from '@nestjs/common';
import { ApiExcludeController } from '@nestjs/swagger';
import type { Queue } from 'bullmq';
import type { Response } from 'express';
import { createHmac, timingSafeEqual } from 'node:crypto';
import type { AppRequest } from '../../common/auth/auth-user';
import { Public, SkipDeviceCheck } from '../../common/auth/decorators';
import { AppConfig } from '../../config/config.service';
import { MAINTENANCE_QUEUE } from '../../infra/queue/queues';
import { GITHUB_SYNC_JOB } from './github-sync.service';

/** `X-Hub-Signature-256: sha256=<hex HMAC of the raw body>`, compared in constant time. */
export function verifyGithubSignature(secret: string, raw: Buffer | string, header: string | undefined): boolean {
  if (!header?.startsWith('sha256=')) return false;
  const given = Buffer.from(header.slice(7), 'hex');
  const want = createHmac('sha256', secret).update(raw).digest();
  return given.length === want.length && timingSafeEqual(given, want);
}

/**
 * GitHub `release` webhook (Section 12.2 step 3) on the releases repo. Verified, then the sync is
 * queued for the worker (one job id, so a burst of events runs one sync). The 15-min poll is the
 * backup if a delivery is lost.
 */
@ApiExcludeController()
@Public()
@SkipDeviceCheck()
@Controller('webhooks')
export class GithubWebhookController {
  private readonly logger = new Logger(GithubWebhookController.name);

  constructor(
    private readonly config: AppConfig,
    @Inject(MAINTENANCE_QUEUE) private readonly queue: Queue,
  ) {}

  @Post('github')
  @HttpCode(202)
  async github(@Req() req: AppRequest, @Res() res: Response) {
    const secret = this.config.get('GITHUB_WEBHOOK_SECRET');
    if (!secret) return res.status(503).json({ error: { code: 'NOT_CONFIGURED' } });
    if (!verifyGithubSignature(secret, req.rawBody ?? '', req.headers['x-hub-signature-256'] as string | undefined)) {
      this.logger.warn({ msg: 'github webhook rejected (signature)' });
      return res.status(401).json({ error: { code: 'INVALID_SIGNATURE' } });
    }
    const event = req.headers['x-github-event'];
    if (event === 'ping') return res.status(200).json({ ok: true });
    if (event !== 'release') return res.status(202).json({ ignored: event ?? null });

    const action = (req.body as { action?: string }).action;
    // jobId de-duplicates while one is waiting; removeOnComplete lets the next event queue again
    await this.queue.add(GITHUB_SYNC_JOB, { reason: `webhook:${action}` }, { jobId: `${GITHUB_SYNC_JOB}-webhook`, removeOnComplete: true, removeOnFail: 50 });
    this.logger.log({ msg: 'github release webhook', action });
    return res.status(202).json({ queued: true });
  }
}
