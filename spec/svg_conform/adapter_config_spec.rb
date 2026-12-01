# frozen_string_literal: true

require "spec_helper"

RSpec.describe SvgConform do
  describe ".configure_lutaml_adapters" do
    let(:resolver) { Lutaml::Model::AdapterResolver }
    let(:formats) { %i[xml json yaml] }

    around do |example|
      saved = formats.to_h { |f| [f, resolver.configured_type(f)] }
      formats.each { |f| resolver.unset_adapter_type(f) }
      example.run
    ensure
      formats.each { |f| resolver.set_adapter_type(f, saved[f]) }
    end

    it "pins the standalone engines when the host configured nothing" do
      described_class.configure_lutaml_adapters

      expect(resolver.configured_type(:xml)).to eq(:leptris)
      expect(resolver.configured_type(:json)).to eq(:standard_json)
      expect(resolver.configured_type(:yaml)).to eq(:yeptris)
    end

    it "leaves a host-configured xml adapter untouched" do
      resolver.set_adapter_type(:xml, :nokogiri)

      described_class.configure_lutaml_adapters

      expect(resolver.configured_type(:xml)).to eq(:nokogiri)
      expect(resolver.configured_type(:json)).to eq(:standard_json)
      expect(resolver.configured_type(:yaml)).to eq(:yeptris)
    end
  end
end
