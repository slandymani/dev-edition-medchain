#!/usr/bin/env bash
# register-doctors.sh — Register 3 doctors via hospital-svc admin API.
#
#   doctor1  → hospital1 backend (admin = account index 3)
#   doctor2  → hospital2 backend (admin = account index 4)
#   doctor3  → hospital2 backend (admin = account index 4)
#
# Run inside validator1 container:
#   docker compose exec validator1 bash /scripts/register-doctors.sh
set -euo pipefail

BACKEND1="${BACKEND1:-http://hospital1:8080}"
BACKEND2="${BACKEND2:-http://hospital2:8080}"
CHAIN_ID="${CHAIN_ID:-medchain-devnet-1}"
MNEMONIC="abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art"

log() { echo "==> $*"; }

source /data/addresses.env

# ── helper: sign an admin URI and call the backend ────────────────────────────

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
    if curl -sf "$BACKEND/health" >/dev/null 2>&1; then
      log "$BACKEND is ready"
      break
    fi
    log "Waiting for $BACKEND... ($i/5)"
    sleep 3
  done
done

# ── doctor1 → hospital1 (admin account 3) ────────────────────────────────────

log "Registering doctor1 (Dr. Alice Smith) at hospital1..."
RESP=$(admin_post "$BACKEND1" 3 "/api/v1/admin/doctors" \
  "{\"doctor_addr\":\"${ADDR_DOCTOR1}\",\"name\":\"Dr. Alice Smith\"}")
log "  tx: $(echo "$RESP" | jq -r '.tx_hash')"
log "  doctor1 registered."

# ── doctor2 → hospital2 (admin account 4) ────────────────────────────────────

log "Registering doctor2 (Dr. Bob Johnson) at hospital2..."
RESP=$(admin_post "$BACKEND2" 4 "/api/v1/admin/doctors" \
  "{\"doctor_addr\":\"${ADDR_DOCTOR2}\",\"name\":\"Dr. Bob Johnson\"}")
log "  tx: $(echo "$RESP" | jq -r '.tx_hash')"
log "  doctor2 registered."
sleep 5

# ── doctor3 → hospital2 (admin account 4) ────────────────────────────────────

log "Registering doctor3 (Dr. Carol White) at hospital2..."
RESP=$(admin_post "$BACKEND2" 4 "/api/v1/admin/doctors" \
  "{\"doctor_addr\":\"${ADDR_DOCTOR3}\",\"name\":\"Dr. Carol White\"}")
log "  tx: $(echo "$RESP" | jq -r '.tx_hash')"
log "  doctor3 registered."
sleep 5

# ── verify ─────────────────────────────────────────────────────────────────────

BINARY="${BINARY:-medchaind}"
NODE="${NODE:-tcp://localhost:26657}"

log ""
log "Doctors at hospital 1:"
"$BINARY" query doctor doctors-by-hospital 1 --node "$NODE" --output json \
  | jq '.doctors[] | {addr, name, hospital_id, active}'

log ""
log "Doctors at hospital 2:"
"$BINARY" query doctor doctors-by-hospital 2 --node "$NODE" --output json \
  | jq '.doctors[] | {addr, name, hospital_id, active}'
