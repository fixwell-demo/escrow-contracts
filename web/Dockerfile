# The front end as a static site behind nginx. Build context: this directory.
#
#   docker build -t escrow-contracts-web web
#   docker run --rm --read-only --tmpfs /tmp --cap-drop ALL \
#     --security-opt no-new-privileges:true \
#     -e RPC_ORIGIN=http://127.0.0.1:8545 -p 127.0.0.1:8080:8080 escrow-contracts-web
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

FROM nginx/nginx-unprivileged:1.31.11-alpine-slim@sha256:41186d0f4620ce732fbd36d2119ddc33df5b8e608cebbda849bf46ffbbfa2eaa

LABEL org.opencontainers.image.title="Fixwell escrow web front end" \
      org.opencontainers.image.description="Static front end for the JobEscrow testnet demo. Fictional company, demo data." \
      org.opencontainers.image.source="https://github.com/fixwell-demo/escrow-contracts" \
      org.opencontainers.image.licenses="MIT"

# The image's own entrypoint renders /etc/nginx/templates/*.template with envsubst at start.
# The output goes under /tmp so that the root file system can be read-only, and only
# RPC_ORIGIN is replaced, so nginx's own $variables stay as written.
ENV NGINX_ENVSUBST_OUTPUT_DIR=/tmp/nginx \
    NGINX_ENVSUBST_FILTER='^RPC_ORIGIN$'

# The stock site is not used: nginx.conf includes the rendered template only.
RUN rm /etc/nginx/conf.d/default.conf

COPY nginx/nginx.conf /etc/nginx/nginx.conf
COPY nginx/site.conf.template /etc/nginx/templates/site.conf.template
COPY --chmod=0755 nginx/05-check-rpc-origin.sh /docker-entrypoint.d/05-check-rpc-origin.sh
COPY --from=build /app/dist /srv/www
# The default: no deployment. Mount a file here (read-only) to point the page at one.
COPY public/config.json /config/config.json

# The base image already runs as uid 101 (nginx) and listens on 8080; stated here so that it
# does not depend on the base.
USER 101
EXPOSE 8080

# Read-only root file system: mount a tmpfs on /tmp, the only place written to (the rendered
# site configuration, the pid file and nginx's temporary files).
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --start-interval=1s --retries=3 \
    CMD wget -q -O /dev/null http://127.0.0.1:8080/config.json || exit 1
