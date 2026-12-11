# frozen_string_literal: true

require "spec_helper"
require "timeout"

# Keep the fuzz entry point separate from the validator's ordinary unit specs.
RSpec.describe SvgConform::Validator, "#validate" do # rubocop:disable RSpec/SpecFilePathFormat
  let(:seed) { Integer(ENV.fetch("FUZZ_SEED", "16129"), 10) }
  let(:iterations) do
    count = Integer(ENV.fetch("FUZZ_ITERATIONS", "16"), 10)
    raise ArgumentError, "FUZZ_ITERATIONS must be positive" unless count.positive?

    count
  end

  # Enumerate disk, not available_profiles (which may return a partial cache).
  profiles = Dir[File.join(SvgConform::Profile::PROFILES_DIR, "*.yml")]
    .map { |path| File.basename(path, ".yml").to_sym }

  it "reproduces the same mutations from the same seed" do
    first = SvgFuzz::Generator.new(seed: seed).each(16).to_a
    second = SvgFuzz::Generator.new(seed: seed).each(16).to_a

    expect(first).to eq(second)
    expect(first.map(&:mutation).uniq).to eq(SvgFuzz::MUTATIONS)
  end

  profiles.each do |profile|
    it "validates and renders mutations for #{profile}" do
      validator = described_class.new
      fixture = SvgFuzz::FIXTURES.first
      control = SvgFuzz::Case.new(content: File.read(fixture), fixture: fixture,
                                  mutation: :unmodified, index: "control")
      mutations = SvgFuzz::Generator.new(seed: seed).each(iterations)

      # Every profile must render a control, even if all mutations are rejected.
      [control].chain(mutations).each do |sample|
        context = "FUZZ_SEED=#{seed} FUZZ_ITERATIONS=#{iterations} " \
                  "profile=#{profile} mutation=#{sample.mutation} " \
                  "fixture=#{File.basename(sample.fixture)} case=#{sample.index}"

        begin
          # The default Timeout exception cannot be swallowed by the parser's
          # StandardError rescue. Include JSON rendering in the time budget.
          Timeout.timeout(5) do
            result = begin
              validator.validate(sample.content, profile: profile)
            rescue SvgConform::ParseError, SvgConform::ValidationError
              raise if sample.equal?(control)

              next
            end
            expect(result).to be_a(SvgConform::ValidationResult), context
            json = LensCore::Renderers::Json.render(result.to_lens_core_report)
            expect(JSON.parse(json)).to be_a(Hash), context
          end
        # Annotate and re-raise even fatal errors; never swallow a crash.
        rescue Exception => e # rubocop:disable Lint/RescueException
          raise e.exception("#{context}: #{e.message}")
        end
      end
    end
  end
end
