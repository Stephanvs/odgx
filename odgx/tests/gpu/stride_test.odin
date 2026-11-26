package gpu_test

import "core:testing"
import "odgx:draw"

// Texture_Upload.stride is in bytes, and the bytes between one row's last texel
// and the next row are no texels. Each case uploads an image of distinct opaque
// texels, its padding filled with a color no texel has, and draws it one texel
// per pixel, so every pixel samples one texel center exactly.
@(test)
an_upload_reads_each_row_at_its_byte_stride :: proc(t: ^testing.T) {
	cases := [?]struct {
		width, stride: int,
	} {
		{1, 4}, // a row with no padding
		{1, 5}, // one byte of padding: no whole texel
		{1, 7},
		{2, 8},
		{2, 9},
		{2, 16}, // two texels of padding
		{3, 12},
		{3, 13},
		{3, 14},
	}
	HEIGHT :: 3
	PADDING :: u8(0xEE)
	texel :: proc(x, y: int) -> [4]u8 {return {u8(40 + 70 * x), u8(30 + 90 * y), 200, 255}}

	for c in cases {
		pixels := make([]u8, c.stride * HEIGHT)
		defer delete(pixels)
		for &b in pixels {b = PADDING}
		for y in 0 ..< HEIGHT {
			for x in 0 ..< c.width {
				value := texel(x, y)
				copy(pixels[y * c.stride + x * 4:][:4], value[:])
			}
		}
		list: draw.List
		draw.list_init(&list, 4)
		defer draw.list_destroy(&list)
		draw.list_reset(&list, {8, 8}, WHITE)
		append(&list.uploads, draw.Texture_Upload{atlas = .Color, page = 0, rect = {0, 0, i32(c.width), HEIGHT}, pixels = pixels, stride = c.stride})
		uv := [4]f32{0, 0, f32(c.width) / COLOR_PAGE, f32(HEIGHT) / COLOR_PAGE}
		draw.push(&list, draw.sprite_instance({{0, 0}, {f32(c.width), HEIGHT}}, uv, 0, WHITE, .Image))

		for renderer in Renderer {
			p := render(t, renderer, &list)
			defer delete(p.img.pixels)
			for y in 0 ..< HEIGHT {
				for x in 0 ..< c.width {
					got := pixel(p, x, y)
					testing.expectf(t, got == texel(x, y), "%v, width %d, stride %d: texel (%d, %d) drew %v, expected %v", renderer, c.width, c.stride, x, y, got, texel(x, y))
				}
			}
		}
	}
}
