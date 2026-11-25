package platform_test

import "core:testing"
import "odgx:platform"

// The rule a window's display link follows at each callback. No display link
// runs in an SSH session, so the link itself is a check for a person (section 3
// of docs/plan.md).
@(test)
a_display_link_stops_itself_after_eight_unused_refreshes :: proc(t: ^testing.T) {
	testing.expect_value(t, platform.REFRESH_IDLE_CALLBACKS, 8)

	// A waiting request is answered, and the count of unused refreshes restarts.
	testing.expect_value(t, platform.refresh_callback_rule(1, 0, 0), platform.Refresh_Callback{answer = true})
	testing.expect_value(t, platform.refresh_callback_rule(5, 3, 6), platform.Refresh_Callback{answer = true})

	// With every request answered, each refresh counts as unused.
	testing.expect_value(t, platform.refresh_callback_rule(1, 1, 0), platform.Refresh_Callback{unused = 1})
	testing.expect_value(t, platform.refresh_callback_rule(1, 1, 6), platform.Refresh_Callback{unused = 7})

	// The eighth unused refresh in a row stops the link.
	testing.expect_value(t, platform.refresh_callback_rule(1, 1, 7), platform.Refresh_Callback{unused = 8, stop = true})
	testing.expect_value(t, platform.refresh_callback_rule(0, 0, 7), platform.Refresh_Callback{unused = 8, stop = true})

	// A link the main thread has not stopped yet goes on asking, and its count
	// stays where it is.
	testing.expect_value(t, platform.refresh_callback_rule(1, 1, 8), platform.Refresh_Callback{unused = 8, stop = true})
	testing.expect_value(t, platform.refresh_callback_rule(2, 1, 8), platform.Refresh_Callback{answer = true})
}
