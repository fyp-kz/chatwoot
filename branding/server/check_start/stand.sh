#!/usr/bin/env bash
# То же, что «stand N url» и «stand N rails КОД», но для стенда из check_business/stand: signup.sh и start.sh берут путь из JELI_STAND.
case "$2" in
  url) echo "$FRONTEND_URL" ;;
  rails) docker compose exec -T rails bundle exec rails runner - <<<"$3" ;;
esac
