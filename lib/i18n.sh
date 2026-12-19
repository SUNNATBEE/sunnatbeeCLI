#!/usr/bin/env bash
# shellcheck shell=bash
#
# lib/i18n.sh — yengil ko'p tillilik (i18n) qatlami.
#
# Dizayn: GETTEXT uslubi. O'zbekcha manba matni KALIT bo'ladi; inglizcha
# tarjima `lib/i18n/en.sh` da (assotsiativ massiv `MSG_EN`). Tarjima topilmasa
# — o'zbekcha manba o'zgarishsiz qaytadi. Shu tufayli:
#   • o'zbekcha (standart) til uchun hech narsa migratsiya qilish shart emas;
#   • tarjima qisman bo'lsa ham hech narsa buzilmaydi (uz'ga qaytadi).
#
# Til tanlash tartibi (birinchi mos kelgani):
#   1) AIDEVIX_LANG=uz|en        — aniq, hammasidan ustun
#   2) LC_ALL / LC_MESSAGES / LANG locale'i:
#        uz*           → uz
#        C / POSIX / '' → uz   (standart/minimal — loyiha tili)
#        boshqa har qanday (en*, ru*, de* ...) → en  (xalqaro o'qiluvchanlik)
#
# Foydalanuvchi xohlagan tilni majburlashi mumkin:  export AIDEVIX_LANG=en

# bash 3.2 moslik qatlami (AIDEVIX_MODERN_BASH, smap_*, lower_v).
__i18n_self="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
# shellcheck source=compat.sh
source "$__i18n_self/compat.sh"
unset __i18n_self

# aidevix_detect_lang — joriy tilni aniqlaydi: "uz" yoki "en".
aidevix_detect_lang() {
  local l="${AIDEVIX_LANG:-${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}}"
  case "$l" in
    uz|uz[_.-]*)                           printf 'uz' ;;
    ''|C|POSIX|C.[!a-z]*|C.*|POSIX.*)      printf 'uz' ;;
    en|en[_.-]*)                           printf 'en' ;;
    *)                                     printf 'en' ;;
  esac
}

# Joriy til bir marta hal qilinadi (qayta hisoblamaslik uchun).
AIDEVIX_LANG_RESOLVED="$(aidevix_detect_lang)"

# Inglizcha katalog. Faqat "en" rejimida yuklanadi (uz uchun keraksiz I/O yo'q).
#
# bash >= 4: `MSG_EN` — haqiqiy assotsiativ massiv, en.sh to'g'ridan-to'g'ri
#   `source` qilinadi.
#   `-g` SHART: bu fayl funksiya ichidan ham `source` qilinadi (testlarda
#   load_selector, ishlab chiqarishda aidevix_set_lang). `-g` bo'lmasa massiv
#   O'SHA FUNKSIYAGA LOKAL bo'lib qoladi va chiqishda yo'qoladi — keyin
#   `${MSG_EN[$kalit]}` indeksli massiv sifatida o'qilib, kalitni arifmetik
#   hisoblashga urinadi ("syntax error: operand expected") va tarjima jim
#   ishlamay qo'yadi.
#   `=()` ham SHART: `declare -gA MSG_EN` qiymat BERMAYDI — `${#MSG_EN[@]}`
#   `set -u` ostida "unbound variable" bo'lib skriptni JIMGINA yiqitadi.
#
# bash 3.2 (macOS standart): assotsiativ massiv yo'q. en.sh ning
#   `MSG_EN["kalit"]="qiymat"` qatorlari `aidevix_load_catalog` da o'qilib,
#   parallel massivlarga (__MSG_K/__MSG_V) yoziladi; qidiruv UZUNLIK bo'yicha
#   guruhlanadi (__MSG_B_<uzunlik> = indekslar ro'yxati) — fork'siz va tez.
if (( AIDEVIX_MODERN_BASH )); then
  declare -gA MSG_EN=()
else
  __MSG_K=(); __MSG_V=()
fi
# Katalog yuklanganmi (0/1) — `${#MSG_EN[@]}` ning har ikki rejim uchun o'rnini bosadi.
AIDEVIX_CATALOG_LOADED=0

# aidevix_load_catalog <fayl> — inglizcha katalogni yuklaydi (har ikki rejimda).
aidevix_load_catalog() {
  local __f="$1"
  [[ -r "$__f" ]] || return 0
  if (( AIDEVIX_MODERN_BASH )); then
    # shellcheck source=i18n/en.sh
    source "$__f"
  else
    local __l __kp __vp __k __val __n __bn __cur __i IFS=" "
    # Qayta yuklashda eski guruhlar qolib ketmasin.
    for __bn in ${!__MSG_B_*}; do unset "$__bn"; done
    __MSG_K=(); __MSG_V=()
    while IFS= read -r __l || [[ -n "$__l" ]]; do
      [[ "$__l" == 'MSG_EN["'* ]] || continue
      __l="${__l#MSG_EN\[}"
      __kp="${__l%%\"]=\"*}\""
      __vp="\"${__l#*\"]=\"}"
      # en.sh — ishonchli, repo ichidagi fayl; `source` qilinganda ham aynan
      # shu qo'shtirnoq-kengaytirish qoidalari qo'llanardi.
      eval "__k=$__kp __val=$__vp"
      __bn="__MSG_B_${#__k}"; __cur="${!__bn:-}"
      # Takroriy kalit: oxirgisi g'olib (assotsiativ massiv bilan bir xil).
      __n=""
      for __i in $__cur; do
        if [[ "${__MSG_K[__i]}" == "$__k" ]]; then __n="$__i"; break; fi
      done
      if [[ -n "$__n" ]]; then __MSG_V[__n]="$__val"; continue; fi
      __n="${#__MSG_K[@]}"
      __MSG_K[__n]="$__k"; __MSG_V[__n]="$__val"
      printf -v "$__bn" '%s' "${__cur}${__n} "
    done <"$__f"
  fi
  AIDEVIX_CATALOG_LOADED=1
}

# aidevix_msg_en_v <var> <manba> — (faqat bash 3.2 yo'li) tarjimani <var>ga yozadi;
# topilmasa 1 qaytaradi.
aidevix_msg_en_v() {
  local __v="$1" __s="$2" __bn="__MSG_B_${#2}" __i IFS=' '
  for __i in ${!__bn:-}; do
    if [[ "${__MSG_K[__i]}" == "$__s" ]]; then
      printf -v "$__v" '%s' "${__MSG_V[__i]}"
      return 0
    fi
  done
  return 1
}

if [[ "$AIDEVIX_LANG_RESOLVED" == "en" ]]; then
  __i18n_dir="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
  aidevix_load_catalog "$__i18n_dir/i18n/en.sh"
  unset __i18n_dir
fi

# t_v <var> <manba> [argumentlar...] — t() ning FORK'SIZ varianti: natijani
# stdout'ga emas, o'zgaruvchiga yozadi. `$(t ...)` — buyruq-almashtirish, ya'ni
# har chaqiruvda fork; konfiguratsiyani o'qish (parse_agents) va menyu chizish
# yo'llarida bu yuzlab fork bo'lib, Windows/MSYS'da sezilarli sekinlashtiradi.
t_v() {
  local __v="$1" __src="$2"; shift 2
  local __out="$__src"
  if [[ "${AIDEVIX_LANG_RESOLVED:-uz}" == "en" ]]; then
    if (( AIDEVIX_MODERN_BASH )); then
      # `+x` — bo'sh tarjima ham hisobga olinsin (t() bilan bir xil semantika).
      if [[ -n "${MSG_EN[$__src]+x}" ]]; then __out="${MSG_EN[$__src]}"; fi
    else
      aidevix_msg_en_v __out "$__src" || __out="$__src"
    fi
  fi
  if (( $# )); then
    # shellcheck disable=SC2059  # $__out — ataylab format-satr
    printf -v "$__v" "$__out" "$@"
  else
    printf -v "$__v" '%s' "$__out"
  fi
}

# aidevix_set_lang <uz|en> — tilni MAJBURAN o'rnatadi (picker yoki saqlangan
# tanlovdan keyin). Kerak bo'lsa inglizcha katalogni yuklaydi.
aidevix_set_lang() {
  case "$1" in
    en) AIDEVIX_LANG_RESOLVED=en ;;
    uz) AIDEVIX_LANG_RESOLVED=uz ;;
    *)  return 1 ;;
  esac
  if [[ "$AIDEVIX_LANG_RESOLVED" == "en" ]] && (( ! AIDEVIX_CATALOG_LOADED )); then
    local d; d="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
    aidevix_load_catalog "$d/i18n/en.sh"
  fi
  return 0
}

# t <uz-manba> [printf-arg...]
#   O'zbekcha manbani KALIT sifatida ishlatib, joriy tildagi matnni QAYTARADI
#   (chop etmaydi — odatdagi printf/log oqimiga mos). Argument berilsa, matn
#   printf format-satri sifatida ishlatiladi (masalan "%s").
t() {
  local fmt="$1"; shift
  if [[ "$AIDEVIX_LANG_RESOLVED" == "en" ]]; then
    if (( AIDEVIX_MODERN_BASH )); then
      if [[ -n "${MSG_EN[$fmt]+x}" ]]; then fmt="${MSG_EN[$fmt]}"; fi
    else
      aidevix_msg_en_v fmt "$fmt" || true
    fi
  fi
  if (( $# > 0 )); then
    # shellcheck disable=SC2059  # fmt — ataylab format-satr
    printf "$fmt" "$@"
  else
    printf '%s' "$fmt"
  fi
}
