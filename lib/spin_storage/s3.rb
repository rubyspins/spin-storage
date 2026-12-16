# SpinStorage::S3: the same interface as SpinStorage::Filesystem, on an S3-compatible
# object store (path-style URLs). Requests are signed with aws-sigv4's Signer. aws-sigv4
# is not a dependency of spin-storage: add it to the Gemfile to use this adapter. For a
# native build put vendor/aws-sigv4-native before aws-sigv4 1.12.1's lib on the load path
# (see that file); CRuby uses the gem as shipped.
#
#   store = SpinStorage::S3.new(endpoint: "http://127.0.0.1:9311", bucket: "files",
#     region: "us-east-1", access_key_id: "...", secret_access_key: "...",
#     max_bytes: 20 * 1024 * 1024, spool_dir: "var/spool")
#   store.link(key, expires_in: 300)   # a presigned GET URL, for the client to fetch
#
# A put streams the upload into a temp file in spool_dir first, hashing and counting as
# it goes (so memory stays bounded and an over-size or broken stream never reaches the
# bucket), then sends the file with its SHA-256 as the signed payload hash. AWS S3 refuses
# bytes that do not match it; rclone serve s3 (the local fixture) stores them anyway, so
# the hash is also kept as metadata for readers to check. The temp file is removed either
# way. One PUT per
# object, so max_bytes must stay under the store's single-PUT limit (5 GiB on AWS).
#
# The filename is kept as x-amz-meta-filename, percent-encoded (metadata headers are
# ASCII), and the checksum as x-amz-meta-sha256. A missing key raises NotFound from get
# and metadata; exist? is false; delete returns false. Other failures raise
# SpinStorage::Error with the status and the start of the store's answer, or the class of
# the network error when the connection is refused, dropped or times out. Requests are not
# retried. An untrusted TLS certificate raises OpenSSL::SSL::SSLError.
begin
  require "aws-sigv4"
rescue LoadError
  raise LoadError, 'spin_storage/s3 needs the aws-sigv4 gem: add gem "aws-sigv4", "~> 1.12" to the Gemfile'
end
require "net/http"
require "uri"
require_relative "../spin_storage"

module SpinStorage
  class S3
    attr_reader :bucket, :max_bytes

    def initialize(endpoint:, bucket:, region:, access_key_id:, secret_access_key:, max_bytes:, spool_dir:)
      raise ArgumentError, "max_bytes must be a positive Integer" unless max_bytes.is_a?(Integer) && max_bytes > 0
      @endpoint = endpoint.to_s.chomp("/")
      uri = URI(@endpoint)
      @host = uri.host.to_s
      @port = uri.port.to_i
      @https = uri.scheme == "https"
      @bucket = bucket
      @max_bytes = max_bytes
      @spool = spool_dir
      Dir.mkdir(@spool, 0o700) unless Dir.exist?(@spool)
      @signer = Aws::Sigv4::Signer.new(service: "s3", region: region, access_key_id: access_key_id,
                                       secret_access_key: secret_access_key, uri_escape_path: false)
    end

    def put(io, content_type:, filename: nil)
      type = SpinStorage.check_content_type(content_type)
      name = SpinStorage.check_filename(filename)
      key = SecureRandom.hex(16)
      temp = File.join(@spool, "#{key}.part")
      size = 0
      sha = Digest::SHA256.new
      begin
        File.open(temp, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |out|
          out.binmode
          while (chunk = io.read(CHUNK))
            size += chunk.bytesize
            raise TooLarge, "over #{@max_bytes} bytes" if size > @max_bytes
            sha.update(chunk)
            out.write(chunk)
          end
        end
        digest = sha.hexdigest
        headers = {"content-type" => type, "content-length" => size.to_s, "x-amz-content-sha256" => digest,
                   "x-amz-meta-sha256" => digest, "x-amz-meta-filename" => S3.encode_name(name)}
        File.open(temp, "rb") do |body|
          response = send_request("PUT", key, headers, body)
          raise Error, "S3 PUT #{response.code}: #{response.body.to_s[0, 200]}" unless response.code == "200"
        end
        Metadata.new(key, size, digest, type, name)
      ensure
        File.delete(temp) if File.exist?(temp)
      end
    end

    # Yields the bytes as the store sends them, in chunks of at most 64 KiB. Returns the size.
    def get(key)
      SpinStorage.check_key(key)
      total = 0
      failure = nil
      request("GET", key, {}) do |response|
        if response.code == "200"
          response.read_body do |piece|
            at = 0
            while at < piece.bytesize
              chunk = piece.byteslice(at, CHUNK)
              at += chunk.bytesize
              total += chunk.bytesize
              yield chunk
            end
          end
        else
          failure = response.code == "404" ? "404" : "#{response.code}: #{response.read_body.to_s[0, 200]}"
        end
      end
      raise NotFound, "no object #{key}" if failure == "404"
      raise Error, "S3 GET #{failure}" if failure
      total
    end

    def metadata(key)
      SpinStorage.check_key(key)
      response = send_request("HEAD", key, {}, nil)
      raise NotFound, "no object #{key}" if response.code == "404"
      raise Error, "S3 HEAD #{response.code}" unless response.code == "200"
      Metadata.new(key, response["content-length"].to_i, response["x-amz-meta-sha256"].to_s,
                   response["content-type"].to_s, S3.decode_name(response["x-amz-meta-filename"].to_s))
    end

    def exist?(key)
      SpinStorage.check_key(key)
      code = send_request("HEAD", key, {}, nil).code
      raise Error, "S3 HEAD #{code}" unless code == "200" || code == "404"
      code == "200"
    end

    # Removes the object; false when there was none. (S3's DELETE answers 204 either way,
    # so this asks first: two deletes racing may both answer true.)
    def delete(key)
      return false unless exist?(key)
      code = send_request("DELETE", key, {}, nil).code
      raise Error, "S3 DELETE #{code}" unless code == "204" || code == "200"
      true
    end

    # A presigned GET URL for the object, valid for expires_in seconds (1 to 7 days).
    def link(key, expires_in:, now: Time.now)
      SpinStorage.check_key(key)
      unless expires_in.is_a?(Integer) && expires_in > 0 && expires_in <= Links::MAX_SECONDS
        raise ArgumentError, "expires_in must be 1..#{Links::MAX_SECONDS} seconds"
      end
      @signer.presign_url(http_method: "GET", url: url(key), expires_in: expires_in, time: now,
                         body_digest: "UNSIGNED-PAYLOAD").to_s
    end

    # Metadata headers carry ASCII: the UTF-8 filename is percent-encoded.
    def self.encode_name(name)
      name.b.bytes.map { |byte| byte.chr.match?(/[A-Za-z0-9._-]/) ? byte.chr : format("%%%02X", byte) }.join
    end

    def self.decode_name(text)
      text.b.gsub(/%([0-9A-F]{2})/) { $1.to_i(16).chr }.force_encoding("UTF-8")
    end

    private

    def url(key) = "#{@endpoint}/#{@bucket}/#{key}"

    def send_request(method, key, headers, body_io)
      answer = nil
      request(method, key, headers, body_io) do |response|
        response.read_body unless method == "HEAD"
        answer = response
      end
      answer
    end

    def request(method, key, headers, body_io = nil)
      signed = headers.dup
      signed["x-amz-content-sha256"] ||= "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" # empty body
      signature = @signer.sign_request(http_method: method, url: url(key), headers: signed, body: "")
      req = case method
            when "PUT" then Net::HTTP::Put.new("/#{@bucket}/#{key}")
            when "GET" then Net::HTTP::Get.new("/#{@bucket}/#{key}")
            when "HEAD" then Net::HTTP::Head.new("/#{@bucket}/#{key}")
            else Net::HTTP::Delete.new("/#{@bucket}/#{key}")
            end
      signed.each { |name, value| req[name] = value }
      signature.headers.each { |name, value| req[name] = value }
      req.body_stream = body_io if body_io
      http = Net::HTTP.new(@host, @port)
      http.use_ssl = @https
      # Net::HTTP on CRuby retries an idempotent request once when the connection drops,
      # but a PUT's body stream is spent by then: the retry would send no bytes and hang.
      http.max_retries = 0
      begin
        http.start do |connection|
          connection.request(req) { |response| yield response }
        end
      rescue EOFError, Errno::ECONNRESET, Errno::EPIPE, Errno::ECONNREFUSED, Timeout::Error => e
        raise Error, "S3 #{method} failed: #{e.class}"
      end
    end
  end
end
