#!/usr/bin/env bash
# tests/compat_bash32.sh — bash 3.2 (stock macOS) bilan MOSLIK smoke-testi.
#
# CLI'ni TIZIM bash'i bilan (standart /bin/bash; AIDEVIX_TEST_BASH bilan almashtiring)
# non-interaktiv ishga tushiradi va install.sh/uninstall.sh'ni vaqtincha HOME'ga
# zsh / bash / fish uchun o'rnatib-o'chiradi. Hech narsa haqiqiy HOME'ga yozilmaydi.
#
# Ishlatish:  bash tests/compat_bash32.sh        (yoki: make test-compat)
# Chiqish kodi: 0 — hammasi o'tdi, 1 — kamida bitta tekshiruv yiqildi.
#
# Eslatma: skriptning O'ZI ham bash 3.2 da ishlaydi (assotsiativ massivsiz).

exec </dev/null   # interaktiv so'rovlar (til tanlash va h.k.) hech qachon kutib qolmasin

REPO="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." >/dev/null 2>&1 && pwd)"
B="${AIDEVIX_TEST_BASH:-/bin/bash}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/aidevix-compat.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; [[ -z "${2:-}" ]] || printf '%s\n' "$2" | sed 's/^/       | /' | head -8; }

# check <nom> <kutilgan-qism> <buyruq...> — chiqishda qism bo'lishi + exit 0.
check() {
  local name="$1" want="$2"; shift 2
  local out rc=0
  out="$("$@" 2>&1)" || rc=$?
  if [[ $rc -eq 0 && "$out" == *"$want"* ]]; then ok "$name"; else bad "$name (rc=$rc, kutilgan: $want)" "$out"; fi
}

echo "bash: $("$B" -c 'echo $BASH_VERSION')  ($B)"

# --- 1) CLI non-interaktiv buyruqlari (3.2 yo'li majburlanadi) -----------------
export HOME="$TMP/home"; mkdir -p "$HOME"
export NO_COLOR=1 CI=1 AI_NO_ANIM=1 AIDEVIX_NO_AUTOUPDATE=1 AIDEVIX_MODELS_NO_PROBE=1 LC_ALL=C
export AIDEVIX_NO_REEXEC=1          # zamonaviy bash'ga o'tmaymiz — aynan 3.2'ni sinaymiz
export XDG_STATE_HOME="$TMP/state" XDG_CONFIG_HOME="$TMP/config"
SEL="$REPO/bin/ai-selector.sh"

check "--version"            "Aidevix CLI"      "$B" "$SEL" --version
check "--help"               "FOYDALANISH"      "$B" "$SEL" --help
check "--list"               "Claude Code"      "$B" "$SEL" --list
check "--doctor"             "bash"             "$B" "$SEL" --doctor
check "--models --list"      "Qwen"             "$B" "$SEL" --models --list
check "EN: --list"           "installed"        env AIDEVIX_LANG=en "$B" "$SEL" --list
check "EN: --help"           "USAGE"            env AIDEVIX_LANG=en "$B" "$SEL" --help
check "EN: --models --list"  "ready"            env AIDEVIX_LANG=en "$B" "$SEL" --models --list
check "--lang en"            ""                 "$B" "$SEL" --lang en
check "--lang saqlandi (en)" "USAGE"            "$B" "$SEL" --help
check "--lang uz"            ""                 "$B" "$SEL" --lang uz
check "--icons ascii"        ""                 "$B" "$SEL" --icons ascii
check "menyu kadri (DUMP)"   "Aidevix"          env AIDEVIX_UI_DUMP=1 "$B" "$SEL"
check "models kadri (DUMP)"  "Aidevix"          env AIDEVIX_UI_DUMP=1 "$B" "$SEL" --models

# 3.2 da `"${x//p/"r"}"` ichki qo'shtirnoqlarni LITERAL qoldiradi (models_label_v regressiyasi).
out="$("$B" "$SEL" --models --list 2>&1)" || true
if [[ "$out" != *'"(lokal)"'* && "$out" != *'"(local)"'* ]]; then ok "model yorliqlarida ortiqcha qo'shtirnoq yo'q"
else bad "model yorliqlarida qo'shtirnoq" "$out"; fi

# bo'sh ID/kalit holatlari "unbound variable" bermasin
out="$(AIDEVIX_MODELS_CONF=/nonexistent "$B" "$SEL" --models --list 2>&1)" || true
if [[ "$out" != *"unbound"* && "$out" != *"bad substitution"* && "$out" != *"invalid option"* ]]; then
  ok "3.2 xato xabarlari yo'q (unbound/bad substitution/invalid option)"
else bad "3.2 xato xabarlari" "$out"; fi

# --- 2) install.sh + uninstall.sh (zsh / bash / fish) ---------------------------
# Soxta fzf — tarmoqqa chiqmaslik uchun.
STUB="$TMP/stub"; mkdir -p "$STUB"; printf '#!/bin/sh\nexit 0\n' >"$STUB/fzf"; chmod +x "$STUB/fzf"

# run_install <shell> <os>  -> HOME=$H ni to'ldiradi
H=""
run_install() {
  H="$(mktemp -d "$TMP/h.XXXXXX")"
  env -i HOME="$H" SHELL="$1" AIDEVIX_FORCE_OS="$2" NO_COLOR=1 AIDEVIX_NO_REEXEC=1 \
      PATH="$STUB:/usr/bin:/bin" "$B" "$REPO/install.sh" >"$TMP/install.log" 2>&1
}

# fresh_login <shell-bin> <HOME> <flags...> — toza muhitda login shell'da aidevix --version.
fresh_login() {
  local sh="$1" home="$2"; shift 2
  env -i HOME="$home" PATH=/usr/bin:/bin AIDEVIX_NO_AUTOUPDATE=1 AIDEVIX_NO_REEXEC=1 \
      "$sh" "$@" 'aidevix --version' 2>&1
}

for spec in "zsh:/bin/zsh:darwin:.zshrc" "bash:/bin/bash:darwin:.bash_profile" "bash:/bin/bash:linux:.bashrc"; do
  IFS=: read -r kind sh os rcname <<<"$spec"
  [[ -x "$sh" ]] || { echo "  skip $kind ($sh yo'q)"; continue; }
  if run_install "$sh" "$os"; then ok "install ($kind/$os) exit 0"; else bad "install ($kind/$os)" "$(tail -5 "$TMP/install.log")"; continue; fi
  if grep -qF '# >>> ai-cli (boshlanish) >>>' "$H/$rcname"; then ok "blok $rcname'da"; else bad "blok $rcname'da yo'q"; fi
  if [[ -x "$H/.local/bin/aidevix" ]]; then ok "wrapper bor"; else bad "wrapper yo'q"; fi
  if [[ ! -e "$H/.local/bin/aidevix.cmd" ]]; then ok "cmd/ps1 yozilmagan"; else bad "cmd/ps1 yozilgan"; fi
  case "$kind" in
    zsh)  flags=(-l -i -c) ;;
    bash) flags=(-l -c) ;;
  esac
  out="$(fresh_login "$sh" "$H" "${flags[@]}")"
  if [[ "$out" == *"Aidevix CLI"* ]]; then ok "toza login $kind'da 'aidevix --version' ($os)"
  else
    # Linux+bash: login shell ~/.bashrc'ni o'qimaydi (Debian'da ~/.profile uni yuklaydi) —
    # interaktiv shell bilan tekshiramiz.
    out="$(fresh_login "$sh" "$H" -i -c)"
    if [[ "$out" == *"Aidevix CLI"* ]]; then ok "toza interaktiv $kind'da 'aidevix --version' ($os)"
    else bad "toza $kind'da aidevix topilmadi ($os)" "$out"; fi
  fi
  # idempotentlik
  run_install "$sh" "$os" || true
  n="$(grep -cF '# >>> ai-cli (boshlanish) >>>' "$H/$rcname")"
  if [[ "$n" -eq 1 ]]; then ok "qayta install dublikat qilmaydi"; else bad "dublikat: $n ta blok"; fi
  # uninstall
  env -i HOME="$H" PATH=/usr/bin:/bin NO_COLOR=1 AIDEVIX_NO_REEXEC=1 "$B" "$REPO/uninstall.sh" >"$TMP/un.log" 2>&1 || bad "uninstall exit" "$(tail -5 "$TMP/un.log")"
  if ! grep -qF '# >>> ai-cli (boshlanish) >>>' "$H/$rcname" 2>/dev/null && [[ ! -e "$H/.local/bin/aidevix" ]]; then ok "uninstall tozaladi ($kind/$os)"; else bad "uninstall qoldiq qoldirdi ($kind/$os)"; fi
done

# fish — fish o'rnatilmagan bo'lishi mumkin: snippet faylini tekshiramiz (ishga tushirmaymiz).
if run_install /usr/bin/fish linux; then ok "install (fish) exit 0"; else bad "install (fish)" "$(tail -5 "$TMP/install.log")"; fi
FF="$H/.config/fish/conf.d/aidevix.fish"
if [[ -f "$FF" ]] && grep -q 'set -gx PATH "$HOME/.local/bin" $PATH' "$FF" && [[ ! -e "$H/.profile" ]]; then ok "fish snippet yozildi, ~/.profile'ga tegilmadi"; else bad "fish snippet"; fi
if command -v fish >/dev/null 2>&1; then
  out="$(env -i HOME="$H" PATH=/usr/bin:/bin:"$(dirname "$(command -v fish)")" fish -l -c 'aidevix --version' 2>&1)"
  if [[ "$out" == *"Aidevix CLI"* ]]; then ok "fish'da 'aidevix --version'"; else bad "fish'da aidevix" "$out"; fi
else echo "  skip fish ishga tushirish (fish yo'q)"; fi
env -i HOME="$H" PATH=/usr/bin:/bin NO_COLOR=1 "$B" "$REPO/uninstall.sh" >/dev/null 2>&1 || true
if [[ ! -e "$FF" ]]; then ok "uninstall fish snippetni o'chirdi"; else bad "fish snippet qoldi"; fi

echo
echo "natija: $PASS o'tdi, $FAIL yiqildi"
[[ $FAIL -eq 0 ]]
