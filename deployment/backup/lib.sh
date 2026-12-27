# Общее для backup.sh и restore.sh. На сервере нужен только docker: вся работа идёт
# во временном контейнере из образа самой базы (psql, pg_dump, tar, md5sum уже внутри).

die() { echo "ОШИБКА: $*" >&2; exit 1; }

# Имена контейнеров Coolify меняет при каждой выкладке, а метки compose остаются.
ids() {
  docker ps "$@" --filter "label=com.docker.compose.project=$project" --filter label=com.docker.compose.oneoff=False
}
running() {
  found=$(ids -q --filter "label=com.docker.compose.service=$1")
  [ "$(printf '%s\n' "$found" | grep -c .)" = 1 ] || die "в проекте $project должен работать ровно один контейнер $1"
  echo "$found"
}

find_stack() {
  case $project in ''|*[!A-Za-z0-9_-]*) die "неверное имя проекта: $project" ;; esac
  docker info > /dev/null 2>&1 || die "docker недоступен. Запустите от root"
  pg=${PG_CONTAINER:-$(running postgres)}
  app=${APP_CONTAINER:-$(ids -aq --filter label=com.docker.compose.service=rails | head -n 1)}
  [ -n "$app" ] || die "в проекте $project нет контейнера rails"
  volume=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app/storage"}}{{if .Name}}{{.Name}}{{else}}{{.Source}}{{end}}{{end}}{{end}}' "$app")
  [ -n "$volume" ] || die "у контейнера rails нет тома /app/storage"
  image=$(docker inspect -f '{{.Image}}' "$pg")
}

# helper СКРИПТ [параметры docker run]. Постоянное имя контейнера служит замком: вторая копия не стартует.
# Ключи приложения идут через stdin, в копию попадают только их отпечатки.
helper() {
  script=$1; shift
  docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$app" |
    grep -E '^(SECRET_KEY_BASE|ACTIVE_RECORD_ENCRYPTION_(PRIMARY_KEY|DETERMINISTIC_KEY|KEY_DERIVATION_SALT))=' | LC_ALL=C sort |
    docker run --rm -i --init --name "jeli-backup-$project" --network "container:$pg" --cpus 1 --memory 512m \
      -e PGHOST=127.0.0.1 -e PGUSER=postgres -e PGDATABASE=chatwoot -e LC_ALL=C -e PGOPTIONS='-c client_min_messages=warning' \
      "$@" --entrypoint timeout "$image" "${MAX_HOURS:-6}h" bash -c "$common
$script" || { code=$?; [ $code != 124 ] || echo "ОШИБКА: не закончил за ${MAX_HOURS:-6} ч (MAX_HOURS)" >&2; return $code; }
}

common=$(cat <<'BASH'
set -euo pipefail
umask 077
die() { echo "ОШИБКА: $*" >&2; exit 1; }
sql() { psql -qAtX -v ON_ERROR_STOP=1 "$@"; }
fingerprints() {
  while IFS= read -r line; do echo "${line%%=*} $(printf %s "$line" | sha256sum | cut -c1-16)"; done
}
# Число строк каждой таблицы.
tables_sql="select format('select %L || E''\\t'' || count(*) from %I.%I', format('%I.%I', schemaname, tablename), schemaname, tablename)
  from pg_tables where schemaname not in ('pg_catalog', 'information_schema') order by schemaname, tablename \\gexec"
# Каждый файл, который помнит база, в формате md5sum.
files_sql="select coalesce(encode(decode(checksum, 'base64'), 'hex'), 'no-checksum') || '  ' ||
  substr(key, 1, 2) || '/' || substr(key, 3, 2) || '/' || key from active_storage_blobs;"
BASH
)
