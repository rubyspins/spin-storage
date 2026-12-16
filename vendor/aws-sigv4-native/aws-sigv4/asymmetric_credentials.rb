# frozen_string_literal: true

# Stands in for aws-sigv4's SigV4a key derivation (see ../aws-sigv4.rb): SigV4a is not
# supported here, and asking for it raises.
module Aws
  module Sigv4
    module AsymmetricCredentials
      def self.derive_asymmetric_key(*_args)
        raise NotImplementedError, "SigV4a (asymmetric signing) is not available in this build"
      end
    end
  end
end
