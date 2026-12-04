#!/usr/bin/env bash
# Tests A à F du devoir (Ubuntu / bash).
# Usage : ./scripts/tests.sh [a|b|c|d|e|f|all]      (par défaut : all)
# Les sorties complètes sont enregistrées dans docs/preuves/test-X.txt
# (à citer dans le README). Jamais de "docker compose down -v" ici.
set -u
cd "$(dirname "$0")/.." || exit 1

[ -f .env ] || { echo "Fichier .env absent : cp .env.example .env"; exit 1; }
set -a; . ./.env; set +a

PROJET=portail-campus
BASE=http://localhost:8080
OUT=docs/preuves
mkdir -p "$OUT"

ok()  { echo "  [PASS] $*"; }
ko()  { echo "  [FAIL] $*"; }
run() { echo; echo "\$ $*"; "$@"; }
cid() { docker compose ps -q "$1"; }
etat_sante() { docker inspect -f '{{.State.Health.Status}}' "$(cid "$1")" 2>/dev/null; }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
serveur() { curl -si "$BASE/" | tr -d '\r' | grep -i '^x-served-by' | awk '{print $2}'; }
noms() { sed "s/^${PROJET}-//; s/-[0-9]*$//" | sort | tr '\n' ' ' | sed 's/ $//'; }
sql() { docker compose exec -T db sh -c 'mariadb -u"$MARIADB_USER" -p"$MARIADB_PASSWORD" "$MARIADB_DATABASE" -N -e "$1"' _ "$1"; }

attendre_sain() {   # attendre_sain <service> : attend l'état "healthy" (2 min max)
  for _ in $(seq 1 60); do
    [ "$(etat_sante "$1")" = healthy ] && return 0
    sleep 2
  done
  return 1
}

test_a() {
  echo "=== Test A : construction et accès ==="
  run docker compose ps
  run docker compose exec -T gateway nginx -t
  run docker compose images web-a web-b
  ia=$(docker inspect -f '{{.Image}}' "$(cid web-a)"); ib=$(docker inspect -f '{{.Image}}' "$(cid web-b)")
  [ -n "$ia" ] && [ "$ia" = "$ib" ] && ok "web-a et web-b utilisent le même ID d'image ($ia)" || ko "images différentes"
  [ "$(etat_sante db)" = healthy ] && ok "db est healthy" || ko "db n'est pas healthy"
  for s in gateway web-a web-b adminer db; do
    [ -n "$(cid "$s")" ] && ok "service $s démarré" || ko "service $s absent"
  done
  run curl -i "$BASE/"
  [ "$(code "$BASE/")" = 200 ] && ok "portail : HTTP 200" || ko "portail"
  curl -s "$BASE/" | grep -q "Groupe $GROUPE" && ok "la page affiche « Groupe $GROUPE »" || ko "numéro de groupe absent de la page"
  run curl -i "$BASE/sante"
  [ "$(code "$BASE/sante")" = 200 ] && [ "$(curl -s "$BASE/sante")" = OK ] && ok "/sante : 200 et OK" || ko "/sante"
  echo; echo "\$ curl -s -o /dev/null -D - -H 'Host: db.localhost' $BASE/"
  curl -s -o /dev/null -D - -H 'Host: db.localhost' "$BASE/"
  curl -s -H 'Host: db.localhost' "$BASE/" | grep -qi adminer && ok "db.localhost : écran Adminer" || ko "db.localhost"
  getent hosts db.localhost >/dev/null && ok "db.localhost se résout sur cette machine" \
    || echo "  [INFO] db.localhost ne se résout pas : ajouter 127.0.0.1 db.localhost à /etc/hosts"
}

test_b() {
  echo "=== Test B : répartition ==="
  echo; echo "\$ 10 requêtes curl -si $BASE/ (en-tête X-Served-By)"
  res=$(for _ in $(seq 1 10); do serveur; done)
  echo "$res"
  na=$(echo "$res" | grep -c '^web-a$'); nb=$(echo "$res" | grep -c '^web-b$')
  echo "web-a : $na   web-b : $nb"
  [ "$na" -gt 0 ] && [ "$nb" -gt 0 ] && ok "les deux serveurs répondent (web-a=$na, web-b=$nb)" || ko "répartition absente"
  echo; echo "\$ docker compose logs gateway (lignes de requêtes)"
  docker compose logs --no-log-prefix --tail 40 gateway | grep 'path='
  echo; echo "Correspondance adresse IP -> serveur :"
  docker inspect -f '{{.Name}} {{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$(cid web-a)" "$(cid web-b)"
}

test_c() {
  echo "=== Test C : réseaux et ports ==="
  for n in web_net admin_net data_net; do
    m=$(docker network inspect "${PROJET}_$n" -f '{{range .Containers}}{{.Name}}{{"\n"}}{{end}}' | grep -v '^$' | noms)
    echo "${PROJET}_$n -> $m"
    case $n in
      web_net)   att="gateway web-a web-b" ;;
      admin_net) att="adminer gateway" ;;
      data_net)  att="adminer db" ;;
    esac
    [ "$m" = "$att" ] && ok "$n contient exactement : $att" || ko "$n : attendu « $att »"
  done
  echo; echo "\$ ports publiés (docker ps)"
  docker ps --filter "label=com.docker.compose.project=$PROJET" --format 'table {{.Names}}\t{{.Ports}}'
  pub=$(docker ps --filter "label=com.docker.compose.project=$PROJET" --format '{{.Names}}|{{.Ports}}' | grep -- '->' || true)
  [ "$(echo "$pub" | grep -c .)" = 1 ] && echo "$pub" | grep -q '^gateway|127.0.0.1:8080->80' \
    && ok "seul gateway publie un port (127.0.0.1:8080->80)" || ko "ports publiés inattendus"
  rg=$(docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}}{{"\n"}}{{end}}' "$(cid gateway)" | sort)
  rd=$(docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}}{{"\n"}}{{end}}' "$(cid db)" | sort)
  echo; echo "Réseaux de gateway :"; echo "$rg"; echo "Réseaux de db :"; echo "$rd"
  [ -z "$(comm -12 <(echo "$rg") <(echo "$rd"))" ] && ok "gateway et db ne partagent aucun réseau" || ko "gateway et db partagent un réseau"
  run docker compose exec -T gateway ping -c 1 -W 2 adminer && ok "gateway joint adminer" || ko "gateway ne joint pas adminer"
  run docker compose exec -T gateway ping -c 1 -W 2 db && ko "gateway joint db (anormal)" || ok "gateway ne peut pas joindre db"
}

test_d() {
  echo "=== Test D : panne d'un serveur web ==="
  t0=$(docker inspect -f '{{.State.StartedAt}}' "$(cid gateway)")
  run docker compose stop web-a
  bons=0
  for i in $(seq 1 5); do
    sortie=$(curl -si "$BASE/" | tr -d '\r')
    c=$(echo "$sortie" | head -1 | awk '{print $2}'); s=$(echo "$sortie" | grep -i '^x-served-by' | awk '{print $2}')
    echo "requête $i : HTTP $c  X-Served-By: $s"
    [ "$c" = 200 ] && [ "$s" = web-b ] && bons=$((bons+1))
  done
  [ "$bons" = 5 ] && ok "5 requêtes : 200 depuis web-b" || ko "seulement $bons/5 réponses 200 depuis web-b"
  echo; echo "\$ docker compose logs gateway (dernières requêtes)"
  docker compose logs --no-log-prefix --tail 8 gateway | grep 'path='
  run docker compose start web-a
  attendre_sain web-a || ko "web-a ne redevient pas healthy"
  vus=""
  for _ in $(seq 1 10); do               # fail_timeout=10s : web-a peut mettre quelques secondes à revenir
    vus=$(for _ in $(seq 1 6); do serveur; done | sort -u | tr '\n' ' ')
    case "$vus" in *web-a*web-b*) break ;; esac
    sleep 2
  done
  echo "serveurs vus après redémarrage : $vus"
  case "$vus" in *web-a*web-b*) ok "web-a et web-b répondent à nouveau" ;; *) ko "web-a ne revient pas (voir README, limite connue : nginx -s reload)" ;; esac
  t1=$(docker inspect -f '{{.State.StartedAt}}' "$(cid gateway)")
  [ "$t0" = "$t1" ] && ok "gateway n'a pas été redémarré ($t1)" || ko "gateway a été redémarré"
}

test_e() {
  echo "=== Test E : panne de la base ==="
  run docker compose stop db
  [ "$(code "$BASE/")" = 200 ] && ok "le portail répond (200)" || ko "portail"
  [ "$(code "$BASE/sante")" = 200 ] && ok "/sante répond (200)" || ko "/sante"
  run docker compose exec -T adminer ping -c 1 -W 2 db && ko "adminer joint encore db" || ok "adminer ne joint plus db : une nouvelle connexion échoue"
  echo ">>> Manuel : dans Adminer (http://db.localhost:8080/), faire une NOUVELLE connexion : elle doit échouer (capture test-e-*)."
  run docker compose start db
  attendre_sain db && ok "db est de nouveau healthy" || ko "db ne redevient pas healthy"
  run docker compose exec -T adminer ping -c 1 -W 2 db && ok "adminer rejoint db" || ko "adminer ne rejoint pas db"
  run sql "SELECT CURRENT_USER(), DATABASE();" && ok "connexion SQL avec le compte de test" || ko "connexion SQL"
  echo ">>> Manuel : reconnexion dans Adminer : elle doit fonctionner (capture)."
}

test_f() {
  echo "=== Test F : persistance ==="
  # Idéalement, la table est créée dans Adminer (énoncé). Sinon, on la crée ici en secours.
  if [ "$(sql "SELECT COUNT(*) FROM verification WHERE message='Groupe $GROUPE'" 2>/dev/null)" != 1 ]; then
    echo "  [INFO] ligne absente : création en secours en ligne de commande"
    sql "CREATE TABLE IF NOT EXISTS verification (message VARCHAR(80))"
    sql "INSERT INTO verification VALUES ('Groupe $GROUPE')"
  fi
  run sql "SELECT * FROM verification;"
  run docker compose down
  run docker volume ls --filter name=db_data
  run docker compose up -d
  attendre_sain db || ko "db ne redevient pas healthy"
  n=$(sql "SELECT COUNT(*) FROM verification WHERE message='Groupe $GROUPE'" 2>/dev/null)
  run sql "SELECT * FROM verification;"
  [ "$n" -ge 1 ] 2>/dev/null && ok "la ligne « Groupe $GROUPE » est retrouvée après down puis up" || ko "ligne perdue"
}

principal() {
  local liste="${1:-all}"
  [ "$liste" = all ] && liste="a b c d e f"
  for t in $liste; do
    case $t in a|b|c|d|e|f) ;; *) echo "Test inconnu : $t (a b c d e f all)"; exit 1 ;; esac
    "test_$t" 2>&1 | tee "$OUT/test-$t.txt"
    echo
  done
  echo "================ RÉSUMÉ ================"
  echo "PASS : $(cat "$OUT"/test-*.txt | grep -c '\[PASS\]')    FAIL : $(cat "$OUT"/test-*.txt | grep -c '\[FAIL\]')"
  grep -h '\[FAIL\]' "$OUT"/test-*.txt || echo "Aucun échec."
}

principal "${1:-all}"
