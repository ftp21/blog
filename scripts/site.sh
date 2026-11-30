#!/usr/bin/env bash
# Gestione del sito in locale.
# Usato dai task di VS Code (.vscode/tasks.json) e da launch.json,
# ma funziona anche da terminale:
#   ./scripts/site.sh open
set -euo pipefail

cd "$(dirname "$0")/.."

PORT="${HUGO_PORT:-1313}"
BIND="${HUGO_BIND:-0.0.0.0}"
URL="http://localhost:$PORT/"
RUN_DIR=".hugo-dev"
PID_FILE="$RUN_DIR/server.pid"
LOG_FILE="$RUN_DIR/server.log"

# Opzioni comuni al server di sviluppo.
# --poll: file watching affidabile anche su bind mount Windows/macOS.
server_opts=(
  server -D
  --bind "$BIND" --port "$PORT"
  --disableFastRender --poll 700ms
  --baseURL "$URL" --appendPort=false
)

die() { printf 'Errore: %s\n' "$1" >&2; exit 1; }

require_hugo() {
  command -v hugo >/dev/null 2>&1 \
    || die "hugo non trovato nel PATH. Apri la cartella nel dev container (Reopen in Container) oppure usa 'docker compose up'."
}

require_theme() {
  [ -f themes/hugo-blog-awesome/theme.toml ] \
    || die "tema mancante. Esegui: bash scripts/setup.sh"
}

# --- Apertura di URL e file sulla macchina fisica -----------------------
#
# Dentro un dev container il browser NON e' installato: le richieste vanno
# inoltrate all'host. VS Code lo fa in due modi, entrambi gestiti qui:
#   - $BROWSER punta a .../bin/helpers/browser.sh (chiama --openExternal)
#   - la CLI remota .../bin/remote-cli/code accetta --open-external
# Nota: /usr/local/bin/code e' solo uno shim che cerca un altro 'code' nel
# PATH, quindi va verificato con --version prima di fidarsi.

vscode_cli() {
  local cli
  if [ -n "${BROWSER:-}" ]; then
    cli="$(dirname "$(dirname "$BROWSER")")/remote-cli/code"
    if [ -x "$cli" ]; then printf '%s' "$cli"; return 0; fi
  fi
  if command -v code >/dev/null 2>&1 && code --version >/dev/null 2>&1; then
    printf 'code'; return 0
  fi
  return 0
}

open_url() {
  local url="$1" cli opener
  if [ -n "${BROWSER:-}" ] && [ -x "${BROWSER:-}" ] \
     && "$BROWSER" "$url" >/dev/null 2>&1; then
    return 0
  fi
  cli="$(vscode_cli)"
  if [ -n "$cli" ] && "$cli" --open-external "$url" >/dev/null 2>&1; then
    return 0
  fi
  for opener in xdg-open open; do
    if command -v "$opener" >/dev/null 2>&1 \
       && "$opener" "$url" >/dev/null 2>&1; then
      return 0
    fi
  done
  return 1
}

open_in_editor() {
  local file="$1" cli
  cli="$(vscode_cli)"
  [ -n "$cli" ] || return 0
  "$cli" --reuse-window "$file" >/dev/null 2>&1 || true
}

# PID del server se e' davvero in esecuzione, altrimenti stringa vuota
# (rimuove il pid file rimasto da un processo morto).
running_pid() {
  [ -f "$PID_FILE" ] || return 0
  local pid
  pid="$(cat "$PID_FILE" 2>/dev/null || true)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    printf '%s' "$pid"
  else
    rm -f "$PID_FILE"
  fi
}

cmd_start() {
  local do_open=0
  [ "${1:-}" = "--open" ] && do_open=1

  require_hugo
  require_theme

  local pid
  pid="$(running_pid)"
  if [ -n "$pid" ]; then
    echo "Il server e' gia' attivo (PID $pid) su $URL"
    [ "$do_open" -eq 1 ] && cmd_open_browser
    return 0
  fi

  mkdir -p "$RUN_DIR"
  : > "$LOG_FILE"
  nohup hugo "${server_opts[@]}" >> "$LOG_FILE" 2>&1 &
  pid=$!
  echo "$pid" > "$PID_FILE"

  # Attende che il server risponda (max ~15s) per segnalare subito gli errori.
  local i started=0
  for i in $(seq 1 60); do
    if ! kill -0 "$pid" 2>/dev/null; then
      rm -f "$PID_FILE"
      echo "--- log ---"
      cat "$LOG_FILE"
      die "il server si e' chiuso durante l'avvio."
    fi
    if grep -qi "Web Server is available" "$LOG_FILE" 2>/dev/null; then
      started=1
      break
    fi
    sleep 0.25
  done

  if [ "$started" -eq 1 ]; then
    echo "Server avviato (PID $pid) su $URL"
    echo "Log: $LOG_FILE   (./scripts/site.sh logs)"
  else
    echo "Server avviato (PID $pid), ma non ha ancora confermato la porta $PORT."
    echo "Controlla il log: $LOG_FILE"
  fi

  [ "$do_open" -eq 1 ] && cmd_open_browser
  return 0
}

cmd_stop() {
  local pid
  pid="$(running_pid)"
  if [ -z "$pid" ]; then
    echo "Nessun server attivo."
    return 0
  fi

  kill "$pid" 2>/dev/null || true
  local i
  for i in $(seq 1 40); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.25
  done
  if kill -0 "$pid" 2>/dev/null; then
    echo "Il server non ha risposto a SIGTERM, uso SIGKILL."
    kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$PID_FILE"
  echo "Server fermato (PID $pid)."
}

cmd_restart() { cmd_stop; cmd_start "${1:-}"; }

cmd_status() {
  local pid
  pid="$(running_pid)"
  if [ -n "$pid" ]; then
    echo "attivo - PID $pid - $URL"
  else
    echo "fermo"
    return 1
  fi
}

# Apre il sito nel browser della macchina fisica, avviando prima il server
# se non e' attivo: e' il comando "one click" (default di Ctrl+Shift+B).
cmd_open() {
  local pid
  pid="$(running_pid)"
  [ -n "$pid" ] || cmd_start
  cmd_open_browser
}

cmd_open_browser() {
  if open_url "$URL"; then
    echo "Apro $URL nel browser."
  else
    echo "Non riesco ad aprire il browser automaticamente."
    echo "Apri a mano: $URL"
  fi
}

# Server in primo piano con log verboso: utile per capire errori di template,
# risorse mancanti o partial non usati. Ctrl+C per uscire.
cmd_debug() {
  require_hugo
  require_theme

  local pid
  pid="$(running_pid)"
  if [ -n "$pid" ]; then
    echo "Fermo prima il server in background (PID $pid)."
    cmd_stop
  fi

  echo "Server di debug su $URL (Ctrl+C per uscire)"
  exec hugo "${server_opts[@]}" \
    --buildFuture --buildExpired \
    --logLevel debug \
    --printPathWarnings --printUnusedTemplates --templateMetrics
}

cmd_logs() {
  [ -f "$LOG_FILE" ] || die "nessun log: il server non e' mai stato avviato con 'start'."
  tail -n 100 -f "$LOG_FILE"
}

cmd_build() {
  require_hugo
  require_theme
  # --cleanDestinationDir: evita che file rinominati/cancellati restino
  # orfani in public/ da una build precedente.
  hugo --gc --minify --cleanDestinationDir
  echo "Build completata in public/"
}

cmd_clean() {
  rm -rf public resources/_gen .hugo_build.lock
  echo "Rimossi: public/, resources/_gen/, .hugo_build.lock"
}

# --- Creazione articoli -------------------------------------------------

# Escape per una stringa dentro i doppi apici YAML.
esc_yaml() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  printf '%s' "$s"
}

# Titolo -> slug: minuscole, accenti traslitterati, il resto diventa "-".
#   "Pero', e' un Test!" -> "pero-e-un-test"
slugify() {
  printf '%s' "$1" \
    | iconv -f utf-8 -t ascii//TRANSLIT 2>/dev/null \
    | tr '[:upper:]' '[:lower:]' \
    | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'
}

# "hugo, linux" -> tags: ["hugo", "linux"]
build_tags_line() {
  local raw="$1" out="" t
  local IFS=','
  read -ra parts <<< "$raw"
  for t in "${parts[@]}"; do
    t="$(printf '%s' "$t" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    [ -n "$t" ] || continue
    out+="${out:+, }\"$(esc_yaml "$t")\""
  done
  printf 'tags: [%s]' "$out"
}

# Sostituisce la prima riga che inizia con $2 nel front matter di $1.
# Il valore passa da una variabile d'ambiente perche' awk -v
# interpreterebbe le sequenze di escape (\" diventerebbe ").
replace_fm_line() {
  local file="$1" key="$2" newline="$3" tmp
  tmp="$(mktemp)"
  FM_LINE="$newline" awk -v key="$key" '
    !done && index($0, key) == 1 { print ENVIRON["FM_LINE"]; done = 1; next }
    { print }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

cmd_new() {
  require_hugo

  local title="" slug="" tags="" published=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --slug)      slug="${2:-}"; shift 2 ;;
      --tags)      tags="${2:-}"; shift 2 ;;
      --published) published=1; shift ;;
      -h|--help)
        cat <<'NEWUSAGE'
Uso: ./scripts/site.sh new "Titolo dell'articolo" [opzioni]

  --slug <slug>     slug personalizzato (default: ricavato dal titolo)
  --tags "a, b"     tag separati da virgola
  --published       crea l'articolo con draft: false

Esempi:
  ./scripts/site.sh new "Il mio primo post"
  ./scripts/site.sh new "Hugo in Docker" --tags "hugo, docker" --published
NEWUSAGE
        return 0 ;;
      -*) die "opzione sconosciuta: $1" ;;
      *)
        [ -z "$title" ] || die "titolo indicato piu' di una volta; usa gli apici: new \"Il mio post\""
        title="$1"; shift ;;
    esac
  done

  [ -n "$title" ] || die 'manca il titolo. Uso: ./scripts/site.sh new "Il mio primo post"'
  [ -n "$slug" ] || slug="$(slugify "$title")"
  [ -n "$slug" ] || die "dal titolo non si ricava uno slug valido: indicane uno con --slug"

  local file="content/posts/$slug/index.md"
  [ -e "$file" ] && die "esiste gia': $file"

  # Hugo crea il file dall'archetipo archetypes/posts.md
  hugo new content "$file" >/dev/null

  # Il titolo esatto (maiuscole, accenti, punteggiatura) sostituisce quello
  # che l'archetipo ricava dallo slug.
  replace_fm_line "$file" "title:" "title: \"$(esc_yaml "$title")\""
  [ -n "$tags" ] && replace_fm_line "$file" "tags:" "$(build_tags_line "$tags")"
  [ "$published" -eq 1 ] && replace_fm_line "$file" "draft:" "draft: false"

  echo "Creato: $file"
  echo "  titolo: $title"
  [ -n "$tags" ] && echo "  tag:    $tags"
  if [ "$published" -eq 1 ]; then
    echo "  stato:  pubblicato (draft: false)"
  else
    echo "  stato:  bozza (draft: true) - visibile con 'start'/'debug', esclusa dalla build"
  fi
  echo "Immagini e allegati: mettili in content/posts/$slug/ e linkali con ![](nome.jpg)"

  open_in_editor "$file"
}

usage() {
  cat <<'USAGE'
Uso: ./scripts/site.sh <comando>

  open          avvia il server (se serve) e apre il sito nel browser
  start         avvia il server di sviluppo in background (bozze incluse)
                 --open  apre anche il browser
  stop          ferma il server avviato con 'start'
  restart       stop + start (accetta --open)
  status        mostra se il server e' attivo
  debug         server in primo piano con log verboso (Ctrl+C per uscire)
  logs          segue il log del server in background
  build         build di produzione in public/ (hugo --gc --minify)
  clean         rimuove public/, resources/_gen/ e .hugo_build.lock
  new "Titolo"  crea un nuovo articolo (vedi: new --help)

Variabili: HUGO_PORT (default 1313), HUGO_BIND (default 0.0.0.0)
USAGE
}

case "${1:-}" in
  open)    cmd_open ;;
  start)   shift; cmd_start "${1:-}" ;;
  stop)    cmd_stop ;;
  restart) shift; cmd_restart "${1:-}" ;;
  status)  cmd_status ;;
  debug)   cmd_debug ;;
  logs)    cmd_logs ;;
  build)   cmd_build ;;
  clean)   cmd_clean ;;
  new)     shift; cmd_new "$@" ;;
  ""|-h|--help|help) usage ;;
  *) usage; die "comando sconosciuto: $1" ;;
esac
