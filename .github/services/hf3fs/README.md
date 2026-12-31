# DeepSeek 3FS (Fire-Flyer File System) fixture

The `single_node` setup starts a real, single-replica DeepSeek 3FS cluster on a
hosted Ubuntu 22.04 runner. It uses SoftRoCE (`rdma_rxe`), FoundationDB, and
ordinary data directories; it requires neither a physical RDMA adapter nor a
dedicated disk.

CI caches a stripped runtime staging directory (the five 3FS executables,
`libhf3fs_api_shared.so`, staged runtime shared libraries including libfuse
3.16.2, and the `tests/fuse/` launcher and configs), runs the focused USRBIO
tests and the `bench_read` example, and stops the cluster and removes the RXE
device afterward. Build-only apt packages and the libfuse/3FS builds run only
on a cache miss, and FoundationDB downloads are verified against pinned
SHA-256 digests before installation. 3FS builds its own bundled RocksDB.

## Runner plan beyond Ubuntu 22.04

The workflow selects `ubuntu-22.04` because GitHub's hosted `ubuntu-24.04`
Azure kernel currently omits `rdma_rxe`. Ubuntu 22.04 leaves standard support
in May 2027. Before that cutoff:

1. Re-check newer hosted GitHub Ubuntu runner images (such as updated
   `ubuntu-24.04` or `ubuntu-26.04` kernels) for `rdma_rxe` support and update
   `.github/workflows/ci.yml` and `.github/services/hf3fs/single_node/action.yml`
   once a newer hosted image supports SoftRoCE.
2. If hosted runners still lack `rdma_rxe` ahead of Ubuntu 22.04 retirement,
   move the `hf3fs` job to a self-hosted or custom-kernel Linux runner with
   RDMA/SoftRoCE enabled (or a dedicated nightly lane if PR-time hosted runners
   cannot provide RXE).

## Running locally on an existing 3FS deployment

To test an existing Linux deployment, use a real 3FS FUSE mount and the matching
USRBIO client library. The sample settings live in the repository's
[`.env.example`](../../../.env.example). Export them in your shell before
running the commands from the repository root:

- `OPENDAL_HF3FS_ROOT` is an existing absolute test directory on the mounted 3FS
  instance. It is not the mount point or the library; the service discovers the
  mount point from this directory. The tests and `bench_read` create and remove
  unique temporary subdirectories under it, so use a dedicated directory.
- `OPENDAL_HF3FS_LIBRARY_PATH` is the path to the compatible
  `libhf3fs_api_shared.so` from the same deployment. It is optional; when
  omitted, the dynamic loader searches its default path.

```shell
export OPENDAL_HF3FS_ROOT=/path/to/3fs/testdir
# Optional when the library is on the dynamic loader search path.
export OPENDAL_HF3FS_LIBRARY_PATH=/path/to/libhf3fs_api_shared.so
cargo test --test real_service -- --ignored
cargo run --release --example bench_read
```

The hosted single-node job sets the same two variables to the fixture's test
directory and staged library, then runs the same `real_service` test and
`bench_read` example. The `bench_read` example compares 1 MiB streaming reads
at concurrency 1 and 16 against `Fs` on the same file and mount. It warms each
path and reports four measured passes. Results depend on client configuration,
caching, and cluster load.
