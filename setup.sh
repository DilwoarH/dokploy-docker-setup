#!/bin/bash
# Interactive setup for running Dokploy locally with docker compose. Safe to re-run.
#
# Usage:
#   ./setup.sh          ask for settings and confirm each step
#   ./setup.sh --yes    accept every default without asking (also used when not run in a terminal)
set -euo pipefail
cd "$(dirname "$0")"

ETC_DIR=/etc/dokploy
ENV_FILE=.env

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

if [ -t 1 ]; then
  BOLD=$'\033[1m'; DIM=$'\033[2m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RED=$'\033[31m'; CYAN=$'\033[36m'; RESET=$'\033[0m'
else
  BOLD=""; DIM=""; GREEN=""; YELLOW=""; RED=""; CYAN=""; RESET=""
fi

step() { printf '\n%s==> %s%s\n' "$BOLD$CYAN" "$1" "$RESET"; }
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"; }
warn() { printf '  %s!%s %s\n' "$YELLOW" "$RESET" "$1"; }
die()  { printf '\n%sError:%s %s\n' "$RED" "$RESET" "$1" >&2; exit 1; }
info() { printf '  %s%s%s\n' "$DIM" "$1" "$RESET"; }

ASSUME_YES=0
case "${1:-}" in
  -y|--yes) ASSUME_YES=1 ;;
  -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  "") ;;
  *) die "Unknown option: $1 (try --help)" ;;
esac
if [ "$ASSUME_YES" = 0 ] && [ ! -t 0 ]; then
  ASSUME_YES=1
  info "Not running in a terminal: using defaults without asking."
fi

# confirm "Question" [Y|N]  -> returns 0 for yes
confirm() {
  local question="$1" default="${2:-Y}" hint answer
  if [ "$default" = Y ]; then hint="Y/n"; else hint="y/N"; fi
  if [ "$ASSUME_YES" = 1 ]; then
    [ "$default" = Y ]
    return
  fi
  while true; do
    read -r -p "  $question [$hint] " answer
    answer="${answer:-$default}"
    case "$answer" in
      [Yy]|[Yy][Ee][Ss]) return 0 ;;
      [Nn]|[Nn][Oo]) return 1 ;;
      *) echo "  Please answer y or n." ;;
    esac
  done
}

# ask VAR "Prompt" default [validator]
ask() {
  local var="$1" prompt="$2" default="$3" validator="${4:-}" answer
  while true; do
    if [ "$ASSUME_YES" = 1 ]; then
      answer="$default"
    else
      read -r -p "  $prompt ${DIM}[$default]${RESET} " answer
      answer="${answer:-$default}"
    fi
    if [ -z "$validator" ] || "$validator" "$answer"; then
      printf -v "$var" '%s' "$answer"
      return
    fi
    [ "$ASSUME_YES" = 1 ] && die "Default value '$default' for '$prompt' is not valid."
  done
}

# ask_secret VAR "Prompt"  -> blank answer generates a random value
ask_secret() {
  local var="$1" prompt="$2" answer
  while true; do
    if [ "$ASSUME_YES" = 1 ]; then
      answer=""
    else
      read -r -s -p "  $prompt ${DIM}[press Enter to generate]${RESET} " answer
      echo
    fi
    if [ -z "$answer" ]; then
      printf -v "$var" '%s' "$(openssl rand -hex 24)"
      return
    fi
    if valid_secret "$answer"; then
      printf -v "$var" '%s' "$answer"
      return
    fi
  done
}

valid_port() {
  if [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; then return 0; fi
  echo "  Enter a number between 1 and 65535."; return 1
}
valid_name() {
  if [[ "$1" =~ ^[a-z_][a-z0-9_]*$ ]]; then return 0; fi
  echo "  Use lowercase letters, digits and underscores, starting with a letter."; return 1
}
valid_secret() {
  if [[ "$1" =~ ^[A-Za-z0-9]{12,}$ ]]; then return 0; fi
  echo "  Use at least 12 letters and digits only (it goes into connection URLs)."; return 1
}
valid_suffix() {
  if [[ "$1" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$ ]]; then
    [[ "$1" == localhost || "$1" == *.localhost ]] || echo "  Note: names outside .localhost need your own DNS or /etc/hosts entries."
    return 0
  fi
  echo "  Use lowercase letters, digits, dots and hyphens (e.g. localhost or dokploy.localhost)."; return 1
}
valid_nonempty() {
  if [ -n "$1" ] && [[ "$1" != *[[:space:]]* ]]; then return 0; fi
  echo "  Value cannot be empty or contain spaces."; return 1
}

port_owner() {
  command -v lsof >/dev/null 2>&1 || return 0
  { lsof -nP -iTCP:"$1" -sTCP:LISTEN 2>/dev/null || true; } | awk 'NR==2{print $1}'
}

# ask_port VAR "Prompt" default  -> warns if the port is already taken
ask_port() {
  local var="$1" prompt="$2" default="$3" owner value
  while true; do
    ask value "$prompt" "$default" valid_port
    owner="$(port_owner "$value")"
    if [ -z "$owner" ] || [[ "$owner" == com.docke* ]] || [[ "$owner" == *docker* ]]; then
      printf -v "$var" '%s' "$value"; return
    fi
    warn "Port $value is already used by '$owner'."
    if confirm "Use it anyway?" N; then printf -v "$var" '%s' "$value"; return; fi
    [ "$ASSUME_YES" = 1 ] && die "Port $value is in use. Free it or set a different port in $ENV_FILE."
  done
}

env_value() { grep -E "^$1=" "$ENV_FILE" 2>/dev/null | head -1 | cut -d= -f2- || true; }

# ---------------------------------------------------------------------------
printf '%sDokploy local setup%s\n' "$BOLD" "$RESET"
info "Sets up Docker, the shared network, /etc/dokploy and your .env file."

# ---------------------------------------------------------------------------
step "Checking Docker"
command -v docker >/dev/null 2>&1 || die "Docker is not installed."
docker info >/dev/null 2>&1 || die "Docker is not running. Start Docker Desktop (or the Docker service) and try again."
docker compose version >/dev/null 2>&1 || die "Docker Compose v2 ('docker compose') is not available."
command -v openssl >/dev/null 2>&1 || die "openssl is required to generate secrets."
ok "Docker $(docker version --format '{{.Server.Version}}') with Compose $(docker compose version --short)"

# ---------------------------------------------------------------------------
step "Docker Swarm"
if [ "$(docker info --format '{{.Swarm.LocalNodeState}}')" = "active" ]; then
  ok "Swarm mode is already on."
else
  info "Dokploy deploys apps as Swarm services, so Swarm mode must be on."
  info "You can turn it off later with: docker swarm leave --force"
  confirm "Turn on Swarm mode for this Docker engine?" Y || die "Dokploy needs Swarm mode. Setup stopped."
  ask ADVERTISE_ADDR "Advertise address (leave as 'auto' unless swarm init fails)" "${ADVERTISE_ADDR:-auto}" valid_nonempty
  if [ "$ADVERTISE_ADDR" = auto ]; then
    docker swarm init >/dev/null || die "Swarm init failed. Run ./setup.sh again and enter your machine's IP as the advertise address."
  else
    docker swarm init --advertise-addr "$ADVERTISE_ADDR" >/dev/null || die "Swarm init failed with advertise address $ADVERTISE_ADDR."
  fi
  ok "Swarm mode is on."
fi

# ---------------------------------------------------------------------------
step "Shared network"
if docker network inspect dokploy-network >/dev/null 2>&1; then
  ok "dokploy-network already exists."
else
  docker network create --driver overlay --attachable dokploy-network >/dev/null
  ok "Created dokploy-network (overlay, attachable)."
fi

# ---------------------------------------------------------------------------
step "Dokploy data folder ($ETC_DIR)"
if [ -d "$ETC_DIR" ] && [ -w "$ETC_DIR" ]; then
  ok "$ETC_DIR already exists and is writable."
else
  info "Dokploy always stores its files in $ETC_DIR, and Docker must see it at the same path."
  info "Creating it and making you the owner needs sudo once."
  confirm "Create $ETC_DIR now? (asks for your password)" Y || die "Create it yourself with: sudo mkdir -p $ETC_DIR && sudo chown $(id -un) $ETC_DIR"
  if mkdir -p "$ETC_DIR" 2>/dev/null && [ -w "$ETC_DIR" ]; then
    : # no sudo needed (e.g. running as root on Linux)
  elif ! sudo mkdir -p "$ETC_DIR" || ! sudo chown "$(id -u):$(id -g)" "$ETC_DIR"; then
    die "Could not create $ETC_DIR. Run these yourself, then re-run ./setup.sh:
    sudo mkdir -p $ETC_DIR
    sudo chown $(id -un) $ETC_DIR"
  fi
  ok "Created $ETC_DIR."
fi

# ---------------------------------------------------------------------------
step "Configuration (.env)"
WRITE_ENV=1
if [ -f "$ENV_FILE" ]; then
  warn "$ENV_FILE already exists."
  if [ -n "$(docker volume ls -q -f name='^dokploy-postgres-data$')" ]; then
    warn "The database volume already exists, so new database passwords would NOT be applied."
  fi
  if confirm "Keep your existing $ENV_FILE?" Y; then
    WRITE_ENV=0
    ok "Keeping $ENV_FILE."
  fi
fi

if [ "$WRITE_ENV" = 1 ]; then
  info "Press Enter to accept the value in brackets."

  printf '\n  %sVersions%s\n' "$BOLD" "$RESET"
  info "v0.31.7 is the version the local-domains patch was tested with."
  ask DOKPLOY_VERSION  "Dokploy image tag" v0.31.7 valid_nonempty
  ask POSTGRES_VERSION "PostgreSQL version" 16 valid_nonempty
  ask TRAEFIK_VERSION  "Traefik image tag" v3.8.0 valid_nonempty

  printf '\n  %sPorts on this machine%s\n' "$BOLD" "$RESET"
  ask_port DOKPLOY_PORT       "Dokploy UI port" 3000
  ask_port POSTGRES_HOST_PORT "PostgreSQL port" 5432
  ask_port TRAEFIK_HTTP_PORT  "Traefik HTTP port" 80
  ask_port TRAEFIK_HTTPS_PORT "Traefik HTTPS port" 443

  printf '\n  %sNetwork access%s\n' "$BOLD" "$RESET"
  info "By default the Dokploy UI and your apps are reachable only from this machine."
  info "Opening them to your network lets anyone on it reach the UI over plain HTTP,"
  info "and register as admin if you haven't created the admin account yet."
  if confirm "Allow access from other devices on your network?" N; then
    DOKPLOY_BIND_IP=0.0.0.0
    ACCESS_SUMMARY="this machine and your network (0.0.0.0)"
  else
    DOKPLOY_BIND_IP=127.0.0.1
    ACCESS_SUMMARY="this machine only (127.0.0.1)"
  fi

  printf '\n  %sShared PostgreSQL%s\n' "$BOLD" "$RESET"
  ask POSTGRES_SUPERUSER "Superuser name" postgres valid_name
  ask_secret POSTGRES_SUPERUSER_PASSWORD "Superuser password"
  ask_secret DOKPLOY_DB_PASSWORD "Password for Dokploy's own database"

  APP_DATABASES=""
  APP_DB_SUMMARY=""
  if [ "$ASSUME_YES" = 0 ]; then
    info "You can create app databases now, or any time later with ./scripts/create-db.sh <name>."
    while confirm "Create an app database now?" N; do
      ask db_name "Database name (also the user name)" myapp valid_name
      if [ "$db_name" = dokploy ] || [ "$db_name" = "$POSTGRES_SUPERUSER" ]; then
        warn "'$db_name' is reserved."; continue
      fi
      ask_secret db_pass "Password for $db_name"
      APP_DATABASES="${APP_DATABASES:+$APP_DATABASES,}$db_name:$db_pass"
      APP_DB_SUMMARY="${APP_DB_SUMMARY:+$APP_DB_SUMMARY, }$db_name"
      ok "Will create database '$db_name'."
    done
  fi

  printf '\n  %sApp domains%s\n' "$BOLD" "$RESET"
  info "Dokploy normally generates domains like myapp-1a2b3c-203-0-113-7.sslip.io."
  info "Local domains make them myapp-1a2b3c.localhost instead, which always points to this machine."
  LOCAL_DOMAIN_SUFFIX=localhost
  if confirm "Use local domains for generated app domains?" Y; then
    LOCAL_DOMAINS=true
    ask LOCAL_DOMAIN_SUFFIX "Domain suffix (should end in .localhost to work without DNS setup)" localhost valid_suffix
    DOMAIN_SUMMARY="<app>-<hash>.$LOCAL_DOMAIN_SUFFIX"
  else
    LOCAL_DOMAINS=false
    DOMAIN_SUMMARY="<app>-<hash>-<ip>.sslip.io (Dokploy default)"
  fi

  BETTER_AUTH_SECRET="$(openssl rand -hex 32)"

  step "Summary"
  cat <<EOF
  Dokploy    dokploy/dokploy:$DOKPLOY_VERSION  ->  http://localhost:$DOKPLOY_PORT
  Postgres   postgres:$POSTGRES_VERSION  ->  localhost:$POSTGRES_HOST_PORT (superuser: $POSTGRES_SUPERUSER)
  Traefik    traefik:$TRAEFIK_VERSION  ->  ports $TRAEFIK_HTTP_PORT / $TRAEFIK_HTTPS_PORT
  Access     $ACCESS_SUMMARY
  Domains    $DOMAIN_SUMMARY
  App DBs    ${APP_DB_SUMMARY:-none}
  Secrets    passwords and auth secret are saved in $ENV_FILE
EOF
  confirm "Write these settings to $ENV_FILE?" Y || die "Nothing written. Run ./setup.sh again to start over."

  umask 077
  cat > "$ENV_FILE" <<EOF
# Generated by ./setup.sh on $(date '+%Y-%m-%d %H:%M'). See .env.example for descriptions.
# Use only letters and digits in passwords: they are placed inside connection URLs.

# --- Versions ---
DOKPLOY_VERSION=$DOKPLOY_VERSION
POSTGRES_VERSION=$POSTGRES_VERSION
TRAEFIK_VERSION=$TRAEFIK_VERSION

# --- Ports on your machine ---
DOKPLOY_PORT=$DOKPLOY_PORT
POSTGRES_HOST_PORT=$POSTGRES_HOST_PORT
TRAEFIK_HTTP_PORT=$TRAEFIK_HTTP_PORT
TRAEFIK_HTTPS_PORT=$TRAEFIK_HTTPS_PORT
# 127.0.0.1 = this machine only; 0.0.0.0 = also other devices on your network
DOKPLOY_BIND_IP=$DOKPLOY_BIND_IP

# --- Shared Postgres ---
POSTGRES_SUPERUSER=$POSTGRES_SUPERUSER
POSTGRES_SUPERUSER_PASSWORD=$POSTGRES_SUPERUSER_PASSWORD
DOKPLOY_DB_PASSWORD=$DOKPLOY_DB_PASSWORD
# Created on FIRST start only. Later, use ./scripts/create-db.sh <name>.
APP_DATABASES=$APP_DATABASES

# --- Dokploy ---
BETTER_AUTH_SECRET=$BETTER_AUTH_SECRET
# Generated app domains: <app>-<hash>.<suffix> instead of <app>-<hash>-<ip>.sslip.io
LOCAL_DOMAINS=$LOCAL_DOMAINS
LOCAL_DOMAIN_SUFFIX=$LOCAL_DOMAIN_SUFFIX
EOF
  umask 022
  ok "Wrote $ENV_FILE (readable only by you)."
fi

chmod +x postgres/init/*.sh scripts/*.sh

# ---------------------------------------------------------------------------
step "Start Dokploy"
port="$(env_value DOKPLOY_PORT)"; port="${port:-3000}"
if confirm "Start the stack now with 'docker compose up -d'?" Y; then
  docker compose up -d
  printf '  Waiting for Dokploy to become healthy (first start runs migrations, ~1-2 min)'
  for _ in $(seq 1 90); do
    status="$(docker inspect -f '{{.State.Health.Status}}' dokploy 2>/dev/null || echo starting)"
    [ "$status" = healthy ] && break
    printf '.'; sleep 2
  done
  echo
  if [ "$status" = healthy ]; then
    docker compose ps --format 'table {{.Name}}\t{{.Status}}'
    ok "Dokploy is running at ${BOLD}http://localhost:$port${RESET}. Open it to create your admin account."
  else
    warn "Dokploy is not healthy yet. Check the logs with: docker compose logs -f dokploy"
  fi
else
  ok "Setup finished. Start Dokploy later with: docker compose up -d"
  info "Then open http://localhost:$port and create your admin account."
fi
