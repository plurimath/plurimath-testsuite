# frozen_string_literal: true

# Exports the number formatter's single source of truth for every Plurimath
# engine: the option schema (Formatter::OptionSchema: names, types, defaults,
# validation; plurimath#747), the option vocabulary
# (Formatter::Standard::DEFAULT_OPTIONS), the number authorities, every
# supported locale's resolved CLDR number config, and a case table with the
# expected strings the Ruby oracle produces. The Rust, TypeScript and Python
# engines derive their tables from this file and replay its cases
# byte-for-byte (plurimath#664).
#
# Run it with the oracle's bundle, from any directory:
#
#   BUNDLE_GEMFILE=<plurimath>/Gemfile bundle exec ruby \
#     scripts/export-number-formatter.rb --gem <plurimath> [--check]
#
# The oracle must be a git checkout of plurimath, and the bundle must
# load plurimath from that checkout; the provenance records the commit, the
# gem version, Ruby and rhoella. With --check nothing is written and the
# exit status says whether the committed export matches what the oracle
# produces today — every section but the interpreter the committed file was
# written under, which CI's is not.
#
# The output depends only on the oracle's code, its bundle and the case
# table below — never on time or local paths.

require "digest"
require "fileutils"
require "json"
require "open3"

module NumberFormatterExport
  SCHEMA = "plurimath-export/number-formatter/1"
  OUTPUT = "exports/number-formatter.json"
  GENERATOR = "scripts/export-number-formatter.rb"
  REPOSITORY = "https://github.com/plurimath/plurimath"

  # The case table: the inputs, never the expectations. `profile` selects the
  # Ruby entry point every engine mirrors — "number_formatter" is
  # NumberFormatter.new(locale, localize_number:, symbols:, authority:) and
  # "standard" is Formatter::Standard.new(locale:, string_format:,
  # options: symbols ⊕ { authority:, format: }), both answering through
  # localized_number; "exact" is the same NumberFormatter answering through
  # exact_number (plurimath#694): the digits as given, the symbol layers
  # only, so a case's digit-affecting options are recorded to show that they
  # are not applied. `format` names one of the authority's formats, `inline`
  # is a call's inline options. Symbols are
  # written as strings ("fold", "e", "plus") and so are hash keys — the gem
  # reads symbol keys (`FormatOptions` ignores a string-keyed option rather
  # than refusing it), so a Ruby replay symbolizes the hashes it hands over.
  # rubocop:disable Layout/LineLength
  CASES = [
    { id: "group-digits-apostrophe-decimal", profile: "number_formatter", locale: "en",
      localize_number: "#,##0.### #", symbols: { group_digits: 2, group: "'", decimal: "*" }, authority: nil, format: nil,
      inline: nil, input: "14236.39239", label: "group every 2 digits with custom separators and a template" },
    { id: "group-digits-zero-ungrouped", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { group_digits: 0 }, input: "1234567.891", label: "group_digits 0 leaves the integer ungrouped" },
    { id: "group-digits-three-default", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { group_digits: 3 }, input: "1234567", label: "threes group from the right" },
    { id: "iso-80000-1-threes-both-sides", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-80000-1", format: nil,
      inline: nil, input: "60007.12345", label: "ISO 80000-1: comma decimal, threes on both sides, hanging digit isolated" },
    { id: "iso-80000-1-hanging-isolated", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-80000-1", format: nil,
      inline: nil, input: "1234", label: "ISO 80000-1: four digits group with the hanging digit isolated" },
    { id: "iso-2533-iso-5", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-2533", format: "iso-5",
      inline: nil, input: "32232.232", label: "ISO 2533 iso-5: five digits, e-notation, space glyph, signed exponent" },
    { id: "iso-2533-iso-6", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-2533", format: "iso-6",
      inline: nil, input: "32232.232", label: "ISO 2533 iso-6 extends iso-5 with six digits" },
    { id: "iso-2533-nodecimal", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-2533", format: "nodecimal",
      inline: nil, input: "32232.232", label: "ISO 2533 nodecimal: fraction 0" },
    { id: "itu-apostrophe-groups", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "itu", format: nil,
      inline: nil, input: "1234567.891", label: "ITU: apostrophe groups" },
    { id: "si-brochure-fr-four-digits-folded", profile: "number_formatter", locale: "fr",
      localize_number: nil, symbols: {}, authority: "si-brochure", format: nil,
      inline: nil, input: "1234.567", label: "SI Brochure, French: comma decimal and a four-digit number ungrouped (hanging digit folded)" },
    { id: "si-brochure-fr-threes", profile: "number_formatter", locale: "fr",
      localize_number: nil, symbols: {}, authority: "si-brochure", format: nil,
      inline: nil, input: "12345.567", label: "SI Brochure, French: five digits group in threes" },
    { id: "si-brochure-en-threes-both-sides", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "si-brochure", format: nil,
      inline: nil, input: "12345.6789", label: "SI Brochure, English: threes on both sides" },
    { id: "metanorma-base-capital-e", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "metanorma", format: nil,
      inline: { notation: "e" }, input: "14000", label: "Metanorma base: capital E exponent glyph" },
    { id: "plain-ungrouped", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "plain", format: nil,
      inline: nil, input: "1234567.891", label: "plain: no grouping" },
    { id: "authority-per-call", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "itu", format: nil,
      inline: nil, input: "1234567.891", label: "authority selected per call" },
    { id: "inline-over-authority", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-80000-1", format: nil,
      inline: { decimal: "." }, input: "60007.12345", label: "inline options layer over the authority" },
    { id: "hi-indian-grouping", profile: "number_formatter", locale: "hi",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1234567.891", label: "hi: the Indian 3-2-2 grouping from the decimal pattern" },
    { id: "en-in-indian-grouping", profile: "number_formatter", locale: "en-IN",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1234567.891", label: "en-IN: the Indian 3-2-2 grouping from the decimal pattern" },
    { id: "es-minimum-grouping-four-digits", profile: "number_formatter", locale: "es",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1234.5", label: "es: minimumGroupingDigits 2 keeps four digits ungrouped" },
    { id: "es-minimum-grouping-five-digits", profile: "number_formatter", locale: "es",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "12345.5", label: "es: minimumGroupingDigits 2 groups five digits" },
    { id: "localize-number-overrides-grouping", profile: "number_formatter", locale: "hi",
      localize_number: "#,##0.###", symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1234567.891", label: "localize_number template overrides the locale grouping config" },
    { id: "inline-minimum-grouping-overrides-locale", profile: "number_formatter", locale: "es",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { minimum_grouping_digits: 1 }, input: "1234.5", label: "inline minimum_grouping_digits overrides the locale config" },
    { id: "hanging-fold-four-digits", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { hanging: "fold" }, input: "1234", label: "hanging fold: four digits ungrouped" },
    { id: "hanging-fold-five-digits", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { hanging: "fold" }, input: "12345", label: "hanging fold: five digits group in threes" },
    { id: "hanging-fold-seven-digits", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { hanging: "fold" }, input: "1234567", label: "hanging fold: the hanging digit folds, the rest group" },
    { id: "hanging-fold-sees-padded-digits", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { hanging: "fold", padding_digits: 6, group: " " }, input: "32", label: "hanging fold sees the padded digits" },
    { id: "secondary-group-digits-indian", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { secondary_group_digits: 2 }, input: "1234567.891", label: "secondary_group_digits 2 groups 3-2-2 from the right" },
    { id: "unknown-authority", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "nope", format: nil,
      inline: nil, input: "1", label: "unknown authority fails loudly" },
    { id: "unknown-format", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "itu", format: "iso-5",
      inline: nil, input: "1", label: "unknown format fails loudly" },
    { id: "named-format-without-authority", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: "iso-5",
      inline: nil, input: "1", label: "a named format without an authority fails loudly" },
    { id: "hanging-rejects-other-values", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { hanging: "drop" }, input: "1", label: "hanging rejects other values" },
    { id: "standard-profile-iso-80000-1", profile: "standard", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-80000-1", format: nil,
      inline: nil, input: "12345.6789", label: "Standard profile under ISO 80000-1: the profile's defaults yield to the authority" },
    { id: "standard-profile-si-brochure-fold", profile: "standard", locale: "en",
      localize_number: nil, symbols: {}, authority: "si-brochure", format: nil,
      inline: nil, input: "1234", label: "Standard profile under the SI Brochure: the authority's hanging rule wins over the profile default" },
    { id: "standard-profile-symbol-over-authority", profile: "standard", locale: "en",
      localize_number: nil, symbols: { group: "_" }, authority: "iso-80000-1", format: nil,
      inline: nil, input: "1234567.891", label: "Standard profile: the caller's stated symbol stays above the authority" },
    { id: "standard-profile-named-format", profile: "standard", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-2533", format: "iso-5",
      inline: nil, input: "12345.6789", label: "Standard profile: the authority's named format resolves" },
    { id: "standard-profile-inline-over-named-format", profile: "standard", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-2533", format: "iso-5",
      inline: { digit_count: 6 }, input: "12345.6789", label: "Standard profile: a call's inline options layer over the named format" },
    { id: "standard-profile-default-output", profile: "standard", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1234567.891", label: "Standard profile without an authority: the default output is unchanged" },
    { id: "standard-profile-german-locale-defaults", profile: "standard", locale: "de",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1234567.891", label: "Standard profile: the profile's defaults sit above the locale's symbols" },
    { id: "standard-profile-inline-format", profile: "standard", locale: "en",
      localize_number: nil, symbols: { group_digits: 2 }, authority: nil, format: nil,
      inline: { precision: 1 }, input: "1234567.891", label: "Standard profile: inline options above the profile's options" },
    { id: "iso-80000-1-en-format", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-80000-1", format: "en",
      inline: nil, input: "60007.12345", label: "ISO 80000-1 English profile (plurimath#669): the point decimal, the layout unchanged" },
    { id: "iso-80000-1-en-format-thousands", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-80000-1", format: "en",
      inline: nil, input: "1234567.891", label: "ISO 80000-1 English profile: space thousands grouping kept" },
    { id: "standard-profile-iso-80000-1-en", profile: "standard", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-80000-1", format: "en",
      inline: nil, input: "60007.12345", label: "Standard profile under the ISO 80000-1 English profile" },
    { id: "iso-2533-iso-5-zero-exponent", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-2533", format: "iso-5",
      inline: nil, input: "9.8198", label: "ISO 2533 iso-5: the signed exponent covers a zero one (plurimath#678)" },
    { id: "exponent-sign-plus-zero-exponent", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { notation: "e", digit_count: 5, exponent_sign: "plus", e: " ", decimal: ",", group: " ",
                fraction_group: " ", group_digits: 3, fraction_group_digits: 3 },
      input: "9.8198", label: "exponent_sign plus signs a zero exponent" },
    { id: "zero-exponent-unsigned-by-default", profile: "number_formatter", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { notation: "e", digit_count: 5, e: " ", decimal: ",", group: " ",
                fraction_group: " ", group_digits: 3, fraction_group_digits: 3 },
      input: "9.8198", label: "a zero exponent is bare without exponent_sign" },
    # The exact profile (plurimath#694): an uncertainty payload states its
    # digits, so no digit budget may reach it — from the call, the formatter
    # or an authority's format — while the symbol layers still apply.
    { id: "exact-digits-as-given", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1.230", label: "exact profile: the digits as given" },
    { id: "exact-ignores-significant", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { significant: 1 }, input: "1.230", label: "exact profile: a significant-digit budget is not applied" },
    { id: "exact-ignores-precision", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { precision: 1 }, input: "1.230", label: "exact profile: a precision is not applied" },
    { id: "exact-ignores-digit-count", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { digit_count: 2 }, input: "1.230", label: "exact profile: a total digit budget is not applied" },
    { id: "exact-ignores-notation", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { notation: "e" }, input: "1230.004", label: "exact profile: an exponent notation is not applied" },
    { id: "exact-ignores-base", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { base: 16 }, input: "255.5", label: "exact profile: a base conversion is not applied" },
    { id: "exact-ignores-padding", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { padding_digits: 6 }, input: "1.230", label: "exact profile: padding is not applied" },
    { id: "exact-ignores-formatter-digit-options", profile: "exact", locale: "en",
      localize_number: nil, symbols: { significant: 1, precision: 1 }, authority: nil, format: nil,
      inline: nil, input: "1.230", label: "exact profile: the formatter's own digit options are not applied" },
    { id: "exact-authority-format-digits", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-2533", format: "iso-5",
      inline: nil, input: "1.230", label: "exact profile: an authority format's digit budget is not applied; its symbols are" },
    { id: "exact-authority-format-nodecimal", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: "iso-2533", format: "nodecimal",
      inline: nil, input: "1.230", label: "exact profile: an authority format's zero precision is not applied" },
    { id: "exact-authority-symbols-itu", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: "itu", format: nil,
      inline: nil, input: "1234567.891", label: "exact profile: the ITU grouping applies" },
    { id: "exact-si-brochure-french", profile: "exact", locale: "fr",
      localize_number: nil, symbols: {}, authority: "si-brochure", format: nil,
      inline: nil, input: "1234567.891", label: "exact profile: the SI Brochure layout with the French decimal marker" },
    { id: "exact-locale-de", profile: "exact", locale: "de",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1230.004", label: "exact profile: the locale's decimal marker and grouping apply" },
    { id: "exact-indian-grouping", profile: "exact", locale: "en-IN",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1234567.891", label: "exact profile: the locale's secondary grouping applies" },
    { id: "exact-inline-symbols", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { decimal: "|", group: "." }, input: "1230.004", label: "exact profile: a call's symbol options apply" },
    { id: "exact-inline-grouping", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { group: " ", decimal: ",", fraction_group: " ", fraction_group_digits: 4 },
      input: "1234567.123456789", label: "exact profile: integer and fraction grouping apply; the digits do not change" },
    { id: "exact-template-symbols", profile: "exact", locale: "de",
      localize_number: "#,##0.###", symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1230.004", label: "exact profile: a localize_number template's separators apply, above the locale's" },
    { id: "exact-positive-sign", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { number_sign: "plus" }, input: "1.230", label: "exact profile: number_sign plus marks a positive number" },
    { id: "exact-negative-value", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "-1.230", label: "exact profile: a negative value keeps its sign" },
    { id: "exact-exponent-as-written", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: nil, input: "1.23E-5", label: "exact profile: an exponent is rendered as written" },
    { id: "exact-refuses-nil-decimal", profile: "exact", locale: "en",
      localize_number: nil, symbols: {}, authority: nil, format: nil,
      inline: { decimal: nil }, input: "1.230", label: "exact profile: a nil decimal marker is refused" },
  ].freeze
  # rubocop:enable Layout/LineLength

  class Error < StandardError; end

  module_function

  def run(argv)
    options = parse_args(argv)
    gem_dir = File.realpath(options[:gem])
    require "plurimath"
    assert_oracle!(gem_dir)

    document = build(gem_dir)
    options[:check] ? check(document) : write(document)
  end

  def check(document)
    committed = File.file?(output_path) && JSON.parse(File.read(output_path))
    if committed && text(comparable(committed)) == text(comparable(document))
      puts "#{OUTPUT}: matches #{oracle_label(document)}"
      return 0
    end
    warn "#{OUTPUT}: stale against #{oracle_label(document)}; rerun #{GENERATOR}"
    1
  end

  def text(document)
    "#{JSON.pretty_generate(document)}\n"
  end

  # Everything the oracle decides; the interpreter that wrote the committed
  # file is provenance of that file, not of the oracle's answers.
  def comparable(document)
    document.merge("provenance" => document.fetch("provenance").except("ruby"))
  end

  def write(document)
    FileUtils.mkdir_p(File.dirname(output_path))
    File.write(output_path, text(document))
    report(document)
    0
  end

  def report(document)
    cases = document.fetch("cases")
    refusals = cases.count { |kase| kase.key?("error") }
    puts "#{OUTPUT}: #{cases.size} cases (#{refusals} refusals), " \
         "#{document.fetch('authorities').size} authorities, " \
         "#{document.fetch('locales').size} locales from #{oracle_label(document)}"
  end

  def output_path
    File.expand_path("../#{OUTPUT}", __dir__)
  end

  def oracle_label(document)
    document.fetch("provenance").fetch("commit")[0, 7]
  end

  def parse_args(argv)
    options = { gem: nil, check: false }
    until argv.empty?
      arg = argv.shift
      case arg
      when "--gem" then options[:gem] = argv.shift
      when "--check" then options[:check] = true
      else raise Error,
                 "unknown argument #{arg.inspect}; usage: #{GENERATOR} --gem PATH [--check]"
      end
    end
    unless options[:gem]
      raise Error,
            "the oracle is required: --gem PATH (a plurimath git checkout)"
    end

    options
  end

  def assert_oracle!(gem_dir)
    status = Open3.capture3("git", "-C", gem_dir, "rev-parse", "HEAD")[2]
    unless status.success?
      raise Error,
            "#{gem_dir} is not a git checkout; the provenance must name the commit that ran"
    end

    # Every plurimath feature, loaded now or autoloaded later, must resolve
    # to the oracle: under another checkout's bundle Bundler unshifts that
    # gem's lib ahead of -I, and a mixed load would record one commit while
    # running another's code. The first load-path entry holding plurimath
    # decides every later require.
    first = $LOAD_PATH.find { |dir| File.file?(File.join(dir, "plurimath.rb")) }
    return if first && File.expand_path(first).start_with?("#{gem_dir}/")

    raise Error, "the bundle resolves plurimath from #{first.inspect}, not #{gem_dir}/lib; " \
                 "run with BUNDLE_GEMFILE=#{gem_dir}/Gemfile"
  end

  def build(gem_dir)
    {
      "schema" => SCHEMA,
      "provenance" => provenance(gem_dir),
      "default_options" => deep_stringify(Plurimath::Formatter::Standard::DEFAULT_OPTIONS),
      "option_schema" => Plurimath::Formatter::OptionSchema.export,
      "authorities" => authorities,
      "locales" => locales,
      "cases" => CASES.map { |kase| export_case(kase) },
    }
  end

  def provenance(gem_dir)
    commit, _, status = Open3.capture3("git", "-C", gem_dir, "rev-parse", "HEAD")
    raise Error, "cannot read the oracle commit" unless status.success?

    inputs = CASES.map { |kase| kase.except(:label) }
    {
      "repository" => REPOSITORY,
      "commit" => commit.strip,
      "version" => Plurimath::VERSION,
      "ruby" => RUBY_DESCRIPTION,
      "rhoella" => Gem.loaded_specs["rhoella"]&.version.to_s,
      "generator" => { "path" => GENERATOR,
                       "sha256" => Digest::SHA256.file(__FILE__).hexdigest },
      "case_table_sha256" => Digest::SHA256.hexdigest(JSON.generate(deep_stringify(inputs))),
    }
  end

  # Every supported locale's resolved config: rhoella's CLDR number config,
  # or the hand table where rhoella has none (the resolver's own order).
  def locales
    Plurimath::Formatter::SupportedLocales::LOCALES.keys.to_h do |locale|
      resolver = Plurimath::Formatter::Numbers::SymbolResolver.new(locale, symbols: {}, localize_number: nil)
      [locale.to_s, deep_stringify(resolver.resolve)]
    end
  end

  # In declaration order (`Authorities.ids`), which the sorted form would
  # lose: it is the order the unknown-authority refusal lists, and the order
  # every engine's id table mirrors.
  def authorities
    data = Plurimath::Formatter::Numbers::Authorities::DATA
    data.keys.to_h { |id| [id.to_s, deep_stringify(data[id])] }
  end

  def export_case(kase)
    call = kase[:inline] || (kase[:profile] == "standard" ? nil : kase[:format]) || {}
    document = deep_stringify(kase.except(:inline, :format, :authority))
      .merge("authority" => kase[:authority], "format" => kase[:format], "inline" => kase[:inline])
    document.merge("expected" => answer(kase, call))
  rescue Plurimath::ConfigurationError => e
    document.merge("error" => { "class" => e.class.name, "message" => e.message })
  end

  # The entry point the profile names: localized_number, or exact_number for
  # the exact profile (plurimath#694).
  def answer(kase, call)
    formatter = build_formatter(kase)
    return formatter.exact_number(kase[:input], format: call) if kase[:profile] == "exact"

    formatter.localized_number(kase[:input], format: call)
  end

  def build_formatter(kase)
    if kase[:profile] == "standard"
      options = kase[:symbols].merge(authority: kase[:authority], format: kase[:format]).compact
      return Plurimath::Formatter::Standard.new(
        locale: kase[:locale], string_format: kase[:localize_number], options: options,
      )
    end

    Plurimath::NumberFormatter.new(
      kase[:locale],
      localize_number: kase[:localize_number],
      symbols: kase[:symbols],
      authority: kase[:authority],
    )
  end

  # Symbols travel as strings ("fold", "e") and hashes in key order, so the
  # file is the same bytes for every engine and every run.
  def deep_stringify(value)
    case value
    when Hash then value.keys.sort.to_h { |key| [key.to_s, deep_stringify(value[key])] }
    when Array then value.map { |item| deep_stringify(item) }
    when Symbol then value.to_s
    else value
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    exit NumberFormatterExport.run(ARGV)
  rescue NumberFormatterExport::Error => e
    warn "export-number-formatter: #{e.message}"
    exit 1
  end
end
