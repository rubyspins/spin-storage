require_relative "lib/spin_storage/version"

Gem::Specification.new do |s|
  s.name = "spin-storage"
  s.version = SpinStorage::VERSION
  s.summary = "File storage on local disk or an S3-compatible store, for CRuby and Spinel"
  s.description = "Streamed put, get, metadata, exist? and delete behind one small interface, " \
                  "with generated keys and all-or-nothing writes. Compiles natively with Spinel."
  s.authors = ["SpinStorage contributors"]
  s.license = "MIT"
  s.homepage = "https://github.com/rubyspins/spin-storage"
  s.metadata = {"changelog_uri" => "https://github.com/rubyspins/spin-storage/blob/main/CHANGELOG.md",
                "source_code_uri" => "https://github.com/rubyspins/spin-storage"}
  s.files = Dir["lib/**/*.rb"] + Dir["vendor/aws-sigv4-native/**/*"] +
            ["bridge/presign.rb", "spin_storage.rb", "spin-storage.rb", "README.md", "LICENSE", "CHANGELOG.md"]
  s.required_ruby_version = ">= 3.3"
end
