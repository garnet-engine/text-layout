require "garnet-text"
require "fribidi"
require "unibreak"
require "./garnet-text-layout/rich_text"

module Garnet::Text
  enum WrapMode
    Word
    Grapheme
  end

  enum TextAlign
    Start
    Center
    End
  end

  enum CaretAffinity
    Upstream
    Downstream
  end

  record Caret, byte_offset : Int32, affinity : CaretAffinity
  record CaretPosition, x : Float32, top : Float32, height : Float32, baseline : Float32

  struct ParagraphStyle
    getter size : Float32
    getter width : Float32
    getter wrap : WrapMode
    getter align : TextAlign
    getter base_direction : Direction?
    getter language : String
    getter line_height : Float32?

    def initialize(@size, @width, @wrap = WrapMode::Word, @align = TextAlign::Start,
                   @base_direction : Direction? = nil, @language = "und", @line_height : Float32? = nil)
      raise ArgumentError.new("Paragraph size and width must be finite and positive") unless size.finite? && size > 0 && size <= 4096 && width.finite? && width > 0
      raise ArgumentError.new("Paragraph language must be ASCII within 63 bytes") unless language.ascii_only? && language.bytesize <= 63
      if height = line_height
        raise ArgumentError.new("Line height must be finite and positive") unless height.finite? && height > 0
      end
      raise ArgumentError.new("Paragraph layout is horizontal") if base_direction.try { |direction| direction.ttb? || direction.btt? }
    end
  end

  # Selects fonts in priority order for shaping a text segment.
  class FontFamily
    @fonts : Array(Font)

    def initialize(fonts : Enumerable(Font))
      @fonts = fonts.to_a.dup
      raise ArgumentError.new("A font family needs at least one font") if @fonts.empty?
      raise ArgumentError.new("Font fallback limit exceeded") if @fonts.size > 64
    end

    def fonts : Array(Font)
      @fonts.dup
    end

    # Returns the first font covering every character in *text*, falling back to the first font.
    def font_for(text : String) : Font
      @fonts.find { |font| text.each_char.all? { |char| font.supports?(char) } } || @fonts.first
    end

    protected def metrics(size : Float32) : Tuple(Float32, Float32)
      ascent = @fonts.max_of { |font| font.metrics.as(Metrics).ascender }*size
      descent = @fonts.max_of { |font| font.metrics.as(Metrics).descender + font.metrics.as(Metrics).line_gap }*size
      {ascent, descent}
    end
  end

  class PositionedRun
    getter run : GlyphRun
    getter x : Float32
    getter baseline : Float32
    getter byte_start : Int32

    def initialize(@run, @x, @baseline, @byte_start)
    end

    def width : Float32
      run.advance_x.abs.to_f32
    end

    protected def caret(local_x : Float32) : Caret
      glyph = run.glyphs.min_by? do |item|
        left, right = {item.x, item.x + item.advance_x}.minmax
        local_x < left ? left - local_x : (local_x > right ? local_x - right : 0_f32)
      end
      return Caret.new(byte_start, CaretAffinity::Downstream) unless glyph
      midpoint = glyph.x + glyph.advance_x/2
      logical_start = byte_start + glyph.byte_start
      logical_end = byte_start + glyph.byte_end
      choose_start = run.direction.rtl? ? local_x >= midpoint : local_x < midpoint
      choose_start ? Caret.new(logical_start, CaretAffinity::Downstream) : Caret.new(logical_end, CaretAffinity::Upstream)
    end
  end

  class Line
    getter text : String
    getter byte_start : Int32
    getter byte_end : Int32
    getter x : Float32
    getter top : Float32
    getter baseline : Float32
    getter width : Float32
    getter height : Float32
    getter runs : Array(PositionedRun)

    def initialize(@text, @byte_start, @byte_end, @x, @top, @baseline, @width, @height, runs : Enumerable(PositionedRun))
      @runs = runs.to_a.dup
    end

    def runs : Array(PositionedRun)
      @runs.dup
    end
  end

  class Paragraph
    getter text : String
    getter style : ParagraphStyle
    @lines : Array(Line)

    private record Segment, chars : Range(Int32, Int32), level : UInt8, script : String, font : Font
    private record HardRange, first : Int32, last : Int32

    # Lays out horizontal UTF-8 *text* using *family* and *style*.
    #
    # Caret offsets refer to bytes in the original string. Raises `ArgumentError`
    # for invalid UTF-8, input exceeding 65,536 bytes, or more than 4,096 lines.
    def self.layout(text : String, family : FontFamily, style : ParagraphStyle) : Paragraph
      new(text, family, style)
    end

    private def initialize(@text, @family : FontFamily, @style)
      raise ArgumentError.new("Paragraph input must be valid UTF-8 within 65536 bytes") unless text.valid_encoding? && text.bytesize <= 65_536
      @lines = [] of Line
      y = 0_f32
      hard_ranges(text).each do |hard|
        source = text.byte_slice(hard.first, hard.last - hard.first)
        wrap_ranges(source).each do |range|
          value = source.byte_slice(range.begin, range.end - range.begin)
          line = shape_line(value, hard.first + range.begin, y)
          @lines << line
          y += line.height
          raise ArgumentError.new("Paragraph line limit exceeded") if @lines.size > 4096
        end
      end
    end

    def lines : Array(Line)
      @lines.dup
    end

    def width : Float32
      @lines.max_of?(&.width) || 0_f32
    end

    def height : Float32
      @lines.sum(&.height.to_f64).to_f32
    end

    def bounds : Tuple(Float64, Float64, Float64, Float64)?
      result = nil.as(Tuple(Float64, Float64, Float64, Float64)?)
      @lines.each do |line|
        line.runs.each do |positioned|
          next unless box = positioned.run.bounds
          box = {box[0] + positioned.x, box[1] + positioned.baseline,
                 box[2] + positioned.x, box[3] + positioned.baseline}
          result = if old = result
                     { {old[0], box[0]}.min, {old[1], box[1]}.min,
                      {old[2], box[2]}.max, {old[3], box[3]}.max }
                   else
                     box
                   end
        end
      end
      result
    end

    def hit_test(x : Float32, y : Float32) : Caret
      raise ArgumentError.new("Hit position must be finite") unless x.finite? && y.finite?
      line = @lines.min_by { |item| (y - item.baseline).abs }
      return Caret.new(line.byte_start, CaretAffinity::Downstream) if line.runs.empty?
      run = line.runs.min_by do |item|
        left, right = item.x, item.x + item.width
        x < left ? left - x : (x > right ? x - right : 0_f32)
      end
      run.caret(x - run.x)
    end

    # Maps a source caret back into paragraph coordinates. A byte offset inside
    # a shaped cluster has no representable caret and returns nil.
    def position(caret : Caret) : CaretPosition?
      offset = caret.byte_offset
      raise IndexError.new unless 0 <= offset <= text.bytesize && boundary?(offset)
      fallback = nil.as(CaretPosition?)
      @lines.each do |line|
        if line.runs.empty? && line.byte_start == offset
          return CaretPosition.new(line.x, line.top, line.height, line.baseline)
        end
        line.runs.each do |positioned|
          positioned.run.glyphs.each do |glyph|
            left = positioned.x + glyph.x
            right = left + glyph.advance_x
            first_x, last_x = positioned.run.direction.rtl? ? {right, left} : {left, right}
            first = positioned.byte_start + glyph.byte_start
            last = positioned.byte_start + glyph.byte_end
            if first == offset
              value = CaretPosition.new(first_x, line.top, line.height, line.baseline)
              return value if caret.affinity.downstream?
              fallback ||= value
            end
            if last == offset
              value = CaretPosition.new(last_x, line.top, line.height, line.baseline)
              return value if caret.affinity.upstream?
              fallback ||= value
            end
          end
        end
      end
      fallback
    end

    def primitive(paint : Garnet::Color | Graphics::Gradient | Graphics::ImagePattern = Garnet::Color::WHITE) : Graphics::Primitive
      ParagraphPrimitive.new(self, paint)
    end

    def drawing(paint : Garnet::Color | Graphics::Gradient | Graphics::ImagePattern = Garnet::Color::WHITE) : Graphics::Drawing
      Graphics::Drawing.record { |recorder| recorder.draw(primitive(paint)) }
    end

    @placed = {} of Tuple(Garnet::Color | Graphics::Gradient | Graphics::ImagePattern, Int32) => Array(Graphics::Draw)

    protected def each_draw(paint, tolerance : Float64, &block : Graphics::Draw ->)
      key = {paint, ::Math.log2(tolerance).floor.to_i.clamp(-30, 30)}
      unless cached = @placed[key]?
        @placed.clear if @placed.size >= 8
        cached = [] of Graphics::Draw
        @lines.each do |line|
          line.runs.each do |positioned|
            positioned.run.primitive(paint).each_draw(tolerance) do |draw|
              positions = draw.mesh.positions.to_a
              idx = 0
              while idx + 1 < positions.size
                positions[idx] += positioned.x
                positions[idx + 1] += positioned.baseline
                idx += 2
              end
              mesh = draw.mesh.with_positions(Graphics::Stream(Float32).new(positions))
              cached << Graphics::Draw.new(mesh, draw.material)
            end
          end
        end
        @placed[key] = cached
      end
      cached.each { |draw| block.call(Graphics::Draw.new(draw.mesh, draw.material)) }
    end

    private def hard_ranges(value : String) : Array(HardRange)
      ranges = [] of HardRange
      first = byte = 0
      skip_lf = false
      value.each_char do |char|
        size = char.bytesize
        if char == '\n' && skip_lf
          first = byte + size
          skip_lf = false
        elsif char == '\r' || char == '\n' || char == '\u2028' || char == '\u2029'
          ranges << HardRange.new(first, byte)
          first = byte + size
          skip_lf = char == '\r'
        else
          skip_lf = false
        end
        byte += size
      end
      ranges << HardRange.new(first, value.bytesize)
      ranges
    end

    private def wrap_ranges(source : String) : Array(Range(Int32, Int32))
      return [0...0] if source.empty?
      candidates = Unibreak::LineBreaks.new(source, style.language).offsets
      raise ArgumentError.new("Paragraph break opportunity limit exceeded") if candidates.size > 16_384
      if style.wrap.grapheme?
        candidates = (candidates + Unibreak::GraphemeBreaks.new(source, style.language).offsets).sort.uniq
      end
      # A UI label first measures its natural width. If the entire line
      # fits, shaping every successively longer prefix is unnecessary.
      return [0...source.bytesize] if candidates.size == 1 || measure(source) <= style.width

      result = [] of Range(Int32, Int32)
      first = index = 0
      while index < candidates.size
        # Keep the cursor at the first unused break. Take at least one
        # word (or grapheme), even when it is wider than the line.
        start = index
        while index < candidates.size
          break if measure(source.byte_slice(first, candidates[index] - first)) > style.width
          index += 1
        end
        index += 1 if index == start
        last = candidates[index - 1]
        result << (first...last)
        first = last
      end
      result
    end

    private def measure(source : String) : Float32
      runs, width, _base = shape_runs(source)
      width
    end

    private def shape_line(source : String, byte_start : Int32, y : Float32) : Line
      shaped, width, base = shape_runs(source)
      ascent, descent = @family.metrics(style.size)
      line_height = style.line_height || ascent + descent
      x = case style.align
          when .center? then (style.width - width)/2
          when .end?    then base.rtl? ? 0_f32 : style.width - width
          else               base.rtl? ? style.width - width : 0_f32
          end
      baseline = y + ascent + (line_height - ascent - descent)/2
      positioned = [] of PositionedRun
      shaped.each do |entry|
        run, first = entry
        positioned << PositionedRun.new(run, x, baseline, byte_start + first)
        x += run.advance_x.abs.to_f32
      end
      line_x = positioned.first?.try(&.x) || x
      Line.new(source, byte_start, byte_start + source.bytesize, line_x, y, baseline, width, line_height, positioned)
    end

    private def shape_runs(source : String) : Tuple(Array(Tuple(GlyphRun, Int32)), Float32, Direction)
      requested = style.base_direction.try { |value| value.rtl? ? FriBidi::BaseDirection::RTL : FriBidi::BaseDirection::LTR } || FriBidi::BaseDirection::Auto
      bidi = FriBidi::Paragraph.new(source, requested)
      base = bidi.base_direction.rtl? ? Direction::RTL : Direction::LTR
      return {[] of Tuple(GlyphRun, Int32), 0_f32, base} if source.empty?
      chars = [] of Tuple(Char, Int32, Int32, UInt8, String)
      primary = @family.fonts.first
      byte = index = 0
      source.each_char do |char|
        last = byte + char.bytesize
        script = primary.script(char) || "Zyyy"
        chars << {char, byte, last, bidi.level(index), script}
        byte = last
        index += 1
      end
      resolved = chars.map(&.[4])
      previous = nil.as(String?)
      resolved.each_with_index do |script, i|
        if common_script?(script)
          resolved[i] = previous if previous
        else
          previous = script
        end
      end
      following = nil.as(String?)
      (resolved.size - 1).downto(0) do |i|
        if common_script?(resolved[i])
          resolved[i] = following || "Latn"
        else
          following = resolved[i]
        end
      end
      fonts = Array(Font).new(chars.size, primary)
      cluster_first = char_index = 0
      Unibreak::GraphemeBreaks.new(source, style.language).offsets.each do |last|
        font = @family.font_for(source.byte_slice(cluster_first, last - cluster_first))
        while char_index < chars.size && chars[char_index][1] < last
          fonts[char_index] = font
          char_index += 1
        end
        cluster_first = last
      end
      segments = [] of Segment
      first = 0
      (1..chars.size).each do |i|
        if i == chars.size || chars[i][3].odd? != chars[first][3].odd? || resolved[i] != resolved[first] || !fonts[i].same?(fonts[first])
          segments << Segment.new(first...i, chars[first][3], resolved[first], fonts[first])
          first = i
        end
      end
      visual = bidi.visual_indices
      rank = Array(Int32).new(chars.size, 0)
      visual.each_with_index { |logical, visual_index| rank[logical] = visual_index }
      segments.sort_by! { |segment| segment.chars.min_of { |i| rank[i] } }
      output = segments.map do |segment|
        first_byte = chars[segment.chars.begin][1]
        end_byte = chars[segment.chars.end - 1][2]
        value = source.byte_slice(first_byte, end_byte - first_byte)
        direction = segment.level.odd? ? Direction::RTL : Direction::LTR
        {segment.font.shape(value, style.size, direction, segment.script, style.language).as(GlyphRun), first_byte}
      end
      width = output.sum { |entry| entry[0].advance_x.abs.to_f64 }.to_f32
      {output, width, base}
    end

    private def common_script?(script : String) : Bool
      script == "Zyyy" || script == "Zinh" || script == "Zzzz"
    end

    private def boundary?(offset : Int32) : Bool
      offset == text.bytesize || text.byte_at(offset) & 0xc0 != 0x80
    end

    private class ParagraphPrimitive < Graphics::Primitive
      @prepared_tolerance : Float64? = nil
      @prepared = [] of Graphics::Draw

      def initialize(@paragraph : Paragraph, @paint : Garnet::Color | Graphics::Gradient | Graphics::ImagePattern)
      end

      def each_draw(&block : Graphics::Draw ->)
        each_draw(0.1, &block)
      end

      def each_draw(tolerance : Float64, &block : Graphics::Draw ->)
        # Paragraph and paint are immutable. Keep one preparation profile so
        # repeated frames reuse the same streams and native upload cache entries.
        # A changed output scale replaces this bounded cache, without mutating
        # any meshes already retained by another drawing or renderer.
        if @prepared_tolerance != tolerance
          prepared = [] of Graphics::Draw
          @paragraph.each_draw(@paint, tolerance) { |draw| prepared << draw }
          @prepared = prepared
          @prepared_tolerance = tolerance
        end
        @prepared.each { |draw| block.call(draw) }
      end
    end
  end
end
