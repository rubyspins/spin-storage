# frozen_string_literal: true

# Opt-in image analysis and resizing over libvips (gem "ruby-vips").
# Blocks untrusted loaders and caps dimensions before decoding pixels.
require_relative "../spin_storage"
begin
  require "vips"
rescue LoadError => e
  raise LoadError, "SpinStorage::Media needs ruby-vips: add `gem \"ruby-vips\"` to your Gemfile (#{e.message})"
end

module SpinStorage
  module Media
    extend self

    Vips.block_untrusted(true)
    Vips.block("VipsForeignLoadOpenslide", true)

    IMAGE_TYPES = %w[image/png image/jpeg image/gif image/webp].freeze
    PREVIEWABLE_TYPES = %w[video/mp4 video/quicktime video/webm application/pdf].freeze
    SAFE_INLINE_TYPES = (IMAGE_TYPES + PREVIEWABLE_TYPES + %w[audio/mpeg audio/mp4 audio/ogg audio/wav audio/flac]).freeze
    MAX_PIXELS = 250_000_000
    MAX_DIMENSION = 65_535

    def image_type?(content_type) = IMAGE_TYPES.include?(content_type)
    def previewable?(content_type) = PREVIEWABLE_TYPES.include?(content_type)
    def inline_allowed?(content_type) = SAFE_INLINE_TYPES.include?(content_type)

    def dimensions_allowed?(width, height, max_dimension: MAX_DIMENSION, max_pixels: MAX_PIXELS)
      width > 0 && height > 0 && width <= max_dimension && height <= max_dimension && width * height <= max_pixels
    end

    # Reads image dimensions lazily from the header without decoding pixels.
    def analyze(path, content_type)
      return { "identified" => true } unless image_type?(content_type)

      image = Vips::Image.new_from_file(path)
      width = image.width
      height = image.height
      return { "identified" => true, "analyzed" => false, "preview" => false } unless width > 0 && height > 0

      meta = { "identified" => true, "analyzed" => true, "width" => width, "height" => height }
      meta["preview"] = false unless dimensions_allowed?(width, height)
      meta
    rescue Vips::Error
      { "identified" => true, "analyzed" => false, "preview" => false }
    end

    # Decodes and downscales source_path into dest_path, returning [width, height] or nil.
    def resize(source_path, dest_path, width:, height:)
      image = Vips::Image.new_from_file("#{source_path}[fail-on=error]")
      return nil unless dimensions_allowed?(image.width, image.height)

      resized = image.thumbnail_image(width, height:, size: :down)
      resized.write_to_file(dest_path)
      [resized.width, resized.height]
    rescue Vips::Error
      nil
    end

    # Whether EXIF orientation turned the resized image 90/270 degrees relative to header dimensions.
    def turned?(original, thumb) = (original["width"].to_i <=> original["height"].to_i) * (thumb["width"].to_i <=> thumb["height"].to_i) < 0

    def variant_filename(filename, ext)
      stem = filename.sub(/\.[^.]+\z/, "")
      "#{stem.empty? ? "image" : stem}.#{ext}"
    end
  end
end
