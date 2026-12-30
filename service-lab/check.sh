#!/bin/bash

echo "1. HTTP -> HTTPS"
curl -sI -o /dev/null -w "%{http_code} %{redirect_url}\n" http://app.local.test/

echo "2. Балансировка"
for i in {1..6}; do
  curl -sk https://app.local.test/api/health
  echo
  sleep 1
done

echo "3. Отказ backend1"
docker compose --profile lab1 stop backend1
curl -sk -w " HTTP %{http_code}\n" https://app.local.test/api/health
docker compose --profile lab1 start backend1

echo "4. /admin без пароля"
curl -sk -o /dev/null -w "HTTP %{http_code}\n" https://app.local.test/admin

echo "5. Лимит запросов"
for i in {1..15}; do
  curl -sk -o /dev/null -w "%{http_code} " https://app.local.test/api/health
done
echo

echo "6. Виртуальные хосты"
echo "Первый хост"
curl -sk https://app.local.test/ | head -c 100; echo
echo "Второй хост"
curl -sk https://other.local.test/ | head -c 100; echo
curl -sk -o /dev/null -w "Unknown Host: %{http_code}\n" \
  --resolve unknown.local.test:443:127.0.0.1 https://unknown.local.test/

echo "7. Несуществующая страница"
curl -sk -o /dev/null -w "HTTP %{http_code}\n" https://app.local.test/nonexistent-page
