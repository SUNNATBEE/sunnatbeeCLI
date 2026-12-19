#!/usr/bin/env bats
# menu_utf8.bats — menyu qisqartirish (awk clip) UTF-8 belgini o'rtasidan KESMASLIGI va
# sort/cut "Illegal byte sequence" bilan yiqilmasligi (macOS BSD awk/sort).

load test_helper

setup() { setup_env; command -v python3 >/dev/null || skip "python3 yo'q"; }

# valid_utf8 <fayl> — fayl butunlay to'g'ri UTF-8 bo'lsa 0.
valid_utf8() { python3 -c 'import sys; sys.stdin.buffer.read().decode()' <"$1"; }

@test "menyu kadri: kenglik 60-140, en/uz, UTF-8 locale'lar — yiqilmaydi, UTF-8 buzilmaydi" {
  local w l loc out="$BATS_TEST_TMPDIR/dump.txt"
  for w in 60 70 80 100 140; do
    for l in en uz; do
      for loc in en_US.UTF-8 C.UTF-8; do
        COLUMNS=$w LANG=$loc LC_ALL=$loc AIDEVIX_LANG=$l AIDEVIX_UI_DUMP=1 \
          bash "$SELECTOR" >"$out" 2>&1 </dev/null || { echo "rc!=0: w=$w $l $loc"; cat "$out"; return 1; }
        ! grep -aq 'Illegal byte sequence\|Kutilmagan xato\|Unexpected error' "$out" || { echo "xato: w=$w $l $loc"; return 1; }
        valid_utf8 "$out" || { echo "buzuq UTF-8: w=$w $l $loc"; return 1; }
      done
    done
  done
}

@test "build_menu: '—' kabi ko'p baytli belgi izoh o'rtasida kesilmaydi (har qanday uzunlikda)" {
  load_selector
  local rows n i out="$BATS_TEST_TMPDIR/menu.txt"
  for n in 14 15 16 17 18 19 20; do
    local desc="Augment Code agent — kod yozadi va tushuntiradi"
    rows="$(printf 'Augment\t%s\tauggie\tauggie\tx\tCoding\tinstalled\tfree\thttp://x\tfree\tp' "$desc")"
    COLUMNS=$(( n + 52 )) LC_ALL=en_US.UTF-8 build_menu "$rows" >"$out"
    valid_utf8 "$out" || { echo "buzuq UTF-8: descw=$n"; return 1; }
  done
}
