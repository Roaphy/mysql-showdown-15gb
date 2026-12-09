#!/usr/bin/env bash
# Create the schema, load the seed data and build the generator.
#
#   MYSQL="mysql -u root -p" ./scripts/setup.sh
set -euo pipefail
cd "$(dirname "$0")/.."

MYSQL=${MYSQL:-mysql -u root}

echo "==> schema"
$MYSQL < sql/01-schema.sql

echo "==> seed (about 2.5 million rows, takes a few minutes)"
time $MYSQL < sql/02-seed.sql

echo "==> build"
go build -o dbstress ./cmd/dbstress
echo "==> done: ./dbstress -scenario list"
