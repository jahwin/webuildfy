import 'reflect-metadata';
import { NestFactory } from '@nestjs/core';
import { CatalogRelay } from './catalog-relay';
import { AppModule } from './app.module';

async function bootstrap(): Promise<void> {
  const port = Number(process.env.PORT ?? 3000);
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error('PORT must be an integer between 1 and 65535.');
  }

  const app = await NestFactory.create(AppModule);
  app.enableShutdownHooks();
  app.get(CatalogRelay).attach(app.getHttpServer());
  await app.listen(port, process.env.HOST ?? '127.0.0.1');
  console.log(`Server is running on port ${port}`);
}

void bootstrap().catch((error: unknown) => {
  console.error(error);
  process.exitCode = 1;
});
