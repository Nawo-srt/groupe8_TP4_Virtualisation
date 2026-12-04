# Portail du campus – Devoir pratique Docker Compose (INGE4 SRT)

**Groupe :** 08
**Membres :** Naomy *(nom)*, Mildred *(nom)*, Bouli Onanda Gregory Leger
**Environnement :** Ubuntu (machine virtuelle), Docker Engine + plugin Docker Compose v2

Déploiement d'un portail de campus avec Docker Compose : un reverse proxy Nginx (`gateway`) répartit les requêtes entre deux serveurs web (`web-a`, `web-b`) construits à partir de la même image, et donne accès à Adminer pour consulter une base MariaDB (`db`).

## 1. Architecture

![Architecture](docs/architecture.png)

Schéma détaillé des réseaux (celui du déploiement réel) :

```mermaid
flowchart LR
  H["Poste hôte<br/>navigateur / curl"] -->|"127.0.0.1:8080"| G["gateway<br/>Nginx reverse proxy"]
  subgraph web_net
    A["web-a<br/>portail-campus:1.0"]
    B["web-b<br/>portail-campus:1.0"]
  end
  G -->|"portail (round-robin)"| A
  G -->|"portail (round-robin)"| B
  G -->|"db.localhost (admin_net)"| AD["adminer"]
  AD -->|"SQL (data_net)"| DB[("db<br/>MariaDB")]
  DB -.- V[("volume db_data")]
```

`gateway` appartient à `web_net` et `admin_net` ; `adminer` à `admin_net` et `data_net` ; `db` uniquement à `data_net`.

| Service | Rôle | Réseaux |
|---|---|---|
| `gateway` | Nginx 1.27.5 : reçoit tout, route selon le nom d'hôte, répartit le portail entre web-a et web-b. Seul service qui publie un port (`127.0.0.1:8080:80`). | web_net, admin_net |
| `web-a`, `web-b` | Deux conteneurs de l'image `portail-campus:1.0` (construite par `web-a`, réutilisée par `web-b`), chacun avec son nom d'hôte, annoncé dans l'en-tête `X-Served-By` et sur la page. | web_net |
| `adminer` | Adminer 4.8.1, interface web vers MariaDB. | admin_net, data_net |
| `db` | MariaDB 11.4, base `campus`, utilisateur `campus_user` (distinct de root), volume `db_data`, contrôle de santé. | data_net |

Adminer est le seul service qui partage un réseau avec MariaDB : `gateway` et `db` ne partagent aucun réseau.

## 2. Démarrage

Prérequis : Docker Engine et Docker Compose v2 (`docker compose version`), votre utilisateur dans le groupe `docker`.

```bash
git clone <url-du-depot> && cd <dossier-du-depot>
cp .env.example .env          # puis adapter GROUPE et les mots de passe
docker compose config
docker compose build web-a
docker compose up -d
docker compose ps
docker compose exec gateway nginx -t
```

| Adresse | Résultat |
|---|---|
| http://localhost:8080/ | Page « Portail du campus – Groupe 08 », serveur affiché sur la page et en-tête `X-Served-By` (web-a ou web-b) |
| http://db.localhost:8080/ | Connexion Adminer (système MySQL, serveur `db`, utilisateur `campus_user`, base `campus`) |
| http://localhost:8080/sante | HTTP 200 et texte `OK`, renvoyés par le proxy |

Si `db.localhost` ne s'ouvre pas, ajouter `127.0.0.1 db.localhost` au fichier `/etc/hosts` (`echo '127.0.0.1 db.localhost' | sudo tee -a /etc/hosts`), ou tester le routage avec `curl -i -H 'Host: db.localhost' http://127.0.0.1:8080/`.

Si la machine virtuelle n'a pas d'interface graphique, le port n'étant publié que sur `127.0.0.1`, on ouvre un tunnel depuis le poste hôte : `ssh -L 8080:127.0.0.1:8080 utilisateur@adresse-de-la-vm`.

Les tests A à F ci-dessous peuvent être rejoués automatiquement avec `./scripts/tests.sh` (affiche `[PASS]` / `[FAIL]` et enregistre les sorties dans `docs/preuves/`). Les connexions Adminer des tests E et F se font dans le navigateur.

## 3. Tests

Chaque test : commandes, résultat observé, et ce qu'il prouve. Les sorties complètes sont dans `docs/preuves/test-X.txt` ; les captures d'écran dans `docs/captures/`.

### Test A – Construction et accès

```bash
docker compose up -d
docker compose ps
docker compose exec gateway nginx -t
docker compose images web-a web-b
curl -i http://localhost:8080/
curl -i http://localhost:8080/sante
curl -i -H 'Host: db.localhost' http://127.0.0.1:8080/
```

**Résultat observé :** les cinq services sont démarrés (`gateway`, `adminer`, `db`, `web-a`, `web-b`) et `db` est **healthy** ; seul `gateway` affiche un port publié (`127.0.0.1:8080->80/tcp`). `nginx -t` répond « syntax is ok » et « test is successful ». `web-a` et `web-b` affichent le **même IMAGE ID** dans `docker compose images`. Les trois adresses fonctionnent : portail (Groupe 08), `/sante` (`OK`) et écran de connexion Adminer. Sortie complète : [`docs/preuves/test-a.txt`](docs/preuves/test-a.txt).

**Ce que ça prouve :** le projet démarre avec quelques commandes depuis un dépôt cloné, MariaDB est en bonne santé, et les deux serveurs web sont construits à partir d'une seule et même image.

### Test B – Répartition de charge

```bash
for i in $(seq 1 10); do curl -si http://localhost:8080/ | grep -i '^x-served-by'; done
docker compose logs gateway
```

**Résultat observé :** les dix requêtes reçoivent `X-Served-By` en alternance (`web-a` et `web-b`, cinq réponses de chaque). Dans les journaux de `gateway`, chaque ligne indique l'hôte, le chemin, le code HTTP et le serveur utilisé : `upstream=<adresse de web-a>` et `upstream=<adresse de web-b>` alternent, et les requêtes vers `db.localhost` apparaissent avec l'adresse d'Adminer (port 8080). Sortie complète : [`docs/preuves/test-b.txt`](docs/preuves/test-b.txt).

**Ce que ça prouve :** le proxy répartit les requêtes entre web-a et web-b, et route `db.localhost` vers Adminer. Les journaux permettent de retrouver le serveur qui a répondu.

### Test C – Réseaux et ports

```bash
docker network inspect portail-campus_web_net
docker network inspect portail-campus_admin_net
docker network inspect portail-campus_data_net
docker ps --format 'table {{.Names}}\t{{.Ports}}'
docker compose exec gateway ping -c 1 adminer   # réussit
docker compose exec gateway ping -c 1 db        # échoue : gateway ne voit pas db
```

**Résultat observé :**

| Réseau | Membres |
|---|---|
| `portail-campus_web_net` | gateway, web-a, web-b |
| `portail-campus_admin_net` | gateway, adminer |
| `portail-campus_data_net` | adminer, db |

`gateway` n'apparaît que dans web_net et admin_net, `db` uniquement dans data_net : ils ne partagent aucun réseau, et `ping db` depuis `gateway` échoue. Seul `gateway` publie un port (`127.0.0.1:8080->80/tcp`). Sortie complète : [`docs/preuves/test-c.txt`](docs/preuves/test-c.txt).

**Ce que ça prouve :** chaque réseau contient exactement les services prévus. Le proxy ne peut pas joindre la base directement : elle n'est accessible que via Adminer sur `data_net`.

### Test D – Panne d'un serveur web

```bash
docker compose stop web-a
for i in $(seq 1 5); do curl -si http://localhost:8080/ | grep -iE '^(HTTP/|x-served-by)'; done
docker compose start web-a
for i in $(seq 1 6); do curl -si http://localhost:8080/ | grep -i '^x-served-by'; done
docker inspect -f '{{.State.StartedAt}}' gateway   # inchangé avant/après : gateway n'a pas redémarré
```

**Résultat observé :** après l'arrêt de `web-a`, les cinq requêtes retournent `HTTP/1.1 200 OK` avec `X-Served-By: web-b` (la première requête pouvant mentionner deux serveurs dans `upstream=` : la tentative échouée vers web-a puis la reprise sur web-b). Après `docker compose start web-a`, les réponses alternent de nouveau entre `web-b` et `web-a`, et l'heure de démarrage de `gateway` est inchangée. Sortie complète : [`docs/preuves/test-d.txt`](docs/preuves/test-d.txt).

**Ce que ça prouve :** grâce à la nouvelle tentative vers l'autre serveur (`proxy_next_upstream`), le portail reste disponible quand un serveur web s'arrête, et le serveur relancé est réintégré sans toucher à `gateway`.

### Test E – Panne de la base

```bash
docker compose stop db
curl -i http://localhost:8080/
curl -i http://localhost:8080/sante
# Adminer : nouvelle connexion (échec attendu)
docker compose start db
# Adminer : nouvelle connexion (succès attendu)
```

**Résultat observé :** pendant l'arrêt de `db`, le portail répond `HTTP/1.1 200 OK` et `/sante` répond `200 OK` avec le texte `OK`. La connexion Adminer échoue avec un message du type `php_network_getaddresses: getaddrinfo failed` (le nom `db` n'existe plus pour Adminer). Après le redémarrage de `db`, la connexion Adminer fonctionne de nouveau. Sortie complète : [`docs/preuves/test-e.txt`](docs/preuves/test-e.txt).

**Ce que ça prouve :** le portail et le proxy ne dépendent pas de la base. Seule l'interface d'administration est touchée par la panne de `db`, et tout revient à la normale après son redémarrage.

### Test F – Persistance

Dans Adminer (base `campus`, onglet Requête SQL) :

```sql
CREATE TABLE verification (message VARCHAR(80));
INSERT INTO verification VALUES ('Groupe 08');
```

```bash
docker compose down
docker compose up -d
```

**Résultat observé :** la table `verification` est créée et la ligne `Groupe 08` insérée. Après `docker compose down` puis `docker compose up -d`, on se reconnecte à Adminer : la table existe toujours et `SELECT * FROM verification` renvoie la ligne **« Groupe 08 »**. Sortie complète : [`docs/preuves/test-f.txt`](docs/preuves/test-f.txt).

**Ce que ça prouve :** les données sont stockées dans le volume nommé `db_data`, qui survit à la suppression des conteneurs.

**Effet de l'option `-v` :** `docker compose down -v` supprime aussi les volumes nommés déclarés dans le fichier Compose. Le volume `db_data` serait effacé : la base `campus` repartirait vide et la ligne de test serait perdue. Nous n'avons donc pas utilisé `-v` pour ce test.

## 4. Limites et améliorations

**Si `gateway` s'arrête :** plus aucune adresse n'est accessible (portail, Adminer, `/sante`), car c'est le seul point d'entrée, alors que les autres conteneurs continuent de tourner. `restart: unless-stopped` le relance automatiquement s'il plante.

**Si le poste hôte s'arrête :** tous les services s'arrêtent, car tout tourne sur la même machine.

**Modification proposée :** placer deux conteneurs `gateway` derrière une adresse IP virtuelle (par exemple avec Keepalived) pour supprimer le point d'entrée unique. Pour réduire le risque lié au poste hôte, il faudrait répartir les services sur plusieurs machines (par exemple avec Docker Swarm ou Kubernetes).

**Limite connue :** Nginx résout les noms `web-a` et `web-b` au démarrage de `gateway`. Si un conteneur recevait une nouvelle adresse IP après un redémarrage, il faudrait recharger la configuration avec `docker compose exec gateway nginx -s reload`. À l'inverse, Adminer est résolu à la demande (`resolver 127.0.0.11`), donc le proxy démarre même sans lui.

## 5. Problème rencontré

<!-- À REMPLACER par le vrai problème rencontré par votre groupe sous Ubuntu (exemple ci-dessous). -->
**Problème :** `docker compose up` échouait avec `permission denied while trying to connect to the Docker daemon socket`, car notre utilisateur Ubuntu n'était pas dans le groupe `docker`.

**Ce qui nous a aidés :** la commande `groups` a montré que le groupe `docker` manquait. Nous avons lancé `sudo usermod -aG docker $USER`, rouvert la session (ou `newgrp docker`), puis `docker run --rm hello-world` et `docker compose ps` ont confirmé que Docker répondait.

## 6. Structure du dépôt

```
compose.yaml
portail/        Dockerfile, index.html, default.conf
proxy/          default.conf
scripts/        tests.sh (rejoue les tests A à F)
docs/           architecture.png, captures/ (captures d'écran), preuves/ (sorties des tests)
.env.example    .gitignore    .gitattributes    README.md
```

Le fichier `.env` (mots de passe) est exclu du dépôt par `.gitignore`.
