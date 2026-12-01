package text_test

import "core:image"
import "core:image/png"
import "core:testing"
import "odgx:draw"
import "odgx:text"

// A picture of `size` texels, every one `color`, straight alpha.
solid :: proc(t: ^testing.T, size: [2]i32, color: [4]u8, loc := #caller_location) -> text.Picture_Pixels {
	rgba := make([]u8, int(size.x) * int(size.y) * 4)
	defer delete(rgba)
	color := color
	for i := 0; i < len(rgba); i += 4 {copy(rgba[i:][:4], color[:])}
	pixels, err := text.picture_pixels_from_rgba8(rgba, size)
	testing.expect_value(t, err, text.Picture_Error.None, loc = loc)
	return pixels
}

// A system with the embedded fonts and `desc`, for a picture test.
Picture_System :: struct {
	fonts:  text.Font_Set,
	system: text.System,
}

picture_system_init :: proc(t: ^testing.T, p: ^Picture_System, desc := text.System_Desc{}) {
	load_embedded(t, &p.fonts)
	testing.expect_value(t, text.system_init(&p.system, &p.fonts, desc), text.Error.None)
}

picture_system_destroy :: proc(p: ^Picture_System) {
	text.system_destroy(&p.system)
	text.font_set_destroy(&p.fonts)
}

// The texel at (x, y) of Color page `page` as the frame's uploads carry it.
uploaded_texel :: proc(list: ^draw.List, page: draw.Page_Index, x, y: i32) -> (texel: [4]u8, found: bool) {
	for u in list.uploads {
		if u.atlas != .Color || u.page != page {continue}
		if x < u.rect.x || y < u.rect.y || x >= u.rect.x + u.rect.z || y >= u.rect.y + u.rect.w {continue}
		at := int(y - u.rect.y) * u.stride + int(x - u.rect.x) * 4
		return {u.pixels[at], u.pixels[at + 1], u.pixels[at + 2], u.pixels[at + 3]}, true
	}
	return
}

// Each level is the one before halved and rounded to the nearest texel, down
// to one texel: 300 by 200 gives nine levels.
@(test)
the_levels_of_a_picture_halve_with_rounding :: proc(t: ^testing.T) {
	px := solid(t, {300, 200}, {10, 20, 30, 255})
	defer text.picture_pixels_destroy(&px)
	testing.expect_value(t, px.level_count, 9)
	want := [9][2]int{{300, 200}, {150, 100}, {75, 50}, {38, 25}, {19, 13}, {9, 6}, {5, 3}, {2, 2}, {1, 1}}
	for size, k in want {testing.expectf(t, len(px.levels[k]) == 4 * size.x * size.y, "level %d holds %d bytes, want %d", k, len(px.levels[k]), 4 * size.x * size.y)}
	testing.expect_value(t, [4]u8{px.levels[8][0], px.levels[8][1], px.levels[8][2], px.levels[8][3]}, [4]u8{10, 20, 30, 255})
}

// Straight alpha is premultiplied, and a level is the mean of the texels it
// covers: red, green, blue, and white average to 127.5 in each channel.
@(test)
pixels_are_premultiplied_and_each_level_is_the_mean_of_the_one_before :: proc(t: ^testing.T) {
	four := [16]u8{255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255}
	px, err := text.picture_pixels_from_rgba8(four[:], {2, 2})
	defer text.picture_pixels_destroy(&px)
	testing.expect_value(t, err, text.Picture_Error.None)
	testing.expect_value(t, px.level_count, 2)
	testing.expect_value(t, [4]u8{px.levels[1][0], px.levels[1][1], px.levels[1][2], px.levels[1][3]}, [4]u8{128, 128, 128, 255})

	half := [4]u8{255, 0, 0, 128}
	straight, _ := text.picture_pixels_from_rgba8(half[:], {1, 1})
	defer text.picture_pixels_destroy(&straight)
	testing.expect_value(t, [4]u8{straight.levels[0][0], straight.levels[0][1], straight.levels[0][2], straight.levels[0][3]}, [4]u8{128, 0, 0, 128})
	kept, _ := text.picture_pixels_from_rgba8(half[:], {1, 1}, .Premultiplied)
	defer text.picture_pixels_destroy(&kept)
	testing.expect_value(t, [4]u8{kept.levels[0][0], kept.levels[0][1], kept.levels[0][2], kept.levels[0][3]}, [4]u8{255, 0, 0, 128})

	_, short := text.picture_pixels_from_rgba8(half[:3], {1, 1})
	testing.expect_value(t, short, text.Picture_Error.Bad_Size)
	_, empty := text.picture_pixels_from_rgba8(nil, {0, 4})
	testing.expect_value(t, empty, text.Picture_Error.Bad_Size)
	_, wide := text.picture_pixels_from_rgba8(nil, {text.MAX_PICTURE_SIDE + 1, 1})
	testing.expect_value(t, wide, text.Picture_Error.Too_Large)
}

// picture_create takes the levels and leaves the caller's value empty, so a
// later destroy of it frees nothing twice. Size is texels over density.
@(test)
create_takes_the_levels_and_size_is_texels_over_density :: proc(t: ^testing.T) {
	p: Picture_System
	picture_system_init(t, &p)
	defer picture_system_destroy(&p)

	px := solid(t, {300, 200}, {0, 0, 0, 255})
	picture, err := text.picture_create(&p.system, &px)
	testing.expect_value(t, err, text.Picture_Error.None)
	testing.expect_value(t, px.level_count, 0)
	text.picture_pixels_destroy(&px)
	size, ok := text.picture_size(&p.system, picture)
	testing.expect(t, ok)
	testing.expect_value(t, size, [2]f32{300, 200})

	rgba := make([]u8, 300 * 200 * 4)
	defer delete(rgba)
	dense, _ := text.picture_pixels_from_rgba8(rgba, {300, 200}, density = 2)
	retina, _ := text.picture_create(&p.system, &dense)
	size, ok = text.picture_size(&p.system, retina)
	testing.expect_value(t, size, [2]f32{150, 100})

	_, ok = text.picture_size(&p.system, 0)
	testing.expect(t, !ok, "Picture 0 has no size")
	empty: text.Picture_Pixels
	_, empty_err := text.picture_create(&p.system, &empty)
	testing.expect_value(t, empty_err, text.Picture_Error.Bad_Size)
}

// A full table refuses and leaves the caller's levels in place. A destroy
// frees an entry, a new picture there has another handle, and the old handle
// names nothing: every call with it reports Stale or draws nothing.
@(test)
a_full_table_refuses_and_a_destroyed_handle_names_nothing :: proc(t: ^testing.T) {
	p: Picture_System
	picture_system_init(t, &p, {pictures_max = 2})
	defer picture_system_destroy(&p)

	first_px := solid(t, {1, 1}, {255, 0, 0, 255})
	first, _ := text.picture_create(&p.system, &first_px)
	second_px := solid(t, {1, 1}, {0, 255, 0, 255})
	_, second_err := text.picture_create(&p.system, &second_px)
	testing.expect_value(t, second_err, text.Picture_Error.None)
	third_px := solid(t, {1, 1}, {0, 0, 255, 255})
	defer text.picture_pixels_destroy(&third_px)
	third, full := text.picture_create(&p.system, &third_px)
	testing.expect_value(t, full, text.Picture_Error.Table_Full)
	testing.expect_value(t, third, text.Picture(0))
	testing.expect_value(t, third_px.level_count, 1)

	testing.expect_value(t, text.picture_destroy(&p.system, first), text.Picture_Error.None)
	again, again_err := text.picture_create(&p.system, &third_px)
	testing.expect_value(t, again_err, text.Picture_Error.None)
	testing.expect(t, again != first, "the entry's next picture has another handle")

	testing.expect_value(t, text.picture_destroy(&p.system, first), text.Picture_Error.Stale)
	_, sized := text.picture_size(&p.system, first)
	testing.expect(t, !sized, "a destroyed picture has no size")
	text.begin_frame(&p.system)
	_, status := text.picture_sprite(&p.system, first, {target = {10, 10}})
	testing.expect_value(t, status, text.Glyph_Status.Empty)
	replacement := solid(t, {1, 1}, {9, 9, 9, 255})
	defer text.picture_pixels_destroy(&replacement)
	testing.expect_value(t, text.picture_replace(&p.system, first, &replacement), text.Picture_Error.Stale)
	testing.expect_value(t, replacement.level_count, 1)
	testing.expect_value(t, text.picture_destroy(&p.system, 0), text.Picture_Error.None)
}

// An entry's generations run from 1 to 65,535 and never repeat: after its
// last one the entry is retired, and a system of one entry is then full.
@(test)
an_entry_whose_generations_run_out_is_retired :: proc(t: ^testing.T) {
	p: Picture_System
	picture_system_init(t, &p, {pictures_max = 1})
	defer picture_system_destroy(&p)

	texel := [4]u8{1, 2, 3, 255}
	first, last: text.Picture
	for i in 0 ..< 65_535 {
		px, _ := text.picture_pixels_from_rgba8(texel[:], {1, 1})
		picture, err := text.picture_create(&p.system, &px)
		if !testing.expect_value(t, err, text.Picture_Error.None) {return}
		if i == 0 {first = picture}
		last = picture
		text.picture_destroy(&p.system, picture)
	}
	testing.expect_value(t, u32(first), u32(0x0001_0000))
	testing.expect_value(t, u32(last), u32(0xFFFF_0000))
	px, _ := text.picture_pixels_from_rgba8(texel[:], {1, 1})
	defer text.picture_pixels_destroy(&px)
	_, err := text.picture_create(&p.system, &px)
	testing.expect_value(t, err, text.Picture_Error.Table_Full)
}

// A shrunk picture draws from the coarsest level that is still at least the
// drawn size on the axis squeezed less, so the sampler never minifies that
// axis by 2 to 1 or more. Its first level sits at texel (1, 1) of a fresh
// atlas. A picture squeezed far more on one axis takes its level from the
// other and still aliases on that one.
@(test)
the_level_follows_the_drawn_size_on_the_axis_squeezed_less :: proc(t: ^testing.T) {
	Case :: struct {
		size:   [2]i32,
		target: [2]f32,
		uv:     [4]f32, // in texels of the page
	}
	cases := [?]Case {
		{{1000, 500}, {100, 50}, {1, 1, 126, 64}}, // level 3: 125 by 63
		{{1000, 500}, {400, 200}, {1, 1, 501, 251}}, // level 1
		{{1000, 500}, {600, 300}, {1, 1, 1001, 501}}, // level 0
		{{1000, 1000}, {1000, 10}, {1, 1, 1001, 1001}}, // level 0: x is not squeezed at all
		{{1000, 1000}, {100, 10}, {1, 1, 126, 126}}, // level 3, from x
		{{2048, 2048}, {1000, 1000}, {1, 1, 513, 513}}, // level 1 is 1024, more than a page holds: level 2
	}
	for c in cases {
		p: Picture_System
		picture_system_init(t, &p)
		px := solid(t, c.size, {200, 100, 50, 255})
		picture, _ := text.picture_create(&p.system, &px)
		text.begin_frame(&p.system)
		sprite, status := text.picture_sprite(&p.system, picture, {target = c.target})
		testing.expect_value(t, status, text.Glyph_Status.Ready)
		testing.expectf(t, sprite.uv * 1024 == c.uv, "%v drawn at %v: uv %v, want %v", c.size, c.target, sprite.uv * 1024, c.uv)
		picture_system_destroy(&p)
	}
}

// New pixels take a new place on the atlas, and the old texels stay where
// they were: a slot's texels never change.
@(test)
replaced_pixels_take_a_new_slot_and_leave_the_old_one_as_it_was :: proc(t: ^testing.T) {
	p: Picture_System
	picture_system_init(t, &p)
	defer picture_system_destroy(&p)
	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)

	red := solid(t, {2, 2}, {255, 0, 0, 255})
	picture, _ := text.picture_create(&p.system, &red)
	text.begin_frame(&p.system)
	before, _ := text.picture_sprite(&p.system, picture, {target = {2, 2}})
	testing.expect_value(t, before.uv * 1024, [4]f32{1, 1, 3, 3})
	text.end_frame(&p.system)

	green := solid(t, {2, 2}, {0, 255, 0, 255})
	testing.expect_value(t, text.picture_replace(&p.system, picture, &green), text.Picture_Error.None)
	testing.expect_value(t, green.level_count, 0)
	text.begin_frame(&p.system)
	after, _ := text.picture_sprite(&p.system, picture, {target = {2, 2}})
	testing.expect_value(t, after.uv * 1024, [4]f32{5, 1, 7, 3})
	draw.list_reset(&list, {8, 8}, {})
	text.atlas_mark_all_dirty(&p.system)
	text.flush_uploads(&p.system, &list)
	old, _ := uploaded_texel(&list, 0, 1, 1)
	testing.expect_value(t, old, [4]u8{255, 0, 0, 255})
	new, _ := uploaded_texel(&list, 0, 5, 1)
	testing.expect_value(t, new, [4]u8{0, 255, 0, 255})
	// The padding repeats the edge: the texel left of the new pixels is green.
	padding, _ := uploaded_texel(&list, 0, 4, 1)
	testing.expect_value(t, padding, [4]u8{0, 255, 0, 255})
}

// A frame copies pictures until its budget is spent; one copy may pass it.
// The rest wait for the next frame, which the frame asks for.
@(test)
the_picture_budget_defers_to_the_next_frame :: proc(t: ^testing.T) {
	p: Picture_System
	picture_system_init(t, &p, {picture_budget_texels = 100})
	defer picture_system_destroy(&p)
	a_px := solid(t, {16, 16}, {255, 0, 0, 255})
	b_px := solid(t, {16, 16}, {0, 0, 255, 255})
	a, _ := text.picture_create(&p.system, &a_px)
	b, _ := text.picture_create(&p.system, &b_px)

	text.begin_frame(&p.system)
	_, first := text.picture_sprite(&p.system, a, {target = {16, 16}})
	_, second := text.picture_sprite(&p.system, b, {target = {16, 16}})
	testing.expect_value(t, first, text.Glyph_Status.Ready)
	testing.expect_value(t, second, text.Glyph_Status.Deferred)
	text.end_frame(&p.system)
	text.begin_frame(&p.system)
	_, next := text.picture_sprite(&p.system, b, {target = {16, 16}})
	testing.expect_value(t, next, text.Glyph_Status.Ready)
}

// Fifty thumbnails of 256 px drawn at 96 px use level 1, 128 px, which takes
// 130 px with its padding: seven by seven, 49 fit one 1024 page, and the 50th
// opens the second page. With one page the 50th is Failed in the first frame,
// which is refilling the atlas, so no frame is asked for. Drawn at their full
// 256 px, two pages hold 18 (three by three each) and 32 are Failed.
@(test)
fifty_thumbnails_and_what_the_color_atlas_holds :: proc(t: ^testing.T) {
	Case :: struct {
		pages:  int,
		target: f32,
		ready:  int,
		on_second_page: int,
	}
	cases := [?]Case{{2, 96, 50, 1}, {1, 96, 49, 0}, {2, 256, 18, 9}, {6, 256, 50, 9}}
	for c in cases {
		p: Picture_System
		picture_system_init(t, &p, {color_pages_max = c.pages})
		pictures: [50]text.Picture
		for &picture, i in pictures {
			px := solid(t, {256, 256}, {u8(i), 0, 0, 255})
			picture, _ = text.picture_create(&p.system, &px)
		}
		text.begin_frame(&p.system)
		ready, failed, second := 0, 0, 0
		for picture in pictures {
			sprite, status := text.picture_sprite(&p.system, picture, {target = {c.target, c.target}})
			switch status {
			case .Ready:
				ready += 1
				if sprite.page == 1 {second += 1}
			case .Failed:
				failed += 1
			case .Deferred, .Empty:
			}
		}
		testing.expectf(t, ready == c.ready && failed == 50 - c.ready && second == c.on_second_page, "%d pages at %v px: %d Ready, %d Failed, %d on page 1; want %d, %d, %d", c.pages, c.target, ready, failed, second, c.ready, 50 - c.ready, c.on_second_page)
		picture_system_destroy(&p)
	}
}

// A page reset gives the next picture the slot of the last one. An Image of
// the new picture is then the same 64 bytes as one of the old, and the frame
// hash still tells the frames apart, through the atlas generation the uploads
// write into the list.
@(test)
a_page_reset_changes_the_frame_hash_of_byte_identical_instances :: proc(t: ^testing.T) {
	p: Picture_System
	picture_system_init(t, &p, {color_page_size = 64, color_pages_max = 1})
	defer picture_system_destroy(&p)
	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)
	a_px := solid(t, {60, 60}, {255, 0, 0, 255})
	b_px := solid(t, {60, 60}, {0, 0, 255, 255})
	a, _ := text.picture_create(&p.system, &a_px)
	b, _ := text.picture_create(&p.system, &b_px)

	frame :: proc(s: ^text.System, list: ^draw.List, picture: text.Picture) -> (draw.Instance, text.Glyph_Status, u64) {
		text.begin_frame(s)
		defer text.end_frame(s)
		draw.list_reset(list, {60, 60}, {})
		sprite, status := text.picture_sprite(s, picture, {target = {60, 60}})
		inst := draw.sprite_instance({{0, 0}, {60, 60}}, sprite.uv, sprite.page, {255, 255, 255, 255}, .Image)
		if status == .Ready {draw.push(list, inst)}
		text.flush_uploads(s, list)
		return inst, status, draw.list_hash(list)
	}
	first, first_status, first_hash := frame(&p.system, &list, a)
	testing.expect_value(t, first_status, text.Glyph_Status.Ready)
	testing.expect_value(t, list.atlas_generation, u64(0))
	_, waiting, _ := frame(&p.system, &list, b)
	testing.expect_value(t, waiting, text.Glyph_Status.Deferred)
	reset, reset_status, reset_hash := frame(&p.system, &list, b)
	testing.expect_value(t, reset_status, text.Glyph_Status.Ready)
	testing.expect_value(t, list.atlas_generation, u64(1))
	testing.expect_value(t, reset, first)
	testing.expect(t, reset_hash != first_hash, "a frame after a page reset hashes like the frame before it")
	texel, _ := uploaded_texel(&list, 0, 30, 30)
	testing.expect_value(t, texel, [4]u8{0, 0, 255, 255})
}

// A 4 by 2 PNG whose texels are all (200, 100, 50, 128), straight alpha.
@(private = "file")
four_by_two_png :: proc(t: ^testing.T, channels := 4, depth := 8, values: []u16 = nil) -> [dynamic]u8 {
	img := image.Image{width = 4, height = 2, channels = channels, depth = depth}
	if values == nil {
		for _ in 0 ..< 8 {append(&img.pixels, 200, 100, 50, 128)}
	} else {
		resize(&img.pixels, len(values) * 2)
		copy(img.pixels[:], ([^]u8)(raw_data(values))[:len(values) * 2])
	}
	defer delete(img.pixels)
	out: [dynamic]u8
	testing.expect_value(t, png.save_to_buffer(&out, &img), nil)
	return out
}

// A PNG decodes into premultiplied levels. Its header is checked against the
// limits before anything is inflated: a header that claims 9,000 texels a
// side is Too_Large even when no image data follows it.
@(test)
a_png_decodes_and_its_header_is_checked_before_anything_is_inflated :: proc(t: ^testing.T) {
	bytes := four_by_two_png(t)
	defer delete(bytes)
	px, err := text.picture_pixels_from_png(bytes[:])
	testing.expect_value(t, err, text.Picture_Error.None)
	testing.expect_value(t, px.size, [2]i32{4, 2})
	testing.expect_value(t, px.level_count, 3)
	testing.expect_value(t, [4]u8{px.levels[0][0], px.levels[0][1], px.levels[0][2], px.levels[0][3]}, [4]u8{100, 50, 25, 128})
	text.picture_pixels_destroy(&px)

	_, small_side := text.picture_pixels_from_png(bytes[:], limits = {max_side = 3})
	testing.expect_value(t, small_side, text.Picture_Error.Too_Large)
	_, small_file := text.picture_pixels_from_png(bytes[:], limits = {max_bytes = len(bytes) - 1})
	testing.expect_value(t, small_file, text.Picture_Error.Too_Large)
	_, empty := text.picture_pixels_from_png(nil)
	testing.expect_value(t, empty, text.Picture_Error.Png_Invalid)
	_, not_png := text.picture_pixels_from_png(transmute([]u8)string("GIF89a, not a PNG at all, and long enough"))
	testing.expect_value(t, not_png, text.Picture_Error.Png_Invalid)

	// The signature and the IHDR chunk alone, its width set to 9,000.
	header := make([]u8, 33)
	defer delete(header)
	copy(header, bytes[:33])
	header[16], header[17], header[18], header[19] = 0, 0, 0x23, 0x28
	_, claimed := text.picture_pixels_from_png(header)
	testing.expect_value(t, claimed, text.Picture_Error.Too_Large)
	header[18], header[19] = 0, 4
	_, truncated := text.picture_pixels_from_png(header)
	testing.expect_value(t, truncated, text.Picture_Error.Png_Invalid)
}

// A grey PNG becomes opaque grey, and 16-bit channels round to 8 bits:
// 0x4000 is 64.25 steps of 8 bits and 0x40FF is 64.74, so they give 64 and 65,
// where their low bytes are 0 and 255 and their high bytes both 64.
@(test)
grey_and_sixteen_bit_pngs_become_rgba8 :: proc(t: ^testing.T) {
	grey_values := [8]u8{0, 51, 102, 153, 204, 255, 7, 9}
	img := image.Image{width = 4, height = 2, channels = 1, depth = 8}
	append(&img.pixels, ..grey_values[:])
	defer delete(img.pixels)
	grey_png: [dynamic]u8
	defer delete(grey_png)
	testing.expect_value(t, png.save_to_buffer(&grey_png, &img), nil)
	grey, grey_err := text.picture_pixels_from_png(grey_png[:])
	defer text.picture_pixels_destroy(&grey)
	testing.expect_value(t, grey_err, text.Picture_Error.None)
	testing.expect_value(t, [4]u8{grey.levels[0][4], grey.levels[0][5], grey.levels[0][6], grey.levels[0][7]}, [4]u8{51, 51, 51, 255})

	wide := [24]u16{}
	wide[0], wide[1], wide[2] = 0xFFFF, 0x4000, 0
	wide[3], wide[4], wide[5] = 0x40FF, 0, 0xFFFF
	bytes := four_by_two_png(t, 3, 16, wide[:])
	defer delete(bytes)
	deep, deep_err := text.picture_pixels_from_png(bytes[:])
	defer text.picture_pixels_destroy(&deep)
	testing.expect_value(t, deep_err, text.Picture_Error.None)
	testing.expect_value(t, [8]u8{deep.levels[0][0], deep.levels[0][1], deep.levels[0][2], deep.levels[0][3], deep.levels[0][4], deep.levels[0][5], deep.levels[0][6], deep.levels[0][7]}, [8]u8{255, 64, 0, 255, 65, 0, 255, 255})
}
