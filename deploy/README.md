# Deploying the front end

`compose.yml` in this directory runs the published image
`ghcr.io/fixwell-demo/escrow-contracts` on the Fixwell server as the project
`escrow-contracts`, behind the server's reverse proxy, for `chain.fixwelldemo.com`.
Testnet only.

The server's side is described in
[`docs/deploying-a-project.md`](https://github.com/fixwell-demo/infra/blob/main/docs/deploying-a-project.md)
of the infra repository: the network `edge`, the proxy with TLS, the headers and the rate
limit it adds to every route, and the policy a Compose file must pass.

## Status

Configured, and worded here so that it stays true whatever the last deploy did:

- The `deploy` job in `.github/workflows/ci.yml` deploys every commit on `main`. Whether
  the last one succeeded is shown by that job, and by `sh deploy/check-live.sh`.
- No deployment variable is set on the server until someone fills in its `.env`, so a
  first deploy shows the page's "not connected to a deployment yet" screen.
- The contracts are not on Sepolia yet (there is no `deployments/11155111.json`), so there
  is nothing for the page to show there.

## How a deploy happens

On a push to `main`, and on a manual run of the workflow on `main`, after the other jobs
pass:

1. The `build` job builds the image, runs `web/scripts/smoke-image.sh` on it and pushes it
   to `ghcr.io/fixwell-demo/escrow-contracts`, tagged with the commit SHA and `latest`.
2. The `deploy` job sends `deploy/compose.yml` and the commit SHA to the server over SSH.
   Its key can do only that. The server checks the file against its policy, pulls the
   image with that SHA as its tag, starts it and waits for the health check. If the file is
   refused, the pull fails or the container does not become healthy, the job fails and the
   server puts the previous version back (a failed first deploy is removed).
3. The same job runs `deploy/check-live.sh`, which fetches the page and `config.json`
   through the proxy and checks the status codes and headers.

The job uses three repository secrets: `DEPLOY_SSH_KEY`, `DEPLOY_HOST` and
`DEPLOY_KNOWN_HOSTS`. The host key is pinned, and the job runs in the `production`
environment.

**The image must be public.** The server pulls without credentials. A package that CI
pushes for the first time is private until its visibility is changed, under the
organisation's packages on GitHub. Until then the deploy fails at the pull.

## What the server needs in `/opt/fixwell/escrow-contracts/.env`

The server creates the file empty (root, mode 600). The container reads it when it starts,
so a change takes effect at the next deploy.

**For a first deploy: nothing.** With the file empty the page shows its "not connected to
a deployment yet" screen and may connect to its own origin only.

**Once the contracts are on Sepolia**, fill in these from `deployments/11155111.json`
(`.env.example` in this directory has the names):

| Variable | Value |
|---|---|
| `CHAIN_ID` | `11155111` |
| `RPC_URL` | The http or https URL of a Sepolia JSON-RPC endpoint that needs no key |
| `ESCROW_ADDRESS` | `escrow` in the record |
| `TOKEN_ADDRESS` | `token` in the record |
| `DEPLOY_BLOCK` | `blockNumber` in the record |

`CHAIN_ID` and `RPC_URL` alone are accepted too: the page then still shows the
not-connected screen, as it does until both addresses are set.

Optional:

| Variable | Default | Value |
|---|---|---|
| `CHAIN_NAME` | `Sepolia` | Name shown on the page. Letters, digits and `. _ -` only, at most 32 |
| `EXPLORER_URL` | `https://sepolia.etherscan.io` | Block explorer base URL |
| `RPC_ORIGIN` | the origin of `RPC_URL` | The origin the page may connect to. No need to set it: when set it must be the origin of `RPC_URL` |

Nothing in this file is a secret, because the page hands all of it to every visitor's
browser. **`RPC_URL` is public.** Use an endpoint that needs no key, or one whose key the
provider restricts to requests from `https://chain.fixwelldemo.com`. It is not the
`RPC_URL` of the repository's own `.env`, which carries the provider key used for
deploying the contracts: never copy that one here.

Write each line as `NAME=value` with no quotes. A line left empty counts as unset. The
container refuses to start when a value is invalid or the set is inconsistent (one address
without the other, a value without `CHAIN_ID`, an `RPC_ORIGIN` that is not the origin of
`RPC_URL`). Its message names the variable and does not show the value. The root
`README.md` lists the rules for each value under "Image".

On the server a refused value makes the deploy job fail with "the new version did not
become healthy". The server then puts the previous version back, so the container that
printed the message is gone. To read the message, and to check a file before a deploy, run
the image with the file on any machine with Docker:

```sh
docker run --rm --read-only --tmpfs /tmp --env-file .env \
  ghcr.io/fixwell-demo/escrow-contracts:latest nginx -t
```

It prints a `runtime-config: ERROR:` line that names the variable, or nginx's
`test is successful`.

## Checking the Compose file against the server's policy

```sh
make deploy-check
```

This downloads the server's deploy script from the infra repository and runs its check on
`deploy/compose.yml` for this project and host. It needs curl, bash, jq and Docker Compose
5 or later, and prints `ok: the Compose file is accepted` or one `refused:` line per rule
that the file breaks. With a checkout of the infra repository the same check is:

```sh
bash ansible/roles/deploy/files/fixwell-deploy --check escrow-contracts chain.fixwelldemo.com \
  < ../escrow-contracts/deploy/compose.yml
```

What the policy means for this file: one service, named after the project; no published
port; no bind mount, so the configuration comes from the environment and not from a file
on the server; Traefik labels for this project's router, service and host only; none of
the proxy's own middlewares listed.

CI's `web` job only checks that Compose can read the file. The policy is applied by the
server at every deploy.

## Checking the live page

```sh
sh deploy/check-live.sh
```

It reads public URLs only and needs curl and jq. It passes when `/config.json` and `/`
answer 200, `config.json` is a configuration of the page (for a deployment, or the
not-deployed one), the page carries its own `Content-Security-Policy`, which names the RPC
origin when there is a deployment, and both responses carry `X-Robots-Tag` with `noindex`.
Another base URL can be given as the first argument.

## Not verified

- The image is checked by `web/scripts/smoke-image.sh`, and the Compose file by the
  server's policy check and by a run behind the infra repository's local proxy
  (`traefik/compose.local.yml`) on a laptop. None of that ran on the server.
- Behind that proxy the page keeps its own `Content-Security-Policy`, and the proxy
  replaces the image's `Referrer-Policy` and `Permissions-Policy` with its own values.
  The server is expected to do the same.
- The page has not been tested against Sepolia or with a real wallet extension.
