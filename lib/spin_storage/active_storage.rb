# frozen_string_literal: true

# Rails' Active Storage tables and files, without Rails: a Rails app's database and storage/
# directory open as they are, and Rails can open them again. Opt-in; needs spin-off.
#
#   FILES = SpinStorage::ActiveStorage.new("storage", max_bytes: 20 * 1024 * 1024)
#
#   staged = FILES.stage(upload)                      # on disk, not in the database yet
#   gone = db.transaction { FILES.replace(db, "Product", 1, "photo", staged) }
#   FILES.remove(gone)                                # after the commit
#   blob = FILES.find(db, "Product", 1, "photo")      # blob.path, blob.filename, ...
#
# It never opens a transaction: that is the app's. Methods that delete rows return the keys of
# the files nothing uses any more. Pass them to remove once the transaction is committed, so
# that a rollback loses no file. Discard a staged file when its transaction fails.
require "json"
require "securerandom"
require "spinoff"
require_relative "../spin_storage"

module SpinStorage
  class ActiveStorage
    KEY = /\A[A-Za-z0-9]{16,64}\z/
    VARIANT_RECORD = "ActiveStorage::VariantRecord"
    BLOB_RECORD = "ActiveStorage::Blob"

    Staged = Struct.new(:key, :filename, :byte_size, :checksum, :content_type, :path)
    # path is "" when the stored key isn't one this class would open.
    Blob = Struct.new(:id, :key, :filename, :content_type, :byte_size, :checksum, :metadata, :path) do
      # Database values are untyped. In a program with a big Integer, Spinel keeps to_i of one untyped, but not to_s.to_i.
      # :reek:LongParameterList
      def initialize(id, key, filename, content_type, byte_size, checksum, metadata, path)
        super(id.to_s.to_i, key, filename, content_type, byte_size.to_s.to_i, checksum, metadata, path)
      end
    end

    ARG = Spinoff::ARG
    LIST = Spinoff::LIST
    COLUMNS = { active_storage_blobs: %i[id key filename content_type byte_size checksum metadata] }.freeze
    # The two joins an app needs to read blobs together with its own tables.
    ATTACHED = Spinoff.from(:active_storage_attachments).join(:active_storage_blobs, id: :blob_id)
    VARIANTS = Spinoff.from(:active_storage_variant_records)
      .join(:active_storage_attachments, record_id: :id, record_type: Spinoff.lit("'ActiveStorage::VariantRecord'"), name: Spinoff.lit("'image'"))
      .where(active_storage_variant_records: { variation_digest: ARG })
    NEWEST = ATTACHED.where(active_storage_attachments: { record_type: ARG, record_id: ARG, name: ARG })
      .reverse_order(active_storage_attachments: :id).select(COLUMNS).query
    BY_ID = Spinoff.from(:active_storage_blobs).where(id: ARG).query
    VARIANT = VARIANTS.join(:active_storage_blobs, id: :blob_id).where(active_storage_variant_records: { blob_id: ARG }).select(COLUMNS).query
    HAVE_VARIANT = VARIANTS.where(active_storage_variant_records: { blob_id: LIST }).select(active_storage_variant_records: :blob_id).query

    attr_reader :root, :max_bytes

    # service is the name in Rails' config/storage.yml.
    def initialize(root, max_bytes:, service: "local")
      raise ArgumentError, "max_bytes must be a positive Integer" unless max_bytes.is_a?(Integer) && max_bytes > 0

      @root = root
      @max_bytes = max_bytes
      @service = service
    end

    # --- Files ---

    def path_for(key)
      raise InvalidKey, "invalid blob key" unless key.match?(KEY)

      File.join(root, key[0, 2].to_s, key[2, 2].to_s, key)
    end

    def on_disk?(blob) = !blob.nil? && !blob.path.empty? && File.file?(blob.path)

    # Saves an upload (size, filename, save_as) under a new key. Its type comes from its bytes.
    # Raises TooLarge past max_bytes.
    def stage(upload)
      raise TooLarge, "file exceeds #{max_bytes} bytes" if upload.size > max_bytes

      stage_into(upload.filename, "") do |dest|
        upload.save_as(dest)
        raise TooLarge, "file exceeds #{max_bytes} bytes" if File.size(dest) > max_bytes
      end
    end

    # Moves a file the app made, such as a thumbnail, under a new key.
    def stage_path(source, filename:, content_type:)
      stage_into(filename, content_type) do |dest|
        begin
          File.rename(source, dest)
        rescue SystemCallError # another filesystem
          copy(source, dest)
          File.delete(source)
        end
        File.chmod(0o644, dest)
      end
    end

    def discard(staged)
      SpinStorage.remove_file(staged.path, root:) unless staged.nil?
      nil
    end

    # Deletes the files of keys whose rows are gone.
    def remove(keys)
      keys.each { |key| SpinStorage.remove_file(path_for(key), root:) if key.match?(KEY) }
      nil
    end

    # --- Reading ---

    # The newest blob attached to a record under name, or nil.
    def find(db, record_type, record_id, name) = blob_from(NEWEST.first(db, record_type, record_id, name))
    def find_blob(db, id) = blob_from(BY_ID.first(db, id))
    def find_variant(db, blob_id, digest) = blob_from(VARIANT.first(db, digest, blob_id))

    # Those of blob_ids that have this variant.
    def with_variant(db, blob_ids, digest) = blob_ids.empty? ? [] : HAVE_VARIANT.select_map(db, digest, blob_ids).map(&:to_i)

    # A Blob from a row with COLUMNS, or nil.
    def blob_from(row)
      return nil if row.nil?

      key = row["key"].to_s
      Blob.new(row["id"], key, row["filename"].to_s, row["content_type"].to_s, row["byte_size"],
        row["checksum"].to_s, ActiveStorage.parse_metadata(row["metadata"].to_s), key.match?(KEY) ? path_for(key) : "")
    end

    def self.parse_metadata(text)
      parsed = text.empty? ? nil : JSON.parse(text)
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError
      {}
    end

    # --- Writing, inside the app's transaction ---

    def insert_blob(db, staged, metadata = {})
      id = db[:active_storage_blobs].insert(key: staged.key, filename: staged.filename, content_type: staged.content_type,
        metadata: JSON.generate(metadata), service_name: @service, byte_size: staged.byte_size, checksum: staged.checksum, created_at: now)
      Blob.new(id, staged.key, staged.filename, staged.content_type, staged.byte_size, staged.checksum, metadata, staged.path)
    end

    def attach(db, record_type, record_id, name, blob_id)
      db[:active_storage_attachments].insert(name:, record_type:, record_id:, blob_id:, created_at: now)
    end

    def update_metadata(db, blob_id, metadata) = db[:active_storage_blobs].where(id: blob_id).update(metadata: JSON.generate(metadata))

    # Attaches a staged file in place of what the record had under name. Returns keys to remove.
    def replace(db, record_type, record_id, name, staged, metadata = {})
      gone = detach(db, record_type, [record_id], name:)
      attach(db, record_type, record_id, name, insert_blob(db, staged, metadata).id)
      gone
    end

    # Detaches everything from these records, or only what is under name. Returns keys to remove.
    def detach(db, record_type, record_ids, name: "")
      return [] if record_ids.empty?

      attached = db[:active_storage_attachments].where(record_type:, record_id: record_ids)
      attached = attached.where(name:) unless name.empty?
      ids = attached.distinct.select_map(:blob_id).map(&:to_i)
      attached.delete
      delete_blobs(db, ids)
    end

    # Keeps a resized copy, and returns its blob. When another process was first, that is the
    # other's: discard the staged file if the keys differ.
    def store_variant(db, blob_id, digest, staged, metadata = {})
      found = find_variant(db, blob_id, digest)
      return found unless found.nil?

      variants = db[:active_storage_variant_records]
      variants.where(blob_id:, variation_digest: digest).delete # one without its image
      blob = insert_blob(db, staged, metadata)
      attach(db, VARIANT_RECORD, variants.insert(blob_id:, variation_digest: digest), "image", blob.id)
      blob
    end

    # Deletes those of the blobs that nothing is attached to, with their variants and the
    # previews Rails made of them. Returns keys to remove.
    def delete_blobs(db, blob_ids)
      gone = []
      ids = unattached(db, blob_ids)
      until ids.empty?
        gone |= ids
        ids = unattached(db, delete_made_from(db, ids)) - gone
      end
      return [] if gone.empty?

      blobs = db[:active_storage_blobs].where(id: gone)
      keys = blobs.select_map(:key).map(&:to_s)
      blobs.delete
      keys
    end

    # What a blob's checksum is computed with. Override it to do work between chunks.
    def checksum(path) = SpinStorage.checksum_md5(path)

    private

    def now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")

    def stage_into(filename, content_type)
      key = SecureRandom.hex(14)
      dest = path_for(key)
      SpinStorage.make_dir(File.dirname(dest))
      yield dest
      type = content_type.empty? ? SpinStorage.sniff(dest) : content_type
      Staged.new(key, SpinStorage.sanitize_filename(filename), File.size(dest), checksum(dest), type, dest)
    rescue StandardError
      SpinStorage.remove_file(dest, root:) unless dest.nil?
      raise
    end

    def copy(source, dest)
      File.open(source, "rb") do |from|
        File.open(dest, "wb") do |to|
          while (chunk = from.read(CHUNK))
            to.write(chunk)
          end
        end
      end
    end

    def unattached(db, blob_ids)
      return [] if blob_ids.empty?

      blob_ids - db[:active_storage_attachments].where(blob_id: blob_ids).select_map(:blob_id).map(&:to_i)
    end

    # Deletes the variant records of blobs and what is attached to them and to the blobs
    # themselves. Returns the ids of the blobs that were attached.
    def delete_made_from(db, blob_ids)
      previews = db[:active_storage_attachments].where(record_type: BLOB_RECORD, record_id: blob_ids)
      ids = previews.select_map(:blob_id).map(&:to_i)
      previews.delete
      return ids unless db.table_exists?("active_storage_variant_records") # apps from before Rails 6.1

      variants = db[:active_storage_variant_records].where(blob_id: blob_ids)
      images = db[:active_storage_attachments].where(record_type: VARIANT_RECORD, record_id: variants.select(:id))
      ids |= images.select_map(:blob_id).map(&:to_i)
      images.delete
      variants.delete
      ids
    end
  end
end
