-- AlterEnum
ALTER TYPE "InstallStatus" ADD VALUE 'REJECTED_INCOMPATIBLE';

-- DropIndex
DROP INDEX "app_releases_flavor_channel_version_code_key";

-- DropIndex
DROP INDEX "app_releases_github_release_id_key";

-- AlterTable
ALTER TABLE "app_installs" ADD COLUMN     "abi" TEXT,
ADD COLUMN     "reason" TEXT;

-- AlterTable
ALTER TABLE "app_releases" ADD COLUMN     "abi" TEXT NOT NULL DEFAULT 'universal',
ADD COLUMN     "github_asset_id" BIGINT;

-- CreateIndex
CREATE UNIQUE INDEX "app_releases_flavor_channel_version_code_abi_key" ON "app_releases"("flavor", "channel", "version_code", "abi");

-- CreateIndex
CREATE UNIQUE INDEX "app_releases_github_release_id_abi_key" ON "app_releases"("github_release_id", "abi");

