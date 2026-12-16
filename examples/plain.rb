# SpinStorage on local disk, with no other Ruby Spins gem.
#
#   ruby -I lib examples/plain.rb build/plain
#   $SPINEL_ROOT/bin/spinel --strict-require -I lib examples/plain.rb -o build/plain
require "spin_storage"

root = ARGV.fetch(0)
Dir.mkdir(root) unless Dir.exist?(root)
store = SpinStorage::Filesystem.new(File.join(root, "files"), max_bytes: 1024 * 1024)
upload = File.join(root, "upload.txt")
File.write(upload, "hello, storage\n")
meta = File.open(upload, "rb") { |io| store.put(io, content_type: "text/plain", filename: "猫.txt") }
puts "put #{meta.size} bytes #{meta.content_type} #{meta.filename}"
body = +""
store.get(meta.key) { |chunk| body << chunk }
puts "get #{body.inspect}"
puts "sha256 #{store.metadata(meta.key).sha256 == meta.sha256}"
puts "exist? #{store.exist?(meta.key)}"
puts "delete #{store.delete(meta.key)} then #{store.delete(meta.key)}"
begin
  store.get(meta.key) { |chunk| body << chunk }
rescue SpinStorage::NotFound => e
  puts "get after delete: #{e.class}"
end
begin
  store.exist?("../etc/passwd")
rescue SpinStorage::InvalidKey => e
  puts "bad key: #{e.class}"
end
