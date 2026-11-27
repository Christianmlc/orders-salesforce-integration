#!/usr/bin/env bash
# Sends the sample event sequence from the spec to the deployed Apex REST endpoint.
# Usage: scripts/simulate.sh [--batch] <org-alias> [secret]
#   default: one request per event, as in the Orders spec
#   --batch: all sample events in a single request, as batching middleware would send them
#   a wrong secret shows the 401
set -euo pipefail
BATCH=false
if [[ "${1:-}" == "--batch" ]]; then
    BATCH=true
    shift
fi
ORG="${1:?Usage: scripts/simulate.sh [--batch] <org-alias> [secret]}"
SECRET="${2:-orders-takehome-2026}"
cd "$(dirname "$0")/payloads"

errors=$(mktemp)
batch=$(mktemp)
trap 'rm -f "$errors" "$batch"' EXIT

# Signs the exact bytes of a file, posts them and prints the status line and JSON body.
send() {
    local signature response
    signature=$(openssl dgst -sha256 -hmac "$SECRET" < "$1" | awk '{print $NF}')
    # --include adds all response headers, which are filtered out below.
    response=$(sf api request rest /services/apexrest/orders/events \
        --target-org "$ORG" --method POST --include \
        --header "Content-Type: application/json" \
        --header "Orders-Signature: $signature" \
        --body "@$1" 2>"$errors") || true
    if grep -q '^HTTP' <<<"$response"; then
        awk '/^HTTP/ { print } /^[{[]/ { body = 1 } body' <<<"$response"
    else
        cat "$errors" >&2
        exit 1
    fi
}

if $BATCH; then
    separator='['
    for file in *.json; do
        printf '%s' "$separator" >> "$batch"
        cat "$file" >> "$batch"
        separator=','
    done
    printf ']' >> "$batch"
    echo "== batch of all sample events"
    send "$batch"
else
    for file in *.json; do
        echo "== $file"
        send "$file"
    done
fi
