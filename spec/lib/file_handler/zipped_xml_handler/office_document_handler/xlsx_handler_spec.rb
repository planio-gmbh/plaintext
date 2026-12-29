# frozen_string_literal: true

require 'spec_helper'

describe Plaintext::XlsxHandler do

  subject { described_class.new }

  it 'Should extract text from .xlsx files' do
    file = File.new('spec/fixtures/files/spreadsheet.xlsx', 'r')

    expect(subject.text(file)).to match /lorem ipsum/

    expect(Plaintext::Resolver.new(file, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet').text).to(
        match /lorem ipsum fulltext find me!/
    )
  end

  it 'Should return an empty text for a .xlsx file without strings' do
    # only numbers: such a file has no xl/sharedStrings.xml
    file = File.new('spec/fixtures/files/spreadsheet-without-text.xlsx', 'r')

    expect(subject.text(file)).to eq ''

    expect(Plaintext::Resolver.new(file, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet').text).to(
        eq ''
    )
  end
end