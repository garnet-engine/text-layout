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

private def bilingual_fonts
  fonts = rich_font_set
  arabic = Garnet::Text::HarfBuzzFont.new(Garnet::Content::FileSource.new(HarfBuzz::Testing::ARABIC))
  Garnet::Text::RichFontSet.new(Garnet::Text::FontFamily.new(fonts.regular.fonts + [arabic.as(Garnet::Text::Font)]), icons: fonts.icons)
end

describe "Attributed paragraph direction" do
  it "shapes Arabic with the fallback face and positions Latin links and icons in visual order" do
    fonts = bilingual_fonts
    style = Garnet::Text::ParagraphStyle.new(22_f32, 500_f32, language: "ar")
    para = Garnet::Text::RichParagraph.from_markup("<b>سلام</b> <icon=star/> <link=map>Map 12</link>", fonts, style)
    line = para.lines.first
    line.x.should be_close(style.width - line.width, 0.01_f32)
    word = line.runs.find!(&.span.style.bold?)
    rtl = word.run || fail("Missing Arabic run")
    rtl.direction.rtl?.should be_true
    rtl.font.should be(fonts.regular.fonts.last)
    rtl.glyphs.first.byte_start.should be > rtl.glyphs.last.byte_start
    star = line.runs.find!(&.span.icon?)
    link = line.runs.find!(&.span.style.link)
    link.x.should be < star.x
    star.x.should be < word.x
    line.runs.select(&.span.style.link).join(&.span.text).should eq("Map 12")
    para.link_at(star.x + 1, line.height / 2).should be_nil
    para.link_regions.each do |target, x, y, width, height|
      para.link_at(x + width/2, y + height/2).should eq(target)
    end
    para.drawing.size.should be > 0
  end

  it "keeps the base direction across soft breaks and resolves each hard paragraph independently" do
    fonts = bilingual_fonts
    style = Garnet::Text::ParagraphStyle.new(20_f32, 80_f32)
    para = Garnet::Text::RichParagraph.from_markup("سلام <link=go>Continue</link>\r\nNext\u2028\n", fonts, style)
    lines = para.lines
    lines.size.should eq(5)
    lines[1].x.should be_close(style.width - lines[1].width, 0.01_f32)
    lines[1].runs.first.run.try(&.direction.ltr?).should be_true
    lines[2].x.should eq(0)
    lines.last.runs.should be_empty
    lines[3].runs.should be_empty
  end

  it "honors explicit direction and end alignment for neutral runs" do
    style = Garnet::Text::ParagraphStyle.new(18_f32, 300_f32, align: :end, base_direction: :rtl)
    line = Garnet::Text::RichParagraph.from_markup("<link=n>42</link>", bilingual_fonts, style).lines.first
    line.x.should eq(0)
  end

  it "hit-tests adjacent links in visual order after a soft break" do
    style = Garnet::Text::ParagraphStyle.new(18_f32, 120_f32)
    para = Garnet::Text::RichParagraph.from_markup(
      "سلامسلامسلامسلامسلام <link=ar>سلام</link> <link=en>Map</link>", bilingual_fonts, style
    )
    para.lines.size.should eq(2)
    line = para.lines.last
    line.runs.first.span.style.link.should eq("en")
    line.runs.last.span.style.link.should eq("ar")
    y = line.top + line.height / 2
    para.link_at(line.x + 1, y).should eq("en")
    para.link_at(style.width - 1, y).should eq("ar")
    para.link_at(style.width - 1, line.top / 2).should be_nil
  end

  it "treats CRLF across spans as one break and limits the combined source" do
    fonts = rich_font_set
    style = Garnet::Text::ParagraphStyle.new(16_f32, 100_f32)
    para = Garnet::Text::RichParagraph.from_markup("a\r<b>\n</b>b\u2029", fonts, style)
    para.lines.map { |line| line.runs.join(&.span.text) }.should eq(["a", "b", ""])
    expect_raises(ArgumentError, /65536 bytes/) do
      Garnet::Text::RichParagraph.from_markup("x" * 65_534 + "<icon=star/>", fonts, style)
    end
  end

  it "keeps style boundaries out of word and grapheme break decisions" do
    fonts = bilingual_fonts
    style = Garnet::Text::ParagraphStyle.new(16_f32, 1_f32)
    word = Garnet::Text::RichParagraph.from_markup("Air<b>ship</b>", fonts, style)
    word.lines.size.should eq(1)
    word.lines.first.runs.map(&.span.text).should eq(["Air", "ship"])
    small = Garnet::Text::ParagraphStyle.new(16_f32, 1_f32, wrap: :grapheme)
    graphemes = Garnet::Text::RichParagraph.from_markup("e<b>\u0301</b>x", fonts, small)
    graphemes.lines.map { |line| line.runs.join(&.span.text) }.should eq(["e\u0301", "x"])
  end
end
