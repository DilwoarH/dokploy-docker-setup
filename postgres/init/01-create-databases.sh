#!/bin/bash
# Runs once, the first time the postgres-data volume is initialised.
# Creates Dokploy's database plus any databases listed in APP_DATABASES
# ("name:password,name2:password2"). Each gets an owner role of the same name.
# To add databases later, use ./scripts/create-db.sh instead.
set -euo pipefail

create_db() {
  local name="$1" password="$2"
  echo "Creating role and database: ${name}"
  psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
    -v name="$name" -v password="$password" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'name', :'password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'name')\gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'name', :'name')
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'name')\gexec
SQL
}

create_db dokploy "$DOKPLOY_DB_PASSWORD"

if [ -n "${APP_DATABASES:-}" ]; then
  IFS=',' read -ra entries <<< "$APP_DATABASES"
  for entry in "${entries[@]}"; do
    entry="$(echo "$entry" | xargs)"
    [ -z "$entry" ] && continue
    create_db "${entry%%:*}" "${entry#*:}"
  done
fi
