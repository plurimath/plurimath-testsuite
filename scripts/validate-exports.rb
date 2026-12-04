# frozen_string_literal: true

# Validates exports/number-formatter.json gem-free: its shape against
# schema/number-formatter-export.json, and its integrity against the
# generator — the recorded generator digest must be this checkout's
# generator, the recorded case-table digest must match the generator's
# table, and every exported case must be that table's input in order, so
# the export is the oracle's answer to exactly these inputs — and the
# `authorities` are in the declaration order the unknown-authority refusal
# lists, the order every engine's id table mirrors. The expectations
# themselves are re-checked by the generator's --check in
# refresh-corpus.yml, which alone can load the oracle.
#
#   ruby --disable-gems scripts/validate-exports.rb
#
# Exits 0 when the export is valid, 1 otherwise. Run by validate.yml.

require "digest"
require "json"
require_relative "export-number-formatter"
require_relative "validate"

module ExportValidator
  EXPORT = File.expand_path("../exports/number-formatter.json", __dir__)
  SCHEMA = File.expand_path("../schema/number-formatter-export.json", __dir__)
  GENERATOR = File.expand_path("../scripts/export-number-formatter.rb", __dir__)
  INPUT_KEYS = %w[id profile locale localize_number symbols authority format inline input].freeze

  module_function

  def run
    document = JSON.parse(File.read(EXPORT))
    errors = shape_errors(document) + integrity_errors(document)
    return report_ok(document) if errors.empty?

    warn errors.map { |error| "  FAIL  #{relative(EXPORT)}: #{error}" }.join("\n")
    1
  end

  def shape_errors(document)
    schema = Testsuite::JsonSchema::Schema.new(JSON.parse(File.read(SCHEMA)), File.basename(SCHEMA))
    schema.validate(document).map(&:to_s)
  end

  def integrity_errors(document)
    provenance = document.fetch("provenance")
    recorded_generator = provenance.dig("generator", "sha256")
    recorded_table = provenance.fetch("case_table_sha256")
    actual_generator = Digest::SHA256.file(GENERATOR).hexdigest
    exported = document.fetch("cases")
    table = NumberFormatterExport::CASES
    [
      digest_error("/provenance/generator/sha256", recorded_generator, actual_generator, "this checkout's generator"),
      digest_error("/provenance/case_table_sha256", recorded_table, table_digest, "the generator's case table"),
      ("/cases: #{exported.size} exported, but the generator's table holds #{table.size}" if exported.size != table.size),
      ("/cases: an exported case differs from the generator's table input" unless inputs_match?(exported, table)),
      authorities_order_error(document),
    ].compact
  end

  # `authorities` is in the declaration order the unknown-authority refusal
  # lists (`Authorities.ids`); an object reordered by hand or by a sorting
  # writer would make every engine list them differently from the oracle.
  def authorities_order_error(document)
    refusal = document.fetch("cases").find { |kase| kase["id"] == "unknown-authority" }
    listed = refusal&.dig("error", "message").to_s[/known authorities: (\[.*\])\z/, 1]
    return if listed && JSON.parse(listed) == document.fetch("authorities").keys

    "/authorities: the keys are not in the order the unknown-authority refusal lists (#{listed})"
  end

  def digest_error(pointer, recorded, actual, source)
    return if recorded == actual

    "#{pointer}: records #{recorded.to_s[0, 12]}..., but #{source} hashes to #{actual[0, 12]}..."
  end

  def table_digest
    inputs = NumberFormatterExport::CASES.map { |kase| kase.except(:label) }
    @table_digest ||= Digest::SHA256.hexdigest(
      JSON.generate(NumberFormatterExport.deep_stringify(inputs)),
    )
  end

  def inputs_match?(exported, table)
    table.each_with_index.all? do |kase, index|
      expected = NumberFormatterExport.deep_stringify(kase.except(:label)).slice(*INPUT_KEYS)
      exported[index].slice(*INPUT_KEYS) == expected
    end
  end

  def report_ok(document)
    cases = document.fetch("cases").size
    locales = document.fetch("locales").size
    authorities = document.fetch("authorities").size
    puts "  OK    #{relative(EXPORT)}#{' ' * 48}#{cases} cases, #{locales} locales, #{authorities} authorities"
    0
  end

  def relative(path)
    path.delete_prefix("#{File.expand_path('..', __dir__)}/")
  end
end

if $PROGRAM_NAME == __FILE__
  exit ExportValidator.run
end
