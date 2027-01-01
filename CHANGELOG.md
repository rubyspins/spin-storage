# Changelog

## Unreleased

- S3 requests are tried again when the connection is refused or dropped, or the store answers 429, 500, 502, 503 or 504: twice, after
  about 0.2 and 0.4 s. Before, each raised `SpinStorage::Error` at once, and `SpinStorage::S3.new(…, retries: 0)` still does.
- `S3#get` raises `SpinStorage::Error` when the connection closes before the whole object arrived. It returned the shorter size as if all was well.
- Needs Ruby 3.4 or later. Ruby 3.2 has reached the end of its life, and 3.3 does in March 2027.

## 0.4.3 (2026-12-31)

- The gem's files have no `# frozen_string_literal: true`: run Ruby with `--enable-frozen-string-literal` to freeze string literals, as Spinel does.

## 0.4.2 (2026-12-31)

- `spin_storage/active_storage` builds with its signatures on newer Spinel, which refused a blob's `id` and `byte_size`.

## 0.4.1 (2026-12-28)

- The code is formatted with [spin-lint](https://github.com/rubyspins/spin-lint). The gem's behavior does not change.

## 0.4.0 (2026-12-27)

- Optional `spin_storage/active_storage`: `SpinStorage::ActiveStorage` reads and writes Rails' Active Storage
  tables and disk files, with variants, in the app's own transactions. Needs spin-off 0.14 or later.

## 0.3.1 (2026-12-25)

- Checked with [Spinel 2026.12.22.1](https://github.com/matz/spinel/releases/tag/2026.12.22.1), the official
  release. The S3 adapter no longer needs our fork. The gem's behavior does not change.

## 0.3.0 (2026-12-21)

- File and upload helpers on `SpinStorage`: `sniff`, `sanitize_filename`, `content_disposition`,
  `checksum_md5`, `make_dir`, `remove_file`, `parse_size` and `human_size`.
- Optional `spin_storage/media` (libvips header analysis and dimension-capped thumbnailing,
  requiring `ruby-vips`) and `spin_storage/preview` (bounded `ffmpeg`/`pdftoppm` video and PDF
  still extraction).
- RBS signatures for the public API in `sig/spin_storage.rbs`, shipped in the gem. CI
  validates them with `rbs`, and `bin/check`, `bin/verify` and `bin/s3-check` also build
  their checks and examples with them under Spinel's `--strict-rbs` and `-DSP_RBS_CHECK`,
  compared with CRuby byte for byte.
- `S3#metadata` reads the content length with `.to_s.to_i`, so native code gets an
  Integer size. The value is unchanged (a missing header is still 0).

## 0.2.0 (2026-12-16)

- The S3 adapter compiles natively with aws-sigv4 as shipped, on Spinel `a4164a094c` or later
  ([rubyspins/spinel#16](https://github.com/rubyspins/spinel/pull/16)). The
  `vendor/aws-sigv4-native` overlay is gone: drop it from your `-I` flags.
- `store.link` presigns natively too; `bridge/presign.rb` is gone.
- aws-sigv4 is no longer pinned to 1.12.1: any `~> 1.12` works.

## 0.1.0 (2026-12-16)

First release, extracted from the Ruby Spins prototype.
