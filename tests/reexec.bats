#!/usr/bin/env bats
# reexec.bats — ai-selector.sh boshidagi "zamonaviy bash'ga o'tish" qorovuli va
# npm launcher (bin/cli.js) ning bash tanlovi.
#
# Qorovulni haqiqiy 3.2 kerak: tizimda /bin/bash 3.x va bash >= 4 BIRGA bo'lgan
# muhitda (macOS + Homebrew) ishlaydi; boshqa joyda SKIP.

load test_helper

setup() { setup_env; }

# old_bash — bash 3.x yo'li yoki bo'sh.
old_bash() {
  local b
  for b in /bin/bash /usr/bin/bash; do
    [[ -x "$b" ]] || continue
    if [[ "$("$b" -c 'echo ${BASH_VERSINFO[0]}')" -lt 4 ]]; then printf '%s' "$b"; return 0; fi
  done
  return 1
}
# modern_bash — bash >= 4 yo'li yoki bo'sh.
modern_bash() {
  local b
  for b in /opt/homebrew/bin/bash /usr/local/bin/bash /opt/local/bin/bash "$(command -v bash)"; do
    [[ -x "$b" ]] || continue
    if [[ "$("$b" -c 'echo ${BASH_VERSINFO[0]}')" -ge 4 ]]; then printf '%s' "$b"; return 0; fi
  done
  return 1
}

@test "reexec: bash 3.2 + zamonaviy bash bor -> exec bilan o'tadi, versiya chiqadi" {
  local ob; ob="$(old_bash)" || skip "bash 3.x yo'q"
  modern_bash >/dev/null || skip "bash >= 4 yo'q"
  run "$ob" -x "$SELECTOR" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"exec "*"bash"* ]]
  [[ "$output" == *"Aidevix CLI"* ]]
}

@test "reexec: AIDEVIX_NO_REEXEC=1 o'tishni o'chiradi (3.2 yo'li ishlaydi)" {
  local ob; ob="$(old_bash)" || skip "bash 3.x yo'q"
  AIDEVIX_NO_REEXEC=1 run "$ob" -x "$SELECTOR" --version
  [ "$status" -eq 0 ]
  [[ "$output" != *"exec /"* ]]
  [[ "$output" == *"Aidevix CLI"* ]]
}

@test "reexec: AIDEVIX_REEXEC o'rnatilgan bo'lsa (halqadan himoya) qayta exec QILINMAYDI" {
  local ob; ob="$(old_bash)" || skip "bash 3.x yo'q"
  AIDEVIX_REEXEC=1 run "$ob" -x "$SELECTOR" --version
  [ "$status" -eq 0 ]
  [[ "$output" != *"exec /"* ]]
}

@test "reexec: source qilinganda (testlar) o'tish YO'Q" {
  local ob; ob="$(old_bash)" || skip "bash 3.x yo'q"
  run "$ob" -x -c 'source "$1"; echo sourced-ok' _ "$SELECTOR"
  [[ "$output" != *"exec /"* ]]
  [[ "$output" == *"sourced-ok"* ]]
}

@test "reexec: bash >= 4 da hech qachon exec qilmaydi" {
  local mb; mb="$(modern_bash)" || skip "bash >= 4 yo'q"
  run "$mb" -x "$SELECTOR" --version
  [ "$status" -eq 0 ]
  [[ "$output" != *"AIDEVIX_REEXEC=1"* ]]
}

@test "cli.js: Unix'da bash >= 4 ni tanlaydi (bor bo'lsa)" {
  command -v node >/dev/null || skip "node yo'q"
  modern_bash >/dev/null || skip "bash >= 4 yo'q"
  [[ "$(uname -s)" != MINGW* && "$(uname -s)" != MSYS* ]] || skip "Windows"
  unset AIDEVIX_NO_REEXEC   # 3.2 yo'lini sinovchi muhit uni o'rnatgan bo'lishi mumkin
  AIDEVIX_DEBUG=1 run node "$PROJECT_ROOT/bin/cli.js" --version
  [ "$status" -eq 0 ]
  local picked; picked="$(printf '%s\n' "$output" | sed -n 's/^\[debug\] bash   = //p')"
  [ "$("$picked" -c 'echo ${BASH_VERSINFO[0]}')" -ge 4 ]
}

@test "cli.js: AIDEVIX_NO_REEXEC=1 eski yo'lni saqlaydi (PATH'dagi bash)" {
  command -v node >/dev/null || skip "node yo'q"
  [[ "$(uname -s)" != MINGW* && "$(uname -s)" != MSYS* ]] || skip "Windows"
  AIDEVIX_NO_REEXEC=1 AIDEVIX_DEBUG=1 run node "$PROJECT_ROOT/bin/cli.js" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"[debug] bash   = "* ]]
}
