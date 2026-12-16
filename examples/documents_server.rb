# The documents app as a native server, with a sweep command for orphaned objects:
#
#   $SPINEL_ROOT/bin/spinel --strict-require -I lib -I "$SPINOFF_LIB" -I "$ROAD_LIB" \
#     examples/documents_server.rb -o build/documents
#   DOCUMENTS_LINK_SECRET=... MAX_BODY=16777216 PORT=4600 build/documents serve
#   build/documents sweep 3600     # remove objects no row owns, older than an hour
require_relative "documents"
require "road/server"
require "road/cli"

cli = Road::CLI.new("documents")
cli.command("serve", "Serve HTTP until SIGTERM") do |_args|
  Road::Server.from_env(DocumentsApp.handler).run
  0
end
cli.command("sweep", "Remove stored objects no document owns, older than SECONDS (default 3600)") do |args|
  age = args.empty? ? 3600 : args[0].to_i
  puts "documents: swept #{Documents.sweep(age)} orphaned objects"
  0
end
cli.default("serve")
exit cli.run(ARGV)
