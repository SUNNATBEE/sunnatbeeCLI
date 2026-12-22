# O'zgarishlar tarixi (Changelog)

Barcha muhim o'zgarishlar shu faylda hujjatlanadi.

Format [Keep a Changelog](https://keepachangelog.com/uz/1.1.0/) asosida,
loyiha [Semantik versiyalash](https://semver.org/lang/uz/) (SemVer)ga amal qiladi.

## [Nashr qilinmagan]

### Xavfsizlik
- **Barcha havolalar yangi GitHub manziliga o'tkazildi:** `SunnatbekYusupovTech/sunnatbeeCLI`.
  Eski `SUNNATBEE` nomi endi mavjud emas va faqat redirect orqali ishlardi: uni begona odam band
  qilsa, o'rnatish buyrug'i begona kodni yuklashi mumkin edi. Oldingi `curl`/`git` o'rnatmalari
  keyingi yangilanishda `origin` manzilini o'zi almashtiradi (fork va SSH manzillarga tegilmaydi).

## [1.12.0] — 2026-12-22

### Tuzatildi
- **Avto-yangilanish `curl | bash` o'rnatmalarida ishlamasdi.** `fetch --depth 1` shallow klon tarixini
  uzib, "push qilinmagan lokal commitlar bor" degan noto'g'ri ogohlantirish bilan yangilanishni to'xtatardi.
  Endi tarix kerak bo'lganda to'ldiriladi; haqiqiy lokal commitlar avvalgidek saqlanadi.
  **Eski versiyada qolib ketganlar** o'rnatish buyrug'ini (`curl ... bootstrap.sh | bash`) bir marta qayta
  ishga tushirsin — `bootstrap.sh` endi bunday o'rnatmani ham tiklaydi.
- **macOS va Linux'da `aidevix` buyrug'i ishlaydi (stock macOS'da ham).** Ilgari macOS'ning
  tizim `bash 3.2`'sida `install.sh` va `aidevix` umuman ishlamasdi
  (`declare: -g: invalid option`, assotsiativ massivlar, `${x,,}`, `set -u` ostida bo'sh massiv).
  Endi butun CLI (`bin/ai-selector.sh`, `lib/*.sh`, `install.sh`, `bootstrap.sh`, `uninstall.sh`)
  bash 3.2 da ishlaydi: yangi `lib/compat.sh` (`smap_*`, `lower_v`), ikonkalar `ICO_<nom>`
  o'zgaruvchilarida, inglizcha katalog 3.2 da uzunlik bo'yicha guruhlangan massivlarda
  (bash >= 4 da avvalgidek `MSG_EN` — tezlik o'zgarmadi, `t_v` fork'siz).
- Zamonaviy bash afzal: `ai-selector.sh` boshida bash < 4 bo'lsa Homebrew/MacPorts/Nix
  (`/opt/homebrew/bin/bash`, ...) bash'ga `exec` qiladi (`AIDEVIX_REEXEC` halqa qorovuli,
  `AIDEVIX_NO_REEXEC=1` o'chiradi); `aidevix` wrapper'i va npm `bin/cli.js` ham xuddi shunday.
- `install.sh`: to'g'ri rc fayl — macOS + bash → `~/.bash_profile` (Terminal login shell;
  mavjud `~/.bashrc` ham yuklanadi, ikkilanmasdan), Linux + bash → `~/.bashrc`, zsh →
  `~/.zshrc`, fish → `~/.config/fish/conf.d/aidevix.fish` (ilgari `~/.profile` — fish uni
  o'qimaydi), qolganlari → `~/.profile`. `uninstall.sh` hammasini olib tashlaydi.
- Yakuniy xabar macOS/Linux'da "yangi terminal oching" deydi (Git Bash matni faqat Windows'da).
- `install.sh`: blok `~/.bash_profile`ga `~/.bashrc`ni yuklovchi qator QO'SHILMAYDI (agar `~/.bashrc` o'zi
  `~/.bash_profile`ni yuklasa, cheksiz rekursiya bo'lardi). Eski versiya bloki boshqa faylda (masalan macOS'da
  `~/.bashrc`) qolgan bo'lsa, qayta o'rnatishda u o'sha yerdan olib tashlanadi — **macOS + bash foydalanuvchilari:
  eski versiyadan yangilagach `install.sh` ni qayta ishga tushiring.** Qayta o'rnatish rc faylni baytma-bayt
  o'zgartirmaydi; symlink (stow/chezmoi) va fayl ruxsati saqlanadi; `uninstall.sh` bo'sh qolgan fayllarni o'chiradi.
- zsh: har yangi oynada chiqadigan `complete: command not found: compdef` xatosi yo'qoldi (kerak bo'lsa `compinit` jim ishga tushadi).
- Menyu: BSD awk/sort bilan "Illegal byte sequence" yiqilishi tuzatildi (UTF-8 xavfsiz qisqartirish, `LC_ALL=C` sort/cut).
- `install.sh` xabarlari inglizcha rejimda ham to'liq tarjima qilinadi; avto-yangilanishdan keyin qayta ishga tushirish
  joriy bash'da (`$BASH`) bo'ladi; `AIDEVIX_REEXEC` ishga tushirilgan agentlarga o'tmaydi.
- macOS/Linux'da keraksiz `aidevix.cmd`/`aidevix.ps1` yozilmaydi (Windows'da avvalgidek).

### Qo'shildi
- Testlar: `tests/install_shell.bats`, `tests/reexec.bats`, bash 3.2 smoke-testi
  `tests/compat_bash32.sh` (`make test-compat` / `npm run test:compat`).
- **Bepul KODLASH modellari katalogi** — `config/models.conf` (format
  `ID|PROVIDER|MODEL|LABEL|CONTEXT|PRIORITY|DESC`; provayderlar `#@provider`
  qatorlarida): Nemotron 3 Ultra, Kimi K3.1 Pro, GLM-5.3, Qwen4, MiniMax,
  Gemma 4 va lokal Ollama (`qwen3-coder`, ...). Foydalanuvchi qo'shimchasi:
  `~/.config/ai-cli/models.conf` (bir xil ID — foydalanuvchiniki ustun).
- **`aidevix --models`** (`aidevix models`, `-m`) — yumshoq model menyusi
  (Avto (router) birinchi; holat: `ready` / `needs key` + env nomi va havola /
  `local`), `--models --list` — oddiy jadval, `--model <ID|auto|off>` — menyusiz
  o'rnatish. Tanlov `$STATE_DIR/model` da. Asosiy menyuda (model tanlanganda) tafsilotda
  "model: ha/yo'q", status barda `aidevix:<model>`; footer'da `--models` eslatmasi.
- **Avto-router** — `bin/aidevix-router.js` (Node >= 14, bog'liqliksiz):
  OpenAI-mos proksi (`/v1/chat/completions` stream va oddiy, `/v1/models`,
  `/health`, `/status`). Limit/quota/5xx/timeout bo'lsa model sovitiladi
  (`Retry-After`/`x-ratelimit-reset*` hurmat qilinadi, aks holda 60s dan 1 soatgacha
  ikki barobar), keyingi bepul modelga o'tiladi; sovish tugagach qaytadi. Sovish holati
  `router-state.json` da saqlanadi; log `router.log` (hajm cheklangan, kalitsiz).
  `aidevix --router start|stop|restart|status|logs`.
- Model tanlangan bo'lsa Qwen Code va Aider ishga tushganda router avtomatik yoqiladi
  va `OPENAI_*` muhiti beriladi (Aider'ga `--model openai/<model>`).
- Router xavfsizligi: faqat loopback Host, Origin rad etiladi, tasodifiy Bearer token; 400 `context_length_exceeded` kabi mijoz xatolari cooldown QILMAYDI; 200+error tanasi fallback beradi; `--router restart`; PID emas, `/health` bo'yicha tekshiruv.
- Router timeoutlari: bulut `AIDEVIX_ROUTER_TIMEOUT` (std 90 s; stream birinchi hodisa 30 s),
  lokal (Ollama, `localhost`/`127.0.0.1`/`::1`) `AIDEVIX_ROUTER_LOCAL_TIMEOUT` (std 300 s)
  va timeout uchun yumshoq 30 s sovish. Hamma model soviyotganda faqat timeout bilan sovigan
  model bir marta qayta sinaladi ("last resort", bir vaqtda bittadan). Token `router.token`
  qayta ishga tushirishda saqlanadi; `Retry-After` doim soniya.
- Qwen Code'ga `--auth-type openai`, Aider'ga `--no-show-model-warnings` qo'shiladi.
- Testlar: `tests/models.bats`, `tests/router.test.js` (`npm run test:router`;
  CI va `make check`'da).

## [1.11.1] — 2026-08-02

### Tuzatildi
- **Menyu 47 agentdan faqat 20 tasini ko'rsatardi — qolganiga YETIB
  BO'LMASDI.** `select_with_arrows` da ro'yxat balandligi qattiq `body=20`
  bilan cheklangan edi va SKROLL INDIKATORI yo'q edi. Ro'yxat aslida
  siljiydigan bo'lsa-da, oxirgi ko'ringan agentda TUGAGANdek ko'rinardi —
  natijada v1.10.0/v1.11.0 da qo'shilgan agentlarning ko'pi (Forge, iFlow CLI,
  Qodo Command, CodeBuddy, Kimi CLI, Nanocoder, Micro Agent, Cody, AI Shell,
  Fabric, gpt-engineer, CodeRabbit, aicommits) foydalanuvchiga umuman
  ko'rinmasdi. Endi:
  - ro'yxat balandligi TERMINALGA qarab o'sadi (yagona chegaralar — terminal
    balandligi va agentlarning haqiqiy soni);
  - ro'yxat oynadan uzun bo'lsa, proporsional polzunokli skroll indikatori
    chiziladi (ikki ustunli maketda ro'yxatning o'ng chekkasida, tor "stacked"
    maketda chap chekkada). Qatorlar eni O'ZGARMAYDI — tor terminalda ham
    qator o'ralib ketmaydi.
  - Indikator belgilari uch pog'onada ham bor: `┃`/`│` (nerd · unicode),
    `#`/`:` (ascii).
- **`_af()` `cur == 0` bo'lganda 1 qaytarardi** (oxirgi `(( cur < 0 )) && ...`
  sharti YOLG'ON bo'lgani uchun). Interaktiv tarmoqda buni `set +e` yashirardi,
  lekin `AIDEVIX_UI_DUMP` test seam'i errexit ostida ishlaydi va menyu
  JIMGINA bo'sh kadr qaytarardi. Endi aniq `return 0`.

### Testlar
- `tests/ui_layout.bats` ga 4 ta regressiya testi: balandlik terminalga
  bog'liqligi (qattiq 20 cheklovi yo'qligi), indikatorning paydo bo'lishi,
  hammasi sig'ganda chizilMASligi va qatorlar terminal enidan oshmasligi.

## [1.11.0] — 2026-08-01

### Qo'shildi
- **🤖 10 ta yangi AI CLI agenti — v1.10.0 dagi 37 ustiga, jami 47.** (Ish
  28 tadan boshlanib 17 ta qo'shilgan edi; ulardan 7 tasi — Amp, Auggie,
  Forge, iFlow, Kimi, Micro Agent, gpt-engineer — v1.10.0 da ham bor ekan,
  birlashtirishda bittadan qoldirildi.) Har biri qo'shishdan oldin
  paket reyestrida TEKSHIRILDI (npm `bin` maydoni / PyPI / o'rnatuvchi skript),
  ya'ni BINARY nomi ham, o'rnatish buyrug'i ham taxmin emas:
  - **Coding:** Amp (`@sourcegraph/amp`), Droid (Factory AI), Auggie
    (`@augmentcode/auggie`), Jules (`@google/jules`), Forge
    (`@antinomyhq/forge`), iFlow CLI (`@iflow-ai/iflow-cli`), Qodo Command
    (`@qodo/command`), CodeBuddy (`@tencent-ai/codebuddy-code`), Kimi CLI
    (pip `kimi-cli`), Nanocoder (`@nanocollective/nanocoder`), Micro Agent
    (`@builder.io/micro-agent`), Amazon Q (qo'lda o'rnatiladi — Antigravity
    kabi INSTALL bo'sh).
  - **Chat:** AI Shell (`@builder.io/ai-shell`), Fabric (`go install`).
  - **Agent:** gpt-engineer (pip `gpt-engineer`).
  - **Tools:** CodeRabbit (AI kod-review), aicommits (commit xabarlari).
  - Amp uchun `@ampcode/cli` ishlatiladi: `@sourcegraph/amp` — o'sha paketga
    bog'liq yupqa qobiq (ikkalasi bir xil versiyada chiqadi), to'g'ridan-to'g'ri
    paket bitta bosqichni kamaytiradi.
  - `--top` ro'yxatiga `amp` va `droid` qo'shildi; barcha yangi izoh/auth
    matnlari `lib/i18n/en.sh` ga tarjima qilindi (bepul agentlar: 22 ta).
- **`go install` qo'llab-quvvatlanadi** — `detect_install_tool` endi "go"ni
  taniydi, `tool_hint` Go'ni qanday o'rnatishni tushuntiradi, `locate_binary`
  esa `$HOME/go/bin` papkasini ham qidiradi (u ko'pincha PATH'da bo'lmaydi).

### Tuzatildi
- **Emoji qoldig'i (mojibake) menyuda.** `UI_EMOJI` to'plami — `ui_deemoji_v`
  uchun YAGONA manba; unda YO'Q emoji baytlari qisman mos kelib, satrda "�"
  qoldirardi (🔮 Jules, 🧵 Fabric, ⚒️ Forge). Yetishmayotgan uch belgi
  to'plamga qo'shildi.

## [1.10.0] — 2026-07-31

### Qo'shildi
- **9 ta yangi AI CLI agenti — jami 28 → 37.**

  | Agent | Buyruq | O'rnatish | Guruh |
  |-------|--------|-----------|-------|
  | Amp (Sourcegraph) | `amp` | `@ampcode/cli` | Coding |
  | Auggie (Augment Code) | `auggie` | `@augmentcode/auggie` | Coding |
  | Cody (Sourcegraph) | `cody` | `@sourcegraph/cody` | Coding |
  | Forge | `forge` | `@antinomyhq/forge` | Coding |
  | iFlow CLI | `iflow` | `@iflow-ai/iflow-cli` | Coding |
  | Kimi CLI (Moonshot AI) | `kimi` | `pip kimi-cli` | Coding |
  | Micro Agent (Builder.io) | `micro-agent` | `@builder.io/micro-agent` | Coding |
  | gpt-engineer | `gpte` | `pip gpt-engineer` | Agent |
  | Gorilla CLI (UC Berkeley) | `gorilla` | `pip gorilla-cli` | Chat |

  Har bir yozuv **reyestrdan tekshirilgan**: paket mavjudligi, `bin` maydonidan
  olingan ANIQ buyruq nomi va javob beradigan URL. Xotiradan yozilmagan —
  noto'g'ri o'rnatish buyrug'i foydalanuvchida shunchaki ishlamaydi.
  Tekshiruvda ikkita xato aniqlandi va tuzatildi: `@sourcegraph/amp` paketi
  `@ampcode/cli` ga KO'CHIRILGAN (eskisi bilan yozilsa eskirgan nusxa
  o'rnatilardi), `gpt-engineer` ning buyrug'i esa `gpt-engineer` emas, `gpte`.

### Tuzatildi
- **Gorilla CLI izohidagi 🦍 emoji `UI_EMOJI` jadvalida yo'q edi** — emoji
  tozalash bosqichida u to'liq olib tashlanmay, ro'yxatda buzuq belgi
  (`�`) qoldirardi. Jadvaldagi belgi bilan almashtirildi. Barcha 37 ta izoh
  tozalashdan keyin tekshirildi.

## [1.9.4] — 2026-07-30

### Tuzatildi
- **⚠️ `auto_update` push qilinmagan LOKAL COMMITLARNI o'chirib yuborardi.**
  git kanalidagi yangilanish `git reset --hard FETCH_HEAD` bilan bajariladi.
  Undan oldin faqat `git status --porcelain` tekshirilardi — ya'ni commit
  QILINMAGAN o'zgarishlar. Ammo ish commit qilingan, lekin hali push
  qilinmagan bo'lsa, ishchi daraxt TOZA ko'rinadi: to'siq o'tib ketadi va
  reset commitlarni izsiz (reflog'dan tashqari) yo'q qiladi. Endi reset faqat
  **fast-forward** bo'lganda bajariladi
  (`git merge-base --is-ancestor HEAD FETCH_HEAD`); aks holda yangilash
  o'tkazib yuboriladi va sababi aytiladi.
  > Bu nazariy xavf emas: `~/.ai-cli` bir vaqtning o'zida ham o'rnatish
  > papkasi, ham git ish papkasi bo'lgani uchun loyiha ustida ishlaganda
  > AYNAN shu holat ro'y berdi — uchta commit shunday yo'qoldi (reflog'dan
  > tiklandi).

### Qo'shildi
- **`aidevix --doctor` endi O'RNATISHNI tekshiradi** — "kimda yangi versiya
  o'rnatiladi, kimda yo'q" savolining javobi shu yerda. Yangi ikki bo'lim:
  - **O'rnatish:** ishlayotgan versiya, ildiz papka va kanal (git / npm /
    qo'lda); so'ng **PATH bo'yicha BARCHA nusxalar** versiyasi bilan sanaladi.
    Bir nechta nusxa topilsa — ogohlantirish, PATH'da BIRINCHI turgani
    ishlayotganidan boshqa bo'lsa — alohida "nomuvofiq" qatori.
  - **Yangilanish holati:** git kanalida — auto-update yoqilganmi yoki
    **commit qilinmagan o'zgarishlar tufayli BLOKLANGANmi**; npm kanalida —
    keshdagi eng so'nggi versiya va throttle oralig'i; `AIDEVIX_NO_AUTOUPDATE`
    bilan o'chirilgan bo'lsa — buni ham aytadi.

  **Sabab:** `npm i -g aidevix@latest` BITTA nusxani yangilaydi, terminal esa
  PATH'da OLDINDA turgan BOSHQA nusxani ishga tushiradi (masalan
  `~/.local/bin/aidevix` → git o'rnatish, `AppData/Roaming/npm/aidevix` → npm
  o'rnatish). Foydalanuvchi "yangiladim, lekin o'zgarmadi" deb o'ylaydi —
  aslida u yangilangan faylni umuman ishlatmayapti. Ilgari buni aniqlashning
  hech qanday yo'li yo'q edi.

  Yana ikki sabab shu bo'limda ko'rinadi: git kanalida bitta commit qilinmagan
  o'zgarish auto-update'ni butunlay to'xtatadi (JIM), npm kanalida esa versiya
  keshi FONDA yangilanadi va throttle 3 soat — ya'ni yangi reliz hammaga bir
  vaqtda emas, bir necha soat davomida asta-sekin yetib boradi.

## [1.9.3] — 2026-07-30

### Tuzatildi
- **`VERSION` faylidagi CR (CRLF) versiyani buzardi.** Bu faylga
  `.gitattributes` qoidasi yo'q edi, `core.autocrlf=true` bo'lgan Windows'da
  esa git uni CRLF bilan checkout qiladi. Natijada versiya `X.Y.Z\r` bo'lib
  o'qilardi va `version_gt` oxirgi bo'lakni (`2\r`) raqam emas deb 0 sanardi —
  ya'ni CLI o'zini haqiqiydan ESKI deb bilib, yangilashni to'xtovsiz taklif
  qilardi (1.9.2 da tuzatilgan halqa bilan bir turkumdagi nuqson, lekin
  boshqa sabab). Ikki qatlamli himoya: `.gitattributes` da
  `VERSION text eol=lf`, va skript o'qilgandan keyin CR/bo'shliqni forksiz
  tozalaydi.
  > Platformaga oid nozik jihat: Git for Windows bash'i so'zlarga bo'lishda
  > oxirgi CR ni o'zi tashlab yuboradi (`igncr` o'chiq bo'lsa ham), MSYS `cat`
  > ham CRLF ni LF ga aylantiradi — shuning uchun buzilish **Linux/macOS** da
  > ko'rinadi, Windows'da esa yashirin qolgan edi.

### Eslatma
- **1.9.2 npm'ga chiqarilmadi** (git tegi va GitHub Release'i bor). Yuqoridagi
  tuzatish teg qo'yilgandan keyin topilgani uchun npm'ga to'g'ridan-to'g'ri
  1.9.3 chiqarildi — shu tariqa npm paketi `v1.9.3` tegi bilan AYNAN mos
  keladi. Chiqarilgan tegni "ko'chirish" ATAYLAB qilinmadi: bu butun
  hodisaning sababi bo'lgan "e'lon qilingan artefakt manba bilan mos emas"
  holatini yana keltirib chiqarardi.

## [1.9.2] — 2026-07-30

### Tuzatildi
- **Cheksiz "yangilaymizmi?" halqasi (npm).** `npm i -g aidevix@latest`
  muvaffaqiyatli tugagandan keyin ham CLI o'zini eski deb bilib, yangilashni
  QAYTA-QAYTA taklif qilardi — foydalanuvchi menyuga umuman kira olmasdi.
  Sabab: npm'ga chiqarilgan **1.9.1 paketida `package.json` = 1.9.1, lekin
  ichidagi `VERSION` fayli 1.7.4** bo'lib qolgan (paket noto'g'ri papkadan
  publish qilingan). Skript o'z versiyasini AYNAN `VERSION` faylidan o'qiydi,
  registry esa `package.json`ni ko'rsatadi — natijada taqqoslash hech qachon
  tenglashmasdi. Uch qatlamli tuzatish:
  1. Paket to'g'ri repodan qayta chiqarildi (`VERSION` = `package.json` = 1.9.2);
  2. `npm publish`/`npm pack` endi `prepack` orqali versiyalarni SOLISHTIRADI
     va nomuvofiqlikda publish'ni TO'XTATADI
     (`scripts/check-version-sync.js`, `npm run version:check`);
  3. Kod tomonida HALQA KAFOLATI: yangilash bir exec-zanjirida faqat BIR MARTA
     taklif qilinadi (`AIDEVIX_UPDATE_ATTEMPTED` markeri, exec orqali o'tadi).
     Yangilangandan keyin versiya o'zgarmasa — halqa emas, aniq TASHXIS
     ko'rsatiladi (`npm ls -g --depth=0 aidevix`) va menyu normal ochiladi.
- **`log_ok: command not found`** — yangilashdan keyingi xato xabari. Aslida
  funksiya nomi `log_success`; `log_ok` hech qachon aniqlanmagan edi
  (`npm_autoupdate_apply`). Regressiya to'sig'i qo'shildi: yetkazib beriladigan
  skriptlardagi HAR BIR `log_*` chaqiruvi `lib/common.sh` da aniqlangan
  bo'lishi tekshiriladi (`tests/release_integrity.bats`) — bu to'siq buzuq
  relizdagi `log_ok` ni ham aniqlaydi.

### O'zgardi
- **Menyu miltillashi (strelka ↑/↓) bartaraf etildi.** Ilgari bitta kadr
  25-30 ta alohida `printf` bilan `/dev/tty` ga yozilardi — Windows konsoli har
  bo'lakni darhol chizgani uchun ro'yxat "qatorma-qator qayta chizilayotgandek"
  ko'rinardi. Endi butun kadr buferga yig'ilib BITTA yozuv bilan yuboriladi va
  **sinxron chiqish** (DECSET 2026) bilan o'raladi — terminal yarim chizilgan
  holatni umuman ko'rsatmaydi. Rejimni bilmaydigan terminal buni jimgina
  e'tiborsiz qoldiradi. Terminal tiklash yo'llari ham `\033[?2026l` bilan
  yopiladi (kadr o'rtasida uzilish ekranni "muzlatib" qoldirmasin).

## [1.9.1] — 2026-07-29

### O'zgardi
- **Katta "AIDEVIX" logotipi endi HAR ishga tushishda chiziladi.** Ilgari to'liq
  brend bloki faqat ILK run'da ko'rinardi (`~/.local/state/ai-cli/seen_banner`
  marker'i), keyingi safarlar ixcham bir qatorli sarlavha bilan ochilardi —
  natijada logotip "yo'qolgandek" tuyulardi. Marker fayl saqlanib qoldi (ilk
  run faktini yozadi), lekin logo ko'rsatishga endi ta'sir qilmaydi.
  Ixcham sarlavhaga qaytish: `BANNER_FULL=0`.

## [1.9.0] — 2026-07-28

### Qo'shildi
- **Logotip endi TO'LIQ "AIDEVIX" so'zi** (ilgari "AD" monogrammasi edi).
  52 ustundan tor terminalda monogrammaga qaytadi — to'liq so'z 49 ustun
  egallaydi va tor oynada o'ralib, maketni buzardi.
- **Banner animatsiyasi qaytdi** — logo qatorma-qator ochiladi va gradient
  bilan (moviy → siyoh → ko'k) chiziladi. Butun effekt ~0.35 s (Windows'da
  ~0.8 s). FAQAT jonli 256-rangli terminalda; `CI`, `AI_NO_ANIM`, `NO_COLOR`,
  quvur va 16-rangli terminalda logo AVVALGIDEK bir zumda chiqadi.
  Yangi: `ui_gradient_line`, `ui_anim_wait` (lib/ui.sh), `hide_cursor`.
- **Menyu tartibi: O'RNATILGAN agentlar endi TEPADA.** Saralash kalitlari:
  oxirgi ishlatilgan → o'rnatilgan → lokal sanoq → top → config tartibi.
  Foydalanuvchi darhol ishlata oladigan agentni ro'yxatdan qidirmaydi.

### Tuzatildi
- **Ikki ustunli menyu va status bar ko'pchilikka UMUMAN ko'rinmasdi.** `run_menu`
  fzf o'rnatilgan bo'lsa darrov fzf'ni tanlardi, redizaynning butun maketi esa
  (ikki ustun · status bar · klavish footer'i) faqat ichki `select_with_arrows`
  da bor edi. Windows'da fzf preview ham standart o'chiq — natijada fzf'li
  foydalanuvchi TEKIS RO'YXAT ko'rardi. Endi standart — ichki menyu;
  fzf'ni afzal ko'rganlar uchun `AIDEVIX_USE_FZF=1`. Ichki menyu ochilmasa
  fzf'ga, u ham bo'lmasa raqamli menyuga zaxira yo'l bor.
- Raqamli menyudagi "fzf topilmadi" xabari yanglish edi (u endi fzf yo'qligidan
  emas, TERMINAL yo'qligidan chiqadi) — matn aniqlashtirildi.

## [1.8.0] — 2026-07-27

Butun interfeys qayta ishlangan: endi u **yagona dizayn tizimidan** chiziladi.

### Qo'shildi
- **🎨 `lib/ui.sh` — dizayn tizimi.** Butun interfeysning yagona manbai:
  - **Ikonkalar uch pog'onada** — `nerd` · `unicode` · `ascii`. `ui_icons_detect`
    o'zi aniqlaydi (fontconfig · macOS shrift papkalari · Windows reyestri),
    natija keshlanadi. UTF-8 bo'lmagan muhitda (`LANG=C`) avtomatik `ascii`.
  - **Semantik ranglar** — `UI_OK/WARN/ERR/INFO/AI/MUTED/FAINT/TEXT/BRAND`,
    terminalga qarab 256 → 16 → rangsiz pog'onasiga tushadi. `NO_COLOR`
    hurmat qilinadi.
  - **Maket yordamchilari** — `ui_vislen/pad/trunc` (ANSI'ni hisobga oladi),
    `ui_rule`, `ui_kv`, `ui_badge`, `ui_notice`, `ui_header`, `ui_footer`,
    `ui_statusbar`, `ui_bar`. Har birining fork'siz `_v` varianti bor.
- **📐 Ikki ustunli menyu.** Chapda qidiriladigan ro'yxat, o'ngda tanlangan
  agent tafsiloti, pastda status bar va klavish footer'i. **fzf preview ham
  AYNAN shu `detail_lines()` dan chiziladi** — ikkala interfeys bir xil
  ko'rinadi (ilgari ular ikki alohida maket edi va bir-biridan uzoqlashgandi).
- **📱 Ustma-ust (stacked) zaxira maket** — terminal 84 ustundan tor bo'lsa
  avtomatik yoqiladi.
- **📊 Status bar** — provayder, model va API-kalit holati (muhit
  o'zgaruvchilaridan), o'rnatilgan/jami, versiya va tarmoq latency'si.
  **Kontekst/token sarfi ATAYLAB yo'q:** Aidevix LLM API'ga murojaat qilmaydi,
  ya'ni uni o'lchay olmaydi — to'qib chiqarilgan raqamdan ko'ra yo'qligi to'g'ri.
- **`aidevix --icons [nerd|unicode|ascii|auto]`** (qisqasi `-i`) — ikonka
  uslubini ko'rsatadi yoki majburlaydi; `auto` keshni tashlab qayta aniqlaydi.
  Tanlov saqlanadi. Muhit o'zgaruvchisi: **`AIDEVIX_ICONS`** (undan ustun).
- **Test seam `AIDEVIX_UI_DUMP=1`** — menyuning BITTA kadrini stdout'ga chizadi,
  TTY talab qilmaydi. Maket testlari shu orqali yoziladi
  (`AIDEVIX_UI_DUMP_QUERY` bilan qidiruv holati ham).
- 40 ga yaqin yangi test: `tests/ui_design.bats` va `tests/ui_layout.bats`.

### O'zgardi
- **Emoji interfeysdan CHIQARILDI, ma'nosi esa saqlandi.** Config va tarjima
  kalitlarida emoji ATAYLAB qoladi (foydalanuvchi configlari bilan moslik
  uchun), lekin ekranga chiqmaydi: `classify_auth_v` 🆓/🌐/🔑/💳 ni
  `free|browser|key|paid|none` sinfiga, `detect_provider_v` esa provayderga
  aylantiradi; `ui_deemoji_v` matndan belgini oladi. Ma'no endi ikonka
  pog'onasi orqali beriladi.
- **`build_rows` STATUS ustuni — mashina o'qiydigan token** (`installed` /
  `missing`). Ilgari u `"✓ o'rnatilgan"` edi: belgi, rang va tarjima bitta
  satrda aralashib, ustun tekislashini buzardi. Belgiga aylantirish endi
  faqat chizish paytida bo'ladi. `parse_agents` 10, `build_rows` 11 maydon.
- fzf menyusi ichki menyu bilan **bir xil semantik palitradan** foydalanadi
  (ilgari feruza/pushti gradient bor edi — bitta mahsulot ikki xil tuyulardi).
- `lib/common.sh` dagi `panel()` endi `ui_notice()` ustidagi yupqa qobiq.

### Tuzatildi
- **Testlar YIQILGANDA ham "ok" deb ko'rsatilardi.** `tests/test_helper.bash`
  dagi `load_selector`/`load_common` bats'ning ERR/EXIT tutqichlarini
  `trap -` bilan olib tashlardi — bats yiqilishni umuman ko'rmay qolardi va
  butun to'plam SOXTA YASHIL edi. Endi tutqichlar source'dan oldin saqlanib,
  keyin qayta tiklanadi (`_save_bats_traps`/`_restore_bats_traps`).
- **Tor terminalda footer o'ralib ketardi.** `ui_footer_str_v` endi status bar
  kabi sig'magan juftlarni tashlaydi (`ui_width` 40 ustunda pol qo'yadi, footer
  esa o'sha yerda 44 belgi bo'lardi).
- **Past terminalda yolg'iz bo'lim sarlavhasi qolardi** — "o'rnatish" sarlavhasi
  ko'rinib, buyrug'ining o'zi kesilib ketardi. `detail_clip` uni olib tashlaydi.
- **Emoji olib tashlangan izohlarda ortiqcha bo'shliq qolardi** (`│  Anthropic…`
  ikki bo'shliq bilan). `parse_agents` endi de-emoji'dan keyin `trim_v` qiladi.
- macOS'da Nerd Font aniqlash `ls | grep` orqali edi (ikki fork + g'alati
  nomli fayllarda yanglishish) — endi sof glob.

### Ishlab chiqish
- `make lint` va `make syntax` endi `lib/ui.sh`, `lib/i18n.sh`, `lib/i18n/en.sh`
  ni ham tekshiradi (ilgari yangi dizayn tizimi umuman lint qilinmasdi). CI ham.

## [1.7.4] — 2026-07-26

### Tuzatildi
- **Ctrl+C (SIGINT) endi toza to'xtatadi** — terminal buzuq holatda qolmaydi
  (alt-screen, kursor va termios tiklanadi).

## [1.7.3] — 2026-07-25

### Tuzatildi
- npm orqali agent o'rnatishda menyu qotib qolib, jim yopilishi tuzatildi.

## [1.7.2] — 2026-07-14

### Tuzatildi
- Menyu scroll'i va qayta-o'rnatish (reinstall) aylanasi tuzatildi:
  `locate_binary` PATH'da ko'rinmagan binarni ma'lum joylardan topadi va
  keshlaydi.
- Strelka bosilganda "Bekor qilindi" chiqishi — o'lik konsollar uchun
  timeout'larning uchinchi qatlami qo'shildi.

## [1.7.1] — 2026-06-22

### Tuzatildi
- `--list` HOLAT ustuni emoji bo'lganda ham tekis tekislanadi.
- Windows'da strelkalar bilan navigatsiya menyuni yopib qo'ymaydi.

## [1.7.0] — 2026-06-21

### Qo'shildi
- Kutilmagan xatoda **KATTA yangilash eslatmasi** (`crash`) — crashlarning
  aksariyati eski versiyada bo'lgani uchun xatodan keyin yangilash buyrug'i
  ko'zga tashlanadigan panelda ko'rsatiladi.
- npm o'rnatishlari uchun **interaktiv auto-update** — yangi versiya bo'lsa
  so'raydi va tasdiqlansa o'zini yangilab qayta ishga tushadi.

## [1.6.0] — 2026-06-19

### Qo'shildi
- **O'rnatilgan agentlarni avtomatik yangilash** (`maybe_autoupdate_agent`) —
  ishga tushirishdan oldin, throttled (std 3 soat). Eski Gemini CLI
  "client no longer supported" muammosini hal qiladi.
- O'rnatish xatosida **sertifikat/tizim soati** muammosini aniq tushuntirish.

## [1.5.1] — 2026-06-18

### Tuzatildi
- fzf'siz ↑/↓ menyuda ERR-trap crash'i.

## [1.5.0] — 2026-06-16

### Qo'shildi
- **fzf'siz ichki ↑/↓ ko'rsatkichli menyu** (built-in TUI) — alt-screen va
  alternate-scroll bilan; sichqoncha g'ildiragi ham ishlaydi.
- `--top` reyting va menyuda to'liq agent tafsiloti.

## [1.4.1] — 2026-06-16

### O'zgardi
- **🔁 npm yangilanish eslatmasi agressivroq** — npm paketlari o'zini avtomatik
  yangilamagani uchun (ko'pchilik npm orqali o'rnatadi), yangi versiya bo'lsa
  eslatma endi **har ishga tushganda** ko'rsatiladi (ilgari versiya uchun bir
  marta edi) — foydalanuvchi yangilaguncha. Buyruq ishonchliroq `npm i -g
  aidevix@latest` ga o'zgartirildi. O'chirish: `AIDEVIX_NO_AUTOUPDATE=1`.

## [1.4.0] — 2026-06-16

### Qo'shildi
- **🌐 Ilk ishga tushishda til tanlash** — `aidevix` birinchi marta ishga tushganda
  ikki tilda "English / Oʻzbekcha" so'raydi; tanlov saqlanadi (`~/.local/state/ai-cli/lang`)
  va keyingi safar so'ralmaydi. `aidevix --lang [en|uz]` bilan istalgan vaqtda
  o'zgartirish/qayta tanlash mumkin. `choose_language`, `lang_cmd`, `load_saved_lang`,
  `aidevix_set_lang`.
- **🈯 To'liq bir tilli interfeys** — agent **izohlari (desc)** va **login izohlari
  (auth)** ham tanlangan tilga tarjima qilinadi (`parse_agents`'da `t()`), shu tufayli
  menyu/preview/`--list` endi aralash emas, to'liq inglizcha yoki o'zbekcha chiqadi.
  EN katalogga 28 agent izohi + 23 auth qatori qo'shildi.
- **⏳ Ishga tushirish loaderi** — menyu tayyorlanayotganda (agentlar tekshiruvi +
  menyu qurish) fonda aylanuvchi yuklash ko'rsatkichi chiqadi, terminal "muzlab
  qolgandek" tuyulmaydi. `ui_spin_start`/`ui_spin_stop` (`lib/common.sh`).
- **ℹ️ "Aidevix nima — va nima EMAS" tanishtiruvi** — ilk ishga tushishda BIR MARTA:
  Aidevix faqat launcher (uchinchi-tomon CLI'larni o'rnatib/ochib beradi), savollarga
  javob bermaydi va token/kalit bermaydi; ba'zi CLI'lar pullik, ba'zilari bepul.
  `--help` va README'da ham aniq eslatma.
- **📦 npm `postinstall` yo'riqnomasi** — `npm i -g aidevix` dan keyin ikki tilli
  qisqa xabar chiqadi: "ishga tushirish uchun `aidevix` deb yozing" (`bin/postinstall.js`).

### Tuzatildi
- **Windows fzf fork xatosi** — fzf preview har siljishda `bash` qism-jarayonini
  ochib, Git Bash/MSYS'da `cygheap`/`child_copy` (Win32 error 299) xatolarini
  keltirardi. Endi Windows'da preview standart **o'chiq** (`AIDEVIX_FZF_PREVIEW=1`
  bilan yoqiladi); menyu toza ko'rinadi.

## [1.3.0] — 2026-06-16

### Qo'shildi
- **🌐 Ko'p tillilik (i18n) — inglizcha interfeys** — endi Aidevix o'zbekcha
  (standart) va inglizcha ishlaydi. Til `LANG`/locale'dan avtomatik aniqlanadi
  (`en*`/boshqa → en; `uz*`/`C`/bo'sh → uz) yoki `AIDEVIX_LANG=en|uz` bilan
  majburlanadi. Yengil gettext qatlami: `lib/i18n.sh` (`aidevix_detect_lang`,
  `t()`) + `lib/i18n/en.sh` katalog (o'zbekcha manba = kalit; tarjima topilmasa
  o'zbekchaga qaytadi — hech narsa buzilmaydi). Butun CLI interfeysi (yordam,
  menyu, doctor, stats, o'rnatish/xato xabarlari, auth eslatmalari) tarjima
  qilingan. Testlar: `tests/i18n.bats` (15). Agent izohlari (`agents.conf`)
  hozircha o'zbekcha.

## [1.2.0] — 2026-06-15

### Qo'shildi
<!-- ── 2026-06-15 sessiyasi ─────────────────────────────────────────── -->
- **🎬 3D ishga tushirish loaderi** — agent ishga tushirilishidan oldin "AD"
  monogrammasi gradient "sweep" (yorug'lik harakati, 3D his) va to'lib boruvchi
  bar bilan animatsiya qiladi (`loader_3d`). TTY yo'q / `CI` / `NO_COLOR` /
  `AI_NO_ANIM` da — oddiy bir qatorli matn. O'rnatish allaqachon `spin_run` bilan
  animatsiyali edi.
- **📊 Lokal ishlatish statistikasi** — har agent necha marta ishga tushirilgani
  `~/.local/state/ai-cli/usage` da saqlanadi (`record_usage`/`read_usage`). Menyu
  va `--list` eng ko'p ishlatilgan bo'yicha tartiblanadi; har agent yonida `· N×`.
  `--list` ga "MARTA" ustuni. Faqat shu kompyuterda — hech qayoqqa yuborilmaydi.
  Testlar: `tests/usage.bats` (7).
- **🌍 Global statistika (OPT-IN, standart o'CHIQ)** — `aidevix --stats [on|off]`.
  Yoqilganda menyuda `🔥 #reyting · son` ko'rinadi va agent ishga tushganda FAQAT
  agent nomi + hodisa turi (`install`/`launch`) serverga yuboriladi (IP/ID/kalit
  YO'Q). `report_usage_global` (fonda, jim, bloklamaydi), `fetch_global_stats`
  (keshli, throttled), `global_install_tsv`, `maybe_global_hint`, `doctor`da holat.
  Testlar: `tests/global_stats.bats` (9). Klyent↔server e2e jonli tasdiqlandi.
- **🛰️ Global statistika backend (`server/`)** — Fastify 5 + ioredis +
  `@fastify/rate-limit`; Redis sorted-set (`ZINCRBY`/`ZREVRANGE`) bilan atomik
  sanoq va reyting. Endpoint'lar: `POST /v1/events`, `GET /v1/stats`, `GET /health`.
  Dockerfile (non-root, healthcheck) + `railway.json`. Railway'ga deploy qilingan
  (`https://sunnatbeecli-production.up.railway.app`). CI: `.github/workflows/server-ci.yml`.
  Testlar: `node --test` (6, ioredis-mock).
- **🤖 5 yangi agent** — Freebuff, Codebuff, gptme, Shell GPT (sgpt), Mods
  (jami 23 → 28). `--top` ro'yxatiga Codebuff va Freebuff qo'shildi.
- **⌨️ `--stats` completion** (bash/zsh/fish) + man sahifa yozuvi + `SECURITY.md`
  da OPT-IN telemetriya bo'limi (nima yuboriladi/yuborilmaydi).
- **📦 npm yangilanish eslatmasi (notify)** — `npm install -g aidevix` bilan
  o'rnatilganlarda (`.git` yo'q) git auto-update ishlamaydi. Endi `aidevix` npm
  registry'dan eng so'nggi versiyani fonda tekshiradi va yangisi chiqsa
  `npm update -g aidevix` ni har versiya uchun BIR MARTA eslatadi
  (`is_npm_install`, `version_gt`, `fetch_npm_latest`, `maybe_npm_update_hint`).
  Throttled, `AIDEVIX_NO_AUTOUPDATE`/`CI` hurmat qilinadi. Testlar:
  `tests/npm_update.bats` (13).
<!-- ── oldingi sessiyalar ───────────────────────────────────────────── -->
- **🧪 Test to'plami (Bats)** — `tests/` ostida 38 ta avtomatlashtirilgan test:
  config parsing (`parse_agents`, `build_rows`, `trim`, `detect_install_tool`),
  CLI xulq-atvori (`--version`/`--help`/`--list`, noto'g'ri argumentlar,
  `quick_launch` resolutsiyasi) va `lib/common.sh` yordamchilari. CI har push/PR'da
  ishga tushiradi. Lokal: `bats tests/` yoki `make check`.
- **`Makefile`** — `make test` / `lint` / `syntax` / `check` qulayliklari.
- **`SECURITY.md`** — xavfsizlik siyosati, ishonch chegaralari (uchinchi-tomon
  o'rnatuvchilar, `curl | bash`, auto-update) va zaiflik xabari yo'riqnomasi.
- **`CLAUDE.md`** — loyiha xaritasi (fayl/funksiya/konventsiya) — AI yordamchilari
  kodni qaytadan o'qimasdan kontekstni tez tiklashi uchun.
- **🌍 Inglizcha hujjat (`README.en.md`)** + ikkala README tepasida til
  almashtirgich (🇺🇿 / 🇬🇧) — xalqaro auditoriya uchun.
- **📦 Paket menejer manifestlari** — npm (`package.json` + `bin/cli.js`
  cross-platform Node launcher), Homebrew formula (`packaging/homebrew/aidevix.rb`),
  Scoop manifest (`packaging/scoop/aidevix.json`). Endi `npm i -g aidevix`,
  `brew install ...`, `scoop install aidevix` mumkin.
- **⌨️ zsh + fish completion** — `completions/_aidevix` (zsh native) va
  `completions/aidevix.fish`; `completions/README.md` qo'llanmasi.
- **🖥️ man sahifa** — `man/aidevix.1` (`man aidevix`).
- **🧹 Repo gigiyenasi** — `.editorconfig`, `.github/dependabot.yml`
  (Actions versiyalari), `.github/CODEOWNERS`.
- **🎬 Demo** — `assets/demo.svg` (README posteri) + `scripts/demo.sh`
  (deterministik, non-interaktiv demo) va `scripts/record-demo.sh`
  (asciinema → agg → `assets/demo.gif`).
- **Qo'shimcha README badge'lari** — platform, PRs welcome, Conventional Commits,
  GitHub stars (UZ va EN).

### O'zgardi
<!-- ── 2026-06-15 sessiyasi ─────────────────────────────────────────── -->
- **Menyu tartibi** — "oxirgi tanlov tepada" o'rniga "**eng ko'p ishlatilgan
  tepada**" (lokal statistika bo'yicha; teng bo'lsa config tartibi saqlanadi).
- README'da agent soni **23 → 28**; "oxirgi tanlovni eslaydi" xususiyat qatori
  "**lokal statistika**" bilan almashtirildi (uz/en).
- `usage()` config formati hujjati 8-maydonli (`...|AUTH|URL`) qilib to'g'rilandi.
<!-- ── oldingi sessiyalar ───────────────────────────────────────────── -->
- `bin/ai-selector.sh` oxiriga `source`-qorovuli qo'shildi (`BASH_SOURCE` ==
  `$0`) — endi skriptni testda `source` qilganda `main()` ishga tushmaydi;
  xulq-atvor o'zgarmaydi.

### Tuzatildi
<!-- ── 2026-06-15 sessiyasi ─────────────────────────────────────────── -->
- **Tab-completion** endi repo config'dan ham agent nomlarini taklif qiladi.
  Ilgari faqat (o'rnatuvchi bo'sh yaratadigan) foydalanuvchi config'ni o'qib,
  `aidevix <TAB>` hech qanday agent ko'rsatmasdi. Testlar: `tests/completion.bats` (5).
- **server:** Railway private Redis FAQAT IPv6 (AAAA) bergani uchun ioredis
  standart `family:4` bilan ulana olmasdi → `family:0` (dual-stack) qo'shildi.
- **server:** redis `error` hodisasi ishlovchisi qo'shildi (ilgari ulanish
  bo'roni `[ioredis] Unhandled error event` log'ni to'ldirardi) — endi throttled.
- `--stats` status matnidagi kirill harf xatosi (`yoqilганда` → `yoqilganda`).

## [1.1.0] — 2026-06-14

### Qo'shildi
- **🔄 Avtomatik yangilanish** — `main`ga push qilingan o'zgarishlar
  foydalanuvchilarga avtomatik yetadi: `aidevix` ishga tushganda (throttled,
  3 soat) remote'ni tekshiradi, yangi commit bo'lsa jim yuklab oladi, "nima
  yangilangani"ni ko'rsatadi va yangi versiyani qayta ishga tushiradi. Lokal
  o'zgarishlar bo'lsa clobbering qilinmaydi. O'chirish: `AIDEVIX_NO_AUTOUPDATE=1`.
- **Konfiguratsiya birlashtirildi** — agentlar repo'dan (`config/agents.conf`)
  o'qiladi (doimo yangi), foydalanuvchi configi faqat o'zi qo'shgan agentlarni
  saqlaydi. Shu tufayli yangi agentlar/tuzatishlar mavjud foydalanuvchilarga ham
  darrov ko'rinadi (avval foydalanuvchi nusxasi eski qolib ketardi).
- **8 ta yangi agent** (jami 23 ta): Open Interpreter, OpenHands, SWE-agent,
  Cline CLI, Kilo CLI, Grok Build, Antigravity, GitHub CLI.
  Ochiq manbali / bepullar `🆓 bepul` statusi bilan belgilandi va
  `aidevix --free`da chiqadi (endi 11+ bepul agent).

### Tuzatildi
- **Windows curl/git `CRYPT_E_NO_REVOCATION_CHECK` (schannel)** — ichki yuklab
  olishlar `curl --ssl-no-revoke`, git esa `-c http.schannelCheckRevoke=false`
  bilan ishlaydi. Boshlang'ich buyruq uchun README/TROUBLESHOOTING'da yechim.

### Tuzatildi (paket nomlari rasmiy manbalardan tekshirildi)
- Cline CLI: `cline-cli` → **`cline`** (npm).
- Kilo CLI: `kilo-cli` → **`@kilocode/cli`** (npm).
- SWE-agent: `swe-agent` → **`sweagent`** (PyPI).
- Grok Build: `npm grok-build` → rasmiy **xAI installer** (`x.ai/cli/install.sh`,
  buyruq `grok`, SuperGrok/X Premium obunasi).
- Roo Code CLI **olib tashlandi** — rasmiy terminal CLI'si yo'q (faqat VS Code
  kengaytmasi).

### O'zgartirildi
- **CLI o'rnatish animatsiyasi yangilandi** — endi o'rnatish davomida chiroyli,
  gradientli "komet" progress-bar (chap-o'ngга sakraydigan, izli) + spinner va
  o'tgan vaqt ko'rinadi; tugagach to'liq yashil/qizil bar.

## [1.0.0] — 2026-06-14

Birinchi barqaror (production) nashr. 🎉

### Qo'shildi
- **Saralangan 15 ta top AI CLI agenti** — Claude Code, OpenAI Codex, Gemini CLI,
  GitHub Copilot, OpenCode, Crush, Qwen Code, Continue, Cursor Agent, Plandex,
  Aider, Goose, Ollama, llm, AIChat — barchasi `@latest` versiya bilan.
- **Login/auth belgisi** — har bir agent uchun qaysi login yoki API kalit
  kerakligi (🔑/🌐/💳/🆓) menyu preview'sida, `--list`da va menyu qatorida.
- **Login havolasi** — har agentга login/kalit sahifasi linki. Brauzer **faqat
  zarur bo'lganda** ochiladi: agent o'zingiz API kalit (🔑) olishingizni talab
  qilsa va kalit hali muhitda yo'q bo'lsa. Brauzer-login (🌐), obuna (💳), bepul
  (🆓) yoki kalit allaqachon bor bo'lsa — brauzer ochilmaydi, faqat qisqa
  eslatma. (Bir martalik; kalitlar saqlanmaydi.)
- **`aidevix --free`** — faqat bepul agentlar menyusi (Gemini, Qwen, Ollama,
  Continue). **`aidevix --top`** — faqat eng mashhur agentlar.
- **`aidevix --version`** — versiyani ko'rsatadi (`VERSION` faylidan o'qiladi).
- **O'rnatishdan keyin katta, aniq yo'riqnoma** — `source ~/.bashrc && aidevix`
  bilan o'sha oynaning o'zida ishlatish yoki Git Bash'ni qayta ochish.
- **fzf avtomatik o'rnatish** — o'rnatishda fzf GitHub releases'dan yuklab
  olinadi (sudo kerak emas), bo'lmasa paket-menejer.
- **AD logosi + animatsiyali banner** — "Aidevix CLI" brendi.
- **CI (ShellCheck), CHANGELOG, CONTRIBUTING, issue/PR shablonlari va
  release avtomatlashtirish** — open-source standartlari.

### O'zgartirildi
- Buyruq nomi `ai` → **`aidevix`**.
- Brend `AI CLI Pult` → **Aidevix CLI**.

### Tuzatildi
- **Windows/Git Bash'da npm CLI'lar ishga tushmasligi** — PATH'ga Windows-shakl
  (`C:\Users\...`) yo'l tushib, `:` ajratgich uni buzardi va "Cannot find module
  C:\Program Files\Git\Users\..." xatosini berardi. Endi yo'llar POSIX shaklga
  o'tkaziladi va PATH har ishga tushganda tozalanadi (o'z-o'zini davolash).
- **Qo'llab-quvvatlanmaydigan OS** (masalan Cursor Windows'da) — adashtiruvchi
  "internet/sudo" o'rniga halol, aniq xabar ko'rsatiladi.

[Nashr qilinmagan]: https://github.com/SunnatbekYusupovTech/sunnatbeeCLI/compare/v1.1.0...HEAD
[1.1.0]: https://github.com/SunnatbekYusupovTech/sunnatbeeCLI/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/SunnatbekYusupovTech/sunnatbeeCLI/releases/tag/v1.0.0
