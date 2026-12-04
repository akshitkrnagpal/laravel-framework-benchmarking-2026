# AdonisJS 7 API starter + Kysely, production build (`node ace build`), one Node process.
FROM node:26 AS deps
WORKDIR /app
COPY build/package.json build/package-lock.json ./
RUN npm ci --omit=dev

FROM node:26-slim
WORKDIR /app
COPY build/ .
COPY --from=deps /app/node_modules ./node_modules
ENV NODE_ENV=production
EXPOSE 8000
CMD ["node", "bin/server.js"]
