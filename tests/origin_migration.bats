#!/usr/bin/env bats
# origin_migration.bats — repo egasining eski GitHub nomi (SUNNATBEE) endi yo'q.
# Uni begona odam band qilsa, eski manzildan yangilanadigan o'rnatmalar begona
# kodni olishi mumkin. Eski origin yangi manzilga o'tishi, boshqalari esa
# TEGILMASLIGI shart.

load test_helper

NEW="https://github.com/SunnatbekYusupovTech/sunnatbeeCLI.git"

setup() {
  setup_env
  load_selector
  R="$BATS_TEST_TMPDIR/repo"
  git init -q "$R"
}

@test "migrate_origin_url: eski manzil (.git bilan va .git'siz) yangisiga o'tadi" {
  git -C "$R" remote add origin https://github.com/SUNNATBEE/sunnatbeeCLI.git
  migrate_origin_url "$R"
  [ "$(git -C "$R" config --get remote.origin.url)" = "$NEW" ]
  git -C "$R" remote set-url origin https://github.com/SUNNATBEE/sunnatbeeCLI
  migrate_origin_url "$R"
  [ "$(git -C "$R" config --get remote.origin.url)" = "$NEW" ]
}

@test "migrate_origin_url: fork, SSH va yangi manzilga tegmaydi" {
  git -C "$R" remote add origin x
  local u
  for u in https://github.com/someone/sunnatbeeCLI.git git@github.com:SUNNATBEE/sunnatbeeCLI.git "$NEW"; do
    git -C "$R" remote set-url origin "$u"
    migrate_origin_url "$R"
    [ "$(git -C "$R" config --get remote.origin.url)" = "$u" ]
  done
}

@test "migrate_origin_url: origin bo'lmasa xato bermaydi" {
  run migrate_origin_url "$R"
  [ "$status" -eq 0 ]
}

@test "auto_update: fetch'dan OLDIN origin'ni yangilaydi" {
  local body m f
  body="$(awk '/^auto_update\(\) \{/{f=1} f{print} f&&/^\}$/{exit}' "$SELECTOR")"
  m="$(grep -n 'migrate_origin_url' <<<"$body" | head -1 | cut -d: -f1)"
  f="$(grep -n 'fetch --quiet origin' <<<"$body" | head -1 | cut -d: -f1)"
  [ -n "$m" ] && [ -n "$f" ] && [ "$m" -lt "$f" ]
}

@test "eski GitHub nomidan hech qayerda yuklab olinmaydi" {
  local root; root="$(dirname "$SELECTOR")/.."
  run grep -rnE '(raw\.githubusercontent|github)\.com/SUNNATBEE/' \
    "$root/README.md" "$root/README.en.md" "$root/package.json" "$root/packaging" "$root/install.sh"
  [ "$status" -eq 1 ]
  grep -q 'AI_CLI_REPO:-https://github.com/SunnatbekYusupovTech/sunnatbeeCLI.git' "$root/bootstrap.sh"
}
