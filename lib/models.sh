#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034  # ai-selector.sh/ui.sh o'zgaruvchilari (STATE_DIR, ICO, UI_*, ...)
#
# lib/models.sh — bepul KODLASH modellari: katalog (config/models.conf), model
# menyusi (`aidevix --models`) va avtomatik fallback router'ini (bin/aidevix-router.js)
# boshqarish (`aidevix --router start|stop|status|logs`).
#
# Bu fayl ai-selector.sh tomonidan `source` qilinadi (STATE_DIR, PROJECT_ROOT,
# t(), ui_* va atomic_write shu yerda tayyor bo'lishi shart).

REPO_MODELS_CONF="$PROJECT_ROOT/config/models.conf"
USER_MODELS_CONF="$HOME/.config/ai-cli/models.conf"
# Tanlangan model: "auto" yoki katalog ID'si. Fayl YO'Q = model tanlanmagan
# (agentlar avvalgidek o'z sozlamasi bilan ishlaydi — hech narsa o'zgarmaydi).
MODEL_FILE="$STATE_DIR/model"
ROUTER_JS="$PROJECT_ROOT/bin/aidevix-router.js"
ROUTER_PID_FILE="$STATE_DIR/router.pid"
ROUTER_LOG_FILE="$STATE_DIR/router.log"
ROUTER_ERR_FILE="$STATE_DIR/router.err"
# Router orqali ishlay oladigan agentlar (binary nomi bo'yicha). FAQAT ishonchli
# bilinganlar: Qwen Code OPENAI_BASE_URL/OPENAI_API_KEY/OPENAI_MODEL'ni o'qiydi,
# Aider esa `--model openai/<nom>` + OPENAI_API_BASE bilan ishlaydi. Boshqa
# agentlar uchun bayroq O'YLAB TOPILMAYDI — tafsilotda "no" deb ko'rsatiladi.
MODEL_COMPAT_AGENTS="qwen aider"

# Katalog massivlari (priority bo'yicha saralangan) va provayder jadvallari.
declare -ga M_ID=() M_PROV=() M_MODEL=() M_LABEL=() M_CTX=() M_PRIO=() M_DESC=()
declare -gA P_URL=() P_KEY=() P_SIGNUP=()
MODELS_LOADED=0
OLLAMA_UP=0
OLLAMA_TAGS=""
OLLAMA_PROBED=0
# Joriy tanlov (menyu tafsiloti/status bar uchun KESHLANADI — fork'siz o'qiladi).
AIDEVIX_SEL_MODEL=""

# model_get_v <var> — saqlangan tanlovni o'zgaruvchiga o'qiydi (fayl yo'q bo'lsa — bo'sh).
# Sof bash: `read` builtin, fork yo'q.
model_get_v() {
  local __v="$1" __x=""
  if [[ -r "$MODEL_FILE" ]]; then IFS= read -r __x <"$MODEL_FILE" || true; fi
  __x="${__x//[$'\r\n\t ']/}"
  printf -v "$__v" '%s' "$__x"
}

# models_load — katalogni (repo + foydalanuvchi) o'qib M_* massivlarini to'ldiradi.
# Bir xil ID bo'lsa FOYDALANUVCHI ustun turadi. AIDEVIX_MODELS_CONF berilsa — faqat u.
# Sof bash (fork yo'q); oxirida priority bo'yicha barqaror saralanadi.
models_load() {
  if (( MODELS_LOADED )); then return 0; fi
  M_ID=(); M_PROV=(); M_MODEL=(); M_LABEL=(); M_CTX=(); M_PRIO=(); M_DESC=()
  P_URL=(); P_KEY=(); P_SIGNUP=()
  local -a files=()
  if [[ -n "${AIDEVIX_MODELS_CONF:-}" ]]; then files=("$AIDEVIX_MODELS_CONF")
  else files=("$REPO_MODELS_CONF" "$USER_MODELS_CONF"); fi

  local f line pn pu pk ps id prov model label ctx prio desc i found
  for f in "${files[@]}"; do
    [[ -r "$f" ]] || continue
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%$'\r'}"
      trim_v line "$line"
      [[ -n "$line" ]] || continue
      if [[ "$line" == '#@provider'* ]]; then
        line="${line#'#@provider'}"
        IFS='|' read -r pn pu pk ps <<<"$line"
        trim_v pn "$pn"; trim_v pu "$pu"; trim_v pk "$pk"; trim_v ps "$ps"
        [[ -n "$pn" && -n "$pu" ]] || continue
        P_URL[$pn]="${pu%/}"; P_KEY[$pn]="$pk"; P_SIGNUP[$pn]="$ps"
        continue
      fi
      [[ "$line" == '#'* ]] && continue
      IFS='|' read -r id prov model label ctx prio desc <<<"$line"
      trim_v id "$id"; trim_v prov "$prov"; trim_v model "$model"
      trim_v label "$label"; trim_v ctx "$ctx"; trim_v prio "$prio"; trim_v desc "$desc"
      [[ -n "$id" && -n "$prov" && -n "$model" ]] || continue
      [[ "$prio" =~ ^[0-9]+$ ]] || prio=999
      found=-1
      for i in "${!M_ID[@]}"; do
        if [[ "${M_ID[i]}" == "$id" ]]; then found=$i; break; fi
      done
      if (( found < 0 )); then found=${#M_ID[@]}; fi
      M_ID[found]="$id"; M_PROV[found]="$prov"; M_MODEL[found]="$model"
      M_LABEL[found]="${label:-$id}"; M_CTX[found]="${ctx:--}"; M_PRIO[found]="$prio"; M_DESC[found]="$desc"
    done <"$f"
  done

  # Barqaror saralash (priority o'sish tartibida): avval indekslar tartibi
  # (insertion sort), so'ng massivlar shu tartibda qayta quriladi. Nameref yo'q.
  local n=${#M_ID[@]} j tmp
  local -a ord=()
  for (( i = 0; i < n; i++ )); do
    j=${#ord[@]}
    ord+=("$i")
    while (( j > 0 )) && (( 10#${M_PRIO[ord[j-1]]} > 10#${M_PRIO[i]} )); do
      ord[j]="${ord[j-1]}"; j=$(( j - 1 ))
    done
    ord[j]="$i"
  done
  local -a o_id=() o_prov=() o_model=() o_label=() o_ctx=() o_prio=() o_desc=()
  for tmp in "${ord[@]}"; do
    o_id+=("${M_ID[tmp]}"); o_prov+=("${M_PROV[tmp]}"); o_model+=("${M_MODEL[tmp]}")
    o_label+=("${M_LABEL[tmp]}"); o_ctx+=("${M_CTX[tmp]}"); o_prio+=("${M_PRIO[tmp]}"); o_desc+=("${M_DESC[tmp]}")
  done
  M_ID=("${o_id[@]}"); M_PROV=("${o_prov[@]}"); M_MODEL=("${o_model[@]}")
  M_LABEL=("${o_label[@]}"); M_CTX=("${o_ctx[@]}"); M_PRIO=("${o_prio[@]}"); M_DESC=("${o_desc[@]}")
  MODELS_LOADED=1
}

# models_probe_ollama — lokal Ollama ishlayaptimi va qaysi modellar yuklangan (BIR marta).
# Kutish 1 soniya; AIDEVIX_MODELS_NO_PROBE=1 (testlar) — tekshirmaydi.
models_probe_ollama() {
  if (( OLLAMA_PROBED )); then return 0; fi
  OLLAMA_PROBED=1; OLLAMA_UP=0; OLLAMA_TAGS=""
  [[ -z "${AIDEVIX_MODELS_NO_PROBE:-}" ]] || return 0
  local base="${P_URL[ollama]:-}"
  if [[ -z "$base" ]] || ! command -v curl >/dev/null 2>&1; then return 0; fi
  OLLAMA_TAGS="$(curl -fsS -m 1 "${base%/v1}/api/tags" 2>/dev/null || true)"
  if [[ -n "$OLLAMA_TAGS" ]]; then OLLAMA_UP=1; fi
  return 0
}

# models_status_v <var> <indeks> — model holati tokeni:
# ready | needskey | local | ollama_off | not_pulled.
models_status_v() {
  local __v="$1" __i="$2" __p="${M_PROV[$2]}" __kv="${P_KEY[${M_PROV[$2]}]:-}" __s="ready" __m="${M_MODEL[$2]}"
  # Ichki nomlar `__` bilan (nom orqali qaytarish tuzog'i — CLAUDE.md).
  if [[ -n "$__kv" ]]; then
    if [[ -n "${!__kv:-}" ]]; then __s="ready"; else __s="needskey"; fi
  elif [[ "$__p" == "ollama" ]]; then
    models_probe_ollama
    if (( ! OLLAMA_UP )); then __s="ollama_off"
    elif [[ "$OLLAMA_TAGS" == *"\"name\":\"${__m}:"* || "$OLLAMA_TAGS" == *"\"name\":\"${__m}\""* ]]; then __s="local"
    else __s="not_pulled"; fi
  fi
  printf -v "$__v" '%s' "$__s"
}

# models_status_text_v <var> <token> — tokenning ko'rinadigan (tarjima qilingan) matni.
models_status_text_v() {
  local __v="$1" __r
  case "$2" in
    ready)      __r="$(t 'tayyor')" ;;
    needskey)   __r="$(t 'kalit kerak')" ;;
    local)      __r="$(t 'lokal')" ;;
    ollama_off) __r="$(t "ollama o'chiq")" ;;
    not_pulled) __r="$(t 'yuklanmagan')" ;;
    *)          __r="$2" ;;
  esac
  printf -v "$__v" '%s' "$__r"
}

# models_usable_count_v <var> — hozir ishlay oladigan (ready/local) modellar soni.
models_usable_count_v() {
  local __v="$1" __i="" __st="" __c=0
  for __i in "${!M_ID[@]}"; do
    models_status_v __st "$__i"
    if [[ "$__st" == "ready" || "$__st" == "local" ]]; then __c=$(( __c + 1 )); fi
  done
  printf -v "$__v" '%s' "$__c"
}

# model_set <id|auto|off> — tanlovni saqlaydi (atomik). `off` — tanlovni o'chiradi.
model_set() {
  local id="$1" i ok=0
  models_load
  case "$id" in
    off|none|"") rm -f "$MODEL_FILE" 2>/dev/null || true
                 log_success "$(t "Model tanlovi o'chirildi — agentlar o'z sozlamasi bilan ishlaydi.")"
                 return 0 ;;
    auto) ok=1 ;;
    *) for i in "${!M_ID[@]}"; do
         if [[ "${M_ID[i]}" == "$id" ]]; then ok=1; fi
       done ;;
  esac
  (( ok )) || die 2 "$(t "Noma'lum model: '%s'. Ro'yxat: aidevix --models --list" "$id")"
  atomic_write "$MODEL_FILE" "$id" || die 1 "$(t "Model tanlovi saqlanmadi: %s" "$MODEL_FILE")"
  log_success "$(t "Model tanlandi: %s" "$id")"
  if [[ "$id" == "auto" ]]; then
    log_info "$(t "Router hozircha faqat shu agentlar uchun ulanadi: %s" "$MODEL_COMPAT_AGENTS")"
  fi
}

# models_list — oddiy jadval STDOUT'ga (`aidevix --models --list | grep ...` ishlaydi).
models_list() {
  models_load
  local UI_FD=1 sel=""
  model_get_v sel
  local w i st stt mark rowtxt
  w="$(ui_width)"
  printf '  %s%-2s %-20s %-26s %-11s %-7s %s%s\n' "$UI_MUTED" "" "ID" "$(t 'NOM')" "$(t 'PROVAYDER')" "$(t 'KONTEKST')" "$(t 'HOLAT')" "$UI_R"
  mark=" "; if [[ "$sel" == "auto" ]]; then mark="*"; fi
  models_usable_count_v i
  printf '  %s  %-20s %-26s %-11s %-7s %s\n' "$mark" "auto" "$(t 'Avto (router)')" "router" "-" "$(t '%s ta tayyor' "$i")"
  for i in "${!M_ID[@]}"; do
    models_status_v st "$i"; models_status_text_v stt "$st"
    mark=" "; if [[ "$sel" == "${M_ID[i]}" ]]; then mark="*"; fi
    printf '  %s  %-20s %-26s %-11s %-7s %s\n' "$mark" "${M_ID[i]}" "${M_LABEL[i]}" "${M_PROV[i]}" "${M_CTX[i]}" "$stt"
  done
  printf '  %s\n' "$(ui_rule $(( w - 4 )))"
  # Kalit yetishmaydigan provayderlar — qayerdan olish.
  local p seen=" " kv
  for i in "${!M_ID[@]}"; do
    p="${M_PROV[i]}"; kv="${P_KEY[$p]:-}"
    [[ -n "$kv" && -z "${!kv:-}" && "$seen" != *" $p "* ]] || continue
    seen+="$p "
    printf '  %s%s%s\n' "$UI_FAINT" "$(t "%s: %s o'rnating — kalit: %s" "$p" "$kv" "${P_SIGNUP[$p]:-}")" "$UI_R"
  done
  printf '  %s%s%s\n' "$UI_FAINT" "$(t "Tanlash: aidevix --models   ·   aidevix --model <ID|auto|off>")" "$UI_R"
}

# models_frame <kursor> <saqlangan> — menyu kadrini MODELS_OUT[] ga yig'adi (sof bash).
# Qatorlar R_* massivlaridan; birinchi qator — "Avto (router)", oxirgisi — "O'chirish".
models_frame() {
  local cur="$1" sel="$2" w lw i
  w="$(ui_width)"
  MODELS_OUT=()
  MODELS_OUT+=("  ${UI_BRAND}${UI_B}${ICO[brand]} Aidevix${UI_R}  ${UI_MUTED}${M_L_TITLE}${UI_R}")
  MODELS_OUT+=("  $(ui_rule $(( w - 4 )))")
  MODELS_OUT+=("")
  # Tor terminalda provayder/kontekst ustunlari tushiriladi (qator o'ralmasin).
  local pw=12 cw=7
  if (( w < 76 )); then pw=0; cw=0; fi
  lw=$(( w - 2 - 2 - 2 - pw - cw - 14 - 4 ))
  if (( lw < 12 )); then lw=12; fi
  if (( lw > 34 )); then lw=34; fi
  local ptr mk lab prov ctx stx ln stt colr
  for i in "${!R_ID[@]}"; do
    if (( i == cur )); then ptr="${UI_BRAND}${ICO[arrow]}${UI_R}"; else ptr=" "; fi
    mk=" "; if [[ "${R_ID[i]}" == "$sel" ]]; then mk="${UI_OK}${ICO[ok]}${UI_R}"; fi
    ui_trunc_v lab "${R_LABEL[i]}" "$lw"
    if (( i == cur )); then ui_pad_v lab "${UI_B}${UI_TEXT}${lab}${UI_R}" "$lw"
    else                    ui_pad_v lab "${UI_TEXT}${lab}${UI_R}" "$lw"; fi
    prov=""; ctx=""
    if (( pw > 0 )); then
      ui_pad_v prov "${UI_MUTED}${R_PROV[i]}${UI_R} " "$pw"
      ui_pad_v ctx "${UI_MUTED}${R_CTX[i]}${UI_R}" "$cw"
    fi
    models_status_text_v stt "${R_ST[i]}"
    case "${R_ST[i]}" in
      ready|local) colr="${UI_OK}${ICO[dot_on]}" ;;
      needskey|not_pulled) colr="${UI_WARN}${ICO[dot_off]}" ;;
      *) colr="${UI_FAINT}${ICO[dot_off]}" ;;
    esac
    stx="${colr} ${stt}${UI_R}"
    if (( pw > 0 )); then ln="  ${ptr} ${mk} ${lab} ${prov}${ctx} ${stx}"
    else                  ln="  ${ptr} ${mk} ${lab} ${stx}"; fi
    MODELS_OUT+=("$ln")
  done
  MODELS_OUT+=("  $(ui_rule $(( w - 4 )))")
  # Tanlangan qator tafsiloti — har qator eniga qisqartiriladi (tor terminalda o'ralmasin).
  local dsc d1 d2 st="${R_ST[cur]}" hint cw2=$(( w - 6 ))
  ui_trunc_v dsc "${R_DESC[cur]}" "$cw2"
  MODELS_OUT+=("  ${UI_MUTED}${dsc}${UI_R}")
  d1=""; d2=""
  case "$st" in
    needskey)   d1="export ${R_KEY[cur]}=..."; d2="${R_SIGNUP[cur]}" ;;
    ollama_off) d1="ollama serve"; d2="${R_SIGNUP[cur]}" ;;
    not_pulled) d1="ollama pull ${R_MODEL[cur]}" ;;
  esac
  ui_trunc_v d1 "$d1" "$cw2"; ui_trunc_v d2 "$d2" "$cw2"
  MODELS_OUT+=("  ${UI_WARN}${d1}${UI_R}")
  MODELS_OUT+=("  ${UI_INFO}${d2}${UI_R}")
  ui_trunc_v hint "$M_L_HINT" "$cw2"
  MODELS_OUT+=("  ${UI_FAINT}${hint}${UI_R}")
  local foot; ui_footer_str_v foot "${ICO[updown]}=$(t 'harakat')" "${ICO[enter]}=$(t 'tanlash')" "esc=$(t 'chiqish')"
  MODELS_OUT+=("$foot")
}

# models_menu — interaktiv model tanlagich (aidevix menyusi bilan bir xil dizayn).
# ↑/↓ yoki j/k, ENTER — tanlash, q/ESC — bekor, raqam — to'g'ridan-to'g'ri qator.
# AIDEVIX_UI_DUMP=1 — bitta kadr STDOUT'ga; TTY yo'q bo'lsa — raqamli menyu.
models_menu() {
  AIDEVIX_PHASE="menu"
  models_load
  [[ ${#M_ID[@]} -gt 0 ]] || die 1 "$(t 'Model katalogi bo'\''sh: %s' "$REPO_MODELS_CONF")"
  local sel=""; model_get_v sel
  M_L_TITLE="$(t "bepul kodlash modellari")"
  M_L_HINT="$(t 'Model faqat Qwen Code va Aider uchun router orqali ulanadi.')"

  # Qatorlar: 0 = Auto, 1..N = katalog, N+1 = "o'chirish".
  R_ID=("auto"); R_LABEL=("$(t 'Avto (router)')"); R_PROV=("router"); R_CTX=("-")
  R_KEY=(""); R_SIGNUP=(""); R_MODEL=(""); R_ST=("ready"); R_DESC=("")
  local i st usable
  models_usable_count_v usable
  if (( usable > 0 )); then R_ST[0]="ready"; else R_ST[0]="needskey"; fi
  R_DESC[0]="$(t "Tavsiya: limit tugasa keyingi bepul modelga avtomatik o'tadi (%s ta tayyor)" "$usable")"
  # Auto uchun kerakli kalitlar (katalog tartibida, takrorsiz) — kalit yo'q bo'lsa ko'rsatiladi.
  local __seen=" " __kv
  R_KEY[0]=""
  for i in "${!M_ID[@]}"; do
    __kv="${P_KEY[${M_PROV[i]}]:-}"
    if [[ -n "$__kv" && "$__seen" != *" $__kv "* ]]; then
      __seen+="$__kv "
      if [[ -n "${R_KEY[0]}" ]]; then R_KEY[0]+=" | "; fi
      R_KEY[0]+="$__kv"
    fi
  done
  for i in "${!M_ID[@]}"; do
    models_status_v st "$i"
    R_ID+=("${M_ID[i]}"); R_LABEL+=("${M_LABEL[i]}"); R_PROV+=("${M_PROV[i]}"); R_CTX+=("${M_CTX[i]}")
    R_KEY+=("${P_KEY[${M_PROV[i]}]:-}"); R_SIGNUP+=("${P_SIGNUP[${M_PROV[i]}]:-}")
    R_MODEL+=("${M_MODEL[i]}"); R_ST+=("$st"); R_DESC+=("${M_DESC[i]}")
  done
  R_ID+=("off"); R_LABEL+=("$(t "O'chirish (agent o'z modeli)")"); R_PROV+=("-"); R_CTX+=("-")
  R_KEY+=(""); R_SIGNUP+=(""); R_MODEL+=(""); R_ST+=("ready")
  R_DESC+=("$(t "Router ishlatilmaydi — agentlar avvalgidek o'z sozlamasi bilan ishlaydi.")")

  local n=${#R_ID[@]} cur=0 k
  for i in "${!R_ID[@]}"; do
    if [[ "${R_ID[i]}" == "$sel" ]]; then cur=$i; fi
  done

  # --- TEST SEAM: bitta kadr STDOUT'ga
  if [[ -n "${AIDEVIX_UI_DUMP:-}" ]]; then
    models_frame "$cur" "$sel"
    printf '%s\n' "${MODELS_OUT[@]}"
    return 0
  fi

  local choice=""
  if { : >/dev/tty; } 2>/dev/null; then
    choice="$(models_menu_tty "$n" "$cur" "$sel")" || true
  else
    models_menu_numbers "$n" || true
    choice="$MODELS_PICK"
  fi
  [[ -n "$choice" ]] || { log_info "$(t 'Bekor qilindi.')"; return 0; }
  model_set "$choice"
}

# models_menu_numbers <n> — TTY yo'q (quvur/CI): raqamli menyu; tanlov MODELS_PICK'ga.
models_menu_numbers() {
  local n="$1" i stt ans="" w; MODELS_PICK=""
  w="$(ui_width)"
  ui_header "${UI_MUTED}$(t 'model tanlang')${UI_R}"
  for (( i = 0; i < n; i++ )); do
    models_status_text_v stt "${R_ST[i]}"
    printf '  %s%3d%s  %-26s %-11s %s\n' "$UI_FAINT" $(( i + 1 )) "$UI_R" "${R_LABEL[i]}" "${R_PROV[i]}" "$stt" >&2
  done
  printf '  %s\n' "$(ui_rule $(( w - 4 )))" >&2
  printf '  %s ' "$(t 'Raqam kiriting (1-%s, ENTER=bekor)' "$n") ${ICO[arrow]}" >&2
  IFS= read -r ans || ans=""
  [[ -n "$ans" ]] || return 0
  if ! [[ "$ans" =~ ^[0-9]+$ ]] || (( ans < 1 || ans > n )); then
    die 2 "$(t "Noto'g'ri tanlov: '%s'." "$ans")"
  fi
  MODELS_PICK="${R_ID[ans-1]}"
}

# models_menu_tty <n> <kursor> <saqlangan> — ↑/↓ menyu (alt-screen); tanlangan ID'ni
# STDOUT'ga yozadi (bekor qilinsa bo'sh). Barcha chizish /dev/tty'ga. Klavish
# tsiklida fork yo'q (faqat `read` builtin).
models_menu_tty() {
  local n="$1" cur="$2" sel="$3" key rest t0 t1 L frame
  trap - ERR
  printf '\033[?1049h\033[?25l' >/dev/tty
  while :; do
    models_frame "$cur" "$sel"
    frame=$'\033[?2026h\033[H'
    for L in "${MODELS_OUT[@]}"; do frame+=$'\r\033[K'"$L"$'\n'; done
    frame+=$'\033[J\033[?2026l'
    printf '%s' "$frame" >/dev/tty
    IFS= read -rsn1 key </dev/tty || key="q"
    case "$key" in
      $'\033')
        t0="${EPOCHREALTIME:-0}"; t0="${t0/[.,]/}"
        rest=""
        IFS= read -rsn2 -t 1 rest </dev/tty || rest=""
        t1="${EPOCHREALTIME:-0}"; t1="${t1/[.,]/}"
        if [[ -z "$rest" ]]; then
          # Bo'sh qaytdi: haqiqiy timeout (~1s) = yolg'iz ESC (bekor); darhol qaytgan
          # bo'lsa taymer ishlamaydigan muhit (MSYS) — ESC'ni e'tiborsiz qoldiramiz.
          if (( 10#$t1 - 10#$t0 > 500000 )) || [[ "$t0" == "0" ]]; then key="q"; else continue; fi
        else
          case "$rest" in
            '[A'|'OA') cur=$(( (cur + n - 1) % n )); continue ;;
            '[B'|'OB') cur=$(( (cur + 1) % n )); continue ;;
            *) continue ;;
          esac
        fi
        ;;
    esac
    case "$key" in
      k) cur=$(( (cur + n - 1) % n )) ;;
      j) cur=$(( (cur + 1) % n )) ;;
      '') printf '\033[?1049l\033[?25h' >/dev/tty; printf '%s' "${R_ID[cur]}"; break ;;
      q|Q) printf '\033[?1049l\033[?25h' >/dev/tty; break ;;
      [1-9]) if (( key <= n )); then cur=$(( key - 1 )); fi ;;
    esac
  done
  trap 'crash "$BASH_COMMAND" "$LINENO"' ERR
  return 0
}

# models_cmd [--list|<ID>] — `aidevix --models` buyrug'i.
models_cmd() {
  case "${1:-}" in
    -l|--list|list) models_list ;;
    "")            models_menu ;;
    *)             model_set "$1" ;;
  esac
}

# --- Router boshqaruvi -----------------------------------------------------
# router_port_v <var> — router porti (AIDEVIX_ROUTER_PORT, std 4141).
router_port_v() {
  local __v="$1" __p="${AIDEVIX_ROUTER_PORT:-4141}"
  [[ "$__p" =~ ^[0-9]+$ ]] || __p=4141
  printf -v "$__v" '%s' "$__p"
}

# router_pid_v <var> — ishlayotgan router PID'i (yo'q bo'lsa bo'sh; eskirgan pidfile o'chiriladi).
router_pid_v() {
  local __v="$1" __p=""
  if [[ -r "$ROUTER_PID_FILE" ]]; then
    IFS= read -r __p <"$ROUTER_PID_FILE" || true
    __p="${__p//[$'\r\n ']/}"
    if [[ ! "$__p" =~ ^[0-9]+$ ]] || ! kill -0 "$__p" 2>/dev/null; then
      rm -f "$ROUTER_PID_FILE" 2>/dev/null || true
      __p=""
    fi
  fi
  printf -v "$__v" '%s' "$__p"
}

# router_start — fon (daemon) rejimida ishga tushiradi; ishlayotgan bo'lsa — hech narsa
# qilmaydi (idempotent). Node >=14 kerak. 0 = ishlayapti, 1 = ishga tushmadi.
router_start() {
  local pid port i
  router_pid_v pid
  router_port_v port
  if [[ -n "$pid" ]]; then
    log_info "$(t "Router allaqachon ishlayapti (PID %s, port %s)." "$pid" "$port")"
    return 0
  fi
  if ! command -v node >/dev/null 2>&1; then
    log_error "$(t "Router uchun Node.js kerak (>=14). https://nodejs.org")"
    return 1
  fi
  [[ -r "$ROUTER_JS" ]] || { log_error "$(t "Router topilmadi: %s" "$ROUTER_JS")"; return 1; }
  mkdir -p "$STATE_DIR" 2>/dev/null || true
  # Router o'z holat papkasini (AIDEVIX_STATE_DIR) shu yerdan biladi.
  AIDEVIX_STATE_DIR="$STATE_DIR" AIDEVIX_ROUTER_PORT="$port" \
    nohup node "$ROUTER_JS" serve >"$ROUTER_ERR_FILE" 2>&1 </dev/null &
  disown 2>/dev/null || true
  for (( i = 0; i < 30; i++ )); do
    router_pid_v pid
    [[ -n "$pid" ]] && break
    sleep 0.2
  done
  if [[ -z "$pid" ]]; then
    log_error "$(t "Router ishga tushmadi (port %s band bo'lishi mumkin). Tafsilot: %s" "$port" "$ROUTER_ERR_FILE")"
    return 1
  fi
  log_success "$(t "Router ishga tushdi: http://127.0.0.1:%s/v1 (PID %s)" "$port" "$pid")"
  return 0
}

# router_stop — routerni to'xtatadi (ishlamasa — xabar beradi).
router_stop() {
  local pid i
  router_pid_v pid
  if [[ -z "$pid" ]]; then log_info "$(t "Router ishlamayapti.")"; return 0; fi
  kill "$pid" 2>/dev/null || true
  for (( i = 0; i < 25; i++ )); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.2
  done
  rm -f "$ROUTER_PID_FILE" 2>/dev/null || true
  log_success "$(t "Router to'xtatildi (PID %s)." "$pid")"
}

# router_status — odam o'qiydigan jadval (faol model, sovuyotgan modellar va qolgan vaqt).
router_status() {
  local pid port
  router_pid_v pid; router_port_v port
  if [[ -z "$pid" ]]; then
    log_info "$(t "Router ishlamayapti. Ishga tushirish: aidevix --router start")"
    exit 1
  fi
  command -v node >/dev/null 2>&1 || die 1 "$(t "Node.js topilmadi.")"
  AIDEVIX_ROUTER_PORT="$port" node "$ROUTER_JS" status
}

# router_logs [-f] — router logining oxirgi qatorlari (-f — kuzatish).
router_logs() {
  if [[ ! -r "$ROUTER_LOG_FILE" ]]; then
    log_info "$(t "Router logi hali yo'q: %s" "$ROUTER_LOG_FILE")"
    return 0
  fi
  if [[ "${1:-}" == "-f" ]]; then tail -n 40 -f "$ROUTER_LOG_FILE"; else tail -n 40 "$ROUTER_LOG_FILE"; fi
}

# router_cmd <start|stop|status|logs> — `aidevix --router ...`.
router_cmd() {
  case "${1:-status}" in
    start)  router_start || exit 1 ;;
    stop)   router_stop ;;
    status) router_status ;;
    logs)   router_logs "${2:-}" ;;
    *)      die 2 "$(t "Noma'lum router buyrug'i: '%s' (start|stop|status|logs)" "$1")" ;;
  esac
}

# router_ensure — agent ishga tushishidan oldin: router yo'q bo'lsa ishga tushiradi.
# AIDEVIX_ROUTER_NO_START=1 — avto-startni o'chiradi (test seam).
router_ensure() {
  [[ -z "${AIDEVIX_ROUTER_NO_START:-}" ]] || return 0
  local pid; router_pid_v pid
  [[ -z "$pid" ]] || return 0
  router_start
}

# model_agent_compat <binary> — agent router orqali ishlay oladimi (0/1).
model_agent_compat() {
  case " $MODEL_COMPAT_AGENTS " in *" $1 "*) return 0 ;; esac
  return 1
}

# apply_model_to_launch <binary> <buyruq-o'zgaruvchisi> — foydalanuvchi model tanlagan
# BO'LSA va agent mos bo'lsa: routerni ishga tushiradi, OPENAI_* muhitini beradi
# (foydalanuvchining shu agentdagi OPENAI_* qiymatlarini USTIDAN YOZADI) va kerak
# bo'lsa buyruqqa bayroq qo'shadi. Model tanlanmagan bo'lsa — HECH NARSA o'zgarmaydi.
apply_model_to_launch() {
  local binary="$1" __cmdv="$2" __sel __port __cmd
  model_get_v __sel
  [[ -n "$__sel" ]] || return 0
  model_agent_compat "$binary" || return 0
  if ! router_ensure; then
    log_warn "$(t "Router ishga tushmadi — agent o'z sozlamasi bilan ochiladi.")"
    return 0
  fi
  router_port_v __port
  export OPENAI_BASE_URL="http://127.0.0.1:${__port}/v1"
  export OPENAI_API_BASE="$OPENAI_BASE_URL"
  export OPENAI_API_KEY="aidevix-local"
  export OPENAI_MODEL="$__sel"
  if [[ "$binary" == "aider" ]]; then
    __cmd="${!__cmdv}"
    [[ " $__cmd " == *" --model "* ]] || printf -v "$__cmdv" '%s --model openai/%s' "$__cmd" "$__sel"
  fi
  log_info "$(t "Model: %s (router orqali, 127.0.0.1:%s)" "$__sel" "$__port")"
}
