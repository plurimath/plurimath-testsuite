# frozen_string_literal: true

# Builds the next generation of the mathml stage as the supersession of
# the latest one: the previous generation's payloads stay byte for byte
# (the contract's carry-forward), and every model-roundtrip row whose
# answer changed under the current mml gem gains an -r2 sibling in its
# group's <group>-r2 payload, carrying the same input and the answer the
# current gem returns.
#
# Run it inside a checkout of the mml gem, in the gem's own bundle:
#
#   cd mml && bundle exec ruby <testsuite>/scripts/supersede-mathml-stage.rb \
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
ledger = YAML.safe_load_file(File.join(root, "generations", "mathml.yaml"),
                             aliases: false)
prev_number = ledger["entries"].map { |e| e["generation"] }.max
number = prev_number + 1
prev_dir = File.join(root, "stages", "mathml", "generations",
                     format("%06d", prev_number))
out = File.join(root, "stages", "mathml", "generations",
                format("%06d", number))
abort "#{out} already exists" if File.exist?(out)

require "mml"
require_relative File.expand_path("scripts/replay_corpus", Dir.pwd)

gem_commit = Open3.capture2("git", "rev-parse", "HEAD").first.strip
script_commit = Open3.capture2("git", "-C", root, "rev-parse", "HEAD").first.strip
script_sha = Digest::SHA256.hexdigest(File.read(__FILE__))
prev_provenance = YAML.safe_load_file(File.join(prev_dir, "provenance.yaml"),
                                      aliases: false)
prev_inputs = prev_provenance["producers"]["mml"]["inputs"]
prev_commit = Open3.capture2("git", "-C", root, "log", "--format=%H", "-1",
                             "--", prev_dir).first.strip

# Pass one: recompute every model-roundtrip row's current revision and
# collect the next revision siblings of the rows whose answer changed. A
# row whose id has an -rN sibling is history: the sibling of the highest
# ordinal is the current one, so only that runs. The sibling lives in its
# own payload file, so the scan spans the whole generation.
REVISION_ID = /\A(.*)-r(\d+)\.model-roundtrip\z/
BASE_ID = /(?:-r\d+)?\.model-roundtrip\z/
new_payloads = {}
docs = {}
prev_provenance["payloads"].each do |entry|
  name = entry["path"]
  bytes = File.binread(File.join(prev_dir, name))
  new_payloads[name] = bytes
  doc = YAML.safe_load(bytes, aliases: false)
  docs[name] = doc if doc.is_a?(Hash) && doc["boundary"] == "model-roundtrip"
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

    actual = MmlReplayCorpus.outcome(row["input"]["str"])
    next if actual == row["expected"]

    match = row["id"].match(REVISION_ID)
    ordinal = match ? match[2].to_i + 1 : 2
    { "id" => "#{base}-r#{ordinal}.model-roundtrip",
      "input" => row["input"], "options" => row["options"],
      "expected" => actual }
  end
  next if supers.empty?

  changed << [name, doc,
              supers.group_by { |c| c["id"][/-r(\d+)\.model-roundtrip\z/, 1].to_i }]
end

abort "nothing changed; no supersession needed" if changed.empty?

# Pass two: write the generation.
out_dir = File.join(out, "payloads")
FileUtils.mkdir_p(out_dir)
payload_entries = []
changed.each do |name, doc, by_ordinal|
  by_ordinal.each do |ordinal, supers|
    base_name = name.sub(/-r\d+\.yaml\z/, ".yaml")
    group = doc["group"].sub(/-r\d+\z/, "")
    payload = {
      "schema" => doc["schema"],
      "group" => "#{group}-r#{ordinal}",
      "description" => "Revision #{ordinal} of #{supers.size} #{group} " \
                       "model-roundtrip expectation(s) that the current mml " \
                       "gem returns differently under the dependencies it " \
                       "resolves: each <id>-r#{ordinal} row supersedes the " \
                       "expected answer of <id>, which stays for history.",
      "boundary" => doc["boundary"],
      "cases" => supers,
    }
    text = "# Written by plurimath-testsuite " \
           "scripts/supersede-mathml-stage.rb. Do not edit.\n" +
           YAML.dump(payload)
    r_name = base_name.sub(/\.yaml\z/, "-r#{ordinal}.yaml")
    abort "#{r_name} already exists in generation #{prev_number}: " \
          "superseding its rows needs a new -r ordinal, not this script" if
          new_payloads.key?(r_name)
    File.binwrite(File.join(out_dir, File.basename(r_name)), text)
    payload_entries << {
      "path" => "payloads/#{File.basename(r_name)}",
      "bytes" => text.bytesize,
      "sha256" => Digest::SHA256.hexdigest(text),
      "producer" => "mml",
      "source" => { "relation" => "generated", "file" => nil },
      "rows" => supers.map { |c| c["id"] },
    }
  end
end
new_payloads.each do |name, bytes|
  File.binwrite(File.join(out_dir, File.basename(name)), bytes)
  payload_entries << {
    "path" => "payloads/#{File.basename(name)}",
    "bytes" => bytes.bytesize,
    "sha256" => Digest::SHA256.hexdigest(bytes),
    "producer" => "mml",
    "source" => {
      "relation" => "copy",
      "file" => {
        "repository" => "https://github.com/plurimath/plurimath-testsuite",
        "commit" => prev_commit,
        "path" => "stages/mathml/generations/#{format('%06d', prev_number)}/#{name}",
        "sha256" => Digest::SHA256.hexdigest(bytes),
      },
    },
    "rows" => prev_provenance["payloads"]
              .find { |e| e["path"] == name }["rows"],
  }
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

lock = Bundler::LockfileParser.new(File.read(File.join(Dir.pwd, "Gemfile.lock")))
resolved = lock.specs.to_h { |s| [s.name, s.version.to_s] }
lock_text = File.read(File.join(Dir.pwd, "Gemfile.lock"))
git_block = lock_text[/^GIT\n(.*?)^PLATFORMS\n/m, 1] || ""
git_sources = {}
git_block.scan(/^  (\S+):\n    remote: (\S+)\n    revision: ([0-9a-f]+)/) do |name, remote, revision|
  branch = git_block[/^  #{Regexp.escape(name)}:\n.*?^    branch: (\S+)\n/m, 1]
  git_sources[name] = { "repository" => remote, "branch" => branch,
                        "revision" => revision }
end
tag_out, tag_ok = Open3.capture2("git", "describe", "--tags",
                                 "--exact-match", "HEAD")
release_tag = tag_ok ? tag_out.strip : "v#{Mml::VERSION}"
adapter = Lutaml::Model::Config.xml_adapter
adapter_name = adapter.is_a?(String) ? adapter : adapter.name

provenance = {
  "schema" => "plurimath-stage/provenance/1",
  "language" => "mathml",
  "generation" => number,
  "notes" => "Supersession of generation #{prev_number}: the " \
             "model-roundtrip answers the current mml gem returns under " \
             "the dependencies it resolves today (lutaml " \
             "#{Gem.loaded_specs['lutaml'].version}, moxml " \
             "#{Gem.loaded_specs['moxml'].version}) differ for " \
             "#{superseded} row(s): #{changed_list}. " \
             "The originals stay byte for byte. Recomputed by " \
             "scripts/supersede-mathml-stage.rb with mml #{Mml::VERSION} " \
             "at #{gem_commit[0, 7]}.",
  "producers" => {
    "mml" => {
      "kind" => "stage-gem",
      "repository" => "https://github.com/plurimath/mml",
      "commit" => gem_commit,
      "version" => Mml::VERSION,
      "generator" => {
        "repository" => "https://github.com/plurimath/plurimath-testsuite",
        "commit" => script_commit,
        "path" => "scripts/supersede-mathml-stage.rb",
        "sha256" => script_sha,
      },
      "inputs" => prev_inputs,
      "environment" => {
        "ruby" => { "engine" => defined?(RUBY_ENGINE) ? RUBY_ENGINE : "ruby",
                    "version" => RUBY_VERSION },
        "xml_engine" => adapter_name,
        "lockfile" => {
          "path" => "Gemfile.lock",
          "committed" => false,
          "sha256" => Digest::SHA256.hexdigest(
            File.read(File.join(Dir.pwd, "Gemfile.lock"))
          ),
          "bundler" => Bundler::VERSION,
          "platforms" => lock.platforms.map(&:to_s),
          "git_sources" => git_sources,
          "resolved" => resolved,
        },
        "dependencies" => {
          "lutaml" => resolved["lutaml"],
          "moxml" => resolved["moxml"],
        },
        "compiler" => nil,
        "binding" => nil,
        "lml" => nil,
      },
      "semantic_boundary" => "model-roundtrip",
      "configuration" => {
        "entry_point" => "Mml.parse",
        "options" => { "version" => 3, "namespace_exist" => true },
        "serializer" => "to_xml",
        "release_tag" => release_tag,
        "installed_with" => "bundle install",
      },
    },
  },
  "payloads" => payload_entries.sort_by { |e| e["path"].b },
}
text = "# Generation #{number} of the mathml stage corpus. Immutable: " \
       "never edit this directory; add a new generation instead. See " \
       "docs/stage-corpus-contract.adoc.\n" + YAML.dump(provenance)
File.binwrite(File.join(out, "provenance.yaml"), text)

snapshot = Dir.glob(File.join(out, "**", "*"))
              .reject { |p| File.directory?(p) }
              .sort_by { |p| p.delete_prefix("#{out}/").b }
              .map do |p|
  "#{Digest::SHA256.hexdigest(File.binread(p))}  " \
    "#{p.delete_prefix("#{out}/")}\n"
end.join
digest = "sha256:#{Digest::SHA256.hexdigest(snapshot.encode('UTF-8'))}"

ledger["entries"] << {
  "generation" => number,
  "path" => "stages/mathml/generations/#{format('%06d', number)}",
  "snapshot_digest" => digest,
  "payloads" => payload_entries.size,
  "rows" => payload_entries.sum { |e| e["rows"].size },
  "producer_kinds" => ["stage-gem"],
  "change" => "extend",
  "rationale" => "Generation #{number}: supersession of generation " \
                 "#{prev_number} — #{superseded} " \
                 "model-roundtrip row(s) changed under mml #{Mml::VERSION} " \
                 "(#{gem_commit[0, 7]}) with lutaml " \
                 "#{Gem.loaded_specs['lutaml'].version} / moxml " \
                 "#{Gem.loaded_specs['moxml'].version}; the changed rows " \
                 "gain #{revisions_written} siblings, every payload copies " \
                 "byte for byte.",
}
File.write(File.join(root, "generations", "mathml.yaml"), YAML.dump(ledger))

puts "generation #{number}: #{payload_entries.size} payloads, " \
     "#{superseded} superseded row(s), #{digest}"
