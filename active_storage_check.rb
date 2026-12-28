# Active Storage on a database with Rails' schema and foreign keys, on CRuby and natively
# (bin/check compares the two). Needs spin-off.
#
#   ruby -I lib -I SPINOFF/lib active_storage_check.rb build/active-storage-ruby
require_relative "contract"
require_relative "lib/spin_storage/active_storage"
require "spinoff/sqlite"

SCHEMA = [
  'CREATE TABLE "active_storage_blobs" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "key" varchar NOT NULL, "filename" varchar NOT NULL, ' \
  '"content_type" varchar, "metadata" text, "service_name" varchar NOT NULL, "byte_size" bigint NOT NULL, "checksum" varchar, "created_at" datetime(6) NOT NULL)',
  'CREATE UNIQUE INDEX "index_active_storage_blobs_on_key" ON "active_storage_blobs" ("key")',
  'CREATE TABLE "active_storage_attachments" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar NOT NULL, "record_type" varchar NOT NULL, ' \
  '"record_id" bigint NOT NULL, "blob_id" bigint NOT NULL REFERENCES "active_storage_blobs" ("id"), "created_at" datetime(6) NOT NULL)',
  'CREATE UNIQUE INDEX "index_active_storage_attachments_uniqueness" ON "active_storage_attachments" ("record_type", "record_id", "name", "blob_id")',
  'CREATE TABLE "active_storage_variant_records" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, ' \
  '"blob_id" bigint NOT NULL REFERENCES "active_storage_blobs" ("id"), "variation_digest" varchar NOT NULL)',
  'CREATE UNIQUE INDEX "index_active_storage_variant_records_uniqueness" ON "active_storage_variant_records" ("blob_id", "variation_digest")'
].freeze
PNG = "\x89PNG\r\n\x1A\n".b

# What the app's web framework gives for an uploaded file.
class Upload
  attr_reader :filename, :size

  def initialize(filename, bytes, size = bytes.bytesize)
    @filename = filename
    @bytes = bytes
    @size = size
  end

  def save_as(path) = File.binwrite(path, @bytes)
end

DIR = ARGV.length > 0 ? ARGV[0] : "build/active-storage"
SpinStorage.make_dir(DIR)
root = File.join(DIR, "storage")
path = File.join(DIR, "app.sqlite3")
["", "-wal", "-shm"].each { |suffix| File.delete(path + suffix) if File.exist?(path + suffix) }
db = Spinoff.sqlite(path, journal_mode: "wal", foreign_keys: true)
SCHEMA.each { |sql| db.run(sql) }

files = SpinStorage::ActiveStorage.new(root, max_bytes: 1000)
on_disk = -> { Dir.glob(File.join(root, "**", "*")).count { |file| File.file?(file) } }
rows = -> { %i[active_storage_blobs active_storage_attachments active_storage_variant_records].map { |table| db[table].count } }

# Attach and read.
staged = files.stage(Upload.new("../猫.png", "#{PNG}one".b))
check "stage: name, size, type", [staged.filename, staged.byte_size, staged.content_type], ["猫.png", 11, "image/png"]
check "stage: Rails' layout", staged.path == File.join(root, staged.key[0, 2], staged.key[2, 2], staged.key), true
check "replace: nothing to remove at first", db.transaction { files.replace(db, "Product", 1, "photo", staged, { "width" => 3 }) }, []
blob = files.find(db, "Product", 1, "photo")
check "find", [blob.filename, blob.byte_size, blob.content_type, blob.metadata, blob.checksum], ["猫.png", 11, "image/png", { "width" => 3 }, Digest::MD5.base64digest("#{PNG}one".b)]
check "find: on disk", [files.on_disk?(blob), File.binread(blob.path) == "#{PNG}one".b], [true, true]
check "find: another name, record or type",
  [files.find(db, "Product", 1, "logo"), files.find(db, "Product", 2, "photo"), files.find(db, "User", 1, "photo")], [nil, nil, nil]
check "find_blob", [files.find_blob(db, blob.id).key == blob.key, files.find_blob(db, 999)], [true, nil]
files.update_metadata(db, blob.id, { "width" => 4 })
check "update_metadata", files.find_blob(db, blob.id).metadata, { "width" => 4 }
service = db[:active_storage_blobs].first
check "service name", service["service_name"], "local"

# Limits.
check "too large as announced", raised { files.stage(Upload.new("a", "a" * 1001)) }, "SpinStorage::TooLarge"
check "too large on disk", raised { files.stage(Upload.new("a", "a" * 1001, 5)) }, "SpinStorage::TooLarge"
check "too large: nothing left behind", on_disk.call, 1
check "bad key", raised { files.path_for("../../etc/passwd") }, "SpinStorage::InvalidKey"
check "bad max_bytes", raised { SpinStorage::ActiveStorage.new(root, max_bytes: 0) }, "ArgumentError"

# A variant, and a second process that lost the race.
made = File.join(DIR, "made.webp")
File.write(made, "small")
thumb = files.stage_path(made, filename: "猫.webp", content_type: "image/webp")
check "stage_path moves the file", [File.exist?(made), thumb.content_type, thumb.byte_size], [false, "image/webp", 5]
check "store_variant", db.transaction { files.store_variant(db, blob.id, "digest", thumb) }.key == thumb.key, true
File.write(made, "other")
late = files.stage_path(made, filename: "猫.webp", content_type: "image/webp")
winner = db.transaction { files.store_variant(db, blob.id, "digest", late) }
check "store_variant: the first one stays", winner.key == thumb.key, true
files.discard(late)
check "find_variant", [files.find_variant(db, blob.id, "digest").key == thumb.key, files.find_variant(db, blob.id, "none")], [true, nil]
check "with_variant", [files.with_variant(db, [blob.id, 999], "digest"), files.with_variant(db, [], "digest")], [[blob.id], []]

# The preview image that Rails makes of a video or PDF, with a variant of its own.
File.write(made, "still")
still = files.insert_blob(db, files.stage_path(made, filename: "still.jpg", content_type: "image/jpeg"))
files.attach(db, "ActiveStorage::Blob", blob.id, "preview_image", still.id)
File.write(made, "tiny")
files.store_variant(db, still.id, "digest", files.stage_path(made, filename: "tiny.webp", content_type: "image/webp"))
check "before replacing", [rows.call, on_disk.call], [[4, 4, 2], 4]

# A blob on two records stays until the last one lets go.
files.attach(db, "Product", 2, "photo", blob.id)
check "detach: still in use", db.transaction { files.detach(db, "Product", [2]) }, []

# A rollback loses no file.
second = files.stage(Upload.new("two.txt", "two"))
begin
  db.transaction do
    files.replace(db, "Product", 1, "photo", second)
    raise ArgumentError, "the app changed its mind"
  end
rescue ArgumentError
  files.discard(second)
end
check "rollback", [rows.call, on_disk.call, files.find(db, "Product", 1, "photo").key == blob.key], [[4, 4, 2], 4, true]

# Replacing deletes the old file with everything made from it.
third = files.stage(Upload.new("three.html", "<html>three"))
check "HTML gets no type of its own", third.content_type, "application/octet-stream"
gone = db.transaction { files.replace(db, "Product", 1, "photo", third) }
check "replace: keys to remove", gone.length, 4
files.remove(gone)
check "replace: rows and files", [rows.call, on_disk.call], [[1, 1, 0], 1]
check "replace: the new one", files.find(db, "Product", 1, "photo").filename, "three.html"

# Only the named attachment, then all of them, of several records.
db.transaction do
  files.attach(db, "Product", 3, "photo", files.insert_blob(db, files.stage(Upload.new("p", "p"))).id)
  files.attach(db, "Product", 3, "manual", files.insert_blob(db, files.stage(Upload.new("m", "m"))).id)
end
files.remove(db.transaction { files.detach(db, "Product", [3], name: "manual") })
check "detach by name", [files.find(db, "Product", 3, "manual"), files.find(db, "Product", 3, "photo").filename], [nil, "p"]
check "detach nothing", files.detach(db, "Product", []), []
files.remove(db.transaction { files.detach(db, "Product", [1, 3]) })
check "detach several", [rows.call, on_disk.call], [[0, 0, 0], 0]

# Rows Rails or someone else wrote.
now = "2026-12-01 10:00:00.000000"
bad = db[:active_storage_blobs].insert(key: "../../secret", filename: "x", content_type: nil, metadata: "not json", service_name: "local",
  byte_size: 1, checksum: nil, created_at: now)
odd = files.find_blob(db, bad)
check "a key that isn't one", [odd.path, files.on_disk?(odd), odd.metadata, odd.content_type], ["", false, {}, ""]
files.remove(["../../secret"])

# An app from before Rails 6.1 has no table for variants.
db.run("DROP TABLE active_storage_variant_records")
files.attach(db, "Product", 4, "photo", files.insert_blob(db, files.stage(Upload.new("old", "old"))).id)
files.remove(db.transaction { files.detach(db, "Product", [4]) })
check "no table for variants", [files.find(db, "Product", 4, "photo"), on_disk.call], [nil, 0]
db.close

puts $failures == 0 ? "all checks pass" : "#{$failures} checks failed"
exit($failures == 0 ? 0 : 1)
