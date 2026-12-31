# opendal-service-hf3fs

[![CI](https://github.com/opendal-contrib/opendal-service-hf3fs/actions/workflows/ci.yml/badge.svg)](https://github.com/opendal-contrib/opendal-service-hf3fs/actions/workflows/ci.yml)
[![crates.io](https://img.shields.io/crates/v/opendal-service-hf3fs.svg)](https://crates.io/crates/opendal-service-hf3fs)
[![docs.rs](https://docs.rs/opendal-service-hf3fs/badge.svg)](https://docs.rs/opendal-service-hf3fs)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/opendal-contrib/opendal-service-hf3fs/blob/main/LICENSE)

`opendal-service-hf3fs` provides access to DeepSeek's 3FS (Fire-Flyer File System)
through the USRBIO shared-memory interface for applications built with
[Apache OpenDAL™](https://opendal.apache.org/). It is independently developed and
released, and community-maintained outside the Apache Software Foundation (ASF),
derived from the hf3fs service in Apache OpenDAL.

The Apache OpenDAL PMC does not maintain, audit, endorse, provide user support, or handle security/CVE reports for this project.

Apache OpenDAL, OpenDAL, and Apache are trademarks of the Apache Software Foundation.

## Compatibility

| `opendal-service-hf3fs` | `opendal-core` | `opendal-service-fs` | Minimum Rust |
| --- | --- | --- | --- |
| 0.60.0 | 0.60.0 | 0.60.0 | 1.95 |

`Hf3fs` accesses 3FS by reading and writing through the 3FS USRBIO
shared-memory interface while using the mounted filesystem for metadata
operations. It requires Linux, a running 3FS FUSE client, and a compatible
`libhf3fs_api_shared.so` implementing the public
[`hf3fs_usrbio.h` API](https://github.com/deepseek-ai/3FS/blob/main/src/lib/api/hf3fs_usrbio.h).
The library is loaded at runtime; building the crate does not require a 3FS SDK.

The root must be an existing absolute directory on 3FS. The service discovers
its mount point. By default, the dynamic loader searches for
`libhf3fs_api_shared.so`; `library_path` selects a specific installation.
Use the client library distributed with your 3FS deployment.

## Supported Operations

- `stat`
- `read` (full and ranged reads)
- `write` (streaming and concurrent writes)
- `create_dir`
- `list` (recursive, exclusive `start_after`, and glob patterns)
- `delete` (including recursive delete)
- `rename`

Deleting the configured root is unsupported and returns
`ErrorKind::Unsupported` for both ordinary and recursive calls, including paths
such as `""`, `"."`, or repeated slashes that normalize to `/`. Delete named
children instead. Published `opendal-service-hf3fs 0.60.0` delegated root
deletion to `fs`: recursive deletion cleared all entries under the configured
root while preserving the root directory, and ordinary deletion was a no-op.

Writes create parent directories and replace existing files. Conditional
writes with `if_not_exists` are unsupported.
Closing a writer waits for writes and synchronizes the file. Writes are not
atomic, and failed or aborted writes can leave partial files. Append, native
copy, presign, and rollback on abort are unsupported. Operations require a
Tokio runtime. The operation context supplies the executor for concurrent writes.

## Use with `opendal-core`

Add the released crates:

```toml
[dependencies]
opendal-core = "0.60"
opendal-executor-tokio = "0.60"
opendal-service-hf3fs = "0.60"
```

Pass a configured `Hf3fs` builder to `Operator::new` and attach an executor:

```rust,no_run
use opendal_core::{Executor, OperationContext, Operator, Result};
use opendal_executor_tokio::TokioExecutor;
use opendal_service_hf3fs::Hf3fs;

fn build_operator() -> Result<Operator> {
    let builder = Hf3fs::default()
        .root("/mnt/3fs/data")
        .library_path("/opt/3fs/lib/libhf3fs_api_shared.so");

    let context = OperationContext::new()
        .with_executor(Executor::with(TokioExecutor::default()));

    Ok(Operator::new(builder)?.with_context(context))
}
```

Register the `hf3fs` scheme on the process-wide `OperatorRegistry` before using
`Operator::from_uri` or `Operator::via_iter`:

```rust,no_run
use opendal_core::{Operator, OperatorRegistry, Result};
use opendal_service_hf3fs::register_hf3fs_service;

fn build_operator_from_uri() -> Result<Operator> {
    register_hf3fs_service(OperatorRegistry::get());
    Operator::from_uri("hf3fs:///mnt/3fs/data")
}
```

`Operator::new` does not require registration. Use `hf3fs:///path` rather than
a host; `hf3fs://localhost/path` is also accepted, and an explicit `root` option
takes precedence over the host. Scheme options such as `root`, `library_path`,
`queue_depth`, and `block_size` can be passed as query parameters or key-value
pairs. Attach an executor with `Operator::with_context` as above when using
concurrent writes.

Layers are provided by separate crates. For example, `RetryLayer` is published
in [`opendal-layer-retry`](https://crates.io/crates/opendal-layer-retry) and is
attached with `Operator::layer`; see the
[`opendal-core` 0.60 API documentation](https://docs.rs/opendal-core/0.60.0/opendal_core/)
for layer composition.

## Configuration

| Option | Required | Default | Description |
| --- | --- | --- | --- |
| `root` | Yes | - | Existing absolute directory on a mounted DeepSeek 3FS (Fire-Flyer File System) instance |
| `library_path` | No | `libhf3fs_api_shared.so` | USRBIO shared library path |
| `queue_depth` | No | `32` | Maximum in-flight requests per read or write ring |
| `block_size` | No | `1 MiB` | Maximum bytes per request; shared memory is approximately `3 * queue_depth * block_size` |

## Memory and concurrency

Each operator owns a read driver and a write driver. Each driver submits and
reaps completions on its own thread. Requests complete independently so a slow
request does not delay the rest of a batch. `queue_depth` defaults to 32 requests per ring;
`block_size` defaults to 1 MiB. Shared memory uses approximately
`3 * queue_depth * block_size`, plus the rings, and request queues are bounded.
The submission rings have extra entries for out-of-order completions; the number
of in-flight requests remains bounded by `queue_depth`.
Cloned operators share these resources.

After read completions, the driver briefly polls for follow-up requests before
blocking again. This reduces submission latency at the cost of some additional
CPU time while reads are active. Idle drivers block on their request queues.

Reads return shared-memory-backed buffers without copying while fewer than
`queue_depth` slots remain retained by callers. Additional completions copy to
ordinary buffers on the calling task so copying does not block the driver.
The driver waits for a free slot if completed reads awaiting their callers fill
the pool. Collecting large files still progresses because retained buffers
remain bounded by `queue_depth`. Buffer clones retain their slot until the last clone is dropped,
even after the operator is dropped. Writes reserve a shared-memory slot and copy
their input on the calling task before submitting it to the driver. Concurrent
tasks can copy in parallel on a multithreaded runtime; the write pool remains
bounded by `queue_depth`.

Cancelling an awaiting future does not cancel submitted native I/O. The driver
retains the file and buffer until completion. If submission or completion
collection fails fatally, the driver stops and reports errors. Since USRBIO
provides no cancellation fence, resources still involved in native I/O remain
allocated until process exit. Rebuild the operator after a driver failure.
A stalled client can also keep its driver and in-flight resources alive;
operation timeouts do not release native buffers.

## Testing

Run unit tests and doc tests:

```shell
cargo test
```

The real-service tests and `bench_read` example run against an existing 3FS
FUSE mount and the matching USRBIO client library. Sample values for the two
environment variables are in [`.env.example`](https://github.com/opendal-contrib/opendal-service-hf3fs/blob/main/.env.example):

- `OPENDAL_HF3FS_ROOT`: an existing absolute dedicated test directory on the
  mounted 3FS instance. It is not the mount point or the library; the service
  discovers the mount point from this directory. The tests and example create
  and remove unique temporary subdirectories under it.
- `OPENDAL_HF3FS_LIBRARY_PATH`: optional path to the matching
  `libhf3fs_api_shared.so`. Omit it when the dynamic loader already finds the
  library.

Export the variables, then run the focused real-service tests and the read
benchmark from the repository root:

```shell
export OPENDAL_HF3FS_ROOT=/path/to/3fs/testdir
# Optional when the library is on the dynamic loader search path.
export OPENDAL_HF3FS_LIBRARY_PATH=/path/to/libhf3fs_api_shared.so
cargo test --test real_service -- --ignored
cargo run --release --example bench_read
```

The focused tests create and remove their own subdirectories. The hosted
single-node fixture job sets the same variables and runs both commands. See
[`.github/services/hf3fs/README.md`](https://github.com/opendal-contrib/opendal-service-hf3fs/blob/main/.github/services/hf3fs/README.md) for the
CI fixture and local deployment instructions.

The `bench_read` example compares 1 MiB streaming reads at concurrency 1 and 16
against `Fs` on the same file and mount. It warms each path and reports four
measured passes. Results depend on client configuration, caching, and cluster
load.

## Documentation

- [Rust API documentation](https://docs.rs/opendal-service-hf3fs)
- [Crate on crates.io](https://crates.io/crates/opendal-service-hf3fs)
- [`opendal-core` 0.60 API documentation](https://docs.rs/opendal-core/0.60.0/opendal_core/)

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](https://github.com/opendal-contrib/opendal-service-hf3fs/blob/main/LICENSE) and [NOTICE](https://github.com/opendal-contrib/opendal-service-hf3fs/blob/main/NOTICE).
