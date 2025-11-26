# Self-Deploy CI/CD Generator

Монолитный Bash-скрипт `self-deploy.sh` анализирует Git-репозиторий, определяет стек (Java/Kotlin Maven/Gradle, Go, TypeScript/JavaScript, Python), подбирает шаблон GitLab CI и многоэтапный Dockerfile, рендерит файлы и выводит отчет.

## Как запустить генератор
```bash
chmod +x self-deploy.sh
# Анализ локальной папки
./self-deploy.sh --path /path/to/repo --output /tmp/out
# Анализ по Git URL (клонирует во временную директорию)
./self-deploy.sh --repo https://gitlab.local/group/project.git --output /tmp/out
```

Результат:
- `.gitlab-ci.yml` и `Dockerfile` в `--output`
- `sonar-project.properties` (если есть шаблон)
- `report.json` с кратким описанием обнаруженного стека и выбранного шаблона

Опции: `--report <file>` для явного пути отчета, `--keep-clone` чтобы оставить временную копию при работе с `--repo`.

## Что детектируется
- Java/Kotlin: `pom.xml` (Maven) или `build.gradle(.kts)` (Gradle), Spring и др. через зависимости, версия Java из `java.version` или `sourceCompatibility`.
- Go: `go.mod`, версия Go, стандартный модульный стек.
- TypeScript/JavaScript: `package.json` + lock-файл для выбора npm/yarn/pnpm, фреймворки по deps (next/nuxt/react/vue/angular/nestjs).
- Python: `pyproject.toml`/`requirements.txt`/`poetry.lock`, выбор pip/poetry, фреймворки (django/fastapi/flask).

## Локальная инфраструктура для проверки
`docker-compose.yml` разворачивает GitLab CE, GitLab Runner, SonarQube (+ Postgres), Nexus3. Требуется Docker с включенной виртуализацией.

```bash
cp .env.example .env
docker-compose up -d
```

Дальше:
1. Зайти в GitLab на http://localhost:8080, создать проект и токен для Runner.
2. Зарегистрировать Runner в контейнере:
   ```bash
   docker exec -it gitlab-runner gitlab-runner register \
     --url http://gitlab:8080 \
     --registration-token <TOKEN> \
     --executor docker \
     --docker-image alpine:3.19 \
     --docker-privileged
   ```
3. SonarQube: http://localhost:9000 (логин admin/admin при первом запуске), создать токен и прописать `SONAR_TOKEN` в переменных GitLab.
4. Nexus: http://localhost:8081 (admin / пароль из `nexus-data/admin.password`), создать репозитории для артефактов.

## Добавление новых стеков
1. Добавить детектор в `self-deploy.sh` (по сигнатурам файлов/директорий).
2. Создать директорию шаблона в `templates/<stack>/` с `gitlab-ci.yml.tmpl`, `Dockerfile.tmpl`, опционально `sonar-project.properties.tmpl`.
3. В `select_template` вернуть имя нового шаблона.

## Переменные окружения GitLab CI
- Docker Registry: `$CI_REGISTRY`, `$CI_REGISTRY_USER`, `$CI_REGISTRY_PASSWORD`.
- Sonar: `$SONAR_HOST_URL`, `$SONAR_TOKEN`, `$SONAR_PROJECT_KEY` (по умолчанию имя проекта).
- Nexus/Artifactory: `$NEXUS_URL`, `$NEXUS_USER`, `$NEXUS_PASSWORD`.
- Deploy: `$STAGING_DEPLOY_SCRIPT`, `$PROD_DEPLOY_SCRIPT` (шаги деплоя под ваши окружения).

## Ограничения и заметки
- Требуется Bash 4+, git, docker/compose, для некоторых шаблонов — docker:dind внутри GitLab Runner.
- Шаблоны включают правила веток (`develop` -> staging, `main/master` -> production) и ручной запуск деплоев.
- Генерация полностью локальная, без обращений к внешним LLM или сервисам.
