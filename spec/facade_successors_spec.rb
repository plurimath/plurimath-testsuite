# frozen_string_literal: true

require_relative "spec_helper"
require_relative "../scripts/validate-facade-successors"

RSpec.describe FacadeSuccessors do
  let(:profile) { described_class.load(REPO_ROOT, "writer-fidelity-v1") }

  it "validates eighteen proposed successors without modifying their frozen sources" do
    expect(profile.fetch("cases").size).to eq(18)
    expect(profile.fetch("cases").count { |row| row.key?("expected") }).to eq(17)
    expect(profile.fetch("cases").count { |row| row.key?("refusals") }).to eq(1)
  end

  it "preserves every unrelated field and target in a corpus row" do
    entry = profile.fetch("cases").find { |row| row.fetch("source").fetch("id") == "mathml-fences-021" }
    rows = YAML.safe_load_file(File.join(REPO_ROOT, entry.fetch("source").fetch("path")), aliases: false).fetch("cases")
    original = Marshal.load(Marshal.dump(rows))
    selected = described_class.select(profile, entry.fetch("source").fetch("path"), rows)
    old = rows.find { |row| row.fetch("id") == "mathml-fences-021" }
    successor = selected.find { |row| row.fetch("id") == entry.fetch("id") }
    expect(successor.reject { |key, _| %w[id expected].include?(key) }).to eq(old.reject { |key, _| %w[id expected].include?(key) })
    expect(successor.fetch("expected").reject { |key, _| key == "latex" }).to eq(old.fetch("expected").reject { |key, _| key == "latex" })
    expect(successor.fetch("expected").fetch("latex")).to include("\\operatorname{lcm}")
    expect(selected.size).to eq(rows.size)
    expect(rows).to eq(original)
    expect(described_class.select(profile, "corpus/mathml/unselected.yaml", rows)).to eq(rows)
  end

  it "retains the renderer's MathML assertion while making both refusals explicit" do
    entry = profile.fetch("cases").find { |row| row.key?("refusals") }
    row = YAML.safe_load_file(File.join(REPO_ROOT, entry.fetch("source").fetch("path")), aliases: false).fetch("cases").find { |item| item.fetch("id") == entry.fetch("source").fetch("id") }
    original = Marshal.load(Marshal.dump(row))
    selected = described_class.apply(row, entry)
    steps = selected.fetch("program").fetch("steps")
    expect(steps.count { |step| step["kind"] == "assert_refusal" }).to eq(2)
    expect(steps.find { |step| step["save"] == "v7" }).to eq(row.fetch("program").fetch("steps").find { |step| step["save"] == "v7" })
    expect(steps.find { |step| step["assertion_line"] == 854 }).to eq(row.fetch("program").fetch("steps").find { |step| step["assertion_line"] == 854 })
    expect(row).to eq(original)
  end

  it "rejects a missing or duplicate selected source rather than silently skipping it" do
    entry = profile.fetch("cases").first
    expect { described_class.select(profile, entry.fetch("source").fetch("path"), []) }.to raise_error(described_class::Error, /missing or duplicated/)
    row = { "id" => entry.fetch("source").fetch("id") }
    expect { described_class.select(profile, entry.fetch("source").fetch("path"), [row, row]) }.to raise_error(described_class::Error, /missing or duplicated/)
  end

  it "rejects checksum changes before selecting any rows" do
    Dir.mktmpdir do |root|
      %w[schema contracts].each { |dir| FileUtils.cp_r(File.join(REPO_ROOT, dir), root) }
      profile.fetch("cases").map { |row| row.fetch("source").fetch("path") }.uniq.each do |path|
        FileUtils.mkdir_p(File.dirname(File.join(root, path)))
        FileUtils.cp(File.join(REPO_ROOT, path), File.join(root, path))
      end
      path = profile.fetch("cases").first.fetch("source").fetch("path")
      File.open(File.join(root, path), "a") { |file| file.puts "# changed" }
      expect { described_class.load(root, "writer-fidelity-v1") }.to raise_error(described_class::Error, /source checksum differs/)
    end
  end

  it "rejects edits to existing profiles and frozen payloads against the base" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "contracts/facade"))
      path = File.join(root, "contracts/facade/existing-v1.json")
      File.write(path, "original\n")
      run = lambda do |*args|
        _, error, status = Open3.capture3("git", "-C", root, *args)
        raise error unless status.success?
      end
      run.call("init", "--quiet")
      run.call("add", "contracts/facade/existing-v1.json")
      run.call("-c", "user.name=spec", "-c", "user.email=spec@example.test", "commit", "--quiet", "-m", "Initial profile")
      expect { described_class.validate_base!(root, "HEAD") }.not_to raise_error
      File.write(File.join(root, "contracts/facade/added-v2.json"), "new\n")
      expect { described_class.validate_base!(root, "HEAD") }.not_to raise_error
      File.write(path, "changed\n")
      expect { described_class.validate_base!(root, "HEAD") }.to raise_error(described_class::Error, /frozen payloads or profiles changed/)
    end
  end

  it "lets the ledger be appended against the base; validate-stages owns the prefix rule" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "generations"))
      path = File.join(root, "generations/mathml.yaml")
      File.write(path, "entries: []\n")
      run = lambda do |*args|
        _, error, status = Open3.capture3("git", "-C", root, *args)
        raise error unless status.success?
      end
      run.call("init", "--quiet")
      run.call("add", "generations/mathml.yaml")
      run.call("-c", "user.name=spec", "-c", "user.email=spec@example.test", "commit", "--quiet", "-m", "Ledger at the base")
      expect { described_class.validate_base!(root, "HEAD") }.not_to raise_error
      File.open(path, "a") { |file| file.puts("- generation: 4\n") }
      expect { described_class.validate_base!(root, "HEAD") }.not_to raise_error
      File.write(File.join(root, "generations/other.yaml"), "entries: []\n")
      expect { described_class.validate_base!(root, "HEAD") }.not_to raise_error
    end
  end

  describe "a renderer assertion whose expectation is a transformed literal" do
    let(:row) do
      { "id" => "renderer-example-1", "program" => { "steps" => [
        { "kind" => "build", "save" => "v2", "recipe" => { "kind" => "literal", "value" => "a ( b c )" } },
        { "kind" => "transform", "save" => "v9", "source" => "v2", "normalization" => "remove_whitespace" },
        { "kind" => "assert", "source" => "v8", "comparison" => "eql", "assertion_line" => 10, "expected_slot" => "v9" },
      ] } }
    end
    let(:entry) do
      { "id" => "renderer-example-text-v1", "source" => { "path" => "fixtures/renderer-expectations.yaml", "id" => "renderer-example-1", "sha256" => "0" * 64 },
        "renderer_assertions" => [{ "assertion_line" => 10, "expected" => "a(b)" }] }
    end

    it "reads the expectation through the text normalization and replaces the assertion's literal" do
      assertion = described_class.apply(row, entry).fetch("program").fetch("steps").last

      expect(assertion).to eq("kind" => "assert", "source" => "v8", "comparison" => "eql", "assertion_line" => 10, "expected" => "a(b)")
    end

    it "refuses an expectation the transform leaves unchanged, and a normalization it cannot read through" do
      same = entry.merge("renderer_assertions" => [{ "assertion_line" => 10, "expected" => "a ( b c ) ".gsub(/\s/, "") }])
      expect { described_class.apply(row, same) }.to raise_error(described_class::Error, /must change the named expectation/)

      other = Marshal.load(Marshal.dump(row))
      other["program"]["steps"][1]["normalization"] = "dump_ox_nodes"
      expect { described_class.apply(other, entry) }
        .to raise_error(described_class::Error, /a normalization a successor cannot read through/)
    end
  end

  describe "a parser fixture's render observation" do
    let(:path) { "fixtures/xml-parser-expectations.yaml" }
    let(:row) do
      YAML.safe_load_file(File.join(REPO_ROOT, path), aliases: false).fetch("cases")
        .find { |item| item.fetch("id") == "mathml-authored-parser-115" }
    end
    let(:step) { row.fetch("sequence").first }
    let(:observation) { step.fetch("observations").find { |item| item["kind"] == "render_equal" } }
    let(:text) { "\\text{ãb}" }
    let(:entry) do
      { "id" => "mathml-authored-parser-115-render-observation-v1",
        "source" => { "path" => path, "id" => row.fetch("id"),
                      "sha256" => Digest::SHA256.file(File.join(REPO_ROOT, path)).hexdigest },
        "render_observation" => { "parse_id" => step.fetch("parse_id"),
                                  "method" => observation.fetch("method"), "expected" => text } }
    end

    it "replaces only the named observation's text, leaving the row as it was" do
      original = Marshal.load(Marshal.dump(row))
      selected = described_class.apply(row, entry)
      selected_step = selected.fetch("sequence").first
      selected_observation = selected_step.fetch("observations").find { |item| item["kind"] == "render_equal" }

      expect(selected_observation).to eq(observation.merge("expected" => { "kind" => "literal", "value" => text }))
      expect(selected_step.fetch("observations").reject { |item| item["kind"] == "render_equal" })
        .to eq(step.fetch("observations").reject { |item| item["kind"] == "render_equal" })
      expect(selected_step.reject { |key, _| key == "observations" }).to eq(step.reject { |key, _| key == "observations" })
      expect(selected.reject { |key, _| %w[id sequence].include?(key) }).to eq(row.reject { |key, _| %w[id sequence].include?(key) })
      expect(selected.fetch("sequence").drop(1)).to eq(row.fetch("sequence").drop(1))
      expect(row).to eq(original)
    end

    it "refuses a successor that does not change the observation, or does not name exactly one" do
      changed = lambda do |overrides|
        entry.merge("render_observation" => entry.fetch("render_observation").merge(overrides))
      end

      expect { described_class.apply(row, changed.call("expected" => observation.fetch("expected").fetch("value"))) }
        .to raise_error(described_class::Error, /must change the named expectation/)
      expect { described_class.apply(row, changed.call("expected" => "x", "parse_id" => "parse-none")) }
        .to raise_error(described_class::Error, /exactly one parser step/)
      expect { described_class.apply(row, changed.call("expected" => "x", "method" => "to_html")) }
        .to raise_error(described_class::Error, /exactly one render observation/)
      renderer = entry.merge("source" => entry.fetch("source").merge("path" => "fixtures/renderer-expectations.yaml"))
      expect { described_class.apply(row, renderer) }.to raise_error(described_class::Error, /must reference a parser fixture/)
    end

    it "loads under the schema, beside the other successor kinds" do
      Dir.mktmpdir do |root|
        %w[schema contracts fixtures].each { |dir| FileUtils.cp_r(File.join(REPO_ROOT, dir), root) }
        FileUtils.rm_rf(File.join(root, "contracts/facade"))
        FileUtils.mkdir_p(File.join(root, "contracts/facade"))
        profile = { "schema" => "plurimath-facade/successors/1", "profile" => "render-observation-v1",
                    "producer" => { "repository" => "https://github.com/plurimath/plurimath",
                                    "commit" => "0" * 40, "ruby" => "ruby", "lockfile_sha256" => "0" * 64,
                                    "generator_sha256" => "0" * 64, "dependencies" => { "plurimath" => "0" } },
                    "cases" => [entry] }
        File.write(File.join(root, "contracts/facade/render-observation-v1.json"), JSON.generate(profile))

        expect(described_class.load(root, "render-observation-v1").fetch("cases")).to eq([entry])
        expect(described_class.select(profile, path, [row]).first.fetch("sequence").first.fetch("observations"))
          .to include("kind" => "render_equal", "method" => "to_latex", "expected" => { "kind" => "literal", "value" => text })
      end
    end
  end

  describe "a parser fixture's model observation" do
    let(:path) { "fixtures/xml-parser-expectations.yaml" }
    let(:row) do
      YAML.safe_load_file(File.join(REPO_ROOT, path), aliases: false).fetch("cases")
        .find { |item| item.fetch("id") == "mathml-authored-section-3-416" }
    end
    let(:step) { row.fetch("sequence").first }
    let(:observation) { step.fetch("observations").find { |item| item["kind"] == "model_equal" } }
    let(:recipe) { observation.fetch("expected") }
    let(:replacement) do
      { "kind" => "memo", "id" => "let:changed_value", "value" => { "kind" => "literal", "value" => "changed" } }
    end
    let(:entry) do
      { "id" => "mathml-authored-section-3-416-model-observation-v1",
        "source" => { "path" => path, "id" => row.fetch("id"),
                      "sha256" => Digest::SHA256.file(File.join(REPO_ROOT, path)).hexdigest },
        "model_observation" => { "parse_id" => step.fetch("parse_id"), "expected" => replacement } }
    end

    it "replaces only the named observation's recipe, leaving the row as it was" do
      original = Marshal.load(Marshal.dump(row))
      selected = described_class.apply(row, entry)
      selected_step = selected.fetch("sequence").first
      selected_observation = selected_step.fetch("observations").find { |item| item["kind"] == "model_equal" }

      expect(selected_observation).to eq(observation.merge("expected" => replacement))
      expect(selected_step.fetch("observations").reject { |item| item["kind"] == "model_equal" })
        .to eq(step.fetch("observations").reject { |item| item["kind"] == "model_equal" })
      expect(selected.reject { |key, _| %w[id sequence].include?(key) }).to eq(row.reject { |key, _| %w[id sequence].include?(key) })
      expect(row).to eq(original)
    end

    it "refuses a successor that does not change the observation, or does not name exactly one" do
      changed = lambda do |overrides|
        entry.merge("model_observation" => entry.fetch("model_observation").merge(overrides))
      end

      expect { described_class.apply(row, changed.call("expected" => recipe)) }
        .to raise_error(described_class::Error, /must change the named expectation/)
      expect { described_class.apply(row, changed.call("parse_id" => "parse-none")) }
        .to raise_error(described_class::Error, /exactly one parser step/)
      renderer = entry.merge("source" => entry.fetch("source").merge("path" => "fixtures/renderer-expectations.yaml"))
      expect { described_class.apply(row, renderer) }.to raise_error(described_class::Error, /must reference a parser fixture/)
    end
  end

  describe "a reader's model-only corpus successor" do
    let(:path) { "corpus/mathml/fences.yaml" }
    let(:row) do
      YAML.safe_load_file(File.join(REPO_ROOT, path), aliases: false).fetch("cases")
        .find { |item| item.fetch("id") == "mathml-fences-005" }
    end
    let(:model) do
      data = Marshal.load(Marshal.dump(row.fetch("model")))
      data.fetch("fields").fetch("value").first.fetch("fields").fetch("options")["separators"] = ","
      data
    end
    let(:entry) do
      { "id" => "mathml-fences-005-model-only-v1",
        "source" => { "path" => path, "id" => row.fetch("id"),
                      "sha256" => Digest::SHA256.file(File.join(REPO_ROOT, path)).hexdigest },
        "model" => model }
    end

    it "replaces only the row's model, leaving its expectations as they are" do
      original = Marshal.load(Marshal.dump(row))
      selected = described_class.apply(row, entry)

      expect(selected).to eq(row.merge("id" => entry.fetch("id"), "model" => model))
      expect(row).to eq(original)
    end

    it "loads under the schema and refuses an unchanged model" do
      Dir.mktmpdir do |root|
        FileUtils.cp_r(File.join(REPO_ROOT, "schema"), root)
        FileUtils.mkdir_p(File.join(root, "contracts/facade"))
        FileUtils.mkdir_p(File.join(root, "corpus/mathml"))
        File.symlink(File.join(REPO_ROOT, path), File.join(root, path))
        producer = { "repository" => "https://github.com/plurimath/plurimath",
                     "commit" => "0" * 40, "ruby" => "ruby", "lockfile_sha256" => "0" * 64,
                     "generator_sha256" => "0" * 64, "dependencies" => { "plurimath" => "0" } }
        write = lambda do |name, cases|
          File.write(File.join(root, "contracts/facade/#{name}.json"),
                     JSON.generate({ "schema" => "plurimath-facade/successors/1",
                                     "profile" => name, "producer" => producer, "cases" => cases }))
        end

        write.call("model-only-v1", [entry])
        expect(described_class.load(root, "model-only-v1").fetch("cases")).to eq([entry])

        write.call("model-unchanged-v1", [entry.merge("id" => "mathml-fences-005-model-unchanged-v1",
                                                      "model" => row.fetch("model"))])
        expect { described_class.load(root, "model-unchanged-v1") }
          .to raise_error(described_class::Error, /successor must change the model/)
      end
    end

    it "refuses a model beside a refusal or on a non-corpus source" do
      refusal = Marshal.load(Marshal.dump(entry))
      refusal["refusals"] = [{ "render_slot" => "v1", "assertion_line" => 1,
                              "error_class" => "Plurimath::Math::ParseError", "message" => "x" }]
      expect { described_class.apply(row, refusal) }
        .to raise_error(described_class::Error, /model successor must be an output successor or stand alone/)

      renderer = entry.merge("source" => entry.fetch("source").merge("path" => "fixtures/renderer-expectations.yaml"))
      expect { described_class.apply(row, renderer) }
        .to raise_error(described_class::Error, /model successor must reference a corpus row/)
    end
  end
end
