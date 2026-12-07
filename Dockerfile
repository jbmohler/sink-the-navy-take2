# ---------- Stage 1: Zig toolchain ----------
FROM alpine:3.21 AS zig
ARG ZIG_VERSION=0.15.2
RUN apk add --no-cache curl xz \
 && curl -sSfL "https://ziglang.org/download/${ZIG_VERSION}/zig-x86_64-linux-${ZIG_VERSION}.tar.xz" \
    | tar xJ -C /opt \
 && ln -s /opt/zig-x86_64-linux-${ZIG_VERSION}/zig /usr/local/bin/zig
WORKDIR /src

# ---------- Stage 2: backend build ----------
FROM zig AS server-build
COPY server/ /src/server/
WORKDIR /src/server
RUN zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl

# ---------- Stage 3: frontend build ----------
FROM node:22-alpine AS client-build
WORKDIR /src/client
COPY client/package.json client/package-lock.json* ./
RUN npm ci --no-audit --no-fund
COPY client/ ./
RUN npm run build

# ---------- Stage 4: runtime ----------
FROM alpine:3.21
RUN adduser -D -H app && mkdir -p /data/games && chown -R app /data
COPY --from=server-build /src/server/zig-out/bin/sink-the-navy /app/sink-the-navy
COPY --from=client-build /src/client/dist /app/public
USER app
VOLUME /data
EXPOSE 8080
ENV PORT=8080 DATA_DIR=/data PUBLIC_DIR=/app/public
CMD ["/app/sink-the-navy"]
