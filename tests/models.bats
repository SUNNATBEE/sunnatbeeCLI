#!/usr/bin/env bats
# models.bats — bepul kodlash modellari katalogi, `--models`/`--model` va router boshqaruvi.
# Haqiqiy tarmoq yo'q: Ollama tekshiruvi o'chiq (AIDEVIX_MODELS_NO_PROBE=1).

load test_helper

MODELS_CONF="$PROJECT_ROOT/config/models.conf"

setup() {
  setup_env
  export AI_PULT_CONFIG="$FIXTURE_CONFIG"
  export AIDEVIX_LANG=en
  export AIDEVIX_MODELS_NO_PROBE=1
  export AIDEVIX_ROUTER_NO_START=1
  export COLUMNS=100
  unset OPENROUTER_API_KEY NVIDIA_API_KEY AIDEVIX_MODELS_CONF OPENAI_BASE_URL OPENAI_API_BASE OPENAI_API_KEY OPENAI_MODEL
  STATE="$XDG_STATE_HOME/ai-cli"
}

# --- config/models.conf validatsiyasi -------------------------------------
@test "models.conf: har bir model qatorida aniq 7 maydon" {
  local line n bad=0
  while IFS= read -r line; do
    case "$line" in ''|\#*) continue ;; esac
    n=$(printf '%s' "$line" | awk -F'|' '{print NF}')
    [ "$n" -eq 7 ] || { echo "maydon soni $n: $line"; bad=1; }
  done <"$MODELS_CONF"
  [ "$bad" -eq 0 ]
}

@test "models.conf: ID'lar noyob" {
  local dups
  dups="$(grep -vE '^[[:space:]]*(#|$)' "$MODELS_CONF" | cut -d'|' -f1 | sort | uniq -d)"
  [ -z "$dups" ]
}

@test "models.conf: provayderlar faqat ma'lum (#@provider) va PRIORITY raqam" {
  local known p prio line
  known="$(grep '^#@provider' "$MODELS_CONF" | sed 's/^#@provider *//' | cut -d'|' -f1)"
  [[ "$known" == *openrouter* && "$known" == *nvidia* && "$known" == *ollama* ]]
  while IFS= read -r line; do
    case "$line" in ''|\#*) continue ;; esac
    p="$(printf '%s' "$line" | cut -d'|' -f2)"
    prio="$(printf '%s' "$line" | cut -d'|' -f6)"
    grep -qx "$p" <<<"$known" || { echo "noma'lum provayder: $p"; return 1; }
    [[ "$prio" =~ ^[0-9]+$ ]] || { echo "PRIORITY raqam emas: $line"; return 1; }
  done <"$MODELS_CONF"
}

@test "models.conf: tekshirilgan model identifikatorlari bor, Ollama eng oxirida" {
  for m in 'nvidia/nemotron-3-ultra-550b-a55b:free' 'z-ai/glm-5.3:free' 'qwen/qwen4-35b-a3b' \
           'moonshotai/kimi-k3.1-pro' 'minimaxai/minimax-m3.1-flash' 'qwen3-coder' 'nvidia/nemotron-3.5-super-vl:free' 'google/gemma-4-31b-it:free'; do
    grep -q "|$m|" "$MODELS_CONF" || { echo "yo'q: $m"; return 1; }
  done
  ! grep -q 'kimi-k2.7-code' "$MODELS_CONF" || { echo "kimi-k2.7-code cloud-only: olib tashlanishi kerak"; return 1; }
  local last
  last="$(grep -vE '^[[:space:]]*(#|$)' "$MODELS_CONF" | sort -t'|' -k6,6n | tail -1 | cut -d'|' -f2)"
  [ "$last" = "ollama" ]
}

# --- --models --list ------------------------------------------------------
@test "--models --list: jadval STDOUT'ga, Auto birinchi, kalit yo'q = needs key" {
  run bash "$SELECTOR" --models --list
  [ "$status" -eq 0 ]
  [[ "$output" == *"nemotron-ultra"* ]]
  [[ "$output" == *"needs key"* ]]
  [[ "$output" == *"OPENROUTER_API_KEY"* ]]
  # birinchi ma'lumot qatori — auto
  [[ "$(sed -n 2p <<<"$output")" == *"auto"* ]]
}

@test "--models --list: kalit bor provayder 'ready' bo'ladi" {
  OPENROUTER_API_KEY=x run bash "$SELECTOR" --models --list
  [ "$status" -eq 0 ]
  local l; l="$(grep -E '^ +  +nemotron-ultra ' <<<"$output" | head -1)"
  [[ "$l" == *ready* ]]
  [[ "$(grep -E ' kimi-k3 ' <<<"$output")" == *"needs key"* ]]
}

@test "aidevix models (alias) --models bilan bir xil" {
  run bash "$SELECTOR" models --list
  [ "$status" -eq 0 ]
  [[ "$output" == *"glm-5"* ]]
}

# --- --model saqlanishi ---------------------------------------------------
@test "--model: tanlovni \$STATE_DIR/model ga yozadi" {
  run bash "$SELECTOR" --model glm-5
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/model")" = "glm-5" ]
  run bash "$SELECTOR" --model auto
  [ "$(cat "$STATE/model")" = "auto" ]
}

@test "--model off: tanlovni o'chiradi" {
  bash "$SELECTOR" --model auto
  [ -f "$STATE/model" ]
  run bash "$SELECTOR" --model off
  [ "$status" -eq 0 ]
  [ ! -f "$STATE/model" ]
}

@test "--model: noma'lum ID -> exit 2, fayl yozilmaydi" {
  run bash "$SELECTOR" --model no-such-model
  [ "$status" -eq 2 ]
  [ ! -f "$STATE/model" ]
}

@test "--model: argumentsiz -> exit 2" {
  run bash "$SELECTOR" --model
  [ "$status" -eq 2 ]
}

# --- Menyu kadri (AIDEVIX_UI_DUMP) ----------------------------------------
@test "menyu kadri: birinchi qator Avto (router), holat va kalit ko'rsatmasi" {
  AIDEVIX_UI_DUMP=1 run bash "$SELECTOR" --models
  [ "$status" -eq 0 ]
  [[ "$output" == *"free coding models"* ]]
  local first; first="$(grep -m1 -E 'Auto \(router\)|Nemotron' <<<"$output")"
  [[ "$first" == *"Auto (router)"* ]]
  [[ "$output" == *"needs key"* ]]
  [[ "$output" == *"Off (agent's own model)"* ]]
  # kursor Avto'da: kerakli kalit nomlari ko'rsatiladi
  [[ "$output" == *"OPENROUTER_API_KEY"* ]]
}

@test "menyu kadri: tanlangan model qatoriga kursor tushadi, kalit va havola chiqadi" {
  bash "$SELECTOR" --model nemotron-ultra
  AIDEVIX_UI_DUMP=1 run bash "$SELECTOR" --models
  [ "$status" -eq 0 ]
  [[ "$output" == *"export OPENROUTER_API_KEY=..."* ]]
  [[ "$output" == *"https://openrouter.ai/keys"* ]]
}

@test "menyu kadri: kalit bor -> ready" {
  NVIDIA_API_KEY=x OPENROUTER_API_KEY=y AIDEVIX_UI_DUMP=1 run bash "$SELECTOR" --models
  [ "$status" -eq 0 ]
  [[ "$output" != *"needs key"* ]]
  [[ "$output" == *"ready"* ]]
}

@test "menyu kadri: ascii pog'onada faqat ASCII" {
  AIDEVIX_ICONS=ascii AIDEVIX_UI_DUMP=1 run bash "$SELECTOR" --models
  [ "$status" -eq 0 ]
  ! printf '%s' "$output" | LC_ALL=C grep -q '[^[:print:][:space:]]'
}

@test "menyu kadri: tor terminalda (40 ustun) qatorlar sig'adi" {
  COLUMNS=40 AIDEVIX_UI_DUMP=1 run bash "$SELECTOR" --models
  [ "$status" -eq 0 ]
  local line
  while IFS= read -r line; do
    [ "${#line}" -le 40 ] || { echo "uzun (${#line}): $line"; return 1; }
  done <<<"$output"
}

@test "raqamli menyu (TTY yo'q): tanlov saqlanadi" {
  run bash -c 'echo 2 | bash "$0" --models' "$SELECTOR"
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/model")" = "nemotron-ultra" ]
}

@test "raqamli menyu: ENTER = bekor, fayl yozilmaydi" {
  run bash -c 'echo "" | bash "$0" --models' "$SELECTOR"
  [ "$status" -eq 0 ]
  [ ! -f "$STATE/model" ]
}

# --- Foydalanuvchi override'i ---------------------------------------------
@test "user models.conf: yangi model qo'shiladi, bir xil ID ustidan yoziladi" {
  mkdir -p "$HOME/.config/ai-cli"
  cat >"$HOME/.config/ai-cli/models.conf" <<'CONF'
my-model|ollama|mine:7b|My Local|32k|5|mening modelim
glm-5|openrouter|z-ai/glm-5.3:free|GLM Custom|1M|1|override
CONF
  run bash "$SELECTOR" --models --list
  [ "$status" -eq 0 ]
  [[ "$output" == *"my-model"* ]]
  [[ "$output" == *"GLM Custom"* ]]
  # priority 1 -> eng birinchi katalog qatori (auto'dan keyin)
  [[ "$(sed -n 3p <<<"$output")" == *"glm-5"* ]]
}

# --- usage / completion / man ---------------------------------------------
@test "--help (en) --models, --model, --router'ni eslatadi" {
  run bash "$SELECTOR" --help
  [[ "$output" == *"--models"* && "$output" == *"--model ID"* && "$output" == *"--router"* ]]
}

@test "--help (uz) --models, --model, --router'ni eslatadi" {
  AIDEVIX_LANG=uz run bash "$SELECTOR" --help
  [[ "$output" == *"--models"* && "$output" == *"--model ID"* && "$output" == *"--router"* ]]
}

@test "completion: bash/zsh/fish va man --models/--router'ni biladi" {
  for f in completions/aidevix.bash completions/_aidevix completions/aidevix.fish man/aidevix.1; do
    grep -q -- "models" "$PROJECT_ROOT/$f" || { echo "yo'q: $f (models)"; return 1; }
    grep -q -- "router" "$PROJECT_ROOT/$f" || { echo "yo'q: $f (router)"; return 1; }
  done
}

@test "completion (bash): --router keyin start/stop/status/logs taklif qiladi" {
  run bash -c '
    source "'"$PROJECT_ROOT"'/completions/aidevix.bash"
    COMP_WORDS=(aidevix --router ""); COMP_CWORD=2
    _ai_complete; printf "%s\n" "${COMPREPLY[*]}"'
  [[ "$output" == *"start"* && "$output" == *"logs"* ]]
}

@test "completion (bash): --model keyin model ID'larini taklif qiladi" {
  run bash -c '
    source "'"$PROJECT_ROOT"'/completions/aidevix.bash"
    COMP_WORDS=(aidevix --model ""); COMP_CWORD=2
    _ai_complete; printf "%s\n" "${COMPREPLY[*]}"'
  [[ "$output" == *"auto"* && "$output" == *"nemotron-ultra"* ]]
}

# --- Agentga ulash --------------------------------------------------------
@test "tafsilot: model tanlanmasa 'model' qatori YO'Q (xulq o'zgarmaydi)" {
  load_selector
  AIDEVIX_SEL_MODEL=""
  detail_lines "Q" "d" "qwen" "qwen" "i" "AI" installed "a" "u" free x 60
  [[ "${DETAIL[*]}" != *"model"* ]]
}

@test "tafsilot: model tanlansa qwen/aider = ha, boshqalar = yo'q" {
  load_selector
  AIDEVIX_SEL_MODEL="auto"
  detail_lines "Q" "d" "qwen" "qwen" "i" "AI" installed "a" "u" free x 60
  [[ "${DETAIL[*]}" == *"yes (auto)"* ]]
  detail_lines "C" "d" "claude" "claude" "i" "AI" installed "a" "u" free x 60
  [[ "${DETAIL[*]}" == *"model"* && "${DETAIL[*]}" != *"yes"* ]]
}

@test "apply_model_to_launch: model yo'q -> hech narsa o'zgarmaydi" {
  load_selector
  local cmd="aider"
  apply_model_to_launch aider cmd
  [ "$cmd" = "aider" ]
  [ -z "${OPENAI_BASE_URL:-}" ]
  [ -z "${OPENAI_API_KEY:-}" ]
}

@test "apply_model_to_launch: model bor + qwen -> OPENAI_* muhiti, buyruq o'zgarmaydi" {
  load_selector
  model_set auto
  local cmd="qwen"
  AIDEVIX_ROUTER_PORT=4999 apply_model_to_launch qwen cmd
  [ "$OPENAI_BASE_URL" = "http://127.0.0.1:4999/v1" ]
  [ "$OPENAI_API_BASE" = "http://127.0.0.1:4999/v1" ]
  [ "$OPENAI_API_KEY" = "aidevix-local" ]
  [ "$OPENAI_MODEL" = "auto" ]
  [ "$cmd" = "qwen --auth-type openai" ]
}

@test "apply_model_to_launch: qwen uchun OPENAI_WIRE_API/QWEN_OAUTH olib tashlanadi" {
  load_selector
  model_set auto
  export OPENAI_WIRE_API=responses QWEN_OAUTH=1
  local cmd="qwen"
  apply_model_to_launch qwen cmd
  [ -z "${OPENAI_WIRE_API:-}" ]
  [ -z "${QWEN_OAUTH:-}" ]
}

@test "apply_model_to_launch: router tokeni OPENAI_API_KEY bo'ladi" {
  load_selector
  model_set auto
  mkdir -p "$STATE"
  printf 'tok-abc123' > "$STATE/router.token"
  local cmd="qwen"
  apply_model_to_launch qwen cmd
  [ "$OPENAI_API_KEY" = "tok-abc123" ]
}

@test "apply_model_to_launch: aider -> --model openai/<model> qo'shiladi" {
  load_selector
  model_set glm-5
  local cmd="aider"
  apply_model_to_launch aider cmd
  [ "$cmd" = "aider --model openai/glm-5 --no-show-model-warnings" ]
}

@test "apply_model_to_launch: mos bo'lmagan agentga TEGILMAYDI" {
  load_selector
  model_set auto
  export OPENAI_API_KEY="user-own"
  local cmd="codex"
  apply_model_to_launch codex cmd
  [ "$OPENAI_API_KEY" = "user-own" ]
  [ "$cmd" = "codex" ]
}

# --- Router boshqaruvi ----------------------------------------------------
@test "--router: start/status/stop hayot sikli (idempotent)" {
  command -v node >/dev/null 2>&1 || skip "node yo'q"
  unset AIDEVIX_ROUTER_NO_START
  export AIDEVIX_ROUTER_PORT=$(( 20000 + RANDOM % 20000 ))
  run bash "$SELECTOR" --router status
  [ "$status" -eq 1 ]
  run bash "$SELECTOR" --router start
  [ "$status" -eq 0 ]
  run bash "$SELECTOR" --router start
  [ "$status" -eq 0 ]
  [[ "$output" == *"already running"* ]]
  run bash "$SELECTOR" --router status
  [ "$status" -eq 0 ]
  [[ "$output" == *"nemotron-ultra"* ]]
  run bash "$SELECTOR" --router stop
  [ "$status" -eq 0 ]
  run bash "$SELECTOR" --router status
  [ "$status" -eq 1 ]
}

@test "--router: eskirgan pidfile (PID qayta ishlatilgan) — stop begona jarayonni O'LDIRMAYDI" {
  command -v node >/dev/null 2>&1 || skip "node yo'q"
  unset AIDEVIX_ROUTER_NO_START
  export AIDEVIX_ROUTER_PORT=$(( 20000 + RANDOM % 20000 ))
  sleep 60 &
  local victim=$!
  mkdir -p "$STATE"
  printf '%s %s' "$victim" "$AIDEVIX_ROUTER_PORT" > "$STATE/router.pid"
  run bash "$SELECTOR" --router stop
  [ "$status" -eq 0 ]
  kill -0 "$victim"
  [ ! -e "$STATE/router.pid" ]
  printf '%s %s' "$victim" "$AIDEVIX_ROUTER_PORT" > "$STATE/router.pid"
  run bash "$SELECTOR" --router status
  [ "$status" -eq 1 ]
  kill "$victim" 2>/dev/null || true
}

@test "--router start: port band bo'lsa tez va aniq xato bilan to'xtaydi" {
  command -v node >/dev/null 2>&1 || skip "node yo'q"
  unset AIDEVIX_ROUTER_NO_START
  export AIDEVIX_ROUTER_PORT=$(( 20000 + RANDOM % 20000 ))
  node -e 'require("http").createServer(()=>{}).listen(+process.argv[1],"127.0.0.1")' "$AIDEVIX_ROUTER_PORT" &
  local blocker=$!
  sleep 0.5
  local t0=$SECONDS
  run bash "$SELECTOR" --router start
  kill "$blocker" 2>/dev/null || true
  [ "$status" -eq 1 ]
  [[ "$output" == *"failed to start"* ]]
  [ $(( SECONDS - t0 )) -le 4 ]
}

@test "--router: restart ishlaydi, status kalit farqini aytadi" {
  command -v node >/dev/null 2>&1 || skip "node yo'q"
  unset AIDEVIX_ROUTER_NO_START
  export AIDEVIX_ROUTER_PORT=$(( 20000 + RANDOM % 20000 ))
  run bash "$SELECTOR" --router start
  [ "$status" -eq 0 ]
  NVIDIA_API_KEY=late run bash "$SELECTOR" --router status
  [[ "$output" == *"NVIDIA_API_KEY"* && "$output" == *"--router restart"* ]]
  NVIDIA_API_KEY=late run bash "$SELECTOR" --router restart
  [ "$status" -eq 0 ]
  NVIDIA_API_KEY=late run bash "$SELECTOR" --router status
  [[ "$output" != *"NOT in the running router"* ]]
  local tok1; tok1="$(cat "$STATE/router.token")"
  run bash "$SELECTOR" --router stop
  [ -f "$STATE/router.token" ]          # token saqlanadi (ochiq agentlar ishlashda davom etadi)
  NVIDIA_API_KEY=late run bash "$SELECTOR" --router start
  [ "$(cat "$STATE/router.token")" = "$tok1" ]   # restart tokenni qayta ishlatadi
  run bash "$SELECTOR" --router stop
}

@test "--router status: token mos kelmasa crash-panelsiz exit 1" {
  command -v node >/dev/null 2>&1 || skip "node yo'q"
  unset AIDEVIX_ROUTER_NO_START
  export AIDEVIX_ROUTER_PORT=$(( 20000 + RANDOM % 20000 ))
  run bash "$SELECTOR" --router start
  [ "$status" -eq 0 ]
  printf 'wrong-token' > "$STATE/router.token"
  run bash "$SELECTOR" --router status
  [ "$status" -eq 1 ]
  [[ "$output" != *"npm i -g"* && "$output" != *"--update"* ]]
  run bash "$SELECTOR" --router stop
}

# pty orqali: bitta write'da bir nechta klavisha / Ctrl+J
pty_menu() {   # pty_menu <baytlar (python literal)>
  python3 - "$SELECTOR" "$1" <<'PY'
import pty, os, select, sys, time
sel, keys = sys.argv[1], eval(sys.argv[2])
pid, fd = pty.fork()
if pid == 0:
    os.environ['COLUMNS'] = '90'
    os.execvp('bash', ['bash', sel, '--models'])
def rd(t=0.6):
    while select.select([fd], [], [], t)[0]:
        try:
            if not os.read(fd, 65536): break
        except OSError: break
rd(1.5)
os.write(fd, keys)
rd(1.5)
os.waitpid(pid, 0)
PY
}

@test "menyu (pty): bitta write'dagi ketma-ket klavishalar (ESC[B ESC[B ENTER) hammasi ishlaydi" {
  command -v python3 >/dev/null 2>&1 || skip "python3 yo'q"
  pty_menu "b'\x1b[B\x1b[B\r'"
  [ "$(cat "$STATE/model")" = "kimi-k3" ]
}

@test "menyu (pty): Ctrl+J (\\n) = Enter, bekor emas" {
  command -v python3 >/dev/null 2>&1 || skip "python3 yo'q"
  pty_menu "b'j\n'"
  [ "$(cat "$STATE/model")" = "nemotron-ultra" ]
}

@test "menyu (pty): q bekor qiladi, fayl yozilmaydi" {
  command -v python3 >/dev/null 2>&1 || skip "python3 yo'q"
  pty_menu "b'jq'"
  [ ! -f "$STATE/model" ]
}

@test "models.conf: CRLF satr oxirlari (Windows) to'g'ri o'qiladi" {
  printf 'crlf-model|ollama|crlf:1b|CRLF Model|8k|1|desc\r\n' > "$BATS_TEST_TMPDIR/crlf.conf"
  printf '#@provider ollama|http://localhost:11434/v1||https://ollama.com\r\n' >> "$BATS_TEST_TMPDIR/crlf.conf"
  AIDEVIX_MODELS_CONF="$BATS_TEST_TMPDIR/crlf.conf" run bash "$SELECTOR" --models --list
  [ "$status" -eq 0 ]
  [[ "$output" == *"crlf-model"* && "$output" == *"CRLF Model"* ]]
  AIDEVIX_MODELS_CONF="$BATS_TEST_TMPDIR/crlf.conf" run bash "$SELECTOR" --model crlf-model
  [ "$status" -eq 0 ]
  [ "$(cat "$STATE/model")" = "crlf-model" ]
}

@test "menyu: Auto qatori ikkita alohida export qatori beradi (yaroqli shell)" {
  AIDEVIX_UI_DUMP=1 run bash "$SELECTOR" --models
  [[ "$output" == *"export OPENROUTER_API_KEY=..."* ]]
  [[ "$output" == *"export NVIDIA_API_KEY=..."* ]]
  [[ "$output" != *" | NVIDIA"* ]]
}

@test "menyu va jadval: (lokal) inglizchaga o'giriladi" {
  AIDEVIX_UI_DUMP=1 run bash "$SELECTOR" --models
  [[ "$output" == *"(local)"* && "$output" != *"(lokal)"* ]]
  run bash "$SELECTOR" --models --list
  [[ "$output" == *"(local)"* && "$output" != *"(lokal)"* ]]
}

@test "--models --list (uz): KONTEKST sarlavhasi ustundan oshmaydi" {
  AIDEVIX_LANG=uz run bash "$SELECTOR" --models --list
  local hdr; hdr="$(sed -n 1p <<<"$output")"
  [[ "$hdr" =~ KONTEKST\ +HOLAT ]]
}

@test "--router: noma'lum buyruq -> exit 2" {
  run bash "$SELECTOR" --router bogus
  [ "$status" -eq 2 ]
}

# --- Ollama probe (curl stub) ---------------------------------------------
stub_curl() {   # stub_curl <stdout> <exit-kodi>
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\nprintf '"'"'%%b'"'"' "%s"\nexit %s\n' "$1" "$2" > "$BATS_TEST_TMPDIR/bin/curl"
  chmod +x "$BATS_TEST_TMPDIR/bin/curl"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  unset AIDEVIX_MODELS_NO_PROBE
}

@test "ollama probe: band Ollama (ulanish bor, /api/tags timeout) 'local' bo'ladi, 'ollama off' emas" {
  stub_curl '\n000 0.000812' 28
  AIDEVIX_UI_DUMP=1 run bash "$SELECTOR" --models
  [[ "$output" != *"ollama off"* && "$output" != *"not pulled"* ]]
  [[ "$output" == *"Qwen3 Coder (local)"*"local"* ]]
}

@test "ollama probe: ulanish yo'q (connect xatosi) -> 'ollama off'" {
  stub_curl '\n000 0.000000' 7
  AIDEVIX_UI_DUMP=1 run bash "$SELECTOR" --models
  [[ "$output" == *"ollama off"* ]]
}

@test "ollama probe: ro'yxat keldi, model yuklanmagan -> 'not pulled'; yuklangan -> 'local'" {
  stub_curl '{"models":[{"name":"qwen3-coder:latest"}]}\n200 0.001' 0
  run bash "$SELECTOR" --models --list
  [[ "$(grep -E ' qwen3-coder ' <<<"$output")" == *local* ]]
  [[ "$(grep -E ' qwen3-coder-next ' <<<"$output")" == *"not pulled"* ]]
}

@test "ollama probe: 11434'da boshqa xizmat HTTP xato (404) qaytarsa -> 'ollama off'" {
  stub_curl '<html>nope</html>\n404 0.000500' 0
  AIDEVIX_UI_DUMP=1 run bash "$SELECTOR" --models
  [[ "$output" == *"ollama off"* ]]
  [[ "$output" != *"Qwen3 Coder (local)"*"  local"* ]]
}
