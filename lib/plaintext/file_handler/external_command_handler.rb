# frozen_string_literal: true

require 'pathname'

module Plaintext
  # Raised when an extraction command exits with a non-zero status. Whatever
  # the command wrote to STDOUT before failing is discarded. The status does
  # not count if the output was not read to its end, because of a size limit:
  # the command then fails to write the rest.
  class CommandFailed < StandardError; end

  class ExternalCommandHandler < FileHandler
    # TODO: Extract this to a proper module
    # Executes the given command through IO.popen and yields an IO object
    # representing STDIN / STDOUT
    #
    # Due to how popen works the command will be executed directly without
    # involving the shell if cmd is an array.
    #
    # The command reads its STDIN from options[:stdin], an open file. Without
    # it, STDIN is empty, or left to the block if options[:write_stdin] is set.
    require 'fileutils'

    FILE_PLACEHOLDER = '__FILE__'.freeze

    def shellout(cmd, options = {}, &block)
      stdin = options[:stdin]
      mode, redirection = stdin ? ["r", { in: stdin }] : ["r+", {}]
      cut_off = false
      result = IO.popen(cmd, mode, **redirection) do |io|
        io.binmode
        io.close_write unless stdin || options[:write_stdin]
        if block_given?
          output = block.call(io)
          cut_off = !io.eof?
          output
        end
      end
      raise CommandFailed, "#{cmd.join(' ')} failed: #{$?}" unless cut_off || $?.success?
      result
    end

    def text(file, options = {})
      cmd = @command.dup
      cmd[cmd.index(FILE_PLACEHOLDER)] = Pathname(file).to_s
      shellout(cmd) { |io| read io, options[:max_size] }.to_s
    end


    def accept?(content_type)
      super and available?
    end

    def available?
      @command.present? and File.executable?(@command[0])
    end

    def self.available?
      new.available?
    end

    private

    # Encoding the command writes its output in. Commands that can be told to
    # produce UTF-8 are configured to do so (see plaintext.yml.example), the
    # output of those that cannot is converted by #read.
    def output_encoding
      'UTF-8'
    end

    def read(io, max_size = nil)
      Plaintext::CodesetUtil.to_utf8 io.read(max_size), output_encoding
    end
  end
end
