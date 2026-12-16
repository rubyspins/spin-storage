# The presigning bridge, CRuby only: prints a presigned GET URL for KEY, valid SECONDS.
# Spinel refuses aws-sigv4's presign_url (it calls Time.strptime, whose date package
# defines methods under run-time conditions), so a native app asks this process for its
# links. Credentials come from the same S3_* environment as the app's.
#
#   ruby -I vendor/aws-sigv4-native -I "$AWS_SIGV4_LIB" -I "$AWS_EVENTSTREAM_LIB" -I lib \
#     bridge/presign.rb KEY SECONDS
require_relative "../lib/spin_storage/s3"

abort "usage: presign.rb KEY SECONDS" unless ARGV.length == 2
store = SpinStorage::S3.new(endpoint: ENV.fetch("S3_ENDPOINT"), bucket: ENV.fetch("S3_BUCKET"), region: "us-east-1",
                            access_key_id: ENV.fetch("S3_ACCESS_KEY"), secret_access_key: ENV.fetch("S3_SECRET_KEY"),
                            max_bytes: 1, spool_dir: ENV.fetch("S3_SPOOL", Dir.tmpdir))
puts store.link(ARGV[0], expires_in: ARGV[1].to_i)
