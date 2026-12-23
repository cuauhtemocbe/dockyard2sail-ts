# ---------- Builder ----------
FROM node:26.15.0-alpine3.24@sha256:5ad993aa6dbdfde1ee44f2e9d3cfba127e9985815965d4269b7ade77b54a8392 AS builder

RUN apk add --no-cache git
ENV PNPM_HOME="/root/.local/share/pnpm"
ENV PATH="$PNPM_HOME:$PATH"
# corepack is no longer bundled with the Node image as of node:26 — install
# pnpm directly via npm instead (works identically on every Node line).
RUN npm install -g pnpm@9.0.0

WORKDIR /app

COPY package.json pnpm-lock.yaml ./
RUN pnpm install --frozen-lockfile

COPY . .
RUN pnpm run typecheck && pnpm run build

# ---------- Production ----------
# Pinned by digest for byte-for-byte reproducible builds. Same single chain as the
# builder stage above and Dockerfile.dev — no pinning asymmetry between dev and
# production. Refresh the chain (and replace it in all three FROM lines) with:
#   docker pull node:<tag> && docker inspect --format='{{index .RepoDigests 0}}' node:<tag>
# Dependabot (.github/dependabot.yml, docker ecosystem) keeps it from going stale automatically.
FROM node:26.15.0-alpine3.24@sha256:5ad993aa6dbdfde1ee44f2e9d3cfba127e9985815965d4269b7ade77b54a8392 AS production

# CVE-2026-124709: the pinned base ships libcrypto3/libssl3 3.5.9-r0, fixed in
# 3.5.9-r2. Remove this line once the pinned base digest includes the fix.
RUN apk upgrade --no-cache libcrypto3 libssl3

# CVE-2026-140044 (busybox, busybox-binsh, ssl_client) and CVE-2026-38754
# (busybox, heap-overflow DoS): the pinned base ships busybox 1.37.0-r31, fixed
# in 1.37.0-r32 and 1.37.0-r33 respectively. Remove this line once the pinned
# base digest includes the fix.
RUN apk upgrade --no-cache busybox busybox-binsh ssl_client
RUN apk add --no-cache curl
ENV NODE_ENV=production
ENV PNPM_HOME="/home/nodeuser/.local/share/pnpm"
ENV PATH="$PNPM_HOME/bin:$PNPM_HOME:$PATH"
ENV PORT=8080

# corepack is no longer bundled with the Node image as of node:26 — install
# pnpm directly via npm instead (works identically on every Node line).
# Pinned well ahead of the builder stage's pnpm@9.0.0 (which tracks
# packageManager for lockfile-resolution parity): this pnpm only ever runs
# `pnpm add -g serve` and is discarded before the image ships, so it's pinned
# purely to whatever version has zero known HIGH/CRITICAL CVEs in itself and
# its bundled deps (tar, glob, minimatch, cross-spawn, ...) — verify with
# `trivy image` after bumping (issue #56).
RUN npm install -g pnpm@11.21.0

# Create user without privileges
RUN adduser -D -u 10001 nodeuser

WORKDIR /app

# Copy built application
COPY --from=builder --chown=nodeuser:nodeuser /app/dist ./dist

# Install a simple HTTP server
RUN pnpm add -g serve

# Remove npm/npx and the throwaway pnpm — the base image bundles npm, and pnpm
# was only needed to install `serve` above (a standalone binary under
# PNPM_HOME that shells out to neither). Both carry their own vendored deps
# (undici, tar, ...) that Trivy flags, so drop them instead of shipping them.
RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx \
    /usr/local/lib/node_modules/pnpm /usr/local/bin/pnpm /usr/local/bin/pnpx

USER nodeuser

EXPOSE 8080

# Health check
# Explicit `sh -c "..."` (not a plain executable array) so ${PORT:-8080} is
# expanded by the shell at container start — a plain exec-form array
# (e.g. ["curl", "-f", "http://localhost:8080/"]) never goes through a shell,
# so $PORT substitution silently never happens there. See CMD below for the
# same reasoning.
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD ["sh", "-c", "curl -f http://localhost:${PORT:-8080}/ || exit 1"]

# Explicit `sh -c "..."` so ${PORT:-8080} expands at container start, honoring
# PORT when the platform injects one (e.g. cloud hosts assigning a dynamic
# port) and falling back to 8080 when it's unset — matches ENV PORT=8080
# above. The previous plain exec-form array (`["serve", "-s", "dist", "-l",
# "8080"]`) never went through a shell, so `$PORT` substitution never happened
# even with ENV PORT=8080 set.
CMD ["sh", "-c", "serve -s dist -l ${PORT:-8080}"]
