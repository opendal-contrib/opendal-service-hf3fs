#!/usr/bin/env bash
# Licensed to the Apache Software Foundation (ASF) under one
# or more contributor license agreements.  See the NOTICE file
# distributed with this work for additional information
# regarding copyright ownership.  The ASF licenses this file
# to you under the Apache License, Version 2.0 (the
# "License"); you may not use this file except in compliance
# with the License.  You may obtain a copy of the License at
#
#   http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied.  See the License for the
# specific language governing permissions and limitations
# under the License.

set -uo pipefail

UNIT="opendal-hf3fs"
MOUNT="${RUNNER_TEMP:?RUNNER_TEMP must be set}/hf3fs-cluster/mnt"
LINK="opendal_rxe"
JOURNAL="${RUNNER_TEMP}/hf3fs-journal.log"

failures=0

fail() {
  printf 'cleanup: %s\n' "$*" >&2
  failures=$((failures + 1))
}

rdma_link_present() {
  local links
  if ! links=$(sudo rdma link show); then
    return 2
  fi
  awk -v name="$LINK" '
    $1 == "link" && ($2 == name || index($2, name "/") == 1) { found = 1 }
    END { exit !found }
  ' <<<"$links"
}

# Stop only this job's transient unit. A unit that was never created or has
# already unloaded is not an error.
if ! load_state=$(systemctl show --property=LoadState --value "$UNIT"); then
  fail "could not query $UNIT load state"
  load_state=""
fi
case "$load_state" in
  loaded)
    if ! sudo systemctl stop "$UNIT"; then
      fail "failed to stop $UNIT"
    fi
    ;;
  not-found)
    echo "cleanup: $UNIT is not loaded; skipping stop"
    ;;
  *)
    if [[ -n "$load_state" ]]; then
      fail "unexpected $UNIT load state '$load_state'"
    fi
    if ! sudo systemctl stop "$UNIT"; then
      fail "failed to stop $UNIT"
    fi
    ;;
esac

# Unmount only this job's mount point. A missing or unmounted path is safe
# when setup failed before mounting.
if [[ ! -e "$MOUNT" ]]; then
  echo "cleanup: $MOUNT is absent; skipping unmount"
else
  mountpoint -q "$MOUNT"
  mount_rc=$?
  case "$mount_rc" in
    0)
      if ! fusermount3 -u "$MOUNT"; then
        fail "failed to unmount $MOUNT"
      fi
      ;;
    1)
      echo "cleanup: $MOUNT is not mounted; skipping unmount"
      ;;
    *)
      fail "could not inspect mount point $MOUNT (exit $mount_rc)"
      ;;
  esac
fi

# Delete only this job's SoftRoCE link. rdma-core is installed before the link
# is created, so an unavailable rdma tool means there is no link to delete.
if ! command -v rdma >/dev/null 2>&1; then
  echo "cleanup: rdma tool is unavailable; skipping $LINK cleanup"
  if [[ -e "/sys/class/infiniband/$LINK" ]]; then
    fail "rdma tool is unavailable but /sys/class/infiniband/$LINK exists"
  fi
else
  rdma_link_present
  link_rc=$?
  case "$link_rc" in
    0)
      if ! sudo rdma link delete "$LINK"; then
        fail "failed to delete RDMA link $LINK"
      fi
      ;;
    1)
      echo "cleanup: RDMA link $LINK is absent; skipping delete"
      ;;
    *)
      fail "could not list RDMA links"
      if ! sudo rdma link delete "$LINK"; then
        fail "failed to delete RDMA link $LINK"
      fi
      ;;
  esac
fi

# Capture the journal after stopping so shutdown diagnostics are preserved in
# the uploaded artifact. Diagnostic text is evidence, not a cleanup failure.
if ! sudo journalctl -u "$UNIT" --no-pager > "$JOURNAL" 2>&1; then
  fail "failed to capture $UNIT journal"
fi

# Verify the postconditions independently of command exit status. Skipped
# resources still need to be absent or stopped.
if ! active_state=$(systemctl show --property=ActiveState --value "$UNIT"); then
  fail "could not query $UNIT active state"
elif [[ "$active_state" != "inactive" && "$active_state" != "failed" ]]; then
  fail "$UNIT is still in active state '$active_state'"
fi

if [[ -e "$MOUNT" ]]; then
  mountpoint -q "$MOUNT"
  mount_rc=$?
  case "$mount_rc" in
    0)
      fail "$MOUNT is still mounted"
      ;;
    1)
      ;;
    *)
      fail "could not verify mount point $MOUNT (exit $mount_rc)"
      ;;
  esac
fi

if command -v rdma >/dev/null 2>&1; then
  rdma_link_present
  link_rc=$?
  case "$link_rc" in
    0)
      fail "RDMA link $LINK still exists"
      ;;
    1)
      ;;
    *)
      fail "could not verify RDMA links"
      ;;
  esac
elif [[ -e "/sys/class/infiniband/$LINK" ]]; then
  fail "RDMA link $LINK still exists under /sys/class/infiniband"
fi

if [[ "$failures" -ne 0 ]]; then
  printf 'cleanup: finished with %d failure(s)\n' "$failures" >&2
  exit 1
fi
echo "cleanup: all postconditions satisfied"
