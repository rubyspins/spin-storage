# Bounded memory: puts SIZE MiB through the filesystem adapter from a generated stream and
# reads it back in chunks, holding no more than a chunk at a time. bin/memory runs it at two
# sizes on both runtimes under /usr/bin/time and compares peak RSS.
#
#   ruby -I lib memory.rb 512 build/memory
require_relative "lib/spin_storage"

class Zeros
  def initialize(total)
    (@left = total
     @chunk = ("\0" * SpinStorage::CHUNK).b)
  end

  def read(n)
    return nil if @left <= 0

    size = [n, @left, @chunk.bytesize].min
    @left -= size
    size == @chunk.bytesize ? @chunk : @chunk.byteslice(0, size)
  end
end

mib = ARGV[0].to_i
dir = ARGV.length > 1 ? ARGV[1] : "build/memory"
Dir.mkdir(dir) unless Dir.exist?(dir)
store = SpinStorage::Filesystem.new(File.join(dir, "files-#{mib}"), max_bytes: 4 * 1024 * 1024 * 1024)
meta = store.put(Zeros.new(mib * 1024 * 1024), content_type: "application/octet-stream")
sha = Digest::SHA256.new
read = store.get(meta.key) { |chunk| sha.update(chunk) }
puts "#{mib} MiB: put #{meta.size}, read #{read}, checksums #{sha.hexdigest == meta.sha256 ? "match" : "differ"}"
store.delete(meta.key)
# Linux reports this process's peak RSS itself (bin/memory uses /usr/bin/time elsewhere).
if File.exist?("/proc/self/status")
  File.read("/proc/self/status").each_line do |line|
    puts "peak RSS #{(line.split[1].to_i / 1024.0).round(1)} MiB (VmHWM)" if line.start_with?("VmHWM:")
  end
end
