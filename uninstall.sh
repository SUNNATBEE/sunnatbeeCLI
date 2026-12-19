#!/usr/bin/env bash
#
# uninstall.sh — Aidevix CLI'ni olib tashlaydi.
#
# Nima qiladi:
#   1. .bashrc/.bash_profile/.bash_login/.zshrc/.profile'dagi ai-cli blokini (avval zaxira olib) olib tashlaydi.
#   2. ~/.local/bin/aidevix wrapper'ini va fish conf.d/aidevix.fish'ni o'chiradi.
#   3. Foydalanuvchi konfiguratsiyasini o'chirishni TAKLIF qiladi (so'ramasdan o'chirmaydi).
#
# Exit kodlari: 0 — muvaffaqiyat, 1 — xato.

set -Eeuo pipefail

INSTALL_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"

if [[ -r "$INSTALL_DIR/lib/common.sh" ]]; then
  # shellcheck source=lib/common.sh
  source "$INSTALL_DIR/lib/common.sh"
else
  log_info()    { printf '[i] %s\n' "$*" >&2; }
  log_warn()    { printf '[!] %s\n' "$*" >&2; }
  log_error()   { printf '[x] %s\n' "$*" >&2; }
  log_success() { printf '[✓] %s\n' "$*" >&2; }
  die() { local c="$1"; shift; log_error "$*"; exit "$c"; }
fi

trap 'die 1 "O\047chirish xato bilan to\047xtadi (qator: $LINENO)."' ERR

readonly USER_CONFIG_DIR="$HOME/.config/ai-cli"
readonly BIN_DIR="$HOME/.local/bin"
readonly CMD_LINK="$BIN_DIR/aidevix"
readonly STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/ai-cli"
readonly FISH_SNIPPET="${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/aidevix.fish"
readonly CREATED_LIST="$USER_CONFIG_DIR/created-rc"
readonly MARK_BEGIN="# >>> ai-cli (boshlanish) >>>"
readonly MARK_END="# <<< ai-cli (oxir) <<<"

# strip_block <fayl> — mazmunni ai-cli bloksiz STDOUT'ga chiqaradi (blokdan oldingi,
# o'zimiz qo'shgan bitta bo'sh qator ham ketadi). install.sh dagi bilan bir xil.
strip_block() {
  awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
    { line = $0; sub(/\r$/, "", line) }          # CRLF fayllar (Git Bash + Notepad)
    skip { if (line == e) skip = 0; next }
    line == b { skip = 1; if (pend > 0) pend--; next }
    line ~ /^[ \t]*$/ { held[++pend] = $0; next }
    { for (i = 1; i <= pend; i++) print held[i]; pend = 0; print }
    END { for (i = 1; i <= pend; i++) print held[i] }
  ' "$1"
}

# remove_block_from <fayl> — blokni (zaxira olib) olib tashlaydi. Yozish `cat >` bilan:
# symlink (stow/chezmoi) va ruxsat saqlanadi. Qolgan mazmun bo'sh bo'lsa (installer
# yaratgan fayl — `created-rc` ro'yxatida) va fayl symlink bo'lmasa — fayl o'chiriladi: bo'sh ~/.bash_profile
# keyingi ~/.profile'ni "soyalab" qo'yardi.
remove_block_from() {
  local rc="$1"
  [[ -e "$rc" ]] || return 0
  grep -qF "$MARK_BEGIN" "$rc" || { log_info "Blok topilmadi: $rc"; return 0; }

  local ts backup tmp
  ts="$(date +%Y%m%d-%H%M%S)"
  backup="${rc}.aicli-backup-${ts}"
  cp -p -- "$rc" "$backup"
  log_success "Zaxira yaratildi: $backup"

  tmp="$(mktemp)"
  strip_block "$rc" >"$tmp"
  if [[ ! -L "$rc" ]] && ! grep -q '[^[:space:]]' "$tmp" && grep -qxF -- "$rc" "$CREATED_LIST" 2>/dev/null; then
    rm -f -- "$rc"
    log_success "ai-cli bloki olib tashlandi, bo'sh fayl o'chirildi: $rc"
  else
    cat "$tmp" >"$rc"
    log_success "ai-cli bloki olib tashlandi: $rc"
  fi
  rm -f -- "$tmp"
}

main() {
  printf '\n%s🧹 Aidevix CLI — o\047chirish%s\n\n' "${C_BOLD:-}" "${C_RESET:-}"

  # install.sh platforma/shell'ga qarab turli faylga yozadi — hammasini tozalaymiz.
  remove_block_from "$HOME/.bashrc"
  remove_block_from "$HOME/.bash_profile"
  remove_block_from "$HOME/.bash_login"
  remove_block_from "${ZDOTDIR:-$HOME}/.zshrc"
  [[ "${ZDOTDIR:-$HOME}" == "$HOME" ]] || remove_block_from "$HOME/.zshrc"
  remove_block_from "$HOME/.profile"

  # fish: conf.d/aidevix.fish butunlay bizniki — faylni o'chiramiz.
  if [[ -e "$FISH_SNIPPET" ]]; then
    rm -f -- "$FISH_SNIPPET"
    log_success "Olib tashlandi: $FISH_SNIPPET"
  fi

  local f
  for f in "$CMD_LINK" "$CMD_LINK.cmd" "$CMD_LINK.ps1"; do
    if [[ -L "$f" || -e "$f" ]]; then
      rm -f -- "$f"
      log_success "Olib tashlandi: $f"
    fi
  done

  rm -f -- "$CREATED_LIST"

  if [[ -d "$STATE_DIR" ]]; then
    rm -rf -- "$STATE_DIR"
    log_success "Holat fayllari olib tashlandi: $STATE_DIR"
  fi

  if [[ -d "$USER_CONFIG_DIR" ]]; then
    log_warn "Foydalanuvchi konfiguratsiyasi hali mavjud: $USER_CONFIG_DIR"
    log_warn "O'chirish uchun: rm -rf '$USER_CONFIG_DIR'"
  fi

  printf '\n'
  log_success "Tugadi. Terminalni qayta oching yoki shell rc'ni qayta yuklang."
}

main "$@"
