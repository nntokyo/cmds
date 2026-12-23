#if canImport(Metal)
/// The GPU side of `VTMetalRenderer`: libghostty's `shaders.metal` for what the own engine draws, with blending in the
/// screen's own space (`alpha-blending = native`) and sRGB colours shown as Display P3, its defaults on macOS.
/// Compiled when the first renderer is made (SwiftPM does not build `.metal` files for `swift test`).
enum VTMetalShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // Laid out as VTMetalRenderer.Uniforms.
    struct Uniforms {
      float2 screen_size;
      float2 cell_size;
      float2 padding;
      ushort2 grid_size;
      ushort2 cursor_pos;
      uchar4 cursor_text;
      uchar4 background;
      float min_contrast;
      uint cursor_cells;
      uint extends;
    };
    constant uint LEFT = 1, RIGHT = 2, TOP = 4, BOTTOM = 8, ONLY_SCREEN = 16, ONLY_CELLS = 32;

    // Laid out as VTMetalRenderer.Instance.
    struct Instance {
      ushort2 position;
      ushort2 size;
      short2 bearings;
      ushort2 cell;
      uchar4 color;
      uint flags;
    };
    constant uint COLOR_ATLAS = 1, KEEPS_COLOR = 2, IS_CURSOR = 4;

    // D50-adapted sRGB to XYZ, and XYZ to Display P3.
    constant float3x3 sRGB_XYZ = transpose(float3x3(
      0.4360747, 0.3850649, 0.1430804,
      0.2225045, 0.7168786, 0.0606169,
      0.0139322, 0.0971045, 0.7141733));
    constant float3x3 XYZ_DP3 = transpose(float3x3(
      2.40414768,-0.99010704,-0.39759019,
     -0.84239098, 1.79905954, 0.01597023,
      0.04838763,-0.09752546, 1.27393636));
    constant float3x3 sRGB_DP3 = XYZ_DP3 * sRGB_XYZ;

    float3 linearize(float3 c) {
      return mix(pow((c + 0.055) / 1.055, 2.4), c / 12.92, float3(c <= 0.04045));
    }
    float3 unlinearize(float3 c) {
      return mix(pow(c, 1.0 / 2.4) * 1.055 - 0.055, c * 12.92, float3(c <= 0.0031308));
    }

    // An sRGB colour as linear Display P3, not premultiplied.
    float4 load(uchar4 color) {
      float4 c = float4(color) / 255.0;
      return float4(sRGB_DP3 * linearize(c.rgb), c.a);
    }
    // As the screen takes it: gamma encoded, premultiplied.
    float4 encode(float4 linear) {
      return float4(unlinearize(linear.rgb) * linear.a, linear.a);
    }

    float luminance(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
    float contrast(float3 a, float3 b) {
      float x = luminance(a), y = luminance(b);
      return (max(x, y) + 0.05) / (min(x, y) + 0.05);
    }

    struct ScreenVertex { float4 position [[position]]; };

    // One triangle over the whole target.
    vertex ScreenVertex screen_vertex(uint id [[vertex_id]]) {
      return { float4(id == 2 ? 3.0 : -1.0, id == 0 ? -3.0 : 1.0, 1.0, 1.0) };
    }

    fragment float4 background_fragment(ScreenVertex in [[stage_in]], constant Uniforms& u [[buffer(1)]],
                                        const device uchar4* cells [[buffer(2)]]) {
      float4 screen = u.extends & ONLY_CELLS ? float4(0) : encode(load(u.background));
      if (u.extends & ONLY_SCREEN) return screen;
      int2 at = int2(floor((in.position.xy - u.padding) / u.cell_size));
      int2 last = int2(u.grid_size) - 1;
      if ((at.x < 0 && !(u.extends & LEFT)) || (at.x > last.x && !(u.extends & RIGHT)) || (at.y < 0 && !(u.extends & TOP))
          || (at.y > last.y && !(u.extends & BOTTOM)) || any(last < 0)) return screen;
      at = clamp(at, int2(0), last);
      uchar4 cell = cells[at.y * u.grid_size.x + at.x];
      if (cell.a == 0) return screen;
      float4 color = encode(load(cell));
      return color + screen * (1.0 - color.a);
    }

    struct GlyphVertex {
      float4 position [[position]];
      float2 texture;
      float4 color [[flat]];
      uint flags [[flat]];
    };

    vertex GlyphVertex glyph_vertex(uint id [[vertex_id]], uint index [[instance_id]],
                                    const device Instance* glyphs [[buffer(0)]], constant Uniforms& u [[buffer(1)]],
                                    const device uchar4* cells [[buffer(2)]]) {
      Instance in = glyphs[index];
      float2 corner = float2(id & 1, id >> 1);
      // The bearings are from the cell's bottom left to the glyph's top left.
      float2 offset = float2(in.bearings.x, u.cell_size.y - in.bearings.y);
      float2 at = u.padding + u.cell_size * float2(in.cell) + offset + float2(in.size) * corner;

      float4 color = load(in.color);
      if (u.min_contrast > 1.0 && !(in.flags & KEEPS_COLOR)) {
        float4 cell = load(cells[in.cell.y * u.grid_size.x + in.cell.x]);
        float3 behind = mix(load(u.background).rgb, cell.rgb, cell.a);
        // Faint text counts by its colour times its alpha, as libghostty's (premultiplied) does.
        if (contrast(color.rgb * color.a, behind) < u.min_contrast) {
          color = contrast(float3(1), behind) > contrast(float3(0), behind) ? float4(1) : float4(0, 0, 0, 1);
        }
      }
      bool under_cursor = in.cell.y == u.cursor_pos.y && in.cell.x >= u.cursor_pos.x
        && uint(in.cell.x) < uint(u.cursor_pos.x) + u.cursor_cells;
      if (under_cursor && !(in.flags & IS_CURSOR)) color = load(u.cursor_text);

      GlyphVertex out;
      out.position = float4(at.x / u.screen_size.x * 2.0 - 1.0, 1.0 - at.y / u.screen_size.y * 2.0, 0.0, 1.0);
      out.texture = float2(in.position) + float2(in.size) * corner;
      out.color = encode(color);
      out.flags = in.flags;
      return out;
    }

    fragment float4 glyph_fragment(GlyphVertex in [[stage_in]], texture2d<float> grayscale [[texture(0)]],
                                   texture2d<float> color [[texture(1)]]) {
      constexpr sampler pixels(coord::pixel, address::clamp_to_edge, filter::nearest);
      if (!(in.flags & COLOR_ATLAS)) return in.color * grayscale.sample(pixels, in.texture).r;
      // The atlas has what `encode` gives: gamma encoded Display P3, premultiplied. (libghostty samples it as linear
      // and encodes it again, which darkens the edges.)
      return color.sample(pixels, in.texture);
    }

    // Laid out as VTMetalRenderer.ImageInstance: x, y, width and height in pixels, on the grid and in the image.
    struct ImageInstance {
      float4 place;
      float4 source;
    };

    struct ImageVertex {
      float4 position [[position]];
      float2 texture;
    };

    vertex ImageVertex image_vertex(uint id [[vertex_id]], uint index [[instance_id]],
                                    const device ImageInstance* images [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
      ImageInstance in = images[index];
      float2 corner = float2(id & 1, id >> 1);
      float2 at = u.padding + in.place.xy + in.place.zw * corner;
      return { float4(at.x / u.screen_size.x * 2.0 - 1.0, 1.0 - at.y / u.screen_size.y * 2.0, 0.0, 1.0),
               in.source.xy + in.source.zw * corner };
    }

    // Images are sRGB and premultiplied. (libghostty shows their values as Display P3, so with colours too strong.)
    fragment float4 image_fragment(ImageVertex in [[stage_in]], texture2d<float> image [[texture(0)]]) {
      constexpr sampler smooth(coord::pixel, address::clamp_to_edge, filter::linear);
      float4 color = image.sample(smooth, in.texture);
      if (color.a == 0.0) return float4(0);
      return encode(float4(sRGB_DP3 * linearize(color.rgb / color.a), color.a));
    }
    """
}
#endif
