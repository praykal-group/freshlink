import { Module } from '@nestjs/common';
import { AppUpdatesController } from './app-updates.controller';
import { AppUpdatesService } from './app-updates.service';
import { GithubSyncService } from './github-sync.service';
import { GithubWebhookController } from './github-webhook.controller';

/** Section 12: GitHub Releases → app_releases, the update manifest, install reports, download proxy. */
@Module({
  controllers: [AppUpdatesController, GithubWebhookController],
  providers: [AppUpdatesService, GithubSyncService],
  exports: [GithubSyncService],
})
export class AppUpdatesModule {}

/** Worker process: only the sync (the maintenance job runs it). */
@Module({ providers: [GithubSyncService], exports: [GithubSyncService] })
export class AppUpdatesCoreModule {}
