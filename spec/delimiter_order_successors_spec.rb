# frozen_string_literal: true

require_relative "spec_helper"
require_relative "../scripts/validate-facade-successors"

RSpec.describe FacadeSuccessors do
  let(:profile) { described_class.load(REPO_ROOT, "writer-delimiter-order-v1") }
  let(:corpus) { successors("expected") }
  let(:renderer) { successors("renderer_assertions") }
  let(:order) { %w[begChr sepChr endChr] }

  it "validates twenty-nine successors, their frozen sources untouched" do
    expect(profile.fetch("cases").size).to eq(29)
    expect(corpus.size).to eq(15)
    expect(renderer.size).to eq(14)
    expect(corpus.map { |row| row.fetch("expected").keys })
      .to all(eq(%w[omml]))
    expect(renderer.map { |row| row.fetch("renderer_assertions").size })
      .to all(eq(1))
  end

  it "moves sepChr ahead of endChr in a corpus row and changes nothing else" do
    entry = corpus.find { |row| row["source"]["id"] == "latex-matrix-parens" }
    rows = load_rows(entry)
    original = Marshal.load(Marshal.dump(rows))
    path = entry.fetch("source").fetch("path")
    selected = described_class.select(profile, path, rows)
    old = rows.find { |row| row.fetch("id") == "latex-matrix-parens" }
    successor = selected.find { |row| row.fetch("id") == entry.fetch("id") }
    expect(successor.except("id", "expected"))
      .to eq(old.except("id", "expected"))
    expect(successor["expected"].except("omml"))
      .to eq(old["expected"].except("omml"))
    expect(children(old["expected"]["omml"])).to eq(%w[begChr endChr sepChr])
    expect(children(successor["expected"]["omml"])).to eq(order)
    expect(selected.size).to eq(rows.size)
    expect(rows).to eq(original)
  end

  it "replaces one renderer assertion with the candidate's output" do
    entry = renderer.first
    id = entry.fetch("source").fetch("id")
    row = load_rows(entry).find { |item| item.fetch("id") == id }
    original = Marshal.load(Marshal.dump(row))
    replacement = entry.fetch("renderer_assertions").first
    selected = described_class.apply(row, entry)
    actual = assertion(selected, replacement.fetch("assertion_line"))
    expect(actual).not_to have_key("expected_slot")
    expect(actual.fetch("expected")).to eq(replacement.fetch("expected"))
    expect(children(replacement.fetch("expected"))).to eq(order)
    expect(row).to eq(original)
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

  def successors(key)
    profile.fetch("cases").select { |row| row.key?(key) }
  end

  def load_rows(entry)
    path = File.join(REPO_ROOT, entry.fetch("source").fetch("path"))
    YAML.safe_load_file(path, aliases: false).fetch("cases")
  end

  def assertion(selected, line)
    return selected unless selected.key?("program")

    selected.fetch("program").fetch("steps").find do |step|
      step["kind"] == "assert" && step["assertion_line"] == line
    end
  end

  # The m:dPr children by first appearance: CT_DPr is begChr?, sepChr?, endChr?.
  def children(mathml)
    order.sort_by { |name| mathml.index("<m:#{name}") }
  end
end
