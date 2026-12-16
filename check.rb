# The storage contract against the filesystem adapter, plus its own checks, on CRuby and
# natively (bin/check compares the two). s3_check.rb runs the same contract on S3.
#
#   ruby -I lib check.rb build/check-ruby
require_relative "contract"

DIR = ARGV.length > 0 ? ARGV[0] : "build/check"
Dir.mkdir(DIR) unless Dir.exist?(DIR)
root = File.join(DIR, "files")
fs = SpinStorage::Filesystem.new(root, max_bytes: 4 * 1024 * 1024)
before = files_under(root)
kept = contract(fs, "filesystem")
check "filesystem: files after the contract", files_under(root) - before, 2 # the object the contract keeps, data + metadata
second = fs.put(StringSource.new("second"), content_type: "text/plain").key
links_contract(AppLinks.new(fs, "s" * 32), kept, read_all(fs, kept), second, "filesystem")
check "filesystem: short link secret", raised { SpinStorage::Links.new("short") }, "ArgumentError"
check "filesystem: link lifetime bounded", raised { SpinStorage::Links.new("s" * 32).sign(kept, expires_in: 8 * 24 * 3600) }, "ArgumentError"
check "filesystem: path for serving", File.binread(fs.path(second)), "second"
fs.delete(second)

objects = files_under(root)
check "filesystem: interrupted upload", raised { fs.put(PatternSource.new(2 * 1024 * 1024, 1024 * 1024), content_type: "text/plain") }, "IOError"
check "filesystem: too large", raised { fs.put(PatternSource.new(4 * 1024 * 1024 + 1), content_type: "text/plain") }, "SpinStorage::TooLarge"
check "filesystem: nothing left behind", [files_under(root) - objects, Dir.children(File.join(root, "tmp")).length], [0, 0]
check "filesystem: exactly the limit", fs.put(PatternSource.new(4 * 1024 * 1024), content_type: "text/plain").size, 4 * 1024 * 1024

File.write(File.join(root, "tmp", "crashed.part"), "half")
check "filesystem: recent partial kept", fs.clean_partial(3600), 0
check "filesystem: old partial cleaned", fs.clean_partial(3600, Time.now + 7200), 1
reopened = SpinStorage::Filesystem.new(root, max_bytes: 10)
check "filesystem: survives reopening", reopened.metadata(kept).filename, "猫の写真 ✓.png"
check "filesystem: bad max_bytes", raised { SpinStorage::Filesystem.new(root, max_bytes: 0) }, "ArgumentError"

puts $failures == 0 ? "all checks pass" : "#{$failures} checks failed"
exit($failures == 0 ? 0 : 1)
