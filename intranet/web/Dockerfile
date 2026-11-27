# Build en deux etapes : l'image finale ne contient ni sources, ni outils de build, ni secrets.
FROM oven/bun:1.2 AS build
WORKDIR /src
COPY package.json bun.lock* ./
RUN bun install --frozen-lockfile
COPY . .
# Variables PUBLIQUES uniquement (URL et cle anon). Jamais de cle privee ici.
ARG VITE_SUPABASE_URL
ARG VITE_SUPABASE_PUBLISHABLE_KEY
ARG VITE_SUPABASE_PROJECT_ID
ENV NITRO_PRESET=node-server
RUN bun run build

FROM node:22-alpine
ENV NODE_ENV=production
WORKDIR /app
COPY --from=build --chown=node:node /src/.output ./.output
USER node
EXPOSE 3001
HEALTHCHECK --interval=30s --timeout=5s --retries=3 CMD wget -q --spider http://127.0.0.1:3001/ || exit 1
CMD ["node", ".output/server/index.mjs"]
