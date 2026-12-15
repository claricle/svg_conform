# frozen_string_literal: true

require "spec_helper"

RSpec.describe SvgConform::Document do # rubocop:disable RSpec/SpecFilePathFormat
  let(:seed) { Integer(ENV.fetch("FUZZ_SEED", "16129"), 10) }
  let(:iterations) do
    count = Integer(ENV.fetch("FUZZ_ITERATIONS", "16"), 10)
    raise ArgumentError, "FUZZ_ITERATIONS must be positive" unless count.positive?

    count
  end

  def parse(content, parser)
    document = parser.from_content(content)
    return document if parser == described_class

    document.validate_with_profile(SvgConform::Profile.new(name: "fuzz", requirements: []))
  end

  def expect_parse_rejection(content, parser)
    if parser == described_class
      expect { parse(content, parser) }.to raise_error(SvgConform::ParseError)
    else
      result = parse(content, parser)
      expect(result).to be_a(SvgConform::ValidationResult)
      expect(result.errors).to include(
        an_object_having_attributes(
          requirement_id: "parse_error", severity: :error,
        ),
      )
      expect(result.errors).to all(be_a(SvgConform::Errors::ValidationIssue))
    end
  end

  context "when the resource worker fails" do
    it "reports fatal Ruby errors with reproduction context" do
      expect do
        SvgFuzz::Worker.run("seed=123") { raise SystemStackError, "test failure" }
      end.to raise_error(SvgFuzz::WorkerError, /seed=123: SystemStackError: test failure/)
    end

    it "reports an abnormal process exit" do
      expect do
        SvgFuzz::Worker.run("abnormal exit") { exit! 7 }
      end.to raise_error(SvgFuzz::WorkerError, /abnormal exit: worker .*exit 7/)
    end

    it "enforces the resident memory budget" do
      stub_const("SvgFuzz::Worker::MEMORY_LIMIT", 1)

      expect do
        SvgFuzz::Worker.run("memory limit") { nil }
      end.to raise_error(SvgFuzz::WorkerError, /memory limit: peak RSS .* exceeds 1 bytes/)
    end

    it "kills and reaps a worker exceeding the wall-clock budget" do
      stub_const("SvgFuzz::Worker::TIME_LIMIT", 0.1)

      expect do
        SvgFuzz::Worker.run("time limit") { sleep 10 }
      end.to raise_error(SvgFuzz::WorkerError, /time limit: worker exceeded 0.1 seconds/)
    end
  end

  [described_class, SvgConform::SaxDocument].each do |parser|
    context "with #{parser}" do
      it "parses an unmodified fixture under the resource budget" do
        SvgFuzz::Worker.run("#{parser} control") do
          result = parse(File.read(SvgFuzz::FIXTURES.first), parser)
          if parser == described_class
            expect(result.root.name).to eq("svg")
          else
            expect(result.errors).to be_empty
          end
        end
      end

      it "handles seeded mutations with only SvgConform errors" do
        SvgFuzz::Generator.new(seed: seed).each(iterations) do |sample|
          context = "FUZZ_SEED=#{seed} FUZZ_ITERATIONS=#{iterations} parser=#{parser} " \
                    "fixture=#{sample.fixture} mutation=#{sample.mutation} case=#{sample.index}"

          SvgFuzz::Worker.run(context) do
            begin
              result = parse(sample.content, parser)
            rescue SvgConform::Error
              next
            end
            if parser == described_class
              expect(result.root).not_to be_nil
            else
              expect(result).to be_a(SvgConform::ValidationResult)
              expect(result.errors).to all(be_a(SvgConform::Errors::ValidationIssue))
            end
          end
        end
      end

      it "rejects 100,000 nested elements with a typed error and bounded memory" do
        SvgFuzz::Worker.run("#{parser} depth=100000") do
          content = "<svg>#{'<g>' * 100_000}#{'</g>' * 100_000}</svg>"
          expect_parse_rejection(content, parser)
        end
      end
    end
  end
end
