# frozen_string_literal: true

require "moxml"
require "leptris"

module SvgConform
  module Validation
    # Validates an SVG 1.1 document against the vendored SVG 1.1 flat DTD,
    # following the validity procedure of SVG 1.1 Appendix G.2
    # (conform.html#ConformingSVGDocuments).
    #
    # The DTD is resolved from the local data/svg_1_1 directory only. The
    # caller's source is never modified: the Appendix G.2 transform is built
    # from a separate parse of it, and a document that declares an external
    # entity is rejected before any entity is expanded.
    #
    # Library choice (see the validator spec for the probe results): leptris
    # validates the flat DTD offline once the DTD is flattened into an
    # internal subset, because leptris never loads external DTDs.
    class Svg11DocumentConformance
      SVG_NS = "http://www.w3.org/2000/svg"
      XLINK_NS = "http://www.w3.org/1999/xlink"
      XML_NS = "http://www.w3.org/XML/1998/namespace"
      DATA_DIR = File.expand_path("../../../data/svg_1_1", __dir__)
      DTD_PATH = File.join(DATA_DIR, "svg11-flat-20110816.dtd")
      MANIFEST_PATH = File.join(DATA_DIR, "manifest.yml")
      EXTERNAL_ENTITY = /<!ENTITY\s+(?:%\s+)?[^\s>]+\s+(?:SYSTEM|PUBLIC)\b/m
      # Consume comments, processing instructions and quoted literals whole,
      # so their contents cannot act as subset delimiters or declarations.
      # An unterminated token consumes the rest of the input once. Leave
      # syntax errors to the parser instead of retrying at every opener.
      DTD_LITERAL = /<!--.*?(?:-->|\z)|<\?.*?(?:\?>|\z)|"[^"]*(?:"|\z)|'[^']*(?:'|\z)/m
      DOCTYPE_TOKEN = /#{DTD_LITERAL}|<!DOCTYPE\b|\[|\]\s*>|>/
      GENERAL_ENTITY_DECL = /(<!ENTITY\s+[^\s%<>"']+\s+)(?:"([^"]*)"|'([^']*)')(\s*>)/
      ENTITY_LITERAL_TOKEN = /#{GENERAL_ENTITY_DECL}|#{DTD_LITERAL}/
      CHAR_REF = /&#(?:x(\h+)|(\d+));/
      # Replacement text tokens: a character reference, a general entity
      # reference (kept), markup, a lone "&", or the literal delimiter.
      REPLACEMENT_TOKEN = /&#(?:x(\h+)|(\d+));|&[A-Za-z_:][A-Za-z0-9._:-]*;|[<&"]/
      LITERAL_ESCAPES = { "&" => "&amp;", "<" => "&lt;", '"' => "&quot;" }.freeze

      PUBLIC_DOCTYPE_RE = /<!DOCTYPE[^>]*>/
      XML_DECL_VERSION = /\A\s*<\?xml[^?]*\bversion\s*=\s*["']([^"']+)["']/
      XML_DECL_ENCODING = /\A(<\?xml(?=\s)[^?]*?\sencoding\s*=\s*)["']([A-Za-z][\w.-]*)["']/
      ELEMENT_DECL = /<!ELEMENT\s+([A-Za-z_:][A-Za-z0-9._:-]*)/
      ATTLIST_DECL = /<!ATTLIST\s+([A-Za-z_:][A-Za-z0-9._:-]*)(.*?)>/m
      ATTR_DECL = /([A-Za-z_:][A-Za-z0-9._:-]*)\s+(?:CDATA|ID|IDREF|IDREFS|ENTITY|ENTITIES|NMTOKEN|NMTOKENS|NOTATION|\()/m

      Issue = Struct.new(:kind, :message, :line, keyword_init: true)

      # Outcome of one validation. +transformed+ is the Appendix G.2 copy
      # that was validated (nil when no copy could be built).
      Result = Struct.new(:issues, :transformed, keyword_init: true) do
        def valid?
          issues.empty?
        end
      end

      def initialize(dtd_path: DTD_PATH)
        @dtd_path = dtd_path
      end

      def validate(source)
        source = source.to_s
        if source.include?("<!ENTITY")
          source = utf8_entity_source(source)
          return failure(:malformed_xml, "invalid XML encoding") unless source
        end
        return failure(:external_entity, "external entities are not permitted") if external_entity?(source)

        parsed = parse_expanded(source)
        return parsed if parsed.is_a?(Result)

        copy = transform(parsed, xml_decl_version(source))
        return failure(:no_svg_root, "document element is not an SVG element") unless copy

        Result.new(issues: dtd_issues(copy), transformed: copy)
      end

      # Appendix G.2: drop foreign subtrees and attributes, drop prefixes,
      # keep xlink attributes under the xlink prefix, and set the two
      # namespace declarations on the document element. Returns the serialized
      # copy (with the DOCTYPE for the local DTD) or nil without an SVG root.
      def transform(doc, decl_version = "1.0")
        root = doc.root
        return unless root&.namespace&.uri == SVG_NS

        body = +""
        write_element(root, body, root: true)
        %(<?xml version="#{decl_version}" encoding="UTF-8"?>\n) +
          %(<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "#{dtd_uri}">\n#{body}\n)
      end
      # A sequential DTD preprocessor. libxml2 expands a parameter-entity
      # reference to the definition in effect at the reference point, and the
      # flat DTD leans on that: attribute PEs are redeclared per module and
      # qname PEs are redeclared to literal element names after the modular
      # machinery. A batch expansion cannot reproduce it, so the text is
      # walked in order: PE declarations register and vanish, conditional
      # sections resolve to INCLUDE content or nothing, and every remaining
      # reference expands live. The result is an internal-subset-safe
      # declaration stream (no PE references, no conditional sections).

      def self.flatten_dtd(dtd_text)
        current = {}
        out = +""
        process_section(dtd_text, current, out)
        out
      end

      PE_TOKEN = %r{
        <!ENTITY\s+%\s+([A-Za-z0-9._-]+)\s+(["'])(.*?)\2\s*>
        |<!\[\s*(?:(INCLUDE|IGNORE)|%([A-Za-z0-9._-]+);?)\s*\[
        |%([A-Za-z0-9._-]+);
      }xm
      CONDITIONAL_BODY_OPEN = /<!\[\s*(?:(?:INCLUDE|IGNORE)|%[A-Za-z0-9._-]+;?)\s*\[/i
      MAX_PE_DEPTH = 50

      def self.process_section(text, current, out)
        pos = 0
        while (match = PE_TOKEN.match(text, pos))
          out << expand_refs(text[pos...match.begin(0)], current)
          if match[1]
            # libxml2 keeps the first declaration of a parameter entity and
            # ignores later duplicates.
            current[match[1]] ||= match[3]
            pos = match.end(0)
          elsif match[4] || match[5]
            keyword = expand_refs(match[4] || current[match[5]] || "", current)
              .to_s.strip.upcase
            body_start, body_end, pos = conditional_extent(text, match.end(0))
            process_section(text[body_start...body_end], current, out) if keyword == "INCLUDE"
          else
            out << expand_refs(match[0], current)
            pos = match.end(0)
          end
        end
        out << expand_refs(text[pos..], current)
      end

      # Offsets of one conditional section's body: [start, end, after_close],
      # honouring nested conditional sections.
      def self.conditional_extent(text, open_end)
        depth = 1
        pos = open_end
        while depth.positive?
          close = text.index("]]>", pos)
          raise ArgumentError, "unterminated conditional section" unless close

          inner = CONDITIONAL_BODY_OPEN.match(text, pos)
          if inner && inner.end(0) <= close + 3
            depth += 1
            pos = inner.end(0)
          else
            depth -= 1
            pos = close + 3
          end
        end
        [open_end, pos - 3, pos]
      end

      def self.expand_refs(text, current, depth = 0)
        raise ArgumentError, "parameter entity recursion too deep" if depth > MAX_PE_DEPTH

        text.gsub(/%([A-Za-z0-9._-]+);/) do
          value = current[Regexp.last_match(1)]
          value ? expand_refs(value, current, depth + 1) : Regexp.last_match(0)
        end
      end

      private

      # Moxml documents do not expose the XML declaration; read it from the
      # source text.
      def xml_decl_version(source)
        source.match(XML_DECL_VERSION)&.captures&.first || "1.0"
      end

      # A file URI that libxml2 accepts for POSIX paths and for Windows drive
      # paths ("D:\\a\\x" becomes "file:///D:/a/x").
      def dtd_uri
        path = @dtd_path.tr("\\", "/")
        path = "/#{path}" unless path.start_with?("/")
        escaped = path.gsub(%r{[^A-Za-z0-9\-._~/:]}) { |char| char.bytes.map { |b| format("%%%02X", b) }.join }
        "file://#{escaped}"
      end

      def failure(kind, message, line = nil)
        Result.new(issues: [Issue.new(kind: kind, message: message, line: line)], transformed: nil)
      end

      def external_entity?(source)
        source.match?(EXTERNAL_ENTITY)
      end

      # Leptris treats entity text as UTF-8. Decode the original bytes before
      # mixing them with UTF-8 characters produced by numeric references.
      def utf8_entity_source(source)
        declaration = XML_DECL_ENCODING.match(source.b)
        encoding = declaration ? declaration[2] : source.encoding
        encoding = Encoding::UTF_8 if encoding == Encoding::BINARY
        decoded = source.encode(Encoding::UTF_8, encoding)
        return unless decoded.valid_encoding?

        declaration ? decoded.sub(XML_DECL_ENCODING, '\1"UTF-8"') : decoded
      rescue EncodingError
        nil
      end

      # Entities are expanded (Appendix G.2) only after the source is known
      # to declare no external entity, so expansion cannot read a file.
      def parse_expanded(source)
        return Moxml.parse(source) unless source.include?("<!ENTITY")

        # Leptris inserts replacement text as character data and leaves
        # character references in entity literals unresolved. Resolve those
        # references up front (XML 1.0 4.5); a value that still holds markup
        # keeps the unexpanded Moxml parse rather than become escaped text.
        literal_source = resolve_entity_literals(source)
        return literal_source if literal_source.is_a?(Result)
        return Moxml.parse(source) unless literal_source

        # Moxml preprocesses named references before the DTD reaches Leptris.
        # Parse the declarations with native limits and no recovery, then
        # wrap the expanded tree for the Appendix G.2 transform.
        document = Leptris::XML.parse(literal_source, strict: true, recover: false)
        Moxml::Node.wrap(document, Moxml.new(:leptris))
      rescue Leptris::XML::ParseError => e
        failure(:malformed_xml, e.message)
      rescue Moxml::ParseError => e
        failure(:malformed_xml, e.message, e.line)
      end

      # Rewrites each internal general entity literal so Leptris, which
      # inserts replacement text as character data, yields the XML 1.0
      # result: character references in the literal resolve first (4.5),
      # then the replacement text's own character references resolve as
      # character data, re-encoded with predefined entities that Leptris
      # expands. General references stay for Leptris to expand under its
      # limits. Returns the rewritten source, nil when a replacement text
      # holds markup, or a failure for an illegal character reference.
      # Linear in the subset; no reference is expanded here.
      def resolve_entity_literals(source)
        subset = internal_subset_range(source)
        return source unless subset

        markup = false
        resolved = source[subset].gsub(ENTITY_LITERAL_TOKEN) do |token|
          head, double_quoted, single_quoted, tail = Regexp.last_match.captures
          next token unless head

          value = double_quoted || single_quoted
          replacement = value.gsub(CHAR_REF) do |ref|
            char = char_ref(Regexp.last_match)
            return illegal_char_ref(ref) unless char

            char
          end
          literal = replacement.gsub(REPLACEMENT_TOKEN) do |token|
            match = Regexp.last_match
            if match[1] || match[2]
              char = char_ref(match)
              return illegal_char_ref(token) unless char

              LITERAL_ESCAPES.fetch(char, char)
            elsif token == "<"
              markup = true
              token
            else
              LITERAL_ESCAPES.fetch(token, token)
            end
          end
          %(#{head}"#{literal}"#{tail})
        end
        return nil if markup

        source[0...subset.begin] + resolved + source[subset.end..]
      end

      def internal_subset_range(source)
        in_doctype = false
        start = nil
        source.scan(DOCTYPE_TOKEN) do |token|
          match = Regexp.last_match
          if token == "<!DOCTYPE"
            in_doctype = true
          elsif in_doctype
            if token == "["
              start ||= match.end(0)
            elsif token.start_with?("]")
              return start...match.begin(0) if start
            elsif token == ">" && !start
              return nil
            end
          end
        end
        nil
      end

      # nil for a code point XML 1.0 does not allow as a Char.
      def char_ref(match)
        # U+10FFFF needs at most six hex or seven decimal digits. Strip
        # leading zeroes in linear time before bounding integer conversion;
        # converting an arbitrary decimal run builds a costly big integer.
        digits = (match[1] || match[2]).sub(/\A0+/, "")
        return if digits.length > (match[1] ? 6 : 7)

        code = digits.to_i(match[1] ? 16 : 10)
        valid = [0x9, 0xA, 0xD].include?(code) || (0x20..0xD7FF).cover?(code) ||
          (0xE000..0xFFFD).cover?(code) || (0x10000..0x10FFFF).cover?(code)
        [code].pack("U") if valid
      end

      def illegal_char_ref(reference)
        sample = reference.byteslice(0, 64)
        sample += "..." if reference.bytesize > 64
        failure(:malformed_xml, "illegal character reference #{sample} in an entity value")
      end

      def write_element(node, out, root: false)
        out << "<" << node.name
        if root
          out << %( xmlns="#{SVG_NS}" xmlns:xlink="#{XLINK_NS}")
        end
        node.attributes.each { |attr| write_attribute(attr, out) }
        children = node.children
        if children.empty?
          out << "/>"
        else
          out << ">"
          children.each { |child| write_node(child, out) }
          out << "</" << node.name << ">"
        end
      end

      def write_attribute(attr, out)
        href = attr.namespace&.uri
        name = case href
               when nil then attr.name
               when XLINK_NS then "xlink:#{attr.name}"
               when XML_NS then "xml:#{attr.name}"
               end
        out << " " << name << %(="#{escape_attribute(attr.value)}") if name
      end

      def write_node(node, out)
        case node.node_type
        when :element
          write_element(node, out) if node.namespace&.uri == SVG_NS
        when :text, :cdata
          out << escape_text(node.content)
        when :comment
          out << "<!--" << node.content << "-->"
        end
      end

      def escape_text(text)
        text.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
      end

      def escape_attribute(text)
        escape_text(text).gsub('"', "&quot;").gsub("\t", "&#9;")
          .gsub("\n", "&#10;").gsub("\r", "&#13;")
      end

      # leptris never loads external DTDs, so the flat DTD cannot be applied
      # through the DOCTYPE the transform emits. For validation only, the
      # vendored DTD is flattened into an internal subset: parameter entities
      # are expanded textually and conditional sections resolved, because
      # libxml2 permits neither PE references nor conditional sections in an
      # internal subset and silently drops the whole subset otherwise.
      #
      # leptris also does not flag undeclared elements and attributes, so the
      # same flattened DTD is scanned for its ELEMENT and ATTLIST
      # declarations to reproduce those checks offline. Messages keep the
      # libxml2 wording the validator contract is written against.
      def dtd_issues(copy)
        validation_source = copy.sub(PUBLIC_DOCTYPE_RE, inline_doctype)
        doc = Leptris::XML.parse(validation_source)
        issues = Leptris::XML::DTD.from_document(doc).validate(doc)
          .map { |error| normalize_dtd_error(error) }
        issues.concat(declaration_issues(Moxml.parse(validation_source)))
        issues.map { |issue| Issue.new(kind: :dtd, message: issue[:message], line: issue[:line]) }
      rescue Leptris::XML::Error, Moxml::ParseError => e
        [Issue.new(kind: :dtd, message: e.message, line: nil)]
      end

      def normalize_dtd_error(error)
        message = error[:message].to_s.sub(/\A\d+:\d+: ERROR: /, "")
        message = case message
                  when /\AElement '([^']+)' missing #REQUIRED attribute '([^']+)'\z/
                    "Element #{Regexp.last_match(1)} does not carry attribute #{Regexp.last_match(2)}"
                  when /\AElement '([^']+)' content model requires (.+)\z/m
                    "Element #{Regexp.last_match(1)} content does not follow the DTD, " \
                    "expecting #{Regexp.last_match(2)}"
                  else
                    message
                  end
        { message: message, line: error[:line] }
      end

      def declaration_issues(doc)
        issues = []
        doc.traverse do |node|
          next unless node.node_type == :element

          name = node.name
          unless declared_elements.include?(name)
            issues << { message: "No declaration for element #{name}", line: node.line_number }
          end
          node.attributes.each do |attr|
            key = prefixed_attribute_name(attr)
            next if key.start_with?("xmlns")
            next if declared_attributes[name]&.include?(key)

            issues << { message: "No declaration for attribute #{key} on element #{name}",
                        line: node.line_number }
          end
        end
        issues
      end

      def prefixed_attribute_name(attr)
        case attr.namespace&.uri
        when XLINK_NS then "xlink:#{attr.name}"
        when XML_NS then "xml:#{attr.name}"
        else attr.name
        end
      end

      def declared_elements
        @declared_elements ||= flattened_dtd.scan(ELEMENT_DECL).to_set(&:first)
      end

      def declared_attributes
        @declared_attributes ||= flattened_dtd.scan(ATTLIST_DECL)
          .each_with_object({}) do |(element, body), map|
          map[element] = body.scan(ATTR_DECL).to_set(&:first)
        end
      end

      def inline_doctype
        @inline_doctype ||= "<!DOCTYPE svg [#{flattened_dtd}]>"
      end

      def flattened_dtd
        @flattened_dtd ||= self.class.flatten_dtd(File.read(@dtd_path))
      end
    end
  end
end
