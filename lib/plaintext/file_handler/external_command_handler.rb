# frozen_string_literal: true

require 'pathname'

module Plaintext
  # Raised when an extraction command exits with a non-zero status. Whatever
  # the command wrote to STDOUT before failing is discarded. The status does
  # not count if the output was not read to its end, because of a size limit:
  # the command then fails to write the rest.
  #
  # The message ends with the last part of what the command wrote to STDERR,
  # which may quote the document it was reading.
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

    # how much of the command's STDERR ends up in the CommandFailed message
    STDERR_TAIL_BYTES = 1_000
    STDERR_CHUNK_BYTES = 16_384
    # how long to wait for STDERR to close once the command has exited, a
    # process it left behind may hold it open
    STDERR_GRACE_SECONDS = 1
    # how many chunks to still read from the pipe after that, a pipe holds at
    # most 1 MB unless the system is configured otherwise
    STDERR_DRAIN_CHUNKS = 64

    def shellout(cmd, options = {}, &block)
      stdin = options[:stdin]
      mode, redirection = stdin ? ["r", { in: stdin }] : ["r+", {}]
      cut_off = false
      result, status, stderr_tail = tee_stderr do |err|
        # a redirect of its own in cmd wins, a second one would raise
        redirection = redirection.merge(err: err) unless redirects_stderr?(cmd)
        output = IO.popen(cmd, mode, **redirection) do |io|
          # only the command may hold the write end, or STDERR never ends
          err.close
          io.binmode
          io.close_write unless stdin || options[:write_stdin]
          if block_given?
            data = block.call(io)
            cut_off = !io.eof?
            data
          end
        end
        [output, $?]
      end
      raise CommandFailed, failure_message(cmd, status, stderr_tail) unless cut_off || status.success?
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

    def redirects_stderr?(cmd)
      cmd.is_a?(Array) && cmd.last.is_a?(Hash) &&
        cmd.last.keys.flatten.any? do |fd|
          fd == :err || (fd.respond_to?(:fileno) ? fd.fileno : fd) == 2
        end
    end

    # Yields the write end of a pipe to use as the STDERR of a command. What
    # arrives there is passed on to STDERR right away, and the last
    # STDERR_TAIL_BYTES of it are returned after the block's values.
    def tee_stderr
      reader, writer = IO.pipe
      tail = ''.b
      thread = Thread.new do
        # kill has to work even if the caller defers interrupts
        Thread.handle_interrupt(Object => :immediate) { forward_stderr(reader, tail) }
      end
      # tail is complete only once the ensure clause is done with the thread
      [*yield(writer), tail]
    ensure
      writer&.close
      begin
        thread&.join(STDERR_GRACE_SECONDS)
      ensure
        # also when a Timeout interrupts the wait
        thread&.kill&.join
        drain_stderr(reader, tail) if reader
        reader&.close
      end
    end

    def forward_stderr(reader, tail)
      loop do
        chunk = reader.readpartial(STDERR_CHUNK_BYTES)
        tail << chunk
        trim_tail(tail)
        begin
          STDERR.write(chunk)
        rescue StandardError
          # STDERR is closed, broken or cannot take these bytes. Nothing may
          # end this thread, the command blocks once nobody drains its pipe.
        end
      end
    rescue EOFError
      # all writers are gone
    end

    # The thread may have been killed while STDERR did not take its output, with
    # the reason still waiting in the pipe. Keep it for the message.
    def drain_stderr(reader, tail)
      STDERR_DRAIN_CHUNKS.times do
        chunk = reader.read_nonblock(STDERR_CHUNK_BYTES, exception: false)
        break unless chunk.is_a?(String)

        tail << chunk
        trim_tail(tail)
      end
      # the thread may have been killed between appending and trimming
      trim_tail(tail)
    end

    def trim_tail(tail)
      excess = tail.bytesize - STDERR_TAIL_BYTES
      tail.slice!(0, excess) if excess > 0
    end

    def failure_message(cmd, status, stderr_tail)
      message = "#{cmd.join(' ')} failed: #{status}"
      # the tail starts anywhere, maybe in the middle of a character
      # control and format characters, e.g. terminal escapes or direction
      # overrides, do not belong in a message
      reason = stderr_tail.dup.force_encoding('UTF-8').scrub('?').gsub(/[[:cntrl:]\p{Cf}]/, ' ').squish
      return message if reason.empty?

      # the path and the reason need not have compatible encodings
      # (not interpolated: Ruby 2.7 freezes an interpolated literal)
      (message.b << ': ' << reason.b).force_encoding('UTF-8').scrub('?')
    end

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
