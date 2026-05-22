#!/usr/bin/env bash
# svc-entrypoint.sh — Import admin key into hospital-svc keyring, then start hospitald.
# Runs inside hospital1 / hospital2 containers.
set -euo pipefail

KEYRING_DIR="${HOSPITAL_KEYRING_DIR:-/data/keyring}"
KEYRING_BACKEND="${HOSPITAL_KEYRING_BACKEND:-test}"
KEY_NAME="${HOSPITAL_KEYRING_KEY_NAME:-hospital-admin}"
MNEMONIC="${DEVCTL_MNEMONIC:?DEVCTL_MNEMONIC is required}"
ACCOUNT="${DEVCTL_ACCOUNT:-0}"

echo "==> Importing admin key (account $ACCOUNT) into keyring at $KEYRING_DIR..."
echo "$MNEMONIC" | devctl key import \
  --backend "$KEYRING_BACKEND" \
  --dir    "$KEYRING_DIR" \
  --name   "$KEY_NAME" \
  --account "$ACCOUNT" || echo "==> Key already exists, skipping import."

echo "==> Importing doctor keys..."
for DACCOUNT in $(echo "${DEVCTL_DOCTOR_ACCOUNTS:-}" | tr ',' ' '); do
  [ -z "$DACCOUNT" ] && continue
  echo "$MNEMONIC" | devctl key import \
    --backend "$KEYRING_BACKEND" \
    --dir    "$KEYRING_DIR" \
    --name   "doctor-${DACCOUNT}" \
    --account "$DACCOUNT" || echo "==> doctor-${DACCOUNT} key already exists, skipping."
done

echo "==> Running database migrations..."
hospitalctl migrate up

echo "==> Starting hospitald..."
exec hospitald "$@"
