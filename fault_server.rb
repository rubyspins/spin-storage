# A fake S3 endpoint for bin/s3-check, CRuby only: it reads each request whole, then
# answers 503 to everything (MODE=503) or closes the connection without a word
# (MODE=drop). MODE=flaky keeps objects in memory: it answers a method's first request for a
# key with 503, drops the second and serves the third, except that the key of zeros always
# breaks off in the middle of its bytes. GET /count says how many requests came since the
# last time. The S3 client's handling of a failing store is checked against it.
#
#   ruby fault_server.rb PORT MODE
require "socket"

port = Integer(ARGV.fetch(0))
mode = ARGV.fetch(1)
server = TCPServer.new("127.0.0.1", port)
$stdout.sync = true
puts "listening"
requests = 0
tries = Hash.new(0)
objects = {}
half = "0" * 32
loop do
  client = server.accept
  begin
    length = 0
    verb, path = client.gets.to_s.split
    while (line = client.gets) && line != "\r\n"
      length = line.split(":", 2)[1].to_i if line.downcase.start_with?("content-length:")
    end
    sent = length > 0 ? client.read(length) : ""
    if path == "/count"
      client.write("HTTP/1.1 200 OK\r\nContent-Length: #{requests.to_s.bytesize}\r\nConnection: close\r\n\r\n#{requests}")
      requests = 0
      next
    end
    requests += 1
    turn = tries[[verb, path]] += 1
    if mode == "flaky" && path.end_with?(half)
      client.write("HTTP/1.1 200 OK\r\nContent-Length: 100\r\nConnection: close\r\n\r\n#{"x" * 50}")
    elsif mode == "flaky" && turn % 3 == 0
      objects[path] = sent if verb == "PUT"
      found = objects[path]
      objects.delete(path) if verb == "DELETE"
      status = if found.nil? then "404 Not Found"
               elsif verb == "DELETE" then "204 No Content"
               else "200 OK"
               end
      body = verb == "GET" ? found.to_s : ""
      client.write("HTTP/1.1 #{status}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
    elsif mode == "503" || (mode == "flaky" && turn % 3 == 1)
      body = "<Error><Code>SlowDown</Code><Message>Please reduce your request rate.</Message></Error>"
      client.write("HTTP/1.1 503 Service Unavailable\r\nContent-Type: application/xml\r\n" \
                   "Content-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
    end
  rescue IOError, SystemCallError
    nil
  ensure
    client.close
  end
end
