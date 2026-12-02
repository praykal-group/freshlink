# I-CCMS backend image (Section 17.5): one image, two commands — `api` (node dist/main.js) and
# `worker` (node dist/worker.js). The `migrate` target adds the Prisma CLI for
# `prisma migrate deploy`; the runtime image has production dependencies only and runs as `node`.

FROM node:24-bookworm-slim AS build
# openssl: Prisma's query engine
RUN apt-get update && apt-get install -y --no-install-recommends openssl ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /srv
COPY package.json package-lock.json ./
COPY prisma ./prisma
RUN npm ci
COPY tsconfig.json tsconfig.build.json ./
COPY src ./src
RUN npm run build

# Migrations (deploy.sh step 5): full dependencies, the schema and the migrations.
FROM build AS migrate
USER node
CMD ["npx", "prisma", "migrate", "deploy"]

FROM node:24-bookworm-slim AS runtime
RUN apt-get update && apt-get install -y --no-install-recommends openssl ca-certificates && rm -rf /var/lib/apt/lists/*
ENV NODE_ENV=production
WORKDIR /srv
COPY package.json package-lock.json ./
# --ignore-scripts: `postinstall` runs `prisma generate`, which needs the dev-only CLI; the
# generated client is copied from the build stage instead.
RUN npm ci --omit=dev --ignore-scripts && npm cache clean --force
COPY --from=build /srv/node_modules/.prisma ./node_modules/.prisma
COPY --from=build /srv/dist ./dist
COPY prisma ./prisma
COPY views ./views
USER node
EXPOSE 3000
CMD ["node", "dist/main.js"]
