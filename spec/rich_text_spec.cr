require "spec"
require "../src/garnet-text-layout"
require "garnet-text-harfbuzz"
require "harfbuzz/testing"

private def rich_font_set
  sans = Garnet::Text::HarfBuzzFont.new(Garnet::Content::FileSource.new(HarfBuzz::Testing::SANS))
  family = Garnet::Text::FontFamily.new([sans.as(Garnet::Text::Font)])
  star = Garnet::Vector::Path.build do |pen|
    pen.rect(0_f32, 0_f32, 16_f32, 16_f32)
  end
  Garnet::Text::RichFontSet.new(family, icons: {"star" => star})
end

describe Garnet::Text::RichParagraph do
  it "parses nested markup tags including bold, italic, color, size, link and inline icons" do
    fonts = rich_font_set
    spans = Garnet::Text::RichText.parse_markup(
      "Hello <b>world</b> <color=#ff8800><i>fire</i></color> <size=28>BIG</size> <icon=star/> <link=quest:7>Open</link>",
      fonts.icons
    )
    spans.size.should eq(10)
    spans[1].text.should eq("world")
    spans[1].style.bold?.should be_true
    spans[3].text.should eq("fire")
    spans[3].style.italic?.should be_true
    spans[3].style.color.should_not be_nil
    spans[5].style.size.should eq(28_f32)
    spans[7].icon?.should be_true
    spans[7].icon_name.should eq("star")
    spans[9].text.should eq("Open")
    spans[9].style.link.should eq("quest:7")
    spans[9].style.underline?.should be_true
  end

  it "wraps multi-span text, hit-tests links, and emits vector drawings" do
    fonts = rich_font_set
    style = Garnet::Text::ParagraphStyle.new(size: 16_f32, width: 140_f32)
    paragraph = Garnet::Text::RichParagraph.from_markup(
      "<b>Quest:</b> Visit <icon=star/> <link=town:1>Eldoria</link> and <s>rest</s> <u>now</u>.",
      fonts,
      style
    )
    paragraph.lines.size.should be > 1
    paragraph.width.should be > 0_f32
    paragraph.height.should be > 0_f32
    regions = paragraph.link_regions
    regions.size.should be >= 1
    target, lx, ly, lw, lh = regions.first
    target.should eq("town:1")
    paragraph.link_at(lx + lw * 0.5_f32, ly + lh * 0.5_f32).should eq("town:1")
    paragraph.link_at(-10_f32, -10_f32).should be_nil

    drawing = paragraph.drawing
    drawing.size.should be > 0
  end
end
