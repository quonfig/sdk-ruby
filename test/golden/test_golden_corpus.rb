# frozen_string_literal: true

require 'tmpdir'
require 'test_helper'
require_relative 'golden_corpus'

# Golden corpus replay (qfg-hcu43.4): integration-test-data
# corpus/golden-v1, 20,000 cases x 8 reads, through the public client with
# telemetry at default settings. See test/golden/golden_corpus.rb.
#
# The assertion is that this SDK's canonical output stream hashes to
# OWN_PIN, produced on unmodified sdk-ruby (main 6e1dfb6, 2.3.0) before any
# performance change. A change that alters any output of any read fails here.
# If a change is meant to alter behaviour, regenerate the pin deliberately and
# say so in the PR.
#
# Differences from the corpus's expected outputs (sdk-go's answers) are
# written to a report and never fail this test; they are triaged on bead
# qfg-gqdob, not here.
#
# Env:
#   QUONFIG_GOLDEN_DUMP=path    write the full canonical stream to +path+
#   QUONFIG_GOLDEN_REPORT=path  where the reference-difference report goes
#                               (default: <tmpdir>/sdk-ruby-golden-v1-report.txt)
# Both are read before the replay clears QUONFIG_* from the process.
class TestGoldenCorpus < Minitest::Test
  OWN_PIN = '24b654dd3b25d62c274017275ebe56625f624500b507af6e29bb83fbe99a7cda'

  def test_golden_v1_replay_matches_own_pin
    dump_path = ENV.fetch('QUONFIG_GOLDEN_DUMP', nil)
    report_path = ENV.fetch('QUONFIG_GOLDEN_REPORT', File.join(Dir.tmpdir, 'sdk-ruby-golden-v1-report.txt'))

    result = GoldenCorpus.replay

    File.write(dump_path, GoldenCorpus.stream_text(result.lines)) if dump_path
    File.write(report_path, GoldenCorpus.report_text(result))
    hash = GoldenCorpus.sha256(result.lines)
    $stdout.puts "\n[golden-v1] #{result.cases} cases, #{result.reads} reads, sha256 #{hash}; " \
                 "#{result.diffs.size} reads differ from the reference (report: #{report_path})"

    assert_equal 20_000, result.cases, 'every corpus case replayed'
    assert_operator result.posts, :>=, 1, 'the telemetry sink received no POST: the replay did not run with telemetry on'
    assert_equal OWN_PIN, hash, 'sdk-ruby golden-v1 output stream changed (set QUONFIG_GOLDEN_DUMP to diff it)'
  ensure
    # Warnings the SDK logs on the corpus's failing reads are per-SDK and not
    # part of the canonical output.
    $logs = nil
  end
end
