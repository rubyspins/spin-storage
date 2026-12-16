# A fake S3 endpoint for bin/s3-check, CRuby only: it reads each request whole, then
# answers 503 to everything (MODE=503) or closes the connection without a word
# (MODE=drop). The S3 client's handling of a failing store is checked against it.
#
#   ruby fault_server.rb PORT MODE
require "socket"

port = Integer(ARGV.fetch(0))
mode = ARGV.fetch(1)
server = TCPServer.new("127.0.0.1", port)
$stdout.sync = true
puts "listening"
loop do
  client = server.accept
  begin
    length = 0
    while (line = client.gets) && line != "\r\n"
      length = line.split(":", 2)[1].to_i if line.downcase.start_with?("content-length:")
    end
    client.read(length) if length > 0
    if mode == "503"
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
