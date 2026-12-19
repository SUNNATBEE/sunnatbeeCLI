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
ROUTER_TOKEN_FILE="$STATE_DIR/router.token"
ROUTER_LOG_FILE="$STATE_DIR/router.log"
ROUTER_ERR_FILE="$STATE_DIR/router.err"
# Router orqali ishlay oladigan agentlar (binary nomi bo'yicha). FAQAT ishonchli
# bilinganlar: Qwen Code OPENAI_BASE_URL/OPENAI_API_KEY/OPENAI_MODEL'ni o'qiydi,
# Aider esa `--model openai/<nom>` + OPENAI_API_BASE bilan ishlaydi. Boshqa
# agentlar uchun bayroq O'YLAB TOPILMAYDI — tafsilotda "no" deb ko'rsatiladi.
MODEL_COMPAT_AGENTS="qwen aider"

# Katalog massivlari (priority bo'yicha saralangan) va provayder jadvallari.
# Provayder jadvallari (P_URL/P_KEY/P_SIGNUP) — smap_* (lib/compat.sh): bash 3.2
# da assotsiativ massiv yo'q.
M_ID=() M_PROV=() M_MODEL=() M_LABEL=() M_CTX=() M_PRIO=() M_DESC=()
MODELS_LOADED=0
OLLAMA_UP=0
OLLAMA_TAGS=""
OLLAMA_TAGS_UNKNOWN=0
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
  smap_clear P_URL; smap_clear P_KEY; smap_clear P_SIGNUP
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
        smap_set P_URL "$pn" "${pu%/}"; smap_set P_KEY "$pn" "$pk"; smap_set P_SIGNUP "$pn" "$ps"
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
  for tmp in ${ord[@]+"${ord[@]}"}; do
    o_id+=("${M_ID[tmp]}"); o_prov+=("${M_PROV[tmp]}"); o_model+=("${M_MODEL[tmp]}")
    o_label+=("${M_LABEL[tmp]}"); o_ctx+=("${M_CTX[tmp]}"); o_prio+=("${M_PRIO[tmp]}"); o_desc+=("${M_DESC[tmp]}")
  done
  M_ID=(${o_id[@]+"${o_id[@]}"}); M_PROV=(${o_prov[@]+"${o_prov[@]}"}); M_MODEL=(${o_model[@]+"${o_model[@]}"})
  M_LABEL=(${o_label[@]+"${o_label[@]}"}); M_CTX=(${o_ctx[@]+"${o_ctx[@]}"}); M_PRIO=(${o_prio[@]+"${o_prio[@]}"}); M_DESC=(${o_desc[@]+"${o_desc[@]}"})
  MODELS_LOADED=1
}

# models_probe_ollama — lokal Ollama ishlayaptimi va qaysi modellar yuklangan (BIR marta).
# Ulanish 1 s, jami 4 s: band (generatsiya/model yuklash) Ollama /api/tags'ga sekin
# javob beradi, lekin ULANISH muvaffaqiyatli bo'lsa u ISHLAYAPTI — ro'yxati noma'lum
# (OLLAMA_TAGS_UNKNOWN=1) va modellar "lokal" deb ko'rsatiladi.
# AIDEVIX_MODELS_NO_PROBE=1 (testlar) — tekshirmaydi.
models_probe_ollama() {
  if (( OLLAMA_PROBED )); then return 0; fi
  OLLAMA_PROBED=1; OLLAMA_UP=0; OLLAMA_TAGS=""; OLLAMA_TAGS_UNKNOWN=0
  [[ -z "${AIDEVIX_MODELS_NO_PROBE:-}" ]] || return 0
  local base="" out="" rc=0 meta="" tconn
  smap_get_v base P_URL ollama
  if [[ -z "$base" ]] || ! command -v curl >/dev/null 2>&1; then return 0; fi
  # Oxirgi qator: "<http_code> <time_connect>" (timeout bo'lsa ham chiqadi).
  out="$(curl -sS --noproxy '*' --connect-timeout 1 -m 4 -w $'\n%{http_code} %{time_connect}' \
         "${base%/v1}/api/tags" 2>/dev/null || printf '\n#rc=%s' "$?")"
  # Chiqish kodi `$(...)` ICHIDA olinadi: bash 3.2 da `x="$(cmd)" || rc=$?` ERR
  # tutqichini baribir ishga tushirib, skriptni yiqitardi.
  if [[ "$out" == *$'\n#rc='* ]]; then rc="${out##*$'\n#rc='}"; out="${out%$'\n#rc='*}"; fi
  meta="${out##*$'\n'}"
  out="${out%$'\n'*}"
  tconn="${meta#* }"
  if (( rc == 0 )) && [[ "${meta%% *}" == "200" && -n "$out" ]]; then
    OLLAMA_UP=1; OLLAMA_TAGS="$out"
  elif (( rc == 28 )) && [[ "${meta%% *}" == "000" && "$tconn" =~ ^[0-9]+([.,][0-9]+)?$ && ! "$tconn" =~ ^0+([.,]0+)?$ ]]; then
    # TCP ulanish bo'ldi, lekin /api/tags kech javob berdi — Ollama band, ishlayapti.
    OLLAMA_UP=1; OLLAMA_TAGS_UNKNOWN=1
  fi
  return 0
}

# models_status_v <var> <indeks> — model holati tokeni:
# ready | needskey | local | ollama_off | not_pulled.
models_status_v() {
  local __v="$1" __i="$2" __p="${M_PROV[$2]}" __kv="" __s="ready" __m="${M_MODEL[$2]}"
  smap_get_v __kv P_KEY "$__p"
  # Ichki nomlar `__` bilan (nom orqali qaytarish tuzog'i — CLAUDE.md).
  if [[ -n "$__kv" ]]; then
    if [[ -n "${!__kv:-}" ]]; then __s="ready"; else __s="needskey"; fi
  elif [[ "$__p" == "ollama" ]]; then
    models_probe_ollama
    if (( ! OLLAMA_UP )); then __s="ollama_off"
    elif (( OLLAMA_TAGS_UNKNOWN )); then __s="local"
    elif [[ "$OLLAMA_TAGS" == *"\"name\":\"${__m}:"* || "$OLLAMA_TAGS" == *"\"name\":\"${__m}\""* ]]; then __s="local"
    else __s="not_pulled"; fi
  fi
  printf -v "$__v" '%s' "$__s"
}

# models_status_text_v <var> <token> — tokenning ko'rinadigan (tarjima qilingan) matni
# (fork'siz: t_v).
models_status_text_v() {
  local __v="$1"
  case "$2" in
    ready)      t_v "$__v" 'tayyor' ;;
    needskey)   t_v "$__v" 'kalit kerak' ;;
    local)      t_v "$__v" 'lokal' ;;
    ollama_off) t_v "$__v" "ollama o'chiq" ;;
    not_pulled) t_v "$__v" 'yuklanmagan' ;;
    *)          printf -v "$__v" '%s' "$2" ;;
  esac
}

# models_label_v <var> <nom> — katalogdagi "(lokal)" belgisini joriy tilga o'giradi.
models_label_v() {
  local __v="$1" __l="$2" __loc __pat='(lokal)'
  t_v __loc 'lokal'
  # Almashtirish matni qo'shtirnoqsiz: bash 3.2 da `"${x//p/"r"}"` ichidagi ichki
  # qo'shtirnoqlar natijaga LITERAL kirib qoladi.
  __loc="($__loc)"
  printf -v "$__v" '%s' "${__l//"$__pat"/$__loc}"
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
  local w i st stt mark lab
  w="$(ui_width)"
  printf '  %s%-2s %-20s %-26s %-11s %-9s %s%s\n' "$UI_MUTED" "" "ID" "$(t 'NOM')" "$(t 'PROVAYDER')" "$(t 'KONTEKST')" "$(t 'HOLAT')" "$UI_R"
  mark=" "; if [[ "$sel" == "auto" ]]; then mark="*"; fi
  models_usable_count_v i
  printf '  %s  %-20s %-26s %-11s %-9s %s\n' "$mark" "auto" "$(t 'Avto (router)')" "router" "-" "$(t '%s ta tayyor' "$i")"
  for i in "${!M_ID[@]}"; do
    models_status_v st "$i"; models_status_text_v stt "$st"
    models_label_v lab "${M_LABEL[i]}"
    mark=" "; if [[ "$sel" == "${M_ID[i]}" ]]; then mark="*"; fi
    printf '  %s  %-20s %-26s %-11s %-9s %s\n' "$mark" "${M_ID[i]}" "$lab" "${M_PROV[i]}" "${M_CTX[i]}" "$stt"
  done
  printf '  %s\n' "$(ui_rule $(( w - 4 )))"
  # Kalit yetishmaydigan provayderlar — qayerdan olish.
  local p seen=" " kv sgn
  for i in "${!M_ID[@]}"; do
    p="${M_PROV[i]}"; smap_get_v kv P_KEY "$p"
    [[ -n "$kv" && -z "${!kv:-}" && "$seen" != *" $p "* ]] || continue
    seen+="$p "
    smap_get_v sgn P_SIGNUP "$p"
    printf '  %s%s%s\n' "$UI_FAINT" "$(t "%s: %s o'rnating — kalit: %s" "$p" "$kv" "$sgn")" "$UI_R"
  done
  printf '  %s%s%s\n' "$UI_FAINT" "$(t "Tanlash: aidevix --models   ·   aidevix --model <ID|auto|off>")" "$UI_R"
}

# models_frame <kursor> <saqlangan> — menyu kadrini MODELS_OUT[] ga yig'adi.
# SOF BASH, fork yo'q: barcha matnlar (holat, tafsilot, chiziq, footer) menyu
# ochilganda BIR MARTA tayyorlangan (R_STT, R_D1, R_D2, M_RULE, M_FOOT).
models_frame() {
  local cur="$1" sel="$2" w="$M_W" lw i
  MODELS_OUT=()
  MODELS_OUT+=("  ${UI_BRAND}${UI_B}${ICO_brand} Aidevix${UI_R}  ${UI_MUTED}${M_L_TITLE}${UI_R}")
  MODELS_OUT+=("$M_RULE")
  MODELS_OUT+=("")
  # Tor terminalda provayder/kontekst ustunlari tushiriladi (qator o'ralmasin).
  local pw=12 cw=7
  if (( w < 76 )); then pw=0; cw=0; fi
  lw=$(( w - 2 - 2 - 2 - pw - cw - 14 - 4 ))
  if (( lw < 12 )); then lw=12; fi
  if (( lw > 34 )); then lw=34; fi
  local ptr mk lab prov ctx stx ln colr
  for i in "${!R_ID[@]}"; do
    if (( i == cur )); then ptr="${UI_BRAND}${ICO_arrow}${UI_R}"; else ptr=" "; fi
    mk=" "; if [[ "${R_ID[i]}" == "$sel" ]]; then mk="${UI_OK}${ICO_ok}${UI_R}"; fi
    ui_trunc_v lab "${R_LABEL[i]}" "$lw"
    if (( i == cur )); then ui_pad_v lab "${UI_B}${UI_TEXT}${lab}${UI_R}" "$lw"
    else                    ui_pad_v lab "${UI_TEXT}${lab}${UI_R}" "$lw"; fi
    prov=""; ctx=""
    if (( pw > 0 )); then
      ui_pad_v prov "${UI_MUTED}${R_PROV[i]}${UI_R} " "$pw"
      ui_pad_v ctx "${UI_MUTED}${R_CTX[i]}${UI_R}" "$cw"
    fi
    case "${R_ST[i]}" in
      ready|local) colr="${UI_OK}${ICO_dot_on}" ;;
      needskey|not_pulled) colr="${UI_WARN}${ICO_dot_off}" ;;
      *) colr="${UI_FAINT}${ICO_dot_off}" ;;
    esac
    stx="${colr} ${R_STT[i]}${UI_R}"
    if (( pw > 0 )); then ln="  ${ptr} ${mk} ${lab} ${prov}${ctx} ${stx}"
    else                  ln="  ${ptr} ${mk} ${lab} ${stx}"; fi
    MODELS_OUT+=("$ln")
  done
  MODELS_OUT+=("$M_RULE")
  # Tanlangan qator tafsiloti — har qator eniga qisqartiriladi.
  local dsc d1 d2 hint cw2=$(( w - 6 ))
  ui_trunc_v dsc "${R_DESC[cur]}" "$cw2"
  ui_trunc_v d1 "${R_D1[cur]}" "$cw2"
  ui_trunc_v d2 "${R_D2[cur]}" "$cw2"
  ui_trunc_v hint "$M_L_HINT" "$cw2"
  MODELS_OUT+=("  ${UI_MUTED}${dsc}${UI_R}")
  MODELS_OUT+=("  ${UI_WARN}${d1}${UI_R}")
  MODELS_OUT+=("  ${UI_INFO}${d2}${UI_R}")
  MODELS_OUT+=("  ${UI_FAINT}${hint}${UI_R}")
  MODELS_OUT+=("$M_FOOT")
}

# models_menu — interaktiv model tanlagich (aidevix menyusi bilan bir xil dizayn).
# ↑/↓ yoki j/k, ENTER — tanlash, q/ESC — bekor. AIDEVIX_UI_DUMP=1 — bitta kadr
# STDOUT'ga; TTY yo'q bo'lsa — raqamli menyu.
models_menu() {
  AIDEVIX_PHASE="menu"
  models_load
  [[ ${#M_ID[@]} -gt 0 ]] || die 1 "$(t 'Model katalogi bo'\''sh: %s' "$REPO_MODELS_CONF")"
  local sel=""; model_get_v sel
  # Statik matnlar BIR MARTA (klavish tsiklida fork yo'q).
  M_W="$(ui_width)"
  M_RULE="  $(ui_rule $(( M_W - 4 )))"
  t_v M_L_TITLE "bepul kodlash modellari"
  t_v M_L_HINT 'Model faqat Qwen Code va Aider uchun router orqali ulanadi.'
  local _a _b _c _d
  t_v _a 'harakat'; t_v _b 'tanlash'; t_v _c 'chiqish'
  ui_footer_str_v M_FOOT "${ICO_updown}=${_a}" "${ICO_enter}=${_b}" "esc=${_c}"

  # Qatorlar: 0 = Auto, 1..N = katalog, N+1 = "o'chirish".
  local i st usable lab kv sgn seen=" " k1="" k2=""
  R_ID=("auto"); R_LABEL=(""); R_PROV=("router"); R_CTX=("-"); R_STT=(""); R_D1=(""); R_D2=("")
  R_SIGNUP=(""); R_MODEL=(""); R_ST=("ready"); R_DESC=("")
  t_v __tv 'Avto (router)'; R_LABEL[0]="$__tv"
  models_usable_count_v usable
  if (( usable > 0 )); then R_ST[0]="ready"; else R_ST[0]="needskey"; fi
  t_v __tv "Tavsiya: limit tugasa keyingi bepul modelga avtomatik o'tadi (%s ta tayyor)" "$usable"; R_DESC[0]="$__tv"
  # Auto: kerakli kalitlar (katalog tartibida, takrorsiz) — HAR BIRI alohida export qatori.
  for i in "${!M_ID[@]}"; do
    smap_get_v kv P_KEY "${M_PROV[i]}"
    if [[ -n "$kv" && "$seen" != *" $kv "* ]]; then
      seen+="$kv "
      if [[ -z "$k1" ]]; then k1="$kv"; elif [[ -z "$k2" ]]; then k2="$kv"; fi
    fi
  done
  if [[ "${R_ST[0]}" == "needskey" ]]; then
    if [[ -n "$k1" ]]; then R_D1[0]="export ${k1}=..."; fi
    if [[ -n "$k2" ]]; then R_D2[0]="export ${k2}=..."; fi
  fi
  for i in "${!M_ID[@]}"; do
    models_status_v st "$i"
    models_label_v lab "${M_LABEL[i]}"
    smap_get_v kv P_KEY "${M_PROV[i]}"; smap_get_v sgn P_SIGNUP "${M_PROV[i]}"
    R_ID+=("${M_ID[i]}"); R_LABEL+=("$lab"); R_PROV+=("${M_PROV[i]}"); R_CTX+=("${M_CTX[i]}")
    R_SIGNUP+=("$sgn")
    R_MODEL+=("${M_MODEL[i]}"); R_ST+=("$st"); R_DESC+=("${M_DESC[i]}")
    k1=""; k2=""
    case "$st" in
      needskey)   k1="export ${kv}=..."; k2="$sgn" ;;
      ollama_off) k1="ollama serve"; k2="$sgn" ;;
      not_pulled) k1="ollama pull ${M_MODEL[i]}" ;;
    esac
    R_D1+=("$k1"); R_D2+=("$k2")
  done
  R_ID+=("off"); R_PROV+=("-"); R_CTX+=("-"); R_SIGNUP+=(""); R_MODEL+=(""); R_ST+=("ready"); R_D1+=(""); R_D2+=("")
  t_v __tv "O'chirish (agent o'z modeli)"; R_LABEL+=("$__tv")
  t_v __tv "Router ishlatilmaydi — agentlar avvalgidek o'z sozlamasi bilan ishlaydi."; R_DESC+=("$__tv")
  for i in "${!R_ID[@]}"; do models_status_text_v __tv "${R_ST[i]}"; R_STT[i]="$__tv"; done

  local n=${#R_ID[@]} cur=0
  for i in "${!R_ID[@]}"; do
    if [[ "${R_ID[i]}" == "$sel" ]]; then cur=$i; fi
  done

  # --- TEST SEAM: bitta kadr STDOUT'ga
  if [[ -n "${AIDEVIX_UI_DUMP:-}" ]]; then
    models_frame "$cur" "$sel"
    printf '%s\n' ${MODELS_OUT[@]+"${MODELS_OUT[@]}"}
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
  local n="$1" i ans="" w; MODELS_PICK=""
  w="$M_W"
  ui_header "${UI_MUTED}$(t 'model tanlang')${UI_R}"
  for (( i = 0; i < n; i++ )); do
    printf '  %s%3d%s  %-26s %-11s %s\n' "$UI_FAINT" $(( i + 1 )) "$UI_R" "${R_LABEL[i]}" "${R_PROV[i]}" "${R_STT[i]}" >&2
  done
  printf '  %s\n' "$(ui_rule $(( w - 4 )))" >&2
  printf '  %s ' "$(t 'Raqam kiriting (1-%s, ENTER=bekor)' "$n") ${ICO_arrow}" >&2
  IFS= read -r ans || ans=""
  [[ -n "$ans" ]] || return 0
  if ! [[ "$ans" =~ ^[0-9]+$ ]] || (( ans < 1 || ans > n )); then
    die 2 "$(t "Noto'g'ri tanlov: '%s'." "$ans")"
  fi
  MODELS_PICK="${R_ID[ans-1]}"
}

# models_menu_tty <n> <kursor> <saqlangan> — ↑/↓ menyu (alt-screen); tanlangan ID'ni
# STDOUT'ga yozadi (bekor qilinsa bo'sh). Barcha chizish /dev/tty'ga.
# Klavisha o'qish asosiy menyu bilan bir xil: BITTA bloklovchi dd — klavish bilan
# kelgan barcha baytlar birga qaytadi (strelka bo'linmaydi), taymer kerak emas
# (MSYS'da tcsetattr kutayotgan baytlarni o'chirardi). Yolg'iz ESC — keyingi
# klavishagacha kutadi (ESC-ESC yoki q = bekor).
models_menu_tty() {
  local n="$1" cur="$2" sel="$3" buf more L frame act saved="" result="" done=0
  local bi blen ch nx fin params _g
  trap - ERR
  saved="$(stty -g 2>/dev/null </dev/tty || true)"
  # Asosiy menyudagidek: bayt-bayt (-icanon), Enter = \r (-icrnl), bloklovchi o'qish.
  # Qism-qobiqda ishlaydi — INT/TERM/EXIT'da terminal tiklanishi shart.
  _models_restore() {
    [[ -z "$saved" ]] || stty "$saved" 2>/dev/null </dev/tty || true
    printf '\033[?2026l\033[?1049l\033[?25h' >/dev/tty 2>/dev/null || true
  }
  trap '_models_restore' EXIT
  trap '_models_restore; exit 130' INT TERM
  stty -echo -icanon -icrnl min 1 time 0 2>/dev/null </dev/tty || true
  printf '\033[?1049h\033[?25l' >/dev/tty
  while (( ! done )); do
    models_frame "$cur" "$sel"
    frame=$'\033[?2026h\033[H'
    for L in ${MODELS_OUT[@]+"${MODELS_OUT[@]}"}; do frame+=$'\r\033[K'"$L"$'\n'; done
    frame+=$'\033[J\033[?2026l'
    printf '%s' "$frame" >/dev/tty
    # Sentinel 'x': buyruq-almashtirish oxirgi \n ni yeb qo'ymasin (Ctrl+J = Enter).
    buf="$(dd bs=64 count=1 2>/dev/null </dev/tty; printf x)"; buf="${buf%x}"
    if [[ -z "$buf" ]]; then result=""; break; fi   # EOF — terminal yopildi
    # Bo'lakdagi HAMMA klavishalarni qayta ishlaymiz (tez bosish, paste, ushlab turilgan strelka).
    bi=0; blen=${#buf}
    while (( bi < blen )); do
      ch="${buf:bi:1}"; bi=$(( bi + 1 )); act=""
      if [[ "$ch" == $'\033' ]]; then
        if (( bi >= blen )); then
          # Bo'lak ESC bilan tugadi: yolg'iz ESC yoki bo'linib qolgan strelka — keyingisini kutamiz.
          more="$(dd bs=64 count=1 2>/dev/null </dev/tty; printf x)"; more="${more%x}"
          if [[ -z "$more" ]]; then act="cancel"
          else buf+="$more"; blen=${#buf}; bi=$(( bi - 1 )); continue; fi
        else
          nx="${buf:bi:1}"
          if [[ "$nx" == '[' || "$nx" == 'O' ]]; then
            bi=$(( bi + 1 )); params=""; fin=""; _g=0
            while (( _g < 32 )); do
              if (( bi >= blen )); then
                more="$(dd bs=64 count=1 2>/dev/null </dev/tty; printf x)"; more="${more%x}"
                [[ -n "$more" ]] || break
                buf+="$more"; blen=${#buf}
              fi
              ch="${buf:bi:1}"; bi=$(( bi + 1 )); _g=$(( _g + 1 ))
              if [[ "$ch" == [@A-Za-z~] ]]; then fin="$ch"; break; fi
              params+="$ch"
            done
            case "$fin" in
              A) act="up" ;;
              B) act="down" ;;
              *) act="" ;;               # boshqa CSI (o'ng/chap, Delete...) — e'tiborsiz
            esac
          elif [[ "$nx" == $'\033' ]]; then bi=$(( bi + 1 )); act="cancel"
          else bi=$(( bi + 1 )); act=""; fi   # Alt+harf — e'tiborsiz
        fi
      else
        case "$ch" in
          k)           act="up" ;;
          j|$'\t')     act="down" ;;
          $'\r'|$'\n') act="enter" ;;
          q|Q)         act="cancel" ;;
        esac
      fi
      case "$act" in
        up)     cur=$(( (cur + n - 1) % n )) ;;
        down)   cur=$(( (cur + 1) % n )) ;;
        enter)  result="${R_ID[cur]}"; done=1; break ;;
        cancel) result=""; done=1; break ;;
      esac
    done
  done
  _models_restore
  trap - EXIT INT TERM
  printf '%s' "$result"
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
# router_port_v <var> — SOZLANGAN router porti (AIDEVIX_ROUTER_PORT, std 4141).
router_port_v() {
  local __v="$1" __p="${AIDEVIX_ROUTER_PORT:-4141}"
  [[ "$__p" =~ ^[0-9]+$ ]] || __p=4141
  printf -v "$__v" '%s' "$__p"
}

# router_probe_v <var> <port> — shu portda AIDEVIX ROUTER javob beryaptimi? Javob
# bersa uning PID'i (router o'zi aytadi — MSYS/Windows'da ham to'g'ri), aks holda bo'sh.
# PID fayliga ISHONILMAYDI: PID qayta ishlatilgan bo'lishi mumkin.
router_probe_v() {
  local __v="$1" __port="$2" __b=""
  if command -v curl >/dev/null 2>&1; then
    __b="$(curl -fsS --noproxy '*' -m 1 "http://127.0.0.1:${__port}/health" 2>/dev/null || true)"
  elif command -v node >/dev/null 2>&1; then
    __b="$(AIDEVIX_ROUTER_PORT="$__port" node "$ROUTER_JS" ping 2>/dev/null || true)"
  fi
  if [[ "$__b" == *'"service":"aidevix-router"'* && "$__b" =~ \"pid\":([0-9]+) ]]; then
    printf -v "$__v" '%s' "${BASH_REMATCH[1]}"
  else
    printf -v "$__v" '%s' ""
  fi
}

# router_pid_v <var> — ishlayotgan routerning (tasdiqlangan) PID'i; bo'lmasa bo'sh.
# Tasdiqlangan port ROUTER_PORT_ACTIVE'ga yoziladi. Eskirgan pidfile o'chiriladi.
ROUTER_PORT_ACTIVE=""
router_pid_v() {
  local __v="$1" __fp="" __fport="" __cfg="" __pid=""
  router_port_v __cfg
  if [[ -r "$ROUTER_PID_FILE" ]]; then
    IFS=' ' read -r __fp __fport <"$ROUTER_PID_FILE" || true
    [[ "$__fport" =~ ^[0-9]+$ ]] || __fport=""
  fi
  ROUTER_PORT_ACTIVE=""
  if [[ -n "$__fport" ]]; then
    router_probe_v __pid "$__fport"
    if [[ -n "$__pid" ]]; then ROUTER_PORT_ACTIVE="$__fport"; fi
  fi
  if [[ -z "$__pid" && "$__fport" != "$__cfg" ]]; then
    router_probe_v __pid "$__cfg"
    if [[ -n "$__pid" ]]; then ROUTER_PORT_ACTIVE="$__cfg"; fi
  fi
  if [[ -z "$__pid" && -e "$ROUTER_PID_FILE" ]]; then rm -f "$ROUTER_PID_FILE" 2>/dev/null || true; fi
  printf -v "$__v" '%s' "$__pid"
}

# router_start — fon (daemon) rejimida ishga tushiradi; ishlayotgan bo'lsa — hech narsa
# qilmaydi (idempotent). Node >=14 kerak. 0 = ishlayapti, 1 = ishga tushmadi.
router_start() {
  local pid port i child
  router_pid_v pid
  router_port_v port
  if [[ -n "$pid" ]]; then
    log_info "$(t "Router allaqachon ishlayapti (PID %s, port %s)." "$pid" "$ROUTER_PORT_ACTIVE")"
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
  child=$!
  disown 2>/dev/null || true
  for (( i = 0; i < 30; i++ )); do
    router_pid_v pid
    [[ -n "$pid" ]] && break
    # Jarayon o'lgan bo'lsa (masalan EADDRINUSE) — bekorga kutmaymiz.
    kill -0 "$child" 2>/dev/null || break
    sleep 0.2
  done
  if [[ -z "$pid" ]]; then
    log_error "$(t "Router ishga tushmadi (port %s band bo'lishi mumkin). Tafsilot: %s" "$port" "$ROUTER_ERR_FILE")"
    return 1
  fi
  log_success "$(t "Router ishga tushdi: http://127.0.0.1:%s/v1 (PID %s)" "$ROUTER_PORT_ACTIVE" "$pid")"
  return 0
}

# router_stop — routerni to'xtatadi: avval POST /shutdown (token bilan), bo'lmasa
# FAQAT tasdiqlangan (/health bergan) PID'ga kill. Tasodifiy jarayonga tegmaydi.
router_stop() {
  local pid i port
  router_pid_v pid
  if [[ -z "$pid" ]]; then log_info "$(t "Router ishlamayapti.")"; return 0; fi
  port="$ROUTER_PORT_ACTIVE"
  if command -v node >/dev/null 2>&1; then
    AIDEVIX_ROUTER_PORT="$port" node "$ROUTER_JS" shutdown >/dev/null 2>&1 || true
  fi
  for (( i = 0; i < 25; i++ )); do
    router_probe_v pid "$port"
    [[ -n "$pid" ]] || break
    sleep 0.2
  done
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    sleep 0.3
  fi
  # Token FAYLI saqlanadi: restart uni qayta ishlatadi, ochiq agentlar ishlashda davom etadi.
  rm -f "$ROUTER_PID_FILE" 2>/dev/null || true
  log_success "$(t "Router to'xtatildi (port %s)." "$port")"
}

# router_status — odam o'qiydigan jadval (faol model, sovuyotgan modellar, kalit farqi).
router_status() {
  local pid
  router_pid_v pid
  if [[ -z "$pid" ]]; then
    log_info "$(t "Router ishlamayapti. Ishga tushirish: aidevix --router start")"
    exit 1
  fi
  command -v node >/dev/null 2>&1 || die 1 "$(t "Node.js topilmadi.")"
  # Chiqish kodi 1 (token mos emas / javob yo'q) crash-panelini CHAQIRMASIN.
  AIDEVIX_ROUTER_PORT="$ROUTER_PORT_ACTIVE" node "$ROUTER_JS" status || exit 1
}

# router_logs [-f] — router logining oxirgi qatorlari (-f — kuzatish).
router_logs() {
  if [[ ! -r "$ROUTER_LOG_FILE" ]]; then
    log_info "$(t "Router logi hali yo'q: %s" "$ROUTER_LOG_FILE")"
    return 0
  fi
  if [[ "${1:-}" == "-f" ]]; then tail -n 40 -f "$ROUTER_LOG_FILE"; else tail -n 40 "$ROUTER_LOG_FILE"; fi
}

# router_cmd <start|stop|restart|status|logs> — `aidevix --router ...`.
router_cmd() {
  case "${1:-status}" in
    start)   router_start || exit 1 ;;
    stop)    router_stop ;;
    restart) router_stop; router_start || exit 1 ;;
    status)  router_status ;;
    logs)    router_logs "${2:-}" ;;
    *)       die 2 "$(t "Noma'lum router buyrug'i: '%s' (start|stop|restart|status|logs)" "$1")" ;;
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
# (foydalanuvchining shu agentdagi OPENAI_* qiymatlarini USTIDAN YOZADI; kalit —
# routerning tasodifiy tokeni) va buyruqqa bayroq qo'shadi:
#   qwen  — `--auth-type openai` (aks holda Qwen OAuth tanlovi muhitdan USTUN turadi),
#           OPENAI_WIRE_API/QWEN_OAUTH olib tashlanadi;
#   aider — `--model openai/<model> --no-show-model-warnings`.
# Model tanlanmagan bo'lsa — HECH NARSA o'zgarmaydi.
apply_model_to_launch() {
  local binary="$1" __cmdv="$2" __sel __port __cmd __tok=""
  model_get_v __sel
  [[ -n "$__sel" ]] || return 0
  model_agent_compat "$binary" || return 0
  if ! router_ensure; then
    log_warn "$(t "Router ishga tushmadi — agent o'z sozlamasi bilan ochiladi.")"
    return 0
  fi
  router_pid_v __cmd                       # faol portni aniqlaydi (ROUTER_PORT_ACTIVE)
  router_port_v __port
  if [[ -n "$ROUTER_PORT_ACTIVE" ]]; then __port="$ROUTER_PORT_ACTIVE"; fi
  if [[ -r "$ROUTER_TOKEN_FILE" ]]; then IFS= read -r __tok <"$ROUTER_TOKEN_FILE" || true; fi
  export OPENAI_BASE_URL="http://127.0.0.1:${__port}/v1"
  export OPENAI_API_BASE="$OPENAI_BASE_URL"
  export OPENAI_API_KEY="${__tok:-aidevix-local}"
  export OPENAI_MODEL="$__sel"
  __cmd="${!__cmdv}"
  case "$binary" in
    qwen)
      unset OPENAI_WIRE_API QWEN_OAUTH
      [[ " $__cmd " == *" --auth-type "* ]] || printf -v "$__cmdv" '%s --auth-type openai' "$__cmd" ;;
    aider)
      [[ " $__cmd " == *" --model "* ]] || __cmd+=" --model openai/${__sel}"
      [[ " $__cmd " == *" --no-show-model-warnings "* ]] || __cmd+=" --no-show-model-warnings"
      printf -v "$__cmdv" '%s' "$__cmd" ;;
  esac
  log_info "$(t "Model: %s (router orqali, 127.0.0.1:%s)" "$__sel" "$__port")"
}
