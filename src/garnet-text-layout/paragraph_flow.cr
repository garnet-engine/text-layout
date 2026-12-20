module Garnet::Text
  # Common Unicode boundaries and direction rules for plain and attributed text.
  module ParagraphFlow
    private record HardRange, first : Int32, last : Int32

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

    private def resolve_bidi(source)
      requested = style.base_direction.try { |value| value.rtl? ? FriBidi::BaseDirection::RTL : FriBidi::BaseDirection::LTR } || FriBidi::BaseDirection::Auto
      bidi = FriBidi::Paragraph.new(source, requested)
      base = bidi.base_direction.rtl? ? Direction::RTL : Direction::LTR
      {bidi, base}
    end

    private def line_origin(width, base)
      case style.align
      when .center? then (style.width - width)/2
      when .end?    then base.rtl? ? 0_f32 : style.width - width
      else               base.rtl? ? style.width - width : 0_f32
      end
    end

    private def resolve_scripts(resolved : Array(String)) : Nil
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
    end

    private def common_script?(script : String) : Bool
      script == "Zyyy" || script == "Zinh" || script == "Zzzz"
    end
  end
end
