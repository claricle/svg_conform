# frozen_string_literal: true

require_relative "document"

module SvgConform
  # Inventories explicit text/tspan families and CSS @font-face declarations.
  # This does not resolve the CSS cascade, load fonts, or fetch external URLs.
  class FontInventory
    STRING = /"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'/m
    TOKEN = /#{STRING}|\/\*.*?\*\/|[^"']/m
    VALUE = /(?:#{STRING}|\([^)]*\)|[^;])+/
    URL = /url\(\s*(#{STRING}|[^)]*?)\s*\)/i

    def initialize(svg)
      @document = svg.is_a?(Document) ? svg : Document.from_content(svg)
    end

    # Returns unique hashes with :family, :status and :source keys.
    # Status is :embedded for data URIs, :external for other URLs, and
    # :unresolved (with a nil source) when no URL is declared for a family.
    def entries
      families = []
      faces = []
      @document.traverse do |node|
        next unless node.respond_to?(:attribute)

        case node.name
        when "text", "tspan"
          value = declarations(node.attribute("style")&.value)["font-family"] ||
            node.attribute("font-family")&.value
          families.concat(family_names(value))
        when "style"
          faces.concat(font_faces(node.text))
        end
      end
      unresolved = families.uniq.reject do |family|
        faces.any? { |face| face[:family].casecmp?(family) }
      end
      (faces + unresolved.map { |family| entry(family, nil) }).uniq
    end

    private

    def without_comments(css)
      css.to_s.scan(TOKEN).reject { |token| token.start_with?("/*") }.join
    end

    def declarations(css)
      without_comments(css).scan(/(?:\A|;)\s*([\w-]+)\s*:\s*(#{VALUE})/o)
        .to_h.transform_keys(&:downcase)
    end

    def family_names(value)
      value.to_s.scan(/(?:#{STRING}|[^,'"])+/o).map { |name| unquote(name.strip) }
        .reject(&:empty?)
    end

    def unquote(value)
      value.sub(/\A(['"])(.*)\1\z/m, '\2')
    end

    def font_faces(css)
      without_comments(css).scan(/@font-face\s*\{((?:#{STRING}|[^}])*)\}/io)
        .flat_map do |match|
          properties = declarations(match.first)
          sources = properties["src"].to_s.scan(URL).flatten
            .map { |source| unquote(source.strip) }.reject(&:empty?)
          sources = [nil] if sources.empty?
          family_names(properties["font-family"]).product(sources)
            .map { |family, source| entry(family, source) }
        end
    end

    def entry(family, source)
      status = if source.nil?
                 :unresolved
               elsif source.match?(/\Adata:/i)
                 :embedded
               else
                 :external
               end
      { family: family, status: status, source: source }
    end
  end
end
