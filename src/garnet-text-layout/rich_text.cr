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
    include ParagraphFlow

    private record Face, owner : Int32, font : Font, script : String, level : UInt8

    private record Atom, span : RichSpan, run : GlyphRun?, width : Float32,
      ascent : Float32, descent : Float32, size : Float32,
      synthetic_bold : Bool, synthetic_italic : Bool, first : Int32, last : Int32, break_after : Bool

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
      @lines = [] of RichLine
      source, owners = logical_text
      hard_ranges(source).each do |range|
        part = source.byte_slice(range.first, range.last - range.first)
        bidi, base = resolve_bidi(part)
        atoms = build_atoms(part, owners, range.first, bidi)
        wrap_atoms(atoms, bidi, base)
      end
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

    # A single logical stream lets punctuation and line breaks see through
    # markup. Inline icons participate as neutral object replacements.
    private def logical_text
      owners = [] of Int32
      source = String.build do |io|
        @spans.each_with_index do |span, index|
          value = span.icon? ? "\uFFFC" : span.text
          unless value.valid_encoding? && value.bytesize <= 65_536 - owners.size
            raise ArgumentError.new("Paragraph input must be valid UTF-8 within 65536 bytes")
          end
          io << value
          value.bytesize.times { owners << index }
        end
      end
      {source, owners}
    end

    private def build_atoms(source, owners, offset, bidi)
      atoms = [] of Atom
      return atoms if source.empty?
      breaks = Unibreak::LineBreaks.new(source, style.language).offsets
      raise ArgumentError.new("Paragraph break opportunity limit exceeded") if breaks.size > 16_384
      stops = breaks.to_set
      primary = @fonts.regular.fonts.first
      scripts = source.chars.map { |char| primary.script(char) || "Zyyy" }
      resolve_scripts(scripts)

      # A cluster belongs to the span of its first character, even if markup
      # falls between a base and a combining mark.
      first = cursor = 0
      pending = nil.as(Face?)
      Unibreak::GraphemeBreaks.new(source, style.language).offsets.each do |last|
        byte = bidi.byte_offset(cursor)
        next if last <= byte
        owner = owners[offset + byte]
        span = @spans[owner]
        family = @fonts.resolve(span.style.bold?, span.style.italic?)[0]
        font = family.font_for(source.byte_slice(byte, last - byte))
        face = Face.new(owner, font, scripts[cursor], bidi.level(cursor))
        if pending && pending != face
          atoms << shape_atom(source, bidi, pending, first, cursor, false)
          first = cursor
        end
        while bidi.byte_offset(cursor) < last
          cursor += 1
        end
        if style.wrap.grapheme? || stops.includes?(last) || last == source.bytesize
          atoms << shape_atom(source, bidi, face, first, cursor, true)
          first = cursor
          pending = nil
        else
          pending = face
        end
      end
      atoms
    end

    private def shape_atom(source, bidi, face, first, last, break_after) : Atom
      span = @spans[face.owner]
      size = span.style.size || style.size
      if span.icon?
        size = span.icon_size || size
        return Atom.new(span, nil, size, size * 0.85_f32, size * 0.15_f32, size, false, false, first, last, break_after)
      end
      family, bold, italic = @fonts.resolve(span.style.bold?, span.style.italic?)
      ascent, descent = family.metrics(size)
      byte = bidi.byte_offset(first)
      chunk = source.byte_slice(byte, bidi.byte_offset(last) - byte)
      direction = face.level.odd? ? Direction::RTL : Direction::LTR
      run = face.font.shape(chunk, size, direction, face.script, style.language)
      Atom.new(RichSpan.new(chunk, span.style), run, run.advance_x.abs.to_f32,
        ascent, descent, size, bold, italic, first, last, break_after)
    end

    private def wrap_atoms(atoms, bidi, base)
      start = word = 0
      width = next_width = 0_f32
      atoms.each_with_index do |atom, index|
        next_width += atom.width
        next unless atom.break_after
        if word > start && width + next_width > style.width
          append_line(atoms[start...word], bidi, base)
          start = word
          width = 0_f32
        end
        width += next_width
        next_width = 0_f32
        word = index + 1
      end
      append_line(atoms[start..], bidi, base)
    end

    # Reorder after wrapping, using levels from the entire hard paragraph.
    # Glyphs inside a run are already in visual order from the font provider.
    private def visual_order(atoms, bidi)
      return atoms if atoms.size < 2 || atoms.all? { |atom| bidi.level(atom.first).zero? }
      first = atoms.first.first
      count = atoms.last.last - first
      rank = Array(Int32).new(count, 0)
      bidi.visual_indices(first, count).each_with_index { |logical, visual| rank[logical - first] = visual }
      atoms.sort_by! { |atom| (atom.first...atom.last).min_of { |i| rank[i - first] } }
    end

    private def append_line(atoms, bidi, base)
      raise ArgumentError.new("Paragraph line limit exceeded") if @lines.size >= 4096
      y = @lines.last?.try { |line| line.top + line.height } || 0_f32
      @lines << finalize_line(visual_order(atoms, bidi), y, base)
    end

    private def finalize_line(atoms : Array(Atom), y : Float32, base : Direction) : RichLine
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
      start_x = line_origin(total_width, base)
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
