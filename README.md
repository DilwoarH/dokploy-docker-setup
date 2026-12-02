# Dokploy local setup

Runs [Dokploy](https://dokploy.com) on your machine with Docker Compose. It includes a shared PostgreSQL database that Dokploy and your own applications can all use.

## What's included

| Service | Purpose | Address |
| --- | --- | --- |
| `dokploy` | Dokploy UI and API | http://localhost:3000 |
| `dokploy-postgres` | Shared PostgreSQL 16 (Dokploy's database and your app databases) | `dokploy-postgres:5432` on `dokploy-network`, `localhost:5432` from your machine |
| `dokploy-traefik` | Reverse proxy, used only if you add domains to apps | ports 80 and 443 |

Persistent data:

| Data | Where it lives |
| --- | --- |
| PostgreSQL data | Docker volume `dokploy-postgres-data` |
| Dokploy files (Traefik config, app builds, compose files, logs, SSH keys) | `/etc/dokploy` on the host |
| Dokploy registry logins (`/root/.docker`) | Docker volume `dokploy-docker-config` |

## Requirements

- Docker Desktop (macOS/Windows) or Docker Engine (Linux) with Compose v2
- Ports 80, 443, 3000 and 5432 free (each can be changed in `.env`)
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
4. Creates `/etc/dokploy` and makes you its owner. This asks for your password once.
5. Asks for your settings and writes them to `.env`:
   - image versions
   - ports, with a warning if a port is already in use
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

Each app you deploy gets its own port on this machine, for example http://localhost:8001. You don't need any domains, DNS or `/etc/hosts` changes.

For an **application**:

1. Open the app in Dokploy and go to **Advanced → Ports**.
2. Add a port:
   - **Published port**: the port on your machine, for example `8001`. Pick one that isn't in use.
   - **Target port**: the port the app listens on inside its container, for example `3000`.
   - **Protocol**: TCP.
3. Save, then redeploy the app.
4. Open http://localhost:8001.

For a **database** created in Dokploy, set **External port** on its page instead.

For a **Docker Compose** app, publish the port in the compose file itself:

```yaml
services:
  web:
    ports:
      - "8001:3000"
```

Things to know:

- Give every app a different published port. Keep track of which port belongs to which app, for example in the app's description in Dokploy.
- Published app ports listen on all network interfaces, so other devices on your network can reach them too. `DOKPLOY_BIND_IP` doesn't apply to them, because Docker Swarm publishes them directly. Use the macOS firewall if you need to block them.
- You don't need the **Domains** tab or the **Generate domain** button. Dokploy's generated domains end in `sslip.io` and point to your public IP, so they won't work locally.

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
| `DOKPLOY_BIND_IP` | `127.0.0.1` | Where the Dokploy UI and Traefik ports listen. `127.0.0.1` means this machine only; `0.0.0.0` also allows other devices on your network. See [Network access](#network-access). |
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

By default, the Dokploy UI (port 3000) and Traefik (ports 80/443) listen on `127.0.0.1`, so only this machine can reach them. To open them to other devices on your network, set `DOKPLOY_BIND_IP=0.0.0.0` in `.env` and run `docker compose up -d`.

Create the admin account before you do this. Until an admin account exists, anyone who can reach the UI can register as the admin, and the UI uses plain HTTP. Postgres always listens on `127.0.0.1` only. Ports you publish for your apps are always open to your network (see [Reaching your apps by port](#reaching-your-apps-by-port)).

## Upgrading Dokploy

`DOKPLOY_VERSION` is pinned, so Dokploy only changes when you choose. To upgrade:

1. Back up first (see [Backups](#backups)).
2. Set the new version in `.env`, for example `DOKPLOY_VERSION=v0.32.0`.
3. Run `docker compose up -d`.
4. Wait for `docker compose ps` to show `dokploy` as `healthy`.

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
