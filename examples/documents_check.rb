# Drives examples/documents.rb in process with Road::Testing::Client, on CRuby and as a
# native binary (bin/check compares the outputs):
#
#   DOCUMENTS_LINK_SECRET=... DOCUMENTS_BUSY_MS=100 \
#     ruby -I lib -I "$SPINOFF_LIB" -I "$ROAD_LIB" examples/documents_check.rb build/documents-ruby
require_relative "documents"
require "road/testing"

$failures = 0

def check(label, actual, expected)
  ok = actual == expected
  $failures += 1 unless ok
  puts "#{ok ? "ok  " : "FAIL"} #{label}: #{actual}#{ok ? "" : " (expected #{expected})"}"
end

BOUNDARY = "----SpinStorageBoundary4c1f"

def multipart(filename, type, bytes)
  "--#{BOUNDARY}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"#{filename}\"\r\nContent-Type: #{type}\r\n\r\n".b +
    bytes.b + "\r\n--#{BOUNDARY}--\r\n".b
end

def post_file(client, user, filename, type, bytes)
  body = multipart(filename, type, bytes)
  headers = {"Content-Type" => "multipart/form-data; boundary=#{BOUNDARY}", "Content-Length" => body.bytesize.to_s}
  headers["x-user"] = user unless user.empty?
  client.request("POST", "/documents", headers: headers, body: body)
end

def objects
  count = 0
  Documents.store.each_key { |_key| count += 1 }
  count
end

def field(body, name)
  found = body.dup.force_encoding("UTF-8").match(/"#{name}":"?([^",}]*)/)
  found ? found[1] : ""
end

# The file a streamed response would send: the test client stops at the head.
def streamed(client, target)
  client.get(target)
  "not streamed"
rescue Road::Testing::UnsupportedResponse
  path = DocumentsApp.handler.file_to_send
  path ? File.binread(path) : "no file"
end

dir = ARGV.length > 0 ? ARGV[0] : "build/documents"
Dir.mkdir(File.dirname(dir)) unless Dir.exist?(File.dirname(dir))
Documents.dir = dir
now = Time.at(1_800_000_000)
Documents.now = now
client = Road::Testing::Client.new(DocumentsApp)
photo = "\x89PNG\r\n\x1a\n\x00\xff\x00--\r\n".b
blob = ((0...256).map { |i| i.chr }.join.b * 2400) # 600 KiB, every byte value

check "no user", post_file(client, "", "a.txt", "text/plain", "x").status, 401
first = post_file(client, "ada", "C:\\Users\\ada\\猫の写真.png", "image/png", photo)
check "upload", "#{first.status} #{field(first.body, "filename")} #{field(first.body, "size")}", "201 猫の写真.png #{photo.bytesize}"
check "checksum", field(first.body, "sha256") == Digest::SHA256.hexdigest(photo), true
second = post_file(client, "ada", "blob.bin", "application/octet-stream", blob)
check "second upload", "#{second.status} #{field(second.body, "size")}", "201 #{blob.bytesize}"
check "objects stored", objects, 2

over = post_file(client, "ada", "again.bin", "application/octet-stream", blob)
check "quota refused after the bytes were stored", "#{over.status} #{over.body.dup.force_encoding("UTF-8")}", '422 {"error":"quota_exceeded"}'
check "refused upload removed", objects, 2

other = Spinoff.sqlite(File.join(dir, "documents.sqlite3"), journal_mode: "wal", busy_timeout: 0)
busy = nil
other.transaction(immediate: true) { busy = post_file(client, "bob", "notes.txt", "text/plain; charset=utf-8", "Ура") }
check "locked database", "#{busy.status} #{busy.header("retry-after")} #{busy.body.dup.force_encoding("UTF-8")}",
      '503 1 {"error":"busy","retry":"send the whole upload again"}'
check "busy upload removed", objects, 2
retried = post_file(client, "bob", "notes.txt", "text/plain; charset=utf-8", "Ура")
check "retry after the lock", "#{retried.status} #{field(retried.body, "id")}", "201 3"
other.close

shown = client.get("/documents/1", headers: {"x-user" => "ada"})
link = field(shown.body, "link")
check "document", "#{shown.status} #{field(shown.body, "filename")} #{link.start_with?("/files/")}", "200 猫の写真.png true"
check "not the owner", client.get("/documents/1", headers: {"x-user" => "bob"}).status, 404
check "link streams the bytes", streamed(client, link) == photo, true
check "file response type", DocumentsApp.handler.file_to_send.to_s.end_with?(link.split("?")[0].split("/").last), true
Documents.now = now + 300
check "expired link", client.get(link).body.dup.force_encoding("UTF-8"), '{"error":"link_expired"}'
Documents.now = now
key2 = field(client.get("/documents/2", headers: {"x-user" => "ada"}).body, "link").split("?")[0]
check "signature names one key", client.get("#{key2}?#{link.split("?")[1]}").status, 403
check "tampered signature", client.get(link[0..-2] + (link[-1] == "0" ? "1" : "0")).status, 403
check "not a key", client.get("/files/..%2f..%2fetc%2fpasswd?expires=1&signature=#{"0" * 64}").status, 404
check "disposition", Documents.disposition("猫 a.png"), "attachment; filename*=UTF-8''%E7%8C%AB%20a.png"

check "delete by another user", client.request("DELETE", "/documents/2", headers: {"x-user" => "bob"}).status, 404
check "delete", client.request("DELETE", "/documents/2", headers: {"x-user" => "ada"}).status, 204
check "deleted object gone", [objects, client.get("/documents/2", headers: {"x-user" => "ada"}).status], [2, 404]
check "quota freed", post_file(client, "ada", "again.bin", "application/octet-stream", blob).status, 201

orphan = Documents.store.put(HeldBytes.new("crashed before its row"), content_type: "text/plain").key
check "young orphan kept", Documents.sweep(3600), 0
check "old orphan swept", [Documents.sweep(3600, Time.now + 7200), Documents.store.exist?(orphan), objects], [1, false, 3]

puts $failures == 0 ? "all checks pass" : "#{$failures} checks failed"
exit($failures == 0 ? 0 : 1)
