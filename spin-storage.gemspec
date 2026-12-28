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
  s.metadata = { "changelog_uri" => "https://github.com/rubyspins/spin-storage/blob/main/CHANGELOG.md",
                "source_code_uri" => "https://github.com/rubyspins/spin-storage",
"rubygems_mfa_required" => "true" }
  s.files = Dir["lib/**/*.rb"] + Dir["sig/**/*.rbs"] + Dir["spin_storage/*.rb"] +
            ["spin.toml", "spin_storage.rb", "spin-storage.rb", "README.md", "LICENSE", "CHANGELOG.md"]
  s.required_ruby_version = ">= 3.3"
  # rbs -I sig validate checks the signatures in sig/ (CI runs it).
  s.add_development_dependency "rbs", ">= 3.4", "< 5"
end
