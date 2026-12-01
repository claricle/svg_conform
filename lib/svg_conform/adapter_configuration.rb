# frozen_string_literal: true

module SvgConform
  # Boots the Lutaml::Model adapter pins for standalone runs.
  #
  # A library must not clobber the host application's adapter choice:
  # the boot configure used to run unconditionally at require time, and
  # any consumer that required svg_conform (directly or through
  # metanorma-standoc) had its pinned XML adapter silently replaced by
  # :leptris — flipping the fleet's parse lanes after boot (the
  # metanorma-document#233 ambient red). Pin an engine only when the
  # host has not configured that format itself.
  module AdapterConfiguration
    module_function

    def configure
      Lutaml::Model::Config.configure do |config|
        resolver = Lutaml::Model::AdapterResolver
        config.xml_adapter_type = :leptris unless resolver.configured_type(:xml)
        config.json_adapter_type = :standard_json unless resolver.configured_type(:json)
        config.yaml_adapter_type = :yeptris unless resolver.configured_type(:yaml)
      end
    end
  end
end
