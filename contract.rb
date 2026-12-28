# The storage contract, shared by check.rb (filesystem) and s3_check.rb (S3-compatible):
# contract(store) and links_contract use only the common interface.
require_relative "lib/spin_storage"

$failures = 0

def check(label, actual, expected)
  ok = actual == expected
  $failures += 1 unless ok
  puts "#{ok ? "ok  " : "FAIL"} #{label}: #{actual}#{" (expected #{expected})" unless ok}"
end

def raised
  yield
  "none"
rescue StandardError => e
  e.class.name
end

# An IO over a String, read in the caller's chunk size.
class StringSource
  def initialize(bytes)
    (@bytes = bytes
     @at = 0)
  end

  def read(n)
    return nil if @at >= @bytes.bytesize

    chunk = @bytes.byteslice(@at, n)
    @at += chunk.bytesize
    chunk
  end
end

# total bytes of a repeating pattern, generated chunk by chunk (never held whole); fails
# with IOError after fail_after bytes when given, like a client that disconnects.
class PatternSource
  attr_reader :sha

  def initialize(total, fail_after = nil)
    @total = total
    @fail_after = fail_after
    @sent = 0
    @sha = Digest::SHA256.new
    @block = (0...256).map { |i| i.chr }.join.b * 256 # 64 KiB, every byte value
  end

  def read(n)
    raise IOError, "client went away" if @fail_after && @sent >= @fail_after
    return nil if @sent >= @total

    size = [n, @total - @sent, @block.bytesize].min
    chunk = @block.byteslice(0, size)
    @sent += size
    @sha.update(chunk)
    chunk
  end
end

def read_all(store, key)
  out = "".b
  store.get(key) { |chunk| out << chunk }
  out
end

def files_under(dir)
  count = 0
  Dir.children(dir).each do |name|
    path = File.join(dir, name)
    count += File.directory?(path) ? files_under(path) : 1
  end
  count
end

# Short-lived links through the app: the filesystem adapter's bytes are served by the app
# after SpinStorage::Links checks the link, here against a clock the check moves.
class AppLinks
  def initialize(store, secret)
    @store = store
    @links = SpinStorage::Links.new(secret)
    @now = Time.at(1_800_000_000)
  end

  def link(key, seconds) = "#{key}?#{@links.sign(key, expires_in: seconds, now: @now)}"
  def extend(link) = link.sub(/expires=([0-9]+)/) { "expires=#{::Regexp.last_match(1).to_i + 3600}" }
  def wait(seconds) = @now += seconds

  # The bytes, or the error class name.
  def fetch(link)
    key, query = link.split("?", 2)
    fields = {}
    query.to_s.split("&").each do |pair|
      name, value = pair.split("=", 2)
      fields[name] = value.to_s
    end
    @links.verify(key, fields["expires"], fields["signature"], now: @now)
    out = "".b
    @store.get(key) { |chunk| out << chunk }
    out
  rescue SpinStorage::Error => e
    e.class.name
  end
end

# links: link(key, seconds), fetch(link) -> bytes or an error class name, extend(link)
# (the same link with a later expiry), wait(seconds).
def links_contract(links, key, bytes, other, label)
  # A long-lived link for the signature checks: a store may check expiry first (Google
  # Cloud Storage does), so a short link that expires mid-check would hide a bad signature.
  link = links.link(key, 300)
  check "#{label}: link opens", links.fetch(link) == bytes, true
  check "#{label}: link names one key", links.fetch(link.sub(key, other)), "SpinStorage::BadSignature"
  check "#{label}: expiry cannot be extended", links.fetch(links.extend(link)), "SpinStorage::BadSignature"
  check "#{label}: tampered signature", links.fetch(link[0..-2] + (link[-1] == "0" ? "1" : "0")), "SpinStorage::BadSignature"
  short = links.link(key, 2)
  links.wait(2)
  check "#{label}: link expires", links.fetch(short), "SpinStorage::LinkExpired"
end

def contract(store, label)
  png = "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\xff".b
  meta = store.put(StringSource.new(png), content_type: "image/png", filename: "猫の写真 ✓.png")
  check "#{label}: key shape", meta.key.match?(/\A[0-9a-f]{32}\z/), true
  check "#{label}: size and checksum", [meta.size, meta.sha256], [png.bytesize, Digest::SHA256.hexdigest(png)]
  again = store.metadata(meta.key)
  check "#{label}: unicode filename kept", again.filename, "猫の写真 ✓.png"
  check "#{label}: content type kept", again.content_type, "image/png"
  check "#{label}: bytes round trip", read_all(store, meta.key) == png, true
  check "#{label}: exist?", store.exist?(meta.key), true

  big = PatternSource.new(3 * 1024 * 1024 + 7)
  stored = store.put(big, content_type: "application/octet-stream", filename: nil)
  chunks = 0
  largest = 0
  sha = Digest::SHA256.new
  total = store.get(stored.key) do |chunk|
    chunks += 1
    largest = chunk.bytesize if chunk.bytesize > largest
    sha.update(chunk)
  end
  check "#{label}: big object streamed", [total, chunks >= 48, largest <= SpinStorage::CHUNK, sha.hexdigest == big.sha.hexdigest],
    [3 * 1024 * 1024 + 7, true, true, true]
  check "#{label}: checksum recorded", stored.sha256 == big.sha.hexdigest, true
  check "#{label}: empty filename", store.metadata(stored.key).filename, ""

  empty = store.put(StringSource.new(""), content_type: "text/plain", filename: "empty.txt")
  check "#{label}: empty file", [empty.size, store.metadata(empty.key).size, read_all(store, empty.key)], [0, 0, ""]
  store.delete(empty.key)

  same = store.put(StringSource.new(png), content_type: "image/png", filename: "猫の写真 ✓.png")
  check "#{label}: same bytes, new key", same.key != meta.key, true
  check "#{label}: delete", [store.delete(same.key), store.exist?(same.key), store.delete(same.key)], [true, false, false]
  check "#{label}: other key untouched", read_all(store, meta.key) == png, true
  check "#{label}: missing get", raised { store.get("0" * 32) { |_| nil } }, "SpinStorage::NotFound"
  check "#{label}: missing metadata", raised { store.metadata("0" * 32) }, "SpinStorage::NotFound"

  ["../#{"a" * 29}", "/etc/passwd", "ab/../../etc/passwd", "A" * 32, "a" * 31, "", "a" * 32 + "/"].each do |bad|
    check "#{label}: unsafe key #{bad.inspect[0, 24]}", raised { store.exist?(bad) }, "SpinStorage::InvalidKey"
  end
  check "#{label}: bad content type", raised { store.put(StringSource.new("x"), content_type: "png") }, "ArgumentError"
  check "#{label}: control char in filename", raised {
    store.put(StringSource.new("x"), content_type: "text/plain", filename: "a\nb")
  }, "ArgumentError"
  check "#{label}: invalid utf-8 filename", raised {
    store.put(StringSource.new("x"), content_type: "text/plain", filename: "\xff\xfe".b)
  }, "ArgumentError"
  store.delete(stored.key)
  meta.key
end
