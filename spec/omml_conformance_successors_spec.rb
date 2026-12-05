# frozen_string_literal: true

require_relative "spec_helper"
require_relative "../scripts/validate-facade-successors"

RSpec.describe FacadeSuccessors do
  let(:profile) { described_class.load(REPO_ROOT, "writer-omml-conformance-v1") }
  let(:corpus) { successors("expected") }
  let(:renderer) { successors("renderer_assertions") }

  it "validates one hundred and forty-one successors, their frozen sources untouched" do
    expect(profile.fetch("cases").size).to eq(141)
    expect(corpus.size).to eq(61)
    expect(renderer.size).to eq(80)
    expect(corpus.map { |row| row.fetch("expected").keys }).to all(eq(%w[omml]))
    expect(renderer.map { |row| row.fetch("renderer_assertions").size }).to all(eq(1))
  end

  it "supersedes frozen rows only, never another profile's successor" do
    corpus.each do |entry|
      expect(load_rows(entry).map { |row| row.fetch("id") })
        .to include(entry.fetch("source").fetch("id"))
    end
  end

  it "puts an absolute value's delimiter properties in CT_DPr order, run properties last" do
    entry = corpus.find { |row| row["source"]["id"] == "unary-abs" }
    names = %w[begChr sepChr endChr grow ctrlPr]

    expect(slots(frozen(entry), "dPr", names)).to eq(%w[begChr endChr sepChr grow])
    expect(slots(selected(entry), "dPr", names))
      .to eq(%w[begChr sepChr endChr grow ctrlPr])
  end

  it "puts a prescript's sub and sup before the base" do
    entry = corpus.find { |row| row["source"]["id"] == "mathml-partial-012" }
    names = %w[sub sup e]

    expect(slots(frozen(entry), "sPre", names)).to eq(%w[e sub sup])
    expect(slots(selected(entry), "sPre", names)).to eq(%w[sub sup e])
  end

  it "spells the n-ary hide flags as ST_OnOff does" do
    entry = corpus.find { |row| row["source"]["id"] == "latex-nary-sum-bounded" }

    expect(frozen(entry)).to include('<m:subHide m:val="0"/>', '<m:supHide m:val="0"/>')
    expect(selected(entry)).to include('<m:subHide m:val="off"/>', '<m:supHide m:val="off"/>')
  end

  it "writes a text and a string literal as runs" do
    mbox = corpus.find { |row| row["source"]["id"] == "latex-text-mbox" }
    expect(frozen(mbox)).to match(%r{<m:oMath>\s*<m:t>hi</m:t>})
    expect(selected(mbox)).to include("<m:r>", "<m:t>hi</m:t>")

    literal = corpus.find { |row| row["source"]["id"] == "mathml-partial-020" }
    expect(frozen(literal)).to match(%r{<m:e>\s*<m:t>“A”</m:t>})
    expect(selected(literal)).not_to match(%r{<m:e>\s*<m:t>})
    expect(selected(literal)).to include("<m:t>“A”</m:t>")
  end

  it "replaces one renderer assertion, including the group character spelling" do
    entry = renderer.find { |row| row["source"]["id"] == "renderer-mathml-mathml-3172-1" }
    replacement = entry.fetch("renderer_assertions").first
    row = load_rows(entry).find { |item| item.fetch("id") == entry.fetch("source").fetch("id") }
    selected_row = described_class.apply(row, entry)
    steps = selected_row.fetch("program").fetch("steps")
    assertion = steps.find { |step| step["kind"] == "assert" && step["assertion_line"] == replacement.fetch("assertion_line") }

    expect(assertion.fetch("expected")).to eq(replacement.fetch("expected"))
    expect(assertion.fetch("expected")).to include("<m:groupChrPr>")
    expect(assertion.fetch("expected")).not_to include("groupChrPR")
  end

  it "rejects a missing or duplicate selected source instead of skipping it" do
    entry = profile.fetch("cases").first
    path = entry.fetch("source").fetch("path")
    expect { described_class.select(profile, path, []) }
      .to raise_error(described_class::Error, /missing or duplicated/)
    row = { "id" => entry.fetch("source").fetch("id") }
    expect { described_class.select(profile, path, [row, row]) }
      .to raise_error(described_class::Error, /missing or duplicated/)
  end

  describe "the rebuilt fidelity profile" do
    let(:first) { described_class.load(REPO_ROOT, "writer-fidelity-v1") }
    let(:rebuilt) { described_class.load(REPO_ROOT, "writer-fidelity-v2") }

    it "re-measures the eighteen v1 sources, changing one expectation" do
      expect(rebuilt.fetch("cases").size).to eq(18)
      expect(rebuilt.fetch("cases").map { |row| row.fetch("source") })
        .to eq(first.fetch("cases").map { |row| row.fetch("source") })
      changed = first.fetch("cases").zip(rebuilt.fetch("cases"))
        .select { |before, after| before.except("id") != after.except("id") }
      expect(changed.map { |before, _| before.fetch("source").fetch("id") })
        .to eq(%w[mathml-over-under-015])
    end

    it "keeps that row's colour run properties and spells its hide flags on and off" do
      entry = rebuilt.fetch("cases").find { |row| row.fetch("source").fetch("id") == "mathml-over-under-015" }
      omml = entry.fetch("expected").fetch("omml")

      expect(omml).to include('<w:color w:val="0000FF"/>')
      expect(omml).to include('<m:subHide m:val="off"/>', '<m:supHide m:val="off"/>')
    end
  end

  def successors(key)
    profile.fetch("cases").select { |row| row.key?(key) }
  end

  def load_rows(entry)
    path = File.join(REPO_ROOT, entry.fetch("source").fetch("path"))
    YAML.safe_load_file(path, aliases: false).fetch("cases")
  end

  def source_row(entry)
    load_rows(entry).find { |row| row.fetch("id") == entry.fetch("source").fetch("id") }
  end

  def frozen(entry)
    value = source_row(entry).fetch("expected").fetch("omml")
    value.is_a?(Hash) ? value.fetch("output") : value
  end

  def selected(entry)
    value = described_class.apply(source_row(entry), entry).fetch("expected").fetch("omml")
    value.is_a?(Hash) ? value.fetch("output") : value
  end

  # The named children in document order; absent ones are left out.
  def slots(omml, tag, names)
    block = omml[%r{<m:#{tag}>.*?</m:#{tag}>}m].to_s
    names.select { |name| block.include?("<m:#{name}") }
      .sort_by { |name| block.index("<m:#{name}") }
  end
end
