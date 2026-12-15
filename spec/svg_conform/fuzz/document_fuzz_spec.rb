# frozen_string_literal: true

require "spec_helper"
require "tempfile"

RSpec.describe SvgConform::Document do # rubocop:disable RSpec/SpecFilePathFormat
  let(:seed) { Integer(ENV.fetch("FUZZ_SEED", "16129"), 10) }
  let(:opener_counts) { [4_000, 32_000] }
  let(:reference_profile) do
    requirement = SvgConform::Requirements::ExternalReferencesRequirement.new(id: "external")
    SvgConform::Profile.new(name: "references", requirements: [requirement])
  end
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

  ['<!ENTITY a "', "<!--", "<?"].each do |opener|
    it "bounds SVG 1.1 validation with repeated unclosed #{opener.inspect} openers" do
      SvgFuzz::Worker.run("SVG 1.1 repeated #{opener.inspect}") do
        validator = SvgConform::Validator.new
        small, large = opener_counts.map do |count|
          xml = <<~SVG
            <!DOCTYPE svg [<!ENTITY ok "v">#{opener * count}]>
            <svg version="1.1" xmlns="http://www.w3.org/2000/svg"><title>&ok;</title></svg>
          SVG
          start = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
          result = validator.validate(xml, profile: :svg_1_1_full_static)
          elapsed = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - start
          expect(result.errors.map(&:requirement_id)).to include("parse_error")
          elapsed
        end

        expect(large).to be <= (16 * small) + 0.1
      end
    end
  end

  it "maps a simulated parser limit error to malformed SVG 1.1 XML" do
    allow(Moxml).to receive(:parse).and_raise(Moxml::ParseError.new("entity amplification limit"))
    result = SvgConform::Validation::Svg11DocumentConformance.new.validate("<svg/>")

    expect(result.issues.map(&:kind)).to eq([:malformed_xml])
    expect(result.transformed).to be_nil
  end

  {
    "<title>&label;</title>" => "<title>example</title>",
    '<g id="&label;"/>' => 'id="example"',
  }.each do |body, expanded|
    it "preserves the internal entity in #{body} during SVG 1.1 validation" do
      SvgFuzz::Worker.run("SVG 1.1 #{body}") do
        xml = <<~SVG
          <!DOCTYPE svg [<!ENTITY label "example">]>
          <svg xmlns="http://www.w3.org/2000/svg">#{body}</svg>
        SVG
        result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

        expect(result.issues).to be_empty
        expect(result.transformed).to include(expanded)
      end
    end
  end

  it "stops mutually recursive internal entities in SVG 1.1 without expanding them" do
    SvgFuzz::Worker.run("SVG 1.1 recursive entities") do
      xml = <<~SVG
        <!DOCTYPE svg [<!ENTITY a "&b;"><!ENTITY b "&a;">]>
        <svg xmlns="http://www.w3.org/2000/svg"><title>&a;</title></svg>
      SVG
      result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

      # Either outcome is bounded: libxml2 reports WFC "No Recursion" as
      # malformed; Leptris 1.9.470 stops and keeps the reference unexpanded.
      if result.issues.empty?
        expect(result.transformed).to include("<title>&amp;a;</title>")
        expect(result.transformed.bytesize).to be < 4096
      else
        expect(result.issues.map(&:kind)).to eq([:malformed_xml])
        expect(result.transformed).to be_nil
      end
    end
  end

  it "validates internal entity markup as an SVG 1.1 element" do
    xml = <<~SVG
      <!DOCTYPE svg [<!ENTITY a "<g id='q'/>">]>
      <svg xmlns="http://www.w3.org/2000/svg">&a;</svg>
    SVG
    result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

    pending("Leptris parses entity replacement markup as character data, not as content " \
            "(XML 1.0 4.4.2 'Included'); main's Moxml path leaves &a; unexpanded too. " \
            "Follow-up: Leptris: parse markup in internal entity replacement text as content")
    expect(result.transformed).to include('<g id="q"/>')
    expect(result.issues).to be_empty
  end

  it "does not report a grammar error for a valid document whose entity holds markup" do
    xml = <<~SVG
      <!DOCTYPE svg [<!ENTITY a "<desc>d</desc>">]>
      <svg version="1.1" xmlns="http://www.w3.org/2000/svg">&a;<rect width="1" height="1"/></svg>
    SVG
    result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

    expect(result.issues).to be_empty
    expect(result.transformed).not_to include("&lt;desc&gt;")
  end

  {
    "<title>&copy;</title>" => "<title>© 2026</title>",
    "<title>&nbsp;</title>" => "<title>a b</title>",
    '<g class="&copy;"/>' => %(class="© 2026"),
  }.each do |body, expanded|
    it "resolves character references in the entity literal for #{body}" do
      xml = <<~SVG
        <!DOCTYPE svg [<!ENTITY copy "&#169; 2026"><!ENTITY nbsp "a&#xA0;b">]>
        <svg xmlns="http://www.w3.org/2000/svg">#{body}</svg>
      SVG
      result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

      expect(result.issues).to be_empty
      expect(result.transformed).to include(expanded)
    end
  end

  {
    "Tom &#38;#38; Jerry" => "<title>Tom &amp; Jerry</title>",
    "it's &#34;x&#34;" => %(<title>it's "x"</title>),
    "a &#38;#60; b" => "<title>a &lt; b</title>",
    "&#38;amp; and &#38;lt;" => "<title>&amp; and &lt;</title>",
  }.each do |value, expanded|
    it "keeps the declared value #{value.inspect} in the SVG 1.1 copy" do
      xml = <<~SVG
        <!DOCTYPE svg [<!ENTITY a "#{value}">]>
        <svg version="1.1" xmlns="http://www.w3.org/2000/svg"><title>&a;</title></svg>
      SVG
      result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

      expect(result.issues).to be_empty
      expect(result.transformed).to include(expanded)
    end
  end

  ["&#0;", "&#38;#xD800;"].each do |value|
    it "reports the illegal character reference #{value} as malformed SVG 1.1 XML" do
      xml = <<~SVG
        <!DOCTYPE svg [<!ENTITY a "x#{value}">]>
        <svg xmlns="http://www.w3.org/2000/svg"><title>&a;</title></svg>
      SVG
      result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

      expect(result.issues.map(&:kind)).to eq([:malformed_xml])
      expect(result.transformed).to be_nil
    end
  end

  it "resolves a quote character reference in an attribute entity" do
    xml = <<~SVG
      <!DOCTYPE svg [<!ENTITY q "&#34;x&#34;">]>
      <svg xmlns="http://www.w3.org/2000/svg"><g class="&q;"/></svg>
    SVG
    result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

    expect(result.issues).to be_empty
    expect(result.transformed).to include('class="&quot;x&quot;"')
  end

  { "billion laughs" => SvgFuzz.billion_laughs,
    "quadratic blowup" => SvgFuzz.quadratic_blowup }.each do |name, (declarations, references)|
    it "reports the #{name} expansion limit as malformed SVG 1.1 XML" do
      SvgFuzz::Worker.run("SVG 1.1 #{name}") do
        xml = <<~SVG
          <!DOCTYPE svg [#{declarations}]>
          <svg xmlns="http://www.w3.org/2000/svg"><title>#{references}</title></svg>
        SVG
        result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

        expect(result.issues.map(&:kind)).to eq([:malformed_xml])
        expect(result.issues.first.message).to include("entity expansion limit exceeded")
        expect(result.transformed).to be_nil
      end
    end
  end

  it "expands the Illustrator namespace in the SVG 1.1 copy" do
    xml = <<~SVG
      <!DOCTYPE svg [<!ENTITY ns_svg "http://www.w3.org/2000/svg">]>
      <svg xmlns="&ns_svg;"><title>&ns_svg;</title></svg>
    SVG
    result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

    expect(result.issues).to be_empty
    expect(result.transformed).to include('<svg xmlns="http://www.w3.org/2000/svg"',
                                          "<title>http://www.w3.org/2000/svg</title>")
  end

  it "preserves a simulated Leptris amplification diagnostic on the entity path" do
    xml = <<~SVG
      <!DOCTYPE svg [<!ENTITY label "example">]>
      <svg xmlns="http://www.w3.org/2000/svg"><title>&label;</title></svg>
    SVG
    message = "entity expansion limit exceeded: amplification of 1000003 byte"
    expect(Leptris::XML).to receive(:parse).with(xml, strict: true, recover: false)
      .and_raise(Leptris::XML::ParseError, message)

    result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

    expect(result.issues).to contain_exactly(have_attributes(kind: :malformed_xml, message: message))
    expect(result.transformed).to be_nil
  end

  it "reports the native entity depth limit as malformed SVG 1.1 XML" do
    SvgFuzz::Worker.run("SVG 1.1 entity depth") do
      xml = <<~SVG
        <!DOCTYPE svg [#{nested_declarations}]>
        <svg xmlns="http://www.w3.org/2000/svg"><title>&label64;</title></svg>
      SVG
      result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

      expect(result.issues.map(&:kind)).to eq([:malformed_xml])
      expect(result.issues.first.message).to match(/limit|depth/i)
      expect(result.transformed).to be_nil
    end
  end

  def nested_declarations
    declarations = (1..64).map { |i| %(<!ENTITY label#{i} "&label#{i - 1};">) }
    %(<!ENTITY label0 "example">#{declarations.join})
  end

  it "reports a truncated internal entity declaration through the SVG 1.1 parser" do
    SvgFuzz::Worker.run("SVG 1.1 truncated declaration") do
      xml = '<!DOCTYPE svg [<!ENTITY label "unfinished'
      result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

      expect(result.issues.map(&:kind)).to eq([:malformed_xml])
      expect(result.transformed).to be_nil
    end
  end

  identifiers = ["SYSTEM", 'PUBLIC "test"']
  identifiers.each do |identifier|
    it "rejects #{identifier} before SVG 1.1 entity expansion" do
      xml = <<~SVG
        <!DOCTYPE svg [<!ENTITY label #{identifier} "urn:example:label">]>
        <svg xmlns="http://www.w3.org/2000/svg"><title>&label;</title></svg>
      SVG
      expect(Leptris::XML).not_to receive(:parse)
      expect(Moxml).not_to receive(:parse)
      result = SvgConform::Validation::Svg11DocumentConformance.new.validate(xml)

      expect(result.issues.map(&:kind)).to eq([:external_entity])
      expect(result.transformed).to be_nil
    end
  end

  attributes = %w[d href style]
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
            rescue SvgConform::ParseError, SvgConform::ValidationError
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

      it "accepts an internal subset with an Illustrator namespace declaration" do
        xml = '<!DOCTYPE svg [<!ENTITY ns_svg "http://www.w3.org/2000/svg">]><svg/>'
        if parser == described_class
          result = SvgConform::Validator.new.validate_document(
            described_class.from_content(xml), profile: reference_profile, fix: true
          )
          expect(result.document.root.name).to eq("svg")
        else
          result = parse(xml, parser)
          # Only the known base failure may be pending. A clean result must
          # reach the matcher so RSpec reports FIXED when Leptris accepts it.
          expect(result.errors).to all(have_attributes(
                                         requirement_id: "parse_error", message: "Parse error: leptris_sax_parse failed (rc=-1)",
                                       ))
          pending("Leptris SAX rejects a benign internal DTD subset (parse_error). " \
                  "Follow-up: SAX: accept a benign internal DTD subset (internal entity declarations) without a parse error")
        end
        expect(result.errors).to be_empty
      end

      it "detects character output one byte over the entity budget" do
        # Use predefined XML references so the SAX control reaches characters
        # even when the engine rejects all internal subsets.
        expect do
          SvgFuzz::Worker.run("#{parser} output control") do
            expect_bounded_entity(parser, nil, "&amp;" * 4086)
          end
        end.to raise_error(SvgFuzz::WorkerError, /entity output exceeded 4096 bytes with 4097 bytes/)
      end

      it "bounds repeated internal references" do
        SvgFuzz::Worker.run("#{parser} repeated references") do
          expect_bounded_entity(parser, '<!ENTITY label "example">', "&label;" * 32)
        end
      end

      it "bounds a chain of internal references" do
        SvgFuzz::Worker.run("#{parser} nested references") do
          expect_bounded_entity(parser, nested_declarations, "&label64;")
        end
      end

      { "billion laughs" => SvgFuzz.billion_laughs,
        "quadratic blowup" => SvgFuzz.quadratic_blowup }.each do |name, (declarations, references)|
        it "bounds a #{name} seed" do
          SvgFuzz::Worker.run("#{parser} #{name}") do
            # Unexpanded references are about 5 KB; any expansion is >= 64 MiB.
            expect_bounded_entity(parser, declarations, references, limit: 16 * 1024)
          end
        end
      end

      identifiers.each do |identifier|
        it "keeps local file contents out of #{identifier} entity output" do
          Tempfile.create("svg-marker") do |file|
            marker = "svg-marker-#{File.basename(file.path).hash.abs}"
            file.write(marker)
            file.flush
            SvgFuzz::Worker.run("#{parser} #{identifier}") do
              expect_bounded_entity(parser, %(<!ENTITY label #{identifier} "file://#{file.path}">), "&label;", marker)
            end
          end
        end
      end

      attributes.each do |attribute|
        it "validates an 8 MiB #{attribute} within a linear time budget" do
          # Tokenizing 8 MiB of CSS peaks around 520 MiB across both sizes.
          limit = attribute == "style" ? 640 * 1024 * 1024 : SvgFuzz::Worker::MEMORY_LIMIT
          SvgFuzz::Worker.run("#{parser} #{attribute}", memory_limit: limit) do
            small = validate_attribute(parser, attribute, 1024 * 1024)
            large = validate_attribute(parser, attribute, 8 * 1024 * 1024)
            # Allow twice the input growth plus fixed scheduling/GC noise.
            expect(large).to be <= (16 * small) + 0.1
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

  def expect_bounded_entity(parser, declarations, references, marker = nil, limit: 4096)
    doctype = %(<!DOCTYPE svg [#{declarations}]>) if declarations
    xml = %(#{doctype}<svg><title>before#{references}after</title></svg>)
    text = +""
    fixed_text = +""
    diagnostics = []
    if parser == SvgConform::SaxDocument
      # ValidationResult does not retain SAX character data, even on success.
      allow(SvgConform::SaxValidationHandler).to receive(:new).and_wrap_original do |build, *args, **kwargs|
        handler = build.call(*args, **kwargs)
        allow(handler).to receive(:characters).and_wrap_original do |callback, chunk|
          text << chunk
          callback.call(chunk)
        end
        handler
      end
    end
    begin
      result = parse(xml, parser)
      if parser == described_class
        text << result.root.text
        diagnostics << result.to_xml if marker
        # The fix: true path re-reads the same document for remediation.
        fixed = SvgConform::Validator.new.validate_document(
          described_class.from_content(xml), profile: reference_profile, fix: true
        )
        fixed_text << fixed.document.root.text
        diagnostics << fixed.document.to_xml if marker
      elsif result.errors.any?
        expect(result.errors.map(&:requirement_id)).to eq(["parse_error"])
        diagnostics.concat(result.errors.map(&:message))
      end
      expect(text).to match(/\Abefore.*after\z/m) if diagnostics.empty? || parser == described_class
    rescue SvgConform::ParseError, SvgConform::ValidationError => e
      diagnostics << e.message
    end
    [text, fixed_text].each do |output|
      expect(output.bytesize).to be <= limit,
                                 "entity output exceeded #{limit} bytes with #{output.bytesize} bytes"
    end
    expect(fixed_text).to eq(text) if parser == described_class
    expect([text, *diagnostics].join).not_to include(marker) if marker
  end

  def validate_attribute(parser, attribute, size)
    xml = SvgFuzz.large_attribute(attribute, size)
    validator = SvgConform::Validator.new
    profile = reference_profile
    start = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    begin
      result = if parser == described_class
                 validator.validate_document(described_class.from_content(xml), profile: profile, fix: true)
               else
                 validator.validate(xml, profile: profile)
               end
    rescue SvgConform::ParseError, SvgConform::ValidationError
      return Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - start
    end
    elapsed = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - start
    expect(result).to be_a(SvgConform::ValidationResult)
    if parser == described_class
      expect(result.document.root.children.first.attribute(attribute).value.bytesize).to eq(size)
    else
      expect(result.document).to be_nil
    end
    if attribute == "d"
      expect(result.errors).to be_empty
    else
      reason = attribute == "href" ? /unsupported data URL media type/ : /network resource/
      expect(result.errors.map(&:requirement_id)).to eq(["external"])
      expect(result.errors.first.message).to match(reason)
    end
    elapsed
  end
end
