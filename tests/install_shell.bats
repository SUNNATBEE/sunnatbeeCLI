#!/usr/bin/env bats
# install_shell.bats — install.sh / uninstall.sh: platforma + shell bo'yicha rc
# fayl tanlash, idempotentlik, fish snippet, wrapper va yakuniy xabar.
#
# Hammasi VAQTINCHALIK HOME ichida; fzf soxta (stub) — tarmoq kerak emas.
# Platforma AIDEVIX_FORCE_OS bilan majburlanadi, shell — SHELL bilan.

load test_helper

setup() {
  setup_env
  export AIDEVIX_NO_REEXEC=1
  STUBBIN="$BATS_TEST_TMPDIR/stubbin"
  mkdir -p "$STUBBIN"
  printf '#!/bin/sh\nexit 0\n' >"$STUBBIN/fzf"; chmod +x "$STUBBIN/fzf"
  export PATH="$STUBBIN:$PATH"
  INSTALL="$PROJECT_ROOT/install.sh"
  UNINSTALL="$PROJECT_ROOT/uninstall.sh"
}

# rc_for <os> <shell> — detect_shell_rc natijasi (HOME'ga nisbatan).
rc_for() {
  AIDEVIX_FORCE_OS="$1" SHELL="$2" bash -c 'source "$1"; detect_shell_rc' _ "$INSTALL"
}

# --- detect_shell_rc: platforma x shell ------------------------------------
@test "detect_shell_rc: macOS + zsh -> ~/.zshrc" {
  run rc_for darwin /bin/zsh
  [ "$output" = "$HOME/.zshrc" ]
}

@test "detect_shell_rc: Linux + zsh -> ~/.zshrc" {
  run rc_for linux /usr/bin/zsh
  [ "$output" = "$HOME/.zshrc" ]
}

@test "detect_shell_rc: macOS + bash -> ~/.bash_profile (Terminal login shell)" {
  run rc_for darwin /bin/bash
  [ "$output" = "$HOME/.bash_profile" ]
}

@test "detect_shell_rc: macOS + bash, faqat ~/.profile bor -> ~/.profile (soyalamaymiz)" {
  : >"$HOME/.profile"
  run rc_for darwin /bin/bash
  [ "$output" = "$HOME/.profile" ]
}

@test "detect_shell_rc: macOS + bash, ~/.bash_profile bor -> o'sha (hatto .profile bo'lsa ham)" {
  : >"$HOME/.profile"; : >"$HOME/.bash_profile"
  run rc_for darwin /bin/bash
  [ "$output" = "$HOME/.bash_profile" ]
}

@test "detect_shell_rc: Linux + bash -> ~/.bashrc" {
  run rc_for linux /bin/bash
  [ "$output" = "$HOME/.bashrc" ]
}

@test "detect_shell_rc: Windows (Git Bash) + bash -> ~/.bashrc (o'zgarmagan)" {
  run rc_for windows /usr/bin/bash
  [ "$output" = "$HOME/.bashrc" ]
}

@test "detect_shell_rc: fish -> conf.d/aidevix.fish (har ikki OS'da)" {
  run rc_for darwin /opt/homebrew/bin/fish
  [ "$output" = "$XDG_CONFIG_HOME/fish/conf.d/aidevix.fish" ]
  run rc_for linux /usr/bin/fish
  [ "$output" = "$XDG_CONFIG_HOME/fish/conf.d/aidevix.fish" ]
}

@test "detect_shell_rc: noma'lum shell (dash/ksh) -> ~/.profile" {
  run rc_for linux /bin/dash
  [ "$output" = "$HOME/.profile" ]
  run rc_for darwin /bin/ksh
  [ "$output" = "$HOME/.profile" ]
}

# --- to'liq o'rnatish ------------------------------------------------------
do_install() {  # do_install <os> <shell>
  AIDEVIX_FORCE_OS="$1" SHELL="$2" run bash "$INSTALL"
}

@test "install (Linux+bash): blok ~/.bashrc'ga yoziladi, ikkinchi marta DUBLIKAT yo'q" {
  do_install linux /bin/bash
  [ "$status" -eq 0 ]
  grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bashrc"
  do_install linux /bin/bash
  [ "$status" -eq 0 ]
  [ "$(grep -cF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bashrc")" -eq 1 ]
  # mavjud rc zaxiralanadi
  ls "$HOME"/.bashrc.aicli-backup-* >/dev/null
}

@test "install (macOS+bash): ~/.bash_profile'ga yoziladi, ~/.bashrc'ga ENG TEGILMAYDI" {
  printf 'export MY_BASHRC=1\n' >"$HOME/.bashrc"
  do_install darwin /bin/bash
  [ "$status" -eq 0 ]
  grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bash_profile"
  ! grep -q '\.bashrc' "$HOME/.bash_profile"       # .bashrc'ni yuklash qatori YO'Q
  [ "$(cat "$HOME/.bashrc")" = "export MY_BASHRC=1" ]
  run env -i HOME="$HOME" PATH=/usr/bin:/bin bash -l -c 'command -v aidevix'
  [[ "$output" == *"$HOME/.local/bin/aidevix"* ]]
}

@test "install (macOS+bash): .bashrc .bash_profile'ni yuklasa — REKURSIYA/segfault YO'Q (regressiya)" {
  printf '[ -r ~/.bash_profile ] && . ~/.bash_profile\n' >"$HOME/.bashrc"
  printf 'export X=1\n' >"$HOME/.bash_profile"
  do_install darwin /bin/bash
  [ "$status" -eq 0 ]
  run env -i HOME="$HOME" PATH=/usr/bin:/bin bash -lc 'echo ok-$X'
  [ "$status" -eq 0 ]
  [ "$output" = "ok-1" ]
}

@test "install (zsh): ~/.zshrc'ga yoziladi" {
  do_install darwin /bin/zsh
  [ "$status" -eq 0 ]
  grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/.zshrc"
  [ ! -e "$HOME/.bash_profile" ]
}

@test "install (fish): conf.d/aidevix.fish yoziladi, ~/.profile'ga TEGILMAYDI" {
  do_install linux /usr/bin/fish
  [ "$status" -eq 0 ]
  local f="$XDG_CONFIG_HOME/fish/conf.d/aidevix.fish"
  [ -f "$f" ]
  grep -q 'set -gx PATH "$HOME/.local/bin" $PATH' "$f"
  [ ! -e "$HOME/.profile" ]
  do_install linux /usr/bin/fish   # idempotent
  [ "$(grep -c 'set -gx PATH' "$f")" -eq 1 ]
}

@test "install: macOS/Linux'da cmd/ps1 wrapper YOZILMAYDI, Windows'da yoziladi" {
  do_install linux /bin/bash
  [ -x "$HOME/.local/bin/aidevix" ]
  [ ! -e "$HOME/.local/bin/aidevix.cmd" ]
  do_install windows /usr/bin/bash
  [ -e "$HOME/.local/bin/aidevix.cmd" ]
  [ -e "$HOME/.local/bin/aidevix.ps1" ]
}

@test "install: wrapper ishlaydi (toza muhitda --version)" {
  do_install linux /bin/bash
  run env -i HOME="$HOME" PATH="$HOME/.local/bin:/usr/bin:/bin" AIDEVIX_NO_AUTOUPDATE=1 aidevix --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"Aidevix CLI"* ]]
}

@test "install: wrapper zamonaviy bash'ni afzal ko'radi (3.2 da bo'lsa) va AIDEVIX_NO_REEXEC'ni hurmat qiladi" {
  do_install linux /bin/bash
  grep -q 'BASH_VERSINFO' "$HOME/.local/bin/aidevix"
  grep -q 'AIDEVIX_NO_REEXEC' "$HOME/.local/bin/aidevix"
  grep -q '/opt/homebrew/bin/bash' "$HOME/.local/bin/aidevix"
}

# --- yakuniy xabar ---------------------------------------------------------
@test "yakuniy xabar: macOS/Linux — 'yangi terminal', Git Bash tilga olinmaydi" {
  do_install darwin /bin/zsh
  [[ "$output" == *"yangi terminal"* ]]
  [[ "$output" != *"Git Bash"* ]]
  AIDEVIX_LANG=en do_install linux /bin/bash
  [[ "$output" == *"open a new terminal"* ]]
  [[ "$output" != *"Git Bash"* ]]
}

@test "yakuniy xabar: Windows — Git Bash matni saqlanadi" {
  do_install windows /usr/bin/bash
  [[ "$output" == *"Git Bash"* ]]
}

# --- uninstall --------------------------------------------------------------
@test "uninstall: har bir install variantining izlarini tozalaydi" {
  printf 'export KEEP=1\n' >"$HOME/.bashrc"
  do_install darwin /bin/bash
  do_install linux /usr/bin/fish
  do_install darwin /bin/zsh
  run bash "$UNINSTALL"
  [ "$status" -eq 0 ]
  ! grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bash_profile"
  ! grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/.zshrc"
  [ ! -e "$XDG_CONFIG_HOME/fish/conf.d/aidevix.fish" ]
  [ ! -e "$HOME/.local/bin/aidevix" ]
  grep -q 'KEEP=1' "$HOME/.bashrc"   # begona qatorlarga tegilmaydi
}

# --- idempotentlik (baytma-bayt) --------------------------------------------
@test "install: qayta ishga tushirish rc faylni BAYTMA-BAYT o'zgartirmaydi" {
  printf 'export A=1\n\nalias x=y\n' >"$HOME/.zshrc"
  do_install darwin /bin/zsh
  cp "$HOME/.zshrc" "$BATS_TEST_TMPDIR/after1"
  do_install darwin /bin/zsh
  do_install darwin /bin/zsh
  cmp "$HOME/.zshrc" "$BATS_TEST_TMPDIR/after1"
}

@test "install: bo'sh/yangi rc ham baytma-bayt barqaror (boshida ortiqcha bo'sh qator yo'q)" {
  do_install linux /bin/bash
  cp "$HOME/.bashrc" "$BATS_TEST_TMPDIR/b1"
  do_install linux /bin/bash
  cmp "$HOME/.bashrc" "$BATS_TEST_TMPDIR/b1"
  [ -n "$(head -1 "$HOME/.bashrc")" ]
}

@test "install (fish): mazmun o'zgarmasa yangi zaxira YARATILMAYDI" {
  do_install linux /usr/bin/fish
  do_install linux /usr/bin/fish
  do_install linux /usr/bin/fish
  [ "$(ls "$XDG_CONFIG_HOME"/fish/conf.d/ | grep -c 'aicli-backup')" -le 1 ]
  [ "$(ls "$XDG_CONFIG_HOME"/fish/conf.d/ | grep -c 'aicli-backup')" -eq 0 ]
}

# --- migratsiya ---------------------------------------------------------------
@test "install: eski versiya bloki ~/.bashrc'da qolgan bo'lsa — macOS'da bitta nusxa qoladi" {
  printf 'export KEEP=1\n' >"$HOME/.bashrc"
  do_install linux /bin/bash        # eski xulq: blok ~/.bashrc'da
  grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bashrc"
  do_install darwin /bin/bash       # endi macOS: ~/.bash_profile
  [ "$status" -eq 0 ]
  ! grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bashrc"
  grep -q 'KEEP=1' "$HOME/.bashrc"
  [ "$(grep -cF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bash_profile")" -eq 1 ]
}

@test "install: ko'p-shell — bash o'rnatishi .zshrc'dagi blokni O'CHIRMAYDI (va aksincha)" {
  printf 'export Z=1\n' >"$HOME/.zshrc"; printf 'export B=1\n' >"$HOME/.bashrc"
  do_install darwin /bin/zsh
  do_install linux /bin/bash
  [ "$(grep -cF '# >>> ai-cli (boshlanish) >>>' "$HOME/.zshrc")" -eq 1 ]
  [ "$(grep -cF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bashrc")" -eq 1 ]
  [ -x /bin/zsh ] || return 0
  run env -i HOME="$HOME" PATH=/usr/bin:/bin /bin/zsh -ic 'command -v aidevix'
  [[ "$output" == *"$HOME/.local/bin/aidevix"* ]]
}

@test "install: macOS+bash — faqat ~/.bashrc'dagi eski blok ko'chiriladi, .zshrc'ga tegilmaydi" {
  do_install darwin /bin/zsh
  do_install linux /bin/bash        # eski xulq: ~/.bashrc'da blok
  do_install darwin /bin/bash       # macOS: ~/.bash_profile
  [ "$(grep -cF '# >>> ai-cli (boshlanish) >>>' "$HOME/.zshrc")" -eq 1 ]
  [ "$(grep -cF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bash_profile")" -eq 1 ]
  ! grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bashrc"
}

# --- CRLF (Git Bash + Notepad) ----------------------------------------------------
@test "CRLF .bashrc: ikki marta o'rnatish — 1 ta blok; uninstall — 0 ta" {
  printf 'export B=1\r\nalias a=b\r\n' >"$HOME/.bashrc"
  do_install windows /usr/bin/bash
  # blokni CRLF'ga aylantirib qo'yamiz (Notepad saqlagandek)
  sed 's/$/\r/' "$HOME/.bashrc" >"$BATS_TEST_TMPDIR/crlf" && cat "$BATS_TEST_TMPDIR/crlf" >"$HOME/.bashrc"
  do_install windows /usr/bin/bash
  [ "$(grep -c '# >>> ai-cli (boshlanish) >>>' "$HOME/.bashrc")" -eq 1 ]
  run bash "$UNINSTALL"
  [ "$(grep -c '# >>> ai-cli (boshlanish) >>>' "$HOME/.bashrc")" -eq 0 ]
  grep -q 'export B=1' "$HOME/.bashrc"
}

# --- symlink va ruxsat ----------------------------------------------------------
@test "install: symlink qilingan rc (stow/chezmoi) symlink bo'lib qoladi, mode saqlanadi" {
  mkdir -p "$HOME/dots"
  printf 'export Z=1\n' >"$HOME/dots/zshrc"; chmod 644 "$HOME/dots/zshrc"
  ln -s "$HOME/dots/zshrc" "$HOME/.zshrc"
  do_install darwin /bin/zsh
  do_install darwin /bin/zsh
  [ -L "$HOME/.zshrc" ]
  grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/dots/zshrc"
  [ "$(stat -f %Lp "$HOME/dots/zshrc" 2>/dev/null || stat -c %a "$HOME/dots/zshrc")" = "644" ]
}

@test "uninstall: symlink va mode saqlanadi, begona qatorlar qoladi" {
  mkdir -p "$HOME/dots"
  printf 'export Z=1\n' >"$HOME/dots/zshrc"; chmod 644 "$HOME/dots/zshrc"
  ln -s "$HOME/dots/zshrc" "$HOME/.zshrc"
  do_install darwin /bin/zsh
  run bash "$UNINSTALL"
  [ "$status" -eq 0 ]
  [ -L "$HOME/.zshrc" ]
  ! grep -qF '# >>> ai-cli' "$HOME/dots/zshrc"
  grep -q 'Z=1' "$HOME/dots/zshrc"
  [ "$(stat -f %Lp "$HOME/dots/zshrc" 2>/dev/null || stat -c %a "$HOME/dots/zshrc")" = "644" ]
}

@test "uninstall: installer yaratgan bo'sh rc fayl o'chiriladi (keyingi ~/.profile soyalanmasin)" {
  do_install darwin /bin/bash       # ~/.bash_profile yangi yaratiladi
  [ -e "$HOME/.bash_profile" ]
  run bash "$UNINSTALL"
  [ ! -e "$HOME/.bash_profile" ]
}

@test "uninstall: foydalanuvchi o'zi yaratgan BO'SH ~/.bash_profile o'chirilmaydi (faqat installer yaratganlari)" {
  : >"$HOME/.bash_profile"
  do_install darwin /bin/bash
  run bash "$UNINSTALL"
  [ -e "$HOME/.bash_profile" ]
  ! grep -q '[^[:space:]]' "$HOME/.bash_profile"
}

@test "uninstall: mazmuni bor rc o'chirilmaydi" {
  printf 'export KEEP=1\n' >"$HOME/.bash_profile"
  do_install darwin /bin/bash
  run bash "$UNINSTALL"
  [ -e "$HOME/.bash_profile" ]
  grep -q 'KEEP=1' "$HOME/.bash_profile"
}

# --- zsh: compdef xatosi yo'q -----------------------------------------------------
@test "zsh: yangi interaktiv login oynada 'compdef' xatosi CHIQMAYDI" {
  [ -x /bin/zsh ] || skip "zsh yo'q"
  do_install darwin /bin/zsh
  run env -i HOME="$HOME" PATH=/usr/bin:/bin AIDEVIX_NO_AUTOUPDATE=1 /bin/zsh -lic 'aidevix --version'
  [[ "$output" == *"Aidevix CLI"* ]]
  [[ "$output" != *"compdef"* ]]
  [[ "$output" != *"command not found"* ]]
}

# --- yakuniy xabar: sh/dash va bo'shliqli yo'l ---------------------------------------
@test "yakuniy xabar: sh/dash uchun '.' ishlatiladi, bash/zsh uchun 'source'" {
  do_install linux /bin/dash
  [[ "$output" == *" . "* ]]
  [[ "$output" != *"source "* ]]
  do_install linux /bin/bash
  [[ "$output" == *"source "* ]]
}

@test "yakuniy xabar: HOME'da bo'shliq bo'lsa yo'l ekranlanadi" {
  export HOME="$BATS_TEST_TMPDIR/my home"; mkdir -p "$HOME"
  do_install linux /bin/bash
  [ "$status" -eq 0 ]
  [[ "$output" == *'my\ home/.bashrc'* ]]
}

# --- i18n: inglizcha o'rnatish aralash tilda EMAS ------------------------------------
@test "install (EN): foydalanuvchiga ko'rinadigan qatorlar inglizcha" {
  AIDEVIX_LANG=en do_install linux /bin/bash
  [ "$status" -eq 0 ]
  [[ "$output" == *"command installed"* ]]
  [[ "$output" == *"User configuration ready"* ]]
  [[ "$output" == *"Detected shell configuration"* ]]
  [[ "$output" != *"buyrug'i"* && "$output" != *"tayyorlandi"* && "$output" != *"tekshirilmoqda"* ]]
}

# --- sh emulyatsiyasidagi zsh va fzf -------------------------------------------------
@test "~/.profile bloki: zsh uni sh emulyatsiyasida o'qisa xato CHIQMAYDI; dash/bash ham toza" {
  do_install linux /bin/dash
  grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/.profile"
  run env -i HOME="$HOME" PATH=/usr/bin:/bin /bin/sh -c '. "$HOME/.profile"; echo sh-ok'
  [ "$output" = "sh-ok" ]
  if [ -x /bin/dash ]; then
    run env -i HOME="$HOME" PATH=/usr/bin:/bin /bin/dash -c '. "$HOME/.profile"; echo dash-ok'
    [ "$output" = "dash-ok" ]
  fi
  run env -i HOME="$HOME" PATH=/usr/bin:/bin /bin/bash -c '. "$HOME/.profile"; echo bash-ok'
  [ "$output" = "bash-ok" ]
  [ -x /bin/zsh ] || return 0
  run env -i HOME="$HOME" PATH=/usr/bin:/bin /bin/zsh -c 'emulate sh -c ". \"\$HOME/.profile\""; echo zsh-sh-ok'
  [ "$output" = "zsh-sh-ok" ]
}

@test "fzf: ~/.local/bin PATH'da bo'lmasa ham mavjud $BIN_DIR/fzf qayta YUKLANMAYDI" {
  # stub fzf PATH'dan olib tashlanadi, lekin ~/.local/bin/fzf bor; curl/wget yo'q PATH
  mkdir -p "$HOME/.local/bin"; printf '#!/bin/sh\nexit 0\n' >"$HOME/.local/bin/fzf"; chmod +x "$HOME/.local/bin/fzf"
  export PATH="/usr/bin:/bin"
  AIDEVIX_FORCE_OS=linux SHELL=/bin/bash run bash "$INSTALL"
  [ "$status" -eq 0 ]
  [[ "$output" != *"yuklab olinmoqda"* ]]
  [[ "$output" == *"fzf topildi"* ]]
}
