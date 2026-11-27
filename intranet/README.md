# Stack Intranet AEPC NA — architecture en couches

Projet Docker **séparé** (`intranet`) du projet `root` existant (AnythingLLM, Hermes, Caddy). Seul le reverse proxy Caddy est partagé : il rejoint le réseau `intranet-edge`.

## Couches et réseaux

| Couche | Conteneur | Réseaux | Accès internet |
|---|---|---|---|
| Edge (existant) | `caddy-secure` | `ai-net` + `intranet-edge` | oui (80/443) |
| Présentation / SSR | `web` (Node, TanStack Start) | edge, api, pdf, egress | sortie : Opper UE |
| Conversion PDF | `gotenberg` | pdf | **aucun** |
| Passerelle API | `kong` | edge, api, data | **aucun** |
| Services | `auth`, `rest`, `storage` | data (+ egress pour `auth`) | `auth` : SMTP seulement |
| Données | `db` (PostgreSQL) | data | **aucun** |

Réseaux `edge`, `api`, `data`, `pdf` en `internal: true` : pas de route vers Internet. La base n'est atteignable que par `kong`, `auth`, `rest`, `storage` ; la web app ne la voit jamais. Aucun port n'est publié sur l'hôte.

## Mesures de sécurité
- Tous les conteneurs : `cap_drop: ALL`, `no-new-privileges`, journaux limités ; `web`, `gotenberg`, `kong`, `auth`, `rest`, `storage` en système de fichiers en lecture seule ; `web` sous utilisateur non root.
- Secrets dans `.env` (chmod 600, généré par `gen-secrets.sh`), jamais dans le code ni dans l'image. Seuls l'URL et la clé anon (publiques) vont dans le build front.
- `SERVICE_ROLE_KEY` et `OPPER_API_KEY` uniquement côté `web` serveur.
- Inscriptions libres désactivées, confirmation e-mail obligatoire, MFA TOTP activée (émetteur « Intranet AEPC » à régler côté app).
- API d'admin Kong désactivée ; `/auth/v1/admin` bloqué à l'edge ; CORS limité au domaine intranet.
- Studio Supabase non déployé (accès SSH tunnel si besoin).
- Aucun géocodage ni service tiers : seuls Opper UE (web) et le SMTP (auth) sortent.

## Déploiement
1. DNS : enregistrements A `intranet.` et `api.` vers `217.65.146.76`.
2. Sur le VPS : cloner l'app dans `/opt/aepc-platform` (avec `drizzle/migrations/`), copier ce dossier dans `/opt/intranet`.
3. `./gen-secrets.sh`, puis renseigner domaines, `OPPER_API_KEY`, SMTP dans `.env`.
4. Créer le réseau et démarrer la base : `docker compose up -d db`, puis migrations : `docker compose --profile tools run --rm migrate`.
5. `docker compose up -d --build`.
6. **Modifier le projet `root` existant** (action à faire en connaissance de cause, touche la prod AnythingLLM/Hermes) : ajouter à `caddy-secure` le réseau `intranet-edge` (déclaré `external: true`), ajouter le contenu de `caddy-intranet.Caddyfile` au Caddyfile (domaines réels), puis recharger Caddy.
7. Premier admin : créer l'utilisateur via l'API admin GoTrue (depuis le réseau interne, clé service_role), insérer `admin` dans `public.user_roles`, enrôler la MFA à la première connexion.

## Durcissements recommandés ensuite
- Filtrer la sortie de `web` et `auth` (règles `DOCKER-USER` iptables) vers l'IP d'Opper et du relais SMTP uniquement.
- Sauvegardes chiffrées : `docker exec` + `pg_dump` du conteneur `db`, copie du volume `storage_data`, hors VPS.
- Mises à jour : versions des images épinglées dans le compose ; à revoir mensuellement.
- Pare-feu de l'hôte : 22/80/443 uniquement ; SSH par clé.

## Réserves
Le compose est validé syntaxiquement (`docker compose config`) mais **non testé en conditions réelles** : les versions d'images Supabase (gotrue, postgrest, storage-api, postgres) sont épinglées de mémoire et doivent être comparées au compose officiel `supabase/supabase` avant la mise en production. Le comportement avec `cap_drop: ALL` de Gotenberg (Chromium) est à vérifier.
