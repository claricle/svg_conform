# frozen_string_literal: true

require "spec_helper"
require "timeout"

RSpec.describe SvgConform::Validator, "#validate" do # rubocop:disable RSpec/SpecFilePathFormat
  let(:validator) { described_class.new }
  let(:seed) { Integer(ENV.fetch("FUZZ_SEED", "16129"), 10) }
  let(:iterations) do
    count = Integer(ENV.fetch("FUZZ_ITERATIONS", "16"), 10)
    raise ArgumentError, "FUZZ_ITERATIONS must be positive" unless count.positive?

    count
  end

  def nested_svg(depth, viewbox: true)
    dimensions = viewbox ? 'viewBox="0 0 10 10"' : 'width="10" height="10"'
    %(<svg xmlns="http://www.w3.org/2000/svg" #{dimensions}>) \
      "#{'<g>' * depth}#{'</g>' * depth}</svg>"
  end

  def expect_safe_validation(content, context, **options)
    Timeout.timeout(5) do
      result = validator.validate(content, **options)
      expect(result).to be_a(SvgConform::ValidationResult), context
    rescue SvgConform::ParseError, SvgConform::ValidationError
      # These are the documented input-rejection outcomes accepted by c4.
      nil
    end
  rescue Exception => e # rubocop:disable Lint/RescueException
    # Add reproduction details without hiding stack overflows or timeouts.
    raise e.exception("#{context}: #{e.message}")
  end

  [1_000, 10_000, 100_000].each do |depth|
    it "returns a SAX result for #{depth} nested groups without loading a DOM" do
      expect(SvgConform::Document).not_to receive(:from_content)

      Timeout.timeout(5) do
        result = validator.validate(nested_svg(depth), profile: :base)

        # A parser depth-limit diagnostic is an acceptable validation result.
        expect(result).to be_a(SvgConform::ValidationResult)
      end
    end

    it "handles #{depth} nested groups with fix: true" do
      expect_safe_validation(nested_svg(depth, viewbox: false), "depth=#{depth} fix=true",
                             profile: :base, fix: true)
    end
  end

  it "enters DOM validation for a shallow document needing remediation" do
    Timeout.timeout(5) do
      result = validator.validate(nested_svg(16, viewbox: false),
                                  profile: :base, fix: true)

      expect(result).to be_a(SvgConform::ValidationResult)
      expect(result.document).to be_a(SvgConform::Document)
    end
  end

  it "handles style ID references through the lucid_fix DOM path" do
    svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">' \
          '<rect style="fill:url(#missing)"/></svg>'

    expect_safe_validation(svg, "profile=lucid_fix style ID reference fix=true",
                           profile: :lucid_fix, fix: true)
  end

  # Use the same corpus, mutations, seed and iteration controls as c4.
  profiles = Dir[File.join(SvgConform::Profile::PROFILES_DIR, "*.yml")]
    .map { |path| File.basename(path, ".yml").to_sym }

  profiles.each do |profile|
    it "handles seeded mutations with fix: true for #{profile}" do
      SvgFuzz::Generator.new(seed: seed).each(iterations) do |sample|
        context = "FUZZ_SEED=#{seed} FUZZ_ITERATIONS=#{iterations} " \
                  "profile=#{profile} mutation=#{sample.mutation} " \
                  "fixture=#{File.basename(sample.fixture)} case=#{sample.index} fix=true"

        expect_safe_validation(sample.content, context, profile: profile, fix: true)
      end
    end
  end
end
