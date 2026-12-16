# Documents: a Road app that takes streamed uploads into SpinStorage and keeps a row per
# file in SQLite. It shows the order that keeps the two in step:
#
#   1. store.put the upload (a new key, so a retry never overwrites anything)
#   2. insert the row that owns the key: this commit is the point the file exists
#   3. if the insert fails, delete the object before answering
#
# A crash between 1 and 2 leaves an object no row owns; Documents.sweep removes those once
# they are older than any upload in flight. Deleting a document removes the row first and
# the object after the commit, so a crash there also leaves only an orphan for the sweep,
# never a row whose file is gone.
#
#   POST   /documents        multipart "file"; 201 {"id","filename","size","sha256"}
#   GET    /documents/:id    {"id","filename","size","link"} with a link valid for 5 minutes
#   DELETE /documents/:id    204
#   GET    /files/:key?expires=..&signature=..   the bytes, streamed from disk
#
# Access policy is the app's: here the x-user header names the caller (a stand-in for a
# real session) and a document is visible only to its owner. Each owner has a quota of
# QUOTA_BYTES (DOCUMENTS_QUOTA, default 1 MiB), enforced by a trigger, so the database can
# refuse a row after the bytes are already stored.
require "road"
require "spinoff"
require_relative "../lib/spin_storage"

module Documents
  QUOTA_BYTES = ENV.fetch("DOCUMENTS_QUOTA", "1048576").to_i # per owner
  LINK_SECONDS = 300
  @db = nil
  @store = nil
  @links = nil
  @dir = nil
  @now = nil

  SCHEMA = <<~SQL
    CREATE TABLE IF NOT EXISTS documents (
      id INTEGER PRIMARY KEY,
      owner TEXT NOT NULL,
      storage_key TEXT NOT NULL UNIQUE,
      filename TEXT NOT NULL,
      size INTEGER NOT NULL
    );
    CREATE TRIGGER IF NOT EXISTS documents_quota BEFORE INSERT ON documents
    WHEN (SELECT coalesce(sum(size), 0) FROM documents WHERE owner = NEW.owner) + NEW.size > #{QUOTA_BYTES}
    BEGIN SELECT RAISE(ABORT, 'quota exceeded'); END;
  SQL

  # The data directory (database and files), DOCUMENTS_DIR or "documents-data".
  def self.dir = @dir ||= ENV.fetch("DOCUMENTS_DIR", "documents-data")

  def self.dir=(dir)
    @dir = dir
  end

  def self.db
    current = @db
    return current if current
    Dir.mkdir(dir) unless Dir.exist?(dir)
    opened = Spinoff.sqlite(File.join(dir, "documents.sqlite3"), journal_mode: "wal",
                            busy_timeout: ENV.fetch("DOCUMENTS_BUSY_MS", "2000").to_i)
    opened.run(SCHEMA)
    @db = opened
  end

  def self.store
    current = @store
    return current if current
    Dir.mkdir(dir) unless Dir.exist?(dir)
    @store = SpinStorage::Filesystem.new(File.join(dir, "files"), max_bytes: 8 * 1024 * 1024)
  end

  # DOCUMENTS_LINK_SECRET: 32 bytes or more, the same in every process of the app.
  def self.links = @links ||= SpinStorage::Links.new(ENV.fetch("DOCUMENTS_LINK_SECRET"))

  # The clock for links; tests fix it.
  def self.now = @now || Time.now

  def self.now=(time)
    @now = time
  end

  # The owner's document, or nil (another owner's is nil too: it is not theirs to see).
  def self.find(owner, id)
    found = nil
    db.each_row("SELECT id, storage_key, filename, size FROM documents WHERE id = ? AND owner = ?", [id, owner]) do |row|
      found = row
    end
    found
  end

  # Objects no row owns, older than age_s seconds (younger ones may be uploads whose
  # insert has not happened yet). Returns how many it removed.
  def self.sweep(age_s, now = Time.now)
    owned = {}
    db.each_values("SELECT storage_key FROM documents", []) { |row| owned[row[0]] = true }
    stale = []
    store.each_key { |key| stale << key unless owned[key] || now - File.mtime(store.path(key)) <= age_s }
    stale.each { |key| store.delete(key) }
    stale.length
  end

  # "C:\\Users\\ada\\猫.png" -> "猫.png": the name only, kept as metadata.
  def self.base_name(name)
    last = name.to_s.split(%r{[/\\]}).last
    last.nil? || last.empty? ? "upload" : last
  end

  # A Content-Disposition naming the original file, percent-encoded (RFC 6266/5987) so
  # any UTF-8 name fits a header.
  def self.disposition(filename)
    encoded = filename.b.bytes.map { |byte| byte.chr.match?(/[A-Za-z0-9._-]/) ? byte.chr : format("%%%02X", byte) }.join
    "attachment; filename*=UTF-8''#{encoded}"
  end
end

# The held bytes of a small upload, read like a file.
class HeldBytes
  def initialize(bytes)
    @bytes = bytes
    @at = 0
  end

  def read(n)
    return nil if @at >= @bytes.bytesize
    chunk = @bytes.byteslice(@at, n)
    @at += chunk.bytesize
    chunk
  end
end

class DocumentsApp < Road
  post "/documents" do
    owner = header("x-user").to_s
    halt 401, {error: "who_are_you"} if owner.empty?
    sent = upload("file")
    halt 422, {error: "invalid", fields: {file: "is required"}} if sent.nil?
    type = sent.content_type.to_s.empty? ? "application/octet-stream" : sent.content_type.to_s
    name = Documents.base_name(sent.filename)
    store = Documents.store
    begin
      temp = sent.path
      meta = if temp
               File.open(temp, "rb") { |io| store.put(io, content_type: type, filename: name) }
             else
               store.put(HeldBytes.new(sent.data), content_type: type, filename: name)
             end
    rescue SpinStorage::TooLarge
      halt 413, {error: "too_large"}
    rescue ArgumentError => e
      halt 422, {error: "invalid", fields: {file: e.message}}
    end
    begin
      Documents.db.write("INSERT INTO documents (owner, storage_key, filename, size) VALUES (?, ?, ?, ?)",
                         [owner, meta.key, meta.filename, meta.size])
    rescue Spinoff::DatabaseBusy
      store.delete(meta.key)
      set_header "retry-after", "1"
      halt 503, {error: "busy", retry: "send the whole upload again"}
    rescue Spinoff::SQLiteError => e
      store.delete(meta.key)
      halt 422, {error: "quota_exceeded"} if e.message.include?("quota exceeded")
      raise e
    end
    status 201
    {id: Documents.db.last_insert_id, filename: meta.filename, size: meta.size, sha256: meta.sha256}
  end

  get "/documents/:id(int)" do |id|
    row = Documents.find(header("x-user").to_s, id)
    halt 404, {error: "not_found"} if row.nil?
    key = row["storage_key"].to_s
    link = "/files/#{key}?#{Documents.links.sign(key, expires_in: Documents::LINK_SECONDS, now: Documents.now)}"
    {id: row["id"], filename: row["filename"], size: row["size"], link: link}
  end

  delete "/documents/:id(int)" do |id|
    row = Documents.find(header("x-user").to_s, id)
    halt 404, {error: "not_found"} if row.nil?
    Documents.db.write("DELETE FROM documents WHERE id = ?", [id])
    Documents.store.delete(row["storage_key"].to_s) # after the commit; a crash here leaves an orphan
    status 204
    ""
  end

  get "/files/:key" do |key|
    begin
      Documents.links.verify(key, query["expires"], query["signature"], now: Documents.now)
      meta = Documents.store.metadata(key)
      set_header "content-disposition", Documents.disposition(meta.filename)
      set_header "cache-control", "private, max-age=#{Documents::LINK_SECONDS}"
      res.send_path(meta.content_type, Documents.store.path(key))
      nil
    rescue SpinStorage::LinkExpired
      halt 410, {error: "link_expired"}
    rescue SpinStorage::BadSignature
      halt 403, {error: "bad_link"}
    rescue SpinStorage::InvalidKey, SpinStorage::NotFound
      halt 404, {error: "not_found"}
    end
  end

  not_found { {error: "not_found"} }
  error { |_e| {error: "internal"} }
end
