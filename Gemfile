# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in xmi.gemspec
gemspec

gem "benchmark"
gem "benchmark-ips"
gem "canon"
# lutaml serializes documents that carry prolog comments through nokogiri
# (the leptris engine cannot emit them); the specs exercise that path.
# Specs only: end users serializing such documents need nokogiri themselves
# until lutaml/moxml declare it.
gem "nokogiri"
gem "rake"
gem "rspec"
gem "rubocop"
gem "rubocop-performance"
gem "rubocop-rake"
gem "rubocop-rspec"
gem "toml-rb"
