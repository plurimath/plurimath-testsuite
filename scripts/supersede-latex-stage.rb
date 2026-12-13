# frozen_string_literal: true

# Builds the next generation of the latex stage as the supersession of the
# latest one: the previous generation's payloads stay byte for byte with
# their provenance entries and producers unchanged (the contract's
# carry-forward), and every raw-tree or typed-model row whose answer changed
# under the current latexmath gains an -r2 sibling in its group's
# <group>-r2 payload, carrying the same input and options and the answer the
# current gem returns on BOTH engines. The sibling supersedes its original,
# which stays for history (the replay runs the highest -rN revision only).
#
# Run it inside a checkout of the latexmath gem, in the gem's own bundle:
#
#   cd latexmath && bundle exec ruby <testsuite>/scripts/supersede-latex-stage.rb \
#     --testsuite <testsuite checkout>
require "digest"
require "fileutils"
require "open3"
require "optparse"
require "yaml"

testsuite = nil
OptionParser.new do |o|
  o.on("--testsuite PATH") { |v| testsuite = v }
end.parse(ARGV)
abort "missing --testsuite" unless testsuite

root = File.expand_path(testsuite)
ledger = YAML.safe_load_file(File.join(root, "generations", "latex.yaml"), aliases: false)
prev_number = ledger["entries"].map { |e| e["generation"] }.max
number = prev_number + 1
prev_entry = ledger["entries"].find { |e| e["generation"] == prev_number }
prev_dir = File.join(root, prev_entry.fetch("path"))
prev_digest = prev_entry.fetch("snapshot_digest")
out = File.join(root, "stages", "latex", "generations", format("%06d", number))
abort "#{out} already exists" if File.exist?(out)

require "latexmath"
require_relative File.expand_path("scripts/stage_cases", Dir.pwd)
require_relative File.expand_path("scripts/replay_corpus", Dir.pwd)

gem_commit = Open3.capture2("git", "rev-parse", "HEAD").first.strip
script_commit = Open3.capture2("git", "-C", root, "rev-parse", "HEAD").first.strip
script_sha = Digest::SHA256.hexdigest(File.read(__FILE__))
prev_provenance = YAML.safe_load_file(File.join(prev_dir, "provenance.yaml"), aliases: false)

abort "the native engine is not available" unless Latexmath::Engine.native_available?

# Pass one: recompute every row of the pinned generation that is not already
# superseded, and collect the -r2 siblings of the rows whose answer changed.
# A row whose id has an -rN sibling is history: the sibling of the highest
# ordinal is the current one, so only that row runs.
new_payloads = {}
changed = []
docs = {}
prev_provenance["payloads"].each do |entry|
  name = entry["path"]
  bytes = File.binread(File.join(prev_dir, name))
  new_payloads[name] = bytes
  doc = YAML.safe_load(bytes, aliases: false)
  docs[name] = doc if doc.is_a?(Hash) && %w[raw-tree typed-model].include?(doc["boundary"])
end
revisions = Hash.new { |h, k| h[k] = [] }
docs.each_value do |doc|
  doc["cases"].each do |row|
    if (match = row["id"].match(/^(.*)-r(\d+)\z/))
      revisions[match[1]] << [match[2].to_i, row["id"]]
    end
  end
end
superseding = revisions.to_h { |base, list| [base, list.max_by { |ordinal, _| ordinal }.last] }

docs.each do |name, doc|
  boundary = doc["boundary"]
  supers = doc["cases"].filter_map do |row|
    next if superseding.key?(row["id"]) && superseding[row["id"]] != row["id"]

    where = "#{name} #{row['id']}"
    input = LatexmathReplayCorpus.decode(row.fetch("input"), where)
    opts = LatexmathReplayCorpus.options(row, where)
    actuals = LatexmathReplayCorpus::ENGINES.map do |engine|
      LatexmathReplayCorpus.outcome(input, opts, engine, boundary)
    end
    if actuals.uniq.size != 1
      raise LatexmathStageCases::Error, "#{where}: the Ruby and native engines disagree"
    end

    actual = actuals.first
    # The replay compares a typed-model row through the projection that
    # leaves out derived attributes the row does not record; a row changes
    # only when that comparison fails (the full actual is what the sibling
    # records, derived attributes included).
    compared = if boundary == "typed-model"
                 omitted = []
                 LatexmathReplayCorpus::ModelCompare.project(actual, row["expected"], omitted)
               else
                 actual
               end
    next if compared == row["expected"]

    { "id" => "#{row['id']}-r2", "input" => row["input"], "options" => row["options"],
      "expected" => actual }
  end
  changed << [name, doc, supers] unless supers.empty?
end

abort "nothing changed; no supersession needed" if changed.empty?

# Pass two: write the generation.
out_dir = File.join(out, "payloads")
FileUtils.mkdir_p(out_dir)
payload_entries = prev_provenance["payloads"].map { |e| Marshal.load(Marshal.dump(e)) }
producers = Marshal.load(Marshal.dump(prev_provenance["producers"]))
changed.group_by { |_, doc, _| doc["boundary"] }.each do |boundary, group|
  paths = group.map { |name, _, _| name }
  producer_name = "#{LatexmathStageCases::PRODUCERS.fetch(boundary)}-#{gem_commit[0, 7]}"
  producers[producer_name] = LatexmathStageCases::Identity.producer(
    testsuite: root, testsuite_commit: Open3.capture2("git", "-C", root, "log", "--format=%H", "-1",
                                                       "--", prev_dir).first.strip,
    payload_paths: paths, generation_dir: prev_dir.delete_prefix("#{root}/"),
    generation: prev_number, digest: prev_digest, boundary: boundary,
  )
  group.each do |name, doc, supers|
    payload = {
      "schema" => doc["schema"],
      "group" => "#{doc['group']}-r2",
      "description" => "Revision 2 of #{supers.size} #{doc['group']} #{boundary} expectation(s) that " \
                       "latexmath changed on purpose at #{gem_commit[0, 7]}: each <id>-r2 row " \
                       "supersedes the expected answer of <id>, whose original row stays unchanged " \
                       "as the generation #{prev_number} oracle. Same input and options as the originals.",
      "boundary" => boundary,
      "cases" => supers,
    }
    text = "# Written by plurimath-testsuite scripts/supersede-latex-stage.rb. Do not edit.\n" +
           YAML.dump(payload, line_width: -1)
    r2_name = name.sub(/\.yaml\z/, "-r2.yaml")
    abort "#{r2_name} already exists in generation #{prev_number}: " \
          "superseding its rows needs a new -r ordinal, not this script" if new_payloads.key?(r2_name)
    File.binwrite(File.join(out_dir, File.basename(r2_name)), text)
    payload_entries << {
      "path" => "payloads/#{File.basename(r2_name)}",
      "bytes" => text.bytesize,
      "sha256" => Digest::SHA256.hexdigest(text),
      "producer" => producer_name,
      "source" => { "relation" => "generated", "file" => nil },
      "rows" => supers.map { |c| c["id"] },
    }
  end
end
new_payloads.each do |name, bytes|
  File.binwrite(File.join(out_dir, File.basename(name)), bytes)
end

changed_list = changed.map do |name, _, supers|
  "#{name} (#{supers.map { |c| c['id'] }.join(', ')})"
end.join("; ")

provenance = prev_provenance.merge(
  "generation" => number,
  "notes" => "Generation #{prev_number}'s #{new_payloads.size} payloads, byte for byte (their " \
             "provenance entries and producers unchanged), plus #{changed.size} <group>-r2.yaml " \
             "payloads: #{changed.sum { |_, _, s| s.size }} revision-2 rows (<id>-r2) superseding " \
             "the answers latexmath changed at #{gem_commit[0, 7]}: #{changed_list}. Recomputed by " \
             "scripts/supersede-latex-stage.rb with latexmath #{Latexmath::VERSION} on the Ruby and " \
             "native engines, from the generation #{prev_number} rows.",
  "producers" => producers,
  "payloads" => payload_entries.sort_by { |e| e["path"].b },
)
text = "# Generation #{number} of the latex stage corpus. Immutable: " \
       "never edit this directory; add a new generation instead. See " \
       "docs/stage-corpus-contract.adoc.\n" + YAML.dump(provenance, line_width: -1)
File.binwrite(File.join(out, "provenance.yaml"), text)

snapshot = Dir.glob(File.join(out, "**", "*"))
              .reject { |p| File.directory?(p) }
              .sort_by { |p| p.delete_prefix("#{out}/").b }
              .map do |p|
  "#{Digest::SHA256.hexdigest(File.binread(p))}  #{p.delete_prefix("#{out}/")}\n"
end.join
digest = "sha256:#{Digest::SHA256.hexdigest(snapshot.encode('UTF-8'))}"

ledger["entries"] << {
  "generation" => number,
  "path" => "stages/latex/generations/#{format('%06d', number)}",
  "snapshot_digest" => digest,
  "payloads" => payload_entries.size,
  "rows" => payload_entries.sum { |e| e["rows"].size },
  "producer_kinds" => ledger["entries"].flat_map { |e| e["producer_kinds"] }.uniq,
  "change" => "extend",
  "rationale" => "Supersession of generation #{prev_number}: #{changed.sum { |_, _, s| s.size }} " \
                 "row(s) whose answer latexmath #{Latexmath::VERSION} (#{gem_commit[0, 7]}) changed " \
                 "on purpose gain -r2 siblings (#{changed_list}); every generation #{prev_number} " \
                 "payload is kept byte for byte.",
}
File.write(File.join(root, "generations", "latex.yaml"), YAML.dump(ledger, line_width: -1))

puts "generation #{number}: #{payload_entries.size} payloads, " \
     "#{changed.sum { |_, _, s| s.size }} superseded row(s), #{digest}"
