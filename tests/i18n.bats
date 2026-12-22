#!/usr/bin/env bats
# i18n.bats — ko'p tillilik (uz/en) qatlami uchun testlar.
#
# Til aniqlash (aidevix_detect_lang), t() fallback va qora-quti EN/UZ render.

load test_helper

setup() {
  setup_env
  load_selector
}

# --- aidevix_detect_lang: til aniqlash ------------------------------------
@test "detect_lang: AIDEVIX_LANG=en → en" {
  AIDEVIX_LANG=en run aidevix_detect_lang
  [ "$output" = "en" ]
}

@test "detect_lang: AIDEVIX_LANG=uz → uz" {
  AIDEVIX_LANG=uz run aidevix_detect_lang
  [ "$output" = "uz" ]
}

@test "detect_lang: LANG=en_US.UTF-8 → en" {
  AIDEVIX_LANG="" LC_ALL="" LC_MESSAGES="" LANG="en_US.UTF-8" run aidevix_detect_lang
  [ "$output" = "en" ]
}

@test "detect_lang: LANG=uz_UZ.UTF-8 → uz" {
  AIDEVIX_LANG="" LC_ALL="" LC_MESSAGES="" LANG="uz_UZ.UTF-8" run aidevix_detect_lang
  [ "$output" = "uz" ]
}

@test "detect_lang: LC_ALL=C → uz (standart/minimal)" {
  AIDEVIX_LANG="" LC_MESSAGES="" LANG="" LC_ALL="C" run aidevix_detect_lang
  [ "$output" = "uz" ]
}

@test "detect_lang: bo'sh locale → uz" {
  AIDEVIX_LANG="" LC_ALL="" LC_MESSAGES="" LANG="" run aidevix_detect_lang
  [ "$output" = "uz" ]
}

@test "detect_lang: boshqa locale (ru_RU) → en (xalqaro)" {
  AIDEVIX_LANG="" LC_ALL="" LC_MESSAGES="" LANG="ru_RU.UTF-8" run aidevix_detect_lang
  [ "$output" = "en" ]
}

# --- t(): fallback va formatlash ------------------------------------------
@test "t: uz rejimida manbani o'zgarishsiz qaytaradi" {
  # setup LC_ALL=C → uz; MSG_EN yuklanmaydi.
  run t "Bekor qilindi."
  [ "$output" = "Bekor qilindi." ]
}

@test "t: printf argumentlarini formatlaydi" {
  run t "Salom %s, raqam %s" "dunyo" "42"
  [ "$output" = "Salom dunyo, raqam 42" ]
}

@test "t: noma'lum kalit — manbaning o'zi qaytadi" {
  run t "Bunday kalit yo'q 12345"
  [ "$output" = "Bunday kalit yo'q 12345" ]
}

# --- Qora-quti: EN va UZ render -------------------------------------------
@test "EN: --help inglizcha (USAGE:)" {
  AIDEVIX_LANG=en run bash "$SELECTOR" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"USAGE:"* ]]
  [[ "$output" == *"manage your terminal AI CLI agents"* ]]
}

@test "UZ: --help o'zbekcha (FOYDALANISH:)" {
  AIDEVIX_LANG=uz run bash "$SELECTOR" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"FOYDALANISH:"* ]]
}

@test "EN: noma'lum tanlov inglizcha xato beradi" {
  AIDEVIX_LANG=en run bash "$SELECTOR" --nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"Unknown option:"* ]]
}

@test "EN: --stats holati inglizcha" {
  AIDEVIX_LANG=en run bash "$SELECTOR" --stats
  [ "$status" -eq 0 ]
  [[ "$output" == *"Global stats"* ]]
}

@test "EN katalog: har bir tarjima qiymati bo'sh emas" {
  AIDEVIX_LANG=en load_selector
  local k empty=0 n=0
  if (( AIDEVIX_MODERN_BASH )); then
    for k in "${!MSG_EN[@]}"; do
      n=$((n + 1))
      [[ -z "${MSG_EN[$k]}" ]] && empty=$((empty + 1))
    done
  else
    for k in "${!__MSG_V[@]}"; do
      n=$((n + 1))
      [[ -z "${__MSG_V[$k]}" ]] && empty=$((empty + 1))
    done
  fi
  [ "$empty" -eq 0 ]
  [ "$n" -gt 400 ]
}

# --- EN katalog: izoh/auth tarjimalari ------------------------------------
@test "EN katalog: agent izohi (desc) tarjimasi bor" {
  AIDEVIX_LANG=en load_selector
  run t "🧠 Anthropic'ning rasmiy Claude kod agenti"
  [ "$output" = "🧠 Anthropic's official Claude coding agent" ]
}

@test "EN katalog: login izohi (auth) tarjimasi bor" {
  AIDEVIX_LANG=en load_selector
  run t "🔑 ANTHROPIC_API_KEY yoki 💳 Claude Pro/Max"
  [ "$output" = "🔑 ANTHROPIC_API_KEY or 💳 Claude Pro/Max" ]
}

@test "build_rows: EN rejimda agent izohlari tarjima qilinadi" {
  AIDEVIX_LANG=en load_selector
  run build_rows "$REPO_CONFIG"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Anthropic's official Claude coding agent"* ]]
}

@test "parse_agents: Rovo CLI — inglizcha izoh, brauzer orqali kirish va Atlassian provayderi" {
  AIDEVIX_LANG=en load_selector
  run parse_agents "$REPO_CONFIG"
  [ "$status" -eq 0 ]
  local row
  row="$(printf '%s\n' "$output" | awk -F '\t' '$3 == "rovo"')"
  [[ "$row" == *"Atlassian coding assistant (manual install)"* ]]
  [[ "$row" == *"Sign in to Atlassian in your browser"* ]]
  [[ "$row" == *$'\tbrowser\tatlassian' ]]
}

@test "build_rows: UZ rejimda izohlar o'zbekcha qoladi" {
  run build_rows "$REPO_CONFIG"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Anthropic'ning rasmiy Claude kod agenti"* ]]
}

# --- --lang (qora-quti) ---------------------------------------------------
@test "--lang en: LANG_FILE'ga yozadi" {
  AIDEVIX_LANG="" run bash "$SELECTOR" --lang en
  [ "$status" -eq 0 ]
  [ "$(cat "$LANG_FILE")" = "en" ]
}

@test "--lang: saqlangan til keyingi ishga tushishga ta'sir qiladi" {
  AIDEVIX_LANG="" run bash "$SELECTOR" --lang en
  AIDEVIX_LANG="" run bash "$SELECTOR" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"USAGE:"* ]]
}

# --- bash 3.2 moslik qatlami (lib/compat.sh) -------------------------------
@test "compat: bash 3.2 yo'li (AIDEVIX_FORCE_COMPAT) katalogni BIR XIL yuklaydi" {
  # Zamonaviy yo'l (assotsiativ massiv) va 3.2 yo'li (parallel massivlar) bir
  # xil kalit/qiymatlarni berishi kerak. Bash 3.2 da bu test ikkala tomonni
  # ham compat yo'lidan o'tkazadi — baribir tarjimalarni solishtiradi.
  run bash -c '
    export AIDEVIX_LANG=en
    source "$1/lib/i18n.sh"
    keys=(); vals=()
    if (( AIDEVIX_MODERN_BASH )); then
      for k in "${!MSG_EN[@]}"; do keys+=("$k"); vals+=("${MSG_EN[$k]}"); done
    else
      keys=("${__MSG_K[@]}"); vals=("${__MSG_V[@]}")
    fi
    bad=0
    export AIDEVIX_FORCE_COMPAT=1
    source "$1/lib/i18n.sh"
    [ "${#__MSG_K[@]}" -eq "${#keys[@]}" ] || { echo "soni: ${#__MSG_K[@]} != ${#keys[@]}"; exit 1; }
    for i in "${!keys[@]}"; do
      t_v out "${keys[i]}"
      [ "$out" = "${vals[i]}" ] || { echo "farq: ${keys[i]}"; bad=1; }
    done
    exit $bad
  ' _ "$PROJECT_ROOT"
  [ "$status" -eq 0 ]
}

@test "compat: t() 3.2 yo'lida ham tarjima qiladi va noma'lum kalitni qaytaradi" {
  AIDEVIX_FORCE_COMPAT=1 AIDEVIX_LANG=en run bash -c '
    source "$1/lib/i18n.sh"
    t "🧠 Anthropic'"'"'ning rasmiy Claude kod agenti"; echo
    t "yo'"'"'q-bunday-kalit-%s" 7; echo
  ' _ "$PROJECT_ROOT"
  [ "${lines[0]}" = "🧠 Anthropic's official Claude coding agent" ]
  [ "${lines[1]}" = "yo'q-bunday-kalit-7" ]
}

@test "compat: smap_set/get/has/clear" {
  source "$PROJECT_ROOT/lib/compat.sh"
  smap_clear T
  smap_set T "a b" "1"; smap_set T "x" "two words"; smap_set T "a b" "3"
  smap_get_v v T "a b"; [ "$v" = "3" ]
  smap_get_v v T "x"; [ "$v" = "two words" ]
  smap_get_v v T "none" "dflt"; [ "$v" = "dflt" ]
  smap_has T "x"
  ! smap_has T "zzz"
  smap_set T "" "empty-key"; smap_get_v v T ""; [ "$v" = "empty-key" ]
  smap_clear T
  ! smap_has T "x"
}

@test "compat: lower_v ikkala yo'lda bir xil (ASCII kichik harf, emoji tegilmaydi)" {
  source "$PROJECT_ROOT/lib/compat.sh"
  lower_v a "Pro/MAX 🔑 API-Key"
  [ "$a" = "pro/max 🔑 api-key" ]
  AIDEVIX_MODERN_BASH=0 lower_v b "Pro/MAX 🔑 API-Key"
  [ "$b" = "$a" ]
}
