#!/bin/sh
# Восстановление Jeli в пустой проект. Сначала README.md: копия рядом с живым Jeli уводит Telegram.
set -eu
[ $# -ge 2 ] || { echo "restore.sh ПРОЕКТ КОПИЯ [--force | --verify]" >&2; exit 2; }
project=$1 copy=$2 mode=${3:-}
. "$(dirname "$0")/lib.sh"
case $mode in ''|--force|--verify) ;; *) die "неизвестный режим: $mode" ;; esac
ls "$copy" > /dev/null 2>&1 || die "папки $copy нет или нет прав её читать. Запустите от root"
[ -f "$copy/SHA256SUMS" ] || die "$copy не похожа на законченную копию: нет SHA256SUMS"
copy=$(cd "$copy" && pwd)
find_stack
if [ "$mode" = --verify ]; then
  access=:ro
else
  access=
  redis=${REDIS_CONTAINER:-$(running redis)}
  [ -z "$(docker ps -q --filter "volume=$volume")" ] || die "приложение работает. Сначала остановите rails и sidekiq"
  redis() { docker exec "$redis" sh -c 'REDISCLI_AUTH=$REDIS_PASSWORD redis-cli -e "$@"' - "$@" > /dev/null; }
  redis ping || die "redis не отвечает"
fi

helper "$(cat <<'BASH'
cd /in
sha256sum -c --quiet SHA256SUMS || die "копия повреждена. Ничего не изменено"
fingerprints > /tmp/keys
if [ "$OTHER_KEYS" != 1 ] && ! diff keys.txt /tmp/keys > /tmp/keys.diff; then
  die "ключи этого проекта не те, что были у копии: $(sed -n 's/^[<>] \([A-Z_]*\).*/\1/p' /tmp/keys.diff | sort -u | xargs). Ничего не изменено"
fi

verify() {
  bad=0
  sql -d "$1" <<< "$tables_sql" | sort > /tmp/tables || return 1
  sort tables.tsv | diff - /tmp/tables > /tmp/tables.diff || bad=1
  sql -d "$1" -c "$files_sql" | sort > /tmp/files || return 1
  (cd /s && md5sum -c /tmp/files 2> /dev/null || true) | sed -n 's/: OK$//p' | sort > /tmp/ok
  cut -d' ' -f3- /tmp/files | sort | comm -23 - /tmp/ok > /tmp/bad
  cut -d' ' -f3- files.missing | sort | comm -23 /tmp/bad - > /tmp/lost
  [ ! -s /tmp/lost ] || bad=1
  echo "Таблиц $(wc -l < /tmp/tables), строк $(awk -F'\t' '{n += $2} END {print n}' /tmp/tables), расхождений $(grep -c '^>' /tmp/tables.diff || true)"
  echo "Файлов $(wc -l < /tmp/files), пропало или испорчено $(wc -l < /tmp/lost), не было уже в копии $(comm -12 /tmp/bad <(cut -d' ' -f3- files.missing | sort) | wc -l)"
  head -n 20 /tmp/tables.diff /tmp/lost | grep '^[<>a-z0-9]' >&2 || true
  return $bad
}

if [ "$MODE" = --verify ]; then
  verify chatwoot || die "копия и проект различаются"
  exit
fi

count="select count(*) from pg_tables where schemaname not in ('pg_catalog', 'information_schema')"
tables=$(sql -c "$count")
if [ "$MODE" != --force ]; then
  [ "$tables" = 0 ] || die "база не пустая (таблиц: $tables). Ничего не изменено"
  [ -z "$(find /s -type f -print -quit)" ] || die "в томе уже есть файлы. Ничего не изменено"
fi

# Под настоящим именем база появляется только целой и сверенной.
sql -d postgres -c 'drop database if exists chatwoot_restoring' -c 'create database chatwoot_restoring template template0'
pg_restore --exit-on-error -d chatwoot_restoring db.dump
tar -C /s --numeric-owner -xf files.tar
verify chatwoot_restoring || die "сверка не сошлась. Прежняя база не тронута"
old=chatwoot_before_$(date -u +%Y%m%d_%H%M%S)
sql -d postgres <<SQL
begin;
alter database chatwoot rename to $old;
alter database chatwoot_restoring rename to chatwoot;
commit;
SQL
if [ "$tables" = 0 ]; then sql -d postgres -c "drop database $old"; else echo "Прежняя база сохранена: $old"; fi
echo "Восстановлено за $SECONDS с"
BASH
)" -v "$volume:/s$access" -v "$copy:/in:ro" -e "MODE=$mode" -e "OTHER_KEYS=${OTHER_KEYS:-0}"

# Задачи и метки прежней базы относятся к чужим номерам, а метка первой установки открыла бы
# всем создание администратора. Прежнее содержимое redis остаётся в его базе 15.
[ "$mode" = --verify ] || { redis -n 15 flushdb && redis swapdb 0 15; } || die "база восстановлена, redis не очищен. Не запускайте приложение"
