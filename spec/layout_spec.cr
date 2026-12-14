require "spec"
require "../src/garnet-text-layout"
require "garnet-text-harfbuzz"
require "harfbuzz/testing"

private def layout_fonts
  sans = Garnet::Text::HarfBuzzFont.new(Garnet::Content::FileSource.new(HarfBuzz::Testing::SANS))
  arabic = Garnet::Text::HarfBuzzFont.new(Garnet::Content::FileSource.new(HarfBuzz::Testing::ARABIC))
  {sans, arabic}
end

private class CountingLayoutFont < Garnet::Text::HarfBuzzFont
  getter lookups = 0

  def script(char : Char) : String?
    @lookups += 1
    super
  end
end

it "measures a long single line without reshaping every word prefix" do
  font = CountingLayoutFont.new(Garnet::Content::FileSource.new(HarfBuzz::Testing::SANS))
  family = Garnet::Text::FontFamily.new([font.as(Garnet::Text::Font)])
  source = "queued e\u0301 " * 32
  paragraph = Garnet::Text::Paragraph.layout(source, family,
    Garnet::Text::ParagraphStyle.new(size: 13_f32, width: 1_000_000_f32))
  paragraph.lines.map(&.text).should eq([source])
  paragraph.lines.first.width.should be_close(font.shape(source, 13_f32).advance_x, 0.01_f32)
  font.lookups.should be <= source.size * 2
end

it "advances by one Unicode break when even the first word overflows" do
  sans, _ = layout_fonts
  family = Garnet::Text::FontFamily.new([sans.as(Garnet::Text::Font)])
  words = ["x\u0301 ", "péché ", "fjord ", "fox"]
  paragraph = Garnet::Text::Paragraph.layout(words.join, family,
    Garnet::Text::ParagraphStyle.new(size: 13_f32, width: 0.001_f32))
  paragraph.lines.map(&.text).should eq(words)
  paragraph.lines.map(&.byte_start).should eq([0, 4, 12, 18])
end

it "retains paragraph mesh versions while isolating callback edits and tolerance changes" do
  sans, _ = layout_fonts
  family = Garnet::Text::FontFamily.new([sans.as(Garnet::Text::Font)])
  primitive = Garnet::Text::Paragraph.layout("Retained", family,
    Garnet::Text::ParagraphStyle.new(size: 18_f32, width: 180_f32)).primitive
  first = [] of Garnet::Graphics::Draw
  primitive.each_draw(0.1) { |draw| first << draw }
  saved = first.first.mesh.positions.to_a
  versions = [] of UInt64
  primitive.each_draw(0.1) do |draw|
    versions << draw.mesh.positions.object_id
    draw.transform = Garnet::Math::Mat4.identity.translate(999_f32, 0_f32)
  end
  versions.should eq(first.map(&.mesh.positions.object_id))
  primitive.each_draw(0.1) { |draw| draw.transform.transform(0_f32, 0_f32).should eq({0_f32, 0_f32}) }
  primitive.each_draw(0.01) { |_draw| }
  first.first.mesh.positions.to_a.should eq(saved)
end

it "wraps only at Unicode line opportunities and reshapes each line" do
  sans, _ = layout_fonts
  family = Garnet::Text::FontFamily.new([sans.as(Garnet::Text::Font)])
  width = sans.shape("one two ", 20_f32).advance_x + 0.1_f32
  paragraph = Garnet::Text::Paragraph.layout("one two three", family,
    Garnet::Text::ParagraphStyle.new(size: 20_f32, width: width))
  paragraph.lines.map(&.text).should eq(["one two ", "three"])
  paragraph.lines.first.width.should be <= width
  paragraph.lines.last.baseline.should be > paragraph.lines.first.baseline
  paragraph.height.should eq(paragraph.lines.sum(&.height))
  paragraph.drawing.size.should eq(1)
end

it "uses grapheme boundaries for emergency wrapping" do
  sans, _ = layout_fonts
  family = Garnet::Text::FontFamily.new([sans.as(Garnet::Text::Font)])
  width = sans.shape("x\u0301", 20_f32).advance_x + 0.1_f32
  paragraph = Garnet::Text::Paragraph.layout("x\u0301y", family,
    Garnet::Text::ParagraphStyle.new(size: 20_f32, width: width, wrap: :grapheme))
  paragraph.lines.map(&.text).should eq(["x\u0301", "y"])
end

it "segments fallback fonts, scripts, and bidi levels then orders visual runs" do
  sans, arabic = layout_fonts
  inputs = [sans.as(Garnet::Text::Font), arabic.as(Garnet::Text::Font)]
  family = Garnet::Text::FontFamily.new(inputs)
  inputs.clear
  paragraph = Garnet::Text::Paragraph.layout("abc سلام xyz", family,
    Garnet::Text::ParagraphStyle.new(size: 24_f32, width: 500_f32, language: "ar"))
  line = paragraph.lines.first
  line.runs.size.should be >= 3
  line.runs.any? { |run| run.run.direction.rtl? && run.run.text.includes?('س') }.should be_true
  arabic_run = line.runs.find { |run| run.run.direction.rtl? }.not_nil!
  arabic_run.run.font.same?(arabic).should be_true
  arabic_run.run.glyphs.first.byte_start.should be > arabic_run.run.glyphs.last.byte_start
  family.fonts.size.should eq(2)
  family.fonts.clear
  family.fonts.size.should eq(2)
end

it "maps visual caret sides back to UTF-8 source offsets" do
  sans, arabic = layout_fonts
  family = Garnet::Text::FontFamily.new([sans.as(Garnet::Text::Font), arabic.as(Garnet::Text::Font)])
  paragraph = Garnet::Text::Paragraph.layout("A אב", family,
    Garnet::Text::ParagraphStyle.new(size: 30_f32, width: 300_f32))
  line = paragraph.lines.first
  left = paragraph.hit_test(0_f32, line.baseline)
  left.byte_offset.should eq(0)
  left.affinity.downstream?.should be_true
  rtl = line.runs.find(&.run.direction.rtl?).not_nil!
  visual_left = paragraph.hit_test(rtl.x + 0.1_f32, line.baseline)
  visual_right = paragraph.hit_test(rtl.x + rtl.width - 0.1_f32, line.baseline)
  visual_left.byte_offset.should be > visual_right.byte_offset
  left_position = paragraph.position(left).not_nil!
  left_position.x.should eq(0_f32)
  paragraph.position(visual_left).not_nil!.x.should be_close(rtl.x, 0.2_f32)
  expect_raises(IndexError) { paragraph.position(Garnet::Text::Caret.new(3, :downstream)) }
  expect_raises(IndexError) { paragraph.position(Garnet::Text::Caret.new(100, :downstream)) }
end

it "honors hard breaks, base-relative alignment, bounds, and limits" do
  sans, _ = layout_fonts
  family = Garnet::Text::FontFamily.new([sans.as(Garnet::Text::Font)])
  style = Garnet::Text::ParagraphStyle.new(size: 20_f32, width: 200_f32, align: :end, base_direction: :ltr)
  paragraph = Garnet::Text::Paragraph.layout("a\nb", family, style)
  paragraph.lines.map(&.text).should eq(["a", "b"])
  paragraph.lines.all? { |line| line.x > 0 }.should be_true
  paragraph.lines.last.top.should eq(paragraph.lines.first.height)
  paragraph.bounds.should_not be_nil
  expect_raises(ArgumentError) { Garnet::Text::ParagraphStyle.new(size: 0_f32, width: 20_f32) }
  expect_raises(ArgumentError) { Garnet::Text::ParagraphStyle.new(size: 20_f32, width: Float32::NAN) }
  expect_raises(ArgumentError) { Garnet::Text::FontFamily.new([] of Garnet::Text::Font) }
end

it "preserves empty hard-break lines and uses explicit line height" do
  sans, _ = layout_fonts
  family = Garnet::Text::FontFamily.new([sans.as(Garnet::Text::Font)])
  paragraph = Garnet::Text::Paragraph.layout("a\r\n\nb", family,
    Garnet::Text::ParagraphStyle.new(size: 10_f32, width: 100_f32, line_height: 20_f32))
  paragraph.lines.map(&.text).should eq(["a", "", "b"])
  paragraph.lines.map(&.byte_start).should eq([0, 3, 4])
  paragraph.height.should eq(60_f32)
  empty = paragraph.lines[1]
  paragraph.position(Garnet::Text::Caret.new(empty.byte_start, :downstream)).not_nil!.x.should eq(empty.x)
end

it "aligns start and end relative to an RTL paragraph" do
  _, arabic = layout_fonts
  family = Garnet::Text::FontFamily.new([arabic.as(Garnet::Text::Font)])
  start = Garnet::Text::Paragraph.layout("سلام", family,
    Garnet::Text::ParagraphStyle.new(20_f32, 200_f32, align: :start))
  finish = Garnet::Text::Paragraph.layout("سلام", family,
    Garnet::Text::ParagraphStyle.new(20_f32, 200_f32, align: :end))
  start.lines.first.x.should be_close(200_f32 - start.lines.first.width, 0.01_f32)
  finish.lines.first.x.should eq(0_f32)
end
