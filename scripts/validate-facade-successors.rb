# frozen_string_literal: true

require "digest"
require "json"
require "yaml"
require_relative "validate"

# A separately selected facade contract. Loading this module never selects a
# profile or changes the legacy fixtures or the immutable stage generations.
module FacadeSuccessors
  class Error < StandardError; end
  MODEL_ONLY_KEYS = %w[refusals renderer_assertions render_observation model_observation].freeze
  module_function

  def load(root, profile)
    raise Error, "invalid facade profile" unless /\A[a-z0-9]+(?:-[a-z0-9]+)*-v[1-9][0-9]*\z/.match?(profile)

    path = File.join(root, "contracts/facade", "#{profile}.json")
    data = JSON.parse(File.read(path))
    schema = JSON.parse(File.read(File.join(root, "schema/facade-successors.json")))
    errors = Testsuite::JsonSchema::Schema.new(schema, "facade-successors.json").validate(data)
    raise Error, errors.map(&:to_s).join("\n") unless errors.empty?
    raise Error, "facade profile differs from filename" unless data.fetch("profile") == profile

    ids = data.fetch("cases").map { |row| row.fetch("id") }
    sources = data.fetch("cases").map { |row| row.fetch("source").values_at("path", "id") }
    raise Error, "duplicate facade successor or source" unless ids.uniq == ids && sources.uniq == sources

    # Several authored rows share one large immutable fixture file. Read one
    # consistent snapshot per path, retaining each entry's checksum guard.
    source_files = {}
    data.fetch("cases").each do |entry|
      source = entry.fetch("source")
      source_path = File.join(root, source.fetch("path"))
      file = source_files[source_path] ||= { text: File.binread(source_path) }
      file[:sha256] ||= Digest::SHA256.hexdigest(file.fetch(:text))
      raise Error, "source checksum differs: #{source_path}" unless file.fetch(:sha256) == source.fetch("sha256")
      rows = file[:rows] ||= YAML.safe_load(file.fetch(:text), aliases: false).fetch("cases")
      matches = rows.select { |row| row.fetch("id") == source.fetch("id") }
      raise Error, "expected exactly one frozen source row" unless matches.length == 1
      raise Error, "successor ID must name its source and profile" unless entry.fetch("id") == "#{source.fetch('id')}-#{profile}"

      apply(matches.first, entry)
      if entry.key?("model") && entry.fetch("model") == matches.first.fetch("model")
        raise Error, "successor must change the model: #{source.fetch('id')}"
      end
    end
    data
  end

  def apply(row, entry)
    copy = JSON.parse(JSON.generate(row))
    copy["id"] = entry.fetch("id")
    corpus = entry.fetch("source").fetch("path").start_with?("corpus/")
    # A reader change moves the model; the writers change with the tree when
    # they spell it, and may spell the same bytes for every target.
    copy["model"] = entry.fetch("model") if entry.key?("model")
    if entry.key?("model") && !entry.key?("expected")
      raise Error, "a model successor must be an output successor or stand alone" if MODEL_ONLY_KEYS.any? { |key| entry.key?(key) }
      raise Error, "model successor must reference a corpus row" unless corpus

      return copy
    end

    if entry.key?("expected")
      raise Error, "output successor must reference a corpus row" unless corpus

      entry.fetch("expected").each do |target, value|
        previous = copy.fetch("expected").fetch(target)
        raise Error, "successor cannot change an outcome's representation" unless previous.is_a?(String) == value.is_a?(String) || (previous.is_a?(String) && value.is_a?(Hash) && value.key?("error"))
        raise Error, "successor must change the named expectation" if previous == value

        copy.fetch("expected")[target] = value
      end
    elsif entry.key?("renderer_assertions")
      apply_renderer_assertions(copy, entry)
    elsif entry.key?("render_observation")
      apply_render_observation(copy, entry)
    elsif entry.key?("model_observation")
      apply_model_observation(copy, entry)
    else
      raise Error, "refusal successor must reference renderer fixtures" unless entry.fetch("source").fetch("path") == "fixtures/renderer-expectations.yaml"

      steps = copy.fetch("program").fetch("steps")
      entry.fetch("refusals").each do |refusal|
        indexes = steps.each_index.select { |i| steps[i]["kind"] == "render" && steps[i]["save"] == refusal.fetch("render_slot") }
        raise Error, "expected exactly one renderer operation" unless indexes.length == 1

        index = indexes.first
        render = steps.fetch(index)
        assertion = steps.fetch(index + 1)
        unless assertion["kind"] == "assert" && assertion["source"] == render.fetch("save") && assertion["assertion_line"] == refusal.fetch("assertion_line")
          raise Error, "refusal must replace the operation's original assertion"
        end
        # Retain every other source operation/assertion, including MathML.
        steps[index, 2] = [{ "kind" => "assert_refusal", "source" => render.fetch("source"),
                            "operation" => render.fetch("operation"),
                            "assertion_line" => refusal.fetch("assertion_line"),
                            "error_class" => refusal.fetch("error_class"), "message" => refusal.fetch("message") }]
      end
    end
    copy
  end

  def apply_renderer_assertions(copy, entry)
    unless entry.fetch("source").fetch("path") == "fixtures/renderer-expectations.yaml"
      raise Error, "renderer successor must reference renderer fixtures"
    end

    lines = entry.fetch("renderer_assertions").map { |item| item.fetch("assertion_line") }
    raise Error, "duplicate renderer assertion line" unless lines.uniq == lines

    entry.fetch("renderer_assertions").each do |replacement|
      line = replacement.fetch("assertion_line")
      if copy.key?("program")
        steps = copy.fetch("program").fetch("steps")
        matches = steps.select { |step| step["kind"] == "assert" && step["assertion_line"] == line }
        raise Error, "expected exactly one original assertion" unless matches.length == 1

        assertion = matches.first
        previous = assertion["expected"]
        if assertion.key?("expected_slot")
          # The slot is a build's literal, or that literal through text
          # normalizations (a whitespace-stripped expectation); anything else
          # is a value this loader cannot read without running the program.
          literal = lambda do |slot, seen|
            step = steps.find { |item| item["save"] == slot }
            raise Error, "renderer expected slot must build a literal string" unless step && !seen.include?(step.object_id)

            case step["kind"]
            when "build"
              recipe = step.fetch("recipe")
              recipe = recipe.fetch("value") while recipe && recipe["kind"] == "memo"
              raise Error, "renderer expected slot must build a literal string" unless recipe && recipe["kind"] == "literal"

              recipe.fetch("value")
            when "transform"
              text = literal.call(step.fetch("source"), seen + [step.object_id])
              case step.fetch("normalization")
              when "remove_whitespace" then text.gsub(/\s/, "")
              when "unescape_ampersand" then text.gsub("&amp;", "&")
              when "strip" then text.strip
              else raise Error, "renderer expected slot applies a normalization a successor cannot read through"
              end
            else
              raise Error, "renderer expected slot must build a literal string"
            end
          end
          previous = literal.call(assertion.fetch("expected_slot"), [])
        end
      else
        raise Error, "renderer assertion line differs from source" unless copy.fetch("source").fetch("assertion_line") == line
        raise Error, "renderer observations need their own successor" if copy.key?("observations")

        assertion = copy
        previous = copy.fetch("expected")
      end
      unless %w[eq eql be_xml_equivalent_to].include?(assertion.fetch("comparison")) && previous.is_a?(String)
        raise Error, "renderer successor requires a string equality assertion"
      end
      raise Error, "successor must change the named expectation" if previous == replacement.fetch("expected")

      assertion.delete("expected_slot")
      assertion["expected"] = replacement.fetch("expected")
    end
  end

  # The parser fixtures a render observation successor may name.
  PARSER_FIXTURES = %w[fixtures/parser-expectations.yaml fixtures/xml-parser-expectations.yaml].freeze
  # The writers a parser fixture's render_equal observation names.
  OBSERVATION_METHODS = %w[to_asciimath to_latex to_mathml to_omml to_html to_unicodemath].freeze

  # A parser fixture's render observation is a writer's answer for the model a
  # parser built, recorded as text. Only that text changes: the parse, the
  # model observation and every other step stay those of the frozen row.
  def apply_render_observation(copy, entry)
    unless PARSER_FIXTURES.include?(entry.fetch("source").fetch("path"))
      raise Error, "render observation successor must reference a parser fixture"
    end

    replacement = entry.fetch("render_observation")
    raise Error, "unsupported parser render observation" unless OBSERVATION_METHODS.include?(replacement.fetch("method"))

    steps = copy.fetch("sequence")
    matches = steps.select { |step| step["parse_id"] == replacement.fetch("parse_id") }
    raise Error, "expected exactly one parser step" unless matches.length == 1

    observations = matches.first.fetch("observations")
    indexes = observations.each_index.select do |i|
      observations[i]["kind"] == "render_equal" && observations[i]["method"] == replacement.fetch("method")
    end
    raise Error, "expected exactly one render observation" unless indexes.length == 1

    observation = observations.fetch(indexes.first)
    recipe = observation.fetch("expected")
    raise Error, "render observation expected must be a literal" unless recipe.is_a?(Hash) && recipe["kind"] == "literal"
    raise Error, "successor must change the named expectation" if recipe.fetch("value") == replacement.fetch("expected")

    observations[indexes.first]["expected"] = { "kind" => "literal", "value" => replacement.fetch("expected") }
  end

  # A parser fixture's model observation records the tree a parser built as a
  # constructor recipe. A reader change replaces that recipe alone: the parse,
  # the render observations and every other step stay those of the frozen row.
  def apply_model_observation(copy, entry)
    unless PARSER_FIXTURES.include?(entry.fetch("source").fetch("path"))
      raise Error, "model observation successor must reference a parser fixture"
    end

    replacement = entry.fetch("model_observation")
    expected = replacement.fetch("expected")
    raise Error, "model observation expected must be a recipe object" unless expected.is_a?(Hash) && expected["kind"].is_a?(String)

    steps = copy.fetch("sequence")
    matches = steps.select { |step| step["parse_id"] == replacement.fetch("parse_id") }
    raise Error, "expected exactly one parser step" unless matches.length == 1

    observations = matches.first.fetch("observations")
    indexes = observations.each_index.select { |i| observations[i]["kind"] == "model_equal" }
    raise Error, "expected exactly one model observation" unless indexes.length == 1

    observation = observations.fetch(indexes.first)
    raise Error, "successor must change the named expectation" if observation.fetch("expected") == expected

    observations[indexes.first]["expected"] = expected
  end

  def select(data, path, rows)
    entries = data.fetch("cases").select { |entry| entry.fetch("source").fetch("path") == path }
    entries.each do |entry|
      unless rows.count { |row| row.fetch("id") == entry.fetch("source").fetch("id") } == 1
        raise Error, "selected facade source is missing or duplicated"
      end
    end
    rows.map do |row|
      entry = entries.find { |item| item.fetch("source").fetch("id") == row.fetch("id") }
      entry ? apply(row, entry) : row
    end
  end

  def validate_base!(root, base)
    require "open3"
    # generations/ is not listed: the ledger is append-only and its
    # unchanged-prefix rule is validate-stages.rb --base's business, which
    # runs in the same job; this list would forbid the appends it allows.
    paths = %w[corpus fixtures provenance stages contracts/facade]
    output, error, status = Open3.capture3("git", "-C", root, "diff", "--name-only", "--diff-filter=CDMRTUXB", base, "--", *paths)
    raise Error, error unless status.success?
    raise Error, "frozen payloads or profiles changed:\n#{output}" unless output.empty?
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    root = File.expand_path("..", __dir__)
    if ARGV.any?
      abort "usage: #{$PROGRAM_NAME} [--base SHA]" unless ARGV.length == 2 && ARGV.first == "--base"
      FacadeSuccessors.validate_base!(root, ARGV.last)
    end
    paths = Dir.glob(File.join(root, "contracts/facade/*.json"))
    raise FacadeSuccessors::Error, "no facade successor profiles" if paths.empty?

    paths.each do |path|
      data = FacadeSuccessors.load(root, File.basename(path, ".json"))
      puts "#{data.fetch('profile')}: #{data.fetch('cases').length} successors; frozen source hashes verified"
    end
  rescue FacadeSuccessors::Error, Testsuite::Failure, KeyError, JSON::ParserError => e
    warn e.message
    exit 1
  end
end
