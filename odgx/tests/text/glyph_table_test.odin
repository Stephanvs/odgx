package text_test

import "base:runtime"
import "core:log"
import "core:mem"
import "core:reflect"
import "core:slice"
import "core:testing"
import "trellis:draw"
import "trellis:text"

// The n-th of a series of distinct keys: Plex glyphs from 1 to 4 px in all four
// phases. Their bitmaps are tiny, so tens of thousands share one atlas page.
tiny_glyph_key :: proc(n: int) -> text.Glyph_Key {
	return {face = 0, id = u32(1 + n / 52), size_q4 = u16(4 + n % 52 / 4), subpx = u8(n % 4), mode = .Coverage}
}

// How one frame answered a run of keys.
Tally :: struct {
	ready, empty, deferred, failed: int,
}

// Asks for tiny_glyph_key(n) for each n from `first` to `first + count - 1`.
ask_tiny :: proc(s: ^text.System, first, count: int) -> (tally: Tally) {
	for n in first ..< first + count {
		_, status := text.glyph(s, tiny_glyph_key(n))
		switch status {
		case .Ready:
			tally.ready += 1
		case .Empty:
			tally.empty += 1
		case .Deferred:
			tally.deferred += 1
		case .Failed:
			tally.failed += 1
		}
	}
	return tally
}

// Every byte of a value, then the elements of each slice it holds.
held_bytes :: proc(v: any, out: ^[dynamic]u8) {
	info := runtime.type_info_base(type_info_of(v.id))
	append(out, ..mem.byte_slice(v.data, info.size))
	#partial switch variant in info.variant {
	case runtime.Type_Info_Struct:
		for i in 0 ..< int(variant.field_count) {
			held_bytes(reflect.struct_field_value(v, reflect.struct_field_at(v.id, i)), out)
		}
	case runtime.Type_Info_Slice:
		raw := (^runtime.Raw_Slice)(v.data)
		append(out, ..mem.byte_slice(raw.data, raw.len * variant.elem_size))
	}
}

@(test)
a_full_glyph_table_makes_room_for_new_glyphs :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {raster_budget = 1000}), text.Error.None)
	defer text.system_destroy(&s)

	text.begin_frame(&s)
	glyph_at_14(&s, "H")
	text.end_frame(&s)

	// 40,000 new glyphs over 40 frames, more than the glyph table holds. Every
	// frame also draws "H". The frame that finds the table full defers the rest
	// of its glyphs, the next frame empties the page, and the deferred glyph is
	// drawn then. No glyph waits two frames, and none fails.
	n := 0
	deferred_at := -1
	fill: for _ in 0 ..< 40 {
		text.begin_frame(&s)
		defer text.end_frame(&s)
		_, h_status := glyph_at_14(&s, "H")
		testing.expect_value(t, h_status, text.Glyph_Status.Ready)
		for placed := 0; placed < 1000; n += 1 {
			_, status := text.glyph(&s, tiny_glyph_key(n))
			#partial switch status {
			case .Ready:
				placed += 1
			case .Deferred:
				testing.expectf(t, deferred_at != n, "new glyph %d was deferred twice", n)
				deferred_at = n
				continue fill
			case .Failed:
				testing.expectf(t, false, "new glyph %d failed", n)
				break fill
			}
		}
	}
	testing.expectf(t, deferred_at >= 0 && n >= 39_000, "the frames drew new glyphs up to %d and deferred the last at %d", n, deferred_at)

	// As the report found it: one glyph of the other atlas, in a new frame.
	text.begin_frame(&s)
	_, status := glyph_at_14(&s, "H", .Color)
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	text.end_frame(&s)
}

@(test)
a_frame_that_overflows_the_glyph_table_keeps_what_it_placed :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {raster_budget = 50_000}), text.Error.None)
	defer text.system_destroy(&s)

	// One frame asks for 45,000 new glyphs, more than the table holds. The
	// ones it cannot hold fail, and the ones it placed stay where they are.
	text.begin_frame(&s)
	first: text.Atlas_Slot
	first_n := -1
	failed := 0
	for n in 0 ..< 45_000 {
		slot, status := text.glyph(&s, tiny_glyph_key(n))
		if status == .Ready && first_n < 0 {first, first_n = slot, n}
		if status == .Failed {failed += 1}
	}
	testing.expectf(t, failed > 0, "a frame of 45,000 glyphs failed none")
	again, status := text.glyph(&s, tiny_glyph_key(first_n))
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	testing.expect_value(t, again, first)
	text.end_frame(&s)

	// The next frame makes room for its own glyphs.
	text.begin_frame(&s)
	_, status = glyph_at_14(&s, "H")
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	_, status = glyph_at_14(&s, "H", .Color)
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	text.end_frame(&s)
}

// The case of finding 1 in review V8b: one page, two sets of 13,000 keys that
// alternate for four frames, then the second set alone up to frame 39. A
// workload that fits is ready within pages_max + 1 + ceil(2n / raster_budget)
// frames after its first frame: 1 + 1 + 1 = 3 here, so from frame 8 on.
@(test)
a_set_that_fits_is_ready_within_the_bound_after_two_sets_alternated :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 1024, mono_pages_max = 1, raster_budget = 50_000}), text.Error.None)
	defer text.system_destroy(&s)

	SET :: 13_000
	for frame in 1 ..= 39 {
		text.begin_frame(&s)
		first := SET if frame % 2 == 0 || frame > 4 else 0
		tally := ask_tiny(&s, first, SET)
		text.end_frame(&s)
		if frame >= 5 + 3 && tally.ready + tally.empty != SET {
			testing.expectf(t, false, "frame %d asked for the second set and got %v", frame, tally)
			return
		}
	}
}

// Rule 1 of the glyph table: an entry and its pixels leave together. 13,000
// glyphs, then 13,000 others that the table cannot hold beside them. Once the
// second set is ready, every inked texel of the page belongs to one of its
// glyphs, and each of its glyphs reads the pixels that a fresh atlas gives it.
@(test)
an_entry_and_its_pixels_leave_together :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	desc := text.System_Desc {
		mono_page_size = 2048,
		mono_pages_max = 1,
		raster_budget  = 50_000,
	}
	s, fresh: text.System
	testing.expect_value(t, text.system_init(&s, &fs, desc), text.Error.None)
	defer text.system_destroy(&s)
	testing.expect_value(t, text.system_init(&fresh, &fs, desc), text.Error.None)
	defer text.system_destroy(&fresh)

	SET :: 13_000
	text.begin_frame(&s)
	ask_tiny(&s, 0, SET)
	text.end_frame(&s)
	for _ in 0 ..< 4 {
		text.begin_frame(&s)
		ask_tiny(&s, SET, SET)
		text.end_frame(&s)
	}

	text.begin_frame(&s)
	defer text.end_frame(&s)
	text.begin_frame(&fresh)
	defer text.end_frame(&fresh)
	size := int(desc.mono_page_size)
	owned := make([]bool, size * size)
	defer delete(owned)
	not_ready, differing := 0, 0
	for n in SET ..< 2 * SET {
		slot, status := text.glyph(&s, tiny_glyph_key(n))
		want, want_status := text.glyph(&fresh, tiny_glyph_key(n))
		if status != want_status {not_ready += 1}
		if status != .Ready || want_status != .Ready {continue}
		at := [2]int{int(slot.uv.x * f32(size) + 0.5), int(slot.uv.y * f32(size) + 0.5)}
		want_at := [2]int{int(want.uv.x * f32(size) + 0.5), int(want.uv.y * f32(size) + 0.5)}
		page := s.mono.pages[slot.page].pixels
		want_page := fresh.mono.pages[want.page].pixels
		for y in 0 ..< int(slot.size.y) {
			row := (at.y + y) * size + at.x
			want_row := (want_at.y + y) * size + want_at.x
			if !slice.equal(page[row:][:int(slot.size.x)], want_page[want_row:][:int(slot.size.x)]) {differing += 1}
			for x in 0 ..< int(slot.size.x) {owned[row + x] = true}
		}
	}
	orphans := 0
	for texel, i in s.mono.pages[0].pixels {
		if texel != 0 && !owned[i] {orphans += 1}
	}
	testing.expect_value(t, not_ready, 0)
	testing.expect_value(t, differing, 0)
	testing.expect_value(t, orphans, 0)
}

// Rule 2 of the glyph table: a lookup that finds its glyph writes nothing to
// the table, as at bb417e5. 10,000 lookups of 2,500 cached glyphs.
@(test)
a_frame_of_cached_lookups_writes_nothing_to_the_glyph_table :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {raster_budget = 50_000}), text.Error.None)
	defer text.system_destroy(&s)

	text.begin_frame(&s)
	ask_tiny(&s, 0, 2500)
	text.end_frame(&s)

	text.begin_frame(&s)
	before, after: [dynamic]u8
	defer delete(before)
	defer delete(after)
	held_bytes(s.mono.glyphs, &before)
	tally: Tally
	for _ in 0 ..< 4 {
		cycle := ask_tiny(&s, 0, 2500)
		tally.ready += cycle.ready
		tally.empty += cycle.empty
	}
	held_bytes(s.mono.glyphs, &after)
	text.end_frame(&s)
	testing.expect_value(t, tally.ready + tally.empty, 10_000)
	testing.expect(t, slice.equal(before[:], after[:]), "a frame of cached lookups wrote to the glyph table")
}

// Rule 3 of the glyph table: a workload that fits gets its glyphs. After 13,000
// other glyphs, the same 24,000 (near the table's limit of 24,576) are asked
// for in every frame from frame 5. The bound, pages_max + 1 + ceil(2n /
// raster_budget) = 1 + 1 + 12 = 14 frames, makes them ready from frame 19, and
// no frame after that uploads anything.
@(test)
a_steady_workload_near_the_limit_converges :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	desc := text.System_Desc {
		mono_page_size = 1024,
		mono_pages_max = 1,
		raster_budget  = 4096,
	}
	STEADY :: 24_000
	OTHER :: 13_000

	// The 24,000 fit a fresh atlas when asked for in this order.
	{
		fresh: text.System
		testing.expect_value(t, text.system_init(&fresh, &fs, {mono_page_size = 1024, mono_pages_max = 1, raster_budget = STEADY}), text.Error.None)
		defer text.system_destroy(&fresh)
		text.begin_frame(&fresh)
		tally := ask_tiny(&fresh, 0, STEADY)
		text.end_frame(&fresh)
		testing.expect_value(t, tally.ready + tally.empty, STEADY)
	}

	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, desc), text.Error.None)
	defer text.system_destroy(&s)
	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)

	for frame in 1 ..= 40 {
		text.begin_frame(&s)
		tally := ask_tiny(&s, STEADY, OTHER) if frame <= 4 else ask_tiny(&s, 0, STEADY)
		uploads := len(list.uploads)
		text.flush_uploads(&s, &list)
		uploads = len(list.uploads) - uploads
		text.end_frame(&s)
		if frame >= 5 + 14 && tally.ready + tally.empty != STEADY {
			testing.expectf(t, false, "frame %d asked for the steady set and got %v", frame, tally)
			return
		}
		if frame > 5 + 14 && uploads != 0 {
			testing.expectf(t, false, "frame %d uploaded %d page rectangles", frame, uploads)
			return
		}
	}
}

// Two sets that do not fit beside each other, asked for in turn in every
// frame: each frame rasterizes much of its set again. None fails for good: the
// set that did not have the last turn is ready within the bound once it is
// asked for alone. Logs what the turns cost, for two budgets.
@(test)
two_sets_that_alternate_never_fail_for_good :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)

	SET :: 13_000
	TURNS :: 120
	for budget in ([?]int{50_000, 256}) {
		s: text.System
		testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 1024, mono_pages_max = 1, raster_budget = budget}), text.Error.None)
		defer text.system_destroy(&s)

		rasterized, ready, deferred, failed := 0, 0, 0, 0
		last: Tally
		for frame in 1 ..= TURNS {
			text.begin_frame(&s)
			last = ask_tiny(&s, SET * (frame % 2), SET)
			if frame > TURNS - 100 {
				rasterized += s.raster_spent
				ready += last.ready + last.empty
				deferred += last.deferred
				failed += last.failed
			}
			text.end_frame(&s)
		}
		log.infof("budget %d, frames %d to %d: %d rasterized, %d ready, %d deferred, %d failed a frame on average; frame %d: %v", budget, TURNS - 99, TURNS, rasterized / 100, ready / 100, deferred / 100, failed / 100, TURNS, last)

		bound := 1 + 1 + (2 * SET + budget - 1) / budget
		for _ in 1 ..= bound {
			text.begin_frame(&s)
			last = ask_tiny(&s, SET, SET)
			text.end_frame(&s)
		}
		testing.expectf(t, last.ready + last.empty == SET, "budget %d: the other set alone, %d frames after the turns: %v", budget, bound, last)
	}
}
