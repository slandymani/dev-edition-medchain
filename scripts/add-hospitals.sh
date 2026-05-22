#!/usr/bin/env bash
# add-hospitals.sh — Register 2 hospitals via on-chain governance.
#
# Run inside validator1 container:
#   docker compose exec validator1 bash /scripts/add-hospitals.sh
set -euo pipefail

BINARY="${BINARY:-medchaind}"
CHAIN_ID="${CHAIN_ID:-medchain-devnet-1}"
HOME_DIR="${HOME_DIR:-/data/validator1}"
KEYRING="test"
NODE="tcp://localhost:26657"

log() { echo "==> $*"; }

# ── load addresses ────────────────────────────────────────────────────────────

source /data/addresses.env

# ── wait until the chain is producing blocks ──────────────────────────────────

log "Waiting for chain to produce blocks..."
for i in $(seq 1 60); do
  LATEST=$("$BINARY" status --node "$NODE" 2>/dev/null \
    | jq -r '.sync_info.latest_block_height // empty' || true)
  if [ -n "$LATEST" ] && [ "$LATEST" -gt 0 ] 2>/dev/null; then
    log "Chain is live at height $LATEST"
    break
  fi
  sleep 2
done

# ── governance module address ─────────────────────────────────────────────────

GOV_ADDR=$("$BINARY" query auth module-account gov \
  --node "$NODE" --output json 2>/dev/null \
  | jq -r '.account.value.address')
log "Governance address: $GOV_ADDR"

# ── helper: submit a proposal and wait for it to pass ────────────────────────

submit_and_pass() {
  local proposal_file="$1"
  local description="$2"

  log "Submitting proposal: $description"

  TX_OUT=$("$BINARY" tx gov submit-proposal "$proposal_file" \
    --from validator1 \
    --keyring-backend "$KEYRING" \
    --home "$HOME_DIR" \
    --chain-id "$CHAIN_ID" \
    --node "$NODE" \
    --gas auto --gas-adjustment 1.5 \
    --yes --output json)

  TXHASH=$(echo "$TX_OUT" | jq -r '.txhash')
  log "Proposal tx: $TXHASH — waiting for indexing..."
  sleep 6

  PROPOSAL_ID=$("$BINARY" query tx "$TXHASH" \
    --node "$NODE" --output json 2>/dev/null \
    | jq -r '
        [ .events[]
          | select(.type == "submit_proposal")
          | .attributes[]
          | select(.key == "proposal_id")
          | .value
        ] | first // empty')

  if [ -z "$PROPOSAL_ID" ]; then
    log "ERROR: could not parse proposal_id from tx $TXHASH"
    "$BINARY" query tx "$TXHASH" --node "$NODE" --output json | jq .
    exit 1
  fi
  log "Proposal ID: $PROPOSAL_ID"

  # All 3 validators vote yes for decisive majority
  for VOTER in validator1 validator2 validator3; do
    "$BINARY" tx gov vote "$PROPOSAL_ID" yes \
      --from "$VOTER" \
      --keyring-backend "$KEYRING" \
      --home "$HOME_DIR" \
      --chain-id "$CHAIN_ID" \
      --node "$NODE" \
      --gas auto --gas-adjustment 1.5 \
      --yes --output json >/dev/null
    log "  $VOTER voted yes"
  done

  log "Waiting for voting period to end (≈20 s)..."
  sleep 22

  STATUS=$("$BINARY" query gov proposal "$PROPOSAL_ID" \
    --node "$NODE" --output json 2>/dev/null \
    | jq -r '.proposal.status')
  log "Proposal $PROPOSAL_ID status: $STATUS"
  if [ "$STATUS" != "PROPOSAL_STATUS_PASSED" ]; then
    log "ERROR: proposal did not pass. Aborting."
    exit 1
  fi
}

# ── hospital 1: City General Hospital ────────────────────────────────────────

PROP1=$(mktemp /tmp/XXXXXX)
cat > "$PROP1" << EOF
{
  "messages": [
    {
      "@type": "/medchain.hospital.v1.MsgRegisterHospital",
      "authority": "$GOV_ADDR",
      "name":      "City General Hospital",
      "endpoint":  "http://hospital1:8080",
      "admin":     "$ADDR_HADMIN1"
    }
  ],
  "metadata": "",
  "deposit":  "10stake",
  "title":    "Register Hospital 1: City General Hospital",
  "summary":  "Add City General Hospital to the MedChain registry"
}
EOF

submit_and_pass "$PROP1" "Register City General Hospital"

# ── hospital 2: North Medical Center ──────────────────────────────────────────

PROP2=$(mktemp /tmp/XXXXXX)
cat > "$PROP2" << EOF
{
  "messages": [
    {
      "@type": "/medchain.hospital.v1.MsgRegisterHospital",
      "authority": "$GOV_ADDR",
      "name":      "North Medical Center",
      "endpoint":  "http://hospital2:8080",
      "admin":     "$ADDR_HADMIN2"
    }
  ],
  "metadata": "",
  "deposit":  "10stake",
  "title":    "Register Hospital 2: North Medical Center",
  "summary":  "Add North Medical Center to the MedChain registry"
}
EOF

submit_and_pass "$PROP2" "Register North Medical Center"

# ── verify ─────────────────────────────────────────────────────────────────────

log ""
log "Hospitals registered:"
"$BINARY" query hospital list --node "$NODE" --output json | jq '.hospitals[] | {id, name, admin, active}'
