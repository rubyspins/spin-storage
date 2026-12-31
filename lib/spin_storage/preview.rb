# frozen_string_literal: true

# Opt-in video and PDF still extraction over ffmpeg / pdftoppm and libvips.
require_relative "media"

module SpinStorage
  module Preview
    extend self

    TIMEOUT = 10.0
    MAX_FRAME_PIXELS = 40_000_000
    MAX_STILL_BYTES = 16 * 1024 * 1024
    # macOS refuses an address-space limit below its default (EINVAL).
    MAX_MEMORY = 1 << (RUBY_PLATFORM.include?("darwin") ? 62 : 30)
    DEMUXERS = { "video/mp4" => "mov", "video/quicktime" => "mov", "video/webm" => "matroska" }.freeze

    class Failed < SpinStorage::Error; end
    Still = Struct.new(:path, :width, :height)

    # Extracts the first frame (video) or first page (PDF) to "<dest_base>.webp" and returns Still.
    # Cleans up the intermediate "<dest_base>.png". Raises Failed when extraction or decoding fails.
    def extract(source_path, content_type, dest_base, width: 1200, height: 800, timeout: TIMEOUT)
      frame = "#{dest_base}.png"
      target = "#{dest_base}.webp"
      if content_type == "application/pdf"
        run("pdftoppm", timeout, "-f", "1", "-l", "1", "-singlefile", "-cropbox", "-scale-to", width.to_s, "-png", source_path, dest_base)
      else
        scale = "scale=w='min(#{width},iw)':h='min(#{height},ih)':force_original_aspect_ratio=decrease"
        run("ffmpeg", timeout, "-nostdin", "-v", "error", "-threads", "1", "-filter_threads", "1", "-protocol_whitelist", "file",
          "-max_pixels", MAX_FRAME_PIXELS.to_s, "-f", DEMUXERS.fetch(content_type), "-i", source_path, "-map", "0:v:0",
          "-frames:v", "1", "-an", "-sn", "-dn", "-vf", scale, "-f", "image2", "-c:v", "png", "-y", frame)
      end
      shrink(frame, target, width, height)
    ensure
      SpinStorage.remove_file(frame) if frame
    end

    private

    def shrink(frame, target, width, height)
      raise Failed, "no still" unless File.file?(frame)
      raise Failed, "still over #{MAX_STILL_BYTES} bytes" if File.size(frame) > MAX_STILL_BYTES

      image = Vips::Image.new_from_file("#{frame}[fail-on=error]")
      raise Failed, "still of #{image.width}x#{image.height}" unless Media.dimensions_allowed?(image.width, image.height)

      thumb = image.thumbnail_image(width, height:, size: :down)
      thumb.write_to_file(target)
      Still.new(target, thumb.width, thumb.height)
    end

    def run(name, timeout, *args)
      pid = Process.spawn(name, *args, in: File::NULL, out: File::NULL, err: File::NULL, rlimit_cpu: timeout.to_i, rlimit_as: MAX_MEMORY)
      wait_for(name, pid, timeout)
    rescue SystemCallError
      raise Failed, "#{name} is not installed"
    end

    def wait_for(name, pid, timeout)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        done = Process.waitpid2(pid, Process::WNOHANG)
        return (raise Failed, "#{name} failed" unless done[1].success?) unless done.nil?

        stop(name, pid, timeout) if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep 0.02
      end
    end

    def stop(name, pid, timeout)
      Process.kill("KILL", pid)
    rescue Errno::ESRCH
      nil
    ensure
      Process.waitpid2(pid)
      raise Failed, "#{name} took over #{timeout.to_i} seconds"
    end
  end
end
