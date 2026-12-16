# frozen_string_literal: true

require 'rake/testtask'

Rake::TestTask.new(:test) do |t|
  t.libs << 'lib' << 'test'
  t.pattern = 'test/**/test_*.rb'
  t.verbose = true
end

task default: :test

# Only the secrets tests, for the CI jobs that run where X-Wing works (the
# `xwing` jobs in test.yaml and release.yml, with QUONFIG_REQUIRE_XWING=1).
# The full suite runs on the ubuntu jobs; the X-Wing jobs run this subset so
# wall-clock timing tests on a slow macOS runner cannot fail them. test_qf2.rb
# holds the X-Wing vectors and flunks rather than skips when X-Wing is missing.
Rake::TestTask.new('test:xwing') do |t|
  t.libs << 'lib' << 'test'
  t.test_files = FileList[
    'test/test_qf1.rb',
    'test/test_qf2.rb',
    'test/test_secrets.rb',
    'test/integration/test_secrets_qf2.rb'
  ]
  t.verbose = true
end

# Canonical SDK benchmark (integration-test-data bench/, qfg-hcu43.4). A tool a
# person runs, never a CI gate. See bench/run.rb.
desc 'Run the integration-test-data bench/ scenarios; JSON lines to stdout (OUT=file to write a file)'
task :bench do
  args = ['bench/run.rb']
  args += ['--out', ENV['OUT']] if ENV['OUT']
  args << '--quick' if ENV['QUICK']
  ruby '-Ilib', *args
end

desc 'Code coverage detail'
task :simplecov do
  ENV['COVERAGE'] = 'true'
  Rake::Task['test'].execute
end

# Invoked by .github/workflows/release.yml via rubygems/release-gem@v1.
# The workflow has already built the gem at pkg/quonfig-X.Y.Z.gem and run
# smoke_check.sh; we just push it. If the file isn't on disk (running
# locally), build + smoke-check first.
desc 'Push the built gem to RubyGems (used by CI release workflow)'
task :release do
  require_relative 'lib/quonfig/version'
  gem_file = "pkg/quonfig-#{Quonfig::VERSION}.gem"
  unless File.exist?(gem_file)
    sh 'mkdir -p pkg'
    sh "gem build quonfig.gemspec --output #{gem_file}"
    sh "scripts/smoke_check.sh #{gem_file}"
  end
  sh "gem push #{gem_file}"
end
