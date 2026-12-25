# frozen_string_literal: true

# Builds the next generation of the omml stage as the supersession of the
# latest one: the previous generation's payloads stay byte for byte with
# their provenance entries and producers unchanged (the contract's
# carry-forward), and every model-roundtrip row whose answer changed under
# the current omml gem gains a revision sibling in its group's
# <group>-rN payload, carrying the same input and options and the answer
# the current gem returns. A row that has no earlier revision gains an -r2
# sibling; a row whose latest revision is -rN gains -r(N+1), so a later
# change never reuses an id. The sibling supersedes its original, which
# stays for history: the replay runs only the highest -rN revision of each
# id.
#
# Run it inside a checkout of the omml gem, in the gem's own bundle, with
# the reason the answers moved (recorded in the provenance and the ledger):
#
#   cd omml && bundle exec ruby <testsuite>/scripts/supersede-omml-stage.rb \
#     --testsuite <testsuite checkout> --reason "<what behaviour moved>"
require "digest"
require "fileutils"
require "open3"
require "optparse"
require "yaml"

TESTSUITE_REPOSITORY = "https://github.com/plurimath/plurimath-testsuite"
GEM_REPOSITORY = "https://github.com/plurimath/omml"
SCRIPT_PATH = "scripts/supersede-omml-stage.rb"
BOUNDARY = "model-roundtrip"
REVISION_ID = /\A(.*)-r(\d+)\.model-roundtrip\z/
BASE_ID = /(?:-r\d+)?\.model-roundtrip\z/

testsuite = nil
reason = nil
OptionParser.new do |o|
  o.on("--testsuite PATH") { |v| testsuite = v }
  o.on("--reason TEXT") { |v| reason = v }
end.parse(ARGV)
abort "missing --testsuite" unless testsuite
abort "missing --reason" unless reason

root = File.expand_path(testsuite)
ledger = YAML.safe_load_file(File.join(root, "generations", "omml.yaml"),
                             aliases: false)
prev_number = ledger["entries"].map { |e| e["generation"] }.max
number = prev_number + 1
prev_entry = ledger["entries"].find { |e| e["generation"] == prev_number }
prev_dir = File.join(root, prev_entry.fetch("path"))
out = File.join(root, "stages", "omml", "generations", format("%06d", number))
abort "#{out} already exists" if File.exist?(out)

require "omml"
require_relative File.expand_path("scripts/replay_corpus", Dir.pwd)

dirty = Open3.capture2("git", "status", "--porcelain",
                       "--untracked-files=no").first
abort "the omml checkout has uncommitted changes:\n#{dirty}" unless dirty.empty?

gem_commit = Open3.capture2("git", "rev-parse", "HEAD").first.strip
sha = gem_commit[0, 7]
script_commit = Open3.capture2("git", "-C", root, "rev-parse",
                               "HEAD").first.strip
prev_commit = Open3.capture2("git", "-C", root, "log", "--format=%H", "-1",
                             "--", prev_dir).first.strip
prev_provenance = YAML.safe_load_file(File.join(prev_dir, "provenance.yaml"),
                                      aliases: false)
rel_dir = prev_dir.delete_prefix("#{root}/")

file = lambda do |repository, commit, base, rel|
  { "repository" => repository, "commit" => commit, "path" => rel,
    "sha256" => Digest::SHA256.hexdigest(File.binread(File.join(base, rel))) }
end

# The producer block of the stage gem that recomputed the revision rows.
def producer(file:, root:, gem_commit:, script_commit:, inputs:)
  lock_text = File.read(File.join(Dir.pwd, "Gemfile.lock"))
  lock = Bundler::LockfileParser.new(lock_text)
  resolved = lock.specs.to_h { |s| [s.name, s.version.to_s] }
  git_block = lock_text[/^GIT\n(.*?)^PLATFORMS\n/m, 1] || ""
  git_sources = {}
  git_block.scan(/^  (\S+):\n    remote: (\S+)\n    revision: ([0-9a-f]+)/) do |n, r, rev|
    branch = git_block[/^  #{Regexp.escape(n)}:\n.*?^    branch: (\S+)\n/m, 1]
    git_sources[n] =
      { "repository" => r, "branch" => branch, "revision" => rev }
  end
  tag_out, tag_ok = Open3.capture2("git", "describe", "--tags",
                                   "--exact-match", "HEAD")
  release_tag = tag_ok ? tag_out.strip : "v#{Omml::VERSION}"
  adapter = Lutaml::Model::Config.xml_adapter
  adapter_name = adapter.is_a?(String) ? adapter : adapter.name
  committed = Open3.capture2("git", "ls-files", "--error-unmatch",
                             "Gemfile.lock")
    .last.success?

  {
    "kind" => "stage-gem",
    "repository" => GEM_REPOSITORY,
    "commit" => gem_commit,
    "version" => Omml::VERSION,
    "generator" => file.call(TESTSUITE_REPOSITORY, script_commit, root,
                             SCRIPT_PATH),
    "inputs" => inputs,
    "environment" => {
      "ruby" => { "engine" => RUBY_ENGINE, "version" => RUBY_VERSION },
      "xml_engine" => adapter_name,
      "lockfile" => {
        "path" => "Gemfile.lock",
        "committed" => committed,
        "sha256" => Digest::SHA256.hexdigest(lock_text),
        "resolved_gems" => resolved.size,
        "platforms" => lock.platforms.map(&:to_s),
        "bundler" => Bundler::VERSION,
        "git_sources" => git_sources,
        "resolved" => resolved,
      },
      "dependencies" => resolved.slice("lutaml", "moxml", "leptris"),
      "compiler" => nil,
      "binding" => nil,
      "lml" => nil,
    },
    "semantic_boundary" => BOUNDARY,
    "configuration" => {
      "entry_point" => "Omml.parse",
      "options" => {},
      "serializer" => "to_xml",
      "release_tag" => release_tag,
      "installed_with" => "bundle install",
    },
  }
end

# Pass one: recompute every model-roundtrip row of the latest generation
# that is not already superseded, and collect the revision siblings (by
# ordinal) of the rows whose answer changed. A row whose id has an -rN
# sibling is history: the sibling of the highest ordinal is the current
# one, so only that runs.
new_payloads = {}
docs = {}
prev_provenance["payloads"].each do |entry|
  name = entry["path"]
  bytes = File.binread(File.join(prev_dir, name))
  new_payloads[name] = bytes
  doc = YAML.safe_load(bytes, aliases: false)
  docs[name] = doc if doc.is_a?(Hash) && doc["boundary"] == BOUNDARY
end
revisions = Hash.new { |h, k| h[k] = [] }
docs.each_value do |doc|
  doc["cases"].each do |row|
    next unless (match = row["id"].match(REVISION_ID))

    revisions[match[1]] << [match[2].to_i, row["id"]]
  end
end
superseding = revisions.to_h do |base, list|
  [base, list.max_by { |ordinal, _| ordinal }.last]
end

changed = []
docs.each do |name, doc|
  supers = doc["cases"].filter_map do |row|
    base = row["id"].sub(BASE_ID, "")
    next if superseding.key?(base) && superseding[base] != row["id"]

    where = "#{name} #{row['id']}"
    actual = OmmlReplayCorpus.outcome(OmmlReplayCorpus.decode(row, where))
    next if actual == row["expected"]

    match = row["id"].match(REVISION_ID)
    ordinal = match ? match[2].to_i + 1 : 2
    { "id" => "#{base}-r#{ordinal}.model-roundtrip",
      "input" => row["input"], "options" => row["options"],
      "expected" => actual }
  end
  next if supers.empty?

  by_ordinal = supers.group_by do |c|
    c["id"][/-r(\d+)\.model-roundtrip\z/, 1].to_i
  end
  changed << [name, doc, by_ordinal]
end

abort "nothing changed; no supersession needed" if changed.empty?

# Pass two: write the generation.
out_dir = File.join(out, "payloads")
FileUtils.mkdir_p(out_dir)
payload_entries = Marshal.load(Marshal.dump(prev_provenance["payloads"]))
producers = Marshal.load(Marshal.dump(prev_provenance["producers"]))
producer_name = "omml-#{sha}"
producers[producer_name] = producer(
  file: file, root: root, gem_commit: gem_commit, script_commit: script_commit,
  inputs: changed.map do |name, _, _|
    file.call(TESTSUITE_REPOSITORY, prev_commit, root, "#{rel_dir}/#{name}")
  end
)
changed.each do |name, doc, by_ordinal|
  by_ordinal.each do |ordinal, supers|
    base_name = name.sub(/-r\d+\.yaml\z/, ".yaml")
    group = doc["group"].sub(/-r\d+\z/, "")
    payload = {
      "schema" => doc["schema"],
      "group" => "#{group}-r#{ordinal}",
      "description" => "Revision #{ordinal} of #{supers.size} #{group} " \
                       "model-roundtrip expectation(s) that omml changed at " \
                       "#{sha} (#{reason}): each <id>-r#{ordinal} row supersedes " \
                       "the expected answer of <id>, whose original row stays " \
                       "unchanged as the generation #{prev_number} oracle. Same " \
                       "input and options as the originals.",
      "boundary" => BOUNDARY,
      "cases" => supers,
    }
    text = "# Written by plurimath-testsuite #{SCRIPT_PATH}. Do not edit.\n" +
      YAML.dump(payload, line_width: -1)
    r_name = base_name.sub(/\.yaml\z/, "-r#{ordinal}.yaml")
    if new_payloads.key?(r_name)
      abort "#{r_name} already exists in generation #{prev_number}: " \
            "superseding its rows needs a new -r ordinal, not this script"
    end

    File.binwrite(File.join(out_dir, File.basename(r_name)), text)
    payload_entries << {
      "path" => "payloads/#{File.basename(r_name)}",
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

changed_list = changed.flat_map do |name, _, by_ordinal|
  by_ordinal.map do |ordinal, supers|
    ids = supers.map { |c| c["id"] }.join(", ")
    "#{name} -r#{ordinal} (#{ids})"
  end
end.join("; ")
superseded = changed.sum { |_, _, by| by.values.sum(&:size) }
revisions_written = changed.flat_map { |_, _, by| by.keys }.uniq.sort
  .map { |o| "-r#{o}" }.join(", ")

provenance = prev_provenance.merge(
  "generation" => number,
  "notes" => "Generation #{prev_number}'s #{new_payloads.size} payloads, byte " \
             "for byte (their provenance entries and producers unchanged), plus " \
             "#{changed.size} revision payloads: #{superseded} rows " \
             "(#{revisions_written}) superseding the answers omml #{Omml::VERSION} " \
             "changed at #{sha} (#{reason}): #{changed_list}. Recomputed by " \
             "#{SCRIPT_PATH} from the generation #{prev_number} rows.",
  "producers" => producers,
  "payloads" => payload_entries.sort_by { |e| e["path"].b },
)
text = "# Generation #{number} of the omml stage corpus. Immutable: " \
       "never edit this directory; add a new generation instead. See " \
       "docs/stage-corpus-contract.adoc.\n" + YAML.dump(provenance,
                                                        line_width: -1)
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
  "path" => "stages/omml/generations/#{format('%06d', number)}",
  "snapshot_digest" => digest,
  "payloads" => payload_entries.size,
  "rows" => payload_entries.sum { |e| e["rows"].size },
  "producer_kinds" => ledger["entries"].flat_map do |e|
    e["producer_kinds"]
  end.uniq,
  "change" => "extend",
  "rationale" => "Supersession of generation #{prev_number}: #{superseded} " \
                 "model-roundtrip row(s) whose answer omml #{Omml::VERSION} " \
                 "(#{sha}) changed (#{reason}) gain #{revisions_written} siblings " \
                 "(#{changed_list}); every generation #{prev_number} payload is " \
                 "kept byte for byte.",
}
File.write(File.join(root, "generations", "omml.yaml"),
           YAML.dump(ledger, line_width: -1))

puts "generation #{number}: #{payload_entries.size} payloads, " \
     "#{superseded} superseded row(s), #{digest}"
