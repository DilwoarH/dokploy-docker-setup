#!/bin/bash
# Create a database + owner role in the shared Postgres while the stack is running.
# Usage: ./scripts/create-db.sh <name> [password]
# Prints connection strings for apps inside Dokploy and for your machine.
set -euo pipefail
cd "$(dirname "$0")/.."

name="${1:?usage: $0 <name> [password]}"
password="${2:-$(openssl rand -hex 24)}"

if ! [[ "$name" =~ ^[a-z_][a-z0-9_]*$ ]]; then
  echo "Name must be lowercase letters, digits and underscores, starting with a letter." >&2
  exit 1
fi

docker exec -i dokploy-postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "${POSTGRES_USER:-postgres}" -d postgres -v name="$1" -v password="$2"' _ "$name" "$password" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'name', :'password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'name')\gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'name', :'name')
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'name')\gexec
SQL

port="$(grep -E '^POSTGRES_HOST_PORT=' .env 2>/dev/null | cut -d= -f2 || true)"
echo
echo "Database '$name' ready (if the role already existed, its password was NOT changed)."
echo "  From apps on dokploy-network: postgres://$name:$password@dokploy-postgres:5432/$name"
echo "  From this machine:            postgres://$name:$password@localhost:${port:-5432}/$name"
