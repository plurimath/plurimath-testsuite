# frozen_string_literal: true

require_relative "spec_helper"
require_relative "../scripts/validate-facade-successors"

RSpec.describe FacadeSuccessors do
  let(:profile) { described_class.load(REPO_ROOT, "writer-escaped-brace-v1") }
  let(:entry) { profile.fetch("cases").first }
  let(:rows) do
    YAML.safe_load_file(File.join(REPO_ROOT, entry.fetch("source").fetch("path")), aliases: false)
      .fetch("cases")
  end
  let(:targets) { %w[asciimath latex mathml unicodemath omml html] }

  it "validates one successor, its frozen source untouched" do
    expect(profile.fetch("cases").size).to eq(1)
    expect(entry.fetch("source").values_at("path", "id")).to eq(
      ["corpus/latex/fences.yaml", "latex-fence-curly-escaped"],
    )
    expect(entry.fetch("expected").keys.sort).to eq((targets - ["latex"]).sort)
  end

  it "writes the brace in every target the LaTeX escape reached, LaTeX alone unchanged" do
    original = Marshal.load(Marshal.dump(rows))
    old = rows.find { |row| row.fetch("id") == "latex-fence-curly-escaped" }
    successor = described_class.select(profile, entry.fetch("source").fetch("path"), rows)
      .find { |row| row.fetch("id") == entry.fetch("id") }

    expect(successor.except("id", "expected")).to eq(old.except("id", "expected"))
    expect(successor["expected"]["latex"]).to eq(old["expected"]["latex"])
    (targets - ["latex"]).each do |target|
      expect(successor["expected"][target]).not_to eq(old["expected"][target])
    end
    expect(old["expected"]["omml"]).to include('<m:begChr m:val="\{"')
    expect(successor["expected"]["omml"]).to include('<m:begChr m:val="{"/>')
    expect(successor["expected"]["omml"]).not_to include('\{')
    expect(successor["expected"]["asciimath"]).to eq("{a}")
    expect(successor["expected"]["unicodemath"]).to eq("{a}")
    expect(successor["expected"]["html"]).to eq("<i>{</i>a<i>}</i>")
    expect(successor["expected"]["mathml"]).to include("<mo>{</mo>")
    expect(rows).to eq(original)
  end

  it "admits every target a corpus row records in the schema, and still no other" do
    schema = JSON.parse(File.read(File.join(REPO_ROOT, "schema/facade-successors.json")))
    admitted = schema.fetch("properties").fetch("cases").fetch("items")
      .fetch("properties").fetch("expected").fetch("properties").keys
    expect(admitted.sort).to eq(%w[asciimath html latex mathml omml unicodemath])
    expect(Testsuite::JsonSchema::Schema.new(schema, "facade").validate(profile)).to be_empty

    data = Marshal.load(Marshal.dump(profile))
    data.fetch("cases").first["expected"]["yaml"] = "a: 1"
    expect(Testsuite::JsonSchema::Schema.new(schema, "facade").validate(data)).not_to be_empty
  end

  it "rejects a missing or duplicated selected source instead of skipping it" do
    path = entry.fetch("source").fetch("path")
    expect { described_class.select(profile, path, []) }
      .to raise_error(described_class::Error, /missing or duplicated/)
    row = { "id" => entry.fetch("source").fetch("id") }
    expect { described_class.select(profile, path, [row, row]) }
      .to raise_error(described_class::Error, /missing or duplicated/)
  end
end
