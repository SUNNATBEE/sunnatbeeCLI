#!/usr/bin/env bash
# shellcheck shell=bash
#
# lib/compat.sh — bash 3.2 (macOS'ning standart bash'i) bilan moslik qatlami.
#
# macOS oldindan o'rnatilgan bash 3.2.57 bilan keladi (GPLv3 sababli yangilanmaydi).
# Unda assotsiativ massivlar (`declare -A`), `declare -g`, `${x,,}` YO'Q. Bu fayl
# shu konstruksiyalar o'rniga ishlatiladigan KICHIK, FORK'SIZ yordamchilarni beradi:
#   • AIDEVIX_MODERN_BASH — 1 = bash >= 4 (tez yo'l), 0 = bash 3.2 yo'li.
#     `AIDEVIX_FORCE_COMPAT=1` bash 5'da ham 3.2 yo'lini majburlaydi (testlar uchun).
#   • lower_v <var> <matn>              — kichik harfga o'tkazish (ASCII).
#   • smap_set/smap_get_v/smap_has/smap_clear — kichik "kalit → qiymat" jadvallari.
#
# Qoida: bu faylda bash 4+ sintaksisi faqat `AIDEVIX_MODERN_BASH` tekshiruvi ichida.

if (( BASH_VERSINFO[0] >= 4 )) && [[ -z "${AIDEVIX_FORCE_COMPAT:-}" ]]; then
  AIDEVIX_MODERN_BASH=1
else
  AIDEVIX_MODERN_BASH=0
fi

# lower_v <var> <matn> — matnni kichik harfga o'tkazib <var>ga yozadi (fork'siz).
# bash 4+: `${s,,}`. bash 3.2: 26 ta almashtirish (faqat ASCII A-Z — emoji va
# o'zbekcha belgilar tegilmaydi; chaqiruvchilar faqat ASCII naqshlarni qidiradi).
lower_v() {
  local __v="$1" __s="$2"
  if (( AIDEVIX_MODERN_BASH )); then
    __s="${__s,,}"
  else
    __s="${__s//A/a}"; __s="${__s//B/b}"; __s="${__s//C/c}"; __s="${__s//D/d}"; __s="${__s//E/e}"; __s="${__s//F/f}";
    __s="${__s//G/g}"; __s="${__s//H/h}"; __s="${__s//I/i}"; __s="${__s//J/j}"; __s="${__s//K/k}"; __s="${__s//L/l}";
    __s="${__s//M/m}"; __s="${__s//N/n}"; __s="${__s//O/o}"; __s="${__s//P/p}"; __s="${__s//Q/q}"; __s="${__s//R/r}";
    __s="${__s//S/s}"; __s="${__s//T/t}"; __s="${__s//U/u}"; __s="${__s//V/v}"; __s="${__s//W/w}"; __s="${__s//X/x}";
    __s="${__s//Y/y}"; __s="${__s//Z/z}";
  fi
  printf -v "$__v" '%s' "$__s"
}

# --- Kichik "kalit -> qiymat" jadvallari (assotsiativ massiv o'rniga) --------
# Jadval BITTA oddiy satr o'zgaruvchisida (`__SMAP_<NOM>`) saqlanadi:
#   <RS>kalit<US>qiymat<RS>kalit<US>qiymat ...      (RS=\x1e, US=\x1f)
# Qidiruv — faqat bash naqsh-moslashuvi (fork yo'q). Katta jadvallar (inglizcha
# katalog) uchun EMAS — u alohida tuzilma (lib/i18n.sh). <NOM> — harf/raqam/_.

# smap_clear <nom> — jadvalni bo'shatadi.
smap_clear() { printf -v "__SMAP_$1" '%s' ''; }

# smap_has <nom> <kalit> — kalit bormi (0 = bor).
smap_has() {
  local __n="__SMAP_$1" __k=$'\x1e'"$2"$'\x1f'
  [[ "${!__n:-}" == *"$__k"* ]]
}

# smap_get_v <var> <nom> <kalit> [standart] — qiymatni <var>ga yozadi (yo'q
# bo'lsa [standart] yoki bo'sh).
smap_get_v() {
  local __v="$1" __n="__SMAP_$2" __k=$'\x1e'"$3"$'\x1f' __cur
  __cur="${!__n:-}"
  if [[ "$__cur" == *"$__k"* ]]; then
    __cur="${__cur#*"$__k"}"
    printf -v "$__v" '%s' "${__cur%%$'\x1e'*}"
  else
    printf -v "$__v" '%s' "${4:-}"
  fi
}

# smap_set <nom> <kalit> <qiymat> — qo'yadi (bor bo'lsa almashtiradi).
smap_set() {
  local __n="__SMAP_$1" __k=$'\x1e'"$2"$'\x1f' __cur __pre __post
  __cur="${!__n:-}"
  if [[ "$__cur" == *"$__k"* ]]; then
    __pre="${__cur%%"$__k"*}"
    __post="${__cur#*"$__k"}"
    if [[ "$__post" == *$'\x1e'* ]]; then __post=$'\x1e'"${__post#*$'\x1e'}"; else __post=""; fi
    __cur="${__pre}${__post}"
  fi
  printf -v "$__n" '%s' "${__cur}${__k}${3}"
}
