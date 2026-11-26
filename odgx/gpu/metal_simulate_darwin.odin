package gpu

when SIMULATE_DEVICE_LOSS {
	// Metal reports a command buffer that a GPU fault ended only when the CPU
	// waits for it, after the call that committed it returned Ok. The next
	// `times` command buffers the Metal backend waits for count as ended that
	// way. Call it from the thread that renders. macOS only.
	simulate_failed_command_buffers :: proc(times: int) {
		simulated_command_failures = max(times, 0)
	}

	// Per thread, so a test on another thread never waits for the failure
	// meant for this one.
	@(private, thread_local)
	simulated_command_failures: int
}
