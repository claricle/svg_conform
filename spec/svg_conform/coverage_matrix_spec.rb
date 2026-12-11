# frozen_string_literal: true

require "spec_helper"
require "open3"
require "rbconfig"

RSpec.describe SvgConform::CoverageMatrix do
  it "autoloads coverage only when a profile requests its matrix" do
    script = <<~RUBY
      require "svg_conform"
      p SvgConform.autoload?(:CoverageMatrix)
      p SvgConform::Profile.new.coverage_matrix
      p SvgConform.autoload?(:CoverageMatrix)
    RUBY
    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby, "-I", File.expand_path("../../lib", __dir__), "-e", script
    )

    expect(status.success?).to be(true), stderr
    expected = ['"svg_conform/coverage_matrix"', "{}", "nil"]
    expect(stdout.lines.map(&:chomp)).to eq(expected)
  end

  describe "#coverage_matrix" do
    Dir.glob(File.join(SvgConform::Profile::PROFILES_DIR, "*.yml")).each do |path|
      it "lists the requirements in order for #{File.basename(path, '.yml')}" do
        profile = SvgConform::Profile.load_from_file(path)
        expect(profile.coverage_matrix.keys).to eq(profile.requirements.map(&:id))
      end
    end

    it "reports all secure-static processing categories and patterns together" do
      profile = SvgConform::Profiles.get(:svg_2_secure_static)
      entry = profile.coverage_matrix.fetch("svg2.secure_static.processing")

      expect(entry).to match(
        type: "ProcessingFeaturesRequirement",
        coverage: a_hash_including(
          elements: a_collection_including("script", "animate", "cursor"),
          attributes: a_collection_including("onload", "begin", "onclick"),
          attribute_patterns: ['\Aanimation(-.+)?\z', '\Atransition(-.+)?\z',
                               '\Aon.+\z'],
        ),
      )
    end

    it "reports document scope for a requirement without a coverage override" do
      profile = SvgConform::Profiles.get(:base)

      expect(profile.coverage_matrix.fetch("viewbox_required")).to eq(
        type: "ViewboxRequiredRequirement",
        coverage: { elements: [], attributes: [], attribute_patterns: [],
                    scope: "document" },
      )
    end

    it "keeps namespace allowlist patterns in configuration order" do
      profile = SvgConform::Profiles.get(:base)
      coverage = profile.coverage_matrix.fetch("namespace_attributes").fetch(:coverage)

      expect(coverage).to eq(
        elements: [], attributes: [], scope: "namespace-allowlist",
        attribute_patterns: [
          "{http://www.w3.org/2000/svg}*", "{http://www.w3.org/1999/xlink}*",
          "{http://www.w3.org/XML/1998/namespace}*", "{}*"
        ]
      )
    end

    it "keeps namespace denylist entries as configured" do
      profile = SvgConform::Profiles.get(:lucid_fix)
      entry = profile.coverage_matrix.fetch("namespace_attributes_requirement")

      expect(entry.fetch(:coverage)).to include(
        scope: "namespace-denylist", attribute_patterns: ["{lucid}*"],
      )
    end

    context "with the RFC profile" do
      let(:profile) { SvgConform::Profiles.get(:svg_1_2_rfc) }

      it "omits namespace exemptions from covered elements" do
        coverage = profile.coverage_matrix.fetch("namespace_attributes").fetch(:coverage)
        expect(coverage.fetch(:elements)).not_to include("RDF")
      end

      it "lists CSS allowlist properties in order as patterns of the style attribute" do
        coverage = profile.coverage_matrix.fetch("style").fetch(:coverage)
        patterns = profile.get_requirement("style").allowed_properties.map do |property|
          "style:#{property}"
        end

        expect(coverage).to match(
          scope: "style-allowlist", elements: [], attributes: ["style"],
          attribute_patterns: patterns
        )
        expect(patterns).to include("style:font-family", "style:fill")
      end

      it "lists the configured allowed and forbidden SVG names" do
        matrix = profile.coverage_matrix

        expect(matrix.fetch("allowed_elements").fetch(:coverage)).to match(
          a_hash_including(elements: a_collection_including("rect"),
                           attributes: a_collection_including("viewBox")),
        )
        expect(matrix.fetch("forbidden_content").fetch(:coverage)).to match(
          a_hash_including(elements: a_collection_including("script"),
                           attributes: a_collection_including("onclick")),
        )
      end
    end
  end
end
