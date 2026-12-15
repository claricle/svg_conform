# frozen_string_literal: true

require "spec_helper"

RSpec.describe SvgConform::FontInventory do
  def inventory(svg)
    described_class.new(svg).entries
  end

  it "lists plain text and tspan families as unresolved, without duplicates" do
    svg = <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg">
        <text font-family="'Example Sans', serif">Hello
          <tspan font-family="Example Sans">again</tspan>
          <tspan font-family="Example Mono">world</tspan>
        </text>
      </svg>
    SVG

    expect(inventory(svg)).to eq([
                                   { family: "Example Sans", status: :unresolved, source: nil },
                                   { family: "serif", status: :unresolved, source: nil },
                                   { family: "Example Mono", status: :unresolved, source: nil },
                                 ])
  end

  it "recognizes a data URI font without splitting its semicolon" do
    svg = <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg">
        <style>@font-face {
          font-family: 'Example Sans';
          src: url('data:font/woff2;base64,AAAA') format('woff2');
        }</style>
        <text font-family="Example Sans">Hello</text>
      </svg>
    SVG

    expect(inventory(svg)).to eq([
                                   { family: "Example Sans", status: :embedded,
                                     source: "data:font/woff2;base64,AAAA" },
                                 ])
  end

  it "lists an external URL verbatim without loading the font" do
    svg = <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg">
        <style>@font-face {
          font-family: Example Sans;
          src: url(https://fonts.invalid/example.woff2);
        }</style>
        <text font-family="Example Sans">Hello</text>
      </svg>
    SVG

    expect(inventory(svg)).to eq([
                                   { family: "Example Sans", status: :external,
                                     source: "https://fonts.invalid/example.woff2" },
                                 ])
  end

  it "keeps multiple sources and unused faces, ignoring CSS comments" do
    svg = <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg">
        <style><![CDATA[
          /* @font-face { font-family: Fake; src: url(fake.woff); } */
          @FONT-FACE {
            FONT-FAMILY: "Mixed, Family";
            SRC: url("data:font/woff;base64,AAAA"), url('fonts/fallback.woff');
          }
          @font-face { font-family: Local; src: local('Installed'); }
        ]]></style>
        <text font-family="Local">Hello</text>
      </svg>
    SVG

    expect(inventory(svg)).to eq([
                                   { family: "Mixed, Family", status: :embedded,
                                     source: "data:font/woff;base64,AAAA" },
                                   { family: "Mixed, Family", status: :external,
                                     source: "fonts/fallback.woff" },
                                   { family: "Local", status: :unresolved, source: nil },
                                 ])
  end

  it "accepts a document and inline styles on prefixed text elements" do
    svg = <<~SVG
      <s:svg xmlns:s="http://www.w3.org/2000/svg">
        <s:text font-family="Overridden" style="font-family: 'Inline Sans'">
          Hello<s:tspan style="font-family: Mono">world</s:tspan>
        </s:text>
      </s:svg>
    SVG

    expect(inventory(SvgConform::Document.from_content(svg))).to eq([
                                                                      { family: "Inline Sans", status: :unresolved, source: nil },
                                                                      { family: "Mono", status: :unresolved, source: nil },
                                                                    ])
  end

  it "returns an empty inventory when no fonts are declared" do
    expect(inventory("<svg><text>Hello</text></svg>")).to eq([])
  end
end
