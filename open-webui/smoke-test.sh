#!/bin/bash
set -euo pipefail

WEBUI_URL="${WEBUI_URL:-http://127.0.0.1:3000}"
# Relative to inside the open-webui container
SEARXNG_URL="${SEARXNG_URL:-http://searxng:8080}"

echo "🔍 Running smoke test..."

# 1. Health check with timeout and error handling
echo "✅ Checking Open WebUI health..."
curl -fsS --connect-timeout 5 --max-time 10 -I "$WEBUI_URL" > /dev/null

# 2. SearXNG readiness (optional but recommended)
echo "✅ Checking SearXNG connectivity..."
docker compose exec open-webui \
  curl -fsS --connect-timeout 5 --max-time 10 "$SEARXNG_URL" > /dev/null

# 3. Search test (human-readable)
echo "🔍 Running search test (human-readable)..."
docker compose exec open-webui \
  curl -fsS "$SEARXNG_URL/search?q=llama.cpp&format=json" |
jq -r '
  "results: \(.results | length)",
  (.results[:5][] | "\(.title)\n  \(.url)")
'

# 4. Search test (structured)
echo "📊 Running search test (structured)..."
docker compose exec open-webui \
  curl -fsS "$SEARXNG_URL/search?q=llama.cpp&format=json" |
jq '{
    count: (.results | length),
    engines: [.results[].engine] | unique,
    first_results: [.results[:5][] | {title, url, engine}]
  }'

echo "✅ Smoke test passed!"
exit 0