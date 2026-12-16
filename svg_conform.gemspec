# frozen_string_literal: true

require_relative "lib/svg_conform/version"

all_files_in_git = Dir.chdir(File.expand_path(__dir__)) do
  `git ls-files -z`.split("\x0")
end

Gem::Specification.new do |spec|
  spec.name = "svg_conform"
  spec.version = SvgConform::VERSION
  spec.authors = ["Ribose"]
  spec.email = ["open.source@ribose.com"]

  spec.summary = "SVG profile conformance checker for Ruby."
  spec.description = <<~HEREDOC
    SvgConform validates SVG documents against configurable profiles and
    remediates profile violations where a fix is possible. Profiles are
    consumer policy: requirements, remediations and configuration are
    declared in YAML, so a consumer can author its own profile instead of
    editing code. Validation streams through a SAX parser, so memory use
    does not scale with document size; remediation runs on a DOM. Ships a
    Thor CLI (svg_conform check / profiles / svgcheck) and a reference
    manifest of IDs and references for consumer-level checks. Diagnostic
    rendering rides the lens_core gem.
  HEREDOC
  spec.homepage = "https://github.com/claricle/svg_conform"
  spec.license = "BSD-3-Clause"
  spec.required_ruby_version = Gem::Requirement.new(">= 3.1.0")

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "#{spec.homepage}/issues"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = all_files_in_git
    .reject { |f| f.match(%r{\A(?:test|features|bin|\.)/}) }

  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]

  # The diagnostics adapter and the CLI's json/yaml output paths are built
  # on lens_core (svg_conform.rb guards the require, but the guard's
  # rescue LoadError misses Bundler::GemNotFound — undeclared, the CLI
  # crashed on strict bundler deployments, claricle/svg_conform#130).
  # lens_core 0.1.0 is published, so the 0.2.5-era optionality is obsolete.
  spec.add_dependency "lens_core", "~> 0.1"
  spec.add_dependency "leptris", "~> 1.9"
  spec.add_dependency "lutaml", "~> 0.12.0"
  spec.add_dependency "moxml", "~> 0.6.55"
  spec.add_dependency "rainbow"
  spec.add_dependency "table_tennis"
  spec.add_dependency "thor"
  spec.add_dependency "yeptris", "~> 0.6.36"
end
