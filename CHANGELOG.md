# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

### Fixed

- Ordinary and recursive deletion of the configured root, including `""`, `"."`,
  `"/"`, and repeated-slash aliases that normalize to `/`, now returns
  `ErrorKind::Unsupported`. Published `0.60.0` delegated root deletion to `Fs`,
  which cleared entries below the root on recursive delete and was a no-op for
  ordinary delete.

### Changed

- Prepared the standalone community-maintained package with standard Apache-2.0
  license text, Apache OpenDAL attribution in `NOTICE`, and package metadata and
  documentation for independent distribution.
- Documented `0.60` compatibility, `register_hf3fs_service` URI registration, and
  the `OPENDAL_HF3FS_ROOT` and `OPENDAL_HF3FS_LIBRARY_PATH` test settings.
- Updated the `bench_read` example to verify each streaming read returns the
  complete file and to report warmed measurements.
