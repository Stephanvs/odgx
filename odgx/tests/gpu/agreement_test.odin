// The backend and the CPU reference implement one shader contract
// independently, so each checks the other: on a whole scene, every channel of
// every pixel must agree within GOLDEN_TOLERANCE.
package gpu_test

import "core:testing"
import "trellis:draw"
import rects "trellis:examples/rects"

@(test)
renderers_agree_on_the_rects_scene :: proc(t: ^testing.T) {
	list: draw.List
	draw.list_init(&list, 64)
	defer draw.list_destroy(&list)
	rects.scene(&list, {480, 320}, 1)
	expect_renderers_agree(t, "rects", &list)
}

@(test)
renderers_agree_on_the_atlas_scenes :: proc(t: ^testing.T) {
	scenes := [?]struct {
		name:  string,
		build: proc() -> draw.List,
	}{{"dark glyph", dark_glyph_scene}, {"light glyph", light_glyph_scene}, {"image", image_scene}}
	for scene in scenes {
		list := scene.build()
		defer draw.list_destroy(&list)
		expect_renderers_agree(t, scene.name, &list)
	}
}
