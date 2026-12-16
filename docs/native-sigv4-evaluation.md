# Native S3 signer comparison

Keep the native overlay for `aws-sigv4` 1.12.1. The candidate port
`aristotelesbr/spinel-aws-sigv4` at `caefd229eee47ff41bcc03856ec07e83d7a1b80b`
declares Spin package version 0.1.4 and an unpinned Git EventStream dependency.
The comparison pins EventStream at
`f87c9994ee06c32cf080a48950f3872652c2c5b0`. Both port checkouts include a
license, notice, and upstream provenance file.

Install CRuby gems `aws-sigv4` 1.12.1 and `aws-eventstream` 1.4.1. With clean
checkouts at the revisions above, point `SIGV4_PORT` and `SIGV4_EVENTSTREAM_PORT`
to the ports and run `SPINEL_ROOT=/path/to/spinel bin/compare-sigv4`.
It uses synthetic keys and fixed UTC time, with signed GET, HEAD, PUT, DELETE
and presigned GET at 1, 300 and 604800 seconds. The request cases cover an escaped
UTF-8 key, repeated query parameters, a custom port, a signed metadata header,
and empty and non-empty payload hashes.

On macOS arm64, the CRuby port and the existing native overlay matched the
official gem byte for byte. The candidate native build stopped at
`aws-sigv4/asymmetric_credentials.rb:78` with an undefined
`OpenSSL::ASN1.OctetString` call even though the fixture uses ordinary
HMAC SigV4. This reproduced on the SpinStorage pin `2cee0d0120`, the Road pin
`befde675d6` and upstream snapshot `1429c632e5`. A minimal upstream follow-up
is to make the port's HMAC-only S3 path compile without loading the SigV4a ASN.1
implementation.

The existing overlay passed `bin/verify` and the local `bin/s3-check` over
HTTP and HTTPS on the Road pin, including the untrusted certificate case.
The installed gem check exercised the filesystem adapter without AWS in the
bundle. The Garage fixture passed the same contract on the SpinStorage pin, including
rejection of a body whose bytes differed from the signed hash. The filesystem
memory probe also passed at 16 MiB and 1 GiB. The candidate failed before it
could run either native check.
