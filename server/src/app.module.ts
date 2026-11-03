import { Module } from '@nestjs/common';
import { CatalogRelay } from './catalog-relay';
import { HealthController } from './health.controller';

@Module({
  providers: [CatalogRelay],
  controllers: [HealthController],
})
export class AppModule {}
