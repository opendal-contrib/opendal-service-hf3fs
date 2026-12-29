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

# 0: mounted, 1: absent, 2: query error. Match the escaped mount point field in
# mountinfo so a disconnected FUSE mount is not hidden by a failing stat.
mount_is_present() {
  local path="$MOUNT" escaped="" char i rc
  local LC_ALL=C
  for ((i = 0; i < ${#path}; i++)); do
    char=${path:i:1}
    case "$char" in
      '\') escaped+='\134' ;;
      ' ') escaped+='\040' ;;
      $'\t') escaped+='\011' ;;
      $'\n') escaped+='\012' ;;
      *) escaped+=$char ;;
    esac
  done
  MOUNTINFO_TARGET="$escaped" awk '
    $5 == ENVIRON["MOUNTINFO_TARGET"] { found = 1 }
    END { exit(!found) }
  ' /proc/self/mountinfo
  rc=$?
  ((rc <= 1)) && return "$rc"
  return 2
}

# 0: present, 1: absent, 2: query error.
rdma_link_present() {
  local links rc
  links=$(sudo rdma link show) || return 2
  grep -Eq "^[[:space:]]*link[[:space:]]+${LINK}(/|[[:space:]])" <<<"$links"
  rc=$?
  ((rc <= 1)) && return "$rc"
  return 2
}

# Stop only this job's transient unit. Absent or already-unloaded units are fine.
if ! load_state=$(systemctl show --property=LoadState --value "$UNIT"); then
  fail "could not query $UNIT load state"
  load_state=""
fi
if [[ "$load_state" == "not-found" ]]; then
  echo "cleanup: $UNIT is not loaded; skipping stop"
else
  if [[ -n "$load_state" && "$load_state" != "loaded" ]]; then
    fail "unexpected $UNIT load state '$load_state'"
  fi
  sudo systemctl stop "$UNIT" || fail "failed to stop $UNIT"
fi

# Unmount only this job's mount point; an absent mount is safe on partial setup.
mount_is_present
mount_rc=$?
if ((mount_rc == 1)); then
  echo "cleanup: $MOUNT is not mounted; skipping unmount"
else
  if ((mount_rc == 2)); then
    fail "could not inspect $MOUNT in /proc/self/mountinfo"
  fi
  fusermount3 -u "$MOUNT" || fail "failed to unmount $MOUNT"
fi

# Delete only this job's SoftRoCE link. rdma-core is installed before the link
# is created, so an unavailable rdma tool means there is no link to delete.
if command -v rdma >/dev/null 2>&1; then
  rdma_link_present
  link_rc=$?
  if ((link_rc == 1)); then
    echo "cleanup: RDMA link $LINK is absent; skipping delete"
  else
    if ((link_rc == 2)); then
      fail "could not list RDMA links"
    fi
    sudo rdma link delete "$LINK" || fail "failed to delete RDMA link $LINK"
  fi
else
  echo "cleanup: rdma tool is unavailable; skipping $LINK cleanup"
fi

# Capture the journal after stopping; diagnostic text is not a failure.
if ! sudo journalctl -u "$UNIT" --no-pager > "$JOURNAL" 2>&1; then
  fail "failed to capture $UNIT journal"
fi

# Verify postconditions independently of command exit status.
if ! active_state=$(systemctl show --property=ActiveState --value "$UNIT"); then
  fail "could not query $UNIT active state"
elif [[ "$active_state" != "inactive" && "$active_state" != "failed" ]]; then
  fail "$UNIT is still in active state '$active_state'"
fi

mount_is_present
mount_rc=$?
if ((mount_rc == 0)); then
  fail "$MOUNT is still mounted"
elif ((mount_rc == 2)); then
  fail "could not verify $MOUNT in /proc/self/mountinfo"
fi

if command -v rdma >/dev/null 2>&1; then
  rdma_link_present
  link_rc=$?
  if ((link_rc == 0)); then
    fail "RDMA link $LINK still exists"
  elif ((link_rc == 2)); then
    fail "could not verify RDMA links"
  fi
elif [[ -e "/sys/class/infiniband/$LINK" ]]; then
  fail "RDMA link $LINK still exists under /sys/class/infiniband"
fi

if ((failures != 0)); then
  printf 'cleanup: finished with %d failure(s)\n' "$failures" >&2
  exit 1
fi
echo "cleanup: all postconditions satisfied"
