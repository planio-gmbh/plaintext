# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

describe Plaintext::ImageHandler do

  subject { described_class.new }

  if described_class.available?
    it 'Should extract text from png files' do
      file = File.new('spec/fixtures/files/image.png', 'r')

      expect(subject.text(file)).to match /Enable two-factor authentication/
    end
    it 'Should extract text from jpeg files' do
      file = File.new('spec/fixtures/files/image.jpg', 'r')

      expect(subject.text(file)).to match /Enable two-factor authentication/
    end
    it 'Should extract text from tiff files' do
      file = File.new('spec/fixtures/files/image.tiff', 'r')

      expect(subject.text(file)).to match /Enable two-factor authentication/
      expect(Plaintext::Resolver.new(file, 'image/tiff').text).to match /zeee spbp 7uhp hc7s/
    end
    it 'Should extract empty text from images without text' do
      file = File.new('spec/fixtures/files/image-without-text.jpg', 'r')

      expect(subject.text(file)).to be_empty
      expect(Plaintext::Resolver.new(file, 'image/jpeg').text).to be_empty
    end
    it 'Should extract text from images declared as another type of image' do
      file = File.new('spec/fixtures/files/image.png', 'r')

      expect(Plaintext::Resolver.new(file, 'image/jpeg').text).to match /Enable two-factor authentication/
    end
    it 'Should accept a path string or a pathname as input' do
      path = 'spec/fixtures/files/image.png'

      expect(subject.text(path)).to match /Enable two-factor authentication/
      expect(subject.text(Pathname(path))).to match /Enable two-factor authentication/
    end
    it 'Should only extract text up to given size limit' do
      file = File.new('spec/fixtures/files/image.png', 'r')

      expect(subject.text(file, max_size: 10).bytesize).to eq 10
    end

    # tesseract takes a file that is not an image for a list of paths, and
    # returns the text of every image on that list.
    describe 'with a list of paths to other images' do
      # expanded here, as the examples run in another directory
      image = File.expand_path('spec/fixtures/files/image.png')

      around do |example|
        Dir.mktmpdir { |dir| Dir.chdir(dir) { example.run } }
      end

      described_class::CONTENT_TYPES.each do |content_type|
        it "Should return nil if the list is declared as #{content_type}" do
          File.write('upload', "#{image}\n")

          expect(subject.text('upload')).to be_nil
          expect(Plaintext::Resolver.new('upload', content_type).text).to be_nil
        end
      end

      it 'Should return nil if the list starts with an incomplete signature' do
        File.binwrite('upload', "\x89PNG\n#{image}\n".b)

        expect(subject.text('upload')).to be_nil
      end

      it 'Should return nil for an empty file' do
        File.write('upload', '')

        expect(subject.text('upload')).to be_nil
      end

      # Given a file name, tesseract falls back to reading a TIFF it cannot
      # open as a list. The list ends at the first NUL byte, so all it can
      # name is the start of the signature.
      { 'II*' => "II*\x00".b, 'MM' => "MM\x00*".b }.each do |name, signature|
        it "Should not read a broken TIFF starting with #{signature.inspect} as a list" do
          FileUtils.cp(image, name)
          File.binwrite('upload', signature + "\n#{image}\n".b)

          expect { expect(subject.text('upload')).to be_empty }
            .to output(/tiff stream not opened/).to_stderr_from_any_process
        end
      end
    end
  else
    warn "#{described_class.name} could not be tested as external program is not available."
  end
end
