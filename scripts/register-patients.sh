#!/usr/bin/env bash
# register-patients.sh — Register 3 patients, confirm their cards, grant full access.
#
#   patient1 → confirmed at hospital1 (admin API), full-access grant to doctor1
#   patient2 → confirmed at hospital2 (admin API), full-access grant to doctor2
#   patient3 → confirmed at hospital2 (admin API), full-access grant to doctor3
#
# Rights bitmask: 7 = CREATE(1) | READ(2) | UPDATE(4).
# Expiry: 10 years = 315 360 000 seconds.
#
# Run inside validator1 container:
#   docker compose exec validator1 bash /scripts/register-patients.sh
set -euo pipefail

BINARY="${BINARY:-medchaind}"
CHAIN_ID="${CHAIN_ID:-medchain-devnet-1}"
HOME_DIR="${HOME_DIR:-/data/validator1}"
KEYRING="test"
NODE="tcp://localhost:26657"
GRANT_EXPIRES=31536000
FULL_RIGHTS=7

BACKEND1="${BACKEND1:-http://hospital1:8080}"
BACKEND2="${BACKEND2:-http://hospital2:8080}"
MNEMONIC="abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art"

log() { echo "==> $*"; }

source /data/addresses.env

tx() {
  local signer="$1"; shift
  "$BINARY" tx "$@" \
    --from "$signer" \
    --keyring-backend "$KEYRING" \
    --home "$HOME_DIR" \
    --chain-id "$CHAIN_ID" \
    --node "$NODE" \
    --gas auto --gas-adjustment 1.5 \
    --yes --output json
}

wait_tx() {
  local txhash="$1"
  log "  Waiting for tx $txhash..."
  for i in $(seq 1 20); do
    RESULT=$("$BINARY" query tx "$txhash" --node "$NODE" --output json 2>/dev/null) || true
    if [ -z "$RESULT" ]; then sleep 2; continue; fi
    log "  [$i] raw result: $(echo "$RESULT" | head -c 300)"
    CODE=$(echo "$RESULT" | jq -r '.code // empty')
    log "  [$i] code=$CODE"
    # proto3 omits zero-value fields: empty CODE means code=0 (success)
    if [ -z "$CODE" ] || [ "$CODE" = "0" ]; then return 0; fi
    log "TX $txhash failed (code $CODE)"
    return 1
  done
  log "Timed out waiting for $txhash"
  return 1
}

admin_post() {
  local backend="$1"
  local account="$2"
  local uri="$3"
  local body="$4"

  eval "$(devctl sign admin \
    --mnemonic "$MNEMONIC" \
    --account  "$account" \
    --uri      "$uri")"

  curl -sf -X POST "${backend}${uri}" \
    -H "Content-Type: application/json" \
    -H "X-Admin-PubKey: ${X_ADMIN_PUBKEY}" \
    -H "X-Admin-Signature: ${X_ADMIN_SIGNATURE}" \
    -d "$body"
}

# ── wait for backends ─────────────────────────────────────────────────────────

for BACKEND in "$BACKEND1" "$BACKEND2"; do
  for i in $(seq 1 5); do
    if curl -sf "$BACKEND/health" >/dev/null 2>&1; then break; fi
    log "Waiting for $BACKEND... ($i/5)"; sleep 3
  done
done

# ── self-register patients on-chain ──────────────────────────────────────────

for PATIENT in patient1 patient2 patient3; do
  log "Self-registering $PATIENT..."
  OUT=$(tx "$PATIENT" patient register)
  wait_tx "$(echo "$OUT" | jq -r '.txhash')"
  log "  $PATIENT registered."
done

# ── confirm patient cards via hospital admin API ──────────────────────────────

log "Confirming patient1 card via hospital1 admin API..."
RESP=$(admin_post "$BACKEND1" 3 "/api/v1/admin/patients/confirm" \
  "{\"patient_addr\":\"${ADDR_PATIENT1}\"}")
log "  tx: $(echo "$RESP" | jq -r '.tx_hash')"

log "Confirming patient2 card via hospital2 admin API..."
RESP=$(admin_post "$BACKEND2" 4 "/api/v1/admin/patients/confirm" \
  "{\"patient_addr\":\"${ADDR_PATIENT2}\"}")
log "  tx: $(echo "$RESP" | jq -r '.tx_hash')"
sleep 4

log "Confirming patient3 card via hospital2 admin API..."
RESP=$(admin_post "$BACKEND2" 4 "/api/v1/admin/patients/confirm" \
  "{\"patient_addr\":\"${ADDR_PATIENT3}\"}")
log "  tx: $(echo "$RESP" | jq -r '.tx_hash')"

# ── grant full access ─────────────────────────────────────────────────────────
# MsgGrantAccess args: [doctor] [scope] [rights] [expires_in_seconds]

log "patient1 → granting full access to doctor1 (scope: hospital:1)..."
OUT=$(tx patient1 access grant \
  "$ADDR_DOCTOR1" "hospital:1" "$FULL_RIGHTS" "$GRANT_EXPIRES")
log "  broadcast: $(echo "$OUT" | head -c 300)"
wait_tx "$(echo "$OUT" | jq -r '.txhash')"

log "patient2 → granting full access to doctor2 (scope: hospital:2)..."
OUT=$(tx patient2 access grant \
  "$ADDR_DOCTOR2" "hospital:2" "$FULL_RIGHTS" "$GRANT_EXPIRES")
log "  broadcast: $(echo "$OUT" | head -c 300)"
wait_tx "$(echo "$OUT" | jq -r '.txhash')"

log "patient3 → granting full access to doctor3 (scope: hospital:2)..."
OUT=$(tx patient3 access grant \
  "$ADDR_DOCTOR3" "hospital:2" "$FULL_RIGHTS" "$GRANT_EXPIRES")
log "  broadcast: $(echo "$OUT" | head -c 300)"
wait_tx "$(echo "$OUT" | jq -r '.txhash')"

# ── verify ─────────────────────────────────────────────────────────────────────

log ""
log "Patient registrations:"
for ADDR in "$ADDR_PATIENT1" "$ADDR_PATIENT2" "$ADDR_PATIENT3"; do
  "$BINARY" query patient patient "$ADDR" --node "$NODE" --output json \
    | jq '.patient | {addr, confirmed, confirming_hospital_id}'
done

log ""
log "Access grants:"
for DOCTOR_ADDR in "$ADDR_DOCTOR1" "$ADDR_DOCTOR2" "$ADDR_DOCTOR3"; do
  "$BINARY" query access list-by-doctor "$DOCTOR_ADDR" --node "$NODE" --output json \
    | jq '.grants[] | {patient, doctor, scope, rights, revoked}'
done
