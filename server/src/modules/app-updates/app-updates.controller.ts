import { Body, Controller, Get, Headers, HttpCode, Param, ParseUUIDPipe, Post, Query, Res } from '@nestjs/common';
import { ApiPropertyOptional, ApiTags } from '@nestjs/swagger';
import { InstallStatus, ReleaseChannel } from '@prisma/client';
import { Type } from 'class-transformer';
import { IsEnum, IsIn, IsInt, IsOptional, IsString, Matches, MaxLength, Min } from 'class-validator';
import type { Response } from 'express';
import { Readable } from 'node:stream';
import { Public, SkipDeviceCheck } from '../../common/auth/decorators';
import { ABIS } from './release-metadata';
import { AppUpdatesService } from './app-updates.service';

const FLAVORS = ['driver', 'operator', 'manager'] as const;

class UpdatesQueryDto {
  @IsIn(FLAVORS) flavor!: (typeof FLAVORS)[number];
  @ApiPropertyOptional({ enum: ReleaseChannel }) @IsOptional() @IsEnum(ReleaseChannel) channel: ReleaseChannel = 'stable';
  @Type(() => Number) @IsInt() @Min(0) versionCode!: number;
  @ApiPropertyOptional({ enum: ABIS }) @IsOptional() @IsIn(ABIS) abi?: string;
}

class InstalledDto {
  @IsString() @Matches(/^[\w.:-]{4,100}$/) deviceId!: string;
  @IsIn(FLAVORS) flavor!: (typeof FLAVORS)[number];
  @IsInt() @Min(0) fromCode!: number;
  @IsInt() @Min(1) toCode!: number;
  @IsEnum(InstallStatus) status!: InstallStatus;
  @IsOptional() @IsIn(ABIS) abi?: string;
  @IsOptional() @IsString() @MaxLength(500) reason?: string;
}

/**
 * Section 12.3. Public: the app checks on splash, before login, and an outdated app must still be
 * able to update (these paths are exempt from the 426 gate).
 */
@ApiTags('app-updates')
@Public()
@SkipDeviceCheck()
@Controller('app/updates')
export class AppUpdatesController {
  constructor(private readonly updates: AppUpdatesService) {}

  @Get()
  manifest(@Query() q: UpdatesQueryDto) {
    return this.updates.manifest(q);
  }

  @Post('installed')
  @HttpCode(201)
  installed(@Body() dto: InstalledDto) {
    return this.updates.recordInstall(dto);
  }

  /** Only with UPDATE_DOWNLOAD_PROXY=true (private releases repo). Supports Range (resume). */
  @Get(':id/download')
  async download(@Param('id', ParseUUIDPipe) id: string, @Headers('range') range: string | undefined, @Res() res: Response) {
    const up = await this.updates.download(id, range);
    res.status(up.status);
    for (const h of ['content-type', 'content-length', 'content-range', 'accept-ranges', 'etag', 'last-modified']) {
      const v = up.headers.get(h);
      if (v) res.setHeader(h, v);
    }
    if (!up.body) return res.end();
    Readable.fromWeb(up.body as import('node:stream/web').ReadableStream).pipe(res);
  }
}
