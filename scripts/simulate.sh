#!/usr/bin/env bash
# Sends the sample event sequence from the spec to the deployed Apex REST endpoint.
# Usage: scripts/simulate.sh <org-alias> [secret]   (pass a wrong secret to see a 401)
set -euo pipefail
ORG="${1:?Usage: scripts/simulate.sh <org-alias> [secret]}"
SECRET="${2:-orders-takehome-2026}"
cd "$(dirname "$0")/payloads"

errors=$(mktemp)
trap 'rm -f "$errors"' EXIT

for file in *.json; do
    signature=$(openssl dgst -sha256 -hmac "$SECRET" < "$file" | awk '{print $NF}')
    echo "== $file"
    # --include adds all response headers; keep only the status line and the JSON body.
    response=$(sf api request rest /services/apexrest/orders/events \
        --target-org "$ORG" --method POST --include \
        --header "Content-Type: application/json" \
        --header "Orders-Signature: $signature" \
        --body "@$file" 2>"$errors") || true
    if grep -q '^HTTP' <<<"$response"; then
        awk '/^HTTP/ { print } /^[{[]/ { body = 1 } body' <<<"$response"
    else
        cat "$errors" >&2
        exit 1
    fi
done
