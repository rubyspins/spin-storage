# frozen_string_literal: true

require "aws-sigv4"

time = Time.utc(2026, 1, 2, 3, 4, 5)
url = "https://127.0.0.1:9443/spin-test/space%20and%20%E3%83%AB%2B.txt?a=2&a=1"
signer = Aws::Sigv4::Signer.new(service: "s3", region: "us-east-1",
  access_key_id: "synthetic-key", secret_access_key: "synthetic-secret", uri_escape_path: false)
["GET", "HEAD", "PUT", "DELETE"].each do |method|
  body = method == "PUT" ? "Ruby ルビー" : ""
  sha = OpenSSL::Digest::SHA256.hexdigest(body)
  header = {"host" => "127.0.0.1:9443", "x-amz-date" => "20260102T030405Z",
    "x-amz-content-sha256" => sha, "x-amz-meta-filename" => "  sample   name  "}
  result = signer.sign_request(http_method: method, url: url, headers: header, body: "")
  puts method
  puts result.headers["authorization"]
  puts result.headers["x-amz-content-sha256"]
end
[1, 300, 604800].each do |expires|
  puts signer.presign_url(http_method: "GET", url: url, expires_in: expires, time: time,
    body_digest: "UNSIGNED-PAYLOAD").to_s
end
