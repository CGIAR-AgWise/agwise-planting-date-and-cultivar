#!/usr/bin/env bash
# Runs one usecase: mounts the blob cache, runs the pipeline, uploads the
# results to <OUTPUT_CONTAINER>/<ISO3>/<crop>/<use_case_name>/<RUN_MONTH>/.
#
# Environment:
#   BLOB_NAME           storage account of the cache; unset = no mounts, no upload
#   BLOB_STRING         connection string (key auth); unset = managed identity
#   BLOB_MSI_CLIENT_ID  user-assigned identity to use with managed identity (optional)
#   BLOB_CONTAINER      cache container (default agwise-cache)
#   BLOB_PREFIX         folder holding Processed/ and Landing/ (default agwise-cache)
#   OUTPUT_ACCOUNT      results account (default BLOB_NAME)
#   OUTPUT_CONTAINER    results container; unset = no upload
#   RUN_MONTH           YYYY-MM results folder (default: current UTC month)
#   CDSAPI_KEY          Copernicus key, read by cdsapi (CDSAPI_URL is set in the image)
#   CDS_KEYVAULT        Key Vault to read the key from when CDSAPI_KEY is unset
#                       (secret CDS_SECRET_NAME, default cds-api-key), with the
#                       managed identity BLOB_MSI_CLIENT_ID
#
# FUSE needs: --cap-add SYS_ADMIN --security-opt apparmor:unconfined --device /dev/fuse
set -euo pipefail

CONFIG="${1:?usage: docker-entrypoint.sh <usecase config>}"
BLOB_CONTAINER="${BLOB_CONTAINER:-agwise-cache}"
BLOB_PREFIX="${BLOB_PREFIX:-agwise-cache}"
OUTPUT_ACCOUNT="${OUTPUT_ACCOUNT:-${BLOB_NAME:-}}"
RUN_MONTH="${RUN_MONTH:-$(date -u +%Y-%m)}"
LOG_DIR=/tmp/run_logs
mkdir -p "$LOG_DIR" /var/log
exec > >(tee -a "$LOG_DIR/run.log") 2>&1

# Auth: key if a connection string is given, else managed identity
BLOB_AUTH=""
if [ -n "${BLOB_NAME:-}" ] && [ -n "${BLOB_STRING:-}" ]; then
  ACCOUNT_KEY=$(echo "$BLOB_STRING" | grep -oE "AccountKey=[^;]+" | cut -d= -f2-)
  BLOB_AUTH="key"
elif [ -n "${BLOB_NAME:-}" ]; then
  BLOB_AUTH="msi"
fi

# mount_blob <account> <container> <subdirectory or ""> <mount point> <label>
mount_blob() {
  local account="$1" container="$2" subdir="$3" mount_point="$4" label="$5"
  mkdir -p "$mount_point" "/mnt/fuse_cache_$label"
  {
    cat <<EOF
logging:
  type: base
  level: log_warning
  file-path: /var/log/blobfuse2_${label}.log
components: [libfuse, file_cache, attr_cache, azstorage]
file_cache:
  path: /mnt/fuse_cache_$label
  timeout-sec: 120
azstorage:
  type: block
  account-name: $account
  container: $container
EOF
    if [ -n "$subdir" ]; then echo "  subdirectory: $subdir"; fi
    if [ "$BLOB_AUTH" = "key" ]; then
      echo "  mode: key"
      echo "  account-key: $ACCOUNT_KEY"
    else
      echo "  mode: msi"
      if [ -n "${BLOB_MSI_CLIENT_ID:-}" ]; then echo "  appid: $BLOB_MSI_CLIENT_ID"; fi
    fi
  } > "/tmp/bf2_${label}.yaml"
  blobfuse2 mount "$mount_point" --config-file="/tmp/bf2_${label}.yaml"
  echo "Mounted $account/$container/$subdir at $mount_point (auth=$BLOB_AUTH)"
}

if [ -n "$BLOB_AUTH" ]; then
  export AGWISE_DATA_ROOT="${AGWISE_DATA_ROOT:-/mnt/agwise_data_root}"
  export AGWISE_LOCAL_ROOT="${AGWISE_LOCAL_ROOT:-/mnt/agwise_local_root}"
  mount_blob "$BLOB_NAME" "$BLOB_CONTAINER" "$BLOB_PREFIX/Processed" "$AGWISE_DATA_ROOT" data_root
  mount_blob "$BLOB_NAME" "$BLOB_CONTAINER" "$BLOB_PREFIX/Landing" "$AGWISE_LOCAL_ROOT" local_root
else
  echo "BLOB_NAME not set - no blob mounts, using local paths"
  export AGWISE_DATA_ROOT="${AGWISE_DATA_ROOT:-/mnt/agwise_data_root}"
  export AGWISE_LOCAL_ROOT="${AGWISE_LOCAL_ROOT:-/mnt/agwise_local_root}"
fi

# CDS key from Key Vault with the managed identity, unless given directly
read_cds_key() {
  local url="http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fvault.azure.net"
  if [ -n "${BLOB_MSI_CLIENT_ID:-}" ]; then url="$url&client_id=$BLOB_MSI_CLIENT_ID"; fi
  local token
  token=$(curl -sSf -H Metadata:true "$url" |
    python3 -c 'import json, sys; print(json.load(sys.stdin)["access_token"])') || return 1
  curl -sSf -H "Authorization: Bearer $token" \
    "https://$CDS_KEYVAULT.vault.azure.net/secrets/${CDS_SECRET_NAME:-cds-api-key}?api-version=7.4" |
    python3 -c 'import json, sys; print(json.load(sys.stdin)["value"])'
}
if [ -z "${CDSAPI_KEY:-}" ] && [ -n "${CDS_KEYVAULT:-}" ]; then
  CDSAPI_KEY=$(read_cds_key) || { echo "Could not read the CDS key from Key Vault $CDS_KEYVAULT" >&2; exit 1; }
  export CDSAPI_KEY
  echo "CDS key read from Key Vault $CDS_KEYVAULT"
fi

STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "=== Pipeline starting $STARTED: $CONFIG ==="
set +e
Rscript usecases/run_usecase.R "$CONFIG"
RC=$?
set -e
FINISHED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "=== Pipeline finished $FINISHED, exit code $RC ==="

# --- Upload results ----------------------------------------------------------
if [ -z "${OUTPUT_CONTAINER:-}" ] || [ -z "$OUTPUT_ACCOUNT" ] || [ -z "$BLOB_AUTH" ]; then
  echo "OUTPUT_CONTAINER/OUTPUT_ACCOUNT or blob auth not set - results stay in the container"
  exit "$RC"
fi
if [ "$BLOB_AUTH" = "key" ] && [ "$OUTPUT_ACCOUNT" != "$BLOB_NAME" ]; then
  echo "Key auth only covers $BLOB_NAME, cannot upload to $OUTPUT_ACCOUNT" >&2
  exit 1
fi

# "<ISO3> <crop> <use_case_name> <crop folder>" from the config, using the
# pipeline's own folder helper
read -r ISO3 CROP USE_CASE CROP_DIR < <(Rscript -e '
  source("main/DSSAT/common_helpers.R")
  u <- yaml::read_yaml(commandArgs(TRUE)[1])
  cat(u$country_code, u$crop, u$use_case_name,
      file.path(project_usecase_dir(".", u$country_name, u$use_case_name), u$crop), "\n")
' "$CONFIG")
if [ -z "${CROP_DIR:-}" ]; then echo "Could not read $CONFIG for the upload path" >&2; exit 1; fi

OUT_MOUNT=/mnt/output
mount_blob "$OUTPUT_ACCOUNT" "$OUTPUT_CONTAINER" "" "$OUT_MOUNT" output
DEST="$OUT_MOUNT/$ISO3/$CROP/$USE_CASE/$RUN_MONTH"
mkdir -p "$DEST/logs"

cat > "$DEST/manifest.json" <<EOF
{
  "config": "$CONFIG",
  "run_month": "$RUN_MONTH",
  "started_utc": "$STARTED",
  "finished_utc": "$FINISHED",
  "exit_code": $RC,
  "image_tag": "${IMAGE_TAG:-unknown}",
  "pipeline_commit": "${PIPELINE_COMMIT:-unknown}",
  "datasourcing_commit": "${DATASOURCING_COMMIT:-unknown}"
}
EOF
cp "$CONFIG" "$DEST/"
UPLOAD_RC=0
if [ -d "$CROP_DIR/result" ]; then cp -r "$CROP_DIR/result" "$DEST/" || UPLOAD_RC=1; fi
cp "$CROP_DIR"/*.log "$DEST/logs/" 2>/dev/null || true
cp /var/log/blobfuse2_*.log "$DEST/logs/" 2>/dev/null || true
echo "Uploaded results to $OUTPUT_ACCOUNT/$OUTPUT_CONTAINER/$ISO3/$CROP/$USE_CASE/$RUN_MONTH"
cp "$LOG_DIR/run.log" "$DEST/logs/" || UPLOAD_RC=1
# Unmount flushes the file cache to blob
fusermount3 -u "$OUT_MOUNT" || UPLOAD_RC=1

if [ "$RC" -ne 0 ]; then exit "$RC"; fi
exit "$UPLOAD_RC"
