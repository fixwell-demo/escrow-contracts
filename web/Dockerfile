# The front end as a static site behind nginx. Build context: this directory.
#
#   docker build -t escrow-contracts web
#   docker run --rm --read-only --tmpfs /tmp --cap-drop ALL \
#     --security-opt no-new-privileges:true -p 127.0.0.1:8080:8080 escrow-contracts
#
# Run like that it shows the "not connected to a deployment yet" screen. The deployment it
# shows comes from the environment (CHAIN_ID, RPC_URL and the others listed in
# nginx/05-runtime-config.sh), or from a config.json in a volume mounted at /config.
#
# The ABI modules in src/abi/ are committed, so the build needs no Foundry.

FROM node:22.24.0-bookworm-slim@sha256:c88745c2d38bc82ba20d2bdfdb18423b1d2b8968dbcfc6dbae140044ed14b31e AS build
WORKDIR /app
COPY package.json package-lock.json ./
# No dependency needs an install script on Linux.
RUN npm ci --ignore-scripts --no-audit --no-fund
COPY . .
# config.json is served from /config (see below), not from the site root.
RUN npm run build && rm dist/config.json

FROM nginx/nginx-unprivileged:1.30.9-alpine-slim@sha256:68069c02fe0c6c463c156022a2f082488504adef547c2423e94e01e1d92646fd

LABEL org.opencontainers.image.title="Fixwell escrow web front end" \
      org.opencontainers.image.description="Static front end for the JobEscrow testnet demo. Fictional company, demo data." \
      org.opencontainers.image.source="https://github.com/fixwell-demo/escrow-contracts" \
      org.opencontainers.image.licenses="MIT"

# The stock site is not used: nginx.conf includes the site that 05-runtime-config.sh writes.
RUN rm /etc/nginx/conf.d/default.conf

COPY nginx/nginx.conf /etc/nginx/nginx.conf
# Not under /etc/nginx/templates: the image's own template step is not used.
COPY nginx/site.conf.template /etc/nginx/site.conf.template
# The image's entrypoint runs the scripts in this directory in name order before nginx.
COPY --chmod=0755 nginx/05-runtime-config.sh /docker-entrypoint.d/05-runtime-config.sh
COPY --from=build /app/dist /srv/www
# The default: no deployment. Served when no deployment variable is set; a volume mounted
# at /config (read-only) puts another file in its place.
COPY public/config.json /config/config.json

# The base image already runs as uid 101 (nginx) and listens on 8080; stated here so that it
# does not depend on the base.
USER 101
EXPOSE 8080

# Read-only root file system: mount a tmpfs on /tmp, the only place written to (the site
# configuration and config.json written at start, the pid file and nginx's temporary files).
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --start-interval=1s --retries=3 \
    CMD wget -q -O /dev/null http://127.0.0.1:8080/config.json || exit 1
