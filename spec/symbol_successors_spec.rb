# frozen_string_literal: true

require "json"
require "digest"
require_relative "spec_helper"

RSpec.describe "symbol rendering successors" do
  targets = %w[asciimath latex unicodemath omml mathml html].freeze

  Dir.glob(File.join(REPO_ROOT, "contracts/symbols/*.json")).sort.each do |path|
    context File.basename(path) do
      let(:contract) { JSON.parse(File.read(path)) }
      let(:fixture) { YAML.safe_load_file(File.join(REPO_ROOT, contract.fetch("fixture")), aliases: false) }

      it "names its profile, fixture digest and frozen rows" do
        expect(contract.fetch("schema")).to eq("plurimath-testsuite/symbol-successors/1")
        expect(contract.fetch("profile")).to eq(File.basename(path, ".json"))
        expect(contract.fetch("fixture")).to eq("fixtures/symbol-renderings.yaml")
        expect(contract.fetch("fixture_sha256")).to eq(Digest::SHA256.file(File.join(REPO_ROOT, "fixtures/symbol-renderings.yaml")).hexdigest)
      end

      it "supersedes only the named frozen symbol rows" do
        rows = fixture.fetch("cases")
        contract.fetch("cases").each do |entry|
          row = rows.find { |item| item.fetch("id") == entry.fetch("id") }
          expect(row).not_to be_nil
          expect(row.fetch("class")).to eq(entry.fetch("class"))
          expect(entry.fetch("expected").keys.sort).to eq(targets.sort)
          expect(entry.fetch("expected")).not_to eq(row.fetch("expected"))
          entry.fetch("expected").each_key do |target|
            expect(row.fetch("expected")).to have_key(target)
          end
        end
      end
    end
  end
end
