#!/usr/bin/env bash
# Stores the Orders API token in the External Credential (it is never part of the source).
# The mock accepts any non-empty value. Usage: scripts/set-token.sh <org-alias> [token]
set -euo pipefail
ORG="${1:?Usage: scripts/set-token.sh <org-alias> [token]}"
TOKEN="${2:-mock-token}"
body=$(mktemp)
trap 'rm -f "$body"' EXIT
cat > "$body" <<JSON
{"externalCredential":"Orders_API","principalName":"Integration","principalType":"NamedPrincipal",
 "authenticationProtocol":"Custom","credentials":{"Token":{"value":"$TOKEN","encrypted":true}}}
JSON
sf api request rest /services/data/v64.0/named-credentials/credential \
    --target-org "$ORG" --method POST --header "Content-Type: application/json" --body "@$body"
