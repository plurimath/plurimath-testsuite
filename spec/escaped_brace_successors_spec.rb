# frozen_string_literal: true

require_relative "spec_helper"
require_relative "../scripts/validate-facade-successors"

RSpec.describe FacadeSuccessors do
  let(:first) { described_class.load(REPO_ROOT, "writer-escaped-brace-v1") }
  let(:profile) { described_class.load(REPO_ROOT, "writer-escaped-brace-v2") }
  let(:entry) { profile.fetch("cases").first }
  let(:rows) do
    YAML.safe_load_file(File.join(REPO_ROOT, entry.fetch("source").fetch("path")), aliases: false)
      .fetch("cases")
  end
  let(:targets) { %w[asciimath mathml unicodemath omml html] }

  def schema
    JSON.parse(File.read(File.join(REPO_ROOT, "schema/facade-successors.json")))
  end

  it "validates one successor in each version, their frozen source untouched" do
    [first, profile].each do |data|
      expect(data.fetch("cases").size).to eq(1)
      source = data.fetch("cases").first.fetch("source")
      expect(source.values_at("path", "id")).to eq(
        ["corpus/latex/fences.yaml", "latex-fence-curly-escaped"],
      )
      expect(data.fetch("cases").first.fetch("expected").keys.sort).to eq(targets.sort)
    end
    expect(first.fetch("cases").first).not_to have_key("model")
    expect(entry).to have_key("model")
  end

  it "writes the brace in every target the LaTeX escape reached, LaTeX alone unchanged" do
    original = Marshal.load(Marshal.dump(rows))
    old = rows.find { |row| row.fetch("id") == "latex-fence-curly-escaped" }
    selected = described_class.select(profile, entry.fetch("source").fetch("path"), rows)
    expect(selected.size).to eq(rows.size)
    successor = selected.find { |row| row.fetch("id") == entry.fetch("id") }

    expect(successor.except("id", "expected", "model"))
      .to eq(old.except("id", "expected", "model"))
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

  it "carries the reader's model: the fence opens on the left curly paren" do
    old = Marshal.load(Marshal.dump(rows)).find { |row| row.fetch("id") == "latex-fence-curly-escaped" }
    frozen = Marshal.load(Marshal.dump(old))
    successor = described_class.apply(old, entry)
    fenced = lambda do |model|
      model.fetch("fields").fetch("value").first
    end
    expect(fenced.call(old.fetch("model")).fetch("fields").fetch("parameter_one").fetch("class"))
      .to eq("Math::Symbols::Symbol")
    expect(fenced.call(old.fetch("model")).fetch("fields").fetch("parameter_one").fetch("fields").fetch("value"))
      .to eq("\\{")
    expect(fenced.call(successor.fetch("model")).fetch("fields").fetch("parameter_one").fetch("class"))
      .to eq("Math::Symbols::Paren::Lcurly")
    expect(fenced.call(successor.fetch("model")).fetch("fields").fetch("parameter_three").fetch("class"))
      .to eq("Math::Symbols::Paren::Rcurly")
    expect(old).to eq(frozen) # apply copies; the frozen row is untouched
  end

  it "admits every target a corpus row records and a model in the schema, and still nothing else" do
    admitted = schema.fetch("properties").fetch("cases").fetch("items")
      .fetch("properties").fetch("expected").fetch("properties").keys
    expect(admitted.sort).to eq(%w[asciimath html latex mathml omml unicodemath])
    expect(Testsuite::JsonSchema::Schema.new(schema, "facade").validate(profile)).to be_empty

    data = Marshal.load(Marshal.dump(profile))
    data.fetch("cases").first["expected"]["yaml"] = "a: 1"
    expect(Testsuite::JsonSchema::Schema.new(schema, "facade").validate(data)).not_to be_empty

    data = Marshal.load(Marshal.dump(profile))
    data.fetch("cases").first["model"] = { "class" => "Math::Formula" }
    expect(Testsuite::JsonSchema::Schema.new(schema, "facade").validate(data)).not_to be_empty
  end

  it "refuses a model that is not an output successor's" do
    refusal = Marshal.load(Marshal.dump(entry))
    refusal.delete("expected")
    refusal["refusals"] = [{ "render_slot" => "v1", "assertion_line" => 1,
                            "error_class" => "Plurimath::Math::ParseError", "message" => "x" }]
    expect { described_class.apply(rows.first, refusal) }
      .to raise_error(described_class::Error, /model successor must be an output successor/)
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
