#!/usr/bin/env bash
# node-init.sh — Bootstrap a 3-validator MedChain devnet.
# Runs ONCE inside the genesis-init container; writes to /data/{validator1,2,3}.
set -euo pipefail

BINARY="${BINARY:-medchaind}"
CHAIN_ID="${CHAIN_ID:-medchain-devnet-1}"
KEYRING="test"
DATA_DIR="${DATA_DIR:-/data}"

BASE_MNEMONIC="abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art"

# Account index assignments:
#  0  validator1        3  hospital1-admin   6  doctor2    9  patient2
#  1  validator2        4  hospital2-admin   7  doctor3   10  patient3
#  2  validator3        5  doctor1           8  patient1

log() { echo "==> $*"; }

add_key() {
  local home="$1" name="$2" idx="$3"
  echo "$BASE_MNEMONIC" | "$BINARY" keys add "$name" \
    --keyring-backend "$KEYRING" --home "$home" \
    --recover --account "$idx" --output json 2>/dev/null | jq -r '.address'
}

# ── initialise node homes ──────────────────────────────────────────────────────

for i in 1 2 3; do
  home="$DATA_DIR/validator${i}"
  log "Init validator${i} at $home"
  "$BINARY" init "validator${i}" --chain-id "$CHAIN_ID" --home "$home" -o 2>/dev/null
done

V1="$DATA_DIR/validator1"
GENESIS="$V1/config/genesis.json"

# ── derive all keys into validator1's keyring ─────────────────────────────────

log "Deriving keys"
ADDR_VAL1=$(add_key "$V1" validator1       0)
ADDR_VAL2=$(add_key "$V1" validator2       1)
ADDR_VAL3=$(add_key "$V1" validator3       2)
ADDR_HADMIN1=$(add_key "$V1" hospital1-admin 3)
ADDR_HADMIN2=$(add_key "$V1" hospital2-admin 4)
ADDR_DOCTOR1=$(add_key "$V1" doctor1         5)
ADDR_DOCTOR2=$(add_key "$V1" doctor2         6)
ADDR_DOCTOR3=$(add_key "$V1" doctor3         7)
ADDR_PATIENT1=$(add_key "$V1" patient1        8)
ADDR_PATIENT2=$(add_key "$V1" patient2        9)
ADDR_PATIENT3=$(add_key "$V1" patient3       10)

# Each validator needs its own key in its own home (for gentx signing)
add_key "$DATA_DIR/validator2" validator2 1 >/dev/null
add_key "$DATA_DIR/validator3" validator3 2 >/dev/null

# ── genesis accounts ───────────────────────────────────────────────────────────

log "Adding genesis accounts (10 000 STAKE each)"
for ADDR in \
    "$ADDR_VAL1" "$ADDR_VAL2" "$ADDR_VAL3" \
    "$ADDR_HADMIN1" "$ADDR_HADMIN2" \
    "$ADDR_DOCTOR1" "$ADDR_DOCTOR2" "$ADDR_DOCTOR3" \
    "$ADDR_PATIENT1" "$ADDR_PATIENT2" "$ADDR_PATIENT3"; do
  "$BINARY" genesis add-genesis-account "$ADDR" 10000000000stake \
    --keyring-backend "$KEYRING" --home "$V1"
done

# Copy genesis (accounts only, no gentxs yet) to v2, v3 so gentx can validate
cp "$GENESIS" "$DATA_DIR/validator2/config/genesis.json"
cp "$GENESIS" "$DATA_DIR/validator3/config/genesis.json"

# ── gentxs (each validator signs with its own consensus key) ──────────────────

log "Creating gentxs"
"$BINARY" genesis gentx validator1 1000000000stake \
  --keyring-backend "$KEYRING" --home "$V1" \
  --chain-id "$CHAIN_ID" 2>/dev/null

"$BINARY" genesis gentx validator2 1000000000stake \
  --keyring-backend "$KEYRING" --home "$DATA_DIR/validator2" \
  --chain-id "$CHAIN_ID" 2>/dev/null

"$BINARY" genesis gentx validator3 1000000000stake \
  --keyring-backend "$KEYRING" --home "$DATA_DIR/validator3" \
  --chain-id "$CHAIN_ID" 2>/dev/null

cp "$DATA_DIR/validator2/config/gentx/"*.json "$V1/config/gentx/"
cp "$DATA_DIR/validator3/config/gentx/"*.json "$V1/config/gentx/"

log "Collecting gentxs"
"$BINARY" genesis collect-gentxs --home "$V1" 2>/dev/null

# ── patch genesis: fast governance, zero min gas ──────────────────────────────

log "Patching genesis: fast governance (15 s voting period)"
tmp=$(mktemp)
jq '
  .app_state.gov.params.min_deposit                = [{"denom":"stake","amount":"10"}]
  | .app_state.gov.params.max_deposit_period       = "30s"
  | .app_state.gov.params.voting_period            = "15s"
  | .app_state.gov.params.expedited_voting_period  = "10s"
  | .app_state.gov.params.quorum                   = "0.000000000000000001"
  | .app_state.gov.params.threshold                = "0.500000000000000000"
  | .app_state.hospital.next_id                    = "2"
' "$GENESIS" > "$tmp" && mv "$tmp" "$GENESIS"

log "Validating genesis"
"$BINARY" genesis validate "$GENESIS"

# ── distribute final genesis ───────────────────────────────────────────────────

log "Distributing genesis to validator2, validator3"
cp "$GENESIS" "$DATA_DIR/validator2/config/genesis.json"
cp "$GENESIS" "$DATA_DIR/validator3/config/genesis.json"

# Share the full keyring (so scripts can sign from any validator container)
log "Copying shared keyring to validator2, validator3"
cp -r "$V1/keyring-test/." "$DATA_DIR/validator2/keyring-test/"
cp -r "$V1/keyring-test/." "$DATA_DIR/validator3/keyring-test/"

# ── node config: fast blocks, open APIs, zero min gas ─────────────────────────

P2P_PORTS=(26656 26666 26676)
RPC_PORTS=(26657 26667 26677)
REST_PORTS=(1317  1327  1337)
GRPC_PORTS=(9090  9091  9092)

for i in 1 2 3; do
  idx=$((i - 1))
  home="$DATA_DIR/validator${i}"
  p2p="${P2P_PORTS[$idx]}"
  rpc="${RPC_PORTS[$idx]}"
  rest="${REST_PORTS[$idx]}"
  grpc="${GRPC_PORTS[$idx]}"

  sed -i.bak \
    -e 's/^timeout_commit = .*/timeout_commit = "1s"/' \
    -e 's/^timeout_propose = .*/timeout_propose = "1s"/' \
    -e "s|laddr = \"tcp://127.0.0.1:26657\"|laddr = \"tcp://0.0.0.0:${rpc}\"|" \
    -e "s|laddr = \"tcp://0.0.0.0:26656\"|laddr = \"tcp://0.0.0.0:${p2p}\"|" \
    "$home/config/config.toml"

  sed -i.bak \
    -e 's/^enable = false/enable = true/' \
    -e 's/^swagger = false/swagger = true/' \
    -e "s|address = \"tcp://localhost:1317\"|address = \"tcp://0.0.0.0:${rest}\"|" \
    -e "s|address = \"localhost:9090\"|address = \"0.0.0.0:${grpc}\"|" \
    -e 's|minimum-gas-prices = ""|minimum-gas-prices = "0stake"|' \
    "$home/config/app.toml"
done

# ── persistent peers ───────────────────────────────────────────────────────────

log "Configuring persistent peers"
NODE1_ID=$("$BINARY" tendermint show-node-id --home "$DATA_DIR/validator1")
NODE2_ID=$("$BINARY" tendermint show-node-id --home "$DATA_DIR/validator2")
NODE3_ID=$("$BINARY" tendermint show-node-id --home "$DATA_DIR/validator3")

# validator1 ↔ validator2 (26666) + validator3 (26676)
sed -i.bak "s|persistent_peers = \"\"|persistent_peers = \"${NODE2_ID}@validator2:26666,${NODE3_ID}@validator3:26676\"|" \
  "$DATA_DIR/validator1/config/config.toml"

# validator2 ↔ validator1 (26656) + validator3 (26676)
sed -i.bak "s|persistent_peers = \"\"|persistent_peers = \"${NODE1_ID}@validator1:26656,${NODE3_ID}@validator3:26676\"|" \
  "$DATA_DIR/validator2/config/config.toml"

# validator3 ↔ validator1 (26656) + validator2 (26666)
sed -i.bak "s|persistent_peers = \"\"|persistent_peers = \"${NODE1_ID}@validator1:26656,${NODE2_ID}@validator2:26666\"|" \
  "$DATA_DIR/validator3/config/config.toml"

# ── write addresses for demo scripts ──────────────────────────────────────────

cat > "$DATA_DIR/addresses.env" << EOF
ADDR_VAL1=${ADDR_VAL1}
ADDR_VAL2=${ADDR_VAL2}
ADDR_VAL3=${ADDR_VAL3}
ADDR_HADMIN1=${ADDR_HADMIN1}
ADDR_HADMIN2=${ADDR_HADMIN2}
ADDR_DOCTOR1=${ADDR_DOCTOR1}
ADDR_DOCTOR2=${ADDR_DOCTOR2}
ADDR_DOCTOR3=${ADDR_DOCTOR3}
ADDR_PATIENT1=${ADDR_PATIENT1}
ADDR_PATIENT2=${ADDR_PATIENT2}
ADDR_PATIENT3=${ADDR_PATIENT3}
EOF

log ""
log "Devnet initialised. Key summary:"
log "  validator1:       $ADDR_VAL1"
log "  validator2:       $ADDR_VAL2"
log "  validator3:       $ADDR_VAL3"
log "  hospital1-admin:  $ADDR_HADMIN1"
log "  hospital2-admin:  $ADDR_HADMIN2"
log "  doctor1:          $ADDR_DOCTOR1  (hospital 1)"
log "  doctor2:          $ADDR_DOCTOR2  (hospital 2)"
log "  doctor3:          $ADDR_DOCTOR3  (hospital 2)"
log "  patient1:         $ADDR_PATIENT1 (doctor1)"
log "  patient2:         $ADDR_PATIENT2 (doctor2)"
log "  patient3:         $ADDR_PATIENT3 (doctor3)"

touch "$DATA_DIR/.init-done"
log "Genesis init complete."
