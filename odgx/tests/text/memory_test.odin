package text_test

import "core:mem"
import "core:testing"
import "trellis:text"

// Passes every call to `backing`, except that allocations fail while `failing`
// is set.
Failing_Allocator :: struct {
	backing: mem.Allocator,
	failing: bool,
}

failing_allocator :: proc(a: ^Failing_Allocator) -> mem.Allocator {
	return {procedure = failing_allocator_proc, data = a}
}

failing_allocator_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	a := (^Failing_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if a.failing {return nil, .Out_Of_Memory}
	}
	return a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
shaping_after_init_needs_no_allocation_that_can_fail :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	failing := Failing_Allocator{backing = context.allocator}
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, allocator = failing_allocator(&failing)), text.Error.None)
	defer text.system_destroy(&s)

	failing.failing = true
	text.begin_frame(&s)
	run := text.shape_cached(&s, "Hello", .Ui)
	testing.expect(t, run != nil, "shape_cached returned nil once the allocator failed")
	if run != nil {expect_slice(t, glyph_ids(run^), []u32{40, 9, 18, 18, 21})}
	text.end_frame(&s)
}

@(test)
nothing_allocates_after_system_init :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, allocator = mem.tracking_allocator(&tracking)), text.Error.None)
	defer text.system_destroy(&s)

	after_init := tracking.total_allocation_count
	context.allocator = mem.tracking_allocator(&tracking)
	frames := [?]string{"Hello", "world, again", "Quartz 0123 ~"}
	statuses: [3]text.Glyph_Status
	for str in frames {
		text.begin_frame(&s)
		for font in ([?]text.Font{.Ui, .Ui_Semibold, .Mono}) {
			run := text.shape_cached(&s, str, font)
			if run == nil {continue}
			for g in run.glyphs {
				for mode, i in text.Raster_Mode {
					key, _ := text.glyph_key_for(g, 14, 0.25, mode)
					_, statuses[i] = text.glyph(&s, key)
				}
			}
		}
		text.end_frame(&s)
	}
	testing.expect_value(t, tracking.total_allocation_count - after_init, 0)
	// The last glyph asked for, Lilex's "~", in Coverage, Sdf, and Color.
	testing.expect_value(t, statuses, [3]text.Glyph_Status{.Ready, .Ready, .Ready})
}

@(test)
a_failed_raster_is_never_cached_as_empty :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	failing := Failing_Allocator{backing = context.allocator}
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, allocator = failing_allocator(&failing)), text.Error.None)
	defer text.system_destroy(&s)

	text.begin_frame(&s)
	run := text.shape_cached(&s, "H", .Ui)
	key, _ := text.glyph_key_for(run.glyphs[0], 14, 0, .Coverage)
	text.end_frame(&s)

	failing.failing = true
	text.begin_frame(&s)
	_, status := text.glyph(&s, key)
	testing.expect(t, status != .Empty, "H was Empty while the allocator failed")
	text.end_frame(&s)

	failing.failing = false
	text.begin_frame(&s)
	_, status = text.glyph(&s, key)
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	text.end_frame(&s)
}

@(test)
a_string_asked_for_many_times_in_a_full_frame_is_shaped_once :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {shape_cache_max = 1}), text.Error.None)
	defer text.system_destroy(&s)

	text.begin_frame(&s)
	first := text.shape_cached(&s, "first", .Ui)
	second := text.shape_cached(&s, "second", .Ui)
	testing.expect(t, first != nil && second != nil)
	for _ in 0 ..< 10_000 {
		again := text.shape_cached(&s, "second", .Ui)
		if again != second {
			testing.expectf(t, false, "a repeated request for \"second\" returned %p, the first %p", again, second)
			break
		}
	}
	testing.expect(t, text.shape_cached(&s, "first", .Ui) != nil)
	text.end_frame(&s)
}

@(test)
an_empty_string_is_an_empty_run :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
	defer text.system_destroy(&s)

	text.begin_frame(&s)
	run := text.shape_cached(&s, "", .Ui)
	testing.expect(t, run != nil)
	if run != nil {
		testing.expect_value(t, len(run.glyphs), 0)
		testing.expect_value(t, run.byte_len, 0)
		testing.expect_value(t, run.width_em, 0)
	}
	testing.expect(t, text.shape_cached(&s, "", .Ui) == run)
	text.end_frame(&s)
}
