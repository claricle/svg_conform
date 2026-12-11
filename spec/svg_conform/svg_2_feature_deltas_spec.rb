# frozen_string_literal: true

require "spec_helper"

RSpec.describe "SVG 2 feature deltas" do # rubocop:disable RSpec/DescribeClass
  inventory_path = File.expand_path("../../data/svg_2/feature_deltas.yml", __dir__)
  deltas = SvgConform::YamlIO.safe_load_file(inventory_path).fetch("deltas")
  let(:profile_names) do
    Dir.glob(File.join(SvgConform::Profile::PROFILES_DIR, "*.yml"))
      .map { |path| File.basename(path, ".yml") }
  end

  deltas.each do |id, delta|
    it "lists every shipped profile for #{id}" do
      expect(delta.fetch("profiles").keys).to match_array(profile_names)
    end
  end

  context "with markup deltas" do
    def validate_sample(xml, profile)
      SvgConform::SaxDocument.from_content(xml)
        .validate_with_profile(profile).errors
    end

    deltas.each do |id, delta|
      next unless delta.fetch("category") == "markup"

      delta.fetch("profiles").each do |name, coverage|
        next if coverage == "not_covered"

        context "with #{id} in #{name}" do
          let(:profile) { SvgConform::Profiles.get(name) }

          coverage.fetch("checks").each do |check|
            it "rejects #{check.fetch('example')} under #{check.fetch('requirement_id')}" do
              requirement_id = check.fetch("requirement_id")
              diagnostic_id = check.fetch("diagnostic_id", requirement_id)
              requirement = profile.requirements.find { |entry| entry.id == requirement_id }
              expect(requirement).not_to be_nil
              if diagnostic_id != requirement_id
                expect(requirement.categories.map(&:id)).to include(diagnostic_id)
              end

              xml = delta.fetch("examples").fetch(check.fetch("example"))
              issues = validate_sample(xml, profile)
              expect(issues.map { |issue| [issue.requirement_id, issue.message] })
                .to include([diagnostic_id, a_string_including(check.fetch("message"))])
            end
          end

          coverage.fetch("accepted_examples", []).each do |example_name|
            it "accepts #{example_name}" do
              xml = delta.fetch("examples").fetch(example_name)
              expect(validate_sample(xml, profile)).to be_empty
            end
          end
        end
      end
    end
  end
end
