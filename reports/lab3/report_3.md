### Отчёт по Лабораторной работе №3

**Тема:** CI/CD на GitHub Actions: проверка кода, сборка, сканирование, публикация и деплой сервиса

### Введение

Смысл CI/CD в том, чтобы плохой код не доезжал до продакшена, а хороший доезжал сам. В этой работе я настроила автоматическую проверку и выкладку сервиса "Мои заметки" в GitHub Actions. Сначала я сделала "плохой" пайплайн с типичными ошибками, затем "хороший", который собирает образ из Лабы 2 и проходит стадии: проверка кода (lint и тесты), сборка образа, скан Trivy, публикация образа, деплой и проверка живого сервиса.

### Подготовка

**Тесты и линтер.** Для проверки кода добавлен файл `requirements-dev.txt` с `pytest` и `ruff` (версии зафиксированы):

![Файл requirements-dev.txt](img/01-requirements-dev.png)

Тесты лежат в папке `tests`. Один проверяет, что главная страница отдаёт HTML, другой, что пустая заметка отклоняется с кодом 400:

![Тесты приложения](img/02-tests.png)

Локально тесты и линтер проходят:

![Локальный запуск тестов и ruff](img/03-local-tests.png)

**Файл для деплоя в CI.** Деплой в пайплайне выполняется через `compose.lab3-ci.yaml`. В нём версия образа базы зафиксирована, образ бэкенда и пароль базы берутся из переменных (если переменная не задана, запуск завершается ошибкой), бэкенд ждёт готовности базы (`service_healthy`), а порт открыт только на `127.0.0.1`:

![Файл compose.lab3-ci.yaml](img/04-compose-ci.png)

**Секрет.** Пароль базы не записан в yaml-файлы. Он хранится в секретах репозитория GitHub под именем `LAB3_DB_PASSWORD`:

![Секрет LAB3_DB_PASSWORD](img/05-secret.png)

### Плохой пайплайн

Файл `.github/workflows/bad-pipeline.yml`. Он запускается на отдельной ветке `lab-3-bad-demo` и работает, но сделан небрежно:

```yaml
name: Bad CI-CD Demo

on:
  push:
    branches:
      - lab-3-bad-demo
    paths:
      - "service-lab/**"
      - ".github/workflows/bad-pipeline.yml"

permissions: write-all

jobs:
  demo:
    name: Deliberately weak pipeline
    runs-on: ubuntu-latest

    env:
      LAB3_IMAGE: lab3-bad:latest
      LAB3_DB_PASSWORD: ${{ secrets.LAB3_DB_PASSWORD }}

    steps:
      - name: Checkout
        uses: actions/checkout@v4

      - name: Setup Python without exact patch version
        uses: actions/setup-python@v5
        with:
          python-version: "3.x"

      - name: Install unpinned dependencies without cache
        run: python -m pip install -r service-lab/requirements.txt pytest ruff

      - name: Build image before quality checks
        run: docker build -f service-lab/Dockerfile.bad -t "$LAB3_IMAGE" service-lab

      - name: Lint
        working-directory: service-lab
        run: ruff check app.py tests

      - name: Tests
        working-directory: service-lab
        run: pytest -q tests

      - name: Deploy
        run: |
          if [ -z "$LAB3_DB_PASSWORD" ]; then
            echo "LAB3_DB_PASSWORD secret is missing."
            exit 1
          fi

          docker compose -f service-lab/compose.lab3-ci.yaml up -d --wait --wait-timeout 180

      - name: Check live service
        run: curl --fail --silent --show-error http://127.0.0.1:5000/api/health

      - name: Cleanup
        if: always()
        run: |
          if [ -n "$LAB3_DB_PASSWORD" ]; then
            docker compose -f service-lab/compose.lab3-ci.yaml down
          fi
```

Плохие практики в нём:

1. **Права `write-all`.** Пайплайн получает права на запись во всём репозитории, хотя ему нужно намного меньше.
2. **Плавающие версии.** Используется `ubuntu-latest`, действия подключены по общим тегам (`@v4`, `@v5`), версия Python указана как `3.x`. Результат сборки может измениться без изменений в коде.
3. **Зависимости без версий и без кеша.** `pytest` и `ruff` ставятся без версий, и всё скачивается заново при каждом запуске.
4. **Образ собирается до проверок.** Если тесты упадут, время на сборку образа уже потрачено зря.
5. **Нет скана и публикации.** Образ не проверяется на уязвимости и не отправляется в реестр, а деплоится локальный образ с тегом `latest`. По такому тегу нельзя понять, какая версия работает, и нельзя вернуться к прошлой.
6. **Плохой Dockerfile.** Образ собирается из `Dockerfile.bad` (`python:latest`, запуск от root).

### Хороший пайплайн

Файл `.github/workflows/good-pipeline.yml`. Он состоит из двух задач: `quality` (проверка кода) и `build_scan_push_deploy` (сборка, скан, публикация, деплой и проверка):

```yaml
on:
  push:
    branches:
      - lab-3
    paths:
      - "service-lab/**"
      - ".github/workflows/good-pipeline.yml"
  pull_request:
    paths:
      - "service-lab/**"
      - ".github/workflows/good-pipeline.yml"
  workflow_dispatch:

permissions:
  contents: read

jobs:
  quality:
    name: Lint and tests
    runs-on: ubuntu-24.04
    defaults:
      run:
        working-directory: service-lab

    steps:
      - name: Checkout repository
        uses: actions/checkout@v7.0.0
        with:
          persist-credentials: false

      - name: Set up Python
        uses: actions/setup-python@v7.1.0
        with:
          python-version: "3.12"
          cache: pip
          cache-dependency-path: |
            service-lab/requirements.txt
            service-lab/requirements-dev.txt

      - name: Install dependencies
        run: python -m pip install -r requirements.txt -r requirements-dev.txt

      - name: Lint
        run: ruff check app.py tests

      - name: Test
        run: pytest -q tests

  build_scan_push_deploy:
    name: Build, scan, publish and deploy
    needs: quality
    if: github.event_name != 'pull_request'
    runs-on: ubuntu-24.04

    permissions:
      contents: read
      packages: write

    env:
      LAB3_DB_PASSWORD: ${{ secrets.LAB3_DB_PASSWORD }}

    steps:
      - name: Checkout repository
        uses: actions/checkout@v7.0.0
        with:
          persist-credentials: false

      - name: Check database secret
        run: |
          if [ -z "$LAB3_DB_PASSWORD" ]; then
            echo "Required secret LAB3_DB_PASSWORD is not configured."
            exit 1
          fi

      - name: Set image reference
        id: image
        shell: bash
        run: |
          echo "ref=ghcr.io/solomennka/devops-labs:${GITHUB_SHA}" >> "$GITHUB_OUTPUT"

      - name: Set up Docker Buildx
        uses: docker/setup-buildx-action@v4.4.1

      - name: Build Docker image
        uses: docker/build-push-action@v7.1.0
        with:
          context: ./service-lab
          file: ./service-lab/Dockerfile.good
          platforms: linux/amd64
          push: false
          load: true
          tags: ${{ steps.image.outputs.ref }}
          cache-from: type=gha,scope=lab3
          cache-to: type=gha,mode=max,scope=lab3

      - name: Report vulnerabilities by severity
        uses: aquasecurity/trivy-action@v0.36.0
        with:
          scan-type: image
          image-ref: ${{ steps.image.outputs.ref }}
          format: table
          vuln-type: os,library
          severity: UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL
          exit-code: "0"
          ignore-unfixed: false

      - name: Block images with CRITICAL vulnerabilities
        uses: aquasecurity/trivy-action@v0.36.0
        with:
          scan-type: image
          image-ref: ${{ steps.image.outputs.ref }}
          format: table
          vuln-type: os,library
          severity: CRITICAL
          exit-code: "1"
          ignore-unfixed: false

      - name: Log in to GitHub Container Registry
        uses: docker/login-action@v4.8.0
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}

      - name: Push image
        run: docker push "${{ steps.image.outputs.ref }}"

      - name: Deploy containers
        env:
          LAB3_IMAGE: ${{ steps.image.outputs.ref }}
        run: |
          docker compose -f service-lab/compose.lab3-ci.yaml up -d --wait --wait-timeout 180
          docker compose -f service-lab/compose.lab3-ci.yaml ps

      - name: Check live service
        env:
          LAB3_IMAGE: ${{ steps.image.outputs.ref }}
        run: |
          set -eu

          for attempt in $(seq 1 15); do
            if curl --fail --silent --show-error http://127.0.0.1:5000/api/health; then
              echo
              exit 0
            fi

            echo "Health check attempt ${attempt}/15 failed."
            sleep 2
          done

          docker compose -f service-lab/compose.lab3-ci.yaml logs --no-color
          exit 1

      - name: Stop CI containers
        if: ${{ always() && env.LAB3_DB_PASSWORD != '' && steps.image.outputs.ref != '' }}
        env:
          LAB3_IMAGE: ${{ steps.image.outputs.ref }}
        run: docker compose -f service-lab/compose.lab3-ci.yaml down
```

Что исправлено по сравнению с плохим пайплайном:

1. **Порядок стадий.** Сначала задача `quality` (линтер и тесты), и только если она прошла (`needs: quality`), начинается сборка. Плохой код до сборки не доезжает.
2. **Зафиксированные версии.** Указан `ubuntu-24.04`, у всех действий точные версии (`actions/checkout@v7.0.0`, `docker/build-push-action@v7.1.0`, `aquasecurity/trivy-action@v0.36.0` и так далее), версия Python `3.12`, зависимости разработки (`pytest`, `ruff`) закреплены в `requirements-dev.txt`.
3. **Кеш.** Для pip включён кеш (`cache: pip`), для слоёв Docker кеш в хранилище GitHub (`type=gha`).
4. **Секреты не в открытом виде.** Пароль берётся из `secrets.LAB3_DB_PASSWORD`. Перед сборкой есть проверка, что секрет задан. Для входа в реестр используется встроенный `GITHUB_TOKEN`.
5. **Минимальные права.** Общие права только `contents: read`, право `packages: write` выдано одной задаче, которой оно нужно для публикации образа. Токен не сохраняется в локальном git (`persist-credentials: false`).
6. **Скан Trivy.** Сначала отчёт по всем уровням серьёзности (он ничего не блокирует), затем проверка, которая падает при уязвимостях `CRITICAL` (`exit-code: "1"`).
7. **Публикация после скана.** Образ отправляется в GitHub Container Registry только после успешной проверки и получает тег по коммиту (`${GITHUB_SHA}`), а не `latest`.
8. **Деплой и проверка.** Контейнеры поднимаются через `docker compose up --wait`, а финальная стадия делает до 15 запросов `curl` к `/api/health`. Если сервис не ответил, выводятся логи и пайплайн падает.
9. **Уборка.** Контейнеры останавливаются в любом случае (`if: always()`).
10. **Запуск на pull request.** Для запросов на слияние выполняется только проверка кода, без публикации и деплоя.

### Результаты

#### 1. Пайплайн ловит плохой код

Я создала ветку `lab-3-bad-demo` и добавила в тесты заведомо падающий тест: он сравнивает длину строк "a" и "bb", и проверка не может пройти:

![Ветка lab-3-bad-demo](img/06-bad-branch.png)

![Падающий тест](img/07-failing-test.png)

Локально линтер проходит, а тест падает (1 failed, 2 passed):

![Локальный запуск с падающим тестом](img/08-local-fail.png)

После пуша плохой пайплайн в GitHub Actions завершился ошибкой. Образ успел собраться (24 секунды), потом упал шаг `Tests`, а шаги `Deploy` и `Check live service` пропущены. То есть деплоя не произошло:

![Красный прогон плохого пайплайна](img/09-actions-red.png)

Здесь же видна проблема плохого пайплайна: образ собран до тестов и эти 24 секунды потрачены впустую.

То же самое я проверила на хорошем пайплайне. На ветке `lab-3` я добавила в тесты заведомо падающий тест:

![Падающий тест для хорошего пайплайна](img/21-good-failing-test.png)

Затем закоммитила и отправила изменение:

![Коммит и пуш падающего теста](img/22-good-push.png)

В GitHub Actions запустился `good-pipeline.yml`. Задача `Lint and tests` завершилась ошибкой за 11 секунд: получение кода, установка Python и зависимостей и линтер прошли, а шаг `Test` упал (1 failed, 2 passed). Задача `Build, scan, publish and deploy` даже не запустилась и помечена как пропущенная, потому что зависит от первой (`needs: quality`). Значит, при плохом коде не выполняются ни сборка образа, ни скан, ни публикация, ни деплой. В отличие от плохого пайплайна, время на сборку здесь не тратится:

![Красный прогон хорошего пайплайна](img/23-good-red-run.png)

#### 2. Security-gate

Скан образов я выполнила локально утилитой Trivy 0.77.0. Для проверки блокировки смотрела уровень `CRITICAL` и код выхода: он ненулевой, если такие уязвимости найдены, как в стадии блокировки пайплайна.

**Плохой образ** (`Dockerfile.bad`, `python:latest`, Debian 13.8). Trivy нашёл 5 уязвимостей CRITICAL, 483 HIGH, 2040 MEDIUM, 1683 LOW и 257 UNKNOWN (всего 4468):

![Количество уязвимостей в плохом образе](img/10-trivy-bad-count.png)

Проверка по CRITICAL нашла 5 уязвимостей в пакетах `libxml2`, `linux-libc-dev` и `openssh-client` и завершилась с кодом 1 (`echo $?` вывел 1). В пайплайне такой образ дальше не пройдёт:

![Gate блокирует плохой образ](img/11-trivy-bad-gate.png)

**Хороший образ на `slim-bookworm`** (Debian 12.15). Образ уже намного меньше и чище: 2 CRITICAL, 85 HIGH, 173 MEDIUM, 130 LOW и 16 UNKNOWN (всего 406):

![Количество уязвимостей на bookworm](img/12-trivy-bookworm-count.png)

Но 2 CRITICAL всё равно остались, поэтому gate такой образ бы не пропустил. Это `libsqlite3-0` (CVE-2025-7458) и `zlib1g` (CVE-2023-45853). Для обеих в Debian 12 исправленная версия не указана (`Fixed version: not specified`), значит, обновлением пакетов внутри Debian 12 их не закрыть:

![Две CRITICAL на bookworm](img/13-trivy-bookworm-critical.png)

**Что чинила.** Я перешла на более новую базу: в `Dockerfile.good` обе стадии сборки (`builder` и `runtime`) теперь используют `python:3.12.16-slim-trixie` вместо `slim-bookworm` (Debian 13 вместо Debian 12):

![Смена базового образа](img/14-base-image-change.png)

![Коммит с исправлением](img/17-commit.png)

**Результат после исправления.** CRITICAL не осталось, HIGH стало вдвое меньше:

![Количество уязвимостей на trixie](img/15-trivy-trixie-count.png)

Проверка по CRITICAL чистая, код выхода 0:

![Gate пропускает исправленный образ](img/16-trivy-trixie-gate.png)

Сводная таблица:

| Образ | Базовый образ | CRITICAL | HIGH | MEDIUM | LOW | UNKNOWN | Всего | Gate |
|---|---|---|---|---|---|---|---|---|
| Плохой | `python:latest` (Debian 13.8) | 5 | 483 | 2040 | 1683 | 257 | 4468 | не пройден |
| Хороший до исправления | `python:3.12.16-slim-bookworm` (Debian 12.15) | 2 | 85 | 173 | 130 | 16 | 406 | не пройден |
| Хороший после исправления | `python:3.12.16-slim-trixie` (Debian 13.8) | 0 | 47 | 69 | 70 | 16 | 202 | пройден |

Что закрыть не удалось: остались 47 уязвимостей HIGH, 69 MEDIUM, 70 LOW и 16 UNKNOWN. Стадия блокировки в пайплайне настроена на CRITICAL, поэтому они не мешают деплою, но их стоит просматривать при каждом обновлении базового образа.

#### 3. Хороший код доезжает сам

После исправления хороший пайплайн прошёл полностью. Задача `Lint and tests` заняла 20 секунд, задача `Build, scan, publish and deploy` 2 минуты 6 секунд, всего 2 минуты 31 секунда:

![Зелёный прогон хорошего пайплайна](img/18-actions-green.png)

Финальная стадия `Check live service` сделала запрос `curl` к задеплоенному сервису. Ответ показывает, что сервис жив и подключён к базе:

![Вывод проверки живого сервиса](img/19-live-service.png)

Образ опубликован в GitHub Container Registry с тегом, равным хешу коммита:

![Образ в GitHub Container Registry](img/20-ghcr-package.png)

### Заключение и выводы

В ходе работы настроен CI/CD для сервиса "Мои заметки": плохой код блокируется до сборки, небезопасный образ блокируется сканом, а хороший код автоматически собирается, публикуется и деплоится.

### Основные результаты работы:
* **Два пайплайна:** плохой (с шестью проблемами) и хороший, где они исправлены.
* **Плохой код не доезжает:** при падающем тесте пайплайн красный, шаги деплоя пропущены.
* **Security-gate работает:** образ на `python:latest` блокируется (5 CRITICAL), а после перехода на `slim-trixie` CRITICAL не осталось (было 2 на `slim-bookworm`).
* **Хороший код доезжает сам:** образ собран, просканирован, отправлен в реестр с тегом по коммиту и задеплоен, а `curl` подтверждает, что сервис отвечает.
* **Безопасность и повторяемость:** секрет хранится в GitHub Secrets, версии всех действий и образов зафиксированы, права минимальные, настроен кеш.
