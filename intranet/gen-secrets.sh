#!/usr/bin/env bash
# Cree .env depuis .env.example avec des secrets aleatoires et les cles JWT anon/service_role.
set -euo pipefail
cd "$(dirname "$0")"
[ -e .env ] && { echo ".env existe deja : abandon."; exit 1; }
umask 077
b64url(){ openssl base64 -A | tr '+/' '-_' | tr -d '='; }
jwt(){ # $1=role
  local h p now exp s
  now=$(date +%s); exp=$((now + 10*365*24*3600))
  h=$(printf '{"alg":"HS256","typ":"JWT"}' | b64url)
  p=$(printf '{"role":"%s","iss":"supabase","iat":%s,"exp":%s}' "$1" "$now" "$exp" | b64url)
  s=$(printf '%s.%s' "$h" "$p" | openssl dgst -sha256 -hmac "$JWT" -binary | b64url)
  printf '%s.%s.%s' "$h" "$p" "$s"
}
JWT=$(openssl rand -hex 32)
PG=$(openssl rand -hex 24)
cp .env.example .env
sed -i "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=$PG|; s|^JWT_SECRET=.*|JWT_SECRET=$JWT|; s|^ANON_KEY=.*|ANON_KEY=$(jwt anon)|; s|^SERVICE_ROLE_KEY=.*|SERVICE_ROLE_KEY=$(jwt service_role)|" .env
chmod 600 .env
echo ".env cree. Renseignez domaines, OPPER_API_KEY et SMTP_*."
