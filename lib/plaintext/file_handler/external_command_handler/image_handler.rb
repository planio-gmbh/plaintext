# frozen_string_literal: true

module Plaintext
  class ImageHandler < ExternalCommandHandler
    CONTENT_TYPES = [
        'image/jpeg',
        'image/png',
        'image/tiff'
    ]
    DEFAULT = [
        '/usr/bin/tesseract', '__FILE__', 'stdout', 'quiet'
    ].freeze

    # The first bytes by which tesseract recognizes these images
    SIGNATURES = [
        "\x89PNG\r\n\x1A\n".b, # PNG
        "\xFF\xD8\xFF".b,      # JPEG
        "II*\x00".b,           # TIFF, little endian
        "MM\x00*".b            # TIFF, big endian
    ].freeze

    def initialize
      @content_types = CONTENT_TYPES
      @command = Plaintext::Configuration['tesseract'] || DEFAULT
    end

    # Returns nil if the file is not an image, no matter what its content type
    # claims: tesseract takes such a file for a list of paths, and returns the
    # text of every image on that list.
    #
    # The signature alone does not prevent this. Given a file name, tesseract
    # also reads a TIFF that it cannot open as a list. On STDIN only the first
    # bytes matter, so it gets the file there.
    def text(file, options = {})
      File.open(file, 'rb') do |image|
        return unless image?(image)

        cmd = @command.map { |arg| arg == FILE_PLACEHOLDER ? 'stdin' : arg }
        shellout(cmd, stdin: image) { |io| read io, options[:max_size] }.to_s
      end
    end

    private

    def image?(io)
      head = io.read(SIGNATURES.map(&:bytesize).max).to_s
      io.rewind
      SIGNATURES.any? { |signature| head.start_with? signature }
    end
  end
end
