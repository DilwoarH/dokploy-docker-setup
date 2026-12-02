#!/bin/bash
# One-time host preparation for running Dokploy with docker compose. Safe to re-run.
set -euo pipefail
cd "$(dirname "$0")"

docker info >/dev/null 2>&1 || { echo "Docker is not running." >&2; exit 1; }

# 1. Swarm mode: Dokploy deploys applications as Swarm services.
if [ "$(docker info --format '{{.Swarm.LocalNodeState}}')" != "active" ]; then
  echo "Initialising single-node Docker Swarm..."
  if [ -n "${ADVERTISE_ADDR:-}" ]; then
    docker swarm init --advertise-addr "$ADVERTISE_ADDR"
  else
    docker swarm init || {
      echo "Swarm init failed. Re-run with ADVERTISE_ADDR=<your ip> ./setup.sh" >&2
      exit 1
    }
  fi
else
  echo "Swarm already active."
fi

# 2. Shared overlay network (attachable so compose containers can join it).
if ! docker network inspect dokploy-network >/dev/null 2>&1; then
  echo "Creating dokploy-network..."
  docker network create --driver overlay --attachable dokploy-network
else
  echo "dokploy-network already exists."
fi

# 3. /etc/dokploy: Dokploy hard-codes this path and the Docker daemon must see it
#    at the same location, so it lives on the host rather than in a named volume.
if [ ! -d /etc/dokploy ] || [ ! -w /etc/dokploy ]; then
  echo "Creating /etc/dokploy (needs sudo once)..."
  sudo mkdir -p /etc/dokploy
  sudo chown "$(id -u):$(id -g)" /etc/dokploy
else
  echo "/etc/dokploy already exists."
fi

# 4. .env with generated secrets (hex only, so they are safe inside URLs).
if [ ! -f .env ]; then
  echo "Writing .env with generated secrets..."
  sed \
    -e "s/^POSTGRES_SUPERUSER_PASSWORD=.*/POSTGRES_SUPERUSER_PASSWORD=$(openssl rand -hex 24)/" \
    -e "s/^DOKPLOY_DB_PASSWORD=.*/DOKPLOY_DB_PASSWORD=$(openssl rand -hex 24)/" \
    -e "s/^BETTER_AUTH_SECRET=.*/BETTER_AUTH_SECRET=$(openssl rand -hex 32)/" \
    .env.example > .env
  chmod 600 .env
else
  echo ".env already exists, leaving it alone."
fi

chmod +x postgres/init/*.sh scripts/*.sh

echo
echo "Done. Start Dokploy with:  docker compose up -d"
echo "Then open http://localhost:\${DOKPLOY_PORT:-3000} and create the admin account."
