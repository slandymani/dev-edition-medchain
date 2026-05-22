#!/usr/bin/env bash
# demo-document.sh — End-to-end document demo via hospital-svc backends.
#
# Flow:
#   1. Doctor1 uploads patient1's lab report to hospital1 (ADR-036 signed).
#   2. Query the on-chain document record directly.
#   3. Doctor1 retrieves the document from hospital1 (access-checked on-chain).
#   4. Repeat steps 1-3 for patient2/doctor2 via hospital2.
#   5. Verify doctor2 is denied access to patient1's document (403).
#
# Run inside validator1 container:
#   docker compose exec validator1 bash /scripts/demo-document.sh
set -euo pipefail

BACKEND1="${BACKEND1:-http://hospital1:8080}"
BACKEND2="${BACKEND2:-http://hospital2:8080}"
BINARY="${BINARY:-medchaind}"
NODE="${NODE:-tcp://localhost:26657}"
CHAIN_ID="${CHAIN_ID:-medchain-devnet-1}"
MNEMONIC="abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art"

log()  { echo ""; echo "══════════════════════════════════════════════════"; echo "  $*"; echo "══════════════════════════════════════════════════"; }
step() { echo "  ▶ $*"; }
ok()   { echo "  ✔ $*"; }

source /data/addresses.env

# ── wait for backends ─────────────────────────────────────────────────────────

log "Waiting for hospital backends..."
for BACKEND in "$BACKEND1" "$BACKEND2"; do
  for i in $(seq 1 5); do
    if curl -sf "$BACKEND/health" >/dev/null 2>&1; then
      ok "$BACKEND is ready"; break
    fi
    step "Waiting for $BACKEND... ($i/5)"; sleep 3
  done
done

# ── helper: get current sequence from backend then sign + call ────────────────

doctor_post() {
  local backend="$1"
  local account="$2"
  local doctor_addr="$3"
  local operation="$4"
  local patient_addr="$5"
  local scope="$6"       # used as document_id field in payload
  local content="$7"

  # Fetch next sequence for this doctor from the backend.
  SEQ=$(curl -sf "${backend}/api/v1/doctor/${doctor_addr}/sequence" | jq -r '.next_sequence // 1')

  eval "$(devctl sign doctor \
    --mnemonic     "$MNEMONIC" \
    --account      "$account" \
    --chain-id     "$CHAIN_ID" \
    --seq          "$SEQ" \
    --op           "$operation" \
    --patient      "$patient_addr" \
    --document-id  "$scope")"

  curl -sf -X POST "${backend}/api/v1/documents" \
    -H "Content-Type: text/plain" \
    -H "X-PubKey: ${X_PUBKEY}" \
    -H "X-Signature: ${X_SIGNATURE}" \
    -H "X-Sequence: ${X_SEQUENCE}" \
    -d "$PAYLOAD" \
    --data-binary "@-" <<< "$content"
}

doctor_get() {
  local backend="$1"
  local account="$2"
  local doctor_addr="$3"
  local document_id="$4"
  local outfile="$5"

  SEQ=$(curl -sf "${backend}/api/v1/doctor/${doctor_addr}/sequence" | jq -r '.next_sequence // 1')

  eval "$(devctl sign doctor \
    --mnemonic    "$MNEMONIC" \
    --account     "$account" \
    --chain-id    "$CHAIN_ID" \
    --seq         "$SEQ" \
    --op          "READ_DOCUMENT" \
    --document-id "$document_id")"

  curl -sf -o "$outfile" -w "%{http_code}" \
    -X GET "${backend}/api/v1/documents/${document_id}" \
    -H "X-PubKey: ${X_PUBKEY}" \
    -H "X-Signature: ${X_SIGNATURE}" \
    -H "X-Sequence: ${X_SEQUENCE}" \
    -H "X-Payload: ${PAYLOAD}" \
    -H "Content-Type: application/json"
}

# ════════════════════════════════════════════════════════════════════════════════
# DEMO 1 — hospital1, patient1 ↔ doctor1 (account index 5)
# ════════════════════════════════════════════════════════════════════════════════

log "DEMO 1: Upload patient1 lab report to hospital1"

LAB_REPORT=$(cat <<'REPORT'
LAB REPORT — patient1
---------------------
Date:    2026-05-06
Patient: patient1
Doctor:  Dr. Alice Smith (doctor1)

Findings:
  Haemoglobin:  14.2 g/dL   [normal: 13.0-17.0]
  Glucose:      5.1  mmol/L  [normal: 3.9-6.1]
  Creatinine:   82   µmol/L  [normal: 64-104]

Interpretation: All values within normal range.
REPORT
)

EXPECTED_HASH=$(echo "$LAB_REPORT" | sha256sum | awk '{print $1}')
step "Document SHA-256: $EXPECTED_HASH"

step "Uploading to $BACKEND1 as doctor1..."
SEQ1=$(curl -sf "${BACKEND1}/api/v1/doctor/${ADDR_DOCTOR1}/sequence" | jq -r '.next_sequence // 1')

eval "$(devctl sign doctor \
  --mnemonic    "$MNEMONIC" \
  --account     5 \
  --chain-id    "$CHAIN_ID" \
  --seq         "$SEQ1" \
  --op          CREATE_DOCUMENT \
  --patient     "$ADDR_PATIENT1" \
  --document-id "hospital:1")"

UPLOAD_RESP=$(echo "$LAB_REPORT" | curl -sf -X POST "${BACKEND1}/api/v1/documents" \
  -H "Content-Type: text/plain" \
  -H "X-PubKey: ${X_PUBKEY}" \
  -H "X-Signature: ${X_SIGNATURE}" \
  -H "X-Sequence: ${X_SEQUENCE}" \
  -H "X-Payload: ${PAYLOAD}" \
  -H "X-Hospital-ID: hospital1" \
  --data-binary @-)

DOCUMENT_ID=$(echo "$UPLOAD_RESP" | jq -r '.document_id')
CHAIN_DOC_ID=$(echo "$UPLOAD_RESP" | jq -r '.chain_document_id')
ANCHORED_HASH=$(echo "$UPLOAD_RESP" | jq -r '.hash')
TX_HASH=$(echo "$UPLOAD_RESP" | jq -r '.tx_hash')

ok "Uploaded — document_id: $DOCUMENT_ID"
ok "Chain document id:       $CHAIN_DOC_ID"
ok "Anchored hash:          $ANCHORED_HASH"
ok "Chain tx:               $TX_HASH"

# Query on-chain
step "Querying document on-chain..."
"$BINARY" query document get "$CHAIN_DOC_ID" --node "$NODE" --output json \
  | jq '.document | {document_id, version, hash, author, hospital_id, patient, scope}'

# Retrieve as doctor1
step "Retrieving document from $BACKEND1 as doctor1..."
RETRIEVED=$(mktemp /tmp/XXXXXX)
SEQ2=$(curl -sf "${BACKEND1}/api/v1/doctor/${ADDR_DOCTOR1}/sequence" | jq -r '.next_sequence // 1')

eval "$(devctl sign doctor \
  --mnemonic    "$MNEMONIC" \
  --account     5 \
  --chain-id    "$CHAIN_ID" \
  --seq         "$SEQ2" \
  --op          READ_DOCUMENT \
  --document-id "$DOCUMENT_ID")"

HTTP_CODE=$(curl -sf -o "$RETRIEVED" -w "%{http_code}" \
  -X GET "${BACKEND1}/api/v1/documents/${DOCUMENT_ID}" \
  -H "X-PubKey: ${X_PUBKEY}" \
  -H "X-Signature: ${X_SIGNATURE}" \
  -H "X-Sequence: ${X_SEQUENCE}" \
  -H "X-Payload: ${PAYLOAD}" \
  -H "Content-Type: application/json")

if [ "$HTTP_CODE" != "200" ]; then
  echo "ERROR: retrieval returned HTTP $HTTP_CODE"; exit 1
fi
ok "Document retrieved (HTTP $HTTP_CODE)"

RETRIEVED_HASH=$(sha256sum "$RETRIEVED" | awk '{print $1}')
if [ "$RETRIEVED_HASH" != "$EXPECTED_HASH" ]; then
  echo "ERROR: retrieved content hash mismatch"
  echo "  expected: $EXPECTED_HASH"
  echo "  got:      $RETRIEVED_HASH"
  exit 1
fi
ok "Content integrity verified — hashes match."

echo ""
echo "  Document content preview:"
head -6 "$RETRIEVED" | sed 's/^/    /'

# ════════════════════════════════════════════════════════════════════════════════
# DEMO 2 — hospital2, patient2 ↔ doctor2 (account index 6)
# ════════════════════════════════════════════════════════════════════════════════

log "DEMO 2: Upload patient2 discharge summary to hospital2"

DISCHARGE=$(cat <<'REPORT'
DISCHARGE SUMMARY — patient2
-----------------------------
Date:      2026-05-06
Patient:   patient2
Doctor:    Dr. Bob Johnson (doctor2)
Hospital:  North Medical Center (hospital 2)

Diagnosis:    Acute bronchitis (J20.9)
Treatment:    Amoxicillin 500mg × 7 days, rest
Follow-up:    In 2 weeks
Cleared for:  Return to work
REPORT
)

EXPECTED_HASH2=$(echo "$DISCHARGE" | sha256sum | awk '{print $1}')

SEQ3=$(curl -sf "${BACKEND2}/api/v1/doctor/${ADDR_DOCTOR2}/sequence" | jq -r '.next_sequence // 1')
eval "$(devctl sign doctor \
  --mnemonic    "$MNEMONIC" \
  --account     6 \
  --chain-id    "$CHAIN_ID" \
  --seq         "$SEQ3" \
  --op          CREATE_DOCUMENT \
  --patient     "$ADDR_PATIENT2" \
  --document-id "hospital:2")"

UPLOAD_RESP2=$(echo "$DISCHARGE" | curl -sf -X POST "${BACKEND2}/api/v1/documents" \
  -H "Content-Type: text/plain" \
  -H "X-PubKey: ${X_PUBKEY}" \
  -H "X-Signature: ${X_SIGNATURE}" \
  -H "X-Sequence: ${X_SEQUENCE}" \
  -H "X-Payload: ${PAYLOAD}" \
  -H "X-Hospital-ID: hospital2" \
  --data-binary @-)

DOCUMENT_ID2=$(echo "$UPLOAD_RESP2" | jq -r '.document_id')
CHAIN_DOC_ID2=$(echo "$UPLOAD_RESP2" | jq -r '.chain_document_id')
ANCHORED_HASH2=$(echo "$UPLOAD_RESP2" | jq -r '.hash')

ok "Uploaded — document_id: $DOCUMENT_ID2"
ok "Chain document id:       $CHAIN_DOC_ID2"
ok "Anchored hash:          $ANCHORED_HASH2"

step "Querying document on-chain..."
"$BINARY" query document get "$CHAIN_DOC_ID2" --node "$NODE" --output json \
  | jq '.document | {document_id, version, hash, author, hospital_id, patient, scope}'

step "Retrieving document from $BACKEND2 as doctor2..."
RETRIEVED2=$(mktemp /tmp/XXXXXX)
SEQ4=$(curl -sf "${BACKEND2}/api/v1/doctor/${ADDR_DOCTOR2}/sequence" | jq -r '.next_sequence // 1')

eval "$(devctl sign doctor \
  --mnemonic    "$MNEMONIC" \
  --account     6 \
  --chain-id    "$CHAIN_ID" \
  --seq         "$SEQ4" \
  --op          READ_DOCUMENT \
  --document-id "$DOCUMENT_ID2")"

HTTP_CODE2=$(curl -sf -o "$RETRIEVED2" -w "%{http_code}" \
  -X GET "${BACKEND2}/api/v1/documents/${DOCUMENT_ID2}" \
  -H "X-PubKey: ${X_PUBKEY}" \
  -H "X-Signature: ${X_SIGNATURE}" \
  -H "X-Sequence: ${X_SEQUENCE}" \
  -H "X-Payload: ${PAYLOAD}" \
  -H "Content-Type: application/json")

if [ "$HTTP_CODE2" != "200" ]; then
  echo "ERROR: retrieval returned HTTP $HTTP_CODE2"; exit 1
fi
ok "Document retrieved (HTTP $HTTP_CODE2)"

RETRIEVED_HASH2=$(sha256sum "$RETRIEVED2" | awk '{print $1}')
if [ "$RETRIEVED_HASH2" != "$EXPECTED_HASH2" ]; then
  echo "ERROR: retrieved content hash mismatch"; exit 1
fi
ok "Content integrity verified."

# ════════════════════════════════════════════════════════════════════════════════
# ACCESS DENIAL CHECK: doctor2 must NOT read patient1's document
# ════════════════════════════════════════════════════════════════════════════════

log "ACCESS CONTROL CHECK: doctor2 must NOT read patient1's document"

SEQ5=$(curl -sf "${BACKEND1}/api/v1/doctor/${ADDR_DOCTOR2}/sequence" | jq -r '.next_sequence // 1')
eval "$(devctl sign doctor \
  --mnemonic    "$MNEMONIC" \
  --account     6 \
  --chain-id    "$CHAIN_ID" \
  --seq         "$SEQ5" \
  --op          READ_DOCUMENT \
  --document-id "$DOCUMENT_ID")"

HTTP_DENY=$(curl -s -o /dev/null -w "%{http_code}" \
  -X GET "${BACKEND1}/api/v1/documents/${DOCUMENT_ID}" \
  -H "X-PubKey: ${X_PUBKEY}" \
  -H "X-Signature: ${X_SIGNATURE}" \
  -H "X-Sequence: ${X_SEQUENCE}" \
  -H "X-Payload: ${PAYLOAD}" \
  -H "Content-Type: application/json")

if [ "$HTTP_DENY" = "403" ]; then
  ok "Correctly denied (HTTP 403) — doctor2 has no grant from patient1."
else
  echo "ERROR: expected 403, got $HTTP_DENY"; exit 1
fi

# ════════════════════════════════════════════════════════════════════════════════

log "DEMO COMPLETE"
echo ""
echo "  Summary"
echo "  -------"
echo "  patient1 doc (hospital1): $DOCUMENT_ID  (chain: $CHAIN_DOC_ID)"
echo "  patient2 doc (hospital2): $DOCUMENT_ID2  (chain: $CHAIN_DOC_ID2)"
echo ""
echo "  All documents integrity-verified. Access control confirmed."
