# frozen_string_literal: true

# Builds generation N+1 of the openmath stage as the supersession of
# generation N: the previous generation's payloads stay byte for byte
# (the contract's carry-forward), and every row whose answer changed
# under the current gem gains a sibling in its group's revision payload,
# carrying the same input and options and the answer the current gem
# returns. A row that has no earlier revision gains an -r2 sibling; a
# row whose latest revision is -rN gains -r(N+1), so a later change
# takes the next ordinal and never reuses an id. Rows the regenerator's
# selection no longer covers are recomputed live through the generator's
# own functions. Plainly new cases (the regenerator's wider selection)
# land in the revision payloads with their own ids, unrenamed.
#
# Run it inside a checkout of the openmath gem, in the gem's own bundle,
# after scripts/generate-openmath-stage.rb produced the candidate:
#
#   cd openmath && bundle exec ruby <testsuite>/scripts/supersede-openmath-stage.rb \
#     --candidate <candidate dir> --testsuite <testsuite checkout> \
#     --generator-commit <testsuite commit of supersede script> \
#     --reason "<what behaviour moved>"
require "yaml"
require "fileutils"
require "digest"
require "json"

def option(name)
  ARGV.include?(name) ? ARGV[ARGV.index(name) + 1] : nil
end

candidate_dir = option("--candidate")
testsuite = option("--testsuite")
gen_commit = option("--generator-commit")
reason = option("--reason")
abort "missing --candidate/--testsuite/--generator-commit" unless candidate_dir && testsuite && gen_commit

require_relative "generate-openmath-stage"
require "openmath"

root = File.expand_path(testsuite)
ledger = YAML.safe_load_file(File.join(root, "generations", "openmath.yaml"), aliases: false)
number = ledger["entries"].map { |e| e["generation"] }.max + 1
prev_number = number - 1
prev_payloads = File.join(root, "stages", "openmath", "generations", format("%06d", prev_number), "payloads")
out = File.join(root, "stages", "openmath", "generations", format("%06d", number))
abort "#{out} already exists" if File.exist?(out)

SUFFIX = /\.(model-roundtrip|validation|evaluation|cd-loading)\z/.freeze
REVISION = /\A(.*?)(?:-r(\d+))?(\.(?:model-roundtrip|validation|evaluation|cd-loading))\z/.freeze
gem_commit = OpenmathStage.git_head(Dir.pwd)
table_sha = OpenmathStage.sha(File.binread(File.join(Dir.pwd, "data", "binding-table-1.yml")))
# The testsuite commit that carries the previous generation, named by the
# copied payloads' source.
prev_commit = Open3.capture2("git", "-C", root, "log", "--format=%H", "-1",
                             "--", "stages/openmath/generations/#{format('%06d', prev_number)}")
  .first.strip

# A row id and its revision ordinal: "x.cd-loading" is revision 1 and
# "x-r2.cd-loading" is revision 2. The base id (without the -rN) is the
# key the revisions of one row are compared on.
def split_row_id(id)
  match = REVISION.match(id)
  abort "unrecognized row id: #{id}" unless match

  ["#{match[1]}#{match[3]}", (match[2] || 1).to_i]
end

def revision_id(id, ordinal)
  id.sub(SUFFIX, "-r#{ordinal}.\\1")
end

# The latest answer of every row in the previous generation: the highest
# -rN revision of a base id when the generation carries revisions, and
# the group the row belongs to.
prev_latest = {}
prev_group_of = {}
Dir[File.join(prev_payloads, "*.yaml")].sort.each do |path|
  file_group = File.basename(path).delete_suffix(".yaml").sub(/-r\d+\z/, "")
  YAML.safe_load_file(path, aliases: false)["cases"].each do |row|
    base, ordinal = split_row_id(row["id"])
    prev_group_of[base] = file_group
    current = prev_latest[base]
    prev_latest[base] = [ordinal, row] if current.nil? || ordinal > current[0]
  end
end

payloads = []
FileUtils.mkdir_p(File.join(out, "payloads"))

def write_payload(out, payloads, name, group, boundary, description, cases)
  doc = OpenmathStage.payload(group, boundary, description, cases)
  text = "# Written by plurimath-testsuite scripts/supersede-openmath-stage.rb. " \
         "Do not edit.\n" + YAML.dump(doc)
  File.binwrite(File.join(out, "payloads", "#{name}.yaml"), text)
  payloads << { "path" => "payloads/#{name}.yaml", "bytes" => text.bytesize,
                "sha256" => OpenmathStage.sha(text),
                "producer" => "openmath",
                "source" => { "relation" => "generated", "file" => nil },
                "rows" => doc["cases"].map { |c| c["id"] } }
end

# Every previous payload (base payloads and the revisions they already
# carry) stays verbatim; the carried rows' sources name the previous
# generation's file.
Dir[File.join(prev_payloads, "*.yaml")].sort.each do |path|
  name = File.basename(path)
  FileUtils.cp(path, File.join(out, "payloads", name))
  payloads << { "path" => "payloads/#{name}", "bytes" => File.size(path),
                "sha256" => Digest::SHA256.file(path).hexdigest,
                "producer" => "openmath",
                "source" => { "relation" => "copy",
                              "file" => { "repository" => OpenmathStage::SUITE_URL,
                                          "commit" => prev_commit,
                                          "path" => "stages/openmath/generations/#{format('%06d', prev_number)}/payloads/#{name}",
                                          "sha256" => Digest::SHA256.file(path).hexdigest } },
                "rows" => YAML.safe_load_file(path, aliases: false)["cases"].map { |c| c["id"] } }
end

changed_groups = []
Dir[File.join(candidate_dir, "payloads", "*.yaml")].sort.each do |candidate|
  group = File.basename(candidate, ".yaml")
  current = YAML.safe_load_file(candidate, aliases: false)
  boundary = current["boundary"]
  covered = {}
  rows = []

  current["cases"].each do |case_row|
    base, = split_row_id(case_row["id"])
    covered[base] = true
    old = prev_latest[base]
    if old.nil?
      rows << case_row # a plainly new case
      next
    end
    ordinal, old_row = old
    next if old_row["expected"] == case_row["expected"] &&
      old_row["input"] == case_row["input"]

    rows << { "id" => revision_id(case_row["id"], ordinal + 1),
              "input" => case_row["input"], "options" => case_row["options"],
              "expected" => case_row["expected"] }
  end
  # Previous cases the regenerator's selection no longer covers: recompute
  # the current answer live (evaluation rows only — the other boundaries
  # regenerate over complete sets).
  if boundary == "evaluation"
    prev_latest.each do |base, (ordinal, old_row)|
      next if covered.key?(base) || prev_group_of[base] != group

      vars = JSON.parse(old_row.dig("options", "variables") || "{}")
      expected = OpenmathStage.evaluate_expected(old_row.dig("input", "str"), vars, nil)
      next if expected == old_row["expected"]

      rows << { "id" => revision_id(base, ordinal + 1), "input" => old_row["input"],
                "options" => old_row["options"], "expected" => expected }
    end
  end
  next if rows.empty?

  rows.sort_by! { |r| r["id"].b }
  ordinal = rows.map { |r| split_row_id(r["id"])[1] }.max
  changed_groups << group
  write_payload(out, payloads, "#{group}-r#{ordinal}", "#{group}-r#{ordinal}",
                boundary,
                "Generation #{number} supersessions of #{group}: the answers " \
                "the current openmath gem returns for the rows its behaviour " \
                "changed. -r#{ordinal} ids supersede the previous revision " \
                "(kept above); unrenamed ids are cases the wider selection adds.",
                rows)
end

abort "nothing changed; no supersession needed" if changed_groups.empty?

# --- provenance -------------------------------------------------------------

candidate_provenance = YAML.safe_load_file(File.join(candidate_dir, "provenance.yaml"), aliases: false)
doc = {
  "schema" => "plurimath-stage/provenance/1",
  "language" => "openmath",
  "generation" => number,
  "notes" => "Generation #{number}: supersession of generation #{prev_number} — #{reason}. " \
             "Generation #{prev_number}'s payloads stay byte for byte; the groups whose " \
             "answers changed (#{changed_groups.join(', ')}) gain revision siblings computed by " \
             "scripts/supersede-openmath-stage.rb from openmath #{gem_commit[0, 7]}, with the " \
             "regenerator's candidate produced by scripts/generate-openmath-stage.rb. The " \
             "inputs are generation #{prev_number}'s, recorded in its provenance.",
  "producers" => {
    "openmath" => {
      "kind" => "stage-gem",
      "repository" => OpenmathStage::GEM_URL,
      "commit" => gem_commit,
      "version" => Openmath::VERSION,
      "generator" => { "repository" => OpenmathStage::SUITE_URL, "commit" => gen_commit,
                       "path" => "scripts/supersede-openmath-stage.rb",
                       "sha256" => OpenmathStage.sha(File.binread(File.join(testsuite, "scripts", "supersede-openmath-stage.rb"))) },
      "inputs" => candidate_provenance.dig("producers", "openmath", "inputs"),
      "environment" => candidate_provenance.dig("producers", "openmath", "environment"),
      "semantic_boundary" => "model-roundtrip",
      "configuration" => { "entry_point" => "Openmath.parse", "versions" => %w[2 3],
                           "serializer" => "to_xml", "supersedes" => prev_number },
    },
  },
  "payloads" => payloads.sort_by { |p| p["path"].b },
}
File.binwrite(File.join(out, "provenance.yaml"),
              "# Generation #{number} of the openmath stage corpus. Immutable: never edit this\n" \
              "# directory; add a new generation instead. See docs/stage-corpus-contract.adoc.\n" +
              YAML.dump(doc))

# The ledger entry with the testsuite's snapshot digest formula.
names = Dir.children(out).flat_map do |entry|
  path = File.join(out, entry)
  File.directory?(path) ? Dir.glob(File.join(entry, "**", "*"), base: out) : [entry]
end.sort_by(&:b)
lines = names.map do |name|
  "#{Digest::SHA256.file(File.join(out, name)).hexdigest}  #{name}\n"
end
digest = "sha256:#{Digest::SHA256.hexdigest(lines.join.encode('UTF-8'))}"

ledger["entries"] << {
  "generation" => number,
  "path" => "stages/openmath/generations/#{format('%06d', number)}",
  "snapshot_digest" => digest,
  "payloads" => payloads.size,
  "rows" => payloads.sum { |p| p["rows"].size },
  "producer_kinds" => ["stage-gem"],
  "change" => "extend",
  "rationale" => "Generation #{number}: supersession of generation #{prev_number} — #{reason} — " \
                 "the changed groups (#{changed_groups.join(', ')}) gain revision rows at " \
                 "openmath #{gem_commit[0, 7]}; every other payload copies byte for byte.",
}
File.write(File.join(root, "generations", "openmath.yaml"), YAML.dump(ledger))
puts "generation #{format('%06d', number)}: #{payloads.size} payloads, " \
     "#{payloads.sum { |p| p['rows'].size }} rows, #{digest}"
