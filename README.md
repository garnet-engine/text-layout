# Garnet text layout

`require "garnet-text-layout"` composes neutral `Garnet::Text::Font` providers into immutable, drawable paragraphs. It resolves bidi levels with FriBidi, finds Unicode line and grapheme opportunities with libunibreak, segments script/direction/font runs, shapes each run through the selected font, and lowers the result to ordinary Garnet vector meshes.

```crystal
family = Garnet::Text::FontFamily.new([
  latin_font.as(Garnet::Text::Font),
  arabic_font.as(Garnet::Text::Font),
])
paragraph = Garnet::Text::Paragraph.layout(
  "Hello مرحبا from Garnet",
  family,
  Garnet::Text::ParagraphStyle.new(
    size: 24_f32,
    width: 320_f32,
    wrap: :word,
    align: :start,
    language: "ar"
  )
)
entity << Garnet::Graphics::Components::Drawable.new(paragraph.primitive)
```

`Paragraph#lines` returns copied line arrays with logical UTF-8 ranges, top/baseline metrics, visual positioned runs, and advance widths. `bounds` reports ink rather than layout extent. `hit_test(x, y)` maps a visual point to a source `Caret`; `position(caret)` maps a representable cluster edge back to paragraph coordinates and returns nil inside a ligature or other indivisible shaped cluster. Caret offsets always count UTF-8 bytes.

Natural-width measurement checks each hard line as a whole. Lines that fit skip the word-by-word search. Narrow layouts still break at Unicode opportunities and reshape each visible line, keeping an overwide word or grapheme intact.

Word wrapping uses Unicode line opportunities. Grapheme wrapping additionally permits emergency breaks between extended grapheme clusters. Hard CR, LF, CRLF, line-separator and paragraph-separator boundaries create lines without being passed into the shaper. Start/end alignment follows the resolved base direction. Font fallback selects the first provider covering an entire grapheme cluster, so marks and ZWJ sequences are never split across fonts. Arrays supplied by callers and returned by the API are copied.

This shard is sequential and backend-neutral. It depends on the neutral text/vector contracts plus the small FriBidi and libunibreak adapters; it has no renderer, host, scene, ECS, or HarfBuzz dependency. A font provider supplies shaping and Unicode script identification. `garnet-text-harfbuzz` is the first such provider.

Retain the result of `paragraph.primitive` or `paragraph.drawing` across frames.
Each paragraph primitive retains its prepared draws for one tessellation
tolerance, so unchanged text reuses immutable mesh streams and backend uploads.
A new tolerance replaces that bounded preparation cache; previously returned
draws remain valid. Callback changes to a Draw value do not alter cached draws.
Calling `primitive` again intentionally creates a separate preparation owner.

`Paragraph` lays out horizontal text with one style per paragraph. For attributed inline formatting, `RichParagraph` and `RichText.parse_markup` support multi-span rich text with bold, italic (dedicated face via `RichFontSet` or synthetic fallback), colors, font sizes, underline/strikethrough, clickable links (`link_at`, `link_regions`), and inline vector icons. Wrapping reshapes candidate lines for correct boundary shaping and is bounded to 65,536 source bytes, 16,384 break opportunities, 4,096 lines, and 64 fallback fonts.

Install FriBidi, libunibreak, and the native dependencies required by the chosen font provider. On Windows they come from [vcpkg](https://vcpkg.io): `vcpkg install "harfbuzz[core]" fribidi libunibreak --triplet x64-windows`, with `<vcpkg>\installed\x64-windows\lib` on `CRYSTAL_LIBRARY_PATH` and `<vcpkg>\installed\x64-windows\bin` on `PATH`. Run `shards install --local` and `CRYSTAL_CACHE_DIR=/tmp/text-layout-spec crystal spec` from this shard. `scripts/check-composition unit|gl|gles|metal|vulkan` exercises the shared integration.
