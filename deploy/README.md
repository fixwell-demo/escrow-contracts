# Deploying the front end

Status: **not deployed.** Nothing here has run on a server. The contracts are not on
Sepolia yet either, so there is no deployment for the page to show.

`compose.yml` in this directory runs the published image
`ghcr.io/fixwell-demo/escrow-contracts-web` as one container behind a reverse proxy, for
`chain.fixwelldemo.com`. Testnet only.

## What the server needs

- Docker with Compose, and the external Docker network `edge`.
- The reverse proxy (Traefik) on that network, with an entry point `websecure` and a
  certificate that covers `chain.fixwelldemo.com`. It terminates TLS and adds
  `Strict-Transport-Security`, the no-index header, its security headers and the rate
  limit to every route. The Compose file lists none of these.
- A DNS record for `chain.fixwelldemo.com`.
- Read access to the image. CI pushes it on every push to `main`. A new package on GitHub
  is private until it is made public.
- Two files in `/opt/fixwell/escrow-contracts/`:

  | File | Mode | Content |
  |---|---|---|
  | `.env` | root, 600 | `RPC_ORIGIN` and `IMAGE_TAG` |
  | `config.json` | 644 | what the page shows, made from `config.example.json` |

`config.json` is fetched by every visitor's browser, so nothing in it is secret.
**`rpcUrl` is public.** It must be an endpoint that needs no key, or one whose key is
restricted at the provider to requests from `https://chain.fixwelldemo.com`. Never a URL
that carries an unrestricted key. `https://rpc.example.org` in the example is a
placeholder.

`RPC_ORIGIN` is the origin of that `rpcUrl`: scheme, host and port, with no path, such as
`https://rpc.example.org`. It goes into the page's `Content-Security-Policy`, and the
container refuses to start with anything that is not a bare origin. `IMAGE_TAG` is the
commit SHA of the image to run, or `latest`.

## Steps

1. Deploy the contracts to Sepolia (`make deploy-sepolia`, see the root `README.md`).
2. Copy `config.example.json` to `config.json`. Set `escrow` and `token` to the addresses
   in `deployments/11155111.json`, `deployBlock` to its `blockNumber`, and `rpcUrl` to the
   endpoint. Until `escrow` and `token` are set the page shows its "not connected to a
   deployment yet" screen.
3. Put `config.json`, `.env` and `compose.yml` in `/opt/fixwell/escrow-contracts/` on the
   server.
4. Start it from that directory, where Compose reads `.env` by itself:

   ```sh
   docker compose pull
   docker compose up -d --wait
   ```

   `--wait` returns when the image's health check passes. The check fetches
   `/config.json`, so it fails when the file is missing.
5. Check the page and its headers:

   ```sh
   curl -sI https://chain.fixwelldemo.com/
   curl -s https://chain.fixwelldemo.com/config.json
   ```

After a change to `config.json` or `.env`, run `docker compose up -d --force-recreate`:
the container reads `RPC_ORIGIN` when it starts, and a file that was replaced is only
picked up by a new container.

## Not verified

- The Compose file is checked with `docker compose config` in CI, and the image with
  `web/scripts/smoke-image.sh`. The container has not run behind the proxy.
- The image sets `Referrer-Policy` and `Permissions-Policy`. The proxy sets its own
  values for both on every route, and those are expected to be the ones a visitor gets.
