#!/bin/sh
# Копия Jeli: файлы, база, затем файлы, которых база уже ждёт, а в архиве ещё нет. Порядок включения и восстановления: README.md
set -eu
[ $# -ge 2 ] || { echo "backup.sh ПРОЕКТ ПАПКА [сколько копий хранить, 7]" >&2; exit 2; }
project=$1 dir=$2 keep=${3:-7}
. "$(dirname "$0")/lib.sh"
case $keep in ''|0*|*[!0-9]*) die "неверное число копий: $keep" ;; esac
find_stack
umask 077
mkdir -p "$dir/$project" && [ -w "$dir/$project" ] || die "нет прав на $dir/$project. Запустите от root"
dir=$(cd "$dir/$project" && pwd)

helper "$(cat <<'BASH'
[[ $MIN_FREE_GB$MISSING_OK =~ ^[0-9]+$ ]] || die "MIN_FREE_GB и MISSING_OK: целые числа"
cd /out
rm -rf .partial-*   # остаток прерванной копии, замок уже наш
need=$(( $(sql -c 'select pg_database_size(current_database())') + $(du -sb /s | cut -f1) + MIN_FREE_GB * 1073741824 ))
free=$(df -B1 --output=avail . | tail -n 1)
(( free >= need )) || die "мало места: нужно $((need / 1048576)) МБ, свободно $((free / 1048576)) МБ. Копия не сделана"

name=$(date -u +%Y%m%d-%H%M%S)
[ ! -e "$name" ] || die "копия $name уже есть"
mkdir ".partial-$name"
chown --reference=. ".partial-$name"   # внутри контейнера всегда root, а копия принадлежит хозяину папки
cd ".partial-$name"
fingerprints > keys.txt

# Файлы, которые кто-то удалит, пока идёт копия, нужны базе ниже: сохраняем их заранее.
# Код 1 у tar значит «файл изменился при чтении»: дальше каждый файл проверяется в самом архиве.
tar -C /s --numeric-owner --warning=no-file-changed --warning=no-file-removed -cf files.tar . || [ $? = 1 ]

# База и числа для сверки берутся из одного снимка: запись в это время не мешает.
sql <<SQL
begin isolation level repeatable read read only;
select pg_export_snapshot() as snap \gset
\setenv SNAP :snap
\! pg_dump -Fc --lock-wait-timeout=60s --snapshot="\$SNAP" -f db.dump && touch dumped
\o tables.tsv
$tables_sql
\o files.md5
$files_sql
SQL
[ -e dumped ] || die "pg_dump не закончил"
rm dumped
pg_restore -l db.dump > /dev/null
[ -s tables.tsv ] || die "в базе нет таблиц"
sort -o files.md5 files.md5

# ponytail: один процесс на файл, около 2 мс. При сотнях тысяч файлов перейти на копию с жёсткими ссылками.
check() {
  tar -xf files.tar --to-command='h=$(md5sum); echo "${h%% *}  ${TAR_FILENAME#./}"' | sort > have
  comm -23 files.md5 have > files.missing
}
check
# Добираем файлы, появившиеся до снимка базы. Второй заход: Rails пишет файл сразу после строки.
for pause in 0 5; do
  [ -s files.missing ] || break
  sleep $pause
  (cd /s && md5sum -c - 2> /dev/null || true) < files.missing | sed -n 's/: OK$//p' > late
  tar -C /s --numeric-owner -rf files.tar -T late
  check
done
# Созданное и удалённое за время копии не считается потерей: этих строк в живой базе уже нет.
lost=$(sql -c "$files_sql" | sort | comm -12 files.missing - | wc -l)
total=$(wc -l < files.md5)
rm -f have late files.md5
sha256sum db.dump files.tar tables.tsv files.missing keys.txt > SHA256SUMS
chown -R --reference=.. .
sync
cd ..
# Копия без части файлов видна по имени: так её отличают и удаление старых ниже, и проверка свежести из README.
whole=$name
(( lost <= MISSING_OK )) || name=$name-incomplete
mv ".partial-$whole" "$name"
sync
echo "Копия $name: таблиц $(wc -l < "$name/tables.tsv"), файлов $total, $(du -sm "$name" | cut -f1) МБ, $SECONDS с"

# Старые копии удаляются и при тревоге, иначе они заполнят диск. Последняя целая остаётся сверх счёта: пропавший файл может быть только в ней.
whole=$(ls | grep -E '^[0-9]{8}-[0-9]{6}$' | tail -n 1 || true)
# Копию с другим именем человек отложил сам: её не трогаем.
ls | grep -E '^[0-9]{8}-[0-9]{6}(-incomplete)?$' | sort -r | tail -n "+$((KEEP + 1))" | while read -r old; do
  [ "$old" != "$whole" ] || continue
  mv "$old" ".partial-$old"
  rm -rf ".partial-$old"
done
if (( lost > MISSING_OK )); then
  echo "ВНИМАНИЕ: у $lost файлов нет целого оригинала на сервере. Список: $name/files.missing. Последняя целая копия: ${whole:-нет}" >&2
  exit 3
fi
BASH
)" -v "$volume:/s:ro" -v "$dir:/out" -e "KEEP=$keep" -e "MIN_FREE_GB=${MIN_FREE_GB:-2}" -e "MISSING_OK=${MISSING_OK:-0}"
