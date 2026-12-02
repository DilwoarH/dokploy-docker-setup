# Dokploy local setup

Runs [Dokploy](https://dokploy.com) on your machine with Docker Compose. It includes a shared PostgreSQL database that Dokploy and your own applications can all use.

## What's included

| Service | Purpose | Address |
| --- | --- | --- |
| `dokploy` | Dokploy UI and API | http://localhost:3000 |
| `dokploy-postgres` | Shared PostgreSQL 16 (Dokploy's database and your app databases) | `dokploy-postgres:5432` on `dokploy-network`, `localhost:5432` from your machine |
| `dokploy-ports` | Forwards each app's port to the app | http://localhost:8000 to 8099 |
| `dokploy-traefik` | Reverse proxy, used only if you add real domains to apps | ports 80 and 443 |

Persistent data:

| Data | Where it lives |
| --- | --- |
| PostgreSQL data | Docker volume `dokploy-postgres-data` |
| Dokploy files (Traefik config, app builds, compose files, logs, SSH keys) | `/etc/dokploy` on the host |
| Dokploy registry logins (`/root/.docker`) | Docker volume `dokploy-docker-config` |

## Requirements

- Docker Desktop (macOS/Windows) or Docker Engine (Linux) with Compose v2
- Ports 80, 443, 3000, 5432 and 8000–8099 free (each can be changed in `.env`)
- `sudo` access, needed once to create `/etc/dokploy`

## Getting started

Run the setup script:

```bash
./setup.sh
```

It walks you through each step and asks before changing anything:

1. Checks that Docker, Compose v2 and `openssl` are available.
2. Turns on Docker Swarm mode, if it isn't on already. Dokploy deploys apps as Swarm services.
3. Creates `dokploy-network`, an attachable overlay network shared by all services and the apps you deploy.
4. Creates `/etc/dokploy` and makes you its owner, plus the `traefik` folder inside it. This asks for your password once.
5. Asks for your settings and writes them to `.env`:
   - image versions
   - ports, with a warning if a port is already in use, and the range of ports for your apps
   - the Postgres superuser name
   - passwords: type your own, or press Enter to generate one
   - optionally, app databases to create on first start
   - whether other devices on your network can reach Dokploy (the default is no)

   It shows a summary before writing anything.
6. Offers to start the stack and waits until Dokploy is healthy.

Press Enter at any prompt to accept the default shown in brackets. The script is safe to re-run: it skips steps that are already done and asks before replacing an existing `.env`.

To accept every default without being asked (for example in CI):

```bash
./setup.sh --yes
```

If you didn't start the stack during setup, start it with:

```bash
docker compose up -d
```

The first start takes a minute or two while Dokploy runs its database migrations. When it's ready, open http://localhost:3000 and create your admin account.

## Reaching your apps by port

Each app gets its own port on this machine, for example http://localhost:8001. You don't need DNS, `/etc/hosts` changes or real domains.

In Dokploy, open your app's **Domains** tab and click **Generate domain**. Instead of the usual `myapp-1a2b3c-203-0-113-7.sslip.io`, you get `localhost:8001`, using the lowest free port in the range (8000–8099 by default). Set **Container port** to the port your app listens on inside its container, save, and deploy. The domain link in Dokploy then opens your app.

This works for applications and Docker Compose apps. Templates and the onboarding demo app get `localhost:<port>` domains automatically, and a template's `${domain}` variable becomes `localhost:<port>` too. You can also type a `localhost:<port>` domain yourself, as long as the port is in the range. Leave HTTPS off.

### How it works

Two parts work together:

- [`dokploy/patch-local-ports.mjs`](dokploy/patch-local-ports.mjs) runs each time the `dokploy` container starts. Dokploy has no setting for generated domains, so the script edits Dokploy's built code in two places:
  - the domain generator now returns `localhost:<next free port>`
  - the domain form accepts `localhost:<port>`, which it would otherwise reject because of the colon
- The `dokploy-ports` service ([`dokploy/port-proxy.mjs`](dokploy/port-proxy.mjs)) reads Dokploy's domains from Postgres every few seconds. For each `localhost:<port>` domain, it listens on that port and forwards connections to the app's container. It forwards plain TCP, so websockets work too. Docker publishes the whole port range from this one container.

Check that both are working:

```bash
docker compose logs dokploy | grep local-ports
```
```bash
docker compose logs dokploy-ports
```

The second command lists every forwarded port and the app it goes to, for example `http://localhost:8001 -> myapp-x1y2z3:3000`.

To use a different range, set `APP_PORT_START` and `APP_PORT_END` in `.env`, then run:

```bash
docker compose up -d --force-recreate dokploy dokploy-ports
```

Things to know:

- If a port doesn't respond, check that the app is deployed and that the domain's **Container port** matches the port the app listens on. `dokploy-ports` answers with a short `502` message explaining which address it tried.
- Disabling or deleting a domain closes its port within a few seconds.
- Dokploy still creates a Traefik route for each domain, with the port stripped, so they all become `Host(localhost)`. Ignore these; `dokploy-ports` doesn't use Traefik.
- If the patch can't find the code it edits (for example after upgrading Dokploy), it logs a `WARNING`. Dokploy then generates `sslip.io` domains again, which won't work locally. See [Upgrading Dokploy](#upgrading-dokploy).

### Publishing a port directly

You can also skip `dokploy-ports` and have Docker publish a port for one app:

- **Applications**: **Advanced → Ports**. Set the published port (on your machine) and the target port (in the container), then redeploy.
- **Databases created in Dokploy**: set **External port** on the database's page.
- **Docker Compose apps**: add `ports:` to the service in the compose file.

Ports published this way are open to other devices on your network, because Docker Swarm publishes them on every network interface. `DOKPLOY_BIND_IP` doesn't apply to them. Pick ports outside the `dokploy-ports` range.

## Using the shared database

### Create a database for an app

While the stack is running:

```bash
./scripts/create-db.sh myapp
```

This creates a database `myapp`, owned by a new role `myapp`, with a generated password. It prints two connection strings: one for apps inside Docker and one for your machine. To choose the password yourself, pass it as a second argument: `./scripts/create-db.sh myapp mypassword`.

Before the first start, you can instead list databases in `APP_DATABASES` in `.env`, as `name:password` pairs separated by commas. They are created only when the database volume is first set up.

### Connect to it

| From | Connection string |
| --- | --- |
| Apps deployed through Dokploy | `postgres://myapp:<password>@dokploy-postgres:5432/myapp` |
| Other Compose projects (see below) | `postgres://myapp:<password>@dokploy-postgres:5432/myapp` |
| Your machine (GUI clients, local dev) | `postgres://myapp:<password>@localhost:5432/myapp` |

Dokploy attaches every app it deploys to `dokploy-network`, so those apps can reach `dokploy-postgres` with no extra setup. For a separate Compose project, join the same network:

```yaml
services:
  web:
    image: my-app
    environment:
      DATABASE_URL: postgres://myapp:<password>@dokploy-postgres:5432/myapp
    networks:
      - dokploy-network

networks:
  dokploy-network:
    external: true
```

### Admin access

The superuser credentials are `POSTGRES_SUPERUSER` and `POSTGRES_SUPERUSER_PASSWORD` in `.env`. For a psql shell:

```bash
docker exec -it dokploy-postgres psql -U postgres
```

## Configuration

Settings live in `.env`. See `.env.example` for the full list.

| Variable | Default | Notes |
| --- | --- | --- |
| `DOKPLOY_VERSION` | `v0.31.7` | Dokploy image tag. Pinned to the version this setup was tested with. See [Upgrading Dokploy](#upgrading-dokploy). |
| `POSTGRES_VERSION` | `16` | Dokploy's official installer uses 16 |
| `TRAEFIK_VERSION` | `v3.8.0` | |
| `DOKPLOY_PORT` | `3000` | |
| `POSTGRES_HOST_PORT` | `5432` | Bound to `127.0.0.1` only |
| `TRAEFIK_HTTP_PORT` / `TRAEFIK_HTTPS_PORT` | `80` / `443` | |
| `APP_PORT_START` / `APP_PORT_END` | `8000` / `8099` | Ports used for generated `localhost:<port>` domains. See [Reaching your apps by port](#reaching-your-apps-by-port). |
| `DOKPLOY_BIND_IP` | `127.0.0.1` | Where the Dokploy UI, Traefik and app ports listen. `127.0.0.1` means this machine only; `0.0.0.0` also allows other devices on your network. See [Network access](#network-access). |
| `POSTGRES_SUPERUSER_PASSWORD` | generated | |
| `DOKPLOY_DB_PASSWORD` | generated | Password for Dokploy's own `dokploy` role |
| `BETTER_AUTH_SECRET` | generated | Signs Dokploy login sessions. If you change it, everyone has to log in again. |
| `APP_DATABASES` | empty | Databases created on first start only |

Use only letters and digits in passwords, because they go into connection URLs.

## Day-to-day commands

```bash
docker compose ps                 # status
docker compose logs -f dokploy    # follow Dokploy logs
docker compose stop               # stop, keeping all data
docker compose up -d              # start again
```

`docker compose ps` shows `dokploy` as `healthy` only when Dokploy responds and can query its database. The health check calls Dokploy's `/api/trpc/settings.health` endpoint.

## Network access

By default, the Dokploy UI (port 3000), Traefik (ports 80/443) and the app ports (8000–8099) listen on `127.0.0.1`, so only this machine can reach them. To open them to other devices on your network, set `DOKPLOY_BIND_IP=0.0.0.0` in `.env` and run `docker compose up -d`.

Create the admin account before you do this. Until an admin account exists, anyone who can reach the UI can register as the admin, and the UI uses plain HTTP. Postgres always listens on `127.0.0.1` only. Ports you publish directly in an app's **Advanced → Ports** are always open to your network (see [Publishing a port directly](#publishing-a-port-directly)).

## Upgrading Dokploy

`DOKPLOY_VERSION` is pinned because the [ports patch](#how-it-works) depends on Dokploy's internal code. To upgrade:

1. Back up first (see [Backups](#backups)).
2. Set the new version in `.env`, for example `DOKPLOY_VERSION=v0.32.0`.
3. Run `docker compose up -d`.
4. Check that the patch still applied:

   ```bash
   docker compose logs dokploy | grep local-ports
   ```

   You should see `generated domains will use localhost:<port>`. A `WARNING` means it didn't apply. Existing `localhost:<port>` domains keep working, but new generated domains use `sslip.io`. Also compare the image's start command with `command:` in `docker-compose.yml`:

   ```bash
   docker inspect dokploy/dokploy:v0.32.0 -f '{{json .Config.Cmd}}'
   ```

## Backups

Back up the shared database (all databases and roles):

```bash
docker exec dokploy-postgres pg_dumpall -U postgres > backup.sql
```

Back up the Dokploy files:

```bash
tar czf dokploy-files.tgz -C /etc dokploy
```

## Notes and gotchas

- **Why `/etc/dokploy` is a host folder and not a named volume.** Dokploy always uses this path. It writes files there and then asks the Docker daemon to bind-mount them into Traefik and your apps. The path has to be the same inside the Dokploy container and on the host the daemon sees, so it can't be a named volume. Docker Desktop on macOS resolves these paths against your Mac's filesystem.
- **Traefik and an empty `dokploy.yml`.** On a fresh install, Dokploy writes `/etc/dokploy/traefik/dynamic/dokploy.yml` with no routers in it. Traefik rejects that file and then ignores every route in the folder, so no domain works. Before Dokploy starts, [`dokploy/fix-traefik-config.mjs`](dokploy/fix-traefik-config.mjs) adds a placeholder router to the file. The placeholder matches no real host and serves nothing. Dokploy keeps it when it adds or removes its own routers. Check it ran with `docker compose logs dokploy | grep traefik-config`.
- **Reloading Traefik from the Dokploy UI** may make Dokploy recreate the `dokploy-traefik` container itself, outside Compose. Running `docker compose up -d` brings back the Compose-managed version.
- **Changing database passwords in `.env` later has no effect on existing roles.** Passwords are only applied when the database is first set up. To change one afterwards, run `ALTER ROLE ... PASSWORD ...` in psql and update `.env` to match.

## Removing everything

Stop and remove the containers:

```bash
docker compose down
```

Delete all data (databases, Dokploy files, registry logins). This cannot be undone:

```bash
docker compose down -v
```
```bash
sudo rm -rf /etc/dokploy
```

Remove the shared network and turn off Swarm mode. This also removes any apps Dokploy deployed as Swarm services:

```bash
docker network rm dokploy-network
```
```bash
docker swarm leave --force
```
