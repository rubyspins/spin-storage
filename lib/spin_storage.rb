# SpinStorage: files kept outside the database, behind one small interface. This file has
# the interface and the filesystem adapter; it needs no Road and no Spinoff, and runs on
# CRuby and as a Spinel native binary.
#
#   store = SpinStorage::Filesystem.new("var/files", max_bytes: 20 * 1024 * 1024)
#   object = File.open(upload_path, "rb") do |io|
#     store.put(io, content_type: "image/png", filename: "猫.png")   # streamed in chunks
#   end
#   object.key                       # "3f/9a/3f9a…" (generated, 32 hex digits)
#   store.get(object.key) { |chunk| response << chunk }   # streamed out
#   store.metadata(object.key)       # SpinStorage::Metadata: size, sha256, type, filename
#   store.exist?(object.key)
#   store.delete(object.key)         # true, or false when it was already gone
#
# Keys are generated, never taken from a user: 32 random hex digits, stored under two
# directory levels. A key that does not have that shape is refused with InvalidKey before
# anything touches the disk, so no key can name a path outside the root.
#
# A put writes to a temp file in the root's tmp/ directory, counting bytes and hashing as
# it goes, and renames it into place only when the whole stream is in and fsynced. A
# stream over max_bytes raises TooLarge, and an error while reading the stream propagates.
# Either way the temp file is removed, so a failed put leaves nothing behind. A key is
# never overwritten: every put makes a new object. A missing key raises NotFound from get
# and metadata; exist? is false and delete returns false.
#
# Access control is the app's: the store serves whatever key it is given. For a link that
# works without the app's session (an <img src>, a download handed to another service),
# SpinStorage::Links signs a key and an expiry time with HMAC-SHA256; the app checks the
# link before it serves the object. The S3 adapter's presigned URLs do the same job.
require "digest"
require_relative "spin_storage/version"
require "openssl"
require "securerandom"

module SpinStorage
  CHUNK = 64 * 1024
  KEY = /\A[0-9a-f]{32}\z/

  class Error < StandardError; end
  class InvalidKey < Error; end
  class NotFound < Error; end
  class TooLarge < Error; end
  class LinkExpired < Error; end
  class BadSignature < Error; end

  # What a put records next to the bytes.
  class Metadata
    attr_reader :key, :size, :sha256, :content_type, :filename

    def initialize(key, size, sha256, content_type, filename)
      @key = key
      @size = size
      @sha256 = sha256
      @content_type = content_type
      @filename = filename
    end

    def to_s = "#{@key} #{@size} bytes #{@content_type} sha256=#{@sha256} filename=#{@filename}"
  end

  def self.check_key(key)
    raise InvalidKey, "not a storage key" unless key.is_a?(String) && KEY.match?(key)
    key
  end

  # A content type such as "image/png" or "text/plain; charset=utf-8": no control
  # characters, at most 255 bytes.
  def self.check_content_type(type)
    unless type.is_a?(String) && type.bytesize.between?(3, 255) && type.include?("/") && type.match?(/\A[\x21-\x7e][\x20-\x7e]*\z/)
      raise ArgumentError, "content_type must be a MIME type such as image/png"
    end
    type
  end

  # The original filename, kept as metadata only (it never becomes a path): valid UTF-8,
  # no control characters, at most 255 bytes.
  def self.check_filename(name)
    return "" if name.nil?
    ok = name.is_a?(String) && name.bytesize <= 255 && name.dup.force_encoding("UTF-8").valid_encoding? &&
         !name.match?(/[\x00-\x1f\x7f]/)
    raise ArgumentError, "filename must be UTF-8 text without control characters, up to 255 bytes" unless ok
    name.dup.force_encoding("UTF-8")
  end

  # Short-lived links to objects of a store whose bytes the app serves (the filesystem
  # adapter): sign gives the query string, verify checks it and returns the key.
  #
  #   links = SpinStorage::Links.new(ENV.fetch("STORAGE_LINK_SECRET"))  # 32 bytes or more
  #   "/files/#{key}?#{links.sign(key, expires_in: 300)}"
  #   links.verify(key, params["expires"], params["signature"])  # raises unless valid
  #
  # A link is valid until its expiry second, and only for its key. The secret never leaves
  # the app; rotate it to revoke every link at once.
  class Links
    MAX_SECONDS = 7 * 24 * 3600

    def initialize(secret)
      raise ArgumentError, "a link secret needs 32 bytes or more" unless secret.is_a?(String) && secret.bytesize >= 32
      @secret = secret
    end

    def sign(key, expires_in:, now: Time.now)
      SpinStorage.check_key(key)
      unless expires_in.is_a?(Integer) && expires_in > 0 && expires_in <= MAX_SECONDS
        raise ArgumentError, "expires_in must be 1..#{MAX_SECONDS} seconds"
      end
      expires = now.to_i + expires_in
      "expires=#{expires}&signature=#{signature(key, expires)}"
    end

    # Raises InvalidKey, BadSignature or LinkExpired; returns the key when the link holds.
    def verify(key, expires, signature, now: Time.now)
      SpinStorage.check_key(key)
      text = expires.to_s
      given = signature.to_s
      raise BadSignature, "malformed link" unless text.match?(/\A[0-9]{1,12}\z/) && given.match?(/\A[0-9a-f]{64}\z/)
      raise BadSignature, "signature does not match" unless OpenSSL.fixed_length_secure_compare(signature(key, text.to_i), given)
      raise LinkExpired, "link expired" if now.to_i >= text.to_i
      key
    end

    private

    def signature(key, expires) = OpenSSL::HMAC.hexdigest("SHA256", @secret, "spin-storage link\n#{key}\n#{expires}")
  end

  class Filesystem
    attr_reader :root, :max_bytes

    def initialize(root, max_bytes:)
      raise ArgumentError, "max_bytes must be a positive Integer" unless max_bytes.is_a?(Integer) && max_bytes > 0
      @root = root
      @max_bytes = max_bytes
      make_dir(@root)
      make_dir(File.join(@root, "tmp"))
    end

    # Reads io (anything with read(n), returning nil at the end) to its end and stores it
    # under a new key. Returns the Metadata.
    def put(io, content_type:, filename: nil)
      type = SpinStorage.check_content_type(content_type)
      name = SpinStorage.check_filename(filename)
      key = SecureRandom.hex(16)
      temp = File.join(@root, "tmp", "#{key}.part")
      size = 0
      sha = Digest::SHA256.new
      stored = false
      begin
        File.open(temp, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |out|
          out.binmode
          while (chunk = io.read(CHUNK))
            size += chunk.bytesize
            raise TooLarge, "over #{@max_bytes} bytes" if size > @max_bytes
            sha.update(chunk)
            out.write(chunk)
          end
          out.flush
          out.fsync
        end
        meta = Metadata.new(key, size, sha.hexdigest, type, name)
        dir = directory(key)
        make_dir(File.dirname(dir))
        make_dir(dir)
        File.write("#{temp}.meta", encode(meta))
        File.rename("#{temp}.meta", meta_path(key))
        File.rename(temp, data_path(key))
        File.chmod(0o644, data_path(key))
        stored = true
        meta
      ensure
        unless stored
          File.delete(temp) if File.exist?(temp)
          File.delete("#{temp}.meta") if File.exist?("#{temp}.meta")
          File.delete(meta_path(key)) if File.exist?(meta_path(key)) && !File.exist?(data_path(key))
        end
      end
    end

    # Yields the bytes in chunks of up to 64 KiB. Returns the size.
    def get(key)
      path = data_path(SpinStorage.check_key(key))
      raise NotFound, "no object #{key}" unless File.exist?(path)
      total = 0
      File.open(path, "rb") do |file|
        while (chunk = file.read(CHUNK))
          total += chunk.bytesize
          yield chunk
        end
      end
      total
    end

    def metadata(key)
      path = meta_path(SpinStorage.check_key(key))
      raise NotFound, "no object #{key}" unless File.exist?(path) && File.exist?(data_path(key))
      decode(key, File.binread(path))
    end

    def exist?(key) = File.exist?(data_path(SpinStorage.check_key(key)))

    # Where the bytes are, for a server that streams a file from disk (Road's
    # res.send_path). Filesystem only: other adapters have no local path.
    def path(key)
      file = data_path(SpinStorage.check_key(key))
      raise NotFound, "no object #{key}" unless File.exist?(file)
      file
    end

    # Removes the object; false when there was none.
    def delete(key)
      path = data_path(SpinStorage.check_key(key))
      existed = File.exist?(path)
      File.delete(path) if existed
      File.delete(meta_path(key)) if File.exist?(meta_path(key))
      existed
    end

    # Every stored key, for a sweep that compares them with the app's records. Order is
    # the directory's, so sort when it matters.
    def each_key
      Dir.children(@root).each do |top|
        next unless top.match?(/\A[0-9a-f]{2}\z/)
        Dir.children(File.join(@root, top)).each do |second|
          Dir.children(File.join(@root, top, second)).each { |name| yield name if KEY.match?(name) }
        end
      end
      nil
    end

    # Temp files of puts that never finished (a crash mid-upload), older than age_s.
    # Returns how many were removed.
    def clean_partial(age_s, now = Time.now)
      removed = 0
      tmp = File.join(@root, "tmp")
      Dir.children(tmp).each do |name|
        path = File.join(tmp, name)
        next unless name.end_with?(".part", ".part.meta") && now - File.mtime(path) > age_s
        File.delete(path)
        removed += 1
      end
      removed
    end

    private

    def directory(key) = File.join(@root, key[0, 2], key[2, 2])
    def data_path(key) = File.join(directory(key), key)
    def meta_path(key) = File.join(directory(key), "#{key}.meta")

    def make_dir(dir)
      Dir.mkdir(dir, 0o755) unless Dir.exist?(dir)
    end

    # One field per line: size, sha256, content type, then the filename (which may be
    # empty, and can hold no line break).
    def encode(meta) = "spin-storage 1\n#{meta.size}\n#{meta.sha256}\n#{meta.content_type}\n#{meta.filename}\n"

    def decode(key, text)
      lines = text.force_encoding("UTF-8").split("\n", -1)
      raise Error, "unreadable metadata for #{key}" unless lines[0] == "spin-storage 1" && lines.length >= 6
      Metadata.new(key, lines[1].to_i, lines[2], lines[3], lines[4])
    end
  end
end
