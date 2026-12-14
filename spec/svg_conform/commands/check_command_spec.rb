# frozen_string_literal: true

require "spec_helper"
require "tempfile"
require "tmpdir"

RSpec.describe SvgConform::Commands::Check do
  let(:valid_svg) do
    <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
        <rect x="10" y="10" width="50" height="50" fill="red"/>
      </svg>
    SVG
  end

  let(:invalid_svg) do
    <<~SVG
      <svg width="100" height="100">
        <rect x="10" y="10" width="50" height="50" fill="red"/>
      </svg>
    SVG
  end

  def run_batch(files, directory, fix: false)
    report_path = File.join(directory, "report.json")
    options = {
      profile: "svg_1_2_rfc",
      quiet: true,
      fix: fix,
      output_dir: directory,
      manifest: File.join(directory, "manifest.json"),
      report_format: "json",
      report_output: report_path,
    }
    command = described_class.new(files, options)
    expect { command.execute }.to output(/BATCH VALIDATION SUMMARY/).to_stdout
      .and raise_error(SystemExit)
    JSON.parse(File.read(report_path))
  end

  describe "#execute" do
    it "keeps initial coverage when malformed input raises during remediation" do
      Dir.mktmpdir do |directory|
        input_dir = File.join(directory, "inputs")
        Dir.mkdir(input_dir)
        valid_path = File.join(input_dir, "valid.svg")
        broken_path = File.join(input_dir, "broken.svg")
        File.write(valid_path, valid_svg)
        File.write(broken_path, "<svg><unclosed")
        files = [valid_path, broken_path]

        initial = run_batch(files, directory)
        expect(initial.fetch("files").last.fetch("status")).to eq("failed")
        expect(initial.fetch("files").last.fetch("errors_before")).to be > 0

        fixed = run_batch(files, directory, fix: true)
        broken = fixed.fetch("files").last
        expect(broken.fetch("status")).to eq("error")
        expect(broken.fetch("errors_before"))
          .to eq(initial.fetch("files").last.fetch("errors_before"))
        expect(fixed.fetch("coverage")).to eq(initial.fetch("coverage"))
      end
    end

    it "sums initial fixture coverage even with fixes and unreadable inputs" do
      fixtures = File.expand_path("../../fixtures", __dir__)
      files = [
        File.join(fixtures, "diagnostics/external-reference-info.svg"),
        File.join(fixtures, "viewbox_required/inputs/missing_viewbox.svg"),
      ]
      first, second = files.map do |path|
        SvgConform::Validator.new.validate_file(path).coverage.counts
      end
      counts = first.merge(second) do |_name, left, right|
        left.merge(right) { |_counter, sum, count| sum + count }
      end
      expected = { "unit" => "element", "counts" => counts }

      Dir.mktmpdir do |directory|
        expect(run_batch(files, directory).fetch("coverage")).to eq(expected)
        fixed = run_batch(files, directory, fix: true)
        expect(fixed.fetch("remediated")).to eq(1)
        expect(fixed.fetch("coverage")).to eq(expected)

        unreadable = File.join(directory, "unreadable.svg")
        Dir.mkdir(unreadable)
        errored = run_batch([*files, unreadable], directory)
        expect(errored.fetch("files").last.fetch("status")).to eq("error")
        expect(errored.fetch("coverage")).to eq(expected)
      end
    end

    it "validates a file and returns status" do
      tempfile = Tempfile.new(["test", ".svg"])
      tempfile.write(valid_svg)
      tempfile.close

      options = { profile: "svg_1_2_rfc", format: "table" }
      command = described_class.new(tempfile.path, options)

      expect { command.execute }.to output(/profile svg_1_2_rfc\nVALID|profile svg_1_2_rfc\nINVALID/).to_stdout
        .and raise_error(SystemExit)

      tempfile.unlink
    end

    it "reports errors for invalid files" do
      tempfile = Tempfile.new(["test", ".svg"])
      tempfile.write(invalid_svg)
      tempfile.close

      options = { profile: "svg_1_2_rfc", format: "table" }
      command = described_class.new(tempfile.path, options)

      expect { command.execute }.to output(/INVALID: .*\n\nerror  /).to_stdout
        .and raise_error(SystemExit)

      tempfile.unlink
    end

    it "supports YAML output format" do
      tempfile = Tempfile.new(["test", ".svg"])
      tempfile.write(valid_svg)
      tempfile.close

      options = { profile: "svg_1_2_rfc", format: "yaml" }
      command = described_class.new(tempfile.path, options)

      expect { command.execute }.to output(/---/).to_stdout
        .and raise_error(SystemExit)

      tempfile.unlink
    end

    it "supports JSON output format" do
      tempfile = Tempfile.new(["test", ".svg"])
      tempfile.write(valid_svg)
      tempfile.close

      options = { profile: "svg_1_2_rfc", format: "json" }
      command = described_class.new(tempfile.path, options)

      expect { command.execute }.to output(/\{/).to_stdout
        .and raise_error(SystemExit)

      tempfile.unlink
    end

    it "renders JSON from the canonical report, keeping the info diagnostic" do
      fixture = File.expand_path("../../fixtures/diagnostics/external-reference-info.svg",
                                 __dir__)
      options = { profile: "svg_1_2_rfc", format: "json" }
      command = described_class.new(fixture, options)

      expect { command.execute }
        .to output(/"infos": 1.*"requirement_id": "link_validation".*"severity": "info"|"severity": "info".*"requirement_id": "link_validation"/m)
        .to_stdout.and raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
    end

    it "renders the info diagnostic in the human (table) format" do
      fixture = File.expand_path("../../fixtures/diagnostics/external-reference-info.svg",
                                 __dir__)
      command = described_class.new(fixture, { profile: "svg_1_2_rfc", format: "table" })

      expect { command.execute }.to output(/info  link_validation/).to_stdout
        .and raise_error(SystemExit)
    end

    it "handles missing files gracefully" do
      options = { profile: "svg_1_2_rfc", format: "table" }
      command = described_class.new("nonexistent.svg", options)

      expect do
        command.execute
      end.to raise_error(SvgConform::Commands::Check::FileNotFoundError,
                         /nonexistent.svg/)
    end
  end
end
