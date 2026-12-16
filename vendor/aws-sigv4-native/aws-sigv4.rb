# frozen_string_literal: true

# An overlay for aws-sigv4 1.12.1 (Apache-2.0, AWS) so its SigV4 signer compiles with
# Spinel. For native builds only: put this directory before the lib of exactly
# aws-sigv4 1.12.1 on the load path. CRuby should load the gem as shipped. Two changes from the
# gem's own aws-sigv4.rb:
#
# - VERSION is a constant; the gem reads its VERSION file at load time
#   (File.read(File.expand_path('../VERSION', __dir__))).
# - aws-sigv4/asymmetric_credentials.rb (SigV4a, ECDSA) comes from this overlay as a stub
#   that raises: the gem's version uses OpenSSL::ASN1::OctetString, which Spinel's openssl
#   package does not define ("undefined method 'OctetString' for a Class", 1 refusal).
#   S3-compatible stores sign with SigV4, not SigV4a.
#
# The rest (credentials, errors, signature, signer) is the gem's code, unchanged.
require "aws-sigv4/asymmetric_credentials"
require "aws-sigv4/credentials"
require "aws-sigv4/errors"
require "aws-sigv4/signature"
require "aws-sigv4/signer"

module Aws
  module Sigv4
    VERSION = "1.12.1"
  end
end
