# frozen_string_literal: true

require 'spec_helper'
require 'tempfile'
require 'timeout'
require 'tmpdir'

describe Plaintext::ExternalCommandHandler do

  subject { passthrough_handler }

  if File.executable?('/bin/cat')
    it 'Should keep non-ASCII characters of the command output intact' do
      file = File.new('spec/fixtures/files/text-with-umlaut.txt', 'r')

      expect(subject.text(file, max_size: 4096))
        .to match /In der Küche hat es eine Kaffeemaschine, mañana habrá café/
    end

    it 'Should return a utf8 encoded string' do
      file = File.new('spec/fixtures/files/text-with-umlaut.txt', 'r')

      expect(subject.text(file, max_size: 4096).encoding.name).to eq 'UTF-8'
      expect(subject.text(file).encoding.name).to eq 'UTF-8'
    end

    # the size limit is applied to the raw byte stream, so it may well cut
    # through a multi byte character
    it 'Should only replace the character the size limit cuts in half' do
      file = File.new('spec/fixtures/files/text-with-umlaut.txt', 'r')

      # 57 bytes covers everything up to and including the first byte of the
      # 'ñ' in 'mañana'
      text = subject.text(file, max_size: 57)

      expect(text).to eq 'lorem ipsum In der Küche hat es eine Kaffeemaschine, ma?'
      expect(text).to be_valid_encoding
    end

    # The command is killed by SIGPIPE (or fails to write) once nobody reads
    # its output any more. More output than fits into the pipe is needed for
    # that to happen.
    it 'Should not take a command cut off by the size limit for a failed one' do
      Tempfile.create('large') do |file|
        file.write('lorem ipsum ' * 100_000)
        file.flush

        expect(subject.text(file, max_size: 11)).to eq 'lorem ipsum'
      end
    end
  else
    warn "#{described_class.name} could not be tested as /bin/cat is not available."
  end

  it 'Should raise if the command exits with a non-zero status' do
    failing_handler = Class.new(described_class) do
      def initialize
        @content_type = 'text/plain'
        @command = ['/bin/sh', '-c', 'exit 3', Plaintext::ExternalCommandHandler::FILE_PLACEHOLDER]
      end
    end.new
    file = File.new('spec/fixtures/files/text.txt', 'r')

    expect { failing_handler.text(file) }
      .to raise_error(Plaintext::CommandFailed, %r{/bin/sh -c exit 3 .*text\.txt failed: pid \d+ exit 3})
  end

  it 'Should raise if the command fails after writing less than the size limit' do
    failing_handler = Class.new(described_class) do
      def initialize
        @content_type = 'text/plain'
        @command = ['/bin/sh', '-c', 'echo lorem; exit 3', Plaintext::ExternalCommandHandler::FILE_PLACEHOLDER]
      end
    end.new

    expect { failing_handler.text('spec/fixtures/files/text.txt', max_size: 100) }
      .to raise_error(Plaintext::CommandFailed, /exit 3/)
  end

  describe 'STDERR of the command' do
    def run(script, **options)
      subject.shellout(['/bin/sh', '-c', script], options, &:read)
    end

    # the command line is part of the message and contains the script, so the
    # expectations are anchored on what follows the exit status

    it 'Should end the CommandFailed message with the tail of STDERR' do
      # more than fits into a pipe, so the command blocks unless it is drained
      script = 'echo first-line >&2; head -c 1000000 /dev/zero | tr "\0" x >&2; echo last-line >&2; exit 3'

      expect {
        expect { run(script) }.to raise_error(Plaintext::CommandFailed) { |error|
          reason = error.message.split('exit 3: ', 2).last
          # the last 1000 bytes, less the final newline
          expect(reason).to eq('x' * 990 + 'last-line')
        }
      }.to output(/first-line.*last-line/m).to_stderr_from_any_process
    end

    it 'Should leave the message alone if STDERR is empty' do
      expect { run('exit 3') }.to raise_error(Plaintext::CommandFailed, /exit 3\z/)
    end

    it 'Should replace invalid UTF-8 and control characters' do
      expect {
        expect { run('printf "\377 \342\200\256\033bad\000" >&2; exit 3') }
          .to raise_error(Plaintext::CommandFailed, /exit 3: \? bad\z/)
      }.to output.to_stderr_from_any_process
    end

    it 'Should report the reason of a command reading a file on STDIN' do
      File.open('spec/fixtures/files/text.txt', 'rb') do |file|
        expect {
          expect { run('head -c 5 >&2; exit 3', stdin: file) }
            .to raise_error(Plaintext::CommandFailed, /exit 3: lorem\z/)
        }.to output('lorem').to_stderr_from_any_process
      end
    end

    it 'Should pass STDERR of a successful command on' do
      expect { expect(run('echo warning >&2; echo out')).to eq "out\n" }
        .to output("warning\n").to_stderr_from_any_process
    end

    it 'Should pass STDERR of a command cut off by the size limit on' do
      expect {
        expect(subject.shellout(['/bin/sh', '-c', 'echo warning >&2; echo lorem ipsum']) { |io| io.read(5) })
          .to eq 'lorem'
      }.to output(/warning/).to_stderr_from_any_process
    end

    it 'Should keep the reason if the command line and STDERR differ in encoding' do
      cmd = ['/bin/sh', '-c', 'printf "\303\251" >&2; exit 3', "\xC3\xA9".b]

      expect {
        expect { subject.shellout(cmd) }.to raise_error(Plaintext::CommandFailed) { |error|
          expect(error.message).to be_valid_encoding
          expect(error.message).to end_with("exit 3: \u00E9")
        }
      }.to output.to_stderr_from_any_process
    end

    it 'Should leave a STDERR redirect given with the command alone' do
      # autoclose would close the real STDERR once this object is collected
      [:err, 2, STDERR, IO.for_fd(2, autoclose: false), [:err]].each do |fd|
        cmd = ['/bin/sh', '-c', 'echo merged >&2', { fd => [:child, :out] }]

        expect(subject.shellout(cmd, &:read)).to eq "merged\n"
      end
    end

    it 'Should keep draining if STDERR cannot be written to' do
      allow(STDERR).to receive(:write).and_raise(Errno::EPIPE)
      script = 'head -c 1000000 /dev/zero | tr "\0" x >&2; echo last-line >&2; exit 3'

      # timeout ends the command if nobody drains it, instead of hanging
      expect { subject.shellout(['timeout', '10', '/bin/sh', '-c', script], &:read) }
        .to raise_error(Plaintext::CommandFailed, /exit 3: x+last-line\z/)
      expect(STDERR).to have_received(:write).at_least(:once)
    end

    it 'Should keep the reason if STDERR does not take the output in time' do
      Dir.mktmpdir do |dir|
        stuck = File.join(dir, 'stuck')
        allow(STDERR).to receive(:write) { File.write(stuck, '') && sleep }
        # the reason is only written once forwarding is stuck
        script = "echo first >&2; while [ ! -e '#{stuck}' ]; do sleep 0.05; done; " \
                 'head -c 2000 /dev/zero | tr "\0" x >&2; echo reason >&2; exit 3'

        expect { subject.shellout(['timeout', '10', '/bin/sh', '-c', script], &:read) }
          .to raise_error(Plaintext::CommandFailed) { |error|
            expect(error.message.split('exit 3: ', 2).last).to eq('x' * 993 + 'reason')
          }
        expect(STDERR).to have_received(:write).at_least(:once)
      end
    end

    it 'Should not wait for a process keeping STDERR open' do
      started = Time.now
      left_behind = nil

      expect {
        expect { run('sleep 5 >/dev/null & echo "reason $!" >&2; exit 3') }
          .to raise_error(Plaintext::CommandFailed, /exit 3: reason \d+\z/) { |error|
            left_behind = error.message[/\d+\z/].to_i
          }
      }.to output.to_stderr_from_any_process
      expect(Time.now - started).to be < 3
    ensure
      Process.kill(:KILL, left_behind) if left_behind
    end

    it 'Should not wait longer for a caller deferring interrupts' do
      started = Time.now

      Thread.handle_interrupt(Object => :never) do
        expect { run('sleep 4 >/dev/null & exit 3') }.to raise_error(Plaintext::CommandFailed)
      end
      expect(Time.now - started).to be < 3
    end

    it 'Should clean up if a timeout interrupts the wait for STDERR' do
      # some Ruby versions start a thread on the first use of Timeout
      Timeout.timeout(1) {}
      threads = Thread.list

      expect { Timeout.timeout(0.5) { run('sleep 2 >/dev/null & exit 3') } }
        .to raise_error(Timeout::Error)
      expect(Thread.list - threads).to be_empty
    end
  end
end
