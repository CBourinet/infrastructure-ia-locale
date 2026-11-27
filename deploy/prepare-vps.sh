#!/usr/bin/env bash
# Préparation sécurisée d'un VPS Debian 12 / Ubuntu 24.04 pour la plateforme AEPC Nouvelle-Aquitaine.
# Idempotent : peut être relancé sans dommage.
#
# Ordre de priorité : sécurité d'abord (SSH, pare-feu, mises à jour, anti-bruteforce, audit),
# puis installation des composants applicatifs (Docker, Node 22, Caddy).
#
# Usage (en root, sur le VPS) :
#   SSH_PUBLIC_KEY="ssh-ed25519 AAAA... admin@aepc" bash prepare-vps.sh
#
# Garde-fou : la connexion par mot de passe n'est désactivée que si une clé publique
# est déjà présente pour root/admin, ou si SSH_PUBLIC_KEY est fourni (installé ici).

set -euo pipefail

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[!] %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m[x] %s\033[0m\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Ce script doit être lancé en root."

. /etc/os-release
case "$ID" in
  debian|ubuntu) ;;
  *) die "Distribution non supportée : $ID (Debian 12 ou Ubuntu 24.04 attendu)." ;;
esac
export DEBIAN_FRONTEND=noninteractive
CODENAME="${VERSION_CODENAME:-}"

# ---------------------------------------------------------------------------
# 1. Mises à jour système
# ---------------------------------------------------------------------------
log "1/9 Mises à jour système"
apt-get update -y
apt-get full-upgrade -y
apt-get install -y --no-install-recommends \
  ca-certificates curl gnupg apt-transport-https ufw fail2ban \
  unattended-upgrades apt-listchanges auditd audispd-plugins \
  needrestart chrony git sudo

# Mises à jour de sécurité automatiques
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
dpkg-reconfigure -f noninteractive unattended-upgrades >/dev/null 2>&1 || true

# ---------------------------------------------------------------------------
# 2. Utilisateur d'administration et clé SSH
# ---------------------------------------------------------------------------
log "2/9 Utilisateur d'administration"
ADMIN_USER="${ADMIN_USER:-admin}"
if ! id "$ADMIN_USER" &>/dev/null; then
  adduser --disabled-password --gecos "" "$ADMIN_USER"
fi
usermod -aG sudo "$ADMIN_USER"
echo "$ADMIN_USER ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/90-$ADMIN_USER"
chmod 440 "/etc/sudoers.d/90-$ADMIN_USER"

install -d -m 700 -o "$ADMIN_USER" -g "$ADMIN_USER" "/home/$ADMIN_USER/.ssh"
AUTH_KEYS="/home/$ADMIN_USER/.ssh/authorized_keys"
if [[ -n "${SSH_PUBLIC_KEY:-}" ]]; then
  touch "$AUTH_KEYS"
  grep -qF "$SSH_PUBLIC_KEY" "$AUTH_KEYS" || echo "$SSH_PUBLIC_KEY" >> "$AUTH_KEYS"
fi
chown "$ADMIN_USER:$ADMIN_USER" "$AUTH_KEYS" 2>/dev/null || true
chmod 600 "$AUTH_KEYS" 2>/dev/null || true

HAS_KEY=0
[[ -s "$AUTH_KEYS" ]] && HAS_KEY=1

# ---------------------------------------------------------------------------
# 3. SSH durci (drop-in, validé avant rechargement)
# ---------------------------------------------------------------------------
log "3/9 Durcissement SSH"
if [[ $HAS_KEY -eq 1 ]]; then
  PASSWORD_AUTH="no"
else
  warn "Aucune clé publique trouvée : la connexion par mot de passe reste active pour éviter un verrouillage."
  PASSWORD_AUTH="yes"
fi

install -d -m 755 /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/90-aepc-hardening.conf <<EOF
Port 22
PermitRootLogin prohibit-password
PasswordAuthentication $PASSWORD_AUTH
KbdInteractiveAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
X11Forwarding no
AllowAgentForwarding no
AllowTcpForwarding no
MaxAuthTries 3
MaxSessions 4
LoginGraceTime 30
ClientAliveInterval 300
ClientAliveCountMax 2
LogLevel VERBOSE
Protocol 2
EOF

if sshd -t; then
  systemctl reload ssh 2>/dev/null || systemctl reload sshd
else
  die "Configuration sshd invalide : rechargement annulé."
fi

# ---------------------------------------------------------------------------
# 4. Pare-feu UFW (22, 80, 443 uniquement)
# ---------------------------------------------------------------------------
log "4/9 Pare-feu UFW"
ufw --force reset >/dev/null
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp comment 'SSH'
ufw allow 80/tcp comment 'HTTP (redirection Caddy / ACME)'
ufw allow 443/tcp comment 'HTTPS'
ufw --force enable

# ---------------------------------------------------------------------------
# 5. Anti-bruteforce (fail2ban) et protections noyau
# ---------------------------------------------------------------------------
log "5/9 fail2ban et sysctl"
cat > /etc/fail2ban/jail.d/aepc.local <<'EOF'
[DEFAULT]
bantime  = 1h
findtime = 10m
maxretry = 4
backend  = systemd

[sshd]
enabled = true
mode    = aggressive
EOF
systemctl enable --now fail2ban
systemctl restart fail2ban

cat > /etc/sysctl.d/90-aepc-hardening.conf <<'EOF'
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.tcp_syncookies = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv6.conf.all.accept_redirects = 0
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.unprivileged_bpf_disabled = 1
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
EOF
sysctl --system >/dev/null

# ---------------------------------------------------------------------------
# 6. Audit système (auditd)
# ---------------------------------------------------------------------------
log "6/9 Audit (auditd)"
cat > /etc/audit/rules.d/90-aepc.rules <<'EOF'
-w /etc/passwd -p wa -k identite
-w /etc/shadow -p wa -k identite
-w /etc/sudoers -p wa -k privileges
-w /etc/sudoers.d/ -p wa -k privileges
-w /etc/ssh/sshd_config -p wa -k ssh
-w /etc/ssh/sshd_config.d/ -p wa -k ssh
-w /opt/aepc-platform/.env -p wa -k secrets
EOF
systemctl enable --now auditd
augenrules --load >/dev/null 2>&1 || true

# ---------------------------------------------------------------------------
# 7. Docker Engine + Compose v2 (Supabase self-hosted, Gotenberg)
# ---------------------------------------------------------------------------
log "7/9 Docker Engine"
if ! command -v docker &>/dev/null; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/$ID/gpg" -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/$ID $CODENAME stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker
# Ne pas exposer les ports Docker directement : les services restent liés à 127.0.0.1
mkdir -p /etc/docker
[[ -f /etc/docker/daemon.json ]] || cat > /etc/docker/daemon.json <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "no-new-privileges": true,
  "live-restore": true
}
EOF
systemctl restart docker

# ---------------------------------------------------------------------------
# 8. Node.js 22 LTS et Caddy (reverse proxy HTTPS)
# ---------------------------------------------------------------------------
log "8/9 Node.js 22 LTS et Caddy"
if ! command -v node &>/dev/null || [[ "$(node -v | cut -d. -f1 | tr -d v)" -lt 22 ]]; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
  apt-get install -y nodejs
fi
if ! command -v caddy &>/dev/null; then
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt \
    > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -y
  apt-get install -y caddy
fi
npm install -g bun@1 >/dev/null 2>&1 || warn "Installation de bun ignorée (npm indisponible)."

# ---------------------------------------------------------------------------
# 9. Répertoires applicatifs et bilan
# ---------------------------------------------------------------------------
log "9/9 Répertoires applicatifs et bilan"
install -d -m 750 -o "$ADMIN_USER" -g "$ADMIN_USER" /opt/aepc-platform
install -d -m 700 /root/backups-aepc
systemctl enable --now chrony >/dev/null 2>&1 || true

echo
echo "Bilan :"
echo "  - SSH : PasswordAuthentication=$PASSWORD_AUTH, PermitRootLogin=prohibit-password"
echo "  - Pare-feu : $(ufw status | head -1)"
echo "  - fail2ban : $(systemctl is-active fail2ban)"
echo "  - Docker : $(docker --version 2>/dev/null || echo absent)"
echo "  - Node : $(node -v 2>/dev/null || echo absent)"
echo "  - Caddy : $(caddy version 2>/dev/null || echo absent)"
echo
warn "Avant de fermer votre session actuelle, ouvrez une NOUVELLE session SSH avec l'utilisateur '$ADMIN_USER' pour vérifier l'accès."
if [[ $PASSWORD_AUTH == "yes" ]]; then
  warn "Une fois la clé SSH installée, relancez le script (ou éditez /etc/ssh/sshd_config.d/90-aepc-hardening.conf) pour désactiver l'authentification par mot de passe."
fi
