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

  it "raises a parse error for a NUL byte in the fix: true DOM path" do
    svg = %(<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10">) \
          "<text>a\0b</text></svg>"

    expect { validator.validate(svg, profile: :base, fix: true) }
      .to raise_error(SvgConform::ParseError, /NUL byte/)
  end

  %i[svg_1_1_full_static svg_2_secure_static].each do |profile|
    it "raises a parse error for invalid UTF-8 in the #{profile} DOM path" do
      sample = SvgFuzz::Generator.new(seed: 2).each(111).to_a.last

      expect { validator.validate(sample.content, profile: profile, fix: true) }
        .to raise_error(SvgConform::ParseError, /invalid UTF-8/)
    end
  end

  [false, true].each do |fix|
    context "with fix: #{fix}" do
      def validate_reference(value, fix:, attribute: "style")
        # Missing viewBox forces DOM validation when fix is enabled.
        svg = <<~SVG
          <svg xmlns="http://www.w3.org/2000/svg">
            <defs><linearGradient id="present"/></defs><rect #{attribute}="#{value}"/>
          </svg>
        SVG
        result = validator.validate(svg, profile: :lucid_fix, fix: fix)
        expect(result.document).to be_a(SvgConform::Document) if fix
        expect(result.document).to be_nil unless fix

        result.errors.select { |error| error.requirement_id == "invalid_id_references" }.map(&:message)
      end

      it "reports a missing style reference" do
        expect(validate_reference(" fill : url(#missing) ", fix: fix))
          .to eq(["style property fill references non-existent ID: missing"])
      end

      it "accepts a present style reference" do
        expect(validate_reference("fill:url(#present)", fix: fix)).to be_empty
      end

      it "ignores malformed style declarations" do
        expect(validate_reference(";;:;fill", fix: fix)).to be_empty
      end

      it "reports a missing fill attribute reference" do
        expect(validate_reference("url(#missing)", attribute: "fill", fix: fix))
          .to eq(["fill references non-existent ID: missing"])
      end

      it "accepts a present fill attribute reference" do
        expect(validate_reference("url(#present)", attribute: "fill", fix: fix)).to be_empty
      end
    end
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
