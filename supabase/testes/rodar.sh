#!/usr/bin/env bash
# KWMT · roda as migrations novas e os testes num Postgres LOCAL (nunca no Supabase).
# Uso: supabase/testes/rodar.sh [pasta-do-socket] [porta]
set -euo pipefail
shopt -s nullglob
SOCK="${1:-/var/lib/postgresql/kwmt-novo}"; PORT="${2:-5444}"
DIR="$(cd "$(dirname "$0")" && pwd)"; MIG="$DIR/../migrations"
P=(psql -h "$SOCK" -p "$PORT" -U postgres -X -q -v ON_ERROR_STOP=1)
"${P[@]}" -d postgres -c "set client_min_messages = warning" -c "drop database if exists kwmt_teste" -c "create database kwmt_teste"
"${P[@]}" -d kwmt_teste -f "$DIR/00_supabase_simulado.sql" >/dev/null
for f in "$MIG"/0*.sql; do
  echo "== migration $(basename "$f")"
  if ! out="$("${P[@]}" -d kwmt_teste -f "$f" 2>&1)"; then printf '%s\n' "$out" | grep -v NOTICE; echo "FALHOU: $(basename "$f")"; exit 1; fi
done
# Aplicar duas vezes não pode quebrar nem duplicar nada.
for f in "$MIG"/0*.sql; do "${P[@]}" -d kwmt_teste -f "$f" >/dev/null 2>&1 || { echo "FALHOU: $(basename "$f") não pode ser aplicada duas vezes"; exit 1; }; done
echo "== migrations aplicadas duas vezes sem erro"
falhas=0
for t in "$DIR"/t*.sql; do
  echo "== teste $(basename "$t")"
  # Cada arquivo de teste roda numa transação desfeita no fim (begin ... rollback).
  out="$("${P[@]}" -d kwmt_teste -f "$t" 2>&1)" || true
  printf '%s\n' "$out" | sed -n 's/.*NOTICE:  /   /p'
  if printf '%s\n' "$out" | grep -q 'ERROR'; then printf '%s\n' "$out" | grep 'ERROR'; echo "!! $(basename "$t") FALHOU"; falhas=1; fi
done
# Por último, a concorrência (grava dados de verdade no banco de teste, por isso vem depois).
for c in "$DIR"/c*.sh; do
  echo "== teste $(basename "$c")"
  bash "$c" "$SOCK" "$PORT" || { echo "!! $(basename "$c") FALHOU"; falhas=1; }
done
[ "$falhas" = 0 ] && echo "== TODOS OS TESTES PASSARAM" || { echo "== HÁ TESTES FALHANDO"; exit 1; }
