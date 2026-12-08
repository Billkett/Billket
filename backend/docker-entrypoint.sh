#!/bin/sh
set -e

# Require the protected runtime database connection string.
if [ -z "$DATABASE_URL" ]; then
  echo "[Billket Cloud] ERROR: DATABASE_URL is required."
  exit 1
fi

echo "=========================================================="
echo "  🚀 Billket Cloud Backend Server (Fastify + Prisma)     "
echo "  Environment: ${NODE_ENV:-production}                   "
echo "  Port:        ${PORT:-4000}                             "
echo "=========================================================="

# The database schema is NOT changed here. Migrations run as their own deploy
# step (deploy/deploy-api.sh: `prisma migrate deploy`), and the deploy stops
# if one fails, before this container is started.

echo "[Billket Cloud] Starting server on port ${PORT:-4000}..."
exec node dist/server.js
