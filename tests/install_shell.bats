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

@test "install (macOS+bash): ~/.bash_profile'ga yoziladi va mavjud ~/.bashrc'ni yuklaydi" {
  printf 'export MY_BASHRC=1\n' >"$HOME/.bashrc"
  do_install darwin /bin/bash
  [ "$status" -eq 0 ]
  grep -qF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bash_profile"
  [ "$(grep -c '\.bashrc' "$HOME/.bash_profile")" -eq 1 ]
  # yangi LOGIN bash'da PATH va .bashrc ikkalasi ham ko'rinadi
  run env -i HOME="$HOME" PATH=/usr/bin:/bin bash -l -c 'echo "$MY_BASHRC"; command -v aidevix'
  [[ "${lines[0]}" == "1" ]]
  [[ "$output" == *"$HOME/.local/bin/aidevix"* ]]
  # qayta o'rnatish — .bashrc havolasi ikkilanmaydi
  do_install darwin /bin/bash
  [ "$(grep -c '\.bashrc' "$HOME/.bash_profile")" -eq 1 ]
  [ "$(grep -cF '# >>> ai-cli (boshlanish) >>>' "$HOME/.bash_profile")" -eq 1 ]
}

@test "install (macOS+bash): .bash_profile allaqachon .bashrc'ni yuklasa — qo'shimcha havola yo'q" {
  printf 'export X=1\n' >"$HOME/.bashrc"
  printf '[ -f ~/.bashrc ] && . ~/.bashrc\n' >"$HOME/.bash_profile"
  do_install darwin /bin/bash
  [ "$status" -eq 0 ]
  [ "$(grep -c '\.bashrc' "$HOME/.bash_profile")" -eq 1 ]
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
