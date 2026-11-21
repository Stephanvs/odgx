package ui

// Opens the trigger of a disclosure. A click, Enter or Space toggles expanded
// before its children run. Build the trigger's face inside this scope, then
// build its panel as a sibling when expanded. Each trigger in an accordion
// can use its own application-owned value.
@(deferred_in_out = _check_end)
disclosure :: proc(
	cx: ^Context, name: string, expanded: ^bool, signal: ^Signal,
	style := Style{}, disabled := false, take_focus := false, id: Id_Source = nil, loc := #caller_location,
) -> bool {
	b := open_control(cx, .Disclosure, name, signal, style, disabled, take_focus, id, loc)
	if b == nil {return false}
	if signal.clicked {expanded^ = !expanded^}
	if expanded^ {b.flags += {.Expanded}}
	return true
}
