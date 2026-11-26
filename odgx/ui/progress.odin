package ui

import "base:runtime"
import "core:math"
import "core:strings"

// Opens a named, read-only progress bar. A finite value in the inclusive
// range reports determinate progress. Pass nil while the amount is unknown.
// The caller supplies its track, fill, text and any animation as children.
@(deferred_in_out = _progress_end)
progress :: proc(
	cx: ^Context, name: string, value: Maybe(f32), style := Style{},
	min_value: f32 = 0, max_value: f32 = 1, id: Id_Source = nil, loc := #caller_location,
) -> bool {
	assert(min_value < max_value && !math.is_inf(min_value) && !math.is_inf(max_value))
	b := open_box(cx, style, .Progress_Bar, {}, id, loc)
	if b == nil {return false}
	b.name = strings.clone(name, cx.curr.allocator)
	b.range_value.min, b.range_value.max = min_value, max_value
	if current, known := value.?; known {
		assert(current >= min_value && current <= max_value)
		b.range_value.value = current
	} else {
		b.flags += {.Indeterminate}
	}
	return true
}

@(private)
_progress_end :: proc(cx: ^Context, _: string, _: Maybe(f32), _: Style, _: f32, _: f32, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}
