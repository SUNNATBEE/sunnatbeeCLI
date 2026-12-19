# Aidevix CLI — ishlab chiqish (development) buyruqlari.
#
#   make test      — bats testlarini ishga tushiradi
#   make lint      — shellcheck (agar o'rnatilgan bo'lsa)
#   make syntax    — barcha skriptlarda `bash -n` sintaksis tekshiruvi
#   make test-compat — bash 3.2 (stock macOS) smoke-testi
#   make check     — syntax + lint + test + compat (CI bilan bir xil)
#   make install-dev — bats'ni npm orqali o'rnatadi

SHELL := /usr/bin/env bash

# lib/ui.sh va i18n fayllari HAM shu ro'yxatda bo'lishi shart — aks holda
# dizayn tizimi (500+ qator) umuman lint/sintaksis tekshiruvidan o'tmaydi.
SCRIPTS := bootstrap.sh install.sh uninstall.sh bin/ai-selector.sh \
           lib/common.sh lib/compat.sh lib/ui.sh lib/i18n.sh lib/i18n/en.sh lib/models.sh \
           completions/aidevix.bash

.PHONY: test test-router test-compat lint syntax check install-dev help

help:
	@echo "Buyruqlar: test · lint · syntax · check · install-dev"

test:
	@bats --print-output-on-failure tests/

# Router (Node, bog'liqliksiz) testlari — node --test; node yo'q bo'lsa o'tkazib yuboriladi.
test-router:
	@if command -v node >/dev/null 2>&1; then node --test tests/router.test.js; \
	else echo "! node topilmadi — router testlari o'tkazib yuborildi"; fi

# bash 3.2 (stock macOS) moslik smoke-testi: CLI + install/uninstall zsh/bash/fish.
# Standart /bin/bash; boshqasi: AIDEVIX_TEST_BASH=/path/to/bash make test-compat
test-compat:
	@bash tests/compat_bash32.sh

lint:
	@command -v shellcheck >/dev/null 2>&1 \
		&& shellcheck -e SC1091 $(SCRIPTS) && echo "✓ shellcheck toza" \
		|| echo "! shellcheck topilmadi — o'tkazib yuborildi"

syntax:
	@set -e; for f in $(SCRIPTS); do echo "→ $$f"; bash -n "$$f"; done; \
		echo "✓ Barcha skriptlar sintaktik to'g'ri."

check: syntax lint test test-router test-compat

install-dev:
	@npm install -g bats && bats --version
