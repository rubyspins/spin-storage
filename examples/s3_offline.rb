# Loads the S3 adapter and asks a store that is not listening, so the build and the error
# path are checked without a network. For a native build put vendor/aws-sigv4-native
# before aws-sigv4 1.12.1's lib:
#
#   ruby -I lib examples/s3_offline.rb build/s3-offline
#   $SPINEL_ROOT/bin/spinel --strict-require -I vendor/aws-sigv4-native -I "$AWS_SIGV4_LIB" \
#     -I "$AWS_EVENTSTREAM_LIB" -I lib examples/s3_offline.rb -o build/s3-offline
require "spin_storage/s3"

store = SpinStorage::S3.new(endpoint: "http://127.0.0.1:9", bucket: "files", region: "us-east-1",
                            access_key_id: "offline", secret_access_key: "offline",
                            max_bytes: 1024, spool_dir: ARGV.fetch(0))
puts "bucket #{store.bucket}, max #{store.max_bytes} bytes"
begin
  store.exist?("0123456789abcdef0123456789abcdef")
  puts "no error"
rescue StandardError => e
  puts "unreachable store: #{e.class}"
end
