package workbench_test

import "core:log"
import "core:testing"
import "core:time"
import "trellis:uitest"

// The cost of a workbench frame while the symbol list scrolls, at 1,000 and at
// 100,000 symbols. Registered as a test only on request, so the default run
// has the four behavior tests. From trellis/:
//
//   odin test examples/workbench_test -collection:trellis=. -o:speed
//       -define:WORKBENCH_BENCH=true -out:build/workbench_bench.exe
WORKBENCH_BENCH :: #config(WORKBENCH_BENCH, false)

when WORKBENCH_BENCH {
	@(test)
	a_frame_of_the_scrolling_symbol_list :: proc(t: ^testing.T) {
		for symbols in ([2]int{1_000, 100_000}) {bench_scrolling(t, symbols)}
	}
}

// Each frame scrolls the list by four rows, so new rows are built and shaped,
// with the frame checks off as in a release build.
bench_scrolling :: proc(t: ^testing.T, symbols: int) {
	f: Fixture
	fixture_init(&f, symbols)
	defer fixture_destroy(&f)
	f.h.cx.desc.checks = false
	step(&f)
	step(&f)

	FRAMES :: 200
	fastest := max(time.Duration)
	start := time.tick_now()
	for _ in 0 ..< FRAMES {
		uitest.scroll(&f.h, {150, 300}, {0, 96})
		frame_start := time.tick_now()
		step(&f)
		fastest = min(fastest, time.tick_since(frame_start))
		free_all(context.temp_allocator)
	}
	mean := time.tick_since(start) / FRAMES
	testing.expect_value(t, f.app.list.top_row, FRAMES * 4)
	log.infof("%d symbols, a 96 px scroll per frame: mean %v, fastest %v per frame", symbols, mean, fastest)
}
