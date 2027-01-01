# The storage contract against an S3-compatible store, plus presigned links fetched over
# HTTP with no credentials. Local test credentials and a disposable bucket only:
#
#   bin/s3-check    # starts a throwaway rclone S3 server and runs this on both runtimes
require_relative "contract"
require_relative "lib/spin_storage/s3"

# Presigned URLs from the store itself, fetched as a browser would. The store decides
# expiry by its own clock, so wait
# sleeps.
class PresignedLinks
  def initialize(store) = @store = store

  def link(key, seconds) = @store.link(key, expires_in: seconds)
  def extend(link) = link.sub(/X-Amz-Expires=([0-9]+)/) { "X-Amz-Expires=#{::Regexp.last_match(1).to_i + 3600}" }
  def wait(seconds) = sleep(seconds + 1)

  def fetch(link)
    uri = URI(link)
    out = "".b
    code = ""
    answer = +""
    Net::HTTP.start(uri.host.to_s, uri.port.to_i, use_ssl: uri.scheme == "https") do |http|
      http.request(Net::HTTP::Get.new(uri.request_uri)) do |response|
        code = response.code
        response.read_body { |chunk| code == "200" ? out << chunk : answer << chunk }
      end
    end
    return out if code == "200"

    # AWS and rclone answer 403 "Request has expired"; Garage answers 400 "Date is too old".
    expired = answer.downcase.include?("expired") || answer.include?("Date is too old")
    return "SpinStorage::LinkExpired" if (code == "403" || code == "400") && expired
    return "SpinStorage::BadSignature" if code == "403"

    "HTTP #{code}"
  end
end

# Sends different bytes of the same length than the ones it hashed and signed, as a
# corrupted upload would. A store that checks the signed payload hash refuses them.
class CorruptingS3 < SpinStorage::S3
  def send_request(method, key, headers, body_io)
    return super unless method == "PUT"

    bytes = body_io.read.to_s.b
    bytes.setbyte(0, bytes.getbyte(0) ^ 0xff) if bytes.bytesize > 0
    path = File.join(File.dirname(body_io.path), "corrupt-#{key}")
    File.binwrite(path, bytes)
    begin
      File.open(path, "rb") { |corrupt| super(method, key, headers, corrupt) }
    ensure
      File.delete(path) if File.exist?(path)
    end
  end
end

def fault_store(endpoint, spool, retries)
  SpinStorage::S3.new(endpoint:, bucket: "b", region: "us-east-1", access_key_id: "a",
    secret_access_key: "s", max_bytes: 1024 * 1024, spool_dir: spool, retries:)
end

# How many requests the fake store got since this was last asked.
def requests(endpoint)
  uri = URI(endpoint)
  Net::HTTP.start(uri.host.to_s, uri.port.to_i) { |http| http.request(Net::HTTP::Get.new("/count")).body.to_s.to_i }
end

# The fake store serves every third request only: two retries hide that, one does not.
def retried(endpoint, spool)
  store = fault_store(endpoint, spool, 2)
  requests(endpoint)
  bytes = "0123456789abcdef" * 10_000
  key = store.put(StringSource.new(bytes), content_type: "text/plain").key
  check "s3 flaky: put, in requests", requests(endpoint), 3
  got = "".b
  size = store.get(key) { |chunk| got << chunk }
  check "s3 flaky: the bytes once, in requests", "#{size} #{got == bytes} #{requests(endpoint)}", "160000 true 3"
  check "s3 flaky: exist?, in requests", "#{store.exist?(key)} #{requests(endpoint)}", "true 3"
  check "s3 flaky: delete, in requests", "#{store.delete(key)} #{requests(endpoint)}", "true 6"
  missing = raised { store.get(key) { |_| nil } }
  check "s3 flaky: a missing key is not asked for again", "#{missing} #{requests(endpoint)}", "SpinStorage::NotFound 3"
end

def not_retried(endpoint, spool)
  seen = 0
  broken = raised { fault_store(endpoint, spool, 2).get("0" * 32) { |chunk| seen += chunk.bytesize } }
  check "s3 flaky: a get that breaks off", "#{broken}, #{seen} bytes, #{requests(endpoint)} request", "SpinStorage::Error, 50 bytes, 1 request"
  put = raised { fault_store(endpoint, spool, 1).put(StringSource.new("x"), content_type: "text/plain") }
  check "s3 flaky: one retry is not enough", "#{put} #{requests(endpoint)}", "SpinStorage::Error 2"
  check "s3 flaky: spool left empty", Dir.children(spool).length, 0
end

# A store that answers 503, or drops the connection: put, get, exist? and delete fail,
# and nothing is left in the spool.
def faults(label, endpoint, spool, retries)
  store = fault_store(endpoint, spool, retries)
  key = "0123456789abcdef0123456789abcdef"
  check "#{label}: put", raised { store.put(StringSource.new("x"), content_type: "text/plain") }, "SpinStorage::Error"
  check "#{label}: get", raised { store.get(key) { |_| nil } }, "SpinStorage::Error"
  check "#{label}: exist?", raised { store.exist?(key) }, "SpinStorage::Error"
  check "#{label}: spool left empty", Dir.children(spool).length, 0
end

dir = ARGV.length > 0 ? ARGV[0] : "build/s3"
Dir.mkdir(File.dirname(dir)) unless Dir.exist?(File.dirname(dir))
Dir.mkdir(dir) unless Dir.exist?(dir)
spool = File.join(dir, "spool")
# "untrusted": the store's certificate is not signed by a trusted CA, so every call must
# fail before anything is sent.
if ARGV.length > 1 && ARGV[1] == "untrusted"
  store = SpinStorage::S3.new(endpoint: ENV.fetch("S3_ENDPOINT"), bucket: ENV.fetch("S3_BUCKET"), region: ENV.fetch("S3_REGION", "us-east-1"),
    access_key_id: ENV.fetch("S3_ACCESS_KEY"), secret_access_key: ENV.fetch("S3_SECRET_KEY"),
    max_bytes: 1024, spool_dir: spool)
  check "s3 tls: untrusted certificate refused on put", raised { store.put(StringSource.new("x"), content_type: "text/plain") }, "OpenSSL::SSL::SSLError"
  check "s3 tls: untrusted certificate refused on exist?", raised { store.exist?("0123456789abcdef0123456789abcdef") }, "OpenSSL::SSL::SSLError"
  check "s3 tls: spool left empty", Dir.children(spool).length, 0
  puts $failures == 0 ? "all checks pass" : "#{$failures} checks failed"
  exit($failures == 0 ? 0 : 1)
end
s3 = SpinStorage::S3.new(endpoint: ENV.fetch("S3_ENDPOINT"), bucket: ENV.fetch("S3_BUCKET"), region: ENV.fetch("S3_REGION", "us-east-1"),
  access_key_id: ENV.fetch("S3_ACCESS_KEY"), secret_access_key: ENV.fetch("S3_SECRET_KEY"),
  max_bytes: 4 * 1024 * 1024, spool_dir: spool)
kept = contract(s3, "s3")
second = s3.put(StringSource.new("second"), content_type: "text/plain").key
links_contract(PresignedLinks.new(s3), kept, read_all(s3, kept), second, "s3")
check "s3: interrupted upload", raised { s3.put(PatternSource.new(2 * 1024 * 1024, 1024 * 1024), content_type: "text/plain") }, "IOError"
check "s3: too large", raised { s3.put(PatternSource.new(4 * 1024 * 1024 + 1), content_type: "text/plain") }, "SpinStorage::TooLarge"
check "s3: spool left empty", Dir.children(spool).length, 0
wrong = SpinStorage::S3.new(endpoint: ENV.fetch("S3_ENDPOINT"), bucket: ENV.fetch("S3_BUCKET"), region: ENV.fetch("S3_REGION", "us-east-1"),
  access_key_id: ENV.fetch("S3_ACCESS_KEY"), secret_access_key: "not-the-secret",
  max_bytes: 1024, spool_dir: spool)
check "s3: wrong secret refused", raised { wrong.put(StringSource.new("x"), content_type: "text/plain") }, "SpinStorage::Error"
check "s3: bad retries", raised { fault_store("http://127.0.0.1:1", spool, -1) }, "ArgumentError"
check "s3: bad max_bytes", raised {
  SpinStorage::S3.new(endpoint: "http://127.0.0.1:1", bucket: "b", region: "r", access_key_id: "a", secret_access_key: "s", max_bytes: 0, spool_dir: spool)
}, "ArgumentError"
corrupting = CorruptingS3.new(endpoint: ENV.fetch("S3_ENDPOINT"), bucket: ENV.fetch("S3_BUCKET"), region: ENV.fetch("S3_REGION", "us-east-1"),
  access_key_id: ENV.fetch("S3_ACCESS_KEY"), secret_access_key: ENV.fetch("S3_SECRET_KEY"),
  max_bytes: 1024, spool_dir: spool)
# rclone serve s3 stores the mismatched bytes anyway (see README); every other store refuses them.
outcome = begin
  stray = corrupting.put(StringSource.new("payload"), content_type: "text/plain").key
  s3.delete(stray)
  "stored"
rescue SpinStorage::Error
  "refused"
end
check "s3: wrong payload hash", outcome, ENV.fetch("S3_SERVER", "rclone") == "rclone" ? "stored" : "refused"
check "s3: spool left empty after the refused hash", Dir.children(spool).length, 0
if ENV.fetch("S3_FAULT_503", "") != ""
  [0, 1].each do |retries|
    faults("s3 fault 503, retries #{retries}", ENV.fetch("S3_FAULT_503"), spool, retries)
    faults("s3 fault drop, retries #{retries}", ENV.fetch("S3_FAULT_DROP"), spool, retries)
    check "s3 fault, retries #{retries}: requests", "#{requests(ENV.fetch("S3_FAULT_503"))} #{requests(ENV.fetch("S3_FAULT_DROP"))}",
      retries == 0 ? "3 3" : "6 6"
  end
  retried(ENV.fetch("S3_FAULT_FLAKY"), spool)
  not_retried(ENV.fetch("S3_FAULT_FLAKY"), spool)
end
[kept, second].each { |key| s3.delete(key) }

puts $failures == 0 ? "all checks pass" : "#{$failures} checks failed"
exit($failures == 0 ? 0 : 1)
