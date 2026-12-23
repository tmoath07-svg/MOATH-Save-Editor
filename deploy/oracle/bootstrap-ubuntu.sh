#!/usr/bin/env sh
set -eu

# Run on an Oracle Cloud Always Free Ubuntu VM from the repository root.
# Usage:
#   SAVE_SERVER_DOMAIN=moath-save.duckdns.org sh deploy/oracle/bootstrap-ubuntu.sh
# The script generates an API key into deploy/oracle/.env (mode 600) if absent.
# It does not print the key. Read it on the VM only when entering it in the app.

if [ -z "${SAVE_SERVER_DOMAIN:-}" ]; then
  echo "Set SAVE_SERVER_DOMAIN to a hostname whose DNS A record points to this VM." >&2
  exit 2
fi

if [ ! -f "Server/Dockerfile" ] || [ ! -f "scripts/mount-save-garage.sh" ]; then
  echo "Run this script from the MOATH-Save-Editor repository root." >&2
  exit 2
fi

if ! command -v docker >/dev/null 2>&1; then
  sudo apt-get update
  sudo apt-get install -y ca-certificates curl git openssl
  curl -fsSL https://get.docker.com | sudo sh
  sudo usermod -aG docker "$USER"
  echo "Docker installed. Log out and back in, then rerun this script."
  exit 0
fi

if ! docker compose version >/dev/null 2>&1; then
  echo "Docker Compose plugin is missing. Install docker-compose-plugin, then rerun." >&2
  exit 2
fi

# Fetch and verify the pinned upstream engine into ignored SaveGarage/.
sh scripts/mount-save-garage.sh

ENV_FILE="deploy/oracle/.env"
if [ ! -f "$ENV_FILE" ]; then
  API_KEY="$(openssl rand -hex 32)"
  umask 077
  {
    printf 'SAVE_SERVER_DOMAIN=%s\n' "$SAVE_SERVER_DOMAIN"
    printf 'SAVE_SERVER_API_KEY=%s\n' "$API_KEY"
  } > "$ENV_FILE"
  chmod 600 "$ENV_FILE"
  echo "Created $ENV_FILE with a generated API key (not printed)."
else
  echo "Keeping existing $ENV_FILE."
fi

# Host firewall. Oracle VCN security rules must also allow TCP 80/443.
if command -v ufw >/dev/null 2>&1; then
  sudo ufw allow OpenSSH
  sudo ufw allow 80/tcp
  sudo ufw allow 443/tcp
  sudo ufw allow 443/udp
  sudo ufw --force enable
fi

docker compose --env-file "$ENV_FILE" -f deploy/oracle/docker-compose.yml up -d --build
docker compose --env-file "$ENV_FILE" -f deploy/oracle/docker-compose.yml ps

echo "Health check after DNS and certificate issuance:"
echo "  curl https://$SAVE_SERVER_DOMAIN/health"
echo "Enter https://$SAVE_SERVER_DOMAIN in MOATH Save Editor."
echo "Read the API key on this VM only: grep '^SAVE_SERVER_API_KEY=' $ENV_FILE"
