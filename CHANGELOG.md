# Changelog

## 0.2.0 (2026-12-16)

- The S3 adapter compiles natively with aws-sigv4 as shipped, on Spinel `a4164a094c` or later
  ([rubyspins/spinel#16](https://github.com/rubyspins/spinel/pull/16)). The
  `vendor/aws-sigv4-native` overlay is gone: drop it from your `-I` flags.
- `store.link` presigns natively too; `bridge/presign.rb` is gone.
- aws-sigv4 is no longer pinned to 1.12.1: any `~> 1.12` works.

## 0.1.0 (2026-12-16)

First release, extracted from the Ruby Spins prototype.
