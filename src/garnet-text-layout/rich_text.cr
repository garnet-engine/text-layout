module Garnet::Text
  # Inline formatting overrides for a `RichSpan`.
  struct SpanStyle
    getter color : Garnet::Color?
    getter size : Float32?
    getter? bold : Bool
    getter? italic : Bool
    getter? underline : Bool
    getter? strikethrough : Bool
    getter link : String?

    def initialize(@color : Garnet::Color? = nil, size : Number? = nil,
                   @bold : Bool = false, @italic : Bool = false,
                   @underline : Bool = false, @strikethrough : Bool = false,
                   @link : String? = nil)
      @size = size.try(&.to_f32)
      if sz = @size
        raise ArgumentError.new("Span font size must be finite and positive") unless sz.finite? && sz > 0 && sz <= 4096
      end
    end

    def with(*, color : Garnet::Color? = @color, size : Float32? = @size,
             bold : Bool = @bold, italic : Bool = @italic,
             underline : Bool = @underline, strikethrough : Bool = @strikethrough,
             link : String? = @link) : self
      self.class.new(color: color, size: size, bold: bold, italic: italic,
        underline: underline, strikethrough: strikethrough, link: link)
    end
  end

  # One attributed run of text or an inline vector icon in a `RichParagraph`.
  struct RichSpan
    getter text : String
    getter style : SpanStyle
    getter icon : Vector::Path?
    getter icon_size : Float32?
    getter icon_color : Garnet::Color?
    getter icon_name : String?

    def initialize(@text : String = "", @style : SpanStyle = SpanStyle.new,
                   @icon : Vector::Path? = nil, icon_size : Number? = nil,
                   @icon_color : Garnet::Color? = nil, @icon_name : String? = nil)
      @icon_size = icon_size.try(&.to_f32)
    end

    def self.icon(path : Vector::Path, size : Number? = nil, color : Garnet::Color? = nil,
                  *, link : String? = nil, name : String? = nil) : self
      new("", SpanStyle.new(link: link), icon: path, icon_size: size, icon_color: color, icon_name: name)
    end

    def icon? : Bool
      !@icon.nil?
    end
  end

  # Font families and optional named inline icons used by `RichParagraph`.
  class RichFontSet
    getter regular : FontFamily
    getter bold : FontFamily?
    getter italic : FontFamily?
    getter bold_italic : FontFamily?
    getter icons : Hash(String, Vector::Path)

    def initialize(@regular : FontFamily, @bold : FontFamily? = nil,
                   @italic : FontFamily? = nil, @bold_italic : FontFamily? = nil,
                   icons : Hash(String, Vector::Path) = {} of String => Vector::Path)
      @icons = icons.dup
    end

    def resolve(bold : Bool, italic : Bool) : Tuple(FontFamily, Bool, Bool)
      if bold && italic
        if bi = @bold_italic
          return {bi, false, false}
        end
        if b = @bold
          return {b, false, true}
        end
        if it = @italic
          return {it, true, false}
        end
        {@regular, true, true}
      elsif bold
        (b = @bold) ? {b, false, false} : {@regular, true, false}
      elsif italic
        (it = @italic) ? {it, false, false} : {@regular, false, true}
      else
        {@regular, false, false}
      end
    end
  end

  # One laid-out text run or inline icon inside a `RichLine`.
  class RichPositionedRun
    getter span : RichSpan
    getter run : GlyphRun?
    getter x : Float32
    getter baseline : Float32
    getter width : Float32
    getter ascent : Float32
    getter descent : Float32
    getter size : Float32
    getter? synthetic_bold : Bool
    getter? synthetic_italic : Bool

    def initialize(@span, @run, @x, @baseline, @width, @ascent, @descent, @size,
                   @synthetic_bold = false, @synthetic_italic = false)
    end

    def top : Float32
      @baseline - @ascent
    end

    def height : Float32
      @ascent + @descent
    end
  end

  # One visual line of laid-out rich text runs.
  class RichLine
    getter x : Float32
    getter top : Float32
    getter baseline : Float32
    getter width : Float32
    getter height : Float32
    @runs : Array(RichPositionedRun)

    def initialize(@x, @top, @baseline, @width, @height, runs : Enumerable(RichPositionedRun))
      @runs = runs.to_a.dup
    end

    def runs : Array(RichPositionedRun)
      @runs.dup
    end
  end

  # Lightweight markup parser for attributed rich text spans:
  # `<b>`, `<i>`, `<u>`, `<s>`, `<color=#rrggbb[aa]>`, `<size=N>`,
  # `<link=target>`, and self-closing `<icon=name/>`.
  module RichText
    def self.parse_markup(markup : String, icons : Hash(String, Vector::Path)? = nil) : Array(RichSpan)
      spans = [] of RichSpan
      stack = [SpanStyle.new]
      buf = IO::Memory.new
      idx = 0
      while idx < markup.bytesize
        byte = markup.byte_at(idx)
        if byte == '\\'.ord && idx + 1 < markup.bytesize
          buf.write_byte(markup.byte_at(idx + 1))
          idx += 2
        elsif byte == '<'.ord
          close = markup.byte_index('>'.ord, idx + 1)
          if close
            flush_buffer(buf, stack.last, spans)
            tag = markup.byte_slice(idx + 1, close - idx - 1).strip
            apply_tag(tag, stack, spans, icons)
            idx = close + 1
          else
            buf.write_byte(byte)
            idx += 1
          end
        else
          buf.write_byte(byte)
          idx += 1
        end
      end
      flush_buffer(buf, stack.last, spans)
      spans
    end

    def self.parse_hex_color(value : String) : Garnet::Color?
      hex = value.lstrip('#')
      return unless hex.size == 6 || hex.size == 8
      r = hex[0, 2].to_i?(16) || return
      g = hex[2, 2].to_i?(16) || return
      b = hex[4, 2].to_i?(16) || return
      a = hex.size == 8 ? (hex[6, 2].to_i?(16) || return) : 255
      Garnet::Color.new(srgb_to_linear(r), srgb_to_linear(g), srgb_to_linear(b), a / 255_f32)
    end

    private def self.srgb_to_linear(channel : Int32) : Float32
      v = channel / 255_f32
      (v <= 0.04045_f32 ? v / 12.92_f32 : ((v + 0.055_f32) / 1.055_f32) ** 2.4_f32).to_f32
    end

    private def self.flush_buffer(buf : IO::Memory, style : SpanStyle, spans : Array(RichSpan)) : Nil
      text = buf.to_s
      return if text.empty?
      spans << RichSpan.new(text, style)
      buf.clear
    end

    private def self.apply_tag(tag : String, stack : Array(SpanStyle), spans : Array(RichSpan),
                               icons : Hash(String, Vector::Path)?) : Nil
      if tag.starts_with?('/')
        stack.pop if stack.size > 1
        return
      end
      clean = tag.rstrip('/').strip
      if clean.starts_with?("icon=")
        emit_icon_tag(clean[5..].strip, stack.last, spans, icons)
        return
      end
      current = stack.last
      next_style = derive_style(clean, current)
      stack << next_style if next_style
    end

    private def self.emit_icon_tag(name : String, style : SpanStyle, spans : Array(RichSpan),
                                   icons : Hash(String, Vector::Path)?) : Nil
      path = icons.try(&.[name]?)
      return unless path
      spans << RichSpan.new("", style, icon: path, icon_size: style.size, icon_color: style.color, icon_name: name)
    end

    private def self.derive_style(tag : String, current : SpanStyle) : SpanStyle?
      case tag
      when "b", "bold"          then current.with(bold: true)
      when "i", "italic"        then current.with(italic: true)
      when "u", "underline"     then current.with(underline: true)
      when "s", "strike", "del" then current.with(strikethrough: true)
      else                           derive_param_style(tag, current)
      end
    end

    private def self.derive_param_style(tag : String, current : SpanStyle) : SpanStyle?
      if tag.starts_with?("color=")
        color = parse_hex_color(tag[6..].strip)
        color ? current.with(color: color) : nil
      elsif tag.starts_with?("size=")
        sz = tag[5..].strip.to_f32?
        sz && sz.finite? && sz > 0 ? current.with(size: sz) : nil
      elsif tag.starts_with?("link=")
        target = tag[5..].strip
        target.empty? ? nil : current.with(link: target, underline: true)
      end
    end
  end

  # Attributed multi-span paragraph supporting inline bold/italic/color/size,
  # underline/strikethrough, clickable links, and inline vector icons.
  class RichParagraph
    private record Atom, span : RichSpan, run : GlyphRun?, width : Float32,
      ascent : Float32, descent : Float32, size : Float32,
      synthetic_bold : Bool, synthetic_italic : Bool, newline : Bool

    getter style : ParagraphStyle
    getter spans : Array(RichSpan)
    @lines : Array(RichLine)

    def self.layout(spans : Indexable(RichSpan), fonts : RichFontSet | FontFamily,
                    style : ParagraphStyle) : RichParagraph
      font_set = fonts.is_a?(RichFontSet) ? fonts : RichFontSet.new(fonts)
      new(spans.to_a, font_set, style)
    end

    def self.from_markup(markup : String, fonts : RichFontSet | FontFamily,
                         style : ParagraphStyle) : RichParagraph
      font_set = fonts.is_a?(RichFontSet) ? fonts : RichFontSet.new(fonts)
      layout(RichText.parse_markup(markup, font_set.icons), font_set, style)
    end

    private def initialize(@spans : Array(RichSpan), @fonts : RichFontSet, @style : ParagraphStyle)
      atoms = build_atoms
      @lines = wrap_atoms(atoms)
    end

    def lines : Array(RichLine)
      @lines.dup
    end

    def plain_text : String
      @spans.map(&.text).join
    end

    def width : Float32
      @lines.max_of?(&.width) || 0_f32
    end

    def height : Float32
      @lines.sum(&.height.to_f64).to_f32
    end

    # Returns the link target at paragraph-local *(x, y)*, or `nil`.
    def link_at(x : Float32, y : Float32) : String?
      @lines.each do |line|
        next unless y >= line.top && y < line.top + line.height
        line.runs.each do |positioned|
          target = positioned.span.style.link
          next unless target
          return target if x >= positioned.x && x < positioned.x + positioned.width
        end
      end
      nil
    end

    # Returns `{target, x, y, width, height}` rectangles for every laid-out link run.
    def link_regions : Array(Tuple(String, Float32, Float32, Float32, Float32))
      regions = [] of Tuple(String, Float32, Float32, Float32, Float32)
      @lines.each do |line|
        line.runs.each do |positioned|
          if target = positioned.span.style.link
            regions << {target, positioned.x, line.top, positioned.width, line.height}
          end
        end
      end
      regions
    end

    def drawing(default_color : Garnet::Color = Garnet::Color::WHITE,
                link_color : Garnet::Color = Garnet::Color.new(0.25_f32, 0.55_f32, 0.95_f32, 1_f32)) : Graphics::Drawing
      Graphics::Drawing.record do |canvas|
        @lines.each do |line|
          line.runs.each do |positioned|
            draw_run(canvas, positioned, default_color, link_color)
          end
        end
      end
    end

    private def draw_run(canvas : Graphics::Recorder, positioned : RichPositionedRun,
                         default_color : Garnet::Color, link_color : Garnet::Color) : Nil
      span = positioned.span
      color = span.style.color || (span.style.link ? link_color : default_color)
      if icon = span.icon
        draw_icon(canvas, positioned, icon, span.icon_color || color)
      elsif run = positioned.run
        draw_glyph_run(canvas, positioned, run, color)
      end
      draw_decorations(canvas, positioned, color)
    end

    private def draw_icon(canvas : Graphics::Recorder, positioned : RichPositionedRun,
                          path : Vector::Path, color : Garnet::Color) : Nil
      bounds = path.bounds || return
      bx, by, br, bb = bounds.map(&.to_f32)
      bw, bh = br - bx, bb - by
      return unless bw > 0 && bh > 0
      target = positioned.width
      scale = {target / bw, target / bh}.min
      icon_y = positioned.baseline - target * 0.85_f32
      canvas.save do
        canvas.translate(positioned.x + (target - bw * scale) * 0.5_f32, icon_y + (target - bh * scale) * 0.5_f32)
        canvas.scale(scale, scale)
        canvas.translate(-bx, -by)
        canvas.fill(path, color)
      end
    end

    private def draw_glyph_run(canvas : Graphics::Recorder, positioned : RichPositionedRun,
                               run : GlyphRun, color : Garnet::Color) : Nil
      prim = run.primitive(color)
      canvas.save do
        canvas.translate(positioned.x, positioned.baseline)
        if positioned.synthetic_italic?
          canvas.transform(Garnet::Math::Mat4.new(StaticArray[
            1_f32, 0_f32, 0_f32, 0_f32,
            -0.22_f32, 1_f32, 0_f32, 0_f32,
            0_f32, 0_f32, 1_f32, 0_f32,
            0_f32, 0_f32, 0_f32, 1_f32,
          ]))
        end
        canvas.draw(prim)
        if positioned.synthetic_bold?
          canvas.translate(positioned.size * 0.045_f32, 0_f32)
          canvas.draw(prim)
        end
      end
    end

    private def draw_decorations(canvas : Graphics::Recorder, positioned : RichPositionedRun,
                                 color : Garnet::Color) : Nil
      return if positioned.width <= 0
      thickness = {positioned.size * 0.07_f32, 1_f32}.max
      if positioned.span.style.underline?
        y = positioned.baseline + thickness * 1.3_f32
        canvas.fill(Vector::Path.build { |pen| pen.rect(positioned.x, y, positioned.width, thickness) }, color)
      end
      if positioned.span.style.strikethrough?
        y = positioned.baseline - positioned.ascent * 0.35_f32
        canvas.fill(Vector::Path.build { |pen| pen.rect(positioned.x, y, positioned.width, thickness) }, color)
      end
    end

    private def build_atoms : Array(Atom)
      atoms = [] of Atom
      @spans.each do |span|
        if span.icon?
          sz = span.icon_size || span.style.size || @style.size
          atoms << Atom.new(span, nil, sz, sz * 0.85_f32, sz * 0.15_f32, sz, false, false, false)
        else
          append_text_atoms(span, atoms)
        end
      end
      atoms
    end

    private def append_text_atoms(span : RichSpan, atoms : Array(Atom)) : Nil
      size = span.style.size || @style.size
      family, syn_bold, syn_italic = @fonts.resolve(span.style.bold?, span.style.italic?)
      ascent, descent = family.metrics(size)
      parts = span.text.split('\n', remove_empty: false)
      parts.each_with_index do |part, part_idx|
        if part_idx > 0
          atoms << Atom.new(span, nil, 0_f32, ascent, descent, size, syn_bold, syn_italic, true)
        end
        next if part.empty?
        tokenize_chunks(part).each do |chunk|
          font = family.font_for(chunk)
          script = font.script(chunk.chars.first) || "Latn"
          shaped = font.shape(chunk, size, Direction::LTR, script, @style.language)
          chunk_span = RichSpan.new(chunk, span.style)
          atoms << Atom.new(chunk_span, shaped, shaped.advance_x.abs.to_f32, ascent, descent, size, syn_bold, syn_italic, false)
        end
      end
    end

    private def tokenize_chunks(source : String) : Array(String)
      breaks = @style.wrap.grapheme? ? Unibreak::GraphemeBreaks.new(source, @style.language).offsets : Unibreak::LineBreaks.new(source, @style.language).offsets
      chunks = [] of String
      first = 0
      breaks.each do |last|
        next if last <= first
        chunks << source.byte_slice(first, last - first)
        first = last
      end
      chunks << source.byte_slice(first, source.bytesize - first) if first < source.bytesize
      chunks
    end

    private def wrap_atoms(atoms : Array(Atom)) : Array(RichLine)
      lines = [] of RichLine
      current = [] of Atom
      current_width = 0_f32
      y = 0_f32
      atoms.each do |atom|
        if atom.newline
          line = finalize_line(current, y)
          lines << line
          y += line.height
          current.clear
          current_width = 0_f32
        elsif !current.empty? && current_width + atom.width > @style.width
          line = finalize_line(current, y)
          lines << line
          y += line.height
          current = [atom]
          current_width = atom.width
        else
          current << atom
          current_width += atom.width
        end
      end
      lines << finalize_line(current, y) if !current.empty? || lines.empty?
      lines
    end

    private def finalize_line(atoms : Array(Atom), y : Float32) : RichLine
      default_ascent, default_descent = @fonts.regular.metrics(@style.size)
      ascent = atoms.max_of?(&.ascent) || default_ascent
      descent = atoms.max_of?(&.descent) || default_descent
      natural_height = ascent + descent
      line_height = if lh = @style.line_height
                      {lh, natural_height}.max
                    else
                      natural_height
                    end
      total_width = atoms.sum(&.width.to_f64).to_f32
      start_x = case @style.align
                when .center? then (@style.width - total_width) * 0.5_f32
                when .end?    then @style.width - total_width
                else               0_f32
                end
      baseline = y + ascent + (line_height - natural_height) * 0.5_f32
      cursor = start_x
      positioned = atoms.map do |atom|
        run = RichPositionedRun.new(atom.span, atom.run, cursor, baseline, atom.width,
          atom.ascent, atom.descent, atom.size, atom.synthetic_bold, atom.synthetic_italic)
        cursor += atom.width
        run
      end
      RichLine.new(start_x, y, baseline, total_width, line_height, positioned)
    end
  end
end
