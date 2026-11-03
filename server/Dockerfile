# Built from the pinned pnpm lockfile and started with Bun.
# HOST is 0.0.0.0 so a published container port is reachable.

FROM oven/bun:1 AS build
USER root
WORKDIR /app

COPY package.json pnpm-lock.yaml ./
RUN bunx pnpm@11.28.5 install --frozen-lockfile

COPY nest-cli.json tsconfig.json ./
COPY src ./src
RUN bun ./node_modules/typescript/bin/tsc -p tsconfig.json

FROM oven/bun:1
USER root
WORKDIR /app

ENV NODE_ENV=production \
    HOST=0.0.0.0 \
    PORT=3000

COPY package.json pnpm-lock.yaml ./
RUN bunx pnpm@11.28.5 install --frozen-lockfile --prod \
    && rm -rf /root/.local/share/pnpm /root/.cache /tmp/*

COPY --from=build /app/dist ./dist
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl \
    && rm -rf /var/lib/apt/lists/* \
    && chown -R bun:bun /app

USER bun
EXPOSE 3000

CMD ["bun", "dist/main.js"]
