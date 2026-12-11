# frozen_string_literal: true

module SvgFuzz
  MUTATIONS = %i[truncation unclosed_tag mismatched_tag bad_entity
                 bad_encoding duplicate_attribute random_bytes huge_attribute].freeze
  FIXTURES = Dir[File.expand_path("../fixtures/profiles/*/valid/*.svg", __dir__)].freeze
  Case = Struct.new(:content, :fixture, :mutation, :index, keyword_init: true)

  # A local RNG and sorted corpus keep reproduction independent of RSpec's seed.
  class Generator
    def initialize(seed:)
      @random = Random.new(seed)
    end

    def each(iterations)
      return enum_for(__method__, iterations) unless block_given?

      iterations.times do |index|
        fixture = FIXTURES.sample(random: @random)
        mutation = MUTATIONS[index % MUTATIONS.length]
        content = mutate(File.read(fixture), mutation)
        yield Case.new(content: content, fixture: fixture,
                       mutation: mutation, index: index)
      end
    end

    private

    def mutate(svg, mutation)
      case mutation
      when :truncation
        svg.byteslice(0, @random.rand(svg.bytesize))
      when :unclosed_tag
        svg.sub(%r{</svg\s*>}, "")
      when :mismatched_tag
        svg.sub(%r{</svg\s*>}, "</fuzz#{@random.rand(1000)}>")
      when :bad_entity
        insert_attribute(svg, "fuzz", ["&missing;", "&#0;", "&#x110000;", "&"].sample(random: @random))
      when :bad_encoding
        insert_attribute(svg, "fuzz", ["\xFF", "\xC0\xAF", "\xED\xA0\x80"].sample(random: @random))
      when :duplicate_attribute
        svg.sub("<svg", '<svg fuzz="one" fuzz="two"')
      when :random_bytes
        bytes = @random.bytes(@random.rand(1..64))
        svg.b.insert(@random.rand(0..svg.bytesize), bytes).force_encoding("UTF-8")
      when :huge_attribute
        insert_attribute(svg, "fuzz", "x" * @random.rand(65_536..131_072))
      end
    end

    def insert_attribute(svg, name, value)
      svg.sub("<svg", "<svg #{name}=\"#{value}\"")
    end
  end
end
