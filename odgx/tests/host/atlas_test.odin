package host_test

import "core:testing"
import "odgx:host"
import "odgx:text"

// The Color atlas a host asks for: the default shape, the shape the
// description gives, and a shape out of range brought into it.
@(test)
the_color_atlas_follows_the_host_description :: proc(t: ^testing.T) {
	Case :: struct {
		pages:     int,
		page_size: i32,
		want:      text.System_Desc,
	}
	cases := [?]Case {
		{0, 0, {mono_page_size = 2048, mono_pages_max = 8, color_page_size = 1024, color_pages_max = 2}},
		{6, 2048, {mono_page_size = 2048, mono_pages_max = 8, color_page_size = 2048, color_pages_max = 6}},
		{100, 8192, {mono_page_size = 2048, mono_pages_max = 8, color_page_size = 4096, color_pages_max = 64}},
		{-1, 16, {mono_page_size = 2048, mono_pages_max = 8, color_page_size = 64, color_pages_max = 1}},
	}
	for c in cases {
		testing.expect_value(t, host.text_desc({color_atlas_pages = c.pages, color_atlas_page_size = c.page_size}), c.want)
	}
}
